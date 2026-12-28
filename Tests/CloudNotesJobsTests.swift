import XCTest
@testable import Seal

/// Every job the model does for a meeting — notes, a title, speaker names, a
/// reshape, a follow-up, action items, an Ask answer — run through each
/// external AI: Claude's own protocol, and the OpenAI-style one that OpenAI,
/// Gemini and a custom endpoint share. The services are stubbed; the point is
/// that the same prompt reaches each one in its own shape and the reply comes
/// back the same way whichever answered.
final class CloudNotesJobsTests: XCTestCase {
    private let transcript = """
    PARTICIPANTS: You = Dmytro
    INVITED (from calendar): Daniel, Olena

    You: Let's move the launch to Thursday.
    On screen: Q3 launch plan — owner: Daniel
    S1: Fine, I'll tell marketing today.
    """

    private var generator: NotesGenerator!

    override func setUp() {
        CloudStub.reset()
        generator = NotesGenerator(cloud: CloudStub.client())
    }

    private var everyProvider: [CloudConnection] { AIProvider.allCases.map { CloudConnection.test($0) } }

    func testEveryProviderWritesNotesAndStreamsThemIn() async throws {
        for connection in everyProvider {
            CloudStub.reset()
            CloudStub.queue(connection.reply("## Summary\n", "Launch moves to Thursday.\n\n", "## Decisions\n- Thursday"))
            let partials = Collected<String>()
            let notes = try await generator.generate(
                transcript: transcript, userNotes: "★ IMPORTANT: launch date", template: .general,
                languageHint: "English", backend: .cloud(connection), onPartial: { partials.add($0) })

            XCTAssertEqual(notes, "## Summary\nLaunch moves to Thursday.\n\n## Decisions\n- Thursday", "\(connection.provider)")
            XCTAssertEqual(partials.values.count, 3, "\(connection.provider): the notes appear as they are written")
            XCTAssertEqual(partials.values.last, notes)

            let sent = try XCTUnwrap(CloudStub.seen.first)
            XCTAssertEqual(CloudStub.seen.count, 1, "\(connection.provider)")
            XCTAssertTrue(sent.system.contains("You are a meeting-notes assistant"), "\(connection.provider)")
            XCTAssertTrue(sent.system.contains("## Summary\n## Key points\n## Decisions"), "the template's sections are asked for")
            XCTAssertTrue(sent.system.contains("Write everything in English"))
            XCTAssertTrue(sent.user.hasPrefix("TRANSCRIPT:\n\(transcript)"), "\(connection.provider)")
            XCTAssertTrue(sent.user.hasSuffix("USER NOTES:\n★ IMPORTANT: launch date"), "the user's own notes go with the transcript")
            XCTAssertEqual(sent.json["model"] as? String, connection.model)
        }
    }

    func testEveryProviderNamesTheMeeting() async throws {
        for connection in everyProvider {
            CloudStub.reset()
            CloudStub.queue(connection.reply("**\"Launch moved ", "to Thursday.\"**\n", "(a short title)"))
            let title = try await generator.suggestTitle(transcript: transcript, languageHint: "English",
                                                         backend: .cloud(connection))
            XCTAssertEqual(title, "Launch moved to Thursday", "\(connection.provider): first line, without quotes, bold or the full stop")
            XCTAssertTrue(CloudStub.seen.first?.system.contains("reply with ONLY a short title") == true)
        }
    }

    func testEveryProviderSuggestsSpeakerNames() async throws {
        for connection in everyProvider {
            CloudStub.reset()
            CloudStub.queue(connection.reply("You: Dmytro\n", "Others: Daniel"))
            let names = try await generator.suggestSpeakerNames(transcript: transcript, backend: .cloud(connection))
            XCTAssertEqual(names, ["You": "Dmytro", "Others": "Daniel"], "\(connection.provider)")
        }
    }

