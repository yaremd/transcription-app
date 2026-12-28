import XCTest
@testable import Seal

/// The notes on their way to somebody else: what is in them, and how they
/// look in a mail, a document or on paper.
final class SharingTests: XCTestCase {

    private func meeting(notes: String = "", yours: [String] = [], steps: [ActionItem] = []) -> Meeting {
        var meeting = Meeting(title: "Pilot", date: Date(timeIntervalSince1970: 1_800_000_000), duration: 600, language: "english",
                              lines: [StoredLine(speaker: "Others", text: "Hello")], notes: notes)
        meeting.noteBlocks = yours.isEmpty ? nil : yours.map { NoteBlock(text: $0, at: meeting.date) }
        meeting.actionItems = steps.isEmpty ? nil : steps
        return meeting
    }

    func testYourLinesThenTheNotesThenTheSteps() {
        let shared = meeting(notes: "\n## Decisions\n- Ship on Friday\n", yours: ["They like it", "- in May"],
                             steps: [ActionItem(text: "You: send the deck"), ActionItem(text: "Dana: book the room", done: true)])
            .notesToShare(userName: "Dmytro")
        XCTAssertEqual(shared, """
            They like it
            - in May

            ## Decisions
            - Ship on Friday

            ### Next steps
            - [ ] Dmytro: Send the deck
            - [x] Dana: book the room
            """)
    }

    func testNobodyIsNamedWhenYourNameIsntKnown() {
        let shared = meeting(steps: [ActionItem(text: "send the deck")]).notesToShare(userName: "")
        XCTAssertEqual(shared, "### Next steps\n- [ ] send the deck")
    }

    func testWhatIsOnlyForYouStaysHere() {
        let shared = meeting(yours: ["☆ Seal's own mark", "★", "★ the budget", "[ ] a step", "- ", "  "]).notesToShare(userName: "")
        XCTAssertEqual(shared, "★ the budget", "a step is under the next steps, and an empty mark says nothing to others")
    }

    func testNothingToShareIsNothing() {
        XCTAssertEqual(meeting(notes: " \n").notesToShare(userName: "Dmytro"), "")
    }

    // MARK: As HTML

    func testListsAreListsAndHeadingsAreHeadings() {
        XCTAssertEqual(NotesHTML.body("# Pilot\nIt goes on.\n\n## Decisions\n- Ship\n  - on Friday\n- Tell Dana\n1. One\n2. Two"),
                       "<h1>Pilot</h1><p>It goes on.</p><h2>Decisions</h2>"
                       + "<ul><li>Ship<ul><li>on Friday</li></ul></li><li>Tell Dana</li></ul>"
                       + "<ol><li>One</li><li>Two</li></ol>")
    }

    func testWordsKeepTheirWeightAndCantBeMarkup() {
        XCTAssertEqual(NotesHTML.body("- **Dana**: price < 5 & *terms*"),
                       "<ul><li><b>Dana</b>: price &lt; 5 &amp; <i>terms</i></li></ul>")
    }

    func testStepsHaveABox() {
        XCTAssertEqual(NotesHTML.body("- [ ] Send\n- [x] Book"), "<ul><li>☐ Send</li><li>☑ Book</li></ul>")
    }

    func testAListThatStartsDeepIsStillClosed() {
        let html = NotesHTML.body("    - deep\n- top")
        XCTAssertEqual(html.components(separatedBy: "<ul>").count, html.components(separatedBy: "</ul>").count)
        XCTAssertEqual(html.components(separatedBy: "<li>").count, html.components(separatedBy: "</li>").count)
    }

    func testCopyPutsBothOnTheClipboard() {
        MeetingExporter.copyNotes(meeting(notes: "- Ship on Friday"))
        XCTAssertNotEqual(NSPasteboard.seal.name, .general, "tests leave the Mac's clipboard alone")
        XCTAssertEqual(NSPasteboard.seal.string(forType: .string), "# Pilot\n\n- Ship on Friday")
        XCTAssertEqual(NSPasteboard.seal.string(forType: .html)?.contains("<li>Ship on Friday</li>"), true)
    }

    // MARK: On paper

    func testPrintedLines() {
        XCTAssertEqual(NotesLine("- Ship").printed, "•  Ship")
        XCTAssertEqual(NotesLine("  - on **Friday**").printed, "    •  on Friday")
        XCTAssertEqual(NotesLine("2. Two").printed, "2. Two")
        XCTAssertEqual(NotesLine("- [ ] Send").printed, "☐ Send")
        XCTAssertEqual(NotesLine("### Next steps").printed, "Next steps")
        XCTAssertEqual(NotesLine("It goes on.").printed, "It goes on.")
    }

    func testAFollowUpHasNoBlanksToFillIn() {
        XCTAssertEqual(NotesGenerator.withoutBlanks("Hi Priya,\n\n- [draft] goes to legal\n\nBest,\n[Your Name]\n"),
                       "Hi Priya,\n\n- [draft] goes to legal\n\nBest,")
    }

    /// The follow-up is copied into an email, where asterisks stay asterisks.
    func testAnEmailHasNoMarksInIt() {
        XCTAssertEqual(NotesLine.printed("Subject: Pilot\n\nHi Dana,\n\n**Decided:**\n- Ship on *Friday*\n\nBest,\nAlex"),
                       "Subject: Pilot\n\nHi Dana,\n\nDecided:\n•  Ship on Friday\n\nBest,\nAlex")
    }
}
