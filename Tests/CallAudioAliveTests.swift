import XCTest
@testable import Seal

/// The other side of a call is half the meeting, and until 2026-11 nothing
/// watched the path it arrives on. The microphone had a watchdog that rebuilt
/// it when it stalled (and it has: three times in forty recordings); the
/// system-audio tap had none, so a tap that died mid-meeting would have left
/// "Others" silent to the end with nothing said and nothing logged.
///
/// The rule that supervises it now is not the microphone's, and the first
/// version of it was wrong in a way only the real tap showed: "no audio for
/// eight seconds" is how that tap looks from the moment a recording starts
/// until the first sound is played on the Mac. Measured in the app on
/// 2026-11-10: nothing for seven silent seconds, about 94 buffers a second
/// from the first sound on — through the silence after it too — and nothing
/// again, even with sound playing, once its IO was stopped. So the tests
/// below pin the rule that came out of that: sound playing, none arriving.
///
/// (The real tap can't be driven from here: the test host is not allowed to
/// play or tap system audio. That half was checked in the app itself.)
final class CallAudioAliveTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    // MARK: - When the call's audio counts as dead

    /// The mistake the first version made. A recording started before the
    /// call: nothing plays, nothing arrives, for as long as it likes — and
    /// nothing is wrong.
    func testSilenceIsNeverAStall() {
        var policy = CaptureStallPolicy()
        for second in stride(from: 0.0, through: 3_600, by: 1) {
            XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: false, now: at(second)), .healthy)
        }
        XCTAssertEqual(policy.restarts, 0)
    }

    func testATapThatDeliversWhileSoundPlaysIsLeftAlone() {
        var policy = CaptureStallPolicy()
        for second in stride(from: 0.0, through: 7_200, by: 1) {
            XCTAssertEqual(policy.judge(lastBufferAt: at(second - 0.01), somethingIsPlaying: true, now: at(second)),
                           .healthy)
        }
        XCTAssertEqual(policy.restarts, 0)
    }

    /// The failure itself: the call is audible, and none of it is arriving.
    func testSoundPlayingWithNoneOfItArrivingIsAStall() {
        var policy = CaptureStallPolicy()
        XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(0)), .healthy)
        XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(7.9)), .healthy,
                       "a pause shorter than this — headphones connecting — is not a failure")
        XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(8)), .restart(attempt: 1))
    }

    /// The clock starts when the sound does, not at the last buffer: a tap
    /// that had nothing to carry for ten minutes is not ten minutes dead the
    /// instant somebody speaks.
    func testTheClockStartsWhenTheSoundDoes() {
        var policy = CaptureStallPolicy()
        let longAgo = at(0)
        for second in stride(from: 1.0, through: 600, by: 1) {
            XCTAssertEqual(policy.judge(lastBufferAt: longAgo, somethingIsPlaying: false, now: at(second)), .healthy)
        }
        XCTAssertEqual(policy.judge(lastBufferAt: longAgo, somethingIsPlaying: true, now: at(601)), .healthy)
        XCTAssertEqual(policy.judge(lastBufferAt: longAgo, somethingIsPlaying: true, now: at(608)), .healthy)
        XCTAssertEqual(policy.judge(lastBufferAt: longAgo, somethingIsPlaying: true, now: at(609)), .restart(attempt: 1))
    }

    /// Notification sounds, a key click: sound that comes and goes never adds
    /// up to a stall, however often it happens.
    func testShortBurstsOfSoundDoNotAddUp() {
        var policy = CaptureStallPolicy()
        for second in stride(from: 0.0, through: 600, by: 1) {
            let playing = Int(second) % 10 < 5          // five seconds on, five off
            XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: playing, now: at(second)), .healthy)
        }
    }

    /// Rebuild; if the rebuilt tap is as silent as the last, again; after the
    /// third, say so — once, not every second after.
    func testAStallIsRebuiltThreeTimesThenGivenUpOn() {
        var policy = CaptureStallPolicy()
        var verdicts: [CaptureStallPolicy.Verdict] = []
        for second in stride(from: 0.0, through: 120, by: 1) {
            let verdict = policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(second))
            if verdict != .healthy { verdicts.append(verdict) }
        }
        XCTAssertEqual(verdicts, [.restart(attempt: 1), .restart(attempt: 2), .restart(attempt: 3), .giveUp])
        XCTAssertTrue(policy.gaveUp)
    }

    /// A rebuild that works is forgiven: a three-hour meeting with a hiccup
    /// every half hour must not run out of rebuilds.
    func testARebuildThatWorksDoesNotCountAgainstTheNextStall() {
        var policy = CaptureStallPolicy()
        var clock = 0.0
        var lastBuffer: Date? = nil
        for _ in 0..<6 {
            // The call is audible and nothing arrives for eight seconds…
            XCTAssertEqual(policy.judge(lastBufferAt: lastBuffer, somethingIsPlaying: true, now: at(clock)), .healthy)
            XCTAssertEqual(policy.judge(lastBufferAt: lastBuffer, somethingIsPlaying: true, now: at(clock + 8)),
                           .restart(attempt: 1), "each stall after a recovery starts from the first attempt")
            clock += 8
            // …then half an hour of it arriving.
            for second in stride(from: 1.0, through: 1_800, by: 1) {
                lastBuffer = at(clock + second)
                XCTAssertEqual(policy.judge(lastBufferAt: lastBuffer, somethingIsPlaying: true, now: at(clock + second)),
                               .healthy)
            }
            // …and the tap dies again while the call goes on.
            clock += 1_800
        }
        XCTAssertFalse(policy.gaveUp)
    }

    /// But only audio forgives. A rebuild followed by a quiet minute has
    /// proved nothing, and if the tap is still deaf when the call resumes,
    /// that is the second attempt — or a tap that never works again would be
    /// "rebuilt" forever and nobody told.
    func testAQuietSpellAfterARebuildProvesNothing() {
        var policy = CaptureStallPolicy()
        _ = policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(0))
        XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(8)), .restart(attempt: 1))
        for second in stride(from: 9.0, through: 120, by: 1) {
            XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: false, now: at(second)), .healthy)
        }
        _ = policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(121))
        XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(129)), .restart(attempt: 2))
    }

    func testANewSessionStartsClean() {
        var policy = CaptureStallPolicy()
        for second in stride(from: 0.0, through: 40, by: 1) {
            _ = policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(second))
        }
        XCTAssertTrue(policy.gaveUp)
        policy.reset()
        XCTAssertFalse(policy.gaveUp)
        _ = policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(100))
        XCTAssertEqual(policy.judge(lastBufferAt: nil, somethingIsPlaying: true, now: at(108)), .restart(attempt: 1))
    }

    // MARK: - Saying so afterwards

    /// A transcript missing one side of a meeting is explained by the log or
    /// by nothing. The report counts what the capture paths went through.
    func testCaptureTroubleReachesTheProblemReport() {
        let log = """
            0.00 session start — speed=fast language=auto keepAudio=true mic=automatic systemAudio=on
          412.10 mic: The microphone stopped responding — restarting it.
          903.44 call audio: The call's audio stopped arriving — Seal reconnected to it.
         1210.02 call audio: The call's audio stopped arriving — Seal reconnected to it.
         1244.70 call audio ERROR: Seal stopped receiving the call's audio and couldn't reconnect to it, so the other side isn't being transcribed. Stop the recording and start a new one.
         1300.00 mic: Using MacBook Pro Microphone so your headphones keep full-quality sound.
        """
        let d = ProblemReport.diagnostics(fromLog: log)
        XCTAssertEqual(d.microphoneRestarts, 1)
        XCTAssertEqual(d.callAudioRestarts, 2)
        XCTAssertEqual(d.captureErrors, 1)

        let meeting = Meeting(title: "T", date: start, duration: 1_300, language: "en", lines: [], notes: "")
        let text = ProblemReport.text(description: "", meeting: meeting, diagnostics: d,
                                      environment: .init(appVersion: "1.6", build: "31", system: "macOS",
                                                         hardware: "Mac", memoryGB: 16),
                                      attachingLog: false)
        XCTAssertTrue(text.contains("call audio restarted 2×"), text)

        let quiet = ProblemReport.diagnostics(fromLog: "    0.00 session start — speed=fast")
        XCTAssertEqual(quiet.microphoneRestarts + quiet.callAudioRestarts + quiet.captureErrors, 0)
    }

    // MARK: - A recording is work the user asked for

    #if DEBUG
    /// While a session runs the app holds an activity, so macOS neither naps
    /// it in the background nor idles the Mac to sleep mid-meeting; when the
    /// session ends, so does the claim.
    func testARecordingHoldsAnActivityForExactlyAsLongAsItRuns() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CallAudioAliveTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let monitor = AudioMonitor(store: MeetingStore(directory: root), vocabulary: VocabularyStore(),
                                   settings: AppSettings())
        XCTAssertFalse(monitor.isHoldingRecordingActivity)

        await MainActor.run { monitor.beginDemoSession() }
        XCTAssertTrue(monitor.isHoldingRecordingActivity)

        await MainActor.run { monitor.stop() }
        XCTAssertFalse(monitor.isHoldingRecordingActivity)
        await monitor.settling?.value
    }
    #endif
}
