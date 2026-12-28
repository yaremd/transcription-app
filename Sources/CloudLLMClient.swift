import Foundation

// MARK: - What is asked

/// What a job is, as far as how hard the model should work on it.
enum LLMJob: Sendable {
    /// A title, a pair of names, the connection test: a few words back.
    case quick
    /// An Ask answer: someone is waiting for it, perhaps mid-meeting.
    case interactive
    /// Notes, a reshape, a follow-up, action items: read it all, write well.
    case document
}

/// One request's text. Only ever text — no audio and no image is put in one.
struct LLMPrompt: Equatable, Sendable {
    let system: String
    let user: String
}

// MARK: - What can go wrong

/// Why an external AI request produced no answer, in words for whoever is
/// looking at the screen. It never carries the API key.
struct CloudFailure: LocalizedError, Equatable, Sendable {
    enum Kind: String, Sendable {
        /// The service turned the key down.
        case badKey
        /// A Claude key that names no workspace, sent without one.
        case needsWorkspace
        /// Out of credit, or over a spending or usage limit.
        case noCredit
        /// The service has no such model for this key.
        case wrongModel
        case rateLimited
        /// The service is overloaded or failing.
        case busy
        case timedOut
        /// The Mac has no connection.
        case offline
        /// A custom server that isn't answering.
        case unreachable
        /// An address Seal can't use (not a web address, or plain http to another machine).
        case badEndpoint
        case forbidden
        /// More text than the model can read at once.
        case tooLong
        /// The service declined to answer.
        case refused
        /// The reply was cut off at the model's output limit.
        case truncated
        /// The connection dropped mid-reply.
        case interrupted
        /// A reply, but not one Seal could read.
        case unreadable
        /// Turned down for a reason none of the above names.
        case rejected
    }

    let kind: Kind
    /// What happened and what to do about it.
    let message: String
    /// The service's own words, shortened, where they add something.
    var detail: String? = nil

    var errorDescription: String? { message }

    /// Whatever arrived before this is not an answer and must not be kept.
    var discardsPartial: Bool { kind == .refused }

    static func make(_ kind: Kind, _ connection: CloudConnection, detail: String? = nil) -> CloudFailure {
        let name = connection.displayName
        let payer = connection.provider.company ?? name
        let said = Self.shortened(detail, hiding: connection.apiKey)
        var text: String
        switch kind {
        case .badKey:
            text = "\(name) didn't accept the API key. Check it in Settings → Notes."
        case .needsWorkspace:
            text = "This \(name) key isn't tied to a workspace, so \(name) won't run requests with it. In the \(name) Console, create a key for one workspace (the Default one is fine) and paste that key in Settings → Notes."
        case .noCredit:
            text = "Your \(payer) account is out of credit or over a usage limit. Top it up or raise the limit, then try again."
        case .wrongModel:
            let forKey = connection.apiKey.isEmpty ? "" : " for this key"
            text = "\(name) has no model called “\(connection.model)”\(forKey). Choose another model in Settings → Notes."
        case .rateLimited:
            text = "\(name) is turning requests away for the moment: too many at once, or a cap on your account. Wait a minute and try again."
        case .busy:
            text = "\(name) is overloaded or having trouble right now. Try again in a moment."
        case .timedOut:
            text = "\(name) took too long to answer. Try again."
        case .offline:
            text = "Seal couldn't reach \(name). Check that this Mac is online."
        case .unreachable:
            text = "Nothing answered at \(name). Check the server address in Settings → Notes, and that the server is running."
        case .badEndpoint:
            text = "The server address in Settings → Notes isn't one Seal can use. It should look like https://example.com/v1 (plain http works only for a server on this Mac)."
        case .forbidden:
            text = "\(name) wouldn't let this key do that."
        case .tooLong:
            text = "This is more text than “\(connection.model)” can read at once. Choose a model with a larger context window in Settings → Notes."
        case .refused:
            text = "\(name) declined to write this: its safety filter flagged something in the text, which can happen with an ordinary meeting."
        case .truncated:
            text = "\(name) ran out of room before it finished, so the result wasn't kept. Try again, or choose a model with a larger output limit."
        case .interrupted:
            text = "The connection to \(name) dropped before it finished. Try again."
        case .unreadable:
            text = "\(name) answered in a form Seal couldn't read. Check the model and the server address in Settings → Notes."
        case .rejected:
            text = "\(name) turned the request down."
        }
        // The service's own words go along only where they say something the
        // sentence above does not. A wrong key's echo is never one of them.
        let quotes: Set<Kind> = [.noCredit, .rateLimited, .forbidden, .refused, .unreadable, .rejected]
        if let said, quotes.contains(kind) {
            text += " (\(name) said: “\(said)”)"
        }
        return CloudFailure(kind: kind, message: text, detail: said)
    }

