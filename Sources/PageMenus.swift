import SwiftUI

// A page's two menus: the ways a meeting leaves Seal, and everything that
// doesn't have to be on screen all the time.

/// What can be done with a saved meeting. The "…" menu and the "/" list both
/// ask the page for these, so each is written once.
enum PageAction {
    case write(template: String)
    case rewrite(Reshape)
    case undoRewrite
    case editTemplates
    case followUp
    case findSteps
    case addNote
    case addStep
    case tags
    case nameSpeakers
    case improveTranscript
    case showTranscript
    case copyNotes, copyTranscript
    case save(SaveFormat)
    case report
    case delete
}

enum SaveFormat { case pdf, word, markdown, srt, vtt }

/// The ways the notes can be rewritten without choosing another template.
enum Reshape: String, CaseIterable, Identifiable {
    case shorter, detail, bullets, formal, plain

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shorter: "Shorter"
        case .detail: "More detail"
        case .bullets: "As bullet points"
        case .formal: "More formal"
        case .plain: "In plain words"
        }
    }

    var symbol: String {
        switch self {
        case .shorter: "text.badge.minus"
        case .detail: "text.badge.plus"
        case .bullets: "list.bullet"
        case .formal: "textformat"
        case .plain: "text.bubble"
        }
    }

    /// What the model is asked for.
    var instruction: String {
        switch self {
        case .shorter: "Make the notes shorter and tighter."
        case .detail: "Expand the notes with more detail from the transcript."
        case .bullets: "Convert the notes to concise bullet points under each heading."
        case .formal: "Rewrite in a more formal, professional tone."
        case .plain: "Rewrite in plain, simple language."
        }
    }
}

struct ShareMenu: View {
    let hasTranscript: Bool
    let perform: (PageAction) -> Void

    var body: some View {
        Menu("Share", systemImage: "square.and.arrow.up") {
            Button("Copy notes", systemImage: "doc.on.doc") { perform(.copyNotes) }
            Button("Copy transcript", systemImage: "text.quote") { perform(.copyTranscript) }
                .disabled(!hasTranscript)
            Divider()
            Button("Save as PDF…", systemImage: "doc.richtext") { perform(.save(.pdf)) }
            Button("Save as Word…", systemImage: "doc") { perform(.save(.word)) }
            Button("Save as Markdown…", systemImage: "number") { perform(.save(.markdown)) }
            Menu("Save subtitles", systemImage: "captions.bubble") {
                Button("SubRip (.srt)…") { perform(.save(.srt)) }
                Button("WebVTT (.vtt)…") { perform(.save(.vtt)) }
            }
            .disabled(!hasTranscript)
        }
        .menuIndicator(.hidden)
        .help("Share")
    }
}

/// A saved meeting's "…".
struct MoreMenu: View {
    let meeting: Meeting
    let folders: [String]
    let prompts: LibraryPrompts
    /// The notes are being written, so nothing else may change them.
    let writing: Bool
    let perform: (PageAction) -> Void

    @ObservedObject private var custom = CustomTemplateStore.shared
    @EnvironmentObject private var entitlements: EntitlementService

    var body: some View {
        let spoken = !meeting.lines.isEmpty
        Menu("More", systemImage: "ellipsis") {
            if spoken {
                Menu(meeting.hasNotes ? "Rewrite notes" : "Write notes", systemImage: "wand.and.stars") {
                    if meeting.hasNotes {
                        ForEach([Reshape.shorter, .detail, .bullets]) { way in
                            Button(way.title) { perform(.rewrite(way)) }
                        }
                        Divider()
                    }
                    ForEach(templates) { template in
                        Toggle(template.name, isOn: Binding(get: { meeting.hasNotes && current == template.id },
                                                            set: { _ in perform(.write(template: template.id)) }))
                    }
                    Divider()
                    Button("Edit templates…") { perform(.editTemplates) }
                }
                .disabled(writing)
                Button("Draft a follow-up", systemImage: "envelope") { perform(.followUp) }
            }
            Button("Add a note", systemImage: "square.and.pencil") { perform(.addNote) }
            Divider()
            FolderMenu(meeting: meeting, folders: folders, prompts: prompts)
            Button("Tags…", systemImage: "tag") { perform(.tags) }
            if spoken {
                Button("Name the speakers…", systemImage: "person.2") { perform(.nameSpeakers) }
            }
            Divider()
            Button("Report a problem…", systemImage: "exclamationmark.bubble") { perform(.report) }
            Button("Delete meeting…", systemImage: "trash", role: .destructive) { perform(.delete) }
        }
        .menuIndicator(.hidden)
        .help("More")
    }

    private var templates: [NotesTemplate] {
        NotesTemplate.all + (entitlements.allows(.customTemplates) ? custom.templates : [])
    }

    private var current: String { NotesTemplate.byID(meeting.templateID).id }
}

/// The "…" of the meeting being recorded.
struct LiveMoreMenu: View {
    @ObservedObject var monitor: AudioMonitor
    let discard: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @StateObject private var inputs = AudioInputsObserver()

    var body: some View {
        Menu("More", systemImage: "ellipsis") {
            Button("Star this moment", systemImage: "star") { monitor.addHighlight() }
            Button("Save what's on the screen", systemImage: "camera.viewfinder") { monitor.snapScreen() }
            Divider()
            Menu("Microphone", systemImage: "mic") {
                Picker("Microphone", selection: microphone) {
                    Text("Automatic").tag("")
                    ForEach(inputs.devices) { device in Text(device.name).tag(device.id) }
                    if isMissing { Text("\(settings.preferredMicName), not connected").tag(settings.preferredMicUID) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Menu("Language", systemImage: "globe") {
                Picker("Language", selection: $monitor.language) {
                    ForEach(TranscriptLanguage.allCases) { language in Text(language.label).tag(language) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            Button("Discard recording…", systemImage: "trash", role: .destructive, action: discard)
        }
        .menuIndicator(.hidden)
        .help("More")
    }

    /// The microphone you chose is unplugged, and comes back by itself.
    private var isMissing: Bool {
        !settings.preferredMicUID.isEmpty && !inputs.devices.contains { $0.id == settings.preferredMicUID }
    }

    private var microphone: Binding<String> {
        Binding(get: { settings.preferredMicUID }, set: { chosen in
            settings.preferredMicUID = chosen
            settings.preferredMicName = inputs.devices.first { $0.id == chosen }?.name ?? ""
            monitor.applyMicrophoneSelection()
        })
    }
}

/// The way back to the list, the same on every page.
struct BackButton: View {
    let home: () -> Void

    var body: some View {
        Button("All meetings", systemImage: "chevron.left", action: home)
            .keyboardShortcut("[", modifiers: .command)
            .help("All meetings (⌘[)")
    }
}

/// Which half of a meeting's page is showing.
enum PageTab: Hashable {
    case notes, transcript

    static let titles: [(PageTab, String)] = [(.notes, "Notes"), (.transcript, "Transcript")]
}

/// A toolbar with nothing in it, for a page that has nothing to put there:
/// the window keeps its shape, and its buttons their place.
struct EmptyToolbar: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) { nothing }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { nothing }
        }
    }

    private var nothing: some View {
        Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
    }
}
