import SwiftUI
import EventKit

/// The window: the list, or one meeting. Nothing else is open beside it, so
/// there is one place to be and one way back. The recorder lives above it,
/// and going from page to page never touches a recording.
struct RootView: View {
    /// Not watched here: it changes several times a second while recording,
    /// and only the pages that show it have to know.
    let monitor: AudioMonitor

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var entitlements: EntitlementService
    @EnvironmentObject private var jobs: MeetingJobs
    @StateObject private var upcoming = UpcomingMeetings()
    @StateObject private var prompts = LibraryPrompts()

    @State private var place = Place.home
    /// Which half a meeting's page opens on.
    @State private var opening = PageTab.notes
    @State private var home = HomeState()
    @State private var reporting = false
    /// One-time thank-you for beta-era installs (YAR-101).
    @AppStorage("betaThankYouShown") private var thankedBeta = false
    @State private var thankingBeta = false

    /// How many windows are showing the library, so File → New Meeting knows
    /// whether there is one to send to or one to open first.
    static var onScreen = 0

    var body: some View {
        page
            .withoutWindowTitle()
            // `selection`, not `accent`: this tint reaches toggle tracks and
            // selected text, which macOS draws with a white foreground we
            // can't override. See Theme.selection.
            .tint(Theme.selection)
            // The toolbar draws nothing of its own: the page's background
            // reaches up through it. Left to itself it is a material that
            // samples the desktop behind the window.
            .toolbarBackground(.hidden, for: .windowToolbar)
            .background { Theme.background.ignoresSafeArea() }
            .background { LibraryWindow.Mark() }
            .modifier(RecorderWatch(monitor: monitor, place: $place))
            // File → New Meeting (⌘N), from anywhere.
            .onReceive(NotificationCenter.default.publisher(for: .sealNewMeeting)) { _ in record(nil) }
            .onReceive(NotificationCenter.default.publisher(for: .sealShowRecording)) { _ in
                if monitor.isRunning { go(.live) }
            }
            .onAppear { Self.onScreen += 1 }
            .onDisappear { Self.onScreen -= 1 }
            .onAppear(perform: begin)
            .onChange(of: place) { old, new in release(leaving: old, entering: new) }
            .task(id: settings.calendarContextEnabled) {
                guard !LocalScribeApp.isRunningTests else { return }
                await upcoming.run(enabled: settings.calendarContextEnabled && entitlements.allows(.calendarContext),
                                   library: store)
            }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in upcoming.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                upcoming.refresh()
            }
            // Hears how the notes model's download is going. It doesn't start
            // one: the model is fetched the first time notes are written.
            .task { await EmbeddedModelStatus.shared.attach() }
            .sheet(isPresented: $thankingBeta, onDismiss: { thankedBeta = true }) {
                BetaThankYouSheet { thankingBeta = false }
            }
            .modifier(ReportProblemPresenter(isPresented: $reporting))
            .modifier(LibraryQuestions(prompts: prompts, deleted: { id in
                if place == .meeting(id) { place = .home }
            }, renamed: { old, new in
                if home.narrowing.folder == old { home.narrowing.folder = new }
            }))
            .modifier(LibraryAlerts { go(.meeting($0)) })
            .modifier(Imports(jobs: jobs) { if place == .home { go(.meeting($0)) } })
    }

    @ViewBuilder
    private var page: some View {
        if !settings.hasOnboarded {
            FirstRunPage(monitor: monitor) { recording in
                settings.hasOnboarded = true
                if !settings.usingCloudNotes, !DemoMode.isStaged { EmbeddedModelStatus.shared.startIfNeeded() }
                if recording { record(nil) }
            }
        } else {
            switch place {
            case .home:
                HomePage(monitor: monitor, upcoming: upcoming, prompts: prompts, state: $home, go: go, record: record)
            case .ahead(let meeting):
                AheadPage(meeting: meeting, now: upcoming.now, monitor: monitor, go: go, record: record)
                    .id(meeting.id)
            case .live:
                LivePage(monitor: monitor, tab: opening, go: go)
            case .meeting(let id):
                if let meeting = store.meetings.first(where: { $0.id == id }) {
                    MeetingPage(meeting: meeting, monitor: monitor, jobs: jobs, prompts: prompts, tab: opening, go: go)
                        .id(id)
                } else {
                    // Deleted from somewhere else.
                    Color.clear.onAppear { place = .home }
                }
            }
        }
    }

    private func go(_ next: Place) {
        opening = .notes
        place = next
    }

    /// Starts recording, and goes to its page. While something is being
    /// recorded already it only goes there.
    private func record(_ meeting: UpcomingMeeting?) {
        if !monitor.isRunning {
            monitor.resetFinishedSession()
            monitor.start(for: meeting?.context)
        }
        if monitor.isRunning { go(.live) }
    }

    /// The meeting whose questions a page shows.
    private func asked(on place: Place) -> UUID? {
        switch place {
        case .meeting(let id): return id
        case .live: return monitor.isRunning ? monitor.currentMeetingID : nil
        case .home, .ahead: return nil
        }
    }

    /// Leaving a meeting's page lets its Ask conversation, and the memory it
    /// holds, go: see `MLXEngine.conversationToRelease`.
    private func release(leaving old: Place, entering new: Place) {
        guard let id = MLXEngine.conversationToRelease(leaving: asked(on: old), entering: asked(on: new),
                                                       recording: monitor.isRunning ? monitor.currentMeetingID : nil)
        else { return }
        Task { await MLXEngine.shared.dropConversation(for: id) }
    }

    private func begin() {
        // Opened while recording: from ⌘N with the window closed, or by a
        // call that Seal picked up.
        if monitor.isRunning { place = .live }
        // Warm the speech model now, so that the words of the first recording
        // have nothing to wait for. (A test run brings its own, and preparing
        // this one for nothing would take it a minute and a half and over a
        // gigabyte of the disk.)
        if !LocalScribeApp.isRunningTests {
            monitor.prewarmModel()
            jobs.getMissingWords(whenever: { !monitor.needsSpeechModel })
        }
        settings.appearance.apply()
        Cursor.watch()
        // One-time note for installs that predate the Free/Pro line
        // (YAR-101). Never for licensed or fresh installs.
        if entitlements.isMonetized, !thankedBeta, settings.hasOnboarded, entitlements.license == nil,
           store.meetings.contains(where: { $0.date < Self.paywallEpoch }) {
            thankingBeta = true
        }
        #if DEBUG
        stage()
        #endif
    }

    /// When the Free/Pro line first reached the public beta (v0.17,
    /// 2026-08-11): meetings older than this mark a beta-era install.
    private static let paywallEpoch = ISO8601DateFormatter().date(from: "2026-08-11T00:00:00Z")!
}

