import SwiftUI

/// Which pane the detail area is showing.
enum Panel: Hashable {
    case record
    case tasks
    case meeting(UUID)
}

/// Top-level layout, meeting-first: the sidebar is the library — folders
/// first (collapsible, one per project/client), then the rest grouped by
/// day — plus Action Items; recording is an *action*, not a place — the
/// sidebar's first row, New meeting (⌘N, also File → New Meeting), creates a
/// meeting and starts listening immediately. While recording, that row is the
/// live meeting instead: a red dot and the running time, pinned on top. With
/// nothing selected the detail area is a welcome screen.
/// The AudioMonitor lives here (above the detail switch) so browsing past
/// meetings never interrupts an in-progress recording.
struct RootView: View {
    @ObservedObject var monitor: AudioMonitor
    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var entitlements: EntitlementService
    @State private var selection: Panel?
    @State private var searchText = ""
    @State private var showOnboarding = false
    /// One-time thank-you for beta-era installs (YAR-101).
    @AppStorage("betaThankYouShown") private var betaThankYouShown = false
    @State private var showBetaThanks = false
    /// The one feedback question, asked once (see `Feedback`).
    @AppStorage("feedbackAnswered") private var feedbackAnswered = false
    /// "Works well" was picked: the card stays to offer the email.
    @State private var feedbackThanking = false
    @State private var showReportProblem = false
    /// When the Free/Pro line first reached the public beta (v0.17,
    /// 2026-08-11) — meetings older than this mark a beta-era install.
    private static let paywallEpoch = ISO8601DateFormatter().date(from: "2026-08-11T00:00:00Z")!
    /// A meeting awaiting delete confirmation — deletion is irreversible
    /// (transcript, notes, and audio), so it always asks first.
    @State private var pendingDelete: Meeting?
    /// Folder disclosure state; folders start collapsed each launch.
    @State private var expandedFolders: Set<String> = []
    /// A meeting awaiting a name for "New folder…".
    @State private var folderAssign: Meeting?
    @State private var newFolderName = ""
    /// A folder being renamed via its context menu.
    @State private var renamingFolder: String?
    @State private var renameFolderDraft = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    if monitor.isRunning {
                        liveRow.tag(Panel.record)
                    } else {
                        newMeetingRow
                    }
                    Label {
                        HStack {
                            Text("Action Items").font(Theme.body)
                            ProBadge()
                            if openActionCount > 0 {
                                Spacer()
                                Text("\(openActionCount)")
                                    .font(Theme.meta)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "checklist")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .tag(Panel.tasks)
                }

                // Folders first — a filed meeting's home. Hidden while
                // searching: results go flat below so none are missed.
                if searchText.isEmpty {
                    ForEach(folders, id: \.self) { folder in
                        Section {
                            if expandedFolders.contains(folder) {
                                ForEach(meetings(in: folder)) { meeting in
                                    MeetingRow(meeting: meeting)
                                        .tag(Panel.meeting(meeting.id))
                                        .contextMenu { meetingContextMenu(meeting) }
                                }
                            }
                        } header: {
                            folderHeader(folder)
                        }
                    }
                }

                ForEach(groupedMeetings) { group in
                    Section {
                        ForEach(group.meetings) { meeting in
                            MeetingRow(meeting: meeting, showTime: group.showsTime)
                                .tag(Panel.meeting(meeting.id))
                                .contextMenu { meetingContextMenu(meeting) }
                        }
                    } header: {
                        SectionLabel(group.title)
                    }
                }
                if filteredMeetings.isEmpty && !searchText.isEmpty {
                    Section {
                        Text("No matches")
                            .font(Theme.sub)
                            .foregroundStyle(.tertiary)
                    } header: {
                        SectionLabel("Meetings")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            // `ignoresSafeArea`, so the sidebar's surface runs the full height
            // of the window — up behind the traffic lights, the way every
            // native sidebar does. Clipped to the safe area it stopped at the
            // toolbar, and the toolbar's own fill then read as a bar laid
            // across the top of the panel.
            .background { Theme.sidebar.ignoresSafeArea() }
            .safeAreaInset(edge: .bottom, spacing: 0) { feedbackCard }
            .searchable(text: $searchText, placement: .sidebar, prompt: "Search meetings")
            .navigationTitle("Seal")
            .frame(minWidth: 240)
        } detail: {
            Group {
                switch selection {
                case .tasks:
                    TasksView(openMeeting: { selection = .meeting($0) })
                        .clipped()
                case .meeting(let id):
                    if let meeting = store.meetings.first(where: { $0.id == id }) {
                        MeetingDetailView(meeting: meeting)
                    } else {
                        ContentUnavailableView("Meeting not found",
                                               systemImage: "questionmark.folder")
                    }
                default:
                    if monitor.isRunning || selection == .record {
                        RecordingView(monitor: monitor)
                    } else {
                        WelcomeView(monitor: monitor, newMeeting: newMeeting)
                            .clipped()
                    }
                }
            }
            // No clip here: the companion's divider runs up through the
            // toolbar. The document column clips itself (MeetingPageLayout),
            // so a meeting's text still never scrolls over the toolbar.
            .background { Theme.background.ignoresSafeArea() }
        }
        // The page carries its title in large type right below; the same words
        // in the strip above only repeated it.
        .withoutToolbarTitle()
        // File → New Meeting (⌘N) reaches the sidebar's row from anywhere,
        // even with the sidebar hidden.
        .onReceive(NotificationCenter.default.publisher(for: .sealNewMeeting)) { _ in newMeeting() }
        .onAppear { Self.onScreen += 1 }
        .onDisappear { Self.onScreen -= 1 }
        // `selection`, not `accent`: this tint reaches List row selection and
        // toggle tracks, which macOS draws with a white foreground we can't
        // override. See Theme.selection.
        .tint(Theme.selection)
        // The toolbar draws nothing of its own: each pane's background (above)
        // reaches up through it, so the strip over the sidebar is sidebar and
        // the strip over the detail is detail. Left to itself the toolbar is a
        // vibrancy material sampling the desktop behind the window (measured
        // #282936, a violet slab); painted one flat colour — v0.23's fix — it
        // was that colour across BOTH panes, which is the bar the sidebar
        // appeared to be tucked under. Hidden is the only state with no seam.
        .toolbarBackground(.hidden, for: .windowToolbar)
        // A first-run banner spanning both panes while the models download:
        // real progress for the notes model, a preparing state for the (opaque)
        // speech model. Collapses to zero height once nothing is downloading.
        .safeAreaInset(edge: .top, spacing: 0) { FirstRunDownloadBanner(monitor: monitor) }
        // Stop saved a meeting: land on its page (notes, actions, follow-up
        // all live there). The recording screen resets when next visited.
        .onChange(of: monitor.finishedMeetingID) { _, id in
            guard let id else { return }
            selection = .meeting(id)
            monitor.finishedMeetingID = nil
        }
        // Reaching the record pane always presents a fresh screen — a
        // finished session is already saved in the library.
        .onChange(of: selection) { oldSelection, newSelection in
            if newSelection == .record { monitor.resetFinishedSession() }
            // Leaving a meeting's page lets its Ask conversation, and the
            // memory it holds, go — see `MLXEngine.conversationToRelease`.
            if let id = MLXEngine.conversationToRelease(
                leaving: askMeetingID(oldSelection), entering: askMeetingID(newSelection),
                recording: monitor.isRunning ? monitor.currentMeetingID : nil) {
                Task { await MLXEngine.shared.dropConversation(for: id) }
            }
        }
        .onAppear {
            #if DEBUG
            // Screenshot hooks for an isolated demo run (see DemoMode): open
            // the newest meeting, or start a scripted live session.
            if DemoMode.isActive {
                let env = ProcessInfo.processInfo.environment
                // "1280x800": size the window for the shot, since nothing can
                // drag it from a session.
                if let size = env["SEAL_DEMO_WINDOW"]?.split(separator: "x").compactMap({ Double($0) }),
                   size.count == 2 {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        if let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }),
                           let screen = window.screen ?? NSScreen.main {
                            let frame = NSRect(x: screen.visibleFrame.midX - size[0] / 2,
                                               y: screen.visibleFrame.midY - size[1] / 2,
                                               width: size[0], height: size[1])
                            window.setFrame(frame, display: true, animate: false)
                        }
                    }
                }
                if env["SEAL_DEMO_LIVE"] == "1" {
                    monitor.beginDemoSession()
                    selection = .record
                    // An image from disk stands in for the screen, so the
                    // capture path is visible without the real screen.
                    if let path = env["SEAL_DEMO_SNAP"], !path.isEmpty {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 7_000_000_000)
                            monitor.snapDemoImage(URL(fileURLWithPath: path))
                        }
                    }
                } else if env["SEAL_DEMO_OPEN"] == "latest",
                          let newest = store.meetings.max(by: { $0.date < $1.date }) {
                    selection = .meeting(newest.id)
                }
            }
            #endif
            if !settings.hasOnboarded { showOnboarding = true }
            // Warm the transcription model now so the first ⌘N of the app
            // run starts hearing immediately.
            monitor.prewarmModel()
            settings.appearance.apply()
            // One-time note for installs that predate the Free/Pro line
            // (YAR-101): thanks, what stays free, and their free-Pro code.
            // Never for licensed installs, fresh installs, or over onboarding.
            if entitlements.isMonetized, !betaThankYouShown, !showOnboarding, entitlements.license == nil,
               store.meetings.contains(where: { $0.date < Self.paywallEpoch }) {
                showBetaThanks = true
            }
        }
        .sheet(isPresented: $showBetaThanks, onDismiss: { betaThankYouShown = true }) {
            BetaThankYouSheet(dismiss: { showBetaThanks = false })
        }
        .modifier(ReportProblemPresenter(isPresented: $showReportProblem))
        // Observe on-device model download progress. This does not start a
        // download — the model is fetched lazily the first time notes or a
        // title are generated (or on demand from Settings).
        .task {
            await EmbeddedModelStatus.shared.attach()
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingView {
                settings.hasOnboarded = true
                showOnboarding = false
                // Fetch the notes model in the background now, so it's ready by
                // the time the first meeting ends — instead of a cold, blocking
                // download on first notes. Only when on-device notes are in use.
                if !settings.usingCloudNotes {
                    EmbeddedModelStatus.shared.startIfNeeded()
                }
            }
        }
        .confirmationDialog(
            "Delete “\(pendingDelete?.displayTitle ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil },
                                 set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let meeting = pendingDelete { delete(meeting) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("The transcript, notes, and audio for this meeting will be removed from your Mac. This can't be undone.")
        }
        .alert("New folder", isPresented: Binding(get: { folderAssign != nil },
                                                  set: { if !$0 { folderAssign = nil } })) {
            TextField("Name", text: $newFolderName)
            Button("Create") {
                if let meeting = folderAssign {
                    let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { setFolder(meeting, to: name) }
                }
                folderAssign = nil
            }
            Button("Cancel", role: .cancel) { folderAssign = nil }
        } message: {
            Text("Folders group meetings by project or client in the sidebar.")
        }
        .alert("Rename folder", isPresented: Binding(get: { renamingFolder != nil },
                                                     set: { if !$0 { renamingFolder = nil } })) {
            TextField("Name", text: $renameFolderDraft)
            Button("Rename") {
                if let old = renamingFolder { renameFolder(old, to: renameFolderDraft) }
                renamingFolder = nil
            }
            Button("Cancel", role: .cancel) { renamingFolder = nil }
        } message: {
            Text("Every meeting in the folder moves with it.")
        }
        // What the library has to say for itself: a meeting recovered at
        // launch, a meeting the disk refused. Kept in a modifier of their own
        // — two more alerts in this chain were more than the type checker
        // would take.
        .modifier(LibraryAlerts(selection: $selection))
    }

    // MARK: - Feedback

    @ViewBuilder
    private var feedbackCard: some View {
        if showsFeedbackCard {
            FeedbackCard(
                thanking: feedbackThanking,
                worksWell: {
                    feedbackAnswered = true
                    feedbackThanking = true
                },
                somethingWrong: {
                    feedbackAnswered = true
                    showReportProblem = true
                },
                writeEmail: {
                    let environment = ProblemReport.Environment.current()
                    DeveloperMail.compose(subject: Feedback.subject(environment),
                                          body: Feedback.note(environment))
                    feedbackThanking = false
                },
                close: {
                    feedbackAnswered = true
                    feedbackThanking = false
                })
        }
    }

    private var showsFeedbackCard: Bool {
        // A screenshot run shows the library, not a question.
        guard !DemoMode.isActive, !monitor.isRunning else { return false }
        return feedbackThanking || Feedback.shouldAsk(
            meetings: store.meetings, answered: feedbackAnswered,
            onboarded: settings.hasOnboarded, recording: monitor.isRunning)
    }

    // MARK: - Folders

    /// Folder names in use, alphabetical. Folders exist through membership —
    /// no separate store, nothing to migrate, nothing to clean up. They're
    /// created from a meeting's "Move to folder → New folder…", so an empty
    /// folder can't exist.
    private var folders: [String] {
        Array(Set(store.meetings.compactMap(\.folder)))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func meetings(in folder: String) -> [Meeting] {
        store.meetings.filter { $0.folder == folder }
    }

    /// A folder's collapsible header: chevron, name (section-label style),
    /// count. The whole row toggles; right-click renames or deletes.
    private func folderHeader(_ folder: String) -> some View {
        Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 1.0)) {
                if expandedFolders.contains(folder) {
                    expandedFolders.remove(folder)
                } else {
                    expandedFolders.insert(folder)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expandedFolders.contains(folder) ? 90 : 0))
                Image(systemName: "folder")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(folder.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("\(meetings(in: folder).count)")
                    .font(Theme.meta)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Rename folder…") {
                renamingFolder = folder
                renameFolderDraft = folder
            }
            Button("Delete folder") { deleteFolder(folder) }
        }
    }

    /// The right-click menu every meeting row carries: file it, or delete it.
    @ViewBuilder
    private func meetingContextMenu(_ meeting: Meeting) -> some View {
        Menu("Move to folder") {
            Button("New folder…") {
                newFolderName = ""
                folderAssign = meeting
            }
            if !folders.isEmpty { Divider() }
            ForEach(folders, id: \.self) { folder in
                Button(folder) { setFolder(meeting, to: folder) }
                    .disabled(meeting.folder == folder)
            }
            if meeting.folder != nil {
                Divider()
                Button("Remove from folder") { setFolder(meeting, to: nil) }
            }
        }
        Divider()
        Button(role: .destructive) {
            pendingDelete = meeting
        } label: {
            Label("Delete…", systemImage: "trash")
        }
    }

    private func setFolder(_ meeting: Meeting, to folder: String?) {
        var updated = meeting
        updated.folder = folder
        store.save(updated)
        if let folder { expandedFolders.insert(folder) }
    }

    /// Deleting a folder unfiles its meetings — nothing is ever lost.
    private func deleteFolder(_ folder: String) {
        for meeting in store.meetings where meeting.folder == folder {
            var updated = meeting
            updated.folder = nil
            store.save(updated)
        }
        expandedFolders.remove(folder)
    }

    private func renameFolder(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != old else { return }
        for meeting in store.meetings where meeting.folder == old {
            var updated = meeting
            updated.folder = name
            store.save(updated)
        }
        if expandedFolders.contains(old) {
            expandedFolders.remove(old)
            expandedFolders.insert(name)
        }
    }

    /// "+" / ⌘N: create a meeting and start listening immediately. If one is
    /// already being recorded, just go to it.
    /// How many windows are showing the library, so File → New Meeting knows
    /// whether there is one to send to or one to open first.
    static var onScreen = 0

    /// The first row of the sidebar while nothing records: where every new
    /// thing in a Mac library starts, one click, listening at once.
    private var newMeetingRow: some View {
        Button(action: newMeeting) {
            Label {
                HStack {
                    Text("New meeting")
                        .font(Theme.bodyMedium)
                    Spacer()
                    Text("⌘N")
                        .font(Theme.meta)
                        .foregroundStyle(.tertiary)
                }
            } icon: {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Theme.accent))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("New meeting: starts listening right away (⌘N)")
    }

    /// The live meeting, pinned where New meeting was: a red dot, and the
    /// time running so a glance at the library says it is still listening.
    private var liveRow: some View {
        Label {
            HStack {
                Text(monitor.isPaused ? "Paused" : "Recording")
                    .font(Theme.bodyMedium)
                Spacer()
                if let start = monitor.recordingStart, !monitor.isPaused {
                    RecordingTimerLabel(start: start)
                }
            }
        } icon: {
            Circle()
                .fill(monitor.isPaused ? Color.secondary : Theme.red)
                .frame(width: 8, height: 8)
                .shadow(color: Theme.red.opacity(monitor.isPaused ? 0 : 0.45), radius: 3)
                .frame(width: 16, height: 16)
        }
    }

    /// The meeting whose Ask a pane shows: a saved meeting's page, or the live
    /// page while it records. Nothing for the welcome screen, Action Items, or
    /// a record pane that isn't recording.
    private func askMeetingID(_ panel: Panel?) -> UUID? {
        switch panel {
        case .meeting(let id): return id
        case .record: return monitor.isRunning ? monitor.currentMeetingID : nil
        default: return nil
        }
    }

    private func newMeeting() {
        if monitor.isRunning {
            selection = .record
            return
        }
        monitor.resetFinishedSession()
        monitor.start()
        selection = .record
    }

    /// Meetings filtered by the search box — matches title, notes, or any
    /// transcript line. Empty query returns everything.
    private var filteredMeetings: [Meeting] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.meetings }
        return store.meetings.filter { meeting in
            meeting.title.lowercased().contains(q)
                || meeting.notes.lowercased().contains(q)
                || (meeting.tags ?? []).contains { $0.lowercased().contains(q) }
                || (meeting.folder?.lowercased().contains(q) ?? false)
                || meeting.lines.contains { $0.text.lowercased().contains(q) }
        }
    }

    /// What the date-grouped library lists: with no search, the unfiled
    /// meetings (filed ones live in their folder above); while searching,
    /// every match — folders hide and the library goes flat, so a result
    /// can never be silently missing.
    private var libraryMeetings: [Meeting] {
        searchText.isEmpty ? store.meetings.filter { $0.folder == nil } : filteredMeetings
    }

    /// The library grouped the native way: Today, Yesterday, Previous 7 days,
    /// Older. Empty groups disappear; recent groups show times, older dates.
    private struct MeetingGroup: Identifiable {
        let id: String
        let title: String
        let showsTime: Bool
        let meetings: [Meeting]
    }

    private var groupedMeetings: [MeetingGroup] {
        let calendar = Calendar.current
        var today: [Meeting] = [], yesterday: [Meeting] = []
        var week: [Meeting] = [], older: [Meeting] = []
        for meeting in libraryMeetings {
            if calendar.isDateInToday(meeting.date) {
                today.append(meeting)
            } else if calendar.isDateInYesterday(meeting.date) {
                yesterday.append(meeting)
            } else if let days = calendar.dateComponents([.day],
                                                         from: calendar.startOfDay(for: meeting.date),
                                                         to: calendar.startOfDay(for: Date())).day,
                      days < 7 {
                week.append(meeting)
            } else {
                older.append(meeting)
            }
        }
        return [
            MeetingGroup(id: "today", title: "Today", showsTime: true, meetings: today),
            MeetingGroup(id: "yesterday", title: "Yesterday", showsTime: true, meetings: yesterday),
            MeetingGroup(id: "week", title: "Previous 7 days", showsTime: false, meetings: week),
            MeetingGroup(id: "older", title: "Older", showsTime: false, meetings: older),
        ].filter { !$0.meetings.isEmpty }
    }

    private var openActionCount: Int {
        store.meetings.reduce(0) { $0 + $1.openActionItems.count }
    }

    private func delete(_ meeting: Meeting) {
        if selection == .meeting(meeting.id) { selection = nil }
        store.delete(meeting)
    }
}