    func testEveryProviderReshapesNotes() async throws {
        for connection in everyProvider {
            CloudStub.reset()
            CloudStub.queue(connection.reply("- Launch: Thursday"))
            let notes = try await generator.reshape(currentNotes: "## Summary\nLaunch moves to Thursday.",
                                                    transcript: transcript, instruction: "Make it shorter",
                                                    languageHint: "English", backend: .cloud(connection))
            XCTAssertEqual(notes, "- Launch: Thursday", "\(connection.provider)")
            let sent = try XCTUnwrap(CloudStub.seen.first)
            XCTAssertTrue(sent.user.contains("CURRENT NOTES:\n## Summary\nLaunch moves to Thursday."))
            XCTAssertTrue(sent.user.hasSuffix("INSTRUCTION: Make it shorter"))
        }
    }

    func testEveryProviderDraftsAFollowUp() async throws {
        for connection in everyProvider {
            CloudStub.reset()
            CloudStub.queue(connection.reply("Hi Daniel,\n\n", "We agreed to launch on Thursday.\n\nDmytro"))
            let draft = try await generator.draftFollowUp(transcript: transcript, notes: "Launch: Thursday",
                                                          languageHint: "English", backend: .cloud(connection))
            XCTAssertEqual(draft, "Hi Daniel,\n\nWe agreed to launch on Thursday.\n\nDmytro", "\(connection.provider)")
            let sent = try XCTUnwrap(CloudStub.seen.first)
            XCTAssertTrue(sent.system.contains("follow-up email"))
            XCTAssertTrue(sent.user.hasSuffix("NOTES:\nLaunch: Thursday"))
        }
    }

    func testEveryProviderFindsActionItems() async throws {
        for connection in everyProvider {
            CloudStub.reset()
            CloudStub.queue(connection.reply("- Daniel: tell marketing today\n", "2. Dmytro: update the launch plan\n", "NONE"))
            let items = try await generator.extractActionItems(transcript: transcript, notes: "",
                                                               languageHint: "English", backend: .cloud(connection))
            XCTAssertEqual(items, ["Daniel: tell marketing today", "Dmytro: update the launch plan"], "\(connection.provider)")
        }
    }

    func testEveryProviderAnswersAskAsAStream() async throws {
        let lines = [AskTranscriptFeed.Line(id: UUID(), label: "[00:05] You", text: "Let's move the launch to Thursday.")]
        for connection in everyProvider {
            CloudStub.reset()
            CloudStub.queue(connection.reply("The launch ", "moved to ", "Thursday."))
            let stream = try await generator.ask(
                question: "When is the launch?", meetingID: UUID(), lines: lines, transcriptText: transcript,
                participants: "PARTICIPANTS: You = Dmytro", languageHint: "English", backend: .cloud(connection),
                documents: [AskDocument(name: "plan.pdf", text: "Launch plan v2")])
            var pieces: [String] = []
            for try await piece in stream { pieces.append(piece) }
            XCTAssertEqual(pieces, ["The launch ", "moved to ", "Thursday."], "\(connection.provider): the answer arrives in pieces, not in one")

            let sent = try XCTUnwrap(CloudStub.seen.first)
            XCTAssertTrue(sent.system.contains("You answer questions about a meeting"))
            XCTAssertTrue(sent.system.hasSuffix("PARTICIPANTS: You = Dmytro"))
            XCTAssertTrue(sent.user.hasPrefix("TRANSCRIPT:\n\(transcript)"), "an external AI is sent the whole transcript")
            XCTAssertTrue(sent.user.contains("ATTACHED \"plan.pdf\":\nLaunch plan v2"), "an attached file goes as its text")
            XCTAssertTrue(sent.user.hasSuffix("QUESTION: When is the launch?"))
        }
    }

