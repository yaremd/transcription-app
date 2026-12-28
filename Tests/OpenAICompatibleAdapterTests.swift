import XCTest
@testable import Seal

/// OpenAI, Gemini (through Google's OpenAI-compatible mode) and any custom
/// endpoint share one protocol: `POST <base>/chat/completions`, streamed.
/// What differs is the address, whether a key is needed, and which optional
/// parameters each will take. All against a stub; nothing leaves the Mac.
final class OpenAICompatibleAdapterTests: XCTestCase {
    private let openAI = CloudConnection.test(.openAI)
    private let gemini = CloudConnection.test(.gemini)
    private let local = CloudConnection.test(.custom)
    private let prompt = LLMPrompt(system: "You write meeting notes.", user: "You: let's ship on Thursday")

    override func setUp() {
        CloudStub.reset()
    }

    // MARK: The request

    func testOpenAIGetsAStreamedChatCompletionWithNoTemperature() async throws {
        CloudStub.queue(ChatStream.reply("Ship on Thursday."))
        _ = try await CloudStub.client().complete(prompt, job: .document, over: openAI)

        let sent = try XCTUnwrap(CloudStub.seen.first)
        XCTAssertEqual(sent.url, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(sent.request.httpMethod, "POST")
        XCTAssertEqual(sent.header("Authorization"), "Bearer \(CloudConnection.testKey)")
        XCTAssertNil(sent.header("x-api-key"))
        let body = sent.json
        XCTAssertEqual(body["model"] as? String, "gpt-6-astra")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(sent.messages.map { $0["role"] as? String }, ["system", "user"])
        XCTAssertEqual(sent.system, "You write meeting notes.")
        XCTAssertEqual(sent.user, "You: let's ship on Thursday")
        // OpenAI's current models take only their own default; an output
        // limit is left to the model too.
        for unsent in ["temperature", "max_tokens", "max_completion_tokens"] {
            XCTAssertNil(body[unsent], "\(unsent) is not sent to OpenAI")
        }
        XCTAssertNil(body["reasoning_effort"], "notes get the model's own default effort")
    }

    func testGeminiGoesThroughGooglesOpenAICompatibleEndpoint() async throws {
        CloudStub.queue(ChatStream.reply("Ship on Thursday."))
        _ = try await CloudStub.client().complete(prompt, job: .document, over: gemini)

        let sent = try XCTUnwrap(CloudStub.seen.first)
        XCTAssertEqual(sent.url, "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        XCTAssertEqual(sent.header("Authorization"), "Bearer \(CloudConnection.testKey)")
        XCTAssertEqual(sent.json["model"] as? String, "gemini-3.8-flash")
        XCTAssertNil(sent.json["temperature"], "Google says to remove it for Gemini 3.6 and later")
    }

    func testACustomEndpointKeepsItsLowTemperatureAndNeedsNoKey() async throws {
        CloudStub.queue(ChatStream.reply("Ship on Thursday."))
        _ = try await CloudStub.client().complete(prompt, job: .quick, over: local)

        let sent = try XCTUnwrap(CloudStub.seen.first)
        XCTAssertEqual(sent.url, "http://localhost:11434/v1/chat/completions")
        XCTAssertNil(sent.header("Authorization"), "a local server is sent no key at all")
        XCTAssertEqual(sent.json["temperature"] as? Double, 0.2)
        XCTAssertEqual(sent.json["model"] as? String, "qwen2.5:7b")
        XCTAssertNil(sent.json["reasoning_effort"], "a custom server may be anything; it isn't asked")
    }

    func testACustomEndpointWithAKeySendsIt() async throws {
        CloudStub.queue(ChatStream.reply("ok"))
        let router = CloudConnection.test(.custom, model: "anthropic/claude-opus-5.5", key: "sk-or-v1-abc",
                                          baseURL: "https://openrouter.ai/api/v1/")
        _ = try await CloudStub.client().complete(prompt, job: .document, over: router)
        let sent = try XCTUnwrap(CloudStub.seen.first)
        XCTAssertEqual(sent.url, "https://openrouter.ai/api/v1/chat/completions", "a trailing slash doesn't double up")
        XCTAssertEqual(sent.header("Authorization"), "Bearer sk-or-v1-abc")
    }

    func testAnAddressPastedWithTheFullPathStillWorks() throws {
        let pasted = CloudConnection.test(.custom, baseURL: "http://localhost:1234/v1/chat/completions")
        let (request, _) = try CloudLLMClient.openAIRequest(prompt, job: .document, connection: pasted)
        XCTAssertEqual(request.url?.absoluteString, "http://localhost:1234/v1/chat/completions")
    }

    func testQuickAndWaitedOnJobsAskForLessThinking() throws {
        func effort(_ job: LLMJob, _ connection: CloudConnection) throws -> String? {
            let (request, _) = try CloudLLMClient.openAIRequest(prompt, job: job, connection: connection)
            return (try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])?["reasoning_effort"] as? String
        }
        XCTAssertEqual(try effort(.quick, openAI), "low")
        XCTAssertEqual(try effort(.interactive, openAI), "low")
        XCTAssertNil(try effort(.document, openAI))
        XCTAssertEqual(try effort(.interactive, gemini), "low")
        XCTAssertNil(try effort(.interactive, local))
    }

    func testAnAddressThatIsNotOneNeverSendsAnything() async {
        let nonsense = CloudConnection.test(.custom, baseURL: "not a url")
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: nonsense) }
        XCTAssertEqual(failure?.kind, .badEndpoint)
        XCTAssertTrue(CloudStub.seen.isEmpty)
    }

    // MARK: The streamed reply

    func testTextArrivesAsItIsWritten() async throws {
        CloudStub.queue(.events(
            [": keep-alive", ""]                                    // a comment some services send while thinking
            + ChatStream.lines(["## Summary\n", "Ship on ", "Thursday."], done: false)
            + [#"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","choices":[],"usage":{"total_tokens":42}}"#, "",
               "data: [DONE]", ""]))
        let partials = Collected<String>()
        let text = try await CloudStub.client().complete(prompt, job: .document, over: openAI,
                                                         onPartial: { partials.add($0) })
        XCTAssertEqual(text, "## Summary\nShip on Thursday.")
        XCTAssertEqual(partials.values, ["## Summary\n", "## Summary\nShip on ", "## Summary\nShip on Thursday."])
    }

    func testAModelsReasoningIsNotItsAnswer() async throws {
        // Some servers stream a reasoning field beside the content.
        CloudStub.queue(.events([
            ChatStream.chunk(["role": "assistant", "content": NSNull(), "reasoning": "Let me think about Thursday…"]), "",
            ChatStream.chunk(["content": "Thursday."]), "",
            ChatStream.chunk([:], finish: "stop"), "", "data: [DONE]", "",
        ]))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: local)
        XCTAssertEqual(text, "Thursday.")
    }

    func testChunksCutAcrossPacketsAreReadWhole() async throws {
        CloudStub.queue(ChatStream.reply("Зустріч у четвер — ", "домовились ✅").split(every: 5))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: gemini)
        XCTAssertEqual(text, "Зустріч у четвер — домовились ✅")
    }

    func testAServerThatAnswersInOnePieceIsStillRead() async throws {
        // `stream` ignored: a single JSON document comes back.
        CloudStub.queue(.json(["choices": [["index": 0, "finish_reason": "stop",
                                            "message": ["role": "assistant", "content": "Ship on Thursday."]]]]))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: local)
        XCTAssertEqual(text, "Ship on Thursday.")
    }

    // MARK: How the reply ended

    func testAReplyCutOffAtTheOutputLimitIsNotKept() async {
        CloudStub.queue(.events(ChatStream.lines(["## Summary\nThe team agr"], finish: "length")))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .truncated)
    }

    func testAFilteredReplyIsARefusal() async {
        CloudStub.queue(.events(ChatStream.lines([], finish: "content_filter")))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.gemini) }
        XCTAssertEqual(failure?.kind, .refused)
        XCTAssertTrue(failure?.message.hasPrefix("Gemini declined") == true, failure?.message ?? "")
    }

    func testARefusalInPlaceOfAnAnswerIsARefusal() async {
        CloudStub.queue(.events([
            ChatStream.chunk(["role": "assistant", "content": NSNull(), "refusal": "I can't help "]), "",
            ChatStream.chunk(["refusal": "with that."]), "",
            ChatStream.chunk([:], finish: "stop"), "", "data: [DONE]", "",
        ]))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .refused)
        XCTAssertTrue(failure?.message.contains("I can't help with that.") == true, failure?.message ?? "")
    }

    func testAHostedStreamThatJustStopsIsAnInterruption() async {
        CloudStub.queue(.events(ChatStream.lines(["Half a sen"], finish: nil, done: false)))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .interrupted)
    }

    func testALocalServerThatJustClosesIsTakenAtItsWord() async throws {
        CloudStub.queue(.events(ChatStream.lines(["A whole answer."], finish: nil, done: false)))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: local)
        XCTAssertEqual(text, "A whole answer.")
    }

    func testAnErrorAfterTheStreamOpenedIsReadForWhatItIs() async {
        CloudStub.queue(.events([
            ChatStream.chunk(["content": "Half"]), "",
            #"data: {"error": {"message": "Rate limit reached for requests", "type": "rate_limit_error"}}"#, "",
        ]))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .rateLimited)
    }

    func testAnEmptyReplyIsNotAnAnswer() async {
        CloudStub.queue(.events(ChatStream.lines(["  \n"])))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .unreadable)
    }

    // MARK: Errors, in plain words

    func testAWrongKey() async {
        CloudStub.queue(ChatStream.error("Incorrect API key provided: sk-test-****6789.", type: "invalid_request_error",
                                         code: "invalid_api_key", status: 401))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .badKey)
        XCTAssertEqual(failure?.message, "OpenAI didn't accept the API key. Check it in Settings → Notes.",
                       "a wrong key's echo is never repeated")
    }

    func testGoogleAnswersAWrongKeyWithA400AndAList() async {
        CloudStub.queue(.json([["error": ["code": 400, "message": "API key not valid. Please pass a valid API key.",
                                          "status": "INVALID_ARGUMENT"]]], status: 400))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.gemini) }
        XCTAssertEqual(failure?.kind, .badKey)
        XCTAssertEqual(CloudStub.seen.count, 1, "a wrong key is not a parameter problem: no second attempt")
    }

    func testAnEmptyBalanceArrivesAsA429AndIsStillNoCredit() async {
        CloudStub.queue(ChatStream.error("Your credit balance is exhausted.", type: "insufficient_quota",
                                         code: "credit_balance_exhausted", status: 429))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .noCredit)
        XCTAssertTrue(failure?.message.hasPrefix("Your OpenAI account is out of credit") == true, failure?.message ?? "")
    }

    func testASpendLimitIsNoCreditToo() async {
        CloudStub.queue(ChatStream.error("Project spend limit reached.", code: "project_spend_limit_exceeded", status: 429))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .noCredit)
    }

    func testAnOrdinaryRateLimit() async {
        CloudStub.queue(ChatStream.error("Rate limit reached for requests", type: "rate_limit_error", code: "slow_down", status: 429))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .rateLimited)
    }

    func testAModelThatDoesNotExist() async {
        CloudStub.queue(ChatStream.error("The model `gpt-9` does not exist or you do not have access to it.",
                                         type: "invalid_request_error", code: "model_not_found", status: 404))
        let wrong = CloudConnection.test(.openAI, model: "gpt-9")
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: wrong) }
        XCTAssertEqual(failure?.kind, .wrongModel)
        XCTAssertTrue(failure?.message.contains("“gpt-9”") == true, failure?.message ?? "")
    }

    func testALocalServerWithoutTheModel() async {
        CloudStub.queue(ChatStream.error("model 'llama9' not found", type: "api_error", status: 404))
        let wrong = CloudConnection.test(.custom, model: "llama9")
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: wrong) }
        XCTAssertEqual(failure?.kind, .wrongModel)
        XCTAssertEqual(failure?.message, "localhost has no model called “llama9”. Choose another model in Settings → Notes.")
    }

    func testACustomAddressWithTheWrongPath() async {
        CloudStub.queue(.text("404 page not found", status: 404))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.local) }
        XCTAssertEqual(failure?.kind, .unreachable)
        XCTAssertTrue(failure?.message.contains("Check the server address") == true, failure?.message ?? "")
    }

    func testALocalServerThatIsNotRunning() async {
        CloudStub.queue(.failing(.cannotConnectToHost))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.local) }
        XCTAssertEqual(failure?.kind, .unreachable)
        XCTAssertTrue(failure?.message.hasPrefix("Nothing answered at localhost.") == true, failure?.message ?? "")
    }

    func testAHostedServiceThatCannotBeReachedMeansTheMacIsOffline() async {
        CloudStub.queue(.failing(.cannotFindHost))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.gemini) }
        XCTAssertEqual(failure?.kind, .offline)
    }

    func testPlainHTTPToAnotherMachineIsExplained() async {
        CloudStub.queue(.failing(.appTransportSecurityRequiresSecureConnection))
        let remote = CloudConnection.test(.custom, baseURL: "http://192.0.2.10:8080/v1")
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: remote) }
        XCTAssertEqual(failure?.kind, .badEndpoint)
    }

    func testAnAnswerThatNeverComes() async {
        CloudStub.queue(.failing(.timedOut))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .timedOut)
    }

    func testAnHTMLErrorPageIsNotQuoted() async {
        CloudStub.queue(.text("<html><body><h1>502 Bad Gateway</h1></body></html>", status: 502),
                        .text("<html><body><h1>502 Bad Gateway</h1></body></html>", status: 502))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.openAI) }
        XCTAssertEqual(failure?.kind, .busy)
        XCTAssertFalse(failure?.message.contains("<html>") == true)
    }

    // MARK: Parameters a model may refuse

    func testATemperatureTheModelRefusesIsDroppedAndNotOfferedAgain() async throws {
        let client = CloudStub.client()
        CloudStub.queue(
            ChatStream.error("Unsupported value: 'temperature' does not support 0.2 with this model. Only the default (1) value is supported.",
                             type: "invalid_request_error", code: "unsupported_value", status: 400),
            ChatStream.reply("Notes."),
            ChatStream.reply("More notes."))
        let text = try await client.complete(prompt, job: .document, over: local)
        XCTAssertEqual(text, "Notes.")
        XCTAssertEqual(CloudStub.seen[0].json["temperature"] as? Double, 0.2)
        XCTAssertNil(CloudStub.seen[1].json["temperature"])

        _ = try await client.complete(prompt, job: .document, over: local)
        XCTAssertEqual(CloudStub.seen.count, 3)
        XCTAssertNil(CloudStub.seen[2].json["temperature"], "the model is not offered it again")
    }

    func testAnotherModelIsStillOfferedWhatOneRefused() async throws {
        let client = CloudStub.client()
        CloudStub.queue(ChatStream.error("temperature is not supported", status: 400), ChatStream.reply("a"), ChatStream.reply("b"))
        _ = try await client.complete(prompt, job: .document, over: local)
        _ = try await client.complete(prompt, job: .document, over: CloudConnection.test(.custom, model: "llama3"))
        XCTAssertEqual(CloudStub.seen[2].json["temperature"] as? Double, 0.2)
    }

    func testAModelThatWantsDeveloperInstructionsGetsThem() async throws {
        CloudStub.queue(
            ChatStream.error("Unsupported value: 'messages[0].role' does not support 'system' with this model.",
                             type: "invalid_request_error", status: 400),
            ChatStream.reply("Notes."))
        _ = try await CloudStub.client().complete(prompt, job: .document, over: openAI)
        XCTAssertEqual(CloudStub.seen[1].messages.map { $0["role"] as? String }, ["developer", "user"])
        XCTAssertEqual(CloudStub.seen[1].system, "You write meeting notes.", "the instructions themselves are unchanged")
    }

    func testAModelWithoutReasoningEffortIsAskedWithoutIt() async throws {
        CloudStub.queue(
            ChatStream.error("Unrecognized request argument supplied: reasoning_effort", type: "invalid_request_error", status: 400),
            ChatStream.reply("A title"))
        _ = try await CloudStub.client().complete(prompt, job: .quick, over: openAI)
        XCTAssertNil(CloudStub.seen[1].json["reasoning_effort"])
        XCTAssertEqual(CloudStub.seen[1].messages.first?["role"] as? String, "system", "only the parameter that was named is dropped")
    }

    // MARK: The model list

    func testTheModelListLeavesOutWhatDoesNotWriteText() async throws {
        CloudStub.queue(.json(["object": "list", "data": [
            ["id": "gpt-6-luna", "object": "model", "created": 1_780_000_000, "owned_by": "openai"],
            ["id": "gpt-6-astra", "object": "model", "created": 1_790_000_000, "owned_by": "openai"],
            ["id": "text-embedding-4-large", "object": "model", "created": 1_770_000_000, "owned_by": "openai"],
            ["id": "gpt-image-2", "object": "model", "created": 1_770_000_000, "owned_by": "openai"],
            ["id": "gpt-realtime-2", "object": "model", "created": 1_770_000_000, "owned_by": "openai"],
            ["id": "omni-moderation-latest", "object": "model", "created": 1_770_000_000, "owned_by": "openai"],
            ["id": "whisper-1", "object": "model", "created": 1_600_000_000, "owned_by": "openai"],
            ["id": "gpt-6.1-terra", "object": "model", "created": 1_795_000_000, "owned_by": "openai"],
        ]]))
        let models = try await CloudStub.client().models(for: openAI)
        XCTAssertEqual(models.map(\.id), ["gpt-6.1-terra", "gpt-6-astra", "gpt-6-luna"], "text models only, newest first")

        let sent = try XCTUnwrap(CloudStub.seen.first)
        XCTAssertEqual(sent.url, "https://api.openai.com/v1/models")
        XCTAssertEqual(sent.request.httpMethod, "GET")
        XCTAssertEqual(sent.header("Authorization"), "Bearer \(CloudConnection.testKey)")
    }

    func testGooglesModelIdsLoseTheirPrefix() async throws {
        CloudStub.queue(.json(["object": "list", "data": [
            ["id": "models/gemini-3.8-flash", "object": "model", "owned_by": "google"],
            ["id": "models/gemini-4-argon", "object": "model", "owned_by": "google"],
            ["id": "models/gemini-embedding-2", "object": "model", "owned_by": "google"],
            ["id": "models/veo-3.1-generate-preview", "object": "model", "owned_by": "google"],
            ["id": "models/gemini-3.8-flash-live", "object": "model", "owned_by": "google"],
        ]]))
        let models = try await CloudStub.client().models(for: gemini)
        XCTAssertEqual(models.map(\.id), ["gemini-3.8-flash", "gemini-4-argon"])
        XCTAssertEqual(CloudStub.seen.first?.url, "https://generativelanguage.googleapis.com/v1beta/openai/models")
    }

    func testALocalServersModelsAreListedWithoutAKey() async throws {
        CloudStub.queue(.json(["object": "list", "data": [
            ["id": "qwen2.5:7b", "object": "model", "created": 1_753_000_000, "owned_by": "library"],
            ["id": "nomic-embed-text:latest", "object": "model", "created": 1_753_000_001, "owned_by": "library"],
            ["id": "qwen2.5-7b-instruct", "object": "model", "created": 1_752_000_000, "owned_by": "library"],
        ]]))
        let models = try await CloudStub.client().models(for: CloudConnection.test(.custom, model: ""))
        XCTAssertEqual(models.map(\.id), ["qwen2.5:7b", "qwen2.5-7b-instruct"], "an instruct model is a chat model")
        XCTAssertNil(CloudStub.seen.first?.header("Authorization"))
    }

    func testAServerWithNoModelListSimplyHasNone() async {
        CloudStub.queue(.text("404 page not found", status: 404))
        let failure = await failureOf { _ = try await CloudStub.client().models(for: self.local) }
        XCTAssertNotNil(failure, "the caller falls back to a typed model id")
    }

    // MARK: Test connection

    func testTheConnectionTestSaysWhatIsWrong() async {
        func outcome(_ response: CloudStub.Response, over connection: CloudConnection) async -> CloudFailure.Kind? {
            CloudStub.reset()
            CloudStub.queue(response, response)
            if case .failed(let failure) = await CloudStub.client().test(connection) { return failure.kind }
            return nil
        }
        CloudStub.queue(ChatStream.reply("OK"))
        let fine = await CloudStub.client().test(openAI)
        XCTAssertEqual(fine, .connected)

        let badKey = await outcome(ChatStream.error("Incorrect API key provided", status: 401), over: openAI)
        XCTAssertEqual(badKey, .badKey)
        let noCredit = await outcome(ChatStream.error("Credit balance exhausted", code: "credit_balance_exhausted", status: 429), over: openAI)
        XCTAssertEqual(noCredit, .noCredit)
        let wrongModel = await outcome(ChatStream.error("models/gemini-9 is not found for API version v1beta", status: 404), over: gemini)
        XCTAssertEqual(wrongModel, .wrongModel)
        let offline = await outcome(.failing(.notConnectedToInternet), over: gemini)
        XCTAssertEqual(offline, .offline)
        let notRunning = await outcome(.failing(.cannotConnectToHost), over: local)
        XCTAssertEqual(notRunning, .unreachable)
    }
}
