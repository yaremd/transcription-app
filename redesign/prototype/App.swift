// H · Floe design prototype: the window, and the two ways of using it.
//
// Looking (run.sh): a real, focused window. Left and right arrows change the
// screen, 1 to 6 jump to one, D switches light and dark, Cmd-Q quits.
//
// Photographing (shoot.sh, shoot-all.sh): the window shows each screen in turn
// and saves a picture of itself, of that one window and nothing else on screen.

import AppKit
import SwiftUI

enum Screen: String, CaseIterable {
    case home, live, notes, ask, meetings, firstrun
    /// Not a design: see GlassLab.
    case lab

    /// The order the arrow keys walk through.
    static let tour: [Screen] = [.home, .live, .notes, .ask, .meetings, .firstrun]
}

struct Root: View {
    var screen: Screen
    /// Being photographed: nothing reacts to the pointer, so a cursor that
    /// happens to rest on a button cannot light it up in the picture.
    var still = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = scheme == .dark ? Palette.dark : Palette.light
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [palette.pageTop, palette.pageBottom], startPoint: .top, endPoint: .bottom)
            Group {
                switch screen {
                case .home: HomeScreen()
                case .live: LiveScreen()
                case .notes: NotesScreen()
                case .ask: NotesScreen(companion: true)
                case .meetings: HomeScreen(list: true)
                case .firstrun: FirstRunScreen()
                case .lab: GlassLab()
                }
            }
            .frame(width: 1280, height: 800, alignment: .topLeading)
            .allowsHitTesting(!still)
        }
        .frame(width: 1280, height: 800)
        .environment(\.palette, palette)
        .environment(\.controlActiveState, .key)
        .ignoresSafeArea()
    }
}

/// A photograph taken from behind other windows would show an inactive window:
/// grey traffic lights and dimmed controls. These two overrides keep those
/// looking active. They do not bring the glass to life, though: system glass
/// only shows its highlights and refraction in a window that really is in front,
/// which is why shoot-all.sh brings it forward.
final class FrontLookWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

final class FrontLookApp: NSApplication {
    /// On while photographing from behind other windows.
    static var pretendActive = false
    override var isActive: Bool { Self.pretendActive ? true : super.isActive }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var hosting: NSHostingView<Root>?
    /// Screens still to photograph: screen, dark?, where to save.
    private var queue: [(Screen, Bool, String)] = []
    /// What is on show.
    private var showing = Screen.home
    private var showingDark = false
    private var looking = false
    /// Photographing as the focused window, and how often focus was taken back.
    private var wantsFocus = false
    private var focusTries = 0

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        showing = Screen(rawValue: env["SEAL_PROTO_SCREEN"] ?? "home") ?? .home
        showingDark = env["SEAL_PROTO_APPEARANCE"] == "dark"
        looking = env["SEAL_PROTO_LIVE"] == "1"
        let front = looking ? "2" : (env["SEAL_PROTO_FRONT"] ?? "0")
        wantsFocus = front == "2" && !looking
        FrontLookApp.pretendActive = front != "2"

        // "home:light,home:dark,..." photographs several screens in one run, so a
        // focused window only has to appear once.
        if looking {
            queue = []
        } else if let sequence = env["SEAL_PROTO_SEQUENCE"], let dir = env["SEAL_PROTO_OUTDIR"] {
            queue = sequence.split(separator: ",").compactMap { item in
                let parts = item.split(separator: ":").map(String.init)
                guard parts.count == 2, let next = Screen(rawValue: parts[0]) else { return nil }
                return (next, parts[1] == "dark", "\(dir)/\(parts[0])-\(parts[1]).png")
            }
        } else if let out = env["SEAL_PROTO_OUT"] {
            queue = [(showing, showingDark, out)]
        }
        if let first = queue.first {
            showing = first.0
            showingDark = first.1
        }

        let frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let window: NSWindow = front == "2"
            ? NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
            : FrontLookWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        window.title = "Seal design prototype"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        if env["SEAL_PROTO_TOOLBAR"] != "0" {
            // An empty unified toolbar gives the title bar the height the real app
            // will have. That height is what places the traffic lights and sets
            // how round the window's corners are.
            let toolbar = NSToolbar(identifier: "floe")
            toolbar.displayMode = .iconOnly
            window.toolbar = toolbar
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
        }
        window.appearance = NSAppearance(named: showingDark ? .darkAqua : .aqua)
        let hosting = NSHostingView(rootView: Root(screen: showing, still: !looking))
        hosting.sizingOptions = []
        window.contentView = hosting
        // The content runs under the title bar, so the window itself is 1280 x 800.
        window.setFrame(frame, display: true)
        window.center()
        self.window = window
        self.hosting = hosting

        if looking {
            // The layout is a fixed picture, so the window does not resize.
            window.contentMinSize = frame.size
            window.contentMaxSize = frame.size
            NSApp.setActivationPolicy(.regular)
            installMenu()
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                (self?.handleKey(event) ?? false) ? nil : event
            }
        }
        switch front {
        case "2":
            // Really in front and focused: system glass only shows its highlights
            // and refraction in the active window.
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        case "1":
            window.orderFrontRegardless()
        default:
            window.orderBack(nil)
        }

        guard !queue.isEmpty else { return }
        let settle = Double(env["SEAL_PROTO_DELAY"] ?? "") ?? 1.4
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { self.photographNext() }
    }

    private func show() {
        window?.appearance = NSAppearance(named: showingDark ? .darkAqua : .aqua)
        hosting?.rootView = Root(screen: showing, still: !looking)
    }

    // MARK: Looking

    private func installMenu() {
        let main = NSMenu()
        let item = NSMenuItem()
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit Seal Prototype", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = menu
        main.addItem(item)
        NSApp.mainMenu = main
    }

    /// Arrows walk through the screens, 1 to 6 jump, D switches light and dark.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let tour = Screen.tour
        let index = tour.firstIndex(of: showing) ?? 0
        switch event.keyCode {
        case 124, 125: showing = tour[(index + 1) % tour.count]
        case 123, 126: showing = tour[(index + tour.count - 1) % tour.count]
        case 2: showingDark.toggle()
        default:
            guard let digit = Int(event.charactersIgnoringModifiers ?? ""), tour.indices.contains(digit - 1)
            else { return false }
            showing = tour[digit - 1]
        }
        show()
        return true
    }

    // MARK: Photographing

    private func photographNext() {
        guard let window, let (_, _, out) = queue.first else {
            NSApp.terminate(nil)
            return
        }
        // If something else took the focus, take it back first: without it the
        // glass in the picture would be the flat, inactive kind.
        let focused = window.isKeyWindow && NSRunningApplication.current.isActive
        if wantsFocus, !focused, focusTries < 4 {
            focusTries += 1
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.photographNext() }
            return
        }
        focusTries = 0
        if wantsFocus {
            print("\(focused ? "focused " : "NOT FOCUSED") \(URL(fileURLWithPath: out).lastPathComponent)")
        }
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l\(window.windowNumber)", out]
        try? shot.run()
        shot.waitUntilExit()
        queue.removeFirst()

        guard let (screen, dark, _) = queue.first else {
            NSApp.terminate(nil)
            return
        }
        showing = screen
        showingDark = dark
        show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.photographNext() }
    }
}

@main
enum FloeProto {
    static func main() {
        let app = FrontLookApp.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