    func testAFailedAskSurfacesAsAFailureOnTheStream() async throws {
        let connection = CloudConnection.test(.claude)
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.text(["Half an ans"]) + ClaudeStream.stop("refusal")))
        let stream = try await generator.ask(question: "What was said?", meetingID: UUID(), lines: [],
                                             transcriptText: transcript, participants: nil,
                                             languageHint: "English", backend: .cloud(connection))
        var pieces: [String] = []
        do {
            for try await piece in stream { pieces.append(piece) }
            XCTFail("a refusal must end the stream with a failure")
        } catch let failure as CloudFailure {
            XCTAssertEqual(pieces, ["Half an ans"])
            XCTAssertEqual(failure.kind, .refused)
            XCTAssertTrue(failure.discardsPartial, "the half answer is not kept")
        }
    }

    func testATitleTheModelLeavesEmptyIsAFailureNotABlankTitle() async {
        let connection = CloudConnection.test(.openAI)
        CloudStub.queue(connection.reply("\"\"\n"))
        do {
            _ = try await generator.suggestTitle(transcript: transcript, languageHint: "English", backend: .cloud(connection))
            XCTFail("no usable title must throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no usable title"), error.localizedDescription)
        }
    }

    func testNotesAreNotPaidForTwice() async throws {
        // The on-device model's stray-script check rewrites notes once. An
        // external AI is asked exactly once, whatever the notes contain.
        let connection = CloudConnection.test(.claude)
        CloudStub.queue(connection.reply("## Summary\n会議は木曜日に延期されました。"))
        let notes = try await generator.generate(transcript: transcript, userNotes: "", template: .general,
                                                 languageHint: "English", backend: .cloud(connection))
        XCTAssertTrue(notes.contains("木曜日"))
        XCTAssertEqual(CloudStub.seen.count, 1)
    }

    func testWhatIsSentIsTextAndNothingElse() async throws {
        // The promise in Settings: only text goes out. Every job's request
        // body is the model, the prompt's two strings, and request options.
        for connection in everyProvider {
            CloudStub.reset()
            CloudStub.queue(connection.reply("ok"))
            _ = try await generator.generate(transcript: transcript, userNotes: "", template: .general,
                                             languageHint: "English", backend: .cloud(connection))
            let sent = try XCTUnwrap(CloudStub.seen.first)
            for message in sent.messages {
                XCTAssertTrue(message["content"] is String, "\(connection.provider): no image, audio or file block")
            }
            let body = String(decoding: sent.body, as: UTF8.self)
            for marker in ["image_url", "input_audio", "\"image\"", "\"audio\"", "base64"] {
                XCTAssertFalse(body.contains(marker), "\(connection.provider): \(marker)")
            }
        }
    }

    func testTheBackendSaysWhoIsWriting() {
        XCTAssertEqual(NotesBackend.localEmbedded(model: "m").label, "on-device AI")
        XCTAssertFalse(NotesBackend.localEmbedded(model: "m").isCloud)
        XCTAssertEqual(NotesBackend.cloud(.test(.claude)).label, "Claude")
        XCTAssertEqual(NotesBackend.cloud(.test(.gemini)).label, "Gemini")
        XCTAssertEqual(NotesBackend.cloud(.test(.custom, baseURL: "https://api.groq.com/openai/v1")).label, "groq.com")
        XCTAssertTrue(NotesBackend.cloud(.test(.custom)).isCloud)
    }
}

/// When the external AI fails at an Ask answer, the Mac's own model is
/// offered for the same question instead of a dead end.
@MainActor
final class AskFallbackTests: XCTestCase {
    private let meeting = UUID()
    private let line = AskTranscriptFeed.Line(id: UUID(), label: "[00:05] You", text: "Launch on Thursday.")

    override func setUp() async throws {
        CloudStub.reset()
        AskStore.shared.threads[meeting] = nil
        AskSession.makeGenerator = { NotesGenerator(cloud: CloudStub.client()) }
    }

    override func tearDown() async throws {
        AskSession.makeGenerator = { NotesGenerator() }
        AskStore.shared.threads[meeting] = nil
    }

