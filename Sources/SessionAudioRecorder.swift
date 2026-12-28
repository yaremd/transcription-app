import AVFoundation
import AudioToolbox
import OSLog

/// Writes one capture stream's 16 kHz mono Float samples to disk as they
/// arrive, so a finished meeting can later be re-transcribed with the
/// accurate model ("Improve transcript") and its far-side voices told apart.
///
/// The audio is encoded once, to AAC, but into a *streaming* container (ADTS,
/// `.aac`) for as long as the session runs: every packet carries its own
/// header, so the file plays up to the last packet written even if the app is
/// killed mid-meeting. The `.m4a` this used to write directly keeps its index
/// in memory until the file is closed, so a recording that never reached Stop
/// was unreadable from its first second — found 2026-11-10 as twelve such
/// files in one library, three of them half an hour long. When the session
/// ends, the same packets are repackaged into the `.m4a` everything else
/// reads (`AudioRepackager` — no decode, no second encode); after a crash,
/// `SessionRecovery` does that at the next launch.
///
/// One instance per stream per session. All disk I/O happens on a private
/// serial queue so the audio pipeline is never blocked; on any write error
/// the recorder goes quiet rather than disturbing the live session.
///
/// `@unchecked Sendable`: samples arrive from the capture threads and the
/// session is ended from elsewhere again, but everything mutable here is
/// only ever touched on `queue`.
final class SessionAudioRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.yarem.Seal.audiowriter", qos: .utility)
    private var file: AVAudioFile?
    private var reportedError = false
    /// Samples the encoder has accepted. Becomes the finished file's exact
    /// length, so the padding at the end of the last packet isn't played.
    private var framesWritten: Int64 = 0
    private let recordingURL: URL
    private let finalURL: URL
    private let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!
    private let log = Logger(subsystem: "com.yarem.Seal", category: "AudioRecorder")

    /// `recordingURL` is where the session's audio is written while it runs
    /// and must end in `.aac` — AVAudioFile picks the container from the
    /// extension. `finalURL` is the `.m4a` it becomes when the session ends.
    init?(recordingURL: URL, finalURL: URL) {
        self.recordingURL = recordingURL
        self.finalURL = finalURL
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        do {
            try? FileManager.default.removeItem(at: recordingURL)
            file = try AVAudioFile(forWriting: recordingURL, settings: settings)
        } catch {
            log.error("couldn't open \(recordingURL.lastPathComponent, privacy: .public) for writing: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, let file = self.file else { return }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: self.format,
                                                frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source in
                buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
            }
            do {
                try file.write(from: buffer)
                self.framesWritten += Int64(samples.count)
            } catch {
                if !self.reportedError {
                    self.reportedError = true
                    self.log.error("audio write failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Holds the place of sound that never arrived (see `CaptureTimeline`), so
    /// that what follows sits in the file where it was said. Written a second
    /// at a time: a gap that runs into a quiet stretch of the call can be long.
    func appendSilence(seconds: TimeInterval) {
        let second = [Float](repeating: 0, count: Int(format.sampleRate))
        var left = Int(seconds * format.sampleRate)
        while left > 0 {
            append(left >= second.count ? second : Array(second.prefix(left)))
            left -= second.count
        }
    }

    /// Ends the recording, after every write still queued. With `keep` the
    /// audio becomes the session's `.m4a`; without, it is removed (a discarded
    /// session). Returns whether a finished audio file is now in place.
    @discardableResult
    func finish(keep: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                // Releasing the file closes it, which is what flushes the
                // encoder's last packets to disk.
                file = nil
                guard keep else {
                    try? FileManager.default.removeItem(at: recordingURL)
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: AudioRepackager.finalize(
                    recording: recordingURL, as: finalURL, validFrames: framesWritten))
            }
        }
    }
}

/// Turns a session's working recording (AAC in ADTS, `.aac`) into the `.m4a`
/// the rest of the app reads, by copying its packets from one container to
/// the other. Nothing is decoded or re-encoded: a recording that ended
/// normally comes out sample-for-sample identical to one written straight to
/// `.m4a`, and three hours of audio take about a third of a second.
///
/// A working file cut off mid-packet — the app was killed — is fine: every
/// complete packet before the cut is kept.
enum AudioRepackager {
    enum Failure: Error {
        /// The working file holds nothing playable (empty, or too short to
        /// carry a single frame of sound). There is nothing to keep.
        case nothingToKeep
        /// The audio is there but the `.m4a` couldn't be written — a full
        /// disk, most likely. Worth trying again later.
        case couldNotWrite(OSStatus)
    }

    private static let log = Logger(subsystem: "com.yarem.Seal", category: "AudioRepackager")

    /// Silence the AAC encoder puts ahead of the first real sample; the
    /// `.m4a` records it so players skip it.
    private static let primingFrames: Int64 = 2112

    /// Makes `final` out of `recording` and removes the working file. Returns
    /// whether a finished file is in place afterwards. Never throws: a
    /// recording that can't be written out yet is left where it is, for the
    /// next attempt, and one with nothing in it is simply removed.
    ///
    /// The `.m4a` is written beside its destination and renamed into place,
    /// so a file at `final` is always a complete one.
    @discardableResult
    static func finalize(recording: URL, as final: URL, validFrames: Int64? = nil) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: recording.path) else { return fm.fileExists(atPath: final.path) }
        let partial = final.appendingPathExtension("partial")
        defer { try? fm.removeItem(at: partial) }
        do {
            let copied = try repackage(adts: recording, asM4A: partial, validFrames: validFrames)
            guard copied.seconds > 0 else { throw Failure.nothingToKeep }
            try? fm.removeItem(at: final)
            try fm.moveItem(at: partial, to: final)
            // The working file is only removed once all of it made it across.
            // That is checked independently of Core Audio, by walking the
            // file's own frame headers: a walk that stops well short of the
            // end, or finds more frames than were copied, means a stretch of
            // the file is damaged — and the original is then the only copy of
            // whatever lies beyond it. (Stopping within one frame of the end
            // is just where a killed session was cut off.)
            let whole = wholeFrames(inADTS: recording)
            if whole.unreadBytes >= maxFrameBytes || whole.frames > copied.packets + 1 {
                let aside = recording.appendingPathExtension("unreadable")
                try? fm.removeItem(at: aside)
                try? fm.moveItem(at: recording, to: aside)
                log.error("\(recording.lastPathComponent, privacy: .public) is damaged past \(copied.seconds, format: .fixed(precision: 0)) s; kept the original beside the .m4a")
            } else {
                try? fm.removeItem(at: recording)
            }
            return true
        } catch Failure.nothingToKeep {
            try? fm.removeItem(at: recording)
            return false
        } catch {
            log.error("couldn't finish \(recording.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public) — leaving it for the next launch")
            return false
        }
    }

    /// What a repackaging copied across.
    struct Copied {
        /// Seconds of sound in the new file.
        let seconds: TimeInterval
        let packets: Int64
    }

    /// No ADTS frame is longer than this: its length field is 13 bits.
    private static let maxFrameBytes = 8192

    /// How much of an ADTS file is whole frames, found by walking it header
    /// to header — each frame opens with a twelve-bit sync word and states
    /// its own length. `unreadBytes` is what lies past the last frame the
    /// walk could follow: a few bytes of a frame cut short, or, when
    /// something in the middle is damaged, everything after the damage.
    static func wholeFrames(inADTS url: URL) -> (frames: Int64, unreadBytes: Int) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return (0, 0) }
        var offset = 0
        var frames: Int64 = 0
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            while offset + 7 <= bytes.count {
                guard bytes[offset] == 0xFF, bytes[offset + 1] & 0xF0 == 0xF0 else { break }
                let length = Int(bytes[offset + 3] & 0x03) << 11 | Int(bytes[offset + 4]) << 3 | Int(bytes[offset + 5]) >> 5
                guard length >= 7, offset + length <= bytes.count else { break }
                frames += 1
                offset += length
            }
        }
        return (frames, data.count - offset)
    }

    /// Copies every complete AAC packet in `source` into a new `.m4a` at
    /// `destination`.
    ///
    /// `validFrames` is the exact number of samples recorded, when known (a
    /// session that ended normally); without it — a recording cut short —
    /// everything after the encoder's priming is taken as sound.
    @discardableResult
    static func repackage(adts source: URL, asM4A destination: URL, validFrames: Int64? = nil) throws -> Copied {
        var input: AudioFileID?
        guard AudioFileOpenURL(source as CFURL, .readPermission, kAudioFileAAC_ADTSType, &input) == noErr,
              let input else { throw Failure.nothingToKeep }
        defer { AudioFileClose(input) }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(input, kAudioFilePropertyDataFormat, &size, &format) == noErr,
              format.mFramesPerPacket > 0, format.mSampleRate > 0 else { throw Failure.nothingToKeep }

        // The decoder's configuration. Core Audio derives it from the ADTS
        // headers; the `.m4a` needs it stored once, up front.
        var cookie = [UInt8]()
        var cookieSize: UInt32 = 0
        var writable: UInt32 = 0
        if AudioFileGetPropertyInfo(input, kAudioFilePropertyMagicCookieData, &cookieSize, &writable) == noErr,
           cookieSize > 0 {
            cookie = [UInt8](repeating: 0, count: Int(cookieSize))
            if AudioFileGetProperty(input, kAudioFilePropertyMagicCookieData, &cookieSize, &cookie) != noErr {
                cookie = []
            }
        }

        try? FileManager.default.removeItem(at: destination)
        var output: AudioFileID?
        var status = AudioFileCreateWithURL(destination as CFURL, kAudioFileM4AType, &format, .eraseFile, &output)
        guard status == noErr, let output else { throw Failure.couldNotWrite(status) }
        var open = true
        defer { if open { AudioFileClose(output) } }

        if !cookie.isEmpty {
            status = AudioFileSetProperty(output, kAudioFilePropertyMagicCookieData, UInt32(cookie.count), cookie)
            guard status == noErr else { throw Failure.couldNotWrite(status) }
        }

        // An ADTS frame's length field is 13 bits, so no packet exceeds 8 KB.
        let packetsPerRead: UInt32 = 256
        let capacity = Int(packetsPerRead) * 8192
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        var descriptions = [AudioStreamPacketDescription](repeating: AudioStreamPacketDescription(),
                                                          count: Int(packetsPerRead))
        var copied: Int64 = 0
        while true {
            var bytes = UInt32(capacity)
            var packets = packetsPerRead
            let readStatus = AudioFileReadPacketData(input, false, &bytes, &descriptions, copied, &packets, buffer)
            // The end of the file — or of what was written before a crash,
            // where a last half-written packet is simply not returned.
            guard packets > 0 else { break }
            var written = packets
            status = AudioFileWritePackets(output, false, bytes, &descriptions, copied, &written, buffer)
            guard status == noErr else { throw Failure.couldNotWrite(status) }
            copied += Int64(written)
            if readStatus != noErr { break }
        }
        guard copied > 0 else { throw Failure.nothingToKeep }

        let total = copied * Int64(format.mFramesPerPacket)
        let audible = max(0, total - primingFrames)
        let valid = min(max(0, validFrames ?? audible), audible)
        var table = AudioFilePacketTableInfo(mNumberValidFrames: valid,
                                             mPrimingFrames: Int32(primingFrames),
                                             mRemainderFrames: Int32(audible - valid))
        status = AudioFileSetProperty(output, kAudioFilePropertyPacketTableInfo,
                                      UInt32(MemoryLayout<AudioFilePacketTableInfo>.size), &table)
        guard status == noErr else { throw Failure.couldNotWrite(status) }

        open = false
        status = AudioFileClose(output)
        guard status == noErr else { throw Failure.couldNotWrite(status) }
        return Copied(seconds: TimeInterval(valid) / format.mSampleRate, packets: copied)
    }
}
