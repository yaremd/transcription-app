// The prototype's window, and the two ways of using it.
//
// Using it (run.sh): a real window you can click through. D switches light and
// dark when nothing is being typed, Cmd-Q quits. Nothing is recorded.
//
// Photographing it (shoot.sh): the window shows each screen in turn and saves a
// picture of itself, of that one window and nothing else on the screen.

import AppKit
import SwiftUI

/// One picture: what is on the stage, and how big the window is.
struct Shot {
    var name: String
    var size = CGSize(width: 880, height: 740)
    /// With a menu open: the system's own menu, not a drawing of one.
    var menu: MenuCamera.Which?
    var set: @MainActor (Stage) -> Void

    @MainActor static let all: [Shot] = [
        Shot(name: "home") { _ in },
        Shot(name: "soon") { stage in
            stage.soon = true
            stage.days[0].meetings[0].startsIn = "in 2 min"
        },
        Shot(name: "todo") { $0.homeTab = .todo },
        Shot(name: "search") { stage in
            stage.searching = true
            stage.find = Sample.foundWord
        },
        Shot(name: "ahead") { $0.open(Sample.review) },
        Shot(name: "start") { stage in
            stage.record()
            stage.elapsed = 4
        },
        Shot(name: "live") { stage in
            stage.place = .page
            stage.phase = .live
            stage.meeting = Sample.review
        },
        Shot(name: "saidsofar") { stage in
            stage.place = .page
            stage.phase = .live
            stage.meeting = Sample.review
            stage.pageTab = .transcript
        },
        Shot(name: "writing") { stage in
            stage.place = .page
            stage.phase = .writing
            stage.meeting = Sample.reviewDone
        },
        Shot(name: "done") { stage in
            stage.place = .page
            stage.meeting = Sample.reviewDone
        },
        Shot(name: "donesaid") { stage in
            stage.place = .page
            stage.meeting = Sample.reviewDone
            stage.pageTab = .transcript
        },
        Shot(name: "doneask") { stage in
            stage.place = .page
            stage.meeting = Sample.reviewDone
            stage.answer = Sample.reviewAnswer
        },
        Shot(name: "donemenu", menu: .more) { stage in
            stage.place = .page
            stage.meeting = Sample.reviewDone
        },
        Shot(name: "doneshare", menu: .share) { stage in
            stage.place = .page
            stage.meeting = Sample.reviewDone
        },
        Shot(name: "homeafter") { stage in
            stage.days[0].meetings[0] = Sample.reviewDone
        },
        Shot(name: "elsewhere") { stage in
            stage.phase = .live
            stage.meeting = Sample.review
            stage.days[0].meetings[0].time = "Now"
            stage.days[0].meetings[0].startsIn = nil
        },
        Shot(name: "beside", size: CGSize(width: 400, height: 740)) { stage in
            stage.place = .page
            stage.phase = .live
            stage.meeting = Sample.review
            stage.meeting.jots = []
            stage.elapsed = 14
        },
        Shot(name: "notes") { stage in stage.place = .page },
        Shot(name: "transcript") { stage in
            stage.place = .page
            stage.pageTab = .transcript
        },
        Shot(name: "ask") { stage in
            stage.place = .page
            stage.answer = Sample.answer
        },
        Shot(name: "menu", menu: .more) { stage in stage.place = .page },
        Shot(name: "share", menu: .share) { stage in stage.place = .page },
        Shot(name: "menulive", menu: .live) { stage in
            stage.place = .page
            stage.phase = .live
            stage.meeting = Sample.review
        },
        Shot(name: "firstrun") { stage in
            stage.place = .firstRun
            stage.microphoneOn = true
        },
        Shot(name: "day") { stage in stage.place = .day },
    ]
}

/// A photograph taken from behind other windows would show an inactive window:
/// grey traffic lights, dimmed controls, flat glass. This window answers "yes"
/// whenever AppKit asks if it looks active, so it can be photographed the way
/// it looks in use without taking the focus from whoever is at the Mac.
/// Only for these pictures: the app itself must never do this.
final class FrontLookWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    @objc(hasKeyAppearance) func looksKey() -> Bool { true }
    @objc(hasMainAppearance) func looksMain() -> Bool { true }
    @objc(_hasKeyAppearance) func looksKeyInside() -> Bool { true }
    @objc(_hasMainAppearance) func looksMainInside() -> Bool { true }
    @objc(_hasActiveAppearance) func looksActive() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) func looksActiveAnyway() -> Bool { true }
    @objc(_hasActiveControls) func controlsLookActive() -> Bool { true }
    @objc(_hasActiveAppearanceForStandardWindowButton:) func buttonLooksActive(_ button: UInt) -> Bool { true }
}

