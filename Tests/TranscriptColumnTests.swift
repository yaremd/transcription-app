import XCTest
@testable import Seal

/// Where the slides go between the lines, which line a moment falls on, and
/// which line a star belongs to.
final class TranscriptColumnTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func said(_ text: String, at seconds: Double?) -> TranscriptItem {
        TranscriptItem(id: UUID(), speaker: "Others", text: text, at: seconds.map(start.addingTimeInterval), isYou: false,
                       voiceIndex: nil, voice: nil, live: false)
    }

    private func slide(at seconds: Double) -> ScreenFrame {
        ScreenFrame(at: start.addingTimeInterval(seconds), text: "slide \(Int(seconds))", fileName: "\(seconds).heic")
    }

    private func merged(_ lines: [TranscriptItem], _ slides: [ScreenFrame]) -> [String] {
        TranscriptItem.merging(lines, frames: slides) { URL(fileURLWithPath: "/tmp/\($0.fileName)") }.map(\.text)
    }

    func testASlideComesBeforeWhatWasSaidAboutIt() {
        let lines = [said("one", at: 0), said("two", at: 10), said("three", at: 20)]
        XCTAssertEqual(merged(lines, [slide(at: 25), slide(at: 10), slide(at: 4)]),
                       ["one", "slide 4", "slide 10", "two", "three", "slide 25"])
    }

    func testSlidesWithoutWordsAndWordsWithoutTimes() {
        XCTAssertEqual(merged([], [slide(at: 4)]), ["slide 4"])
        XCTAssertEqual(merged([said("one", at: nil), said("two", at: nil)], [slide(at: 4)]), ["one", "two", "slide 4"])
    }

    func testAMomentFallsOnTheLineThatWasBeingSaid() {
        let moments = TranscriptMoments(items: [said("one", at: 0), said("two", at: 10), said("three", at: 20)])
        XCTAssertEqual(moments.index(at: start.addingTimeInterval(-5)), 0)
        XCTAssertEqual(moments.index(at: start.addingTimeInterval(10)), 1)
        XCTAssertEqual(moments.index(at: start.addingTimeInterval(19)), 1)
        XCTAssertEqual(moments.index(at: start.addingTimeInterval(500)), 2)
        XCTAssertNil(TranscriptMoments(items: []).index(at: start))
    }

    func testLinesFromBeforeTimesWereKeptAreSpreadOverTheMeeting() {
        let moments = TranscriptMoments(items: (0..<5).map { said("\($0)", at: nil) }, start: start, duration: 40)
        XCTAssertEqual(moments.time(0), start)
        XCTAssertEqual(moments.time(4), start.addingTimeInterval(40))
        XCTAssertEqual(moments.index(at: start.addingTimeInterval(21)), 2)
        XCTAssertNil(TranscriptMoments(items: [said("one", at: nil)]).time(0))
    }

    func testTheLinesAroundAMomentLightUp() {
        let lines = [said("one", at: 0), said("two", at: 4), said("three", at: 20)]
        let moments = TranscriptMoments(items: lines)
        XCTAssertEqual(moments.around(0), [lines[0].id, lines[1].id])
        XCTAssertEqual(moments.around(2), [lines[2].id])
    }

    func testAStarBelongsToTheLineBeingSaidAndYoursWins() {
        let lines = [said("one", at: 0), said("two", at: 10)]
        let seals = NoteBlock(text: "☆ a decision", at: start.addingTimeInterval(11))
        let yours = NoteBlock(text: "★", at: start.addingTimeInterval(14))
        let note = NoteBlock(text: "plain", at: start)
        let moments = TranscriptMoments(items: lines)
        XCTAssertEqual(moments.stars([seals, note]), [lines[1].id: seals])
        XCTAssertEqual(moments.stars([yours, seals]), [lines[1].id: yours])
        XCTAssertEqual(moments.stars([seals, yours]), [lines[1].id: yours])
    }

    func testTheNamesStripIsAsWideAsItsLongestNameWithinReason() {
        XCTAssertEqual(TranscriptColumn.lead(for: ["You"]), Theme.pageLead)
        XCTAssertEqual(TranscriptColumn.lead(for: ["Somebody With A Very Long Name Indeed"]), 116)
        XCTAssertGreaterThan(TranscriptColumn.lead(for: ["Anastasia"]), TranscriptColumn.lead(for: ["Ana"]))
    }
}
