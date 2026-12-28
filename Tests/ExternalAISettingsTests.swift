import XCTest
@testable import Seal

/// The settings behind an external AI: which service, one key each, the
/// model, and above all the single decision of where a job runs. On-device
/// is the default and stays the answer whenever the external AI is off, half
/// set up, or not this install's to use.
final class ExternalAISettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var secrets: InMemorySecrets!
    private var suite = ""

    override func setUpWithError() throws {
        suite = "ExternalAISettingsTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        secrets = InMemorySecrets()
    }

    override func tearDown() {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func settings(entitled: Bool = true) -> AppSettings {
        AppSettings(defaults: defaults, secrets: secrets, entitled: { entitled }, migrate: true)
    }

    private func localModel(_ backend: NotesBackend) -> String? {
        if case .localEmbedded(let model) = backend { return model }
        return nil
    }

    private func connection(_ backend: NotesBackend) -> CloudConnection? {
        if case .cloud(let connection) = backend { return connection }
        return nil
    }

    // MARK: On-device is the default

    func testAFreshInstallRunsEverythingOnTheMac() {
        let s = settings()
        XCTAssertFalse(s.externalAIEnabled)
        XCTAssertFalse(s.externalAIConsented)
        XCTAssertFalse(s.usingCloudNotes)
        XCTAssertNil(s.externalAI)
        XCTAssertEqual(localModel(s.notesBackend), s.embeddedModelID)
        XCTAssertEqual(s.aiProvider, .claude, "the first service offered")
        XCTAssertNil(defaults.object(forKey: "aiProvider"), "nothing is written until the user chooses something")
    }

    func testEachPresetStartsOnItsOwnEndpointAndModel() {
        let s = settings()
        XCTAssertEqual(s.model(for: .claude), "claude-opus-5-5")
        XCTAssertEqual(s.baseURL(for: .claude), "https://api.anthropic.com/v1")
        XCTAssertEqual(s.model(for: .openAI), "gpt-6-astra")
        XCTAssertEqual(s.baseURL(for: .openAI), "https://api.openai.com/v1")
        XCTAssertEqual(s.model(for: .gemini), "gemini-3.8-flash")
        XCTAssertEqual(s.baseURL(for: .gemini), "https://generativelanguage.googleapis.com/v1beta/openai")
        XCTAssertEqual(s.model(for: .custom), "", "a custom endpoint's model is the user's to name")
        XCTAssertEqual(s.baseURL(for: .custom), "")
    }

    func testSwitchedOnWithoutAKeyStillRunsOnTheMac() {
        let s = settings()
        s.externalAIEnabled = true
        XCTAssertNil(s.externalAI, "half set up is not set up")
        XCTAssertFalse(s.usingCloudNotes, "so the badge keeps saying on-device, truthfully")
        XCTAssertNotNil(localModel(s.notesBackend))
    }

    func testAKeyAloneSendsNothingWhileTheSwitchIsOff() {
        let s = settings()
        s.setAPIKey("sk-ant-test", for: .claude)
        XCTAssertNil(s.externalAI)
        XCTAssertNotNil(localModel(s.notesBackend))
    }

    // MARK: The one place that chooses

    func testOnWithAKeyEveryJobGoesToTheChosenService() throws {
        let s = settings()
        s.setAPIKey("  sk-ant-test\n", for: .claude)
        s.externalAIEnabled = true
        let claude = try XCTUnwrap(connection(s.notesBackend))
        XCTAssertEqual(claude.provider, .claude)
        XCTAssertEqual(claude.baseURL, "https://api.anthropic.com/v1")
        XCTAssertEqual(claude.apiKey, "sk-ant-test", "a pasted key loses the space and newline it came with")
        XCTAssertEqual(claude.model, "claude-opus-5-5")
        XCTAssertTrue(s.usingCloudNotes)
        XCTAssertEqual(s.notesBackend.label, "Claude")
    }

    func testEachServiceKeepsItsOwnKeyAndModel() throws {
        let s = settings()
        s.externalAIEnabled = true
        s.setAPIKey("sk-ant-1", for: .claude)
        s.setAPIKey("sk-oai-2", for: .openAI)
        s.setAPIKey("AIza-3", for: .gemini)
        s.setModel("claude-sonnet-5-5", for: .claude)
        s.setModel("gpt-6.1-terra", for: .openAI)

        XCTAssertEqual(secrets.secret(for: "aiKey.claude"), "sk-ant-1")
        XCTAssertEqual(secrets.secret(for: "aiKey.openai"), "sk-oai-2")
        XCTAssertEqual(secrets.secret(for: "aiKey.gemini"), "AIza-3")

        s.aiProvider = .openAI
        let openAI = try XCTUnwrap(s.externalAI)
        XCTAssertEqual([openAI.apiKey, openAI.model, openAI.baseURL], ["sk-oai-2", "gpt-6.1-terra", "https://api.openai.com/v1"])
        s.aiProvider = .gemini
        XCTAssertEqual(s.externalAI?.apiKey, "AIza-3")
        XCTAssertEqual(s.externalAI?.model, "gemini-3.8-flash")
        s.aiProvider = .claude
        XCTAssertEqual(s.externalAI?.model, "claude-sonnet-5-5", "switching away and back loses nothing")
    }

    func testKeysNeverTouchUserDefaults() {
        let s = settings()
        s.setAPIKey("sk-ant-very-secret", for: .claude)
        s.setAPIKey("sk-or-also-secret", for: .custom)
        let stored = defaults.persistentDomain(forName: suite) ?? [:]
        XCTAssertFalse("\(stored)".contains("secret"), "keys live in the Keychain and nowhere else")
    }

    func testACustomEndpointNeedsAnAddressAndAModelButNoKey() throws {
        let s = settings()
        s.externalAIEnabled = true
        s.aiProvider = .custom
        XCTAssertNil(s.externalAI)
        s.customBaseURL = "http://localhost:11434/v1"
        XCTAssertNil(s.externalAI, "no model yet")
        XCTAssertNotNil(s.listingConnection(for: .custom), "but enough to ask the server what it has")
        s.setModel("qwen2.5:7b", for: .custom)
        let local = try XCTUnwrap(s.externalAI)
        XCTAssertEqual(local.apiKey, "")
        XCTAssertEqual(local.displayName, "localhost")
        XCTAssertTrue(local.isOnThisMac)
    }

    func testAHostedServiceCannotEvenListModelsWithoutAKey() {
        let s = settings()
        XCTAssertNil(s.listingConnection(for: .claude))
        s.setAPIKey("sk-ant-1", for: .claude)
        XCTAssertEqual(s.listingConnection(for: .claude)?.model, "")
    }

    func testAnInstallNotEntitledToItStaysOnTheMac() {
        let s = settings(entitled: false)
        s.setAPIKey("sk-ant-1", for: .claude)
        s.externalAIEnabled = true
        XCTAssertNil(s.externalAI)
        XCTAssertFalse(s.usingCloudNotes)
        XCTAssertNotNil(localModel(s.notesBackend))
    }

    func testTheOnDeviceBackendIsAlwaysThere() {
        let s = settings()
        s.setAPIKey("sk-ant-1", for: .claude)
        s.externalAIEnabled = true
        XCTAssertEqual(localModel(s.onDeviceBackend), s.embeddedModelID, "what a failed external job falls back to")
    }

    func testTheModelListIsRememberedAndGivesTheModelsOutputLimit() throws {
        let s = settings()
        s.setAPIKey("sk-ant-1", for: .claude)
        s.externalAIEnabled = true
        XCTAssertNil(s.externalAI?.maxOutputTokens)
        s.setModels([AIModel(id: "claude-opus-5-5", name: "Claude Opus 5.5", maxOutputTokens: 128_000),
                     AIModel(id: "claude-haiku-4-5", name: "Claude Haiku 4.5", maxOutputTokens: 32_000)], for: .claude)
        XCTAssertEqual(s.externalAI?.maxOutputTokens, 128_000)
        s.setModel("claude-haiku-4-5", for: .claude)
        XCTAssertEqual(s.externalAI?.maxOutputTokens, 32_000)

        let reopened = settings()
        XCTAssertEqual(reopened.models(for: .claude).map(\.name), ["Claude Opus 5.5", "Claude Haiku 4.5"],
                       "the picker has something to show before the next fetch")
        XCTAssertTrue(reopened.models(for: .openAI).isEmpty)
    }

    func testEverythingSurvivesARelaunch() throws {
        let s = settings()
        s.aiProvider = .gemini
        s.setAPIKey("AIza-3", for: .gemini)
        s.setModel("gemini-4-argon", for: .gemini)
        s.customBaseURL = "https://openrouter.ai/api/v1"
        s.externalAIConsented = true
        s.externalAIEnabled = true

        let reopened = settings()
        XCTAssertTrue(reopened.externalAIEnabled)
        XCTAssertTrue(reopened.externalAIConsented)
        XCTAssertEqual(reopened.aiProvider, .gemini)
        XCTAssertEqual(reopened.customBaseURL, "https://openrouter.ai/api/v1")
        let gemini = try XCTUnwrap(reopened.externalAI)
        XCTAssertEqual([gemini.apiKey, gemini.model], ["AIza-3", "gemini-4-argon"])
    }

    // MARK: Settings saved by Seal 1.5 and earlier

    func testAnOldOpenAISetupLandsOnTheOpenAIPresetAsItWas() throws {
        // 1.5 with the cloud toggle on, a key, and both other fields never touched.
        defaults.set(true, forKey: "cloudNotesEnabled")
        secrets.setSecret("sk-old-openai", for: "cloudAPIKey")

        let s = settings()
        XCTAssertEqual(s.aiProvider, .openAI)
        let openAI = try XCTUnwrap(s.externalAI, "it was working before the update and still is")
        XCTAssertEqual(openAI.apiKey, "sk-old-openai")
        XCTAssertEqual(openAI.baseURL, "https://api.openai.com/v1")
        XCTAssertEqual(openAI.model, "gpt-4o-mini", "the model it effectively used, not a new and dearer default")
        XCTAssertTrue(s.externalAIConsented, "already on with a key: the choice to send text out isn't asked again")
        XCTAssertEqual(secrets.secret(for: "aiKey.openai"), "sk-old-openai")
        XCTAssertEqual(secrets.secret(for: "cloudAPIKey"), "", "the key moved; no stale copy is left behind")
    }

    func testAnOldCustomEndpointStaysExactlyWhereItPointed() throws {
        defaults.set(true, forKey: "cloudNotesEnabled")
        defaults.set("https://openrouter.ai/api/v1", forKey: "cloudBaseURL")
        defaults.set("anthropic/claude-opus-5.5", forKey: "cloudModel")
        secrets.setSecret("sk-or-old", for: "cloudAPIKey")

        let s = settings()
        XCTAssertEqual(s.aiProvider, .custom)
        let custom = try XCTUnwrap(s.externalAI)
        XCTAssertEqual([custom.baseURL, custom.apiKey, custom.model],
                       ["https://openrouter.ai/api/v1", "sk-or-old", "anthropic/claude-opus-5.5"])
        XCTAssertEqual(custom.displayName, "openrouter.ai")
    }

    func testAnOldLocalServerKeepsWorking() throws {
        defaults.set(true, forKey: "cloudNotesEnabled")
        defaults.set("http://localhost:1234/v1", forKey: "cloudBaseURL")
        defaults.set("qwen2.5-7b-instruct", forKey: "cloudModel")
        secrets.setSecret("lm-studio", for: "cloudAPIKey")   // the old pane demanded something in the key field

        let s = settings()
        let local = try XCTUnwrap(s.externalAI)
        XCTAssertEqual(local.provider, .custom)
        XCTAssertEqual([local.baseURL, local.apiKey, local.model], ["http://localhost:1234/v1", "lm-studio", "qwen2.5-7b-instruct"])
    }

    func testOldEndpointsThatAreNowPresetsBecomeThosePresets() throws {
        for (url, expected) in [("https://api.openai.com/v1/", AIProvider.openAI),
                                ("https://generativelanguage.googleapis.com/v1beta/openai", .gemini),
                                ("https://API.Anthropic.com/v1", .claude)] {
            try setUpWithError()
            defaults.set(true, forKey: "cloudNotesEnabled")
            defaults.set(url, forKey: "cloudBaseURL")
            defaults.set("some-model", forKey: "cloudModel")
            secrets.setSecret("key", for: "cloudAPIKey")
            let s = settings()
            XCTAssertEqual(s.aiProvider, expected, url)
            XCTAssertEqual(s.externalAI?.model, "some-model", url)
            XCTAssertEqual(s.externalAI?.baseURL, expected.defaultBaseURL, url)
            tearDown()
        }
    }

    func testAnAddressThatOnlyLooksLikeAPresetStaysCustom() {
        XCTAssertEqual(AIProvider.matching(baseURL: "https://api.openai.com/v1"), .openAI)
        XCTAssertEqual(AIProvider.matching(baseURL: "https://api.openai.com/v2"), .custom)
        XCTAssertEqual(AIProvider.matching(baseURL: "https://my-proxy.example.com/api.openai.com/v1"), .custom)
        XCTAssertEqual(AIProvider.matching(baseURL: "https://eu.api.openai.com/v1"), .custom)
    }

    func testAKeySavedButSwitchedOffIsCarriedAndStaysOff() {
        secrets.setSecret("sk-old", for: "cloudAPIKey")
        let s = settings()
        XCTAssertFalse(s.externalAIEnabled)
        XCTAssertFalse(s.externalAIConsented, "never switched on, so the sheet is still owed")
        XCTAssertEqual(s.aiProvider, .openAI)
        XCTAssertEqual(s.apiKey(for: .openAI), "sk-old")
        XCTAssertNil(s.externalAI)
    }

    func testMigrationHappensOnce() {
        defaults.set(true, forKey: "cloudNotesEnabled")
        secrets.setSecret("sk-old-openai", for: "cloudAPIKey")
        let first = settings()
        first.aiProvider = .claude
        first.setAPIKey("sk-ant-new", for: .claude)

        secrets.setSecret("sk-stray", for: "cloudAPIKey")   // must not be picked up again
        let second = settings()
        XCTAssertEqual(second.aiProvider, .claude)
        XCTAssertEqual(second.apiKey(for: .claude), "sk-ant-new")
        XCTAssertEqual(second.apiKey(for: .openAI), "sk-old-openai")
    }

    func testWithoutMigrationOldSettingsAreLeftExactlyAlone() {
        // The test host and demo runs see the real preferences but not the
        // real Keychain. Migrating through that would mark the move as done
        // and strand the key.
        defaults.set(true, forKey: "cloudNotesEnabled")
        defaults.set("https://openrouter.ai/api/v1", forKey: "cloudBaseURL")
        secrets.setSecret("sk-or-old", for: "cloudAPIKey")
        _ = AppSettings(defaults: defaults, secrets: InMemorySecrets(), entitled: { true }, migrate: false)
        XCTAssertNil(defaults.object(forKey: "aiProvider"))
        XCTAssertEqual(secrets.secret(for: "cloudAPIKey"), "sk-or-old")
    }

    func testAPlaintextKeyFromTheEarliestBuildsEndsUpInTheKeychain() {
        defaults.set("sk-plaintext", forKey: "cloudAPIKey")
        defaults.set(true, forKey: "cloudNotesEnabled")
        let s = settings()
        XCTAssertNil(defaults.object(forKey: "cloudAPIKey"))
        XCTAssertEqual(s.externalAI?.apiKey, "sk-plaintext")
    }

    // MARK: The key is never printed

    func testAConnectionNeverDescribesItsKey() {
        let connection = CloudConnection(provider: .claude, baseURL: "https://api.anthropic.com/v1",
                                         apiKey: "sk-ant-TOP-SECRET", model: "claude-opus-5-5")
        var dumped = ""
        dump(connection, to: &dumped)
        dump(NotesBackend.cloud(connection), to: &dumped)
        for text in ["\(connection)", String(describing: connection), String(reflecting: connection),
                     "\(NotesBackend.cloud(connection))", String(reflecting: NotesBackend.cloud(connection)), dumped] {
            XCTAssertFalse(text.contains("TOP-SECRET"), text)
        }
        XCTAssertTrue("\(connection)".contains("claude-opus-5-5"))
    }

    // MARK: Naming the service

    func testTheBadgeNamesWhereTheTextGoes() {
        XCTAssertEqual(CloudConnection.test(.claude).displayName, "Claude")
        XCTAssertEqual(CloudConnection.test(.openAI).displayName, "OpenAI")
        XCTAssertEqual(CloudConnection.test(.gemini).displayName, "Gemini")
        XCTAssertEqual(CloudConnection.test(.custom, baseURL: "https://openrouter.ai/api/v1").displayName, "openrouter.ai")
        XCTAssertEqual(CloudConnection.test(.custom, baseURL: "https://api.groq.com/openai/v1").displayName, "groq.com")
        XCTAssertEqual(CloudConnection.test(.custom, baseURL: "http://localhost:11434/v1").displayName, "localhost")
        XCTAssertEqual(CloudConnection.test(.custom, baseURL: "nonsense").displayName, "your server")
    }

    func testOnlyAServerOnThisMacCountsAsNotLeavingIt() {
        XCTAssertTrue(CloudConnection.test(.custom, baseURL: "http://localhost:11434/v1").isOnThisMac)
        XCTAssertTrue(CloudConnection.test(.custom, baseURL: "http://127.0.0.1:1234/v1").isOnThisMac)
        XCTAssertFalse(CloudConnection.test(.custom, baseURL: "http://192.168.1.20:11434/v1").isOnThisMac, "another machine on the network is not this Mac")
        XCTAssertFalse(CloudConnection.test(.custom, baseURL: "https://openrouter.ai/api/v1").isOnThisMac)
        XCTAssertFalse(CloudConnection.test(.claude).isOnThisMac)
    }

    func testTemperatureIsLeftToTheServicesThatRejectIt() {
        XCTAssertNil(AIProvider.claude.temperature)
        XCTAssertNil(AIProvider.openAI.temperature)
        XCTAssertNil(AIProvider.gemini.temperature)
        XCTAssertEqual(AIProvider.custom.temperature, 0.2)
    }
}