/// Takes a recording made elsewhere, dropped anywhere but on the bar (which
/// takes files to ask about), and opens the meeting it becomes.
private struct Imports: ViewModifier {
    @ObservedObject var jobs: MeetingJobs
    let open: (UUID) -> Void
    @EnvironmentObject private var settings: AppSettings
    /// A file is being held over the window.
    @State private var receiving = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if receiving {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Theme.accent, lineWidth: 2)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: AudioImport.droppable, isTargeted: $receiving) { providers in
                guard settings.hasOnboarded else { return false }
                return AudioImport.drop(providers) { jobs.importRecordings([$0], temporary: $1) }
            }
            .onChange(of: jobs.imported) { _, id in
                guard let id else { return }
                jobs.imported = nil
                open(id)
            }
            .alert("“\(jobs.importProblem?.name ?? "")” couldn’t be imported",
                   isPresented: Binding(get: { jobs.importProblem != nil }, set: { if !$0 { jobs.importProblem = nil } }),
                   presenting: jobs.importProblem) { _ in
                Button("OK", role: .cancel) { jobs.importProblem = nil }
            } message: { Text($0.reason) }
    }
}

/// Follows the recorder: to the page of a recording that was started
/// somewhere else, to the saved meeting when it is over, and home when there
/// was nothing to save.
private struct RecorderWatch: ViewModifier {
    @ObservedObject var monitor: AudioMonitor
    @Binding var place: Place

