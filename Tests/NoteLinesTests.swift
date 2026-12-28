import XCTest
@testable import Seal

/// Typing your own lines: what Return, Delete, a pasted list and a typed "- "
/// do to them, on a saved page and in the line under the others.
final class NoteLinesTests: XCTestCase {

    private let noon = Date(timeIntervalSince1970: 1_800_000_000)

    private func lines(_ texts: String...) -> [NoteBlock] {
        texts.enumerated().map { NoteBlock(text: $1, at: noon.addingTimeInterval(Double($0) * 60)) }
    }

    private func texts(_ lines: [NoteBlock]) -> [String] { lines.map(\.text) }

    // MARK: Marks

    func testATypedDashBecomesADot() {
        var notes = lines("")
        XCTAssertEqual(notes.type("- pricing", in: notes[0].id), "pricing")
        XCTAssertEqual(texts(notes), ["- pricing"])
    }

    func testADashOnALineWithADotDoesntMakeTwo() {
        var notes = lines("- pricing")
        XCTAssertEqual(notes.type("- pricing", in: notes[0].id), "pricing")
        XCTAssertEqual(texts(notes), ["- pricing"])
    }

    func testOtherDotsAreDotsToo() {
        for typed in ["* pricing", "• pricing", "– pricing"] {
            var notes = lines("")
            XCTAssertEqual(notes.type(typed, in: notes[0].id), "pricing", typed)
            XCTAssertEqual(texts(notes), ["- pricing"], typed)
        }
    }

    func testBracketsBecomeACircle() {
        var notes = lines("- call Anna")
        XCTAssertEqual(notes.type("[] call Anna", in: notes[0].id), "call Anna")
        guard case .task(let done, let words) = NoteMark.parse(notes[0].text) else { return XCTFail("not a step") }
        XCTAssertFalse(done)
        XCTAssertEqual(words, "call Anna")
    }

    func testAStarStaysAStarWhateverIsTypedOnIt() {
        var notes = lines("★")
        XCTAssertEqual(notes.type("- the budget", in: notes[0].id), "- the budget")
        XCTAssertEqual(texts(notes), ["★ - the budget"])
        XCTAssertTrue(NoteMark.parse(notes[0].text).isStar)
    }

    func testAMarkSurvivesHavingNoWords() {
        for line in ["- ", "[ ] ", "★", "☆"] {
            let mark = NoteMark.parse(line)
            XCTAssertEqual(mark.words, "", line)
            if case .plain = NoteMark.parse(mark.marking("")) { XCTFail("\(line) lost its mark") }
            XCTAssertEqual(NoteMark.parse(mark.marking("a word")).words, "a word", line)
        }
    }

    // MARK: Return

    func testReturnAtTheEndGoesOnWithTheList() {
        var notes = lines("- one", "- two")
        guard case .split(let stays, let landing)? = notes.enter("one", "", in: notes[0].id) else { return XCTFail() }
        XCTAssertEqual(stays, "one")
        XCTAssertEqual(texts(notes), ["- one", "- ", "- two"])
        XCTAssertEqual(landing, LineLanding(line: notes[1].id, place: .start))
        XCTAssertEqual(notes[1].at, notes[0].at, "a new line belongs to the moment of the one it was opened from")
    }

    func testReturnInTheMiddleTakesTheRestToTheNextLine() {
        var notes = lines("They want it in May")
        guard case .split(let stays, _)? = notes.enter("They want it", "in May", in: notes[0].id) else { return XCTFail() }
        XCTAssertEqual(stays, "They want it")
        XCTAssertEqual(texts(notes), ["They want it", "in May"])
    }

    func testReturnAtTheStartOpensALineOverIt() {
        var notes = lines("- one")
        let id = notes[0].id
        guard case .split(let stays, let landing)? = notes.enter("", "one", in: id) else { return XCTFail() }
        XCTAssertNil(stays, "the line keeps its words")
        XCTAssertEqual(texts(notes), ["- ", "- one"])
        XCTAssertEqual(notes[1].id, id)
        XCTAssertEqual(landing.line, notes[0].id)
    }

