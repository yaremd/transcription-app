import SwiftUI
import AVFoundation

/// The first time: who Seal is, the two things macOS has to allow, and the
/// model that writes the notes, already on its way. Recording doesn't wait
/// for any of it.
struct FirstRunPage: View {
    let monitor: AudioMonitor
    /// Goes on: straight into a recording, or to have a look around.
    let done: (_ recording: Bool) -> Void

    @EnvironmentObject private var settings: AppSettings
    @StateObject private var access = SoundAccess()

    var body: some View {
        Page {
            VStack(spacing: 0) {
                LiveSeal(mood: .idle)
                    .padding(.bottom, 6)
                Text("Seal takes the notes")
                    .font(Theme.docTitle)
                    .padding(.bottom, 10)
                    .accessibilityAddTraits(.isHeader)
                Text("Talk as usual. Seal listens, and writes the notes when you stop. Everything stays on this Mac.")
                    .font(Theme.docBody)
                    .lineSpacing(Theme.docLineSpacing)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                    .padding(.bottom, 34)
                VStack(spacing: 0) {
                    SetupRow(title: "Your voice", detail: "The microphone") {
                        switch access.microphone {
                        case .notAsked: SetupButton(title: "Allow", action: access.askForMicrophone)
                        case .allowed: SetupTick(label: "Allowed")
                        case .refused: SetupButton(title: "Open Settings", action: access.openMicrophoneSettings)
                        }
                    }
                    ThemeDivider()
                    SetupRow(title: "Everyone else on the call", detail: "The sound your Mac plays") {
                        if access.askedForCall {
                            SetupTick(label: "Asked")
                        } else {
                            SetupButton(title: "Allow", action: access.askForCall)
                        }
                    }
                    if !settings.usingCloudNotes {
                        ThemeDivider()
                        WriterRow()
                    }
                }
                .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 24)
        } bar: {
            BarStack {
                SessionNotices(monitor: monitor)
                RecordButton { done(true) }
                Button("Look around first") { done(false) }
                    .buttonStyle(.quietWord)
            }
        }
        .toolbar { EmptyToolbar() }
        // It is what the first meeting will be waiting for, so it starts
        // while you read this.
        .task {
            guard !DemoMode.isStaged, !LocalScribeApp.isRunningTests, !settings.usingCloudNotes else { return }
            await EmbeddedModelStatus.shared.attach()
            EmbeddedModelStatus.shared.startIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            access.look()
        }
        .onDisappear(perform: access.finish)
    }
}

private struct SetupRow<Trailing: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.docBodyMedium)
                Text(detail)
                    .font(Theme.body)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.vertical, 14)
    }
}

private struct SetupButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Theme.accent)
            .background(hovering ? Theme.accent.opacity(0.16) : .clear, in: Capsule())
            .onHover { hovering = $0 }
            .handOverButton()
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct SetupTick: View {
    let label: String

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .padding(.trailing, 12)
            .accessibilityLabel(label)
    }
}

/// The model that writes the notes, on its way.
private struct WriterRow: View {
    @ObservedObject private var model = EmbeddedModelStatus.shared

    var body: some View {
        SetupRow(title: "The notes writer", detail: detail) {
            switch model.phase {
            case .downloading(let part):
                Text(part, format: .percent.precision(.fractionLength(0)))
                    .font(Theme.body)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 12)
            case .ready: SetupTick(label: "Ready")
            case .failed: SetupButton(title: "Try again") { model.downloadNow() }
            case .idle, .unsupported: EmptyView()
            }
        }
    }

    private var detail: String {
        switch model.phase {
        case .unsupported: "Needs a Mac with Apple silicon"
        case .failed: "The download stopped. Recording works without it."
        case .ready: "On this Mac, and works offline"
        case .idle, .downloading: "Downloads once (\(MLXEngine.defaultModelSize)), then works offline"
        }
    }
}

/// What macOS has to allow before Seal can hear a meeting.
@MainActor
final class SoundAccess: ObservableObject {
    enum Answer { case notAsked, allowed, refused }

    @Published private(set) var microphone = Answer.notAsked
    /// macOS keeps the answer about the call's sound to itself: an app can
    /// only find out that it was asked. Whether Seal can hear the call shows
    /// on the live page, as soon as there is something to hear.
    @Published private(set) var askedForCall = UserDefaults.standard.bool(forKey: SoundAccess.askedKey)
    private static let askedKey = "askedForCallAudio"

    private var call: SystemAudioCapturer?

    init() { look() }

    /// Reads the answer again, also after a visit to System Settings.
    func look() {
        guard !DemoMode.isStaged else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = .allowed
        case .notDetermined: microphone = .notAsked
        default: microphone = .refused
        }
    }

    func askForMicrophone() {
        guard !DemoMode.isStaged else { return microphone = .allowed }
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            look()
        }
    }

    func openMicrophoneSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Listening for a moment is what makes macOS ask. Nothing heard here is
    /// kept: no one takes the sound.
    func askForCall() {
        askedForCall = true
        guard !DemoMode.isStaged else { return }
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        let call = SystemAudioCapturer()
        self.call = call
        call.start()
    }

    func finish() {
        call?.stop()
        call = nil
    }
}
