import Foundation
import Combine
import AppKit

/// How the app renders regardless of the system setting.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// Forces (or releases) the whole app's appearance — window chrome and the
    /// theme's dynamic colors both follow NSApp.appearance.
    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// App-wide preferences, persisted in UserDefaults. Local by default — an
/// external AI is opt-in and needs the user's own key.
final class AppSettings: ObservableObject {
    // MARK: External AI
    //
    // Notes, titles, reshapes, follow-ups and Ask run on the Mac unless the
    // user switches an external AI on AND has set one up. Only text is ever
    // sent, with the user's own key, straight to the service they chose.

    /// The switch. Off by default. (Its UserDefaults key dates from when this
    /// was called cloud notes, so a choice made then still stands.)
    @Published var externalAIEnabled: Bool { didSet { d.set(externalAIEnabled, forKey: Keys.enabled) } }
    /// Which service is chosen.
    @Published var aiProvider: AIProvider { didSet { d.set(aiProvider.rawValue, forKey: Keys.provider) } }
    /// The custom endpoint's address. The presets know their own.
    @Published var customBaseURL: String { didSet { d.set(customBaseURL, forKey: Keys.customBaseURL) } }
    /// The user has read what an external AI is sent, and switched it on anyway.
    @Published var externalAIConsented: Bool { didSet { d.set(externalAIConsented, forKey: Keys.consented) } }
    /// One key per provider, kept in the Keychain and nowhere else.
    @Published private var apiKeys: [AIProvider: String] = [:]
    /// The model chosen for each provider; absent means the preset's default.
    @Published private var chosenModels: [AIProvider: String] = [:]
    /// Each provider's model list as last fetched, so the picker has
    /// something to show before the next fetch (and offline).
    @Published private var modelLists: [AIProvider: [AIModel]] = [:]

    @Published var hasOnboarded: Bool { didSet { d.set(hasOnboarded, forKey: "hasOnboarded") } }
    /// Save each meeting's audio locally (enables "Improve transcript"). On by
    /// default; the files stay next to the meeting JSON, ~15 MB per hour.
    @Published var keepAudio: Bool { didSet { d.set(keepAudio, forKey: "keepAudio") } }
    /// The microphone to record from — a device UID; empty = Automatic
    /// (Seal avoids Bluetooth mics so headphones keep full-quality playback).
    @Published var preferredMicUID: String { didSet { d.set(preferredMicUID, forKey: "preferredMicUID") } }
    /// The chosen device's name, kept so the picker can still show it (as
    /// "not connected") when the device is unplugged.
    @Published var preferredMicName: String { didSet { d.set(preferredMicName, forKey: "preferredMicName") } }
    /// Record what plays on the Mac (the call's other side). On by default;
    /// a change applies from the next recording.
    @Published var captureSystemAudio: Bool { didSet { d.set(captureSystemAudio, forKey: "captureSystemAudio") } }

    @Published var appearance: AppAppearance { didSet { d.set(appearance.rawValue, forKey: "appearance"); appearance.apply() } }
    /// Offer to record when a call app starts using the microphone. On by default.
    @Published var suggestRecording: Bool { didSet { d.set(suggestRecording, forKey: "suggestRecording") } }
    /// Start recording on that signal without asking. Off by default, and
    /// deliberately so: "Seal never records without you saying so" should stay
    /// true unless the user explicitly trades it away here.
    @Published var autoStartOnMeeting: Bool { didSet { d.set(autoStartOnMeeting, forKey: "autoStartOnMeeting") } }
    /// When a recording overlapped a call and every call app has let go of the
    /// microphone, stop on their behalf. On by default.
    @Published var autoStopAfterMeeting: Bool { didSet { d.set(autoStopAfterMeeting, forKey: "autoStopAfterMeeting") } }
    /// Name recordings after the calendar event they overlap and note who was
    /// invited (YAR-36, Pro). Off by default — reading the calendar is opt-in
    /// like every integration, and macOS asks its own permission on top.
    @Published var calendarContextEnabled: Bool { didSet { d.set(calendarContextEnabled, forKey: "calendarContextEnabled") } }
    /// The user's own name, for the notes and Ask: "Dmytro will send the
    /// deck" reads as notes; "the user will send the deck" reads as a log.
    /// Optional, and only ever read on this Mac.
    @Published var userName: String { didSet { d.set(userName, forKey: "userName") } }
    /// While recording, catch what is shared in the call's window as the
    /// slide changes (`SlideCatcher`) — that window only, on this Mac. On by
    /// default; the first catch says so, and where to turn it off.
    @Published var catchSlides: Bool { didSet { d.set(catchSlides, forKey: "catchSlides") } }
    /// The first caught slide has said where this is switched off.
    @Published var slideCatchIntroduced: Bool { didSet { d.set(slideCatchIntroduced, forKey: "slideCatchIntroduced") } }
    /// Star the moments someone says your name, or a decision or a task is
    /// said (`AutoStar`). On by default.
    @Published var autoStars: Bool { didSet { d.set(autoStars, forKey: "autoStars") } }

