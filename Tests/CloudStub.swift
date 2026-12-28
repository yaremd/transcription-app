import XCTest
@testable import Seal

/// Stands in for every external AI service, so no test touches the network.
/// A test queues the responses it wants, runs the code under test through
/// `CloudStub.session()`, then reads back exactly what was sent.
///
/// The session's only protocol is this one and it accepts every request, so
/// a request with nothing queued fails loudly instead of leaving the Mac.
final class CloudStub: URLProtocol {

    struct Response {
        var status = 200
        var headers = ["Content-Type": "text/event-stream"]
        /// The body, in the pieces it should arrive in.
        var chunks: [Data] = []
        /// Fail the connection instead of answering.
        var failure: URLError.Code?

        /// A server-sent-event body from its lines.
        static func events(_ lines: [String], status: Int = 200) -> Response {
            Response(status: status, chunks: [Data((lines.joined(separator: "\n") + "\n").utf8)])
        }

        /// The same body cut into packets of `size` bytes, wherever that lands.
        func split(every size: Int) -> Response {
            var copy = self
            let whole = chunks.reduce(Data(), +)
            copy.chunks = stride(from: 0, to: whole.count, by: size).map {
                whole.subdata(in: $0..<min($0 + size, whole.count))
            }
            return copy
        }

        static func json(_ object: Any, status: Int = 200) -> Response {
            Response(status: status, headers: ["Content-Type": "application/json"],
                     chunks: [try! JSONSerialization.data(withJSONObject: object)])
        }

        static func text(_ body: String, status: Int) -> Response {
            Response(status: status, headers: ["Content-Type": "text/plain"], chunks: [Data(body.utf8)])
        }

        static func failing(_ code: URLError.Code) -> Response { Response(failure: code) }
    }

    /// One request as the service would have received it.
    struct Seen {
        let request: URLRequest
        let body: Data

        var url: String { request.url?.absoluteString ?? "" }
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
        var messages: [[String: Any]] { json["messages"] as? [[String: Any]] ?? [] }
        /// The instructions, wherever this protocol puts them.
        var system: String {
            (json["system"] as? String)
                ?? (messages.first { ["system", "developer"].contains($0["role"] as? String ?? "") }?["content"] as? String)
                ?? ""
        }
        var user: String { messages.last { $0["role"] as? String == "user" }?["content"] as? String ?? "" }
    }

