import XCTest
@testable import Seal

/// Claude is reached through Anthropic's Messages API, which is not
/// OpenAI-shaped: its own endpoint and headers, its own event stream, and a
/// stop reason that has to be read before the text is trusted. Everything
/// here runs against a stub; nothing leaves the Mac.
final class ClaudeAdapterTests: XCTestCase {
    private let claude = CloudConnection.test(.claude)
    private let prompt = LLMPrompt(system: "You write meeting notes.", user: "You: let's ship on Thursday")

    override func setUp() {
        CloudStub.reset()
    }

    // MARK: The request

    func testTheRequestIsAStreamedMessagesCallWithNoTemperature() async throws {
        CloudStub.queue(ClaudeStream.reply("Ship on Thursday."))
        _ = try await CloudStub.client().complete(prompt, job: .document, over: claude)

        let sent = try XCTUnwrap(CloudStub.seen.first)
        XCTAssertEqual(sent.url, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(sent.request.httpMethod, "POST")
        XCTAssertEqual(sent.header("x-api-key"), CloudConnection.testKey)
        XCTAssertEqual(sent.header("anthropic-version"), "2026-10-21")
        XCTAssertEqual(sent.header("content-type"), "application/json")
        XCTAssertNil(sent.header("Authorization"), "Claude's key goes in x-api-key, not a bearer token")

        let body = sent.json
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["max_tokens"] as? Int, 64_000)
        XCTAssertEqual(body["system"] as? String, "You write meeting notes.")
        XCTAssertEqual(sent.messages.count, 1)
        XCTAssertEqual(sent.messages.first?["role"] as? String, "user")
        XCTAssertEqual(sent.user, "You: let's ship on Thursday")
        // The current API version answers 400 to any of these, on every model.
        for rejected in ["temperature", "top_p", "top_k"] {
            XCTAssertNil(body[rejected], "\(rejected) must not be sent to Claude")
        }
        // Left out, each model uses its own thinking default; a setting is an
        // error on one model or another.
        XCTAssertNil(body["thinking"])
    }

    func testOnlyTextIsEverPutInARequest() async throws {
        CloudStub.queue(ClaudeStream.reply("ok"))
        _ = try await CloudStub.client().complete(prompt, job: .document, over: claude)
        let content = try XCTUnwrap(CloudStub.seen.first?.messages.first?["content"])
        XCTAssertTrue(content is String, "a message's content is plain text: no image or audio block can ride along")
    }

    func testEffortFollowsWhatTheJobIsWorth() throws {
        func effort(_ job: LLMJob) throws -> String? {
            let (request, _) = try CloudLLMClient.anthropicRequest(prompt, job: job, connection: claude)
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
            return (body?["output_config"] as? [String: Any])?["effort"] as? String
        }
        XCTAssertEqual(try effort(.quick), "low")
        XCTAssertEqual(try effort(.interactive), "low", "someone is waiting on an Ask answer")
        XCTAssertEqual(try effort(.document), "medium")
    }

    func testARefusedRequestMayBeAnsweredByAnotherClaudeModel() async throws {
        CloudStub.queue(ClaudeStream.reply("ok"))
        _ = try await CloudStub.client().complete(prompt, job: .document, over: claude)
        let sent = try XCTUnwrap(CloudStub.seen.first)
        XCTAssertEqual(sent.json["fallbacks"] as? String, "default")
        XCTAssertEqual(sent.header("anthropic-beta"), "server-side-fallback-2026-07-01")
    }

    func testTheOutputLimitIsHeldToTheModelsOwn() throws {
        var small = claude
        small.maxOutputTokens = 32_000
        let (request, _) = try CloudLLMClient.anthropicRequest(prompt, job: .document, connection: small)
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
        XCTAssertEqual(body?["max_tokens"] as? Int, 32_000)
    }

    // MARK: The streamed reply

