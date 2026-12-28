// Photographs the window with its real "…" menu open.
//
// A menu is a window of its own, so this asks the system for a picture made of
// this app's windows only: nothing else on the screen can end up in it.

import AppKit
import ScreenCaptureKit

@MainActor
enum MenuCamera {
    /// The same entries as MoreMenu in Screens.swift.
    static func moreMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, submenu: Bool = false) {
            let item = NSMenuItem(title: title, action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.isEnabled = true
            if submenu { item.submenu = NSMenu() }
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        add("Rewrite notes", "wand.and.sparkles", submenu: true)
        add("Draft a follow-up", "envelope")
        menu.addItem(.separator())
        add("Folder", "folder", submenu: true)
        add("Tags…", "tag")
        add("Name the speakers…", "person.2")
        menu.addItem(.separator())
        add("Delete meeting…", "trash")
        return menu
    }

    static func photograph(window: NSWindow, dark: Bool, out: String, then done: @escaping @MainActor () -> Void) {
        guard let view = window.contentView, let screen = window.screen else { done(); return }
        let menu = moreMenu()
        menu.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.orderFrontRegardless()
        let frame = window.frame
        // The display counts from its top left, AppKit from its bottom left.
        let area = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY,
                          width: frame.width, height: frame.height)
        let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
        let camera = Task.detached {
            try? await Task.sleep(for: .milliseconds(650))
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let mine = content.windows.filter { $0.owningApplication?.processID == getpid() }
                guard let shown = content.displays.first(where: { $0.displayID == display }) else { return }
                let settings = SCStreamConfiguration()
                settings.sourceRect = area
                settings.width = Int(area.width * 2)
                settings.height = Int(area.height * 2)
                settings.showsCursor = false
                settings.backgroundColor = .clear
                let picture = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: shown, including: mine), configuration: settings)
                let file = NSBitmapImageRep(cgImage: picture)
                try file.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                print("\(URL(fileURLWithPath: out).lastPathComponent) (\(mine.count) of our own windows)")
            } catch {
                print("menu picture failed: \(error)")
            }
            RunLoop.main.perform(inModes: [.eventTracking, .default]) { menu.cancelTracking() }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        // Under the "…" button, its right edge on the button's right edge.
        let width = menu.size.width
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - width - 8, y: view.isFlipped ? 48 : view.bounds.maxY - 48), in: view)
        Task { await camera.value; window.orderBack(nil); done() }
    }
}