    private static let lock = NSLock()
    private static var queued: [Response] = []
    private static var received: [Seen] = []

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        queued = []
        received = []
    }

    static func queue(_ responses: Response...) {
        lock.lock(); defer { lock.unlock() }
        queued += responses
    }

    static var seen: [Seen] {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    /// A session whose every request is answered here.
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudStub.self]
        return URLSession(configuration: configuration)
    }

    /// A client over the stub, with its own memory of refused parameters and
    /// no pause before a retry.
    static func client() -> CloudLLMClient {
        CloudLLMClient(session: session(), memory: KnobMemory(), retryDelay: 0)
    }

    // MARK: URLProtocol

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        // URLSession hands a POST body over as a stream, not as `httpBody`.
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        Self.lock.lock()
        Self.received.append(Seen(request: request, body: body))
        let response = Self.queued.isEmpty ? nil : Self.queued.removeFirst()
        Self.lock.unlock()

        guard let response else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))   // nothing queued
            return
        }
        if let code = response.failure {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status,
                                   httpVersion: "HTTP/1.1", headerFields: response.headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        for chunk in response.chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

// MARK: - Wire formats, as the services document them

/// Claude's Messages API event stream.
enum ClaudeStream {
    private static func line(_ object: [String: Any]) -> [String] {
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return ["event: \(object["type"] as? String ?? "")", "data: \(json)", ""]
    }

    static func start(model: String = "claude-opus-5-5") -> [String] {
        line(["type": "message_start",
              "message": ["id": "msg_01", "type": "message", "role": "assistant", "content": [],
                          "model": model, "stop_reason": NSNull(), "stop_sequence": NSNull()]])
    }

    /// A thinking block as it arrives with the default display: an empty
    /// thinking delta, a signature, and no text.
    static func thinking(index: Int = 0) -> [String] {
        line(["type": "content_block_start", "index": index,
              "content_block": ["type": "thinking", "thinking": "", "signature": ""]])
        + line(["type": "content_block_delta", "index": index, "delta": ["type": "thinking_delta", "thinking": ""]])
        + line(["type": "content_block_delta", "index": index,
                "delta": ["type": "signature_delta", "signature": "EqQBCgIYAhIM1gbcDa9GJwZA2b3h"]])
        + line(["type": "content_block_stop", "index": index])
    }

    static func text(_ pieces: [String], index: Int = 1) -> [String] {
        line(["type": "content_block_start", "index": index, "content_block": ["type": "text", "text": ""]])
        + pieces.flatMap { line(["type": "content_block_delta", "index": index,
                                 "delta": ["type": "text_delta", "text": $0]]) }
        + line(["type": "content_block_stop", "index": index])
    }

    static func stop(_ reason: String, details: [String: Any]? = nil) -> [String] {
        var delta: [String: Any] = ["stop_reason": reason, "stop_sequence": NSNull()]
        if let details { delta["stop_details"] = details }
        return line(["type": "message_delta", "delta": delta, "usage": ["output_tokens": 12]])
            + line(["type": "message_stop"])
    }

    static let ping = ["event: ping", #"data: {"type": "ping"}"#, ""]

    /// A whole, ordinary reply: a thinking block, the text, a clean stop.
    static func reply(_ pieces: String...) -> CloudStub.Response {
        .events(start() + thinking() + text(pieces) + stop("end_turn"))
    }

    static func error(_ type: String, _ message: String, status: Int) -> CloudStub.Response {
        .json(["type": "error", "error": ["type": type, "message": message], "request_id": "req_01"], status: status)
    }
}

/// OpenAI-style chat-completions chunks, which Gemini and custom servers also send.
enum ChatStream {
    static func chunk(_ delta: [String: Any], finish: String? = nil) -> String {
        let object: [String: Any] = [
            "id": "chatcmpl-1", "object": "chat.completion.chunk", "created": 1_790_000_000, "model": "m",
            "choices": [["index": 0, "delta": delta, "finish_reason": finish as Any? ?? NSNull()]],
        ]
        return "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    static func lines(_ pieces: [String], finish: String? = "stop", done: Bool = true) -> [String] {
        var lines = [chunk(["role": "assistant", "content": ""]), ""]
        for piece in pieces { lines += [chunk(["content": piece]), ""] }
        if let finish { lines += [chunk([:], finish: finish), ""] }
        if done { lines += ["data: [DONE]", ""] }
        return lines
    }

    static func reply(_ pieces: String...) -> CloudStub.Response { .events(lines(pieces)) }

    static func error(_ message: String, type: String? = nil, code: String? = nil, status: Int) -> CloudStub.Response {
        var error: [String: Any] = ["message": message]
        if let type { error["type"] = type }
        if let code { error["code"] = code }
        return .json(["error": error], status: status)
    }
}

// MARK: - Connections

extension CloudConnection {
    static let testKey = "sk-test-SECRET-0123456789"

    static func test(_ provider: AIProvider, model: String? = nil, key: String? = nil,
                     baseURL: String? = nil) -> CloudConnection {
        CloudConnection(provider: provider,
                        baseURL: baseURL ?? (provider == .custom ? "http://localhost:11434/v1" : provider.defaultBaseURL),
                        apiKey: key ?? (provider == .custom ? "" : testKey),
                        model: model ?? (provider == .custom ? "qwen2.5:7b" : provider.defaultModel))
    }

    /// A whole reply in this connection's own wire format.
    func reply(_ pieces: String...) -> CloudStub.Response {
        switch provider.wire {
        case .anthropicMessages: return .events(ClaudeStream.start() + ClaudeStream.thinking() + ClaudeStream.text(pieces) + ClaudeStream.stop("end_turn"))
        case .openAIChat: return .events(ChatStream.lines(pieces))
        }
    }
}

extension XCTestCase {
    /// Runs `work`, which must fail, and hands back the failure it threw.
    func failureOf(_ work: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async -> CloudFailure? {
        do {
            try await work()
            XCTFail("expected a failure", file: file, line: line)
            return nil
        } catch let failure as CloudFailure {
            return failure
        } catch {
            XCTFail("expected a CloudFailure, got \(error)", file: file, line: line)
            return nil
        }
    }
}

/// Collects what a `@Sendable` callback is handed.
final class Collected<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Value] = []

    func add(_ value: Value) {
        lock.lock(); defer { lock.unlock() }
        items.append(value)
    }

    var values: [Value] {
        lock.lock(); defer { lock.unlock() }
        return items
    }
}