    func testTextArrivesAsItIsWrittenAndThinkingIsNotText() async throws {
        CloudStub.queue(.events(
            ClaudeStream.start() + ClaudeStream.thinking() + ClaudeStream.ping
            + ClaudeStream.text(["## Summary\n", "Ship on ", "Thursday."])
            + ["event: something_new", #"data: {"type": "something_new", "value": 1}"#, ""]   // unknown events pass by
            + ClaudeStream.stop("end_turn")))
        let partials = Collected<String>()
        let text = try await CloudStub.client().complete(prompt, job: .document, over: claude,
                                                         onPartial: { partials.add($0) })
        XCTAssertEqual(text, "## Summary\nShip on Thursday.")
        XCTAssertEqual(partials.values, ["## Summary\n", "## Summary\nShip on ", "## Summary\nShip on Thursday."],
                       "each partial is the whole text so far, growing as the reply does")
    }

    func testAStreamYieldsThePiecesOneByOne() async throws {
        CloudStub.queue(ClaudeStream.reply("The budget ", "is 40k."))
        var pieces: [String] = []
        for try await piece in CloudStub.client().stream(prompt, job: .interactive, over: claude) {
            pieces.append(piece)
        }
        XCTAssertEqual(pieces, ["The budget ", "is 40k."])
    }

    func testEventsCutAcrossPacketsAreReadWhole() async throws {
        // Seven-byte packets cut every event, and every multi-byte character, somewhere.
        CloudStub.queue(ClaudeStream.reply("Зустріч у четвер — ", "домовились ✅").split(every: 7))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: claude)
        XCTAssertEqual(text, "Зустріч у четвер — домовились ✅")
    }

