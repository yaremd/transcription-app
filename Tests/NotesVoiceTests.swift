import XCTest
@testable import Seal

/// The notes are the user's own, not a log about "the user".
final class NotesVoiceTests: XCTestCase {

    private func meeting(names: [String: String]? = nil) -> Meeting {
        Meeting(title: "Pilot review", date: Date(), duration: 60, language: "en",
                lines: [StoredLine(speaker: "You", text: "Let's keep the rollout to support."),
                        StoredLine(speaker: "Others", text: "Agreed.")],
                notes: "", speakerNames: names)
    }

    func testThePromptNeverCallsAnyoneTheUser() {
        let prompt = NotesGenerator().buildPrompt(transcript: "You: hi", userNotes: "",
                                                  template: .general, language: "English")
        XCTAssertFalse(prompt.system.contains("the app's user"))
        XCTAssertTrue(prompt.system.contains("never as \"the user\""))
        XCTAssertTrue(prompt.system.contains("call people by the names the PARTICIPANTS header gives"))
    }

    func testTheUsersNameFromSettingsNamesYou() {
        let m = meeting()
        XCTAssertEqual(m.aiParticipants(userName: "Dmytro"), "PARTICIPANTS: You = Dmytro")
        XCTAssertTrue(m.aiTranscript(userName: "Dmytro").hasPrefix("PARTICIPANTS: You = Dmytro\n\nYou: "))
    }

    func testAConfirmedNameForYouOutranksSettings() {
        let m = meeting(names: ["You": "Dima", "Others": "Daniel"])
        XCTAssertEqual(m.aiParticipants(userName: "Dmytro"), "PARTICIPANTS: Others = Daniel; You = Dima")
    }

    func testNoNamesMeansNoHeader() {
        let m = meeting()
        XCTAssertNil(m.aiParticipants(userName: "   "))
        XCTAssertNil(m.aiParticipants(userName: nil))
        XCTAssertFalse(m.aiTranscript.contains("PARTICIPANTS"))
    }

    // MARK: Steps and follow-ups

    /// A small model hands an example in its instructions back as something
    /// that was said. All that may stand in quotes there is a word or a mark.
    func testTheInstructionsHoldNothingToCopy() {
        let writer = NotesGenerator()
        for prompt in [writer.stepsPrompt(language: "English"),
                       writer.followUpPrompt(sender: "Nora", names: ["Dana", "Marcus"], language: "English"),
                       writer.followUpPrompt(sender: "", names: [], language: "English")] {
            let quoted = prompt.matches(of: /"([^"]*)"/).map { String($0.1) }
            XCTAssertTrue(quoted.contains("You"))
            for phrase in quoted {
                XCTAssertLessThan(phrase.split(separator: " ").count, 2, phrase)
            }
        }
    }

    func testAFollowUpGreetsNobodyTheAppDoesNotKnow() {
        let writer = NotesGenerator()
        XCTAssertTrue(writer.followUpPrompt(sender: "Nora", names: ["Dana", "Marcus"], language: "English")
            .contains("a greeting to Dana and Marcus, "))
        XCTAssertTrue(writer.followUpPrompt(sender: "Nora", names: [], language: "English")
            .contains("a greeting that names nobody"))
    }

    func testNoneIsNoStep() {
        let writer = NotesGenerator()
        XCTAssertEqual(writer.steps(in: "NONE"), [])
        XCTAssertEqual(writer.steps(in: "You: NONE.\n1. Dana: Book the room\nnone\n\nMarcus:\n- Call back at 10:30"),
                       ["Dana: Book the room", "Call back at 10:30"])
    }

    func testTheNamedTranscriptHasNoLabelsOfOurs() {
        var m = Meeting(title: "Pilot review", date: Date(), duration: 60, language: "en",
                        lines: [StoredLine(speaker: "You", text: "Shall we?"),
                                StoredLine(speaker: "Others", text: "Yes.", voice: "S1"),
                                StoredLine(speaker: "Others", text: "Sure.", voice: "S2"),
                                StoredLine(speaker: "Others", text: "Hello?")],
                        notes: "", speakerNames: ["You": "Nora", "S1": "Dana"])
        XCTAssertEqual(m.namedTranscript, "You: Shall we?\nDana: Yes.\nSpeaker 2: Sure.\nOthers: Hello?")
        m.speakerNames = nil
        XCTAssertEqual(m.namedTranscript, "You: Shall we?\nSpeaker 1: Yes.\nSpeaker 2: Sure.\nOthers: Hello?")
    }

    // MARK: A model that is stuck

    func testAModelThatGoesInCirclesIsCutShort() {
        XCTAssertEqual(MLXEngine.beforeRepeating("Dana: Book\nTom: Call\nTom: Call\nTom: Call\nTom"), "Dana: Book\nTom: Call")
        XCTAssertEqual(MLXEngine.beforeRepeating("One\n\nTwo\n\nOne\n\nTwo\n\nOne\n\nTwo\n"), "One\n\nTwo")
        XCTAssertEqual(MLXEngine.beforeRepeating("A\nB\nC\nD\nA\nB\nC\nD\nA\nB\nC\nD\n"), "A\nB\nC\nD")
    }

    func testAnOrdinaryAnswerIsLeftAlone() {
        for text in ["", "\n\n\n\n", "Tom: Call\nTom: Call\nTom: Call", "Tom: Call\nTom: Call\nDana: Call\nTom: Call\n",
                     "## Decisions\n- One\n- Two\n\n## Next steps\n- One\n- Two\n"] {
            XCTAssertNil(MLXEngine.beforeRepeating(text), text)
        }
    }
}