    /// A service's message, cut to a line or two, with the key taken out in
    /// case the service echoed it back.
    private static func shortened(_ detail: String?, hiding key: String) -> String? {
        guard var text = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              !text.hasPrefix("<") else { return nil }   // an HTML error page says nothing useful
        if !key.isEmpty { text = text.replacingOccurrences(of: key, with: "•••") }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return text.count > 220 ? String(text.prefix(220)) + "…" : text
    }

    /// Reads a failed response into a kind. The services disagree on status
    /// codes (Google answers a bad key with 400, Anthropic an empty balance
    /// with 400, OpenAI an empty balance with 429), so the body's own labels
    /// and wording are read before the status is trusted.
    static func classify(status: Int, body: Data, connection: CloudConnection) -> CloudFailure {
        let error = ProviderError(body)
        let haystack = (error.tags + [error.message]).joined(separator: " ").lowercased()
        func has(_ needles: String...) -> Bool { needles.contains { haystack.contains($0) } }

        let kind: Kind
        if has("anthropic-workspace-id", "not scoped to a workspace") {
            kind = .needsWorkspace
        } else if status == 401 || has("authentication_error", "invalid_api_key", "api_key_invalid",
                                      "api key not valid", "incorrect api key", "invalid api key",
                                      "invalid x-api-key", "unauthenticated") {
            kind = .badKey
        } else if status == 402 || has("billing", "credit balance", "credit_balance", "insufficient_quota",
                                      "insufficient credit", "spend limit", "spend_limit", "usage_limit",
                                      "usage limit", "exceeded your current quota", "prepay") {
            kind = .noCredit
        } else if status == 413 || has("request_too_large", "context_length_exceeded", "context length",
                                      "context window", "prompt is too long", "too many tokens",
                                      "maximum context", "input is too long") {
            kind = .tooLong
        } else if status == 404 || has("model_not_found", "not_found_error")
                    || (has("model") && has("not found", "does not exist", "not exist", "unknown model", "no such model")) {
            // A custom address with the wrong path also answers 404, and then
            // says nothing about a model.
            kind = (connection.provider == .custom && !has("model")) ? .unreachable : .wrongModel
        } else if status == 429 || has("rate_limit", "rate limit", "resource_exhausted", "too many requests") {
            kind = .rateLimited
        } else if status == 403 || has("permission_error", "permission_denied") {
            kind = .forbidden
        } else if status == 408 || status >= 500 || has("overloaded", "api_error", "timeout_error",
                                                        "service_unavailable", "internal server error") {
            kind = .busy
        } else if has("content_filter", "content management policy") {
            kind = .refused
        } else {
            kind = .rejected
        }
        return make(kind, connection, detail: error.message)
    }

    /// A transport error (no response at all, or one that broke off) as a
    /// failure. Cancellation stays cancellation.
    static func from(_ error: Error, connection: CloudConnection, midReply: Bool = false) -> Error {
        if error is CloudFailure || error is CancellationError { return error }
        guard let urlError = error as? URLError else {
            return make(.unreadable, connection, detail: error.localizedDescription)
        }
        let custom = connection.provider == .custom
        switch urlError.code {
        case .cancelled:
            return CancellationError()
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return make(.offline, connection)
        case .networkConnectionLost:
            return make(midReply ? .interrupted : .offline, connection)
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
            return make(custom ? .unreachable : .offline, connection)
        case .timedOut:
            return make(.timedOut, connection)
        case .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed,
             .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid:
            return make(.badEndpoint, connection)
        default:
            return make(midReply ? .interrupted : .unreadable, connection, detail: urlError.localizedDescription)
        }
    }
}

