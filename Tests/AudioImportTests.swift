import XCTest
import AVFoundation
@testable import Seal

/// Recordings from elsewhere: the sound comes in whole, the original is left
/// alone, and what isn't a recording is refused with nothing left behind.
final class AudioImportTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("AudioImportTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    /// A 440 Hz tone the way a phone saves it: 48 kHz, AAC or plain.
    private func recording(_ name: String, seconds: Double, channels: AVAudioChannelCount = 1) throws -> URL {
        let url = root.appendingPathComponent(name)
        let settings: [String: Any] = url.pathExtension == "m4a"
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: Int(channels)]
            : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: Int(channels),
               AVLinearPCMBitDepthKey: 16]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let count = AVAudioFrameCount(seconds * 48_000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count))
        buffer.frameLength = count
        for channel in 0..<Int(channels) {
            for i in 0..<Int(count) { buffer.floatChannelData![channel][i] = 0.3 * sin(2 * .pi * 440 * Float(i) / 48_000) }
        }
        try file.write(from: buffer)
        return url
    }

    private func check(_ source: URL, seconds: Double) async throws {
        let before = try Data(contentsOf: source)
        let destination = root.appendingPathComponent("library.system.m4a")
        let copy = try await AudioImport.copySound(of: source, to: destination)
        XCTAssertEqual(copy.duration, seconds, accuracy: 0.15)
        XCTAssertLessThan(abs(copy.recordedAt.timeIntervalSinceNow), 120)
        XCTAssertEqual(try Data(contentsOf: source), before, "the original is only read")

        let file = try AVAudioFile(forReading: destination)
        XCTAssertEqual(file.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        XCTAssertEqual(Double(file.length) / 16_000, seconds, accuracy: 0.2)
        XCTAssertGreaterThan(Double(try Data(contentsOf: destination).count) * 8 / seconds, 40_000, "with room for a faint voice")
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        XCTAssertGreaterThan(AudioMonitor.rms(of: Array(samples)), 0.1, "and it can be heard")
    }

    func testAPhoneRecordingComesInWhole() async throws {
        try await check(recording("New Recording 4.m4a", seconds: 12), seconds: 12)
    }

    func testAStereoWaveComesInWhole() async throws {
        try await check(recording("interview.wav", seconds: 3, channels: 2), seconds: 3)
    }

    /// Some apps save a call with each side on a track of its own. Both are
    /// heard when it plays, so both come in, each at the time it was said.
    func testACallWithEachSideOnItsOwnTrackComesInWhole() async throws {
        // Assets, not files: a track is only good for as long as its asset is there.
        let sides = [(AVURLAsset(url: try recording("mine.m4a", seconds: 3)), 0.0),
                     (AVURLAsset(url: try recording("theirs.m4a", seconds: 3)), 5.0)]
        let call = AVMutableComposition()
        for (side, start) in sides {
            let sound = try await side.loadTracks(withMediaType: .audio)[0]
            let track = try XCTUnwrap(call.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: 3, preferredTimescale: 48_000)),
                                      of: sound, at: CMTime(seconds: start, preferredTimescale: 48_000))
        }
        let source = root.appendingPathComponent("call.mov")
        let export = try XCTUnwrap(AVAssetExportSession(asset: call, presetName: AVAssetExportPresetPassthrough))
        export.outputURL = source
        export.outputFileType = .mov
        await export.export()
        XCTAssertEqual(export.status, .completed)

        let destination = root.appendingPathComponent("library.system.m4a")
        let copy = try await AudioImport.copySound(of: source, to: destination)
        XCTAssertEqual(copy.duration, 8, accuracy: 0.2)
        let file = try AVAudioFile(forReading: destination)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        func loudness(_ from: Double, _ to: Double) -> Float {
            AudioMonitor.rms(of: Array(samples[Int(from * 16_000)..<Int(to * 16_000)]))
        }
        XCTAssertGreaterThan(loudness(0.5, 2.5), 0.1, "the first side")
        XCTAssertLessThan(loudness(3.5, 4.5), 0.01, "the pause between them")
        XCTAssertGreaterThan(loudness(5.5, 7.5), 0.1, "the other side")
    }

    /// An app with no file to point at can hand the sound over without its
    /// name. What the system calls the copy then is no title.
    func testADropKeepsTheNameItCameWithAndNoOther() async throws {
        let sound = try Data(contentsOf: recording("memo.m4a", seconds: 1))
        func dropped(as name: String?) async throws -> URL {
            let provider = NSItemProvider()
            provider.suggestedName = name
            provider.registerDataRepresentation(forTypeIdentifier: "com.apple.m4a-audio", visibility: .all) { done in
                done(sound, nil)
                return nil
            }
            let arrived = expectation(description: "the recording")
            var file: URL?
            XCTAssertTrue(AudioImport.drop([provider]) { url, temporary in
                XCTAssertTrue(temporary)
                file = url
                arrived.fulfill()
            })
            await fulfillment(of: [arrived], timeout: 10)
            let url = try XCTUnwrap(file)
            addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            XCTAssertEqual(try Data(contentsOf: url), sound)
            return url
        }
        let nameless = try await dropped(as: nil), named = try await dropped(as: "Kitchen plans")
        XCTAssertEqual(nameless.lastPathComponent, "Recording.m4a")
        XCTAssertNil(AudioImport.givenName(nameless))
        XCTAssertEqual(AudioImport.givenName(named), "Kitchen plans")
    }

    func testWhatIsNotARecordingIsRefused() async throws {
        let fake = root.appendingPathComponent("notes.m4a")
        try Data("not sound".utf8).write(to: fake)
        let destination = root.appendingPathComponent("library.system.m4a")
        do {
            _ = try await AudioImport.copySound(of: fake, to: destination)
            XCTFail("it was let in")
        } catch { XCTAssertTrue(error is AudioImport.Failure) }
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
        XCTAssertFalse(AudioImport.isRecording(root.appendingPathComponent("notes.txt")))
        XCTAssertTrue(AudioImport.isRecording(root.appendingPathComponent("memo.m4a")))
    }

    func testABlinkOfSoundIsTooShort() async throws {
        let source = try recording("a.wav", seconds: 0.2)
        do {
            _ = try await AudioImport.copySound(of: source, to: root.appendingPathComponent("b.m4a"))
            XCTFail("it was let in")
        } catch { XCTAssertEqual(error as? AudioImport.Failure, .tooShort) }
    }

    func testOnlyANameSomebodyGaveIsATitle() {
        func name(_ file: String) -> String? { AudioImport.givenName(URL(fileURLWithPath: "/tmp/\(file)")) }
        XCTAssertNil(name("New Recording 12.m4a"))
        XCTAssertNil(name("Новий запис 3.m4a"))
        XCTAssertNil(name("20261228 143512.m4a"))
        XCTAssertNil(name("Audio_2026-12-28.wav"))
        XCTAssertEqual(name("Інтерв'ю з Оленою.m4a"), "Інтерв'ю з Оленою")
        XCTAssertEqual(name("Khreshchatyk St 2.m4a"), "Khreshchatyk St 2")
    }

    func testADateFromNowhereIsNotBelieved() {
        XCTAssertFalse(AudioImport.isPlausible(Date(timeIntervalSince1970: 0)))
        XCTAssertFalse(AudioImport.isPlausible(Date().addingTimeInterval(86_400)))
        XCTAssertTrue(AudioImport.isPlausible(Date().addingTimeInterval(-86_400)))
    }

    func testAVoicesSentencesBecomeOneTurn() {
        func line(_ voice: String?, _ start: Double, _ end: Double, _ text: String) -> StoredLine {
            StoredLine(speaker: "Others", text: text, start: start, end: end, voice: voice)
        }
        let lines = Meeting.joiningTurns([line("S1", 0, 2, "Hello."), line("S1", 2, 4, "How are you?"),
                                          line("S2", 4, 5, "Fine."), line("S1", 5, 6, "Good."),
                                          line("S1", 20, 22, "Next thing.")])
        XCTAssertEqual(lines.map(\.text), ["Hello. How are you?", "Fine.", "Good.", "Next thing."])
        XCTAssertEqual(lines[0].end, 4)
    }

    func testAMeetingSavedBeforeImportsStillOpens() throws {
        var meeting = Meeting(title: Meeting.defaultTitle, date: Date(), duration: 60, language: "auto", lines: [], notes: "")
        let old = try JSONEncoder().encode(meeting)
        XCTAssertNil(try JSONDecoder().decode(Meeting.self, from: old).importedFrom)
        meeting.importedFrom = "New Recording 4"
        XCTAssertEqual(meeting.displayTitle, "New Recording 4", "until it has words to be known by")
        XCTAssertEqual(try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(meeting)).importedFrom, "New Recording 4")
    }
}
