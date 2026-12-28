import XCTest
@testable import Seal

/// What the page changes in a saved meeting: your lines, the next steps, the
/// notes, the names and the stars.
final class MeetingEditsTests: XCTestCase {

    private func meeting(lines: [String] = [], notes: String = "", steps: [String] = []) -> Meeting {
        var meeting = Meeting(title: "Weekly", date: Date(timeIntervalSince1970: 1_800_000_000), duration: 600, language: "english",
                              lines: lines.map { StoredLine(speaker: "Others", text: $0) }, notes: notes)
        meeting.actionItems = steps.isEmpty ? nil : steps.map { ActionItem(text: $0) }
        return meeting
    }

    private func note(_ text: String) -> NoteBlock { NoteBlock(text: text, at: Date(timeIntervalSince1970: 1_800_000_060)) }

    private func steps(_ meeting: Meeting) -> [String] { (meeting.actionItems ?? []).map(\.text) }

    // MARK: Next steps

    func testFoundStepsAreAddedToTheOnesThere() {
        var one = meeting(steps: ["Send the deck"])
        one.actionItems?[0].done = true
        one.addSteps(["send the deck.", "You: Send the deck", "Dana: Book the room", "Dana: book the room!"], userName: "Dmytro")
        XCTAssertEqual(steps(one), ["Send the deck", "Dana: Book the room"])
        XCTAssertEqual(one.actionItems?.first?.done, true, "what was ticked stays ticked")
    }

    func testTheSameStepForTwoPeopleIsTwoSteps() {
        var one = meeting()
        one.addSteps(["Dana: check the price", "Marcus: check the terms"])
        XCTAssertEqual(steps(one).count, 2)
    }

    func testNoStepsIsNoList() {
        var one = meeting()
        one.addSteps([])
        XCTAssertNil(one.actionItems)
    }

    func testATakenOutStepTakesItsLineWithIt() throws {
        var one = meeting()
        one.setYourLines([note("They like it"), note("[ ] Send the deck"), note("[ ] Call Anna")])
        XCTAssertEqual(steps(one), ["Send the deck", "Call Anna"])
        one.removeStep(try XCTUnwrap(one.actionItems?.first).id)
        XCTAssertEqual(steps(one), ["Call Anna"])
        XCTAssertEqual(one.yourLines.map(\.text), ["They like it", "[ ] Call Anna"], "or it would come back")
        one.removeStep(try XCTUnwrap(one.actionItems?.first).id)
        XCTAssertNil(one.actionItems)
        one.removeStep(UUID())
        XCTAssertEqual(one.yourLines.map(\.text), ["They like it"])
    }

    // MARK: Your lines

    func testYourLinesAreAlsoWhatTheNotesWriterReads() {
        var one = meeting()
        one.setYourLines([note("Ask about May"), note("[x] Send the deck")])
        XCTAssertEqual(one.userNotes, "Ask about May\n[x] Send the deck")
        XCTAssertEqual(one.actionItems?.first?.done, true)
        one.setYourLines([])
        XCTAssertNil(one.noteBlocks)
        XCTAssertNil(one.userNotes)
    }

    func testNotesFromBeforeLinesHadMomentsAreStillYours() {
        var old = meeting()
        old.userNotes = "Ask about May\n\n  \n- the price"
        XCTAssertEqual(old.yourLines.map(\.text), ["Ask about May", "- the price"])
        XCTAssertEqual(old.yourLines.map(\.at), [old.date, old.date])
    }

    // MARK: The notes

    func testTheModelsVersionIsKeptTheFirstTimeYouChangeIt() {
        var one = meeting(lines: ["Hello"], notes: "- Ship on Friday")
        one.setNotes("- Ship on Thursday")
        one.setNotes("- Ship on Monday")
        XCTAssertEqual(one.notes, "- Ship on Monday")
        XCTAssertEqual(one.generatedNotes, "- Ship on Friday")
    }

    func testNotesTypedWithoutARecordingHaveNoModelsVersion() {
        var one = meeting(notes: "Mine")
        one.setNotes("Mine, longer")
        XCTAssertNil(one.generatedNotes)
    }

    func testAnAnswerPutIntoTheNotesIsStillSeals() {
        var one = meeting(lines: ["Hello"], notes: "- Ship on Friday\n")
        one.addSealsWords("Dana will send it.")
        XCTAssertEqual(one.notes, "- Ship on Friday\n\nDana will send it.")
        let sources = NotesProvenance.classify(notes: one.notes, generated: one.generatedNotes, fallback: .human).map(\.source)
        XCTAssertFalse(sources.contains(.human))

        var empty = meeting(lines: ["Hello"])
        empty.addSealsWords("Dana will send it.")
        XCTAssertEqual(empty.notes, "Dana will send it.")
    }

    func testAnAnswerDoesntClaimYourOwnLines() {
        var one = meeting(lines: ["Hello"], notes: "- Ship on Friday")
        one.setNotes("- Ship on Monday")
        one.addSealsWords("Dana will send it.")
        let sources = NotesProvenance.classify(notes: one.notes, generated: one.generatedNotes, fallback: .ai)
        XCTAssertEqual(sources.filter { $0.source == .human }.map(\.text), ["- Ship on Monday"])
    }

    // MARK: Names

    func testAVoiceGetsANameAndLosesIt() {
        var one = meeting(lines: ["Hello"])
        XCTAssertTrue(Meeting(title: " ", date: .now, duration: 0, language: "auto", lines: [], notes: "").isUnnamed)
        XCTAssertFalse(one.isUnnamed)
        one.name("Others", "Dana")
        XCTAssertEqual(one.displayName(for: "Others"), "Dana")
        one.name("Others", "")
        XCTAssertEqual(one.displayName(for: "Others"), "Others")
    }

    // MARK: Stars

    func testAClickOnAStar() {
        var lines = ["☆ a decision", "★ the budget", "★", "plain"].map(note)
        for star in lines { if star.text != "plain" { lines.toggleStar(star) } }
        XCTAssertEqual(lines.map(\.text), ["★ a decision", "the budget", "plain"],
                       "Seal's becomes yours; yours goes, and its words stay")
    }
}
