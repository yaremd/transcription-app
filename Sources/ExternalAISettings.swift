import SwiftUI

/// Settings → Notes, the part about an external AI: the switch, then — once
/// it is on — which service, its key, its model, and a button that tries it.
/// A preset knows its own endpoint, so connecting Claude, OpenAI or Gemini
/// is a pasted key and, at most, a model picked from the service's own list.
struct ExternalAISettings: View {
    @ObservedObject var settings: AppSettings

    @State private var showPrivacy = false
    /// The model is being typed by hand rather than picked from the list.
    @State private var typingModel = false
    @State private var listing: Listing = .idle
    @State private var check: Check = .idle
    @State private var reloads = 0

    private let client = CloudLLMClient()

    private enum Listing: Equatable {
        case idle, loading
        case failed(String)
    }

    private enum Check: Equatable {
        case idle, running
        case done(ConnectionCheck)
    }

    private var provider: AIProvider { settings.aiProvider }
    private var connection: CloudConnection? { settings.connection(for: provider) }

    var body: some View {
        Section {
            Toggle("Use an external AI for notes and Ask", isOn: enabled)
            VStack(alignment: .leading, spacing: 6) {
                Text("Off by default. When on, Seal sends the meeting's text — never audio, never images — straight to the service you choose, with your own API key. Transcription always stays on your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("What exactly is sent?") { showPrivacy = true }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .sheet(isPresented: $showPrivacy) {
            ExternalAIPrivacySheet(
                asking: !settings.externalAIEnabled,
                turnOn: {
                    settings.externalAIConsented = true
                    settings.externalAIEnabled = true
                    showPrivacy = false
                },
                close: { showPrivacy = false })
        }
        .onAppear {
            #if DEBUG
            if DemoMode.isActive, ProcessInfo.processInfo.environment["SEAL_DEMO_AI_SHEET"] == "1" { showPrivacy = true }
            #endif
        }

        if settings.externalAIEnabled {
            Section("Service") {
                Picker("Service", selection: $settings.aiProvider) {
                    ForEach(AIProvider.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if provider == .custom {
                    TextField("Server address", text: $settings.customBaseURL,
                              prompt: Text("https://openrouter.ai/api/v1"))
                        .autocorrectionDisabled()
                    Text("Any server that speaks OpenAI's chat format: OpenRouter, Groq, or one on this Mac such as Ollama (http://localhost:11434/v1) or LM Studio (http://localhost:1234/v1).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LabeledContent("API key") {
                    HStack(spacing: 8) {
                        SecureField("API key", text: key,
                                    prompt: Text(provider.requiresKey ? "Paste your key" : "Optional for a local server"))
                            .labelsHidden()
                        if let url = provider.keysURL {
                            Link("Get a key", destination: url)
                                .font(.caption)
                        }
                    }
                }

                modelRow
                modelNote

                HStack(spacing: 8) {
                    Button("Test connection", action: runCheck)
                        .disabled(connection == nil || check == .running)
                    if check == .running {
                        ProgressView().controlSize(.small)
                        Text("Asking \(connection?.displayName ?? provider.displayName)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                checkResult

                Text(provider == .custom
                     ? "Your key is kept in this Mac's Keychain and sent only to that server."
                     : "Your key is kept in this Mac's Keychain and sent only to \(provider.company ?? provider.displayName). Each service keeps its own key, so you can switch between them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The list is asked for once the key has stopped changing, and
            // again when the service or the address does.
            .task(id: ListRequest(provider: provider, key: settings.apiKey(for: provider),
                                  baseURL: settings.baseURL(for: provider), reloads: reloads)) {
                await loadModels()
            }
            .onChange(of: provider) { _, _ in
                typingModel = false
                check = .idle
            }
            .onChange(of: connection) { _, _ in check = .idle }
        }
    }

    // MARK: The switch

    /// Switching on for the first time goes through the sheet that says what
    /// is sent; the switch only moves once that has been read and accepted.
    private var enabled: Binding<Bool> {
        Binding(
            get: { settings.externalAIEnabled },
            set: { on in
                if on && !settings.externalAIConsented {
                    showPrivacy = true
                } else {
                    settings.externalAIEnabled = on
                }
            })
    }

    private var key: Binding<String> {
        Binding(get: { settings.apiKey(for: provider) },
                set: { settings.setAPIKey($0, for: provider) })
    }

    // MARK: The model

    private static let other = "\u{0}other"

    @ViewBuilder
    private var modelRow: some View {
        let known = settings.models(for: provider)
        let current = settings.model(for: provider)
        LabeledContent("Model") {
            HStack(spacing: 8) {
                if known.isEmpty || typingModel {
                    TextField("Model", text: Binding(get: { settings.model(for: provider) },
                                                     set: { settings.setModel($0, for: provider) }),
                              prompt: Text(provider.defaultModel.isEmpty ? "The model's id" : provider.defaultModel))
                        .labelsHidden()
                        .autocorrectionDisabled()
                    if !known.isEmpty {
                        Button("Choose from the list") { typingModel = false }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                } else {
                    Picker("Model", selection: Binding(
                        get: { current },
                        set: { choice in
                            if choice == Self.other { typingModel = true } else { settings.setModel(choice, for: provider) }
                        })) {
                        ForEach(known) { model in
                            Text(model.name).tag(model.id)
                        }
                        if !current.isEmpty, !known.contains(where: { $0.id == current }) {
                            Divider()
                            Text("\(current) — not in this key's list").tag(current)
                        }
                        Divider()
                        Text("Another model…").tag(Self.other)
                    }
                    .labelsHidden()
                }
                if listing == .loading {
                    ProgressView().controlSize(.small)
                } else if settings.listingConnection(for: provider) != nil {
                    Button { reloads += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Load the model list again")
                        .accessibilityLabel("Load the model list again")
                }
            }
        }
    }

    /// One quiet line under the model: why there is no list, or that the
    /// chosen model isn't on it.
    @ViewBuilder
    private var modelNote: some View {
        let known = settings.models(for: provider)
        let current = settings.model(for: provider).trimmingCharacters(in: .whitespaces)
        if case .failed(let why) = listing {
            note("Couldn't load the model list. \(why)", caution: true)
        } else if settings.listingConnection(for: provider) == nil {
            note(provider == .custom
                 ? "Add the server's address and Seal lists the models it offers. Notes keep running on your Mac until then."
                 : "Paste your key and Seal lists the models it can use. Notes keep running on your Mac until then.",
                 caution: false)
        } else if current.isEmpty {
            note("Choose a model. Notes keep running on your Mac until then.", caution: false)
        } else if !known.isEmpty, !known.contains(where: { $0.id == current }), !typingModel {
            note("“\(current)” isn't in the list this key can use. Pick one from the list, or test the connection to check.", caution: true)
        }
    }

    private func note(_ text: String, caution: Bool) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(caution ? AnyShapeStyle(Theme.amber) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
    }

    private struct ListRequest: Equatable {
        let provider: AIProvider
        let key: String
        let baseURL: String
        let reloads: Int
    }

    private func loadModels() async {
        let provider = provider
        guard let connection = settings.listingConnection(for: provider) else {
            listing = .idle
            return
        }
        // A key is typed or pasted in pieces; wait until it has settled.
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard !Task.isCancelled else { return }
        listing = .loading
        do {
            let models = try await client.models(for: connection)
            guard !Task.isCancelled else { return }
            settings.setModels(models, for: provider)
            listing = .idle
        } catch is CancellationError {
            // superseded by a newer key or service
        } catch {
            guard !Task.isCancelled else { return }
            listing = .failed(error.localizedDescription)
        }
    }

    // MARK: The test

    private func runCheck() {
        guard let connection else { return }
        check = .running
        Task { @MainActor in
            let result = await client.test(connection)
            // Still the same service, key and model as when it was pressed.
            if self.connection == connection { check = .done(result) }
        }
    }

    @ViewBuilder
    private var checkResult: some View {
        if case .done(let result) = check {
            switch result {
            case .connected:
                Label("Connected. \(connection?.displayName ?? provider.displayName) answered with “\(connection?.model ?? "")”.",
                      systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.green)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let failure):
                Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - What is sent

/// Shown the first time an external AI is switched on, and whenever "What
/// exactly is sent?" is clicked after that: precisely what leaves the Mac,
/// what never does, and when.
struct ExternalAIPrivacySheet: View {
    /// The switch is waiting on this sheet (first time), rather than the
    /// sheet being reread.
    let asking: Bool
    let turnOn: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("What an external AI is sent")
                    .font(.system(size: 17, weight: .semibold))
                Text("With this on, Seal sends text straight from your Mac to the service you choose, with your own API key. No Seal server sits in between, and Seal keeps no record of it.")
                    .font(Theme.body)
                    .lineSpacing(2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)

            ThemeDivider()

            VStack(alignment: .leading, spacing: 18) {
                group("Sent", dot: Theme.amber, rows: [
                    "The transcript, with the names in it: who spoke, your name from Settings, and the people invited if you use calendar context.",
                    "Your own notes from the meeting.",
                    "Text read from screen captures and caught slides.",
                    "The text of files you attach in Ask, and your question.",
                ])
                group("Never sent", dot: Theme.green, rows: [
                    "Audio. Recording and transcription stay on your Mac.",
                    "Images. A capture or a slide is read into text on your Mac; the picture itself is never uploaded.",
                    "Other meetings. Only the one a job is for.",
                ])
                Text("Text goes out when Seal writes notes, a title or speaker names — which happens by itself when a recording stops and when a meeting without notes is opened — and when you reshape notes, draft a follow-up, find action items, or ask a question. What the service does with it is set by its own terms and your account with it.")
                    .font(Theme.sub)
                    .lineSpacing(2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)

            ThemeDivider()

            HStack(spacing: 8) {
                Text(asking ? "You can switch it off at any time." : "Switch it off in Settings → Notes at any time.")
                    .font(Theme.sub)
                    .foregroundStyle(.secondary)
                Spacer()
                if asking {
                    Button("Not now", action: close)
                        .buttonStyle(.linearQuiet)
                        .keyboardShortcut(.cancelAction)
                    Button("Turn on", action: turnOn)
                        .buttonStyle(.linearPrimary)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done", action: close)
                        .buttonStyle(.linearPrimary)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 480)
        .background(Theme.background)
    }

    private func group(_ title: String, dot: Color, rows: [String]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle().fill(dot).frame(width: 6, height: 6)
                SectionLabel(title)
            }
            ForEach(rows, id: \.self) { row in
                Text(row)
                    .font(Theme.body)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 13)
            }
        }
    }
}
