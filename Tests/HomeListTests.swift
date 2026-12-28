import XCTest
@testable import Seal

/// The home page's list: which day a meeting belongs to, who the row names,
/// what a search finds, and whose next steps count as yours to do.
final class HomeListTests: XCTestCase {

    private let british = Locale(identifier: "en_GB")
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Kyiv")!
        return calendar
    }()

    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 11, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func meeting(_ title: String = "Weekly", on date: Date? = nil, minutes: Double = 28,
                         lines: [(String, String)] = [], notes: String = "", names: [String: String]? = nil,
                         invited: [String]? = nil, folder: String? = nil, tags: [String]? = nil,
                         steps: [String] = []) -> Meeting {
        var meeting = Meeting(title: title, date: date ?? at(2026, 11, 17), duration: minutes * 60, language: "english",
                              lines: lines.map { StoredLine(speaker: $0.0, text: $0.1) }, notes: notes)
        meeting.speakerNames = names
        meeting.calendarAttendees = invited
        meeting.folder = folder
        meeting.tags = tags
        meeting.actionItems = steps.isEmpty ? nil : steps.map { ActionItem(text: $0) }
        return meeting
    }

    // MARK: Days

    func testMeetingsAreGroupedByDayNewestFirst() {
        let early = meeting("Early", on: at(2026, 11, 17, 9)), late = meeting("Late", on: at(2026, 11, 17, 16))
        let before = meeting("Before", on: at(2026, 11, 13))
        let days = HomeList.days([early, before, late], calendar: calendar)
        XCTAssertEqual(days.map { $0.meetings.map(\.title) }, [["Late", "Early"], ["Before"]])
    }

    func testDaysAreNamedTheWayPeopleSayThem() {
        let now = at(2026, 11, 17, 14)
        func title(_ date: Date) -> String {
            HomeList.title(of: date, now: now, calendar: calendar, locale: british)
        }
        XCTAssertEqual(title(at(2026, 11, 17, 0, 5)), "Today")
        XCTAssertEqual(title(at(2026, 11, 16, 23, 55)), "Yesterday")
        XCTAssertEqual(title(at(2026, 11, 13)), "Friday 13 November")
        XCTAssertTrue(title(at(2025, 11, 13)).contains("2025"), "another year says which")
    }

    func testLengthNeverReadsAsNothing() {
        XCTAssertEqual(HomeList.length(8), "1 min")
        XCTAssertEqual(HomeList.length(28 * 60 + 20), "28 min")
        XCTAssertEqual(HomeList.length(3600), "1 h")
        XCTAssertEqual(HomeList.length(65 * 60), "1 h 5 min")
    }

    // MARK: People

    func testNamedVoicesComeBeforeTheInviteList() {
        let named = meeting(names: ["S2": "Marcus", "S1": "Dana", "S10": "Leo", "You": "Dmytro"], invited: ["Somebody Else"])
        XCTAssertEqual(HomeList.people(in: named), ["Dana", "Marcus", "Leo"])
        XCTAssertEqual(HomeList.people(in: meeting(names: ["Others": "Dana"])), ["Dana"])
    }

    func testTheInviteListLeavesYouOutAndReadsAddresses() {
        let invited = meeting(invited: ["Dmytro Yaremchuk", "dana.reyes@northwind.com", "Marcus", "marcus"])
        XCTAssertEqual(HomeList.people(in: invited, userName: "Dmytro"), ["Dana Reyes", "Marcus"])
        // Declining the suggested names is not a name.
        XCTAssertEqual(HomeList.people(in: meeting(names: [:], invited: ["Ana"])), ["Ana"])
    }

    func testAShortUserNameIsNotEverybodyWhoseNameStartsLikeIt() {
        XCTAssertFalse(HomeList.isUser("Danabelle", userName: "Dana"))
        XCTAssertTrue(HomeList.isUser("Dana Reyes", userName: "dana"))
        XCTAssertFalse(HomeList.isUser("Dana", userName: ""))
    }

    func testTheLineUnderATitle() {
        XCTAssertEqual(HomeList.subline(meeting(names: ["Others": "Dana"])), "Dana · 28 min")
        XCTAssertEqual(HomeList.subline(meeting(notes: "## Summary\nThe pilot goes on.")), "28 min · The pilot goes on.")
        // An unnamed meeting's title is already its preview: not twice.
        XCTAssertEqual(HomeList.subline(meeting(Meeting.defaultTitle, notes: "The pilot goes on.")), "28 min")
        XCTAssertEqual(HomeList.brief(["A", "B", "C", "D"]), "A, B, C, D")
        XCTAssertEqual(HomeList.brief(["A", "B", "C", "D", "E"]), "A, B, C and 2 more")
    }

    func testAPageSaysWhenHowLongAndWho() {
        let meta = HomeList.meta(meeting(names: ["Others": "Dana"]), now: at(2026, 11, 17, 14), calendar: calendar, locale: british)
        XCTAssertEqual(meta, "Today, 11:00 · 28 min · Dana")
    }

    // MARK: Finding

    func testASearchShowsTheLineThatMatched() throws {
        let one = meeting("Weekly", lines: [("Others", "The pilot starts on Monday.")])
        let two = meeting("Planning", lines: [("You", "Nothing about it.")])
        let found = HomeList.find("PILOT", in: [one, two])
        XCTAssertEqual(found.map(\.meeting.title), ["Weekly"])
        let hit = try XCTUnwrap(found.first), line = try XCTUnwrap(hit.line), match = try XCTUnwrap(hit.match)
        XCTAssertEqual(line, "Others: The pilot starts on Monday.")
        XCTAssertEqual(line[match], "pilot")
    }

    func testATitleOrAPersonMatchesWithoutALine() {
        let one = meeting("Pilot review", lines: [("Others", "The pilot starts.")])
        XCTAssertNil(HomeList.find("pilot", in: [one]).first?.line)
        XCTAssertEqual(HomeList.find("dana", in: [meeting(names: ["S1": "Dana"])]).count, 1)
        XCTAssertTrue(HomeList.find("dana", in: [meeting()]).isEmpty)
    }

    func testEveryWordHasToBeSomewhere() {
        let one = meeting(lines: [("Others", "The pilot starts on Monday."), ("You", "Then the budget.")])
        XCTAssertEqual(HomeList.find("budget pilot", in: [one]).count, 1)
        XCTAssertTrue(HomeList.find("budget hiring", in: [one]).isEmpty)
    }

    func testALongLineIsCutAroundTheMatch() {
        let text = String(repeating: "word ", count: 40) + "the pilot goes ahead"
        let (line, match) = HomeList.clip(text, around: text.range(of: "pilot")!)
        XCTAssertTrue(line.hasPrefix("…word"), line)
        XCTAssertEqual(line[match], "pilot")
        XCTAssertLessThan(line.distance(from: line.startIndex, to: match.lowerBound), 40)
        // A match near the start needs no cutting.
        let short = "The pilot goes ahead"
        XCTAssertEqual(HomeList.clip(short, around: short.range(of: "pilot")!).0, short)
        // One enormous word has no edge to cut at, and must not hang or trap.
        let wall = String(repeating: "я", count: 300) + "pilot"
        let cut = HomeList.clip(wall, around: wall.range(of: "pilot")!)
        XCTAssertEqual(cut.0[cut.1], "pilot")
    }

    func testNarrowingByFolderPersonAndTag() {
        let one = meeting("One", names: ["S1": "Dana"], folder: "Northwind", tags: ["Pilot"])
        let two = meeting("Two", names: ["S1": "Marcus"], folder: "Hiring")
        func titles(_ narrowing: HomeList.Narrowing) -> [String] {
            HomeList.find("", in: [one, two], narrowedTo: narrowing).map(\.meeting.title)
        }
        XCTAssertEqual(titles(.init()).count, 2)
        XCTAssertEqual(titles(.init(folder: "Northwind")), ["One"])
        XCTAssertEqual(titles(.init(person: "Marcus")), ["Two"])
        XCTAssertEqual(titles(.init(tag: "pilot")), ["One"])
        XCTAssertEqual(HomeList.folders([one, two]), ["Hiring", "Northwind"])
        XCTAssertEqual(HomeList.everyone([one, two], userName: ""), ["Dana", "Marcus"])
    }

    // MARK: Whose step it is

    private func step(_ text: String, in meeting: Meeting? = nil, userName: String = "Dmytro") -> HomeList.Step {
        HomeList.step(ActionItem(text: text), in: meeting, userName: userName)
    }

    func testAStepWithANameAndAColonIsTheirs() {
        XCTAssertEqual(step("Dana: send the deck").owner, "Dana")
        XCTAssertEqual(step("Dana: send the deck").text, "send the deck")
        XCTAssertEqual(step("Anna-Maria O'Neil: book the room").owner, "Anna-Maria O'Neil")
        XCTAssertEqual(step("**Марко:** надіслати план").owner, "Марко")
    }

    func testYourOwnStepsAreYours() {
        for text in ["Send the deck", "You: send the deck", "Me: send the deck", "Dmytro: send the deck", "Dmytro Yaremchuk: send the deck"] {
            XCTAssertNil(step(text).owner, text)
            XCTAssertEqual(step(text).text, "Send the deck", text)
        }
    }

    func testAColonAloneDoesNotNameAnybody() {
        for text in ["Note: the deck is late", "Deadline: Friday", "Call at 10:30", "Read this: https://example.com",
                     "Ask finance about three things: price, terms, dates", "Follow up: pricing", "Dana:"] {
            XCTAssertNil(step(text).owner, text)
            XCTAssertEqual(step(text).text, text, text)
        }
    }

    func testTheTranscriptsLabelsBecomeTheNamesTheyGoBy() {
        let named = meeting(names: ["S1": "Dana"])
        XCTAssertEqual(step("S1: send the deck", in: named).owner, "Dana")
        XCTAssertEqual(step("Speaker 1: send the deck", in: named).owner, "Dana")
        XCTAssertEqual(step("S2: send the deck", in: named).owner, "Speaker 2")
    }

    func testToDoHoldsYourOpenStepsOnly() {
        var one = meeting("One", steps: ["Send the deck", "Dana: book the room"])
        one.actionItems?.append(ActionItem(text: "Pay the invoice", done: true))
        let done = one.actionItems![2].id
        let two = meeting("Two", steps: ["Marcus: call the bank"])
        XCTAssertEqual(HomeList.todo([one, two]).map { $0.steps.map(\.text) }, [["Send the deck"]])
        XCTAssertEqual(HomeList.todo([one], keeping: [done]).first?.steps.count, 2, "just ticked stays in place")
        XCTAssertEqual(HomeList.todo([one], showDone: true).first?.steps.count, 2)
    }
}
