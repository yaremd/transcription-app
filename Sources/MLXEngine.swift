import Foundation
import OSLog
import Hub
import Tokenizers
import MLX
import MLXLLM
import MLXLMCommon
import MLXHuggingFace

/// On-device LLM used for notes, titles, and Ask — the shipping replacement
/// for the dev-time Ollama backend. Runs a small instruct model locally via
/// MLX (Apple Silicon), auto-downloading its weights from Hugging Face on
/// first use, exactly like WhisperKit fetches its speech models. Nothing
/// leaves the Mac.
///
/// The model is loaded once and reused. Loading and generation are serialized
/// by the actor so the single in-memory model is never used concurrently.
actor MLXEngine {
    static let shared = MLXEngine()

    struct EngineError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// On-device model ids — both 4-bit and strongly multilingual (English /
    /// Ukrainian / Russian), same family so prompts transfer between them.
    static let model7B = "mlx-community/Qwen2.5-7B-Instruct-4bit"   // ~4.3 GB
    static let model3B = "mlx-community/Qwen2.5-3B-Instruct-4bit"   // ~1.9 GB

    /// The model to use, chosen automatically by the machine's RAM (the user
    /// never picks). The 7B writes better notes but needs headroom alongside the
    /// OS and the speech model, so 8 GB Macs fall back to the 3B.
    static var defaultModelID: String {
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        return ramGB >= 12 ? model7B : model3B
    }

    /// How much of a download that is, for whoever is about to get it.
    static var defaultModelSize: String { defaultModelID == model7B ? "4.3 GB" : "1.9 GB" }

    /// MLX only runs on Apple Silicon; Intel Macs fall back to the cloud option.
    static var isSupported: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// MLX keeps memory it has finished with in a buffer cache of its own,
    /// ready to hand to the next array of the same size, and by default gives
    /// it back to macOS only past 95% of the GPU's working set — about 36 GB on
    /// a 48 GB Mac. Almost nothing in it is used again: the model's memory of
    /// what it has read (its KV cache) grows in steps, each outgrown copy goes
    /// into the cache, and a cached buffer is only reused for a request within
    /// 32 KB of its own size. Measured on 2026-11-23: one job on a half-hour
    /// meeting's transcript (about 8,000 tokens) left 10 GB in the cache — the
    /// model's 4.3 GB plus 5.7 GB of leftovers — and Seal's footprint stayed at
    /// 10.4 GB after the idle unload. After four days of ordinary use it held
    /// 22 GB, and macOS had swapped 35 GB to disk to make room. With the cap
    /// and the emptying below, the same job leaves nothing behind and the
    /// footprint falls to about 240 MB once the model is let go
    /// (`MLXEngineIdleUnloadTests`).
    ///
    /// So the cache is capped, and emptied whenever a job ends or the model is
    /// let go. 256 MB still holds everything one layer works with while the
    /// model reads a 512-token piece of a prompt, so buffers are reused inside
    /// a job as before; what no longer survives is what a job leaves behind.
    static let bufferCacheLimit = 256 * 1024 * 1024
    /// Set before the first model load; nothing touches MLX until then, so an
    /// Intel Mac (or a Mac that never makes notes) never initializes it.
    private var bufferCacheLimited = false

    private var container: ModelContainer?
    private var loadedModelID: String?
    private var loadTask: Task<ModelContainer, Error>?

    /// 0…1 while the weights download on first use; 1 once the model is ready.
    private(set) var downloadProgress: Double = 0
    private var progressObserver: (@Sendable (Double) -> Void)?

    /// Frees the in-memory model under system memory pressure so a multi-GB model
    /// isn't pinned when the user isn't taking notes; it reloads from the on-disk
    /// weights (no re-download) on the next generate.
    private var pressureSource: DispatchSourceMemoryPressure?
    private var lastUsedAt = Date()
    /// On a mild (warning) event the model is only released after it's been idle
    /// this long — an active notes session keeps it; a critical event releases it
    /// regardless.
    private static let idleUnloadSeconds: TimeInterval = 30

    /// Idle unload: the model is freed this long after its last job, pressure
    /// or not. Loaded, it holds 2–4 GB of the Mac's memory for as long as the
    /// app runs; freed, the next job reloads it from disk in a few seconds —
    /// invisible under a notes job that takes a minute, and a short pause
    /// before the first Ask answer after a quiet spell. Nothing is downloaded
    /// again.
    private var idleUnloadAfter: TimeInterval = 5 * 60
    private var idleUnloadTask: Task<Void, Never>?
    private let log = Logger(subsystem: "com.yarem.Seal", category: "MLXEngine")

    /// Tests shorten the idle interval to seconds.
    func setIdleUnloadInterval(_ seconds: TimeInterval) {
        idleUnloadAfter = seconds
        if container != nil { scheduleIdleUnload() }
    }

    /// Lets the UI observe first-run download progress.
    func setProgressObserver(_ observer: (@Sendable (Double) -> Void)?) {
        progressObserver = observer
    }

    /// Run just before the model is pulled into RAM — used to free other large
    /// models first (the Whisper speech model) on memory-tight Macs.
    private var preLoadHook: (@Sendable () async -> Void)?
    func setPreLoadHook(_ hook: (@Sendable () async -> Void)?) { preLoadHook = hook }

    /// Whether the model weights are already loaded in memory (no download/UI needed).
    var isReady: Bool { container != nil }

    /// Generate a completion for a system + user prompt. One-shot: a fresh
    /// `ChatSession` per call so unrelated jobs (titles, notes) never share
    /// context. Downloads and loads the model on first call.
    ///
    /// With `onPartial`, the text is streamed: the callback receives the whole
    /// reply so far each time a token lands, so notes can appear as they are
    /// written instead of after a long silence.
    func generate(system: String,
                  user: String,
                  maxTokens: Int = 1200,
                  temperature: Float = 0.3,
                  modelID: String = MLXEngine.defaultModelID,
                  onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        guard Self.isSupported else {
            throw EngineError(message: "On-device notes need an Apple-silicon Mac. Turn on a cloud model in Settings to use notes here.")
        }
        lastUsedAt = Date()   // keeps the model from being released mid-session
        // What the job worked in is spare once `respond` returns — on a
        // failure too — and `touch()` hands it back.
        defer { touch() }
        let output = try await respond(system: system, user: user, maxTokens: maxTokens,
                                       temperature: temperature, modelID: modelID, onPartial: onPartial)
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EngineError(message: "The on-device model returned an empty response. Try again.")
        }
        return trimmed
    }

    /// One prompt through a fresh session. Everything the job holds — the
    /// model, the session, the KV cache it builds while reading the prompt —
    /// lives only inside this call, so by the time it returns, that memory is
    /// spare and can be handed back. That includes the weights of a model the
    /// idle unload let go of while a long job was still using it: they are
    /// only freed when the job's own hold on them ends, here.
    private func respond(system: String, user: String, maxTokens: Int, temperature: Float,
                         modelID: String, onPartial: (@Sendable (String) -> Void)?) async throws -> String {
        let container = try await ensureLoaded(modelID: modelID)
        let session = ChatSession(
            container,
            instructions: system,
            generateParameters: GenerateParameters(maxTokens: maxTokens, temperature: temperature))
        var text = ""
        for try await chunk in session.streamResponse(to: user) {
            text += chunk
            if chunk.contains("\n"), let enough = Self.beforeRepeating(text) {
                onPartial?(enough)
                return enough   // leaving the stream stops the model
            }
            onPartial?(text)
        }
        return text
    }

    /// A small model can get stuck, and then writes the same line, or the same
    /// few in turn, until it runs out of room: a minute of work for a list of
    /// two hundred equal lines. Three rounds of the same is stuck. The text up
    /// to the end of the first round, or nil while nothing goes around.
    static func beforeRepeating(_ text: String) -> String? {
        var lines: [(text: Substring, end: String.Index)] = []
        var start = text.startIndex
        while let end = text[start...].firstIndex(of: "\n") {   // the last line is still being written
            let line = text[start..<end]
            if !line.allSatisfy(\.isWhitespace) { lines.append((line, end)) }
            start = text.index(after: end)
        }
        for length in 1...4 where lines.count >= length * 3 {
            let last = lines.suffix(length * 3).map(\.text)
            let round = last.prefix(length)
            if last.dropFirst(length).prefix(length) == round, last.suffix(length) == round {
                return String(text[..<lines[lines.count - length * 2 - 1].end])
            }
        }
        return nil
    }

    /// Marks the model as in use right now: the idle clock restarts, and what
    /// the last job finished with goes back to macOS. Jobs call it as they
    /// start and finish; a streamed Ask answer's consumer calls it when the
    /// last token lands.
    func touch() {
        lastUsedAt = Date()
        returnSpareMemory()
        if container != nil { scheduleIdleUnload() }
    }

    /// Hands MLX's buffer cache back to macOS. The cache only ever holds
    /// memory no array is using, so this cannot disturb a job in progress; it
    /// keeps a finished job's leftovers, and a released model's weights, from
    /// staying inside Seal. See `bufferCacheLimit`.
    private func returnSpareMemory() {
        guard bufferCacheLimited else { return }   // MLX never used: nothing to return
        Memory.clearCache()
    }

    /// Pre-download / warm the model without generating (for onboarding).
    @discardableResult
    func prewarm(modelID: String = MLXEngine.defaultModelID) async throws -> Bool {
        _ = try await ensureLoaded(modelID: modelID)
        return true
    }

    // MARK: - Ask

    /// One meeting's Ask conversation. The `ChatSession` keeps every turn —
    /// and the model's KV cache for it — so the transcript is read into the
    /// model once and later questions only pay for what was said since. That
    /// is what makes asking *during* a meeting answer in seconds: the hour
    /// already spoken is already in memory.
    private final class Conversation {
        let session: ChatSession
        let modelID: String
        var feed = AskTranscriptFeed()
        var lastUsed = Date()

        init(session: ChatSession, modelID: String) {
            self.session = session
            self.modelID = modelID
        }
    }

    private var conversations: [UUID: Conversation] = [:]
    /// Each conversation pins its KV cache (hundreds of MB for a long
    /// meeting), so only the most recent couple of meetings keep one.
    private static let conversationCap = 2
    private static let askMaxTokens = 700

    /// Answers `question` about the meeting, streaming the reply. `lines` is
    /// the whole transcript as it stands; the conversation works out what the
    /// model hasn't read yet. A conversation whose transcript changed
    /// underneath it (a re-transcription, an edit) starts over on its own.
    func ask(meetingID: UUID,
             instructions: String,
             lines: [AskTranscriptFeed.Line],
             question: String,
             attachments: String? = nil,
             modelID: String = MLXEngine.defaultModelID) async throws -> AsyncThrowingStream<String, Error> {
        guard Self.isSupported else {
            throw EngineError(message: "Ask needs an Apple-silicon Mac. Turn on a cloud model in Settings to use it here.")
        }
        lastUsedAt = Date()
        let container = try await ensureLoaded(modelID: modelID)
        touch()

        var conversation = conversations[meetingID]
        if let existing = conversation, existing.modelID != modelID {
            conversations[meetingID] = nil
            conversation = nil
        }
        var step = conversation?.feed.update(with: lines) ?? .nothing
        if conversation == nil || isRestart(step) {
            let fresh = Conversation(
                session: ChatSession(container,
                                     instructions: instructions,
                                     generateParameters: GenerateParameters(maxTokens: Self.askMaxTokens, temperature: 0.3)),
                modelID: modelID)
            step = fresh.feed.update(with: lines)
            conversation = fresh
            retire(keeping: meetingID)
            conversations[meetingID] = fresh
        }
        guard let conversation else { throw EngineError(message: "Couldn't start the conversation.") }
        conversation.lastUsed = Date()

        // Files beside the question sit between what was said and the
        // question itself, so the model reads the meeting first and the
        // document in its light.
        let ask = (attachments.map { $0 + "\n\n" } ?? "") + "QUESTION: \(question)"
        let user: String
        switch step {
        case .nothing:
            user = ask
        case .append(let text):
            user = "SAID SINCE YOUR LAST ANSWER:\n\(text)\n\n" + ask
        case .restart(let text):
            user = "TRANSCRIPT SO FAR:\n\(text)\n\n" + ask
        }
        return conversation.session.streamResponse(to: user)
    }

    /// Forgets a meeting's conversation — after a failed answer, so the next
    /// question starts from a clean exchange rather than a half-recorded one,
    /// and when the user leaves the meeting's page (`conversationToRelease`).
    /// The memory it held goes back to macOS; an answer still streaming keeps
    /// its own until it finishes.
    func dropConversation(for meetingID: UUID) {
        guard conversations.removeValue(forKey: meetingID) != nil else { return }
        returnSpareMemory()
    }

    /// The conversation to let go of when the window moves from one page to
    /// another: the meeting just left, unless it is the one being recorded.
    ///
    /// Each conversation keeps the model's memory of the meeting it has read —
    /// up to about 0.75 GB for a long one — and a page the user has left will
    /// not be asked anything soon; coming back costs one re-read of the
    /// transcript, a few seconds. The meeting being recorded keeps its own:
    /// asking during the meeting is what the conversation is for, and a glance
    /// at an older meeting mid-call shouldn't cost the fast follow-ups. Moving
    /// from the live page to the saved one after Stop is the same meeting, so
    /// nothing is let go.
    static func conversationToRelease(leaving left: UUID?, entering entered: UUID?,
                                      recording: UUID?) -> UUID? {
        guard let left, left != entered, left != recording else { return nil }
        return left
    }

    private func isRestart(_ step: AskTranscriptFeed.Step) -> Bool {
        if case .restart = step { return true }
        return false
    }

    private func retire(keeping meetingID: UUID) {
        while conversations.count >= Self.conversationCap {
            guard let oldest = conversations
                .filter({ $0.key != meetingID })
                .min(by: { $0.value.lastUsed < $1.value.lastUsed }) else { return }
            conversations[oldest.key] = nil
        }
    }

    // MARK: - Loading

    /// Load the model once, downloading on first use. Concurrent callers share a
    /// single in-flight load task.
    private func ensureLoaded(modelID: String) async throws -> ModelContainer {
        limitBufferCache()
        if let container, loadedModelID == modelID { return container }
        if let loadTask, loadedModelID == modelID { return try await loadTask.value }

        // Free other resident big models (the Whisper speech model on a
        // memory-tight Mac) before we pull this one into RAM.
        await preLoadHook?()

        loadedModelID = modelID
        let hubApi = Self.makeHubApi()
        let downloader = HubSnapshotDownloader(hubApi: hubApi)
        let tokenizerLoader = TransformersTokenizerLoader()
        // Weights already on disk load without a download, so their progress
        // must not reach the UI: after an idle unload, every reload would
        // otherwise flash "Downloading the on-device notes model…".
        let cached = Self.isDownloaded(modelID, hubApi: hubApi)
        if cached { log.notice("MLXEngine: loading \(modelID, privacy: .public) from disk") }
        let task = Task { () throws -> ModelContainer in
            try await loadModelContainer(from: downloader, using: tokenizerLoader, id: modelID) { progress in
                guard !cached else { return }
                let fraction = progress.fractionCompleted
                Task { await self.updateProgress(fraction) }
            }
        }
        loadTask = task
        do {
            let loaded = try await task.value
            container = loaded
            downloadProgress = 1
            progressObserver?(1)
            lastUsedAt = Date()
            startPressureMonitoringIfNeeded()
            scheduleIdleUnload()
            return loaded
        } catch {
            // Allow a retry after a failed download/load.
            loadTask = nil
            loadedModelID = nil
            throw error
        }
    }

    private func updateProgress(_ fraction: Double) {
        downloadProgress = fraction
        progressObserver?(fraction)
    }

    /// Caps MLX's buffer cache before the first array exists — see
    /// `bufferCacheLimit`. The limit is process-wide, so it is set once.
    private func limitBufferCache() {
        guard !bufferCacheLimited else { return }
        Memory.cacheLimit = Self.bufferCacheLimit
        bufferCacheLimited = true
    }

    // MARK: - Memory scheduling

    /// Begins watching for system memory pressure once a model is loaded (a
    /// no-op if already watching, and never started before there's anything to
    /// release). On pressure the model is freed so its multi-GB footprint isn't
    /// pinned while the user is doing other things.
    private func startPressureMonitoringIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: DispatchQueue.global(qos: .utility))
        source.setEventHandler { [weak source] in
            let critical = source?.data.contains(.critical) ?? true
            Task { await MLXEngine.shared.handleMemoryPressure(critical: critical) }
        }
        source.resume()
        pressureSource = source
        log.notice("MLXEngine: memory-pressure monitoring active")
    }

    /// Releases the loaded model under memory pressure. A critical event always
    /// releases it; a warning only once the model has gone idle, so an
    /// in-progress notes session isn't yanked out from under the user. Weights
    /// stay on disk, so the next generate reloads without re-downloading. Ask
    /// conversations go with it — each one pins its own cache of the model's
    /// state, and the next question simply re-reads the transcript.
    ///
    /// Spare memory goes back first, on every event. That used to wait behind
    /// "nothing loaded, nothing to do" — which, with the model already gone, is
    /// exactly when everything left was spare memory, so Seal sat on gigabytes
    /// through every warning while macOS swapped to make room.
    private func handleMemoryPressure(critical: Bool) {
        returnSpareMemory()
        guard container != nil else { return }   // nothing loaded (or a load is mid-flight)
        if !critical && Date().timeIntervalSince(lastUsedAt) < Self.idleUnloadSeconds { return }
        release()
        log.notice("MLXEngine: released the model under \(critical ? "critical" : "warning", privacy: .public) memory pressure")
    }

    /// Arms (or re-arms) the idle unload for `idleUnloadAfter` from now.
    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        let delay = idleUnloadAfter
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.unloadIfIdle()
        }
    }

    /// The timer fired: free the model unless something used it since the
    /// timer was armed (a job re-arms it on every touch, so a fire that finds
    /// recent use is a stale timer, not a bug).
    private func unloadIfIdle() {
        guard container != nil else { return }
        guard Date().timeIntervalSince(lastUsedAt) >= idleUnloadAfter - 0.5 else { return }
        release()
        log.notice("MLXEngine: released the model after \(Int(self.idleUnloadAfter)) s idle; weights stay on disk")
    }

    /// Drops the model and every Ask conversation (each pins its own cache of
    /// the model's state), and hands their memory back to macOS — without
    /// that last step the weights only moved into MLX's buffer cache and
    /// stayed in Seal. The weights stay on disk, so the next job reloads in
    /// seconds and the UI's "ready" state is still true.
    private func release() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        conversations = [:]
        container = nil
        loadedModelID = nil
        loadTask = nil          // the completed load task also retains the model — drop it
        returnSpareMemory()
    }

    /// Whether a model's weights are already in the local download folder.
    private static func isDownloaded(_ modelID: String, hubApi: HubApi) -> Bool {
        let folder = hubApi.localRepoLocation(HubApi.Repo(id: modelID))
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        return files.contains { $0.hasSuffix(".safetensors") }
    }

    /// Models live under Application Support so they persist and stay out of the
    /// user's visible Documents folder.
    private static func makeHubApi() -> HubApi {
        if let copy = DemoMode.models { return HubApi(downloadBase: copy) }
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Seal/models", isDirectory: true)
        return HubApi(downloadBase: base)
    }
}

/// Adapts swift-transformers' `HubApi` (the same downloader WhisperKit already
/// uses) to MLX's `Downloader` protocol, so the LLM and the speech model share
/// one Hugging Face download stack.
private struct HubSnapshotDownloader: Downloader {
    let hubApi: HubApi

    func download(id: String,
                  revision: String?,
                  matching patterns: [String],
                  useLatest: Bool,
                  progressHandler: @Sendable @escaping (Progress) -> Void) async throws -> URL {
        try await hubApi.snapshot(from: id,
                                  revision: revision ?? "main",
                                  matching: patterns,
                                  progressHandler: progressHandler)
    }
}

/// Loads a Hugging Face tokenizer from a local model folder and adapts it to
/// MLX's `Tokenizer` protocol via the MLXHuggingFace macro.
private struct TransformersTokenizerLoader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let upstream = try await AutoTokenizer.from(modelFolder: directory)
        return #adaptHuggingFaceTokenizer(upstream)
    }
}
