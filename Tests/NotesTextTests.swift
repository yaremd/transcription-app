import XCTest
@testable import Seal

/// The notes typed on the page: what is saved is the same Markdown that came
/// in, except where somebody changed it.
@MainActor
final class NotesTextTests: XCTestCase {

    private let written = """
        ## Summary
        The pilot goes on until **March**, with two more teams.

        ## Decisions
        - Ship on Friday
          - not before noon
        - Tell *Dana*

        ## Open questions
        1. Who pays
        2. `SSO` or not

        Thanks everyone.
        """

    private func page(_ notes: String, generated: String? = nil, fallback: NotesProvenance.Source = .ai) -> NotesTextView {
        let view = NotesTextView.make()
        view.isEditable = true
        view.load(notes, generated: generated, fallback: fallback)
        return view
    }

    /// Puts the cursor right after some words.
    private func put(_ view: NotesTextView, after words: String) {
        let found = (view.string as NSString).range(of: words)
        XCTAssertNotEqual(found.location, NSNotFound, words)
        view.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0))
    }

    private func type(_ text: String, on view: NotesTextView) {
        for letter in text { view.insertText(String(letter), replacementRange: view.selectedRange()) }
    }

    // MARK: Reading and saving

    func testNotesNobodyTouchedAreSavedExactlyAsTheyCame() {
        XCTAssertEqual(page(written, generated: written).markdown, written)
        for notes in ["", "One line", "- a\n- b", "# Title\nText", "- a\n\nText under a list", "Text\n\nMore text", "* star\n* two"] {
            XCTAssertEqual(page(notes, fallback: .human).markdown, notes)
        }
    }

    func testTheMarksAreShownAsWhatTheyMean() {
        let words = page(written, generated: written).string
        XCTAssertFalse(words.contains("#") || words.contains("- ") || words.contains("**") || words.contains("`"), words)
        XCTAssertFalse(words.contains("Summary"), "what stands first under the title is the summary")
        XCTAssertTrue(words.hasPrefix("The pilot goes on"))
        XCTAssertTrue(words.contains("Decisions\nShip on Friday\nnot before noon"))
    }

    func testAHeadingOfYourOwnIsNotHidden() {
        XCTAssertTrue(page("## My heading\nText", fallback: .human).string.hasPrefix("My heading"))
    }

    func testOnlyTheChangedLineIsWrittenAgain() {
        let view = page(written, generated: written)
        put(view, after: "Ship on Friday")
        type(" morning", on: view)
        XCTAssertEqual(view.markdown, written.replacingOccurrences(of: "Ship on Friday", with: "Ship on Friday morning"))
        XCTAssertEqual(NotesProvenance.classify(notes: view.markdown, generated: written, fallback: .ai)
            .filter { $0.source == .human }.map(\.text), ["- Ship on Friday morning"])
    }

    func testAChangedLineKeepsItsBoldWords() {
        let view = page(written, generated: written)
        put(view, after: "two more teams")
        type(" now", on: view)
        XCTAssertTrue(view.markdown.contains("The pilot goes on until **March**, with two more teams now."), view.markdown)
    }

    // MARK: Typing

    func testATypedDashIsADotAndReturnGoesOn() {
        let view = page("", fallback: .human)
        type("- one", on: view)
        view.insertNewline(nil)
        type("two", on: view)
        XCTAssertEqual(view.string, "one\ntwo")
        XCTAssertEqual(view.markdown, "- one\n- two")
    }

    func testReturnOnAnEmptyDotEndsTheList() {
        let view = page("- one", fallback: .human)
        put(view, after: "one")
        view.insertNewline(nil)
        view.insertNewline(nil)
        type("after", on: view)
        XCTAssertEqual(view.markdown, "- one\n\nafter")
    }

    func testNumbersCountOn() {
        let view = page("", fallback: .human)
        type("1. one", on: view)
        view.insertNewline(nil)
        type("two", on: view)
        XCTAssertEqual(view.markdown, "1. one\n2. two")
    }

    func testAHeadingIsOneLine() {
        let view = page("", fallback: .human)
        type("## Plan", on: view)
        view.insertNewline(nil)
        type("Text", on: view)
        XCTAssertEqual(view.string, "Plan\nText")
        XCTAssertEqual(view.markdown, "## Plan\n\nText")
    }

    func testTabMovesADotInAndBack() {
        let view = page("- one\n- two", fallback: .human)
        put(view, after: "two")
        view.insertTab(nil)
        XCTAssertEqual(view.markdown, "- one\n  - two")
        view.insertBacktab(nil)
        XCTAssertEqual(view.markdown, "- one\n- two")
    }

    func testDeleteAtTheStartOfADotMakesItAPlainLine() {
        let view = page("- one\n- two", fallback: .human)
        view.setSelectedRange(NSRange(location: 4, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(view.markdown, "- one\n\ntwo")
    }

    func testUndoBringsBackTheWordsAndTheMark() {
        let view = page("one", fallback: .human)
        view.undoManager?.groupsByEvent = false
        view.undoManager?.beginUndoGrouping()
        view.setSelectedRange(NSRange(location: 0, length: 0))
        type("- ", on: view)
        view.undoManager?.endUndoGrouping()
        XCTAssertEqual(view.markdown, "- one")
        view.undoManager?.undo()
        XCTAssertEqual(view.markdown, "one")
    }

    // MARK: Copying and pasting

    func testAListIsCopiedWithItsDotsAndPastedAsAList() {
        let view = page("- one\n- two\n\nplain", fallback: .human)
        view.selectAll(nil)
        view.copy(nil)
        XCTAssertEqual(NSPasteboard.seal.string(forType: .string), "- one\n- two\nplain")
        let other = page("", fallback: .human)
        other.paste(nil)
        XCTAssertEqual(other.string, "one\ntwo\nplain")
        XCTAssertTrue(other.markdown.hasPrefix("- one\n- two"), other.markdown)
    }

    func testAFewWordsAreCopiedAsWords() {
        let view = page("- one two", fallback: .human)
        view.setSelectedRange(NSRange(location: 0, length: 3))
        view.copy(nil)
        XCTAssertEqual(NSPasteboard.seal.string(forType: .string), "one")
    }
}
