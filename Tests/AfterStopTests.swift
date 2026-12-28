import XCTest
@testable import Seal

/// What Stop leaves behind: a meeting when there was something to keep, a
/// word about it when there wasn't, and room for the last sentence, which is
/// often still on its way through the model when Stop is pressed.
@MainActor
final class AfterStopTests: XCTestCase {
    private var root: URL!
    private var store: MeetingStore!
    private var monitor: AudioMonitor!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AfterStopTests-\(UUID().uuidString)", isDirectory: true)
        store = MeetingStore(directory: root)
        monitor = AudioMonitor(store: store, vocabulary: VocabularyStore(), settings: AppSettings())
        monitor.beginDemoSession()   // a session with no microphone, silent for its first seconds
    }

    override func tearDown() async throws {
        if monitor.isRunning { monitor.discard() }
        await monitor.settling?.value
        store.flushCheckpoints()
        try? FileManager.default.removeItem(at: root)
    }

    private func say(_ text: String, as speaker: String = "Others") {
        let now = Date()
        monitor.transcript.append(TranscriptLine(speaker: speaker, fragments: [text], at: now, end: now,
                                                 startOffset: 0, endOffset: 1))
    }

    private func untilFinished() async throws {
        for _ in 0..<200 where monitor.isFinishing { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(monitor.isFinishing)
    }

    func testAMeetingWithSomethingSaidIsHandedOverAtOnce() {
        say("Hello there.")
        monitor.stop()
        XCTAssertEqual(monitor.finishedMeetingID, monitor.currentMeetingID)
        XCTAssertFalse(monitor.isFinishing)
        XCTAssertEqual(store.meetings.map(\.id), [monitor.currentMeetingID])
        XCTAssertEqual(store.meetings.first?.lines.map(\.text), ["Hello there."])
    }

    func testNothingSaidSavesNothingAndSaysSo() async throws {
        monitor.stop()
        XCTAssertTrue(monitor.isFinishing, "the last words may still be coming")
        XCTAssertNil(monitor.finishedMeetingID)
        XCTAssertNil(monitor.noticeMessage, "too early to say that nothing was heard")
        try await untilFinished()
        XCTAssertNil(monitor.finishedMeetingID)
        XCTAssertEqual(store.meetings, [])
        XCTAssertNotNil(monitor.noticeMessage)
    }

    /// The first thing many people do is press Record, say one sentence and
    /// press Stop, faster than the sentence can be written down.
    func testFirstWordsThatLandAfterStopMakeTheMeeting() async throws {
        let id = monitor.currentMeetingID
        monitor.stop()
        say("Testing, one, two, three.", as: "You")
        monitor.saveLateLine()
        XCTAssertEqual(store.meetings.map(\.id), [id], "on disk at once, in case the app is quitting")
        try await untilFinished()
        XCTAssertEqual(monitor.finishedMeetingID, id)
        XCTAssertNil(monitor.noticeMessage)
        XCTAssertEqual(store.meetings.first?.lines.map(\.text), ["Testing, one, two, three."])
    }

    /// By the time the last sentence lands, the meeting's page is open.
    func testALateLineJoinsTheMeetingAndLeavesTheRestAlone() {
        say("First.")
        monitor.addNoteBlock("ask about pricing")
        monitor.liveTitle = "Pricing"
        monitor.stop()
        let id = monitor.currentMeetingID
        store.update(id) {
            $0.title = "Pricing with Dana"
            $0.notes = "Notes"
            $0.folder = "Acme"
            $0.setYourLines([NoteBlock(text: "ask about the yearly price", at: Date())])
        }
        say("Last.")
        monitor.saveLateLine()
        let meeting = store.meetings.first { $0.id == id }
        XCTAssertEqual(meeting?.lines.map(\.text), ["First.", "Last."])
        XCTAssertEqual(meeting?.title, "Pricing with Dana")
        XCTAssertEqual(meeting?.notes, "Notes")
        XCTAssertEqual(meeting?.folder, "Acme")
        XCTAssertEqual(meeting?.noteBlocks?.map(\.text), ["ask about the yearly price"])
    }

    func testALateLineDoesNotBringBackADeletedMeeting() throws {
        say("First.")
        monitor.stop()
        store.delete(try XCTUnwrap(store.meetings.first))
        say("Last.")
        monitor.saveLateLine()
        XCTAssertEqual(store.meetings, [])
    }

    func testWhatWasTypedIsWorthKeepingOnItsOwn() {
        monitor.addNoteBlock("call Dana about the lease")
        monitor.stop()
        XCTAssertEqual(monitor.finishedMeetingID, monitor.currentMeetingID)
        XCTAssertEqual(store.meetings.first?.noteBlocks?.map(\.text), ["call Dana about the lease"])
        XCTAssertEqual(store.meetings.first?.lines, [])
    }

    func testStopKeepsTheLineStillBeingTyped() {
        monitor.draft.text = "send the deck by"
        monitor.stop()
        XCTAssertEqual(store.meetings.first?.noteBlocks?.map(\.text), ["send the deck by"])
        XCTAssertEqual(monitor.draft.text, "")
    }

    func testSealsOwnStarsAreNotAReasonToKeepAMeeting() async throws {
        monitor.noteBlocks.append(NoteBlock(text: AutoStar.noteText(for: .init(reason: .name, quote: "Alex, can you take it?")), at: Date()))
        monitor.stop()
        try await untilFinished()
        XCTAssertEqual(store.meetings, [])
    }

    func testStopTwiceIsStopOnce() {
        say("Hello there.")
        monitor.stop()
        let id = monitor.currentMeetingID
        store.update(id) { $0.title = "Named since" }
        monitor.stop()
        XCTAssertEqual(store.meetings.map(\.title), ["Named since"])
    }

    func testTheNextRecordingDoesNotWaitForTheLastOne() async throws {
        monitor.stop()
        XCTAssertTrue(monitor.isFinishing)
        monitor.resetFinishedSession()
        monitor.beginDemoSession()
        let next = monitor.currentMeetingID
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(monitor.isRunning)
        XCTAssertFalse(monitor.isFinishing)
        XCTAssertEqual(monitor.currentMeetingID, next)
        XCTAssertNil(monitor.finishedMeetingID)
        XCTAssertNil(monitor.noticeMessage, "nothing to say about a meeting nobody is waiting for")
    }
}
