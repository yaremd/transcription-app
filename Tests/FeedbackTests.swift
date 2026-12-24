import XCTest
@testable import Seal

/// Seal asks one question, once. These pin down when, and what an answer puts
/// in the email.
final class FeedbackTests: XCTestCase {

    private func meeting(minutes: Double = 20, lines: Int = 3) -> Meeting {
        Meeting(title: "Budget review with Priya", date: Date(timeIntervalSince1970: 1_780_000_000),
                duration: minutes * 60, language: "en",
                lines: (0..<lines).map { _ in StoredLine(speaker: "Others", text: "The number is secret.") },
                notes: "Confidential notes")
    }

    private func asks(_ meetings: [Meeting], answered: Bool = false,
                      onboarded: Bool = true, recording: Bool = false) -> Bool {
        Feedback.shouldAsk(meetings: meetings, answered: answered,
                           onboarded: onboarded, recording: recording)
    }

    func testItAsksAfterTheThirdMeetingAndNotBefore() {
        XCTAssertFalse(asks([]))
        XCTAssertFalse(asks([meeting(), meeting()]))
        XCTAssertTrue(asks([meeting(), meeting(), meeting()]))
        XCTAssertTrue(asks((0..<40).map { _ in meeting() }), "people who already use Seal are asked too")
    }

    func testTryingTheButtonIsNotAMeeting() {
        XCTAssertFalse(asks([meeting(), meeting(), meeting(minutes: 0.3)]))
        XCTAssertFalse(asks([meeting(), meeting(), meeting(lines: 0)]))
    }

    func testItNeverAsksTwiceOrAtABadMoment() {
        let three = [meeting(), meeting(), meeting()]
        XCTAssertFalse(asks(three, answered: true))
        XCTAssertFalse(asks(three, onboarded: false))
        XCTAssertFalse(asks(three, recording: true))
    }

    func testTheEmailCarriesOnlyTheVersions() {
        let note = Feedback.note(Self.environment)
        XCTAssertTrue(note.contains("Seal 1.7 (32)"))
        XCTAssertTrue(note.contains("macOS 26.1.0"))
        XCTAssertFalse(note.contains("Mac15,7"), "the Mac's model isn't needed to say it works")
        XCTAssertEqual(Feedback.subject(Self.environment), "Seal feedback (1.7)")
    }

    /// Without a mail client the text has to survive the trip through a URL.
    func testTheMailtoFallbackKeepsTheWholeText() throws {
        let body = "Works & works: 100% + \"fine\"\nДякую"
        let url = try XCTUnwrap(DeveloperMail.mailto(subject: "Seal feedback (1.7)", body: body))
        XCTAssertEqual(url.scheme, "mailto")
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "subject" }?.value, "Seal feedback (1.7)")
        XCTAssertEqual(items.first { $0.name == "body" }?.value, body)
    }

    // MARK: - A report about no recording in particular

    func testAReportNeedsNoMeeting() {
        let report = ProblemReport.text(
            description: "it never hears the other side", meeting: nil, diagnostics: nil,
            environment: Self.environment, attachingLog: false)
        XCTAssertTrue(report.contains("it never hears the other side"))
        XCTAssertTrue(report.contains("Seal in general"))
        XCTAssertTrue(report.contains("1.7 (32)"))
        XCTAssertFalse(report.contains("No diagnostics log"), "there is no recording to be missing one")
        XCTAssertTrue(report.contains("No transcript text is included"))
    }

    /// Picking a recording in the sheet must not put its name in the report.
    func testAReportAboutAMeetingDoesNotNameIt() {
        let report = ProblemReport.text(
            description: "", meeting: meeting(), diagnostics: nil,
            environment: Self.environment, attachingLog: false)
        for secret in ["Budget", "Priya", "secret", "Confidential"] {
            XCTAssertFalse(report.contains(secret), "\"\(secret)\" must not be in the report")
        }
    }

    private static let environment = ProblemReport.Environment(
        appVersion: "1.7", build: "32", system: "macOS 26.1.0",
        hardware: "Mac15,7 (Apple silicon)", memoryGB: 18)
}
