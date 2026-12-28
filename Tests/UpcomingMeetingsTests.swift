import XCTest
@testable import Seal

/// What is left of the day in the calendar, and what you typed for a meeting
/// before it began.
@MainActor
final class UpcomingMeetingsTests: XCTestCase {

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Kyiv")!
        return calendar
    }()
    private var noon: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12))! }
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ahead-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func event(_ title: String, in minutes: Double, for length: Double = 30, allDay: Bool = false,
                       declined: Bool = false, people: [String] = [], id: String? = nil) -> CalendarContext.Candidate {
        let start = noon.addingTimeInterval(minutes * 60)
        var event = CalendarContext.Candidate(title: title, start: start, end: start.addingTimeInterval(length * 60),
                                              isAllDay: allDay, attendees: people, id: id ?? title)
        event.declined = declined
        return event
    }

    private func upcoming(_ events: [CalendarContext.Candidate], recorded: [Meeting] = []) -> [UpcomingMeeting] {
        UpcomingMeetings.upcoming(from: events, at: noon, recorded: recorded, calendar: calendar)
    }

    // MARK: Which events are meetings still ahead

    func testTheDaysMeetingsSoonestFirst() {
        let found = upcoming([event("Late", in: 240), event("Soon", in: 15), event("Tomorrow", in: 60 * 24)])
        XCTAssertEqual(found.map(\.title), ["Soon", "Late"])
    }

    func testAllDayDeclinedAndNamelessEventsAreNotMeetings() {
        let found = upcoming([event("Holiday", in: 10, allDay: true), event("Not mine", in: 10, declined: true),
                              event("  ", in: 10), event("Mine", in: 10)])
        XCTAssertEqual(found.map(\.title), ["Mine"])
    }

    func testAMeetingThatHasJustStartedIsStillOffered() {
        XCTAssertEqual(upcoming([event("Started", in: -9)]).count, 1)
        XCTAssertEqual(upcoming([event("Long ago", in: -11)]).count, 0)
        XCTAssertEqual(upcoming([event("Over", in: -9, for: 5)]).count, 0)
    }

    func testARecordedMeetingIsNotAheadAnyMore() {
        var meeting = Meeting(title: "Anything", date: noon.addingTimeInterval(-4 * 60), duration: 60, language: "auto", lines: [], notes: "")
        meeting.calendarTitle = "Weekly"
        XCTAssertEqual(upcoming([event("Weekly", in: -5)], recorded: [meeting]).count, 0)
        XCTAssertEqual(upcoming([event("Weekly", in: 180)], recorded: [meeting]).count, 1, "the same name later today is another meeting")
    }

    // MARK: How soon

    func testHowSoonIsSaidInMinutes() {
        func soon(_ minutes: Double) -> UpcomingMeeting { upcoming([event("A", in: minutes)])[0] }
        XCTAssertEqual(soon(24.5).startsIn(noon), "in 25 min")
        XCTAssertNil(soon(90).startsIn(noon), "the time at the start of its row says enough")
        XCTAssertEqual(soon(-3).startsIn(noon), "now")
        XCTAssertEqual(soon(4).startsInWords(noon), "Starts in 4 min")
        XCTAssertEqual(soon(0).startsInWords(noon), "Starting now")
        XCTAssertEqual(soon(-3).startsInWords(noon), "Started 3 min ago")
        XCTAssertTrue(soon(5).isSoon(noon))
        XCTAssertFalse(soon(6).isSoon(noon))
    }

    // MARK: What you typed for it

    private var file: URL { folder.appendingPathComponent("ahead.json") }

    func testLinesTypedAheadAreKeptUntilTheMeetingTakesThem() {
        let meeting = upcoming([event("Weekly", in: 30)])[0]
        let ahead = AheadNotes(file: file)
        ahead.set(["Ask about May", "  "], for: meeting)
        XCTAssertEqual(AheadNotes(file: file).lines(for: meeting), ["Ask about May"], "read back by the next launch")
        XCTAssertEqual(ahead.take(meeting.id), ["Ask about May"])
        XCTAssertEqual(ahead.take(meeting.id), [])
        XCTAssertEqual(AheadNotes(file: file).entries.count, 0)
    }

    func testClearedLinesLeaveNothingBehind() {
        let meeting = upcoming([event("Weekly", in: 30)])[0]
        let ahead = AheadNotes(file: file)
        ahead.set(["Ask about May"], for: meeting)
        ahead.set([], for: meeting)
        XCTAssertTrue(ahead.entries.isEmpty)
        XCTAssertTrue(AheadNotes(file: file).entries.isEmpty)
    }

    func testLinesForAMeetingThatWasNeverRecordedGoToTheLibrary() throws {
        let store = MeetingStore(directory: folder.appendingPathComponent("Meetings"))
        let meeting = upcoming([event("Weekly", in: 30, people: ["Anna"])])[0]
        let ahead = AheadNotes(file: file)
        ahead.set(["Ask about May", "- the price"], for: meeting)

        ahead.settle(at: meeting.end.addingTimeInterval(59 * 60), into: store)
        XCTAssertEqual(store.meetings.count, 0, "it may still be going on")
        ahead.settle(at: meeting.end.addingTimeInterval(61 * 60), into: store)
        ahead.settle(at: meeting.end.addingTimeInterval(62 * 60), into: store)

        let saved = try XCTUnwrap(store.meetings.first)
        XCTAssertEqual(store.meetings.count, 1)
        XCTAssertEqual(saved.title, "Weekly")
        XCTAssertEqual(saved.date.timeIntervalSince1970, meeting.start.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(saved.yourLines.map(\.text), ["Ask about May", "- the price"])
        XCTAssertEqual(saved.calendarAttendees, ["Anna"])
        XCTAssertTrue(ahead.entries.isEmpty)
    }
}
