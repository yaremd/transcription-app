import SwiftUI

/// Seal's one window. Whatever says "open Seal" from outside it (the menu
/// bar, the edge tab, the prompts about a call) comes through here.
enum LibraryWindow {
    /// The window, while there is one.
    fileprivate(set) static weak var current: NSWindow?
    /// Puts one up. Set by the app, which is who can.
    @MainActor static var open: @MainActor () -> Void = { NSWorkspace.shared.open(Bundle.main.bundleURL) }

    /// Brings the window to the front, and opens it again if it was closed.
    /// `recording` turns it to the page of the meeting being recorded.
    @MainActor
    static func show(recording: Bool = false) {
        // A demo run stays behind whatever the person at the Mac is doing.
        if !DemoMode.isStaged { NSApp.activate(ignoringOtherApps: true) }
        guard let window = current, window.isVisible || window.isMiniaturized else { return open() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if recording { NotificationCenter.default.post(name: .sealShowRecording, object: nil) }
    }

    /// Goes behind the pages, and says which window they are in.
    struct Mark: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView { MarkView() }
        func updateNSView(_ view: NSView, context: Context) {}

        private final class MarkView: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let window else { return }
                LibraryWindow.current = window
                #if DEBUG
                DemoDriver.arrived(window)
                #endif
            }
        }
    }
}

extension Notification.Name {
    /// Go to the meeting being recorded.
    static let sealShowRecording = Notification.Name("SealShowRecording")
}