    /// `onDevice` stands in for the Mac's model: a second stubbed service, so
    /// the fallback can be followed without loading four gigabytes.
    private func context(onDevice: CloudConnection = .test(.custom)) -> AskContext {
        let line = line
        return AskContext(meetingID: meeting, live: false, languageHint: "English",
                          backend: .cloud(.test(.claude)), onDeviceBackend: .cloud(onDevice),
                          lines: { [line] }, transcriptText: { "You: Launch on Thursday." }, participants: { nil })
    }

    private func settle() async {
        for _ in 0..<400 where AskStore.shared.busy.contains(meeting) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private var thread: [AskMessage] { AskStore.shared.threads[meeting] ?? [] }

    func testAnAnswerStreamsIntoTheThread() async {
        CloudStub.queue(ClaudeStream.reply("On ", "Thursday."))
        AskSession.ask("When is the launch?", context: context())
        await settle()
        XCTAssertEqual(thread.map(\.text), ["When is the launch?", "On Thursday."])
        XCTAssertFalse(thread.last?.offersOnDevice ?? true)
        XCTAssertFalse(thread.last?.streaming ?? true)
    }

    func testAFailedAnswerOffersTheMacInstead() async throws {
        try XCTSkipUnless(MLXEngine.isSupported, "the offer only exists where the on-device model can run")
        CloudStub.queue(ClaudeStream.error("authentication_error", "invalid x-api-key", status: 401))
        AskSession.ask("When is the launch?", context: context())
        await settle()
        XCTAssertEqual(thread.count, 2)
        XCTAssertEqual(thread.last?.text, "Claude didn't accept the API key. Check it in Settings → Notes.")
        XCTAssertTrue(thread.last?.offersOnDevice ?? false)
    }

    func testARefusedAnswerDropsItsHalfSentence() async {
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.text(["The launch is on Thu"]) + ClaudeStream.stop("refusal")))
        AskSession.ask("When is the launch?", context: context())
        await settle()
        XCTAssertFalse(thread.last?.text.contains("The launch is on Thu") ?? true, "a refused reply's partial text is not an answer")
        XCTAssertTrue(thread.last?.text.hasPrefix("Claude declined") ?? false)
    }

    func testAnInterruptedAnswerKeepsWhatArrivedAndSaysWhy() async {
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.text(["The launch is on Thursday"])))
        AskSession.ask("When is the launch?", context: context())
        await settle()
        XCTAssertTrue(thread.last?.text.hasPrefix("The launch is on Thursday\n\n") ?? false)
        XCTAssertTrue(thread.last?.text.contains("dropped before it finished") ?? false)
    }

    func testAnsweringOnTheMacReplacesTheFailureAndAsksTheSameQuestion() async throws {
        try XCTSkipUnless(MLXEngine.isSupported, "the offer only exists where the on-device model can run")
        CloudStub.queue(ClaudeStream.error("overloaded_error", "Overloaded", status: 529),
                        ClaudeStream.error("overloaded_error", "Overloaded", status: 529))
        AskSession.ask("When is the launch?", context: context())
        await settle()
        XCTAssertTrue(thread.last?.offersOnDevice ?? false)

        CloudStub.queue(ChatStream.reply("On Thursday."))
        AskSession.answerOnDevice(context: context())
        await settle()
        XCTAssertEqual(thread.map(\.text), ["When is the launch?", "On Thursday."],
                       "the question is asked once; the failed answer makes way for the new one")
        XCTAssertFalse(thread.last?.offersOnDevice ?? true)
        let retry = try XCTUnwrap(CloudStub.seen.last)
        XCTAssertEqual(retry.url, "http://localhost:11434/v1/chat/completions", "the retry went to the stand-in for the Mac's model")
        XCTAssertTrue(retry.user.hasSuffix("QUESTION: When is the launch?"))
    }

    func testThereIsNothingToRetryAfterAGoodAnswer() async {
        CloudStub.queue(ClaudeStream.reply("On Thursday."))
        AskSession.ask("When is the launch?", context: context())
        await settle()
        AskSession.answerOnDevice(context: context())
        await settle()
        XCTAssertEqual(thread.count, 2)
        XCTAssertEqual(CloudStub.seen.count, 1)
    }
}
