import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreAudio
import AVFoundation
import OSLog

/// Captures system-wide output audio (the *other* participants in a call, or
/// anything playing through your Mac), resamples it to 16 kHz mono Float, and
/// streams the samples out.
///
/// Two engines, chosen by OS:
///
/// - macOS 14.2+ — a **Core Audio process tap**: coreaudiod hands us the mixed
///   output directly, with no capture engine attached to the display path.
///   ScreenCaptureKit's audio capture disturbed the *output* device — with
///   Bluetooth headphones, starting a recording made playback lag and drop to
///   silence until the headset disconnected (2026-07-29 field report, still
///   present after the mic had already moved off the headset). The tap also
///   needs only the "System Audio Recording" permission, not Screen Recording.
/// - Older systems — the original ScreenCaptureKit path.
///
/// The process tap is supervised for as long as it runs, the way the
/// microphone is (`MicCapturer`) — but not by the same rule. A microphone
/// that delivers nothing is dead; this tap delivers nothing until the first
/// sound is played on the Mac, and that is it working. What it cannot do
/// while alive is stay silent *while sound is being played*, so that is what
/// is watched for (`CaptureStallPolicy`). A tap caught at it is rebuilt, and
/// if rebuilding doesn't help the user is told the other side is no longer
/// being heard, instead of finding out from a transcript with half a
/// conversation in it. (Across the forty recordings examined on 2026-11-10
/// the tap never did die; this is the seat belt, not a fix for a known
/// crash. What it guards against is the lid closing mid-meeting, or the
/// audio system restarting underneath the app.)
final class SystemAudioCapturer: NSObject, SCStreamOutput {
    var onSamples: (([Float]) -> Void)?
    var onError: ((String) -> Void)?
    /// A non-fatal condition worth a status-line mention: the capture path
    /// stopped delivering and was rebuilt.
    var onNotice: ((String) -> Void)?

    private let sampleQueue = DispatchQueue(label: "com.yarem.Seal.systemaudio")
    private let resampler = AudioResampler()
    private let log = Logger(subsystem: "com.yarem.Seal", category: "SystemAudio")

    // Liveness. Written on the sample queue, read by the watchdog on the main
    // thread.
    private let heartbeatLock = NSLock()
    private var lastBufferAt: Date?
    private var callbackCount = 0
    /// IO callbacks the tap has made this session, with or without sound in
    /// them.
    var callbacksSeen: Int {
        heartbeatLock.lock(); defer { heartbeatLock.unlock() }
        return callbackCount
    }
    private var watchdog: Timer?
    /// When the tap counts as dead, and how often rebuilding is worth trying.
    var stallPolicy = CaptureStallPolicy()
    /// Whether some other app is playing sound on the Mac right now — the
    /// fact that makes a silent tap suspicious. A property so the watchdog's
    /// reasoning can be exercised without real devices.
    var somethingIsPlaying: () -> Bool = { SystemAudioCapturer.anotherProcessIsPlaying() }
    /// Rebuilds spent on a stalled tap this session.
    private(set) var restarts = 0
    /// Whether the tap is still being supervised. True for the whole of a
    /// session captured through the process tap, until it is given up on.
    var isWatching: Bool { watchdog != nil }

    // Process-tap state (macOS 14.2+).
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var tapAVFormat: AVAudioFormat?

    // ScreenCaptureKit state (fallback for macOS < 14.2).
    private var stream: SCStream?