    func testReturnOnAnEmptyDotEndsTheListAndThenTheTyping() {
        var notes = lines("- one", "- ")
        XCTAssertEqual(notes.enter("", "", in: notes[1].id), .unmarked)
        XCTAssertEqual(texts(notes), ["- one", ""])
        XCTAssertEqual(notes.enter("", "", in: notes[1].id), .ended)
        XCTAssertEqual(texts(notes), ["- one", ""])
    }

    func testAListDoesntGoOnWithAnotherStar() {
        var notes = lines("★ the budget")
        _ = notes.enter("the budget", "", in: notes[0].id)
        XCTAssertEqual(texts(notes), ["★ the budget", ""])
    }

    func testANewStepAfterADoneOneIsStillToDo() {
        var notes = lines("[x] send the deck")
        _ = notes.enter("send the deck", "", in: notes[0].id)
        XCTAssertFalse(NoteMark.parse(notes[1].text).isDone)
    }

    func testReturnOnALineThatIsGoneDoesNothing() {
        var notes = lines("one")
        XCTAssertNil(notes.enter("a", "b", in: UUID()))
        XCTAssertEqual(texts(notes), ["one"])
    }

    // MARK: Pasting

    func testAPastedListComesInAsLines() {
        var notes = lines("")
        let (stays, landing) = notes.paste("", ["one", "• two", "* three", "- four"], "", in: notes[0].id)
        XCTAssertEqual(stays, "one")
        XCTAssertEqual(texts(notes), ["one", "- two", "- three", "- four"])
        XCTAssertEqual(landing, LineLanding(line: notes[3].id, place: .at(4)))
    }

    func testPastedLinesWithoutMarksTakeTheLinesOwn() {
        var notes = lines("- first")
        _ = notes.paste("first", ["", "second", "third"].filter { !$0.isEmpty }, "", in: notes[0].id)
        XCTAssertEqual(texts(notes), ["- firstsecond", "- third"])
    }

    func testWhatWasAfterTheCursorComesAfterWhatWasPasted() {
        var notes = lines("start end")
        let (stays, landing) = notes.paste("start ", ["a", "b"], "end", in: notes[0].id)
        XCTAssertEqual(stays, "start a")
        XCTAssertEqual(texts(notes), ["start a", "bend"])
        XCTAssertEqual(landing?.place, .at(1), "the cursor stands after what was pasted, not after the rest")
    }

    func testADotPastedIntoTheMiddleOfALineIsNotKept() {
        var notes = lines("start end")
        let (stays, _) = notes.paste("start ", ["- a", "- b"], "end", in: notes[0].id)
        XCTAssertEqual(stays, "start a")
        XCTAssertEqual(texts(notes), ["start a", "- bend"])
    }

    func testOneLinePastedIsNotAList() {
        var notes = lines("a b")
        let (stays, landing) = notes.paste("a ", ["c"], "b", in: notes[0].id)
        XCTAssertEqual(stays, "a cb")
        XCTAssertNil(landing)
        XCTAssertEqual(notes.count, 1)
    }

    // MARK: Delete at the start of a line

    func testDeleteTakesTheMarkAwayFirst() {
        var notes = lines("one", "- two")
        let (done, landing) = notes.join(notes[1].id, shows: { _ in true })
        XCTAssertTrue(done)
        XCTAssertNil(landing)
        XCTAssertEqual(texts(notes), ["one", "two"])
    }

    func testDeleteJoinsALineToTheOneAbove() {
        for above in ["- one", "- one "] {
            var notes = lines(above, "two")
            let first = notes[0].id
            let (done, landing) = notes.join(notes[1].id, shows: { _ in true })
            XCTAssertTrue(done)
            XCTAssertEqual(texts(notes), ["- one two"], "two lines are two thoughts, not one word")
            XCTAssertEqual(landing, LineLanding(line: first, place: .at(4)), "where the two were joined")
        }
    }

    func testReturnAndThenDeleteChangeNothing() {
        var notes = lines("They want it in May")
        guard case .split(_, let landing)? = notes.enter("They want it", "in May", in: notes[0].id) else { return XCTFail() }
        _ = notes.join(landing.line, shows: { _ in true })
        XCTAssertEqual(texts(notes), ["They want it in May"])
    }

    func testALineJoinedToAnEmptyStarIsItsReason() {
        var notes = lines("★", "the budget")
        let (_, landing) = notes.join(notes[1].id, shows: { _ in true })
        XCTAssertEqual(texts(notes), ["★ the budget"])
        XCTAssertEqual(landing?.place, .at(0))
    }

