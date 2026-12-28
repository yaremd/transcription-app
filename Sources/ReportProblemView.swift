import AppKit
import SwiftUI

/// "Report a problem": for one recording from its Share menu, or for Seal in
/// general from the Help menu, where a recent recording can be picked.
///
/// Shows the person the entire report before they send it — Seal's whole
/// promise is that nothing leaves the Mac without them, and a bug report is no
/// exception. The summary carries counts only; the log that quotes speech is a
/// separate switch, off by default.
struct ReportProblemView: View {
    /// The recording it was opened from; nil when it was opened from Help.
    var meeting: Meeting? = nil
    @EnvironmentObject private var store: MeetingStore
    @Environment(\.dismiss) private var dismiss

    @State private var description = ""
    @State private var attachLog = false
    @State private var diagnostics: ProblemReport.Diagnostics?
    @State private var pickedID: UUID? = nil
    @State private var copied = false

    private let environment = ProblemReport.Environment.current()

    /// How far back the Help menu's report offers recordings.
    private static let recentCount = 8

    /// The recording this report is about, if it is about one.
    private var subject: Meeting? {
        meeting ?? store.meetings.first { $0.id == pickedID }
    }

    private var logURL: URL? {
        guard let subject else { return nil }
        let url = store.diagnosticsURL(for: subject.id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private var report: String {
        ProblemReport.text(description: description, meeting: subject,
                           diagnostics: diagnostics, environment: environment,
                           attachingLog: attachLog && logURL != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Report a problem")
                    .font(Theme.bodyMedium)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.linearQuietCompact)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            ThemeDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if meeting == nil && !store.meetings.isEmpty {
                        Picker("About", selection: $pickedID) {
                            Text("Seal in general").tag(UUID?.none)
                            Divider()
                            ForEach(store.meetings.prefix(Self.recentCount)) { recent in
                                Text("\(recent.displayTitle), \(recent.date.formatted(date: .abbreviated, time: .shortened))")
                                    .tag(UUID?.some(recent.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .font(Theme.body)
                        .help("Picking a recording adds its diagnostics, never its title or words")
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SectionLabel("What went wrong?")
                        TextEditor(text: $description)
                            .font(Theme.body)
                            .scrollContentBackground(.hidden)
                            .frame(height: 68)
                            .padding(6)
                            .insetPanel()
                        Text("A sentence is enough — \"the other side cut out around 20 minutes in\".")
                            .font(Theme.meta)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SectionLabel("What gets sent")
                        ScrollView {
                            Text(report)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(height: 210)
                        .insetPanel()
                    }

                    if let logURL {
                        Toggle(isOn: $attachLog) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Attach the full diagnostics log")
                                    .font(Theme.body)
                                Text("Much more useful for hard problems — but it quotes what was said in this meeting. \(byteSize(of: logURL)).")
                                    .font(Theme.meta)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .padding(16)
            }

            ThemeDivider()
            HStack(spacing: 8) {
                if logURL != nil {
                    Button("Show files") { revealFiles() }
                        .buttonStyle(.linearQuietCompact)
                        .help("Reveal this meeting's diagnostics and audio in Finder")
                }
                Spacer()
                Button(copied ? "Copied" : "Copy report") { copy() }
                    .buttonStyle(.linearQuietCompact)
                Button("Compose email…") { compose() }
                    .buttonStyle(.linearPrimaryCompact)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 560)
        .background(Theme.background)
        .task(id: subject?.id) {
            // Another recording picked: nothing of the last one may stay.
            attachLog = false
            diagnostics = nil
            guard let logURL else { return }
            // Parsed off the main thread: a long meeting's log runs to megabytes.
            let url = logURL
            let read = await Task.detached(priority: .userInitiated) { () -> ProblemReport.Diagnostics? in
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                return ProblemReport.diagnostics(fromLog: text)
            }.value
            guard !Task.isCancelled else { return }
            diagnostics = read
        }
    }

    // MARK: - Actions

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
    }

    /// Opens a mail compose window with the report in it. Without a mail client
    /// the log can't ride along, so its file is shown to be attached by hand.
    private func compose() {
        let log = attachLog ? logURL : nil
        let attached = DeveloperMail.compose(
            subject: "Seal problem report — \(environment.appVersion)", body: report, attachment: log)
        if !attached, log != nil { revealFiles() }
        dismiss()
    }

    private func revealFiles() {
        guard let subject else { return }
        let audio = store.existingAudioURLs(for: subject.id)
        let urls = [logURL, audio.mic, audio.system].compactMap { $0 }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func byteSize(of url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