    func testALineSeparatorInsideTheTextDoesNotCutAnEventInTwo() async throws {
        // U+2028 and U+0085 may sit unescaped inside a JSON string. A reader
        // that treats them as line ends drops the whole delta without a word.
        let odd = "first\u{2028}second\u{0085}third"
        let delta = #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"\#(odd)"}}"#
        CloudStub.queue(.events(ClaudeStream.start() + ["event: content_block_delta", "data: " + delta, ""]
                                + ClaudeStream.stop("end_turn")))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: claude)
        XCTAssertEqual(text, odd)
    }

    func testAnAnswerFromAFallbackModelReadsAsOneAnswer() async throws {
        // The first content block marks the hand-over; the text after it is the answer.
        let marker = #"{"type":"content_block_start","index":0,"content_block":{"type":"fallback","from":{"model":"claude-opus-5-5"},"to":{"model":"claude-opus-4-8"},"trigger":{"type":"refusal","category":"cyber"}}}"#
        CloudStub.queue(.events(
            ClaudeStream.start(model: "claude-opus-4-8")
            + ["event: content_block_start", "data: " + marker, "",
               "event: content_block_stop", #"data: {"type":"content_block_stop","index":0}"#, ""]
            + ClaudeStream.text(["Notes from the fallback."])
            + ClaudeStream.stop("end_turn")))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: claude)
        XCTAssertEqual(text, "Notes from the fallback.")
    }

    // MARK: The stop reason, read before the text is trusted

    func testARefusalBeforeAnyTextIsSaidPlainly() async {
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.stop("refusal", details: [
            "type": "refusal", "category": "cyber",
            "explanation": "This request was declined because it could enable cyber harm.",
        ])))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .refused)
        XCTAssertTrue(failure?.message.contains("Claude declined") == true, failure?.message ?? "")
        XCTAssertTrue(failure?.message.contains("could enable cyber harm") == true, "the service's own reason is passed on")
        XCTAssertEqual(failure?.discardsPartial, true)
    }

    func testARefusalWithNoCategoryIsStillARefusal() async {
        // stop_details may be null on a refusal; the stop reason alone decides.
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.stop("refusal")))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .refused)
    }

    func testARefusalMidReplyThrowsAwayWhatCameBefore() async {
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.text(["Half a sen"]) + ClaudeStream.stop("refusal")))
        let partials = Collected<String>()
        let failure = await failureOf {
            _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude,
                                                      onPartial: { partials.add($0) })
        }
        XCTAssertEqual(partials.values, ["Half a sen"], "the partial was shown as it arrived…")
        XCTAssertEqual(failure?.kind, .refused, "…and then the reply turned out not to be an answer")
        XCTAssertEqual(failure?.discardsPartial, true)
    }

    func testAReplyCutOffAtTheOutputLimitIsNotKept() async {
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.text(["## Summary\nThe team agr"]) + ClaudeStream.stop("max_tokens")))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .truncated)
        XCTAssertTrue(failure?.message.contains("ran out of room") == true, failure?.message ?? "")
    }

    func testAStreamThatJustStopsIsAnInterruption() async {
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.text(["Half a sen"])))   // no stop reason, no message_stop
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .interrupted)
    }

    func testAnErrorAfterTheStreamOpenedIsReadForWhatItIs() async {
        CloudStub.queue(.events(
            ClaudeStream.start() + ClaudeStream.text(["Half"])
            + ["event: error", #"data: {"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}}"#, ""]))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .busy)
    }

    // MARK: Errors, in plain words

    func testAWrongKey() async {
        CloudStub.queue(ClaudeStream.error("authentication_error", "invalid x-api-key", status: 401))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .badKey)
        XCTAssertEqual(failure?.message, "Claude didn't accept the API key. Check it in Settings → Notes.")
    }

    func testAnEmptyBalanceArrivesAsA400AndIsStillNoCredit() async {
        CloudStub.queue(ClaudeStream.error("invalid_request_error",
            "Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits.",
            status: 400))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .noCredit)
        XCTAssertTrue(failure?.message.hasPrefix("Your Anthropic account is out of credit") == true, failure?.message ?? "")
        XCTAssertEqual(CloudStub.seen.count, 1, "an empty balance is not a parameter problem: no second attempt")
    }

    func testABillingProblem() async {
        CloudStub.queue(ClaudeStream.error("billing_error", "There is an issue with your payment information.", status: 402))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .noCredit)
    }

    func testAModelTheKeyCannotUse() async {
        CloudStub.queue(ClaudeStream.error("not_found_error", "model: claude-opus-9", status: 404))
        let wrong = CloudConnection.test(.claude, model: "claude-opus-9")
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: wrong) }
        XCTAssertEqual(failure?.kind, .wrongModel)
        XCTAssertTrue(failure?.message.contains("“claude-opus-9”") == true, failure?.message ?? "")
    }

    func testAKeyThatNamesNoWorkspaceSaysHowToFixIt() async {
        CloudStub.queue(ClaudeStream.error("invalid_request_error",
            "This API key is not scoped to a workspace, so this request must include the anthropic-workspace-id header with the ID of the workspace to use. Add the header, or use an API key that is scoped to a workspace.",
            status: 400))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .needsWorkspace)
        XCTAssertTrue(failure?.message.contains("create a key for one workspace") == true, failure?.message ?? "")
        XCTAssertEqual(CloudStub.seen.count, 1)
    }

    func testARateLimit() async {
        CloudStub.queue(ClaudeStream.error("rate_limit_error", "This request would exceed your organization's rate limit.", status: 429))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .rateLimited)
    }

    func testAMeetingTooLongForTheModel() async {
        CloudStub.queue(ClaudeStream.error("invalid_request_error", "prompt is too long: 1200000 tokens > 1000000 maximum", status: 400))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .tooLong)
    }

    func testAnOverloadedServiceGetsOneMoreTryAndThenSaysSo() async {
        CloudStub.queue(ClaudeStream.error("overloaded_error", "Overloaded", status: 529),
                        ClaudeStream.error("overloaded_error", "Overloaded", status: 529))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .busy)
        XCTAssertEqual(CloudStub.seen.count, 2)
    }

    func testAPassingOverloadIsRiddenOut() async throws {
        CloudStub.queue(ClaudeStream.error("overloaded_error", "Overloaded", status: 529), ClaudeStream.reply("Notes."))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: claude)
        XCTAssertEqual(text, "Notes.")
        XCTAssertEqual(CloudStub.seen.count, 2)
    }

    func testOfflineIsSaidPlainly() async {
        CloudStub.queue(.failing(.notConnectedToInternet))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .offline)
        XCTAssertEqual(failure?.message, "Seal couldn't reach Claude. Check that this Mac is online.")
    }

    func testTheKeyNeverAppearsInAFailure() async {
        // A service may echo the key back in its complaint.
        CloudStub.queue(ClaudeStream.error("permission_error", "The key \(CloudConnection.testKey) may not use this model.", status: 403))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .forbidden)
        XCTAssertFalse(failure?.message.contains(CloudConnection.testKey) == true)
        XCTAssertFalse(failure?.detail?.contains(CloudConnection.testKey) == true)
        XCTAssertFalse("\(String(describing: failure))".contains(CloudConnection.testKey))
    }

    // MARK: Parameters a model may refuse

    func testAParameterTheModelRefusesIsDroppedAndNotOfferedAgain() async throws {
        let client = CloudStub.client()
        CloudStub.queue(
            ClaudeStream.error("invalid_request_error", "fallbacks: Extra inputs are not permitted", status: 400),
            ClaudeStream.reply("Notes."),
            ClaudeStream.reply("More notes."))
        let first = try await client.complete(prompt, job: .document, over: claude)
        XCTAssertEqual(first, "Notes.")
        XCTAssertEqual(CloudStub.seen.count, 2)
        XCTAssertNotNil(CloudStub.seen[0].json["fallbacks"])
        XCTAssertNil(CloudStub.seen[1].json["fallbacks"], "the second attempt goes without the refused parameter")
        XCTAssertNil(CloudStub.seen[1].header("anthropic-beta"), "and without the beta header it needed")
        XCTAssertNotNil(CloudStub.seen[1].json["output_config"], "what wasn't refused is kept")

        _ = try await client.complete(prompt, job: .document, over: claude)
        XCTAssertEqual(CloudStub.seen.count, 3, "the model is not offered it again: one request, not two")
        XCTAssertNil(CloudStub.seen[2].json["fallbacks"])
    }

    func testABetaTheAccountDoesNotHaveIsDroppedToo() async throws {
        CloudStub.queue(
            ClaudeStream.error("invalid_request_error",
                "Unexpected value(s) `server-side-fallback-2026-07-01` for the `anthropic-beta` header.", status: 400),
            ClaudeStream.reply("Notes."))
        _ = try await CloudStub.client().complete(prompt, job: .document, over: claude)
        XCTAssertNil(CloudStub.seen[1].header("anthropic-beta"))
        XCTAssertNil(CloudStub.seen[1].json["fallbacks"])
    }

    func testAModelWithoutEffortIsAskedWithoutIt() async throws {
        CloudStub.queue(
            ClaudeStream.error("invalid_request_error", "output_config.effort: this model does not support the effort parameter", status: 400),
            ClaudeStream.reply("Notes."))
        let older = CloudConnection.test(.claude, model: "claude-haiku-4-5")
        _ = try await CloudStub.client().complete(prompt, job: .document, over: older)
        XCTAssertNil(CloudStub.seen[1].json["output_config"])
        XCTAssertNotNil(CloudStub.seen[1].json["fallbacks"], "only the parameter that was named is dropped")
    }

    func testARequestTurnedDownWithoutAReasonIsRetriedBare() async throws {
        CloudStub.queue(ClaudeStream.error("invalid_request_error", "Bad request", status: 400), ClaudeStream.reply("Notes."))
        let text = try await CloudStub.client().complete(prompt, job: .document, over: claude)
        XCTAssertEqual(text, "Notes.")
        let bare = CloudStub.seen[1].json
        XCTAssertNil(bare["fallbacks"])
        XCTAssertNil(bare["output_config"])
        XCTAssertEqual(Set(bare.keys), ["model", "max_tokens", "stream", "system", "messages"])
    }

    func testABareRequestThatIsStillTurnedDownReportsWhy() async {
        CloudStub.queue(ClaudeStream.error("invalid_request_error", "Bad request", status: 400),
                        ClaudeStream.error("invalid_request_error", "Bad request", status: 400))
        let failure = await failureOf { _ = try await CloudStub.client().complete(self.prompt, job: .document, over: self.claude) }
        XCTAssertEqual(failure?.kind, .rejected)
        XCTAssertTrue(failure?.message.contains("Bad request") == true, failure?.message ?? "")
        XCTAssertEqual(CloudStub.seen.count, 2, "two attempts, not a loop")
    }

    // MARK: The model list

    func testTheModelListKeepsWhatWorksAndItsLimits() async throws {
        CloudStub.queue(.json([
            "data": [
                ["type": "model", "id": "claude-opus-5-5", "display_name": "Claude Opus 5.5", "lifecycle": "active", "max_tokens": 128_000],
                ["type": "model", "id": "claude-sonnet-4-5", "display_name": "Claude Sonnet 4.5", "lifecycle": "deprecated", "max_tokens": 64_000],
                ["type": "model", "id": "claude-3-opus-20240229", "display_name": "Claude Opus 3", "lifecycle": "retired", "max_tokens": 4096],
                ["type": "model", "id": "claude-mystery", "display_name": "Claude Mystery", "max_tokens": NSNull()],
            ],
            "has_more": false, "first_id": "claude-opus-5-5", "last_id": "claude-mystery",
        ]))
        let models = try await CloudStub.client().models(for: claude)
        XCTAssertEqual(models.map(\.id), ["claude-opus-5-5", "claude-sonnet-4-5", "claude-mystery"],
                       "a deprecated model still works and stays; a retired one is gone")
        XCTAssertEqual(models.first, AIModel(id: "claude-opus-5-5", name: "Claude Opus 5.5", maxOutputTokens: 128_000))
        XCTAssertNil(models.last?.maxOutputTokens)

        let sent = try XCTUnwrap(CloudStub.seen.first)
        XCTAssertEqual(sent.url, "https://api.anthropic.com/v1/models?limit=1000")
        XCTAssertEqual(sent.request.httpMethod, "GET")
        XCTAssertEqual(sent.header("x-api-key"), CloudConnection.testKey)
        XCTAssertEqual(sent.header("anthropic-version"), "2026-10-21")
        XCTAssertTrue(sent.body.isEmpty, "listing models sends no meeting text")
    }

    func testALongModelListIsReadPageByPage() async throws {
        CloudStub.queue(
            .json(["data": [["id": "claude-a", "display_name": "A"]], "has_more": true, "last_id": "claude-a"]),
            .json(["data": [["id": "claude-b", "display_name": "B"]], "has_more": false, "last_id": "claude-b"]))
        let models = try await CloudStub.client().models(for: claude)
        XCTAssertEqual(models.map(\.id), ["claude-a", "claude-b"])
        XCTAssertEqual(CloudStub.seen.last?.url, "https://api.anthropic.com/v1/models?limit=1000&after_id=claude-a")
    }

    func testAWrongKeyShowsWhenTheListIsAskedFor() async {
        CloudStub.queue(ClaudeStream.error("authentication_error", "invalid x-api-key", status: 401))
        let failure = await failureOf { _ = try await CloudStub.client().models(for: self.claude) }
        XCTAssertEqual(failure?.kind, .badKey)
    }

    // MARK: Test connection

    func testTheConnectionTestIsOneTinyRequest() async throws {
        CloudStub.queue(ClaudeStream.reply("OK"))
        let result = await CloudStub.client().test(claude)
        XCTAssertEqual(result, .connected)
        XCTAssertEqual(CloudStub.seen.count, 1)
        let body = try XCTUnwrap(CloudStub.seen.first?.json)
        XCTAssertEqual(body["max_tokens"] as? Int, 1024)
        XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertLessThan(CloudStub.seen[0].body.count, 600, "no meeting text rides along with a test")
    }

    func testAnAnswerCutOffByTheTestsOwnLimitStillCountsAsConnected() async {
        CloudStub.queue(.events(ClaudeStream.start() + ClaudeStream.thinking() + ClaudeStream.stop("max_tokens")))
        let result = await CloudStub.client().test(claude)
        XCTAssertEqual(result, .connected)
    }

    func testTheConnectionTestSaysWhatIsWrong() async {
        func outcome(_ response: CloudStub.Response) async -> CloudFailure.Kind? {
            CloudStub.reset()
            CloudStub.queue(response, response)   // a busy service is tried twice
            if case .failed(let failure) = await CloudStub.client().test(claude) { return failure.kind }
            return nil
        }
        let badKey = await outcome(ClaudeStream.error("authentication_error", "invalid x-api-key", status: 401))
        XCTAssertEqual(badKey, .badKey)
        let noCredit = await outcome(ClaudeStream.error("invalid_request_error", "Your credit balance is too low to access the Anthropic API.", status: 400))
        XCTAssertEqual(noCredit, .noCredit)
        let wrongModel = await outcome(ClaudeStream.error("not_found_error", "model: nope", status: 404))
        XCTAssertEqual(wrongModel, .wrongModel)
        let offline = await outcome(.failing(.notConnectedToInternet))
        XCTAssertEqual(offline, .offline)
        let busy = await outcome(ClaudeStream.error("api_error", "Internal server error", status: 500))
        XCTAssertEqual(busy, .busy)
    }
}