    func testTheFirstLineHasNothingToJoin() {
        var notes = lines("one", "two")
        let (done, landing) = notes.join(notes[0].id, shows: { _ in true })
        XCTAssertFalse(done)
        XCTAssertNil(landing)
        XCTAssertEqual(texts(notes), ["one", "two"])
    }

    func testALineShownElsewhereIsNotTheOneAbove() {
        var notes = lines("one", "[ ] a step", "two")
        let first = notes[0].id
        let shows: (NoteBlock) -> Bool = { if case .task = NoteMark.parse($0.text) { false } else { true } }
        let (_, landing) = notes.join(notes[2].id, shows: shows)
        XCTAssertEqual(landing?.line, first)
        XCTAssertEqual(texts(notes), ["one two", "[ ] a step"])
    }

    func testAnEmptyLineAtTheEndLandsOnTheOneAbove() {
        var notes = lines("one")
        let landing = notes.append("", before: notes.endIndex, shows: { _ in true })
        XCTAssertEqual(landing, LineLanding(line: notes[0].id, place: .end))
        XCTAssertEqual(texts(notes), ["one"])
    }

    // MARK: Leaving a line

    func testAnEmptyLineGoesWhenTheCursorDoes() {
        var notes = lines("one", "- ", "  ")
        for id in notes.map(\.id) { notes.settle(id) }
        XCTAssertEqual(texts(notes), ["one"])
    }

    func testAStarWithoutWordsStays() {
        var notes = lines("★", "☆")
        for id in notes.map(\.id) { notes.settle(id) }
        XCTAssertEqual(texts(notes), ["★", "☆"])
    }

    // MARK: The line under the others

    private func draft(_ text: String) -> LiveDraft {
        let draft = LiveDraft()
        draft.text = text
        return draft
    }

    func testTheDraftIsKeptTidyAndLeftEmpty() {
        let draft = draft("  []  call Anna ")
        XCTAssertEqual(draft.take(), "[ ] call Anna")
        XCTAssertEqual(draft.text, "")
    }

    func testThereIsNothingToKeepInAnEmptyDraft() {
        for text in ["", "   ", "- ", "[] ", "[ ] "] { XCTAssertNil(draft(text).take(), "“\(text)”") }
        XCTAssertEqual(draft("★").take(), "★", "a star says something without words")
    }

    func testReturnInTheDraftKeepsTheLineAndGoesOnWithTheList() {
        let draft = draft("- one two")
        var kept: [String?] = []
        XCTAssertEqual(draft.enter("one", "two") { kept.append(draft.take()) }, "two")
        XCTAssertEqual(kept, ["- one"])
        XCTAssertEqual(draft.text, "- two")
    }

    func testReturnOnAnEmptyDraftEndsTheList() {
        let draft = draft("- ")
        var kept = 0
        XCTAssertEqual(draft.enter("", "") { kept += 1 }, "")
        XCTAssertEqual(kept, 0)
        XCTAssertEqual(draft.text, "")
    }

    func testAListPastedInTheDraftLeavesTheLastLineInIt() {
        let draft = draft("- ")
        var kept: [String?] = []
        let stays = draft.paste("", ["one", "[ ] two", "three"], " more") { kept.append(draft.take()) }
        XCTAssertEqual(kept, ["- one", "[ ] two"])
        XCTAssertEqual(draft.text, "- three more")
        XCTAssertEqual(stays, "three more")
    }

    func testDeleteAtTheStartOfTheDraft() {
        let draft = draft("- one")
        XCTAssertTrue(draft.join { _ in XCTFail("only the mark goes"); return false })
        XCTAssertEqual(draft.text, "one")
        XCTAssertFalse(draft.join { _ in false }, "nothing above to join")
        XCTAssertEqual(draft.text, "one")
        var joined = ""
        XCTAssertTrue(draft.join { joined = $0; return true })
        XCTAssertEqual(joined, "one")
        XCTAssertEqual(draft.text, "")
    }

    func testAnEmptyDraftIsStillAPlainLine() {
        let draft = draft("")
        XCTAssertEqual(draft.type("hello"), "hello")
        XCTAssertEqual(draft.type("[] hello"), "hello")
        XCTAssertEqual(draft.text, "[ ] hello")
    }
}
