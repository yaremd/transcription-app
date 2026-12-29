import SwiftUI

/// Where the window is. There are two places in Seal, the list and one
/// meeting, and a meeting is still ahead, happening now, or saved.
enum Place: Equatable {
    case home
    case ahead(UpcomingMeeting)
    case live
    case meeting(UUID)
}

/// What the library asks before it changes something, whichever page the
/// change was asked for on.
final class LibraryPrompts: ObservableObject {
    /// A meeting about to be deleted, which can't be undone.
    @Published var deleting: Meeting?
    /// A meeting on its way to a folder that has no name yet.
    @Published var filing: Meeting?
    /// A folder getting another name.
    @Published var renaming: String?
}

/// Which folder a meeting is in, as a menu: pick one, take it out, or start
/// a new one. Folders exist only through the meetings in them.
struct FolderMenu: View {
    let meeting: Meeting
    let folders: [String]
    let prompts: LibraryPrompts
    @EnvironmentObject private var store: MeetingStore

    var body: some View {
        Menu("Folder", systemImage: "folder") {
            ForEach(folders, id: \.self) { folder in
                Toggle(folder, isOn: Binding(get: { meeting.folder == folder },
                                             set: { store.file([meeting], in: $0 ? folder : nil) }))
            }
            if !folders.isEmpty { Divider() }
            Button("New folder…") { prompts.filing = meeting }
        }
    }
}

/// The questions themselves, over whatever page is showing.
struct LibraryQuestions: ViewModifier {
    @ObservedObject var prompts: LibraryPrompts
    /// A meeting was deleted: if its page is open, there is nothing to show.
    let deleted: (UUID) -> Void
    /// A folder has another name: a search narrowed to it follows.
    let renamed: (_ old: String, _ new: String) -> Void

    @EnvironmentObject private var store: MeetingStore
    @State private var folderName = ""

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Delete “\(prompts.deleting?.displayTitle ?? "")”?",
                                isPresented: asked($prompts.deleting), titleVisibility: .visible,
                                presenting: prompts.deleting) { meeting in
                Button("Delete", role: .destructive) {
                    deleted(meeting.id)
                    store.delete(meeting)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its transcript, notes and audio will be removed from your Mac. This can't be undone.")
            }
            .alert("New folder", isPresented: asked($prompts.filing), presenting: prompts.filing) { meeting in
                TextField("Name", text: $folderName)
                Button("Create") {
                    let name = trimmed
                    if !name.isEmpty { store.file([meeting], in: name) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Put a project's or a client's meetings together, then find them with ⌘F.")
            }
            .alert("Rename folder", isPresented: asked($prompts.renaming), presenting: prompts.renaming) { old in
                TextField("Name", text: $folderName)
                Button("Rename") {
                    let name = trimmed
                    guard !name.isEmpty, name != old else { return }
                    store.file(store.meetings.filter { $0.folder == old }, in: name)
                    renamed(old, name)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Every meeting in the folder moves with it.")
            }
            .onChange(of: prompts.filing?.id) { _, id in if id != nil { folderName = "" } }
            .onChange(of: prompts.renaming) { _, old in if let old { folderName = old } }
    }

    private var trimmed: String { folderName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func asked<Value>(_ prompt: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { prompt.wrappedValue != nil }, set: { if !$0 { prompt.wrappedValue = nil } })
    }
}

/// The two things the library itself has to tell you, each said once: that a
/// session which never reached Stop was rebuilt at launch, and that the disk
/// refused a meeting.
struct LibraryAlerts: ViewModifier {
    @EnvironmentObject private var store: MeetingStore
    let open: (UUID) -> Void

    func body(content: Content) -> some View {
        content
            // A session that never reached Stop last time was rebuilt at launch
            // (`SessionRecovery`). Said once, with a way straight to it.
            .alert(recoveredTitle, isPresented: Binding(get: { !store.recovered.isEmpty },
                                                        set: { if !$0 { store.recovered = [] } })) {
                Button(store.recovered.count == 1 ? "Open it" : "Open the latest") {
                    if let meeting = store.recovered.first { open(meeting.id) }
                    store.recovered = []
                }
                Button("OK", role: .cancel) { store.recovered = [] }
            } message: {
                Text(recoveredMessage)
            }
            // The disk refused a meeting. It is still in the window; this says
            // so before the user quits believing it is safe.
            .alert("This meeting couldn’t be saved",
                   isPresented: Binding(get: { store.saveFailure != nil },
                                        set: { if !$0 { store.saveFailure = nil } }),
                   presenting: store.saveFailure) { _ in
                Button("Try again") {
                    store.saveFailure = nil
                    store.retryUnsaved()
                }
                Button("Not now", role: .cancel) { store.saveFailure = nil }
            } message: { failure in
                Text("“\(failure.title)” is open in Seal but not on your disk yet. \(failure.reason) "
                     + "Free up some space, then try again. If Seal quits first, the meeting is lost.")
            }
    }

    private var recoveredTitle: String {
        store.recovered.count == 1 ? "Seal recovered a meeting" : "Seal recovered \(store.recovered.count) meetings"
    }

    private var recoveredMessage: String {
        let intro = "Seal closed while it was recording, before the meeting could be saved."
        guard store.recovered.count == 1, let meeting = store.recovered.first else {
            return "\(intro) What was said up to that moment is in your list. The last few seconds of each may be missing."
        }
        let minutes = max(1, Int((meeting.duration / 60).rounded()))
        let upToThen = minutes == 1 ? "The minute up to that moment is" : "The \(minutes) minutes up to that moment are"
        return "\(intro) \(upToThen) in your list. The last few seconds may be missing."
    }
}