final class FrontLookApp: NSApplication {
    static var pretendActive = false
    override var isActive: Bool { Self.pretendActive ? true : super.isActive }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var hosting: NSHostingView<RootView>?
    private var stage = Stage()
    private var clock: Timer?

    private struct Job { let shot: Shot; let dark: Bool; let out: String }
    private var queue: [Job] = []
    private var wantsFront = false
    private var frontTries = 0

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        let using = env["SEAL_PROTO_USE"] == "1"
        wantsFront = using || env["SEAL_PROTO_FRONT"] == "1"
        FrontLookApp.pretendActive = !wantsFront

        if let list = env["SEAL_PROTO_SHOTS"], let folder = env["SEAL_PROTO_OUT"] {
            queue = list.split(separator: ",").compactMap { item in
                let parts = item.split(separator: ":").map(String.init)
                guard parts.count == 2, let shot = Shot.all.first(where: { $0.name == parts[0] }) else { return nil }
                return Job(shot: shot, dark: parts[1] == "dark", out: "\(folder)/\(parts[0])-\(parts[1]).png")
            }
        }

        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let frame = NSRect(origin: .zero, size: CGSize(width: 880, height: 740))
        let window: NSWindow = wantsFront
            ? NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
            : FrontLookWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        window.title = "Seal"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 380, height: 420)
        self.window = window

        if using {
            NSApp.setActivationPolicy(.regular)
            installMenu()
            window.appearance = NSAppearance(named: env["SEAL_PROTO_DARK"] == "1" ? .darkAqua : .aqua)
            present(stage, size: frame.size)
            window.center()
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handle(event) == true ? nil : event
            }
            clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } else {
            guard let first = queue.first else { NSApp.terminate(nil); return }
            show(first)
        }

        if wantsFront {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderBack(nil)
        }
        guard !queue.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { self.photograph() }
    }

    private func present(_ stage: Stage, size: CGSize) {
        guard let window else { return }
        let hosting = NSHostingView(rootView: RootView(stage: stage))
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = [.toolbars]
        window.contentView = hosting
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
        self.hosting = hosting
    }

    // MARK: Using it

    private func installMenu() {
        let main = NSMenu()
        let item = NSMenuItem()
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit Seal Prototype", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = menu
        main.addItem(item)
        NSApp.mainMenu = main
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              event.keyCode == 2, !(window?.firstResponder is NSTextView) else { return false }
        let dark = window?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        window?.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
        return true
    }

    private var wrote = 0
    private func tick() {
        switch stage.phase {
        case .live:
            stage.elapsed += 1
            // The invented conversation arrives a turn every four seconds.
            let said = Sample.review.lines
            if stage.elapsed % 4 == 0, stage.meeting.lines.count < said.count {
                stage.meeting.lines.append(said[stage.meeting.lines.count])
            }
        case .writing:
            wrote += 1
            guard wrote >= 3 else { return }
            wrote = 0
            stage.finishWriting()
        case .ahead, .saved: break
        }
    }

    // MARK: Photographing it

    private func show(_ job: Job) {
        let stage = Stage()
        stage.still = true
        job.shot.set(stage)
        self.stage = stage
        window?.appearance = NSAppearance(named: job.dark ? .darkAqua : .aqua)
        present(stage, size: job.shot.size)
        window?.center()
        window?.makeFirstResponder(nil)
    }

    private func photograph() {
        guard let window, let job = queue.first else { NSApp.terminate(nil); return }
        let inFront = window.isKeyWindow && NSRunningApplication.current.isActive
        if wantsFront, !inFront, frontTries < 4 {
            frontTries += 1
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.photograph() }
            return
        }
        frontTries = 0
        window.makeFirstResponder(nil)
        if let menu = job.shot.menu {
            MenuCamera.photograph(menu, window: window, dark: job.dark, out: job.out) { self.next() }
            return
        }
        let camera = Process()
        camera.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        camera.arguments = ["-x", "-o", "-l\(window.windowNumber)", job.out]
        try? camera.run()
        camera.waitUntilExit()
        print("\(wantsFront ? (inFront ? "front " : "BEHIND ") : "")\(URL(fileURLWithPath: job.out).lastPathComponent)")
        next()
    }

    private func next() {
        queue.removeFirst()
        guard let next = queue.first else { NSApp.terminate(nil); return }
        show(next)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.photograph() }
    }
}

@main
enum SealPrototype {
    @MainActor static func main() {
        let app = FrontLookApp.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