/// The error a service put in a response body, whatever shape it chose:
/// Anthropic's `{type, error: {type, message}}`, OpenAI's `{error: {message,
/// type, code}}`, Google's `[{error: {code, message, status}}]`, a bare
/// string, or no JSON at all.
private struct ProviderError {
    var message = ""
    /// Machine labels: type, code, status.
    var tags: [String] = []

    init(_ data: Data) {
        guard var json = try? JSONSerialization.jsonObject(with: data) else {
            message = String(decoding: data.prefix(400), as: UTF8.self)
            return
        }
        if let list = json as? [Any], let first = list.first { json = first }
        guard let object = json as? [String: Any] else { return }
        if let error = object["error"] as? [String: Any] {
            message = error["message"] as? String ?? ""
            for key in ["type", "code", "status"] {
                if let value = error[key], !(value is NSNull) { tags.append("\(value)") }
            }
        } else if let error = object["error"] as? String {
            message = error
        } else if let text = object["message"] as? String {
            message = text
        } else if let text = object["detail"] as? String {
            message = text
        }
    }
}

// MARK: - The connection test

/// What "Test connection" found.
enum ConnectionCheck: Equatable, Sendable {
    case connected
    case failed(CloudFailure)
}

// MARK: - Optional parameters a service may refuse

/// A request parameter that makes the reply better or quicker where it is
/// accepted, and that some model or server will refuse. None is ever relied
/// on: when a service answers 400 to a request carrying one, the request is
/// sent again without it, and that model is not offered it again this run.
/// So a parameter going stale costs one round trip, not a broken feature.
enum RequestKnob: String, CaseIterable, Sendable {
    /// Sampling temperature (custom endpoints only).
    case temperature
    /// OpenAI-style `reasoning_effort` for the jobs someone is waiting on.
    case reasoningEffort
    /// Claude's `output_config.effort`.
    case effort
    /// Claude's server-side refusal fallback (a beta header and a parameter).
    case fallbacks
    /// Instructions in a `system` message; newer OpenAI models call the role `developer`.
    case systemRole

    /// Whether a service's 400 message is about this parameter.
    func isNamed(in message: String) -> Bool {
        let text = message.lowercased()
        switch self {
        case .temperature: return text.contains("temperature")
        case .reasoningEffort: return text.contains("reasoning")
        case .effort: return text.contains("effort") || text.contains("output_config")
        case .fallbacks: return text.contains("fallback") || text.contains("anthropic-beta")
        case .systemRole: return text.contains("role") && text.contains("system")
        }
    }
}

/// Which parameters each model has refused, for the life of the app.
final class KnobMemory: @unchecked Sendable {
    static let shared = KnobMemory()

    private let lock = NSLock()
    private var refused: [String: Set<RequestKnob>] = [:]

    func refused(by connection: CloudConnection) -> Set<RequestKnob> {
        lock.lock(); defer { lock.unlock() }
        return refused[Self.key(connection)] ?? []
    }

    func remember(_ knobs: Set<RequestKnob>, refusedBy connection: CloudConnection) {
        lock.lock(); defer { lock.unlock() }
        refused[Self.key(connection), default: []].formUnion(knobs)
    }

    private static func key(_ connection: CloudConnection) -> String {
        "\(connection.provider.rawValue)|\(connection.baseURL)|\(connection.model)"
    }
}

/// A 400 that may be about an optional parameter: try again without these.
private struct KnobRefusal: Error {
    let knobs: Set<RequestKnob>
    let failure: CloudFailure
}

// MARK: - The client

/// Talks to an external AI service over HTTPS: Claude through Anthropic's
/// Messages API, everything else through OpenAI-style chat completions.
/// Replies are always streamed, so notes and answers appear as they are
/// written and a long reply cannot run into a request timeout.
///
/// What leaves the Mac is exactly the prompt's two strings, the model's name
/// and the API key, sent straight to the service — there is no Seal server in
/// between, and nothing here records or reports a request.
struct CloudLLMClient: Sendable {
    var session: URLSession = CloudLLMClient.liveSession
    var memory: KnobMemory = .shared
    /// The pause before the one retry a failing service gets.
    var retryDelay: TimeInterval = 1.5

