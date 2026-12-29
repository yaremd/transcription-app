import SwiftUI
import AppKit
import Combine
import Sparkle

@main
struct LocalScribeApp: App {
    /// Quit goes through this, so a recording is never ended by ⌘Q alone.
    @NSApplicationDelegateAdaptor(SealAppDelegate.self) private var appDelegate
    @StateObject private var store: MeetingStore
    @StateObject private var vocabulary: VocabularyStore
    @StateObject private var settings: AppSettings
    @StateObject private var monitor: AudioMonitor
    @StateObject private var pill: FloatingPillController
    @StateObject private var detector: MeetingDetector
    @StateObject private var entitlements: EntitlementService
    @StateObject private var jobs: MeetingJobs

    /// Sparkle auto-updater: checks the appcast and installs signed updates.
    /// The policy delegate enforces the perpetual license's update window —
    /// Sparkle holds delegates weakly, so the App must retain it here.
    private let updaterController: SPUStandardUpdaterController
    private let updatePolicy: UpdatePolicy
    @StateObject private var updaterViewModel: CheckForUpdatesViewModel

    /// The library window's scene, so it can be opened again once closed.
    static let mainWindowID = "main"
    @Environment(\.openWindow) private var openWindow

    /// True when the test runner launched this process. The app hosts the unit
    /// tests, so its startup work runs at test startup too — and a test run has
    /// no business fetching the appcast, listening for meetings, or putting a
    /// floating panel on screen. (What actually blocked the runner was the
    /// Keychain read in `AppSettings.init`; see `Keychain.isOffLimits`.)
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init() {
        // Before anything can ask for a speech model: earlier builds let
        // WhisperKit default its cache into ~/Documents, where iCloud Drive
        // syncs it. Moving it is cheap when there is nothing to move, and it
        // has to happen before the first load or the models download twice.
        if !Self.isRunningTests, !DemoMode.isActive { WhisperModelStore.migrateLegacyCacheIfNeeded() }

        // Entitlements come first: the update policy consults them, and the
        // updater may check the appcast as soon as it starts.
        let entitlements = EntitlementService()
        let updatePolicy = UpdatePolicy(entitlements: entitlements)
        self.updatePolicy = updatePolicy
        let updaterController = SPUStandardUpdaterController(
            startingUpdater: !Self.isRunningTests && !DemoMode.isActive, updaterDelegate: updatePolicy, userDriverDelegate: nil)
        self.updaterController = updaterController
        _updaterViewModel = StateObject(wrappedValue: CheckForUpdatesViewModel(updater: updaterController.updater))

        let store = MeetingStore()
        // A session that never reached Stop last time — the app crashed, was
        // force-quit, lost power — is on disk in pieces. Make a meeting of it
        // before the window opens; the window says so. Never from a test run:
        // the test host opens the real library, and has no business moving
        // files around in it.
        if !Self.isRunningTests { store.recovered = SessionRecovery.recover(in: store) }
        let vocabulary = VocabularyStore()
        let settings = AppSettings()
        let monitor = AudioMonitor(store: store, vocabulary: vocabulary, settings: settings)
        SealAppDelegate.monitor = monitor
        SealAppDelegate.store = store
        _store = StateObject(wrappedValue: store)
        _vocabulary = StateObject(wrappedValue: vocabulary)
        _settings = StateObject(wrappedValue: settings)
        _monitor = StateObject(wrappedValue: monitor)
        _pill = StateObject(wrappedValue: FloatingPillController(monitor: monitor))
        _entitlements = StateObject(wrappedValue: entitlements)
        _jobs = StateObject(wrappedValue: MeetingJobs(store: store, settings: settings, vocabulary: vocabulary,
                                                      entitlements: entitlements))
        _detector = StateObject(wrappedValue: MeetingDetector(monitor: monitor, settings: settings))
    }