    private let d: UserDefaults
    private let secrets: SecretStore
    private let entitled: () -> Bool

    private enum Keys {
        static let enabled = "cloudNotesEnabled"
        static let provider = "aiProvider"
        static let customBaseURL = "aiCustomBaseURL"
        static let consented = "externalAIConsented"
        static func model(_ provider: AIProvider) -> String { "aiModel.\(provider.rawValue)" }
        static func modelList(_ provider: AIProvider) -> String { "aiModelList.\(provider.rawValue)" }
    }

    /// What the one "OpenAI-compatible endpoint" of Seal 1.5 and earlier was
    /// stored as, and the defaults it used when a field was never touched.
    private enum Legacy {
        static let keyAccount = "cloudAPIKey"
        static let baseURL = "cloudBaseURL"
        static let model = "cloudModel"
        static let defaultBaseURL = "https://api.openai.com/v1"
        static let defaultModel = "gpt-4o-mini"
    }

    /// - Parameters:
    ///   - defaults: where preferences live. Tests pass a scratch suite.
    ///   - secrets: where API keys live: the Keychain, except in a demo run,
    ///     which must never read or write a real key.
    ///   - entitled: whether this install may use an external AI at all.
    ///   - migrate: carry settings saved by an earlier build onto the
    ///     provider scheme. Off under the test host and in demo runs: both
    ///     see the real preferences but not the real Keychain, and migrating
    ///     through that would mark the move as done and strand the key.
    init(defaults: UserDefaults = .standard,
         secrets: SecretStore? = nil,
         entitled: (() -> Bool)? = nil,
         migrate: Bool? = nil) {
        let underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let secrets = secrets ?? (DemoMode.isActive ? InMemorySecrets(DemoMode.secrets) : KeychainSecrets())
        d = defaults
        self.secrets = secrets
        self.entitled = entitled ?? { EntitlementService.shared?.allows(.byoCloudKey) ?? false }

        if migrate ?? (!underTest && !DemoMode.isActive) {
            // The API key lives in the macOS Keychain, not UserDefaults. Migrate any
            // legacy plaintext key an earlier build may have stored in UserDefaults
            // — and let go of the plaintext copy only once the Keychain holds it.
            if let legacy = defaults.string(forKey: Legacy.keyAccount), !legacy.isEmpty {
                secrets.setSecret(legacy, for: Legacy.keyAccount)
                if secrets.secret(for: Legacy.keyAccount) == legacy {
                    defaults.removeObject(forKey: Legacy.keyAccount)
                }
            }
            // The Keychain service was renamed com.yarem.LocalScribe → com.yarem.Seal
            // in the 2026 rename; carry an existing key across to the new service, once.
            if secrets is KeychainSecrets {
                Keychain.migrateService(account: Legacy.keyAccount, from: "com.yarem.LocalScribe")
            }
            Self.migrateLegacyEndpoint(defaults: defaults, secrets: secrets)
        }

        externalAIEnabled = d.bool(forKey: Keys.enabled)
        aiProvider = AIProvider(rawValue: d.string(forKey: Keys.provider) ?? "") ?? .claude
        customBaseURL = d.string(forKey: Keys.customBaseURL) ?? ""
        externalAIConsented = d.bool(forKey: Keys.consented)
        hasOnboarded = d.bool(forKey: "hasOnboarded")
        keepAudio = d.object(forKey: "keepAudio") == nil ? true : d.bool(forKey: "keepAudio")
        preferredMicUID = d.string(forKey: "preferredMicUID") ?? ""
        preferredMicName = d.string(forKey: "preferredMicName") ?? ""
        captureSystemAudio = d.object(forKey: "captureSystemAudio") == nil ? true : d.bool(forKey: "captureSystemAudio")
        appearance = AppAppearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system
        suggestRecording = d.object(forKey: "suggestRecording") == nil ? true : d.bool(forKey: "suggestRecording")
        autoStartOnMeeting = d.bool(forKey: "autoStartOnMeeting")
        autoStopAfterMeeting = d.object(forKey: "autoStopAfterMeeting") == nil ? true : d.bool(forKey: "autoStopAfterMeeting")
        calendarContextEnabled = d.bool(forKey: "calendarContextEnabled")
        userName = d.string(forKey: "userName") ?? ""
        catchSlides = d.object(forKey: "catchSlides") == nil ? true : d.bool(forKey: "catchSlides")
        slideCatchIntroduced = d.bool(forKey: "slideCatchIntroduced")
        autoStars = d.object(forKey: "autoStars") == nil ? true : d.bool(forKey: "autoStars")


        for provider in AIProvider.allCases {
            apiKeys[provider] = secrets.secret(for: provider.keychainAccount)
            chosenModels[provider] = d.string(forKey: Keys.model(provider))
            if let data = d.data(forKey: Keys.modelList(provider)),
               let list = try? JSONDecoder().decode([AIModel].self, from: data) {
                modelLists[provider] = list
            }
        }
    }

