import AVFoundation
import XCTest
@testable import Seal

/// Lines are dated, and saved tracks measured, by counting samples. When
/// capture stopped for a while the count stopped too, and that side's lines
/// were dated too early from then on: in a staged call on 2026-12-28 the other
/// side was reconnected after 8.4 s and answered every question before it was
/// asked. These pin the rule that keeps the two sides in step, and what is
/// done with the time that was lost.
final class CaptureTimelineTests: XCTestCase {

    /// A clock the test turns by hand.
    private final class Clock { var now: TimeInterval = 5_000 }
    private let clock = Clock()
    private lazy var timeline = CaptureTimeline { [clock] in clock.now }

    /// `seconds` of sound, handed over 85 ms at a time as it is captured, each
    /// piece up to `lateness` after it was due. Returns the silence owed.
    @discardableResult
    private func hear(_ seconds: TimeInterval, on side: CaptureTimeline.Side, lateness: TimeInterval = 0) -> TimeInterval {
        let piece = 0.085
        let from = clock.now
        var owed = 0.0
        for i in 1...Int((seconds / piece).rounded()) {
            let late = lateness * Double(i % 7) / 6
            clock.now = from + Double(i) * piece + late
            owed += timeline.silenceDue(side, before: piece)
            clock.now -= late
        }
        return owed
    }

    // MARK: - When silence is owed

    func testSoundThatKeepsComingIsOwedNothing() {
        XCTAssertEqual(hear(7_200, on: .call, lateness: 1.5), 0,
                       "sound that is only late must never have silence put in front of it")
    }

    func testALossIsOwedInFullAndOnce() {
        hear(60, on: .call)
        clock.now += 8.4
        XCTAssertEqual(hear(30, on: .call), 8.4, accuracy: 0.01)
        XCTAssertEqual(hear(600, on: .call), 0)
    }

    /// One change of microphone costs a second or so; four of them must not
    /// leave a side four seconds out of step.
    func testShortLossesAddUp() {
        var owed = hear(60, on: .microphone)
        for _ in 0..<4 {
            clock.now += 1.2
            owed += hear(60, on: .microphone)
        }
        XCTAssertEqual(owed, 4.8, accuracy: 0.01)
    }

    /// The tap delivers nothing until the first sound is played on the Mac.
    func testACallThatStartsLateHasLostNothing() {
        XCTAssertEqual(hear(300, on: .microphone), 0)
        XCTAssertEqual(hear(60, on: .call), 0)
    }

    func testOneSidesLossIsNotTheOthers() {
        hear(1, on: .microphone)
        clock.now -= 1
        hear(1, on: .call)
        for second in 1...60 {
            clock.now += 0.9
            XCTAssertEqual(timeline.silenceDue(.microphone, before: 0.9), 0)
            // The call is dead from the 20th second to the 30th.
            let owed = (20..<30).contains(second) ? 0 : timeline.silenceDue(.call, before: 0.9)
            XCTAssertEqual(owed, second == 30 ? 9 : 0, accuracy: 0.01, "at second \(second)")
        }
    }

    func testAPauseIsOwedNothing() {
        hear(60, on: .call)
        timeline.pause()
        clock.now += 900
        timeline.resume()
        XCTAssertEqual(hear(60, on: .call), 0)
    }

    /// Dead for 3 s before the pause and 8 s after it: 11 s of the call are
    /// missing, not 611.
    func testALossOnBothSidesOfAPauseLeavesThePauseOut() {
        hear(60, on: .call)
        clock.now += 3
        timeline.pause()
        clock.now += 600
        timeline.resume()
        clock.now += 8
        XCTAssertEqual(hear(60, on: .call), 11, accuracy: 0.01)
    }

    // MARK: - What is done with it

    private static func tone(_ seconds: TimeInterval) -> [Float] {
        (0..<Int(seconds * 16_000)).map { 0.2 * sin(2 * .pi * 220 * Float($0) / 16_000) }
    }

    /// The line after the gap is dated when it was said, and it is a line of
    /// its own: the words on either side of a gap are not one sentence.
    func testTheTranscriptsClockMovesOnByTheLoss() async {
        let stream = TranscriptionStream(label: "Others") { _, _ in "words" }
        let lock = NSLock()
        var lines: [UtteranceTiming] = []
        stream.onCommit = { _, text, timing in
            guard text != nil else { return }
            lock.lock(); lines.append(timing); lock.unlock()
        }
        func say(_ seconds: TimeInterval) {
            for _ in 0..<Int(seconds * 10) { stream.append(Self.tone(0.1)) }
        }
        say(2)
        stream.skip(8.4)
        say(2)
        stream.flush()
        await stream.drain()

        XCTAssertEqual(lines.count, 2)
        guard lines.count == 2 else { return }
        XCTAssertEqual(lines[0].startOffset, 0, accuracy: 0.01)
        XCTAssertEqual(lines[0].endOffset, 2, accuracy: 0.01)
        XCTAssertEqual(lines[1].startOffset, 10.4, accuracy: 0.01)
        XCTAssertEqual(lines[1].endOffset, 12.4, accuracy: 0.01)
        XCTAssertEqual(lines[1].start.timeIntervalSince(lines[0].start), 10.4, accuracy: 0.01)
    }

    /// The saved track must agree with the lines: voices are matched to them
    /// by position, and improving the transcript lays the two tracks side by
    /// side.
    func testTheSavedTrackHoldsThePlaceOfTheLoss() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CaptureTimelineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appendingPathComponent("a.system.m4a")
        let recorder = try XCTUnwrap(SessionAudioRecorder(
            recordingURL: folder.appendingPathComponent("a.system.aac"), finalURL: saved))
        recorder.append(Self.tone(2))
        recorder.appendSilence(seconds: 8.4)
        recorder.append(Self.tone(2))
        let finished = await recorder.finish(keep: true)
        XCTAssertTrue(finished)

        let file = try AVAudioFile(forReading: saved)
        let rate = file.processingFormat.sampleRate
        XCTAssertEqual(Double(file.length) / rate, 12.4, accuracy: 0.05)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        func loudness(from start: TimeInterval, to end: TimeInterval) -> Float {
            AudioMonitor.rms(of: (Int(start * rate)..<Int(end * rate)).map { samples[$0] })
        }
        XCTAssertGreaterThan(loudness(from: 0.5, to: 1.5), 0.05)
        XCTAssertLessThan(loudness(from: 2.5, to: 10), 0.001)
        XCTAssertGreaterThan(loudness(from: 10.9, to: 11.9), 0.05)
    }
}