    var body: some Scene {
        WindowGroup(id: Self.mainWindowID) {
            RootView(monitor: monitor)
                .environmentObject(store)
                .environmentObject(settings)
                .environmentObject(vocabulary)
                .environmentObject(entitlements)
                .environmentObject(jobs)
                // The single upgrade surface: opened by any locked control.
                .sheet(item: $entitlements.upgradePrompt) { prompt in
                    UpgradeSheet(highlighted: prompt.feature)
                        .environmentObject(entitlements)
                }
                .frame(minWidth: 560, minHeight: 480)
                // Touching the controllers here guarantees SwiftUI actually
                // creates them — an @StateObject that body never reads may never
                // be realized, and then no pill / no meeting nudge would appear.
                .onAppear {
                    LibraryWindow.open = { openWindow(id: Self.mainWindowID) }
                    #if DEBUG
                    DemoDriver.prompt = { detector.stage($0) }
                    #endif
                    guard !Self.isRunningTests, !DemoMode.isStaged else { return }
                    pill.ensureActive()
                    // An isolated run must never listen for calls: with
                    // auto-start on, a screenshot instance once recorded 20 s
                    // of whatever the Mac was playing. A copy to try leaves
                    // them to the Seal that is installed.
                    if !DemoMode.isActive { detector.activate() }
                }
        }
        // One column with air on both sides, about the size of a page.
        .defaultSize(width: 880, height: 740)
        .commands {
            NewMeetingCommands(monitor: monitor)
            HelpCommands()
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updaterController.updater.checkForUpdates() }
                    .disabled(!updaterViewModel.canCheckForUpdates)
            }
            CommandGroup(after: .newItem) {
                Button("Import a Recording…") {
                    AudioImport.choose { files in
                        LibraryWindow.show()
                        jobs.importRecordings(files)
                    }
                }
                .keyboardShortcut("o", modifiers: .command)
                Button(monitor.isRunning ? "Stop Recording" : "Start Recording") {
                    monitor.toggle()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Star This Moment") { monitor.addHighlight() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                    .disabled(!monitor.isRunning)
                Button("Save What's on the Screen") { monitor.snapScreen() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(!monitor.isRunning)
            }
        }

        MenuBarExtra {
            MenuBarView(monitor: monitor, entitlements: entitlements)
        } label: {
            if monitor.isRunning {
                Image(systemName: "record.circle").accessibilityLabel("Seal, recording")
            } else {
                Image(nsImage: SealMark.menuBar).accessibilityLabel("Seal")
            }
        }

        Settings {
            SettingsView(vocabulary: vocabulary, settings: settings, entitlements: entitlements, monitor: monitor)
        }
    }
}

/// File → New Meeting (⌘N): the green Record button, from whichever page is
/// showing. It replaces File → New Window: Seal is one library in one window.
/// With that window closed, it starts listening and opens it on the live
/// meeting.
struct NewMeetingCommands: Commands {
    let monitor: AudioMonitor
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Meeting") {
                if RootView.onScreen > 0 {
                    NotificationCenter.default.post(name: .sealNewMeeting, object: nil)
                } else {
                    if !monitor.isRunning {
                        monitor.resetFinishedSession()
                        monitor.start()
                    }
                    openWindow(id: LocalScribeApp.mainWindowID)
                }
            }
            .keyboardShortcut("n", modifiers: .command)
        }
    }
}

/// Keeps the "Check for Updates…" menu item enabled only when Sparkle is
/// actually able to check (updater started, not mid-check).
final class CheckForUpdatesViewModel: ObservableObject {
    @Published var canCheckForUpdates = false
    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
    }
}

// MARK: - Floating recording tab

/// While a recording runs and Seal isn't in front, a tab waits against the
/// edge of the screen: the seal peeking out, proof the app still hears you.
/// Rest the pointer on it and it slides out with the time and the quick
/// actions (see `EdgeTabView`); dragged by the seal, it settles on
/// the nearer side and remembers the screen, the side and the height it was
/// left at. Hidden the moment the app is visibly in front or the recording
/// stops.
final class FloatingPillController: ObservableObject {
    private var panel: EdgeTabPanel?
    private let monitor: AudioMonitor
    private let model: EdgeTabModel
    private var cancellables: [AnyCancellable] = []
    private var collapseWork: DispatchWorkItem?
    private var expandWork: DispatchWorkItem?
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    /// The screen the tab is on: the one it was last dropped on, else the one
    /// Seal's window is on.
    private var screen: NSScreen?

    private static let sideKey = "edgeTabSide"
    private static let heightKey = "edgeTabHeight"
    private static let screenKey = "edgeTabScreen"
    private static let collapsedWidth = EdgeTabView.peekWidth