    /// No cache, no cookies, nothing written to disk: a transcript must not
    /// be left in a URL cache. The request timeout is the longest quiet gap
    /// allowed inside a reply, and a model may think for a while before its
    /// first word.
    static let liveSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 300
        return URLSession(configuration: configuration)
    }()

    /// The API version Claude requests are written against.
    static let anthropicVersion = "2026-10-21"
    /// Lets Anthropic answer from another Claude model when the one asked for
    /// declines (see `anthropicRequest`).
    static let anthropicFallbackBeta = "server-side-fallback-2026-07-01"
    /// Room for a reply and the thinking before it, which counts toward the
    /// limit on Claude. Nothing is paid for room that isn't used.
    static let replyTokenLimit = 64_000

    // MARK: Asking

    /// The reply, piece by piece as the service writes it. The stream throws
    /// a `CloudFailure` when no answer comes, or when the one that came must
    /// not be kept (a refusal, a reply cut off at the output limit).
    func stream(_ prompt: LLMPrompt, job: LLMJob, over connection: CloudConnection,
                maxTokens: Int? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(prompt, job: job, connection: connection, maxTokens: maxTokens) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: CloudFailure.from(error, connection: connection))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The whole reply. With `onPartial`, the text so far is handed over each
    /// time it grows.
    func complete(_ prompt: LLMPrompt, job: LLMJob, over connection: CloudConnection,
                  maxTokens: Int? = nil,
                  onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        var text = ""
        for try await piece in stream(prompt, job: job, over: connection, maxTokens: maxTokens) {
            text += piece
            onPartial?(text)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CloudFailure.make(.unreadable, connection, detail: "The reply was empty.")
        }
        return trimmed
    }

    /// One tiny request through the same path as every real one, so a wrong
    /// key, an empty balance, a model that doesn't exist and a dead
    /// connection each show up as what they are.
    func test(_ connection: CloudConnection) async -> ConnectionCheck {
        let prompt = LLMPrompt(system: "This is a connection test. Reply with the single word OK.",
                               user: "Say OK.")
        do {
            _ = try await complete(prompt, job: .quick, over: connection, maxTokens: 1024)
            return .connected
        } catch let failure as CloudFailure where failure.kind == .truncated {
            return .connected   // it answered; the small limit was the test's own
        } catch let failure as CloudFailure {
            return .failed(failure)
        } catch {
            return .failed(CloudFailure.make(.interrupted, connection))
        }
    }

    // MARK: Models

    /// The models this key may use, newest first where the service says. An
    /// empty list means the service has none to offer, and the model is typed.
    func models(for connection: CloudConnection) async throws -> [AIModel] {
        switch connection.provider.wire {
        case .anthropicMessages: return try await anthropicModels(connection)
        case .openAIChat: return try await openAIModels(connection)
        }
    }

    private func anthropicModels(_ connection: CloudConnection) async throws -> [AIModel] {
        var models: [AIModel] = []
        var after: String?
        for _ in 0..<5 {   // 1,000 a page; the loop is only a ceiling
            var path = "models?limit=1000"
            if let after { path += "&after_id=\(after.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? after)" }
            var request = URLRequest(url: try Self.endpoint(connection, path))
            Self.signAnthropic(&request, connection)
            let page = Self.parseAnthropicModels(try await fetch(request, connection))
            models += page.models
            guard let next = page.next else { break }
            after = next
        }
        return models
    }

    /// Retired models are listed only on request and are left out here; a
    /// deprecated one still works and stays.
    static func parseAnthropicModels(_ data: Data) -> (models: [AIModel], next: String?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["data"] as? [[String: Any]] else { return ([], nil) }
        let models = rows.compactMap { row -> AIModel? in
            guard let id = row["id"] as? String, !id.isEmpty,
                  (row["lifecycle"] as? String) != "retired" else { return nil }
            let limit = (row["max_tokens"] as? NSNumber)?.intValue
            return AIModel(id: id, name: (row["display_name"] as? String) ?? id,
                           maxOutputTokens: (limit ?? 0) > 0 ? limit : nil)
        }
        let more = (json["has_more"] as? Bool) ?? false
        return (models, more ? json["last_id"] as? String : nil)
    }

    private func openAIModels(_ connection: CloudConnection) async throws -> [AIModel] {
        var request = URLRequest(url: try Self.endpoint(connection, "models"))
        Self.signOpenAI(&request, connection)
        return Self.parseOpenAIModels(try await fetch(request, connection))
    }

    /// `{object: "list", data: [{id, created, …}]}`. Google's ids arrive as
    /// "models/gemini-…" and are used without the prefix. The list has no
    /// field saying what a model is for, so the ones that plainly aren't for
    /// text are dropped by name.
    static func parseOpenAIModels(_ data: Data) -> [AIModel] {
        let json = try? JSONSerialization.jsonObject(with: data)
        let rows = ((json as? [String: Any])?["data"] as? [[String: Any]]) ?? (json as? [[String: Any]]) ?? []
        var seen = Set<String>()
        let found = rows.compactMap { row -> (model: AIModel, created: Double)? in
            guard var id = row["id"] as? String else { return nil }
            if id.hasPrefix("models/") { id.removeFirst("models/".count) }
            guard !id.isEmpty, AIModel.writesText(id: id), seen.insert(id).inserted else { return nil }
            return (AIModel(id: id, name: id, maxOutputTokens: nil), (row["created"] as? NSNumber)?.doubleValue ?? 0)
        }
        return found
            .sorted { $0.created != $1.created ? $0.created > $1.created : $0.model.id < $1.model.id }
            .map(\.model)
    }

    private func fetch(_ request: URLRequest, _ connection: CloudConnection) async throws -> Data {
        var request = request
        request.timeoutInterval = 30
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CloudFailure.make(.unreadable, connection) }
            guard (200..<300).contains(http.statusCode) else {
                throw CloudFailure.classify(status: http.statusCode, body: data, connection: connection)
            }
            return data
        } catch {
            throw CloudFailure.from(error, connection: connection)
        }
    }

    // MARK: One request, with its second chances

    private func run(_ prompt: LLMPrompt, job: LLMJob, connection: CloudConnection, maxTokens: Int?,
                     emit: (String) -> Void) async throws {
        var refused = memory.refused(by: connection)
        var retriedBusy = false
        var emitted = false
        while true {
            do {
                try await attempt(prompt, job: job, connection: connection, refused: refused, maxTokens: maxTokens) {
                    emitted = true
                    emit($0)
                }
                return
            } catch let refusal as KnobRefusal {
                // A 400 arrives before any text, so starting over loses nothing.
                refused.formUnion(refusal.knobs)
                memory.remember(refusal.knobs, refusedBy: connection)
            } catch let failure as CloudFailure where failure.kind == .busy && !retriedBusy && !emitted {
                retriedBusy = true
                try await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
            }
        }
    }

    private func attempt(_ prompt: LLMPrompt, job: LLMJob, connection: CloudConnection,
                         refused: Set<RequestKnob>, maxTokens: Int?,
                         emit: (String) -> Void) async throws {
        let (request, used): (URLRequest, Set<RequestKnob>)
        switch connection.provider.wire {
        case .anthropicMessages:
            (request, used) = try Self.anthropicRequest(prompt, job: job, connection: connection,
                                                        refused: refused, maxTokens: maxTokens)
        case .openAIChat:
            (request, used) = try Self.openAIRequest(prompt, job: job, connection: connection, refused: refused)
        }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw CloudFailure.from(error, connection: connection)
        }
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.make(.unreadable, connection) }
        guard (200..<300).contains(http.statusCode) else {
            let failure = CloudFailure.classify(status: http.statusCode,
                                                body: await Self.collect(bytes, limit: 64_000),
                                                connection: connection)
            // Turned down for no reason Seal recognises: it may be one of the
            // optional parameters. Drop the one the message names — or, when
            // it names none, all of them — and ask again.
            if failure.kind == .rejected, !used.isEmpty {
                let named = used.filter { $0.isNamed(in: failure.detail ?? "") }
                throw KnobRefusal(knobs: named.isEmpty ? used : named, failure: failure)
            }
            throw failure
        }

        var reply = Reply()
        var line: [UInt8] = []
        func take(_ bytes: [UInt8]) throws {
            let text = String(decoding: bytes, as: UTF8.self)
            let pieces: [String]
            switch connection.provider.wire {
            case .anthropicMessages: pieces = try Self.readAnthropic(text, into: &reply, connection)
            case .openAIChat: pieces = try Self.readOpenAI(text, into: &reply, connection)
            }
            for piece in pieces where !piece.isEmpty {
                reply.wroteText = true
                emit(piece)
            }
        }
        do {
            // Lines end at a line feed and nowhere else: `AsyncBytes.lines`
            // also breaks on U+2028 and U+0085, which a model may write and
            // JSON may carry unescaped — that would cut an event in two and
            // silently drop the words in it.
            for try await byte in bytes {
                if byte == 0x0A {
                    if line.last == 0x0D { line.removeLast() }
                    try take(line)
                    line.removeAll(keepingCapacity: true)
                } else {
                    line.append(byte)
                }
            }
            if !line.isEmpty { try take(line) }
        } catch {
            throw CloudFailure.from(error, connection: connection, midReply: reply.wroteText)
        }
        // A server that ignored `stream` and answered in one piece.
        if !reply.sawEvent, !reply.plainBody.isEmpty {
            let text = try Self.readWholeReply(reply.plainBody, into: &reply, connection)
            if !text.isEmpty {
                reply.wroteText = true
                emit(text)
            }
        }
        try Self.checkEnding(reply, connection)
    }

    private static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async -> Data {
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
            }
        } catch {}
        return data
    }

    /// What a reply's stream has said about itself so far.
    struct Reply {
        /// At least one event arrived (otherwise the body may be plain JSON).
        var sawEvent = false
        /// The service said it was done: `message_stop`, or `[DONE]`.
        var finished = false
        /// Claude's `stop_reason`, or OpenAI's `finish_reason`.
        var stopReason: String?
        /// Why a refusal was a refusal, in the service's words.
        var refusal: String?
        var wroteText = false
        /// Lines that weren't events, kept in case the body isn't a stream.
        var plainBody = ""
    }

    /// Decides whether what arrived is an answer. A reply is read to its end
    /// before this runs, and the stop reason is checked before the text is
    /// trusted: a refusal or a cut-off reply throws, and the caller discards
    /// what it was shown.
    static func checkEnding(_ reply: Reply, _ connection: CloudConnection) throws {
        switch connection.provider.wire {
        case .anthropicMessages:
            switch reply.stopReason {
            case "refusal":
                throw CloudFailure.make(.refused, connection, detail: reply.refusal)
            case "max_tokens", "model_context_window_exceeded":
                throw CloudFailure.make(.truncated, connection)
            case nil where !reply.finished:
                throw CloudFailure.make(.interrupted, connection)
            default:
                break
            }
        case .openAIChat:
            switch reply.stopReason {
            case "length":
                throw CloudFailure.make(.truncated, connection)
            case "content_filter":
                throw CloudFailure.make(.refused, connection, detail: reply.refusal)
            default:
                break
            }
            if !reply.wroteText, let refusal = reply.refusal, !refusal.isEmpty {
                throw CloudFailure.make(.refused, connection, detail: refusal)
            }
            // The hosted services always say when they are done. A local
            // server that simply closes the connection is taken at its word.
            if reply.stopReason == nil, !reply.finished, connection.provider != .custom {
                throw CloudFailure.make(.interrupted, connection)
            }
        }
    }

    // MARK: - Claude (Anthropic Messages API)

    /// `POST /v1/messages`, streamed.
    ///
    /// - No `temperature`: the current API version rejects it on every model.
    /// - No `thinking`: left out, each model uses its own default (always on
    ///   for Opus 5.5), where sending a setting is an error on one model or
    ///   another.
    /// - `output_config.effort` says how much thinking the job is worth: low
    ///   for a title or an answer someone is waiting on, medium for notes.
    /// - `fallbacks: "default"` lets Anthropic answer from another Claude
    ///   model, in the same request, when the one asked for declines — its
    ///   safety filters do flag ordinary meetings now and then. The text
    ///   still goes only to Anthropic, on the same key.
    static func anthropicRequest(_ prompt: LLMPrompt, job: LLMJob, connection: CloudConnection,
                                 refused: Set<RequestKnob> = [],
                                 maxTokens: Int? = nil) throws -> (URLRequest, Set<RequestKnob>) {
        var request = URLRequest(url: try endpoint(connection, "messages"))
        request.httpMethod = "POST"
        signAnthropic(&request, connection)
        request.setValue("application/json", forHTTPHeaderField: "content-type")

        let ceiling = connection.maxOutputTokens ?? replyTokenLimit
        var body: [String: Any] = [
            "model": connection.model,
            "max_tokens": max(1, min(maxTokens ?? replyTokenLimit, ceiling)),
            "stream": true,
            "system": prompt.system,
            "messages": [["role": "user", "content": prompt.user]],
        ]
        var used: Set<RequestKnob> = []
        if !refused.contains(.effort) {
            body["output_config"] = ["effort": job == .document ? "medium" : "low"]
            used.insert(.effort)
        }
        if !refused.contains(.fallbacks) {
            body["fallbacks"] = "default"
            request.setValue(anthropicFallbackBeta, forHTTPHeaderField: "anthropic-beta")
            used.insert(.fallbacks)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return (request, used)
    }

    private static func signAnthropic(_ request: inout URLRequest, _ connection: CloudConnection) {
        request.setValue(connection.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
    }

    /// One line of Claude's event stream. Each event's JSON names its own
    /// type, so the `event:` lines are not needed. Text comes only from
    /// `text_delta`s: thinking, signatures and the marker a fallback leaves
    /// are other block types and pass by. Event types this doesn't know are
    /// ignored, as the API asks.
    static func readAnthropic(_ line: String, into reply: inout Reply,
                              _ connection: CloudConnection) throws -> [String] {
        guard let event = eventJSON(line, into: &reply) else { return [] }
        switch event["type"] as? String {
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String else { return [] }
            return [text]
        case "message_delta":
            let delta = event["delta"] as? [String: Any]
            if let reason = delta?["stop_reason"] as? String { reply.stopReason = reason }
            let details = (delta?["stop_details"] ?? event["stop_details"]) as? [String: Any]
            if let why = details?["explanation"] as? String, !why.isEmpty { reply.refusal = why }
        case "message_stop":
            reply.finished = true
        case "error":
            // An error after the 200: the body is the same shape as an HTTP one.
            let body = (try? JSONSerialization.data(withJSONObject: event)) ?? Data()
            throw CloudFailure.classify(status: 0, body: body, connection: connection)
        default:
            break
        }
        return []
    }

    // MARK: - OpenAI-style chat completions (OpenAI, Gemini, custom)

    /// `POST <base>/chat/completions`, streamed. No output limit is sent, so
    /// each model uses its own.
    static func openAIRequest(_ prompt: LLMPrompt, job: LLMJob, connection: CloudConnection,
                              refused: Set<RequestKnob> = []) throws -> (URLRequest, Set<RequestKnob>) {
        var request = URLRequest(url: try endpoint(connection, "chat/completions"))
        request.httpMethod = "POST"
        signOpenAI(&request, connection)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var used: Set<RequestKnob> = []
        var instructions = "developer"
        if !refused.contains(.systemRole) {
            instructions = "system"
            used.insert(.systemRole)
        }
        var body: [String: Any] = [
            "model": connection.model,
            "stream": true,
            "messages": [
                ["role": instructions, "content": prompt.system],
                ["role": "user", "content": prompt.user],
            ],
        ]
        if let temperature = connection.provider.temperature, !refused.contains(.temperature) {
            body["temperature"] = temperature
            used.insert(.temperature)
        }
        // OpenAI's and Google's current models think before they answer; a
        // title or an answer someone is waiting on doesn't need much of it.
        // A custom server may be anything, so it isn't asked.
        if job != .document, connection.provider != .custom, !refused.contains(.reasoningEffort) {
            body["reasoning_effort"] = "low"
            used.insert(.reasoningEffort)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return (request, used)
    }

    private static func signOpenAI(_ request: inout URLRequest, _ connection: CloudConnection) {
        guard !connection.apiKey.isEmpty else { return }   // a local server needs none
        request.setValue("Bearer \(connection.apiKey)", forHTTPHeaderField: "Authorization")
    }

    /// One line of a chat-completions stream: `data: {chunk}` until
    /// `data: [DONE]`. Only `delta.content` is text; a reasoning model's
    /// separate reasoning field is not the answer and is left alone.
    static func readOpenAI(_ line: String, into reply: inout Reply,
                           _ connection: CloudConnection) throws -> [String] {
        guard let chunk = eventJSON(line, into: &reply) else { return [] }
        if chunk["error"] != nil {
            let body = (try? JSONSerialization.data(withJSONObject: chunk)) ?? Data()
            throw CloudFailure.classify(status: 0, body: body, connection: connection)
        }
        guard let choice = (chunk["choices"] as? [[String: Any]])?.first else { return [] }
        if let reason = choice["finish_reason"] as? String { reply.stopReason = reason }
        let delta = (choice["delta"] ?? choice["message"]) as? [String: Any]
        if let refusal = delta?["refusal"] as? String, !refusal.isEmpty {
            reply.refusal = (reply.refusal ?? "") + refusal
        }
        guard let text = delta?["content"] as? String else { return [] }
        return [text]
    }

    /// A reply that came as one JSON document instead of a stream.
    static func readWholeReply(_ body: String, into reply: inout Reply,
                               _ connection: CloudConnection) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            throw CloudFailure.make(.unreadable, connection)
        }
        if json["error"] != nil {
            throw CloudFailure.classify(status: 0, body: Data(body.utf8), connection: connection)
        }
        reply.finished = true
        if let choice = (json["choices"] as? [[String: Any]])?.first {       // OpenAI-style
            if let reason = choice["finish_reason"] as? String { reply.stopReason = reason }
            let message = choice["message"] as? [String: Any]
            if let refusal = message?["refusal"] as? String, !refusal.isEmpty { reply.refusal = refusal }
            return message?["content"] as? String ?? ""
        }
        if let blocks = json["content"] as? [[String: Any]] {                // Claude-style
            if let reason = json["stop_reason"] as? String { reply.stopReason = reason }
            if let why = (json["stop_details"] as? [String: Any])?["explanation"] as? String { reply.refusal = why }
            return blocks.filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined()
        }
        throw CloudFailure.make(.unreadable, connection)
    }

    // MARK: - Shared

    /// The JSON in one `data:` line of a server-sent-event stream, or nil for
    /// the lines that carry none: `event:` names, comments (a keep-alive some
    /// services send), blanks, and the `[DONE]` that ends an OpenAI stream.
    /// A line that is not part of an event stream at all is kept in case the
    /// whole body turns out to be one JSON document.
    private static func eventJSON(_ line: String, into reply: inout Reply) -> [String: Any]? {
        guard line.hasPrefix("data:") else {
            let isStreamLine = line.isEmpty || line.hasPrefix(":") || line.hasPrefix("event:")
                || line.hasPrefix("id:") || line.hasPrefix("retry:")
            if !isStreamLine && !reply.sawEvent { reply.plainBody += line + "\n" }
            return nil
        }
        reply.sawEvent = true
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            reply.finished = true
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
    }

    /// `<base>/<path>`. A base pasted with the full chat-completions path on
    /// the end is cut back to the part before it.
    static func endpoint(_ connection: CloudConnection, _ path: String) throws -> URL {
        var base = connection.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        for tail in ["/chat/completions", "/messages"] where base.lowercased().hasSuffix(tail) {
            base.removeLast(tail.count)
        }
        guard let url = URL(string: base + "/" + path),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else {
            throw CloudFailure.make(.badEndpoint, connection)
        }
        return url
    }
}