/// The calm landing state: nothing selected, no recording — one clear action,
/// and the only screen in the app with room for the mascot to be itself.
private struct WelcomeView: View {
    @ObservedObject var monitor: AudioMonitor
    let newMeeting: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            SleepingSeal(width: 240)
                .padding(.bottom, 10)
            VStack(spacing: 4) {
                Text("Seal")
                    .font(Theme.pageTitle)
                Text("Private, on-device meeting notes")
                    .font(Theme.sub)
                    .foregroundStyle(.secondary)
            }
            Button("New Meeting") { newMeeting() }
                .buttonStyle(.linearPrimary)
                .padding(.top, 6)
            Text("⌘N · listening starts right away · nothing leaves your Mac")
                .font(Theme.meta)
                .foregroundStyle(.tertiary)
            if let error = monitor.errorMessage {
                Text(error)
                    .font(Theme.sub)
                    .foregroundStyle(Theme.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// App-wide first-run banner shown while the on-device models download, so the
/// user sees "it's fetching" across every pane instead of a silent wait. The
/// notes model reports a real percentage (`EmbeddedModelStatus`); the speech
/// model's download is opaque through WhisperKit's prewarm, so it shows a
/// "preparing" state. Renders nothing once neither is in flight — zero height.
private struct FirstRunDownloadBanner: View {
    @ObservedObject var monitor: AudioMonitor
    @ObservedObject private var notes = EmbeddedModelStatus.shared

    var body: some View {
        let speechPreparing = !monitor.modelStatus.isEmpty
        let notesProgress: Double? = { if case .downloading(let p) = notes.phase { return p }; return nil }()

        if speechPreparing || notesProgress != nil {
            VStack(alignment: .leading, spacing: 8) {
                if speechPreparing {
                    row(icon: "waveform", title: "Preparing the speech model…", progress: nil)
                }
                if let p = notesProgress {
                    row(icon: "sparkles",
                        title: "Downloading the on-device notes model… \(Int(p * 100))%",
                        progress: p)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            .transition(.move(edge: .top).combined(with: .opacity))
            .animation(.easeOut(duration: 0.2), value: speechPreparing)
            .animation(.easeOut(duration: 0.2), value: notesProgress != nil)
        }
    }

    @ViewBuilder
    private func row(icon: String, title: String, progress: Double?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Theme.sub)
                    .foregroundStyle(.secondary)
                if let progress {
                    ProgressView(value: progress).frame(maxWidth: 320)
                }
            }
            if progress == nil { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
        }
    }
}

private struct MeetingRow: View {
    let meeting: Meeting
    var showTime = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(primaryText)
                .font(Theme.body)
                .lineLimit(1)
            if let secondaryText {
                Text(secondaryText)
                    .font(Theme.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 5) {
                Text(meeting.date, style: showTime ? .time : .date)
                    .font(Theme.meta)
                    .foregroundStyle(.tertiary)
                if meeting.hasNotes {
                    Image(systemName: "doc.text")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
            }
            if let tags = meeting.tags, !tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(tags.prefix(3), id: \.self) { tag in
                        TagChip(text: tag)
                    }
                }
            }
        }
        .padding(.vertical, 1)
    }

    /// A meeting the AI hasn't named yet (still the placeholder, or blank).
    private var isUnnamed: Bool {
        let t = meeting.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == Meeting.defaultTitle
    }

    /// The bold line. For a named meeting it's the title; for an unnamed one the
    /// content preview is promoted so the row is identifiable instead of a wall
    /// of identical "New transcription" labels.
    private var primaryText: String { meeting.displayTitle }

    /// The quiet second line: the preview — unless it's already the bold line.
    private var secondaryText: String? {
        guard !isUnnamed, !meeting.preview.isEmpty else { return nil }
        return meeting.preview
    }
}

extension Notification.Name {
    /// File → New Meeting: start one, or go back to the one already running.
    static let sealNewMeeting = Notification.Name("SealNewMeeting")
}

private extension View {
    /// The window keeps its title (the Window menu, Mission Control, VoiceOver
    /// read it); only the toolbar's copy of it goes. macOS 26 only: that is
    /// where a toolbar spacer can hold Share at the trailing edge without the
    /// title (see `shareToolbar`); earlier systems keep the title.
    @ViewBuilder
    func withoutToolbarTitle() -> some View {
        if #available(macOS 26.0, *) {
            toolbar(removing: .title)
        } else {
            self
        }
    }
}