    init(monitor: AudioMonitor) {
        self.monitor = monitor
        model = EdgeTabModel(side: EdgeSide(rawValue: UserDefaults.standard.string(forKey: Self.sideKey) ?? "") ?? .right)
        let center = NotificationCenter.default
        // App focus, window minimize/restore, and window close all change
        // whether the user can currently see the app — re-evaluate on each.
        let triggers: [Notification.Name] = [
            NSApplication.didResignActiveNotification,
            NSApplication.didBecomeActiveNotification,
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
        ]
        for name in triggers {
            center.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &cancellables)
        }
        // $isRunning emits before the property is set — use the emitted value.
        monitor.$isRunning
            .receive(on: RunLoop.main)
            .sink { [weak self] running in self?.refresh(running: running) }
            .store(in: &cancellables)
        // The open face measured a new width (the time gained a digit): an
        // open panel follows it.
        model.$openWidth
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] width in
                guard let self, self.model.expanded else { return }
                self.place(width: width)
            }
            .store(in: &cancellables)
    }

    /// Called once from the app body — makes sure the controller exists and
    /// has evaluated the current window state.
    func ensureActive() {
        refresh()
    }

    /// The tab shows whenever a recording runs and the app isn't visibly in
    /// front of the user. "Visibly in front" is judged directly from window
    /// state: the app is active AND at least one real (titled) window is
    /// actually on screen — a minimized, hidden, or closed window is not.
    /// Judging it this way is robust against the invisible helper windows
    /// AppKit/SwiftUI keep around (status-bar items, released Settings
    /// windows), which used to be able to masquerade as "the" main window.
    private func refresh(running: Bool? = nil) {
        let isRecording = running ?? monitor.isRunning
        // The Dock icon carries a REC badge for the whole session — visible
        // reassurance even when the tab is hidden or on another screen.
        NSApp.dockTile.badgeLabel = isRecording ? "REC" : nil
        guard isRecording else { hide(); return }
        #if DEBUG
        // An isolated demo run shows the tab only when it is asked to, folded
        // or (`expanded`) open: it is somebody's screen.
        if DemoMode.isActive {
            guard let mode = ProcessInfo.processInfo.environment["SEAL_DEMO_PILL"] else { return }
            show()
            if mode == "expanded" { expand() }
            return
        }
        #endif
        let visiblyInFront = NSApp.isActive && NSApp.windows.contains { window in
            !(window is NSPanel)
                && window.styleMask.contains(.titled)
                && window.isVisible
                && !window.isMiniaturized
        }
        visiblyInFront ? hide() : show()
    }

    private func show() {
        if panel == nil { panel = makePanel() }
        screen = Self.savedScreen ?? LibraryWindow.current?.screen ?? NSScreen.main ?? NSScreen.screens.first
        place(width: model.expanded ? model.openWidth : Self.collapsedWidth)
        panel?.orderFrontRegardless()
    }

    private func hide() {
        collapseWork?.cancel()
        expandWork?.cancel()
        model.expanded = false
        panel?.orderOut(nil)
    }

    private func makePanel() -> EdgeTabPanel {
        let content = EdgeTabView(
            model: model, monitor: monitor,
            openApp: { LibraryWindow.show(recording: true) },
            hover: { [weak self] inside in self?.hover(inside) },
            drag: { [weak self] phase in self?.drag(phase) })
        let hosting = NSHostingView(rootView: content)
        // The panel's size is this controller's to set; left to itself the
        // hosting view would resize the window to its content on every change.
        hosting.sizingOptions = []

        // Non-activating: its buttons work without stealing focus from the
        // app the user is actually in (the call, the browser).
        let size = NSSize(width: Self.collapsedWidth, height: EdgeTabView.faceHeight)
        let panel = EdgeTabPanel(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false   // the face drags itself, and settles on an edge
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }

    /// Puts the panel against its side of its screen, at the height it was
    /// left at (near the top the first time).
    private func place(width: CGFloat, animate: Bool = false) {
        guard let panel, let screen = screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        model.side = Self.dockSide(on: screen, wanted: model.side)
        let frame = screen.visibleFrame
        let height = EdgeTabView.faceHeight
        let fraction = UserDefaults.standard.object(forKey: Self.heightKey) as? Double ?? 0.8
        let y = min(max(frame.minY + frame.height * CGFloat(fraction) - height / 2, frame.minY + 8),
                    frame.maxY - height - 8)
        let x = model.side == .right ? frame.maxX - width : frame.minX
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true, animate: animate)
        panel.invalidateShadow()
    }

    /// The display a screen is, as the system numbers it.
    private static func number(of screen: NSScreen) -> Int? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue
    }

    /// The screen the tab was last dropped on, if it is still connected.
    private static var savedScreen: NSScreen? {
        guard let saved = UserDefaults.standard.object(forKey: screenKey) as? Int else { return nil }
        return NSScreen.screens.first { number(of: $0) == saved }
    }

    /// The side of a screen the tab docks on: the one wanted, unless another
    /// display sits against it and not against the other side — the tab
    /// never hangs in the seam the pointer crosses between two screens.
    private static func dockSide(on screen: NSScreen, wanted: EdgeSide) -> EdgeSide {
        let f = screen.frame
        let beside = NSScreen.screens.filter { $0 != screen }.map(\.frame)
            .filter { $0.maxY > f.minY && $0.minY < f.maxY }
        let rightShared = beside.contains { abs($0.minX - f.maxX) < 2 }
        let leftShared = beside.contains { abs($0.maxX - f.minX) < 2 }
        switch wanted {
        case .right: return rightShared && !leftShared ? .left : .right
        case .left: return leftShared && !rightShared ? .right : .left
        }
    }

    // MARK: Opening and folding

    /// Opens after a moment's rest, not on contact: the pointer crossing on
    /// its way to another screen leaves it folded, and a quick grab drags the
    /// folded tab instead of opening it.
    private func hover(_ inside: Bool) {
        expandWork?.cancel()
        if inside {
            collapseWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.expand() }
            expandWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        } else {
            scheduleCollapse()
        }
    }

    /// The panel grows first, then the face opens inside it, so nothing is
    /// ever drawn outside the window. Not while it is pressed or dragged.
    private func expand() {
        guard !model.expanded, !model.dragging, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        place(width: model.openWidth)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { model.expanded = true }
    }

    private func scheduleCollapse(after delay: TimeInterval = 0.7) {
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.collapse() }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The face folds first, then the panel shrinks to the seal. Never while
    /// the tab is being dragged.
    private func collapse() {
        #if DEBUG
        if DemoMode.isActive, ProcessInfo.processInfo.environment["SEAL_DEMO_PILL"] == "expanded" { return }
        #endif
        guard model.expanded, !model.dragging else { return }
        withAnimation(.easeOut(duration: 0.16)) { model.expanded = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.model.expanded else { return }
            self.place(width: Self.collapsedWidth)
        }
    }

    // MARK: Dragging

    /// Follows the pointer anywhere; let go, it settles on the nearer side of
    /// the screen it was dropped on (the outer one, if the nearer is shared
    /// with another display), at that height, and remembers all three.
    private func drag(_ phase: EdgeTabDrag) {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        switch phase {
        case .changed:
            if dragStart == nil {
                dragStart = (mouse, panel.frame.origin)
                model.dragging = true
                collapseWork?.cancel()
                expandWork?.cancel()
            }
            guard let start = dragStart else { return }
            panel.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                         y: start.origin.y + mouse.y - start.mouse.y))
        case .ended:
            dragStart = nil
            model.dragging = false
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? panel.screen else { return }
            self.screen = screen
            let frame = screen.visibleFrame
            let nearer: EdgeSide = panel.frame.midX < frame.midX ? .left : .right
            let side = Self.dockSide(on: screen, wanted: nearer)
            let fraction = min(max((panel.frame.midY - frame.minY) / frame.height, 0.05), 0.95)
            UserDefaults.standard.set(side.rawValue, forKey: Self.sideKey)
            UserDefaults.standard.set(Double(fraction), forKey: Self.heightKey)
            if let number = Self.number(of: screen) {
                UserDefaults.standard.set(number, forKey: Self.screenKey)
            }
            model.side = side
            let width = panel.frame.width
            let y = frame.minY + frame.height * fraction - panel.frame.height / 2
            let x = side == .right ? frame.maxX - width : frame.minX
            panel.setFrame(NSRect(x: x, y: y, width: width, height: panel.frame.height), display: true, animate: true)
            panel.invalidateShadow()
            scheduleCollapse(after: 1.2)
        }
    }
}