    /// Moves the single endpoint of Seal 1.5 and earlier (an address, a key
    /// and a model) onto the provider scheme, once: to the preset whose
    /// endpoint it was, or to Custom with the address exactly as it was
    /// typed. What the install effectively used is kept, including the
    /// defaults of fields nobody touched, so it keeps working as it did.
    private static func migrateLegacyEndpoint(defaults d: UserDefaults, secrets: SecretStore) {
        guard d.object(forKey: Keys.provider) == nil else { return }   // already on the provider scheme
        let key = secrets.secret(for: Legacy.keyAccount)
        let savedURL = d.string(forKey: Legacy.baseURL)
        let savedModel = d.string(forKey: Legacy.model)
        let wasOn = d.bool(forKey: Keys.enabled)
        // An install that never set the endpoint up has nothing to carry.
        guard !key.isEmpty || savedURL != nil || savedModel != nil || wasOn else { return }

        let baseURL = savedURL ?? Legacy.defaultBaseURL
        let provider = AIProvider.matching(baseURL: baseURL)
        d.set(provider.rawValue, forKey: Keys.provider)
        d.set(savedModel ?? Legacy.defaultModel, forKey: Keys.model(provider))
        if provider == .custom { d.set(baseURL, forKey: Keys.customBaseURL) }
        if !key.isEmpty {
            secrets.setSecret(key, for: provider.keychainAccount)
            // Moved, not copied — but only once the new home really holds it.
            if secrets.secret(for: provider.keychainAccount) == key {
                secrets.setSecret("", for: Legacy.keyAccount)
            }
        }
        // Switched on with a key means the choice to send text out was
        // already made; it isn't asked again.
        if wasOn && !key.isEmpty { d.set(true, forKey: Keys.consented) }
    }

    func apiKey(for provider: AIProvider) -> String { apiKeys[provider] ?? "" }

    func setAPIKey(_ key: String, for provider: AIProvider) {
        guard apiKeys[provider] != key else { return }
        apiKeys[provider] = key
        secrets.setSecret(key.trimmingCharacters(in: .whitespacesAndNewlines), for: provider.keychainAccount)
    }

    /// The model chosen for a provider, or the preset's default.
    func model(for provider: AIProvider) -> String { chosenModels[provider] ?? provider.defaultModel }

    func setModel(_ model: String, for provider: AIProvider) {
        guard chosenModels[provider] != model else { return }
        chosenModels[provider] = model
        d.set(model, forKey: Keys.model(provider))
    }

    /// The provider's model list as last fetched; empty until one has been.
    func models(for provider: AIProvider) -> [AIModel] { modelLists[provider] ?? [] }

    func setModels(_ models: [AIModel], for provider: AIProvider) {
        guard modelLists[provider] != models else { return }
        modelLists[provider] = models
        d.set(try? JSONEncoder().encode(models), forKey: Keys.modelList(provider))
    }

    func baseURL(for provider: AIProvider) -> String {
        provider == .custom ? customBaseURL : provider.defaultBaseURL
    }

    /// A provider's connection once it is fully set up; nil while its key,
    /// its address or its model is missing.
    func connection(for provider: AIProvider) -> CloudConnection? {
        let model = self.model(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, var connection = listingConnection(for: provider, model: model) else { return nil }
        connection.maxOutputTokens = models(for: provider).first { $0.id == model }?.maxOutputTokens
        return connection
    }

    /// Enough to ask a provider which models it has: a key (where one is
    /// needed) and an address, but no model yet.
    func listingConnection(for provider: AIProvider, model: String = "") -> CloudConnection? {
        let key = apiKey(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
        let base = baseURL(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !provider.requiresKey || !key.isEmpty else { return nil }
        return CloudConnection(provider: provider, baseURL: base, apiKey: key, model: model)
    }

    /// The external AI in use right now, or nil when everything runs on the
    /// Mac: switched on AND fully set up AND the install is licensed for it.
    /// The entitlement check lives here — not just in Settings — so an
    /// install whose toggle was already on falls back to on-device notes
    /// rather than silently keeping a Pro feature. A half-finished setup
    /// (the switch on, no key yet) also stays on device, and the badge says
    /// so truthfully.
    var externalAI: CloudConnection? {
        guard externalAIEnabled, entitled() else { return nil }
        return connection(for: aiProvider)
    }

    /// Whether an external AI is in use. The privacy badge, the model
    /// download and the labels beside spinners all read this.
    var usingCloudNotes: Bool { externalAI != nil }

    /// Where notes, titles, reshapes, follow-ups and Ask run: the external AI
    /// when one is in use, the on-device model otherwise. Every caller asks
    /// here, so the choice is made in exactly one place.
    var notesBackend: NotesBackend {
        externalAI.map { .cloud($0) } ?? onDeviceBackend
    }

    /// The on-device model, whatever else is switched on — what a job falls
    /// back to when the external AI fails.
    var onDeviceBackend: NotesBackend { .localEmbedded(model: embeddedModelID) }

    /// The on-device model id, chosen automatically by the machine's RAM — the
    /// user never picks it. Powers notes/titles/chat when not using the cloud.
    var embeddedModelID: String { MLXEngine.defaultModelID }

}