    func body(content: Content) -> some View {
        content
            .onChange(of: monitor.isRunning) { _, running in
                if running {
                    if place == .home { place = .live }
                } else if place == .live, monitor.finishedMeetingID == nil, !monitor.isFinishing {
                    place = .home
                }
            }
            .onChange(of: monitor.isFinishing) { _, finishing in
                if !finishing, place == .live, monitor.finishedMeetingID == nil, !monitor.isRunning { place = .home }
            }
            // Also when the window opens after a Stop that came from the menu
            // bar: the meeting is what it is opened for.
            .onChange(of: monitor.finishedMeetingID, initial: true) { _, id in
                guard let id else { return }
                monitor.finishedMeetingID = nil
                place = .meeting(id)
            }
    }
}

extension Notification.Name {
    /// File → New Meeting: start one, or go back to the one already running.
    static let sealNewMeeting = Notification.Name("SealNewMeeting")
}

#if DEBUG
// MARK: - Screens for a photograph

extension RootView {
    /// Puts an isolated demo run (see `DemoMode`) on one screen, since
    /// nothing can click through the app from outside. `SEAL_DEMO_PAGE` says
    /// which.
    private func stage() {
        guard DemoMode.isActive else { return }
        DemoDriver.start()
        let env = ProcessInfo.processInfo.environment
        // "1280x800": the window's size, which nothing can drag either.
        if let size = env["SEAL_DEMO_WINDOW"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            later(0.3) {
                guard let window = LibraryWindow.current,
                      let screen = window.screen ?? NSScreen.main else { return }
                window.setFrame(NSRect(x: screen.visibleFrame.midX - size[0] / 2, y: screen.visibleFrame.midY - size[1] / 2,
                                       width: size[0], height: size[1]), display: true, animate: false)
            }
        }
        if env["SEAL_DEMO_LIVE"] == "1" {
            monitor.beginDemoSession()
            place = .live
            // An image from disk stands in for the screen, so the capture
            // path is visible without the real one.
            if let path = env["SEAL_DEMO_SNAP"], !path.isEmpty {
                later(7) { monitor.snapDemoImage(URL(fileURLWithPath: path)) }
            }
        }
        // Recordings to bring in, since nothing can drop a file on the window
        // or pick one in the panel: "/a/One.m4a:/b/Two.m4a". Making them into
        // meetings takes the models, so it needs SEAL_DEMO_MODEL=1 as well.
        if let files = env["SEAL_DEMO_IMPORT"]?.split(separator: ":"), !files.isEmpty {
            later(1) { jobs.importRecordings(files.map { URL(fileURLWithPath: String($0)) }) }
        }
        let latest = store.meetings.max { $0.date < $1.date }
        let parts = (env["SEAL_DEMO_PAGE"] ?? "").split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first {
        case "todo": home.tab = .todo
        case "search":
            home.searching = true
            home.query = parts.count > 1 ? parts[1] : ""
        case "ahead": later(0.5) { if let next = upcoming.today.last { go(.ahead(next)) } }
        case "said":
            opening = .transcript
            if monitor.isRunning { place = .live } else if let latest { place = .meeting(latest.id) }
        case "open", "writing", "rewritten", "followup", "problem", "who":
            guard let latest else { return }
            place = .meeting(latest.id)
            later(0.4) { jobs.stage(parts[0], for: latest) }
        default: break
        }
    }

    private func later(_ seconds: Double, _ run: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            run()
        }
    }
}
#endif