/// The on-device notes model as files: found, measured, and removed without
/// touching the speech models that live beside it.
final class OnDeviceModelStorageTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("OnDeviceModelStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func write(_ bytes: Int, to path: String) throws -> URL {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    func testNothingOnDiskIsNothingToRemove() throws {
        XCTAssertTrue(OnDeviceModelStorage.folders(in: base).isEmpty)
        XCTAssertEqual(OnDeviceModelStorage.bytesOnDisk(in: base), 0)
        XCTAssertEqual(try OnDeviceModelStorage.remove(in: base), 0)
    }

    func testTheNotesModelIsFoundWhereItDownloads() throws {
        let weights = try write(300_000, to: "models/mlx-community/Qwen2.5-7B-Instruct-4bit/model.safetensors")
        _ = try write(2_000, to: "models/mlx-community/Qwen2.5-7B-Instruct-4bit/tokenizer.json")
        XCTAssertEqual(OnDeviceModelStorage.folders(in: base).map(\.lastPathComponent), ["Qwen2.5-7B-Instruct-4bit"])
        XCTAssertEqual(MLXEngine.localFolder(for: MLXEngine.model7B, in: base).path, weights.deletingLastPathComponent().path)
        XCTAssertGreaterThanOrEqual(OnDeviceModelStorage.bytesOnDisk(in: base), 302_000)
    }

    func testAHalfDownloadedFolderWithoutWeightsDoesNotCount() throws {
        _ = try write(2_000, to: "models/mlx-community/Qwen2.5-3B-Instruct-4bit/config.json")
        XCTAssertTrue(OnDeviceModelStorage.folders(in: base).isEmpty)
    }

    func testRemovingFreesTheNotesModelAndLeavesTheSpeechModelsAlone() throws {
        _ = try write(400_000, to: "models/mlx-community/Qwen2.5-7B-Instruct-4bit/model.safetensors")
        _ = try write(100_000, to: "models/mlx-community/Qwen2.5-3B-Instruct-4bit/model.safetensors")
        let speech = try write(50_000, to: "models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3/AudioEncoder.mlmodelc/weights.bin")
        let stranger = try write(9_000, to: "models/mlx-community/Some-Other-Model/model.safetensors")

        let freed = try OnDeviceModelStorage.remove(in: base)
        XCTAssertGreaterThanOrEqual(freed, 500_000)
        XCTAssertEqual(OnDeviceModelStorage.bytesOnDisk(in: base), 0)
        XCTAssertTrue(OnDeviceModelStorage.folders(in: base).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: speech.path), "transcription always runs here: its models stay")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stranger.path), "only Seal's own two notes models are ever removed")
    }

    func testSizesReadTheWayFinderShowsThem() {
        XCTAssertEqual(OnDeviceModelStorage.formatted(4_290_000_000), "4.3 GB")
        XCTAssertEqual(OnDeviceModelStorage.formatted(1_950_000_000), "1.9 GB")   // 1.95 rounds to even in %.1f
        XCTAssertEqual(OnDeviceModelStorage.formatted(870_000_000), "870 MB")
        XCTAssertEqual(OnDeviceModelStorage.formatted(0), "1 MB")
    }
}