    func start() {
        stallPolicy.reset()
        restarts = 0
        heartbeatLock.lock()
        lastBufferAt = nil
        callbackCount = 0
        heartbeatLock.unlock()
        if #available(macOS 14.2, *) {
            do {
                try startProcessTap()
                log.info("system audio capture started (process tap)")
                armWatchdog()
            } catch {
                log.error("process tap failed: \(error.localizedDescription, privacy: .public); falling back to ScreenCaptureKit")
                startScreenCaptureKit()
            }
        } else {
            startScreenCaptureKit()
        }
    }

    func stop() {
        watchdog?.invalidate()
        watchdog = nil
        stopProcessTap()
        stream?.stopCapture { _ in }
        stream = nil
    }

    // MARK: - Liveness

    private func noteBuffer() {
        heartbeatLock.lock()
        lastBufferAt = Date()
        callbackCount += 1
        heartbeatLock.unlock()
    }

    /// Supervises the process tap only. The ScreenCaptureKit path is left as
    /// it was: how it behaves around silence has not been measured, and a
    /// watchdog that restarts a healthy capture would be worse than none.
    private func armWatchdog() {
        watchdog?.invalidate()
        // On the main run loop whatever thread asked, and in the common modes
        // so a menu being open or a sheet being up doesn't suspend the watch.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.judge()
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func judge() {
        heartbeatLock.lock()
        let last = lastBufferAt
        let everDelivered = callbackCount > 0
        heartbeatLock.unlock()
        switch stallPolicy.judge(lastBufferAt: last, somethingIsPlaying: somethingIsPlaying(), now: Date()) {
        case .healthy:
            return
        case .restart(let attempt):
            rebuildTap(attempt: attempt)
        case .giveUp:
            watchdog?.invalidate()
            watchdog = nil
            log.error("system audio stayed dead through \(self.stallPolicy.maxConsecutiveRestarts) rebuilds; giving up for this session")
            onError?(everDelivered
                ? "Seal stopped receiving the call's audio and couldn't reconnect to it, so the other side isn't being transcribed. Stop the recording and start a new one."
                : "Seal isn't receiving the call's audio, so the other side isn't being transcribed. Check System Settings → Privacy & Security → Screen & System Audio Recording, then start a new recording.")
        }
    }

    /// Sound is playing and none of it is arriving. Tear the tap down and
    /// build a new one: the same two calls Stop and Start make, a fraction of
    /// a second of the call at most. If the new one can't be built, the next
    /// look in a few seconds tries again, up to the policy's limit.
    private func rebuildTap(attempt: Int) {
        guard #available(macOS 14.2, *) else { return }
        restarts += 1
        log.error("sound has been playing for \(self.stallPolicy.stallAfter, format: .fixed(precision: 0))s and none of it reached the tap; rebuilding it (attempt \(attempt) of \(self.stallPolicy.maxConsecutiveRestarts))")
        stopProcessTap()
        do {
            try startProcessTap()
            onNotice?("The call's audio stopped arriving — Seal reconnected to it.")
        } catch {
            log.error("rebuilding the tap failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Whether any process other than this one is playing sound.
    ///
    /// Asked of the processes, not of the devices, on purpose. A device
    /// reports that it is running whenever anything uses it in either
    /// direction — so a headset that is both microphone and speakers "runs"
    /// the moment Seal opens its microphone, with nothing playing at all, and
    /// a rule built on that would call the tap dead in every recording made
    /// with one. The tap carries what processes play; whether processes are
    /// playing is the question. This process is left out: the tap leaves it
    /// out too.
    ///
    /// A few dozen property reads; fine once a second.
    static func anotherProcessIsPlaying() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var processes = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown),
                                        count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        for process in processes {
            var playing = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var flag: UInt32 = 0
            var flagSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(process, &playing, 0, nil, &flagSize, &flag) == noErr, flag != 0 else { continue }
            var pidAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                        mScope: kAudioObjectPropertyScopeGlobal,
                                                        mElement: kAudioObjectPropertyElementMain)
            var pid = pid_t(0)
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid) == noErr, pid == me { continue }
            return true
        }
        return false
    }

    #if DEBUG
    /// Stops the tap's audio from arriving without telling the watchdog —
    /// what a capture path that died looks like from in here.
    func simulateStallForTesting() {
        guard #available(macOS 14.2, *) else { return }
        if aggregateID != kAudioObjectUnknown, let procID = ioProcID {
            AudioDeviceStop(aggregateID, procID)
        }
    }
    #endif

    // MARK: - Core Audio process tap (macOS 14.2+)

    private struct TapError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @available(macOS 14.2, *)
    private func startProcessTap() throws {
        guard tapID == kAudioObjectUnknown else { return }

        // Tap everything except our own audio — same semantics as
        // SCStreamConfiguration.excludesCurrentProcessAudio.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownProcessObjects())
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var newTapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &newTapID)
        guard status == noErr, newTapID != kAudioObjectUnknown else {
            throw TapError(message: "couldn't create the system audio tap (err \(status)) — check System Settings → Privacy & Security → Screen & System Audio Recording")
        }
        tapID = newTapID

        // The tap's stream format (typically Float32 stereo at the output rate).
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd) else {
            stopProcessTap()
            throw TapError(message: "couldn't read the tap's audio format (err \(status))")
        }
        tapAVFormat = format

        // A private aggregate device hosting just the tap; auto-starts with us.
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Seal System Audio",
            kAudioAggregateDeviceUIDKey as String: "com.yarem.Seal.systemtap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey as String: true,
                ],
            ],
        ]
        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &newAggregateID)
        guard status == noErr, newAggregateID != kAudioObjectUnknown else {
            stopProcessTap()
            throw TapError(message: "couldn't create the capture device for the tap (err \(status))")
        }
        aggregateID = newAggregateID

        var procID: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, sampleQueue) { [weak self] _, inputData, _, _, _ in
            self?.handleTapBuffers(inputData)
        }
        guard status == noErr, let procID else {
            stopProcessTap()
            throw TapError(message: "couldn't attach to the capture device (err \(status))")
        }
        ioProcID = procID

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else {
            stopProcessTap()
            throw TapError(message: "couldn't start system audio capture (err \(status))")
        }
    }

    private func stopProcessTap() {
        guard #available(macOS 14.2, *) else { return }
        if aggregateID != kAudioObjectUnknown, let procID = ioProcID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
        tapAVFormat = nil
    }

    /// IO callback: wrap the tap's buffers in a PCM buffer and resample. Runs
    /// on `sampleQueue`, same as the ScreenCaptureKit path did.
    private func handleTapBuffers(_ inputData: UnsafePointer<AudioBufferList>) {
        noteBuffer()
        guard let format = tapAVFormat else { return }
        let byteCount = inputData.pointee.mBuffers.mDataByteSize
        let bytesPerFrame = format.streamDescription.pointee.mBytesPerFrame
        guard bytesPerFrame > 0 else { return }
        let frames = AVAudioFrameCount(byteCount / bytesPerFrame)
        guard frames > 0,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil)
                ?? Self.copiedBuffer(from: inputData, format: format, frames: frames) else { return }
        if pcm.frameLength == 0 { pcm.frameLength = frames }
        guard let samples = resampler.resample(pcm), !samples.isEmpty else { return }
        onSamples?(samples)
    }

    /// Fallback wrap when the no-copy path declines the buffer list.
    private static func copiedBuffer(from list: UnsafePointer<AudioBufferList>,
                                     format: AVAudioFormat,
                                     frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        pcm.frameLength = frames
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let destination = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        for (index, buffer) in source.enumerated() where index < destination.count {
            guard let from = buffer.mData, let to = destination[index].mData else { continue }
            let bytes = min(buffer.mDataByteSize, destination[index].mDataByteSize)
            memcpy(to, from, Int(bytes))
        }
        return pcm
    }

    /// Our own process, as Core Audio objects — excluded from the tap so any
    /// sound the app itself makes never loops into the transcript.
    @available(macOS 14.2, *)
    private static func ownProcessObjects() -> [AudioObjectID] {
        var pid = pid_t(ProcessInfo.processInfo.processIdentifier)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeBytes(of: &pid) { pidBytes in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(pidBytes.count), pidBytes.baseAddress, &size, &object)
        }
        return status == noErr && object != kAudioObjectUnknown ? [object] : []
    }

    // MARK: - ScreenCaptureKit (macOS < 14.2)

    private func startScreenCaptureKit() {
        Task {
            do {
                let content = try await SCShareableContent.current
                guard let display = content.displays.first else {
                    onError?("No display available to attach audio capture to.")
                    return
                }

                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])

                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 48_000
                config.channelCount = 2
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

                let stream = SCStream(filter: filter, configuration: config, delegate: nil)
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
                try await stream.startCapture()
                self.stream = stream
                log.info("system audio capture started (ScreenCaptureKit)")
            } catch {
                log.error("system audio start failed: \(error.localizedDescription, privacy: .public)")
                onError?("System audio: \(error.localizedDescription)")
            }
        }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        guard let formatDesc = sampleBuffer.formatDescription,
              var asbd = formatDesc.audioStreamBasicDescription,
              let inputFormat = AVAudioFormat(streamDescription: &asbd) else { return }

        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames) else { return }
        pcm.frameLength = frames

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frames),
            into: pcm.mutableAudioBufferList
        )
        guard status == noErr, let samples = resampler.resample(pcm) else { return }
        onSamples?(samples)
    }
}