/// The two things the library itself has to tell the user, each said once:
/// that a session which never reached Stop was rebuilt at launch, and that
/// the disk refused a meeting.
private struct LibraryAlerts: ViewModifier {
    @EnvironmentObject private var store: MeetingStore
    @Binding var selection: Panel?

    func body(content: Content) -> some View {
        content
            // A session that never reached Stop last time was rebuilt at launch
            // (`SessionRecovery`). Said once, with a way straight to it.
            .alert(recoveredTitle, isPresented: Binding(get: { !store.recovered.isEmpty },
                                                        set: { if !$0 { store.recovered = [] } })) {
                Button(store.recovered.count == 1 ? "Open Meeting" : "Open the Latest") {
                    if let meeting = store.recovered.first { selection = .meeting(meeting.id) }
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
                Button("Try Again") {
                    store.saveFailure = nil
                    store.retryUnsaved()
                }
                Button("Not Now", role: .cancel) { store.saveFailure = nil }
            } message: { failure in
                Text(saveFailureMessage(failure))
            }
    }

    private var recoveredTitle: String {
        store.recovered.count == 1 ? "Seal recovered a meeting" : "Seal recovered \(store.recovered.count) meetings"
    }

    private var recoveredMessage: String {
        let intro = "Seal closed while it was recording, before the meeting could be saved."
        guard store.recovered.count == 1, let meeting = store.recovered.first else {
            return "\(intro) What had been transcribed up to that moment is in your library; the last few seconds of each may be missing."
        }
        let minutes = max(1, Int((meeting.duration / 60).rounded()))
        return "\(intro) The \(minutes)-minute transcript up to that moment is in your library; the last few seconds may be missing."
    }

    private func saveFailureMessage(_ failure: MeetingStore.SaveFailure) -> String {
        "“\(failure.title)” is open in Seal but not on your disk yet. \(failure.reason) "
            + "Free up some space, then try again — if Seal quits first, the meeting is lost."
    }
}
