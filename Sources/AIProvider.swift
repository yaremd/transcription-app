import Foundation

/// An external AI service Seal can hand a meeting's text to, with the user's
/// own API key. On-device is not one of these: it is the default, and it is
/// what runs whenever none of these is switched on and fully set up.
///
/// A preset knows its endpoint, so connecting one takes a key and a model.
/// The model ids below were read from each provider's own documentation on
/// 2026-11-10; they are only where a new connection starts — the picker in
/// Settings is filled from the provider's live model list.
enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case claude
    case openAI = "openai"
    case gemini
    /// Any server that speaks OpenAI's chat-completions protocol: OpenRouter,
    /// Groq, a local Ollama or LM Studio.
    case custom

    var id: String { rawValue }

    /// How the service is named in Settings.
    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .openAI: return "OpenAI"
        case .gemini: return "Gemini"
        case .custom: return "Custom"
        }
    }

    /// Who receives the text, for the sentences that say so.
    var company: String? {
        switch self {
        case .claude: return "Anthropic"
        case .openAI: return "OpenAI"
        case .gemini: return "Google"
        case .custom: return nil
        }
    }

    /// The protocol the service speaks.
    enum Wire: Sendable {
        /// Anthropic's Messages API.
        case anthropicMessages
        /// OpenAI's chat completions, which Gemini and most others also serve.
        case openAIChat
    }

    var wire: Wire { self == .claude ? .anthropicMessages : .openAIChat }

    /// The preset's endpoint. Custom has none of its own.
    var defaultBaseURL: String {
        switch self {
        case .claude: return "https://api.anthropic.com/v1"
        case .openAI: return "https://api.openai.com/v1"
        // Google's OpenAI-compatible mode (confirmed in its docs, still
        // labelled beta there): chat completions, streaming and the model
        // list all live under this prefix.
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .custom: return ""
        }
    }

    /// The model a new connection starts on.
    var defaultModel: String {
        switch self {
        case .claude: return "claude-opus-5-5"
        case .openAI: return "gpt-6-astra"
        case .gemini: return "gemini-3.8-flash"
        case .custom: return ""
        }
    }

    /// Where the user creates a key.
    var keysURL: URL? {
        switch self {
        case .claude: return URL(string: "https://platform.claude.com/settings/keys")
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .custom: return nil
        }
    }

    /// A local server answers without a key; the hosted services never do.
    var requiresKey: Bool { self != .custom }

    /// The Keychain account this provider's key is kept under.
    var keychainAccount: String { "aiKey.\(rawValue)" }

    /// The sampling temperature Seal asks for, or nil to leave it to the
    /// service. Claude's current API version rejects the parameter on every
    /// model, OpenAI's current models accept only their own default, and
    /// Google says to remove it for Gemini 3.6 and later (ignored today, an
    /// error in a later release). A custom endpoint is usually a small local
    /// model, which a low value keeps to the transcript — and if one refuses
    /// it, the request is sent again without (see `CloudLLMClient`).
    var temperature: Double? { self == .custom ? 0.2 : nil }

    /// The preset a saved OpenAI-compatible address belongs to: its own when
    /// the address is exactly that preset's endpoint, otherwise Custom, which
    /// keeps any address as it was typed.
    static func matching(baseURL: String) -> AIProvider {
        let wanted = normalized(baseURL)
        return [AIProvider.claude, .openAI, .gemini]
            .first { normalized($0.defaultBaseURL) == wanted } ?? .custom
    }

    private static func normalized(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

/// One model a provider offers, as its model list describes it.
struct AIModel: Codable, Equatable, Identifiable, Sendable {
    let id: String
    /// "Claude Opus 5.5" where the provider gives a name; otherwise the id.
    var name: String
    /// The most the model may write in one reply, when the list says.
    var maxOutputTokens: Int?

    /// Ids that are plainly not for writing text: the OpenAI-style lists
    /// carry no capability field, so embeddings, image, audio and moderation
    /// models are told apart by name. This only keeps the picker short — a
    /// model it hides can still be typed in by hand, and one it lets through
    /// by mistake fails the connection test in plain words.
    static func writesText(id: String) -> Bool {
        let name = id.lowercased()
        let other = ["embed", "image", "imagen", "dall-e", "veo", "sora", "video", "lyria",
                     "audio", "tts", "whisper", "transcri", "speech", "realtime", "-live",
                     "moderation", "rerank", "robotics", "computer-use", "babbage", "davinci"]
        return !other.contains { name.contains($0) }
    }
}

/// Everything a request to an external AI needs. Built by `AppSettings` only
/// when the chosen provider is fully set up.
struct CloudConnection: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let provider: AIProvider
    let baseURL: String
    let apiKey: String
    let model: String
    /// The provider's output limit for `model`, when its model list said.
    var maxOutputTokens: Int? = nil

    /// The name the privacy badge and the progress labels show: the service,
    /// or for a custom endpoint the host the text goes to.
    var displayName: String {
        guard provider == .custom else { return provider.displayName }
        guard var host = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host,
              !host.isEmpty else { return "your server" }
        for prefix in ["api.", "www."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        return host
    }

    /// The endpoint is on this Mac, so the text never crosses the network.
    var isOnThisMac: Bool {
        guard let host = URL(string: baseURL)?.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    /// The key never appears in a description, so a stray `print`, `dump` or
    /// interpolated error cannot leak it.
    var description: String {
        "\(provider.rawValue) \(model) at \(baseURL) (key \(apiKey.isEmpty ? "absent" : "hidden"))"
    }
    var debugDescription: String { description }
    var customMirror: Mirror {
        Mirror(self, children: ["provider": provider.rawValue, "baseURL": baseURL, "model": model,
                                "apiKey": apiKey.isEmpty ? "absent" : "hidden"])
    }
}
