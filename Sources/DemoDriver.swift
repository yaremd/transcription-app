#if DEBUG
import AppKit

/// Works an isolated demo run (see `DemoMode`) from a list of steps, so a
/// screen can be tried and photographed on a Mac somebody else is using. The
/// events go straight to this app's own window, which may be off the screen;
/// the pointer and the keyboard are never touched. `SEAL_DEMO_STEPS` is a
/// file with one step to a line.
@MainActor
enum DemoDriver {
    static func start() {
        guard DemoMode.isActive, !started, let path = ProcessInfo.processInfo.environment["SEAL_DEMO_STEPS"],
              let script = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        if let url = DemoMode.container?.appendingPathComponent("pid") {
            try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: url, atomically: true, encoding: .utf8)
        }
        started = true
        Task { @MainActor in
            await waitForWindow()
            for line in script.components(separatedBy: .newlines) {
                let line = line.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                await step(line)
            }
            say("done")
        }
    }

    /// Once: a window opened again later doesn't begin the steps anew.
    private static var started = false
    private static var window: NSWindow? { chosen ?? LibraryWindow.current }
    /// Another window that the steps are for: Settings, a sheet, a popover.
    private static weak var chosen: NSWindow?

    /// Puts up the prompt that offers to record a call ("zoom", "browser"),
    /// or the one after it ("ended").
    static var prompt: ((String) -> Void)?

    /// The size of the window once it has been moved out of sight.
    private static var away: NSSize?

    /// Off every screen: nobody sees it, and it draws all the same, as the
    /// window in front without being it.
    private static func moveAway(_ window: NSWindow) {
        guard let size = away else { return }
        let left = NSScreen.screens.map(\.frame.minX).min() ?? 0
        window.setFrame(NSRect(x: left - size.width - 200, y: 100, width: size.width, height: size.height),
                        display: true, animate: false)
        window.alphaValue = 1
        window.becomeMain()
        window.becomeKey()
    }

    /// A window that comes up later is never seen on the way there.
    static func arrived(_ window: NSWindow) {
        guard DemoMode.isActive, away != nil else { return }
        window.alphaValue = 0
        Task { @MainActor in
            await pause(0.4)
            moveAway(window)
        }
    }

    private static func waitForWindow() async {
        for _ in 0..<100 where window == nil { await pause(0.05) }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// One line in `<container>/steps.log`.
    private static func say(_ text: String) {
        guard let url = DemoMode.container?.appendingPathComponent("steps.log") else { return }
        let line = Data((text + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }

    private static func step(_ line: String) async {
        let words = line.split(separator: " ").map(String.init)
        let numbers = words.dropFirst().compactMap(Double.init)
        let rest = line.split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
        switch words[0] {
        case "wait": await pause(numbers.first ?? 0.5)
        case "away":
            guard let window else { return }
            away = numbers.count == 2 ? NSSize(width: numbers[0], height: numbers[1]) : window.frame.size
            moveAway(window)
            await pause(0.2)
        case "click", "rclick":
            guard numbers.count >= 2 else { return }
            let right = words[0] == "rclick"
            let count = numbers.count > 2 ? Int(numbers[2]) : 1
            for click in 1...max(1, count) {
                mouse(right ? .rightMouseDown : .leftMouseDown, numbers[0], numbers[1], clicks: click)
                mouse(right ? .rightMouseUp : .leftMouseUp, numbers[0], numbers[1], clicks: click)
            }
            await pause(0.35)
        case "drag":
            guard numbers.count >= 4 else { return }
            mouse(.leftMouseDown, numbers[0], numbers[1])
            for part in stride(from: 0.2, through: 1, by: 0.2) {
                await pause(0.05)
                mouse(.leftMouseDragged, numbers[0] + (numbers[2] - numbers[0]) * part, numbers[1] + (numbers[3] - numbers[1]) * part)
            }
            await pause(0.05)
            mouse(.leftMouseUp, numbers[2], numbers[3])
            await pause(0.35)
        case "hover":
            guard numbers.count >= 2 else { return }
            hover(numbers[0], numbers[1])
            await pause(0.3)
        case "paste":
            copyToPasteboard(rest.replacingOccurrences(of: "\\n", with: "\n"))
            window?.firstResponder?.tryToPerform(#selector(NSText.paste(_:)), with: nil)
            await pause(0.3)
        case "scroll":
            guard let window, let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                               wheel1: Int32(-(numbers.first ?? 0)), wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: cg) else { return }
            let page = scrollView(in: window.contentView)
            let top = page?.contentView.bounds.minY
            page?.scrollWheel(with: event)
            await pause(0.4)
            // Neither a form in another window nor any page while the display
            // sleeps listens to the wheel here.
            if let page, page.contentView.bounds.minY == top {
                var wanted = page.contentView.bounds
                wanted.origin.y += numbers.first ?? 0
                page.contentView.scroll(to: page.contentView.constrainBoundsRect(wanted).origin)
                page.reflectScrolledClipView(page.contentView)
                NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: page)
                await pause(0.2)
            }
        case "type":
            for character in rest.replacingOccurrences(of: "\\n", with: "\r") {
                key(String(character))
                await pause(0.012)
            }
            await pause(0.2)
        case "key":
            for name in words.dropFirst() {
                press(name)
                await pause(0.08)
            }
            await pause(0.2)
        case "print":
            say(describe(rest))
        case "shot":
            guard let window, let url = DemoMode.container?.appendingPathComponent("shot-wanted") else { return }
            NSApp.windows.forEach { $0.displayIfNeeded() }
            await pause(0.15)
            if let folder = ProcessInfo.processInfo.environment["SEAL_DEMO_DRAW"] {
                guard let picture = drawing(of: window) else { return }
                let look = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
                try? picture.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(rest)-\(look).png"))
                return
            }
            try? "\(window.windowNumber) \(rest)".write(to: url, atomically: true, encoding: .utf8)
            for _ in 0..<200 where FileManager.default.fileExists(atPath: url.path) { await pause(0.05) }
        // The window closed, and Seal opened again: from its own menus and
        // prompts, or by a click on its icon in the Dock.
        case "close":
            window?.performClose(nil)
            await pause(0.6)
        case "open":
            LibraryWindow.show(recording: rest == "recording")
            await pause(1)
        case "dock":
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                               targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
                                               transactionID: AETransactionID(kAnyTransactionID))
            _ = try? event.sendEvent(options: .noReply, timeout: 2)
            await pause(1)
        case "use":
            chosen = nil
            let all = NSApp.windows.filter(\.isVisible)
            if rest == "sheet" { chosen = window?.attachedSheet } else {
                chosen = all.first { "\($0.title) \($0.identifier?.rawValue ?? "") \($0.className)".contains(rest) }
            }
            if chosen == nil, rest != "main" { say("no window \(rest)") }
        case "prompt":
            prompt?(rest)
            await pause(0.5)
        case "menu":
            if let item = item(rest, in: NSApp.mainMenu), let menu = item.menu {
                menu.performActionForItem(at: menu.index(of: item))
            } else { say("no menu item \(rest)") }
            await pause(0.8)
        case "windows":
            say(NSApp.windows.filter { $0.level != .statusBar && !$0.className.contains("StatusBar") }.map { "\($0.windowNumber) \(type(of: $0)) \"\($0.title)\" \($0.identifier?.rawValue ?? "-") \($0.frame) visible=\($0.isVisible) key=\($0.isKeyWindow)" }
                .joined(separator: "\n"))
        case "read": await read(rest, numbers)
        case "pick":
            if let item = found[rest], let action = item.action { NSApp.sendAction(action, to: item.target, from: item) } else { say("no item \(rest)") }
            await pause(0.4)
        default: say("? \(line)")
        }
        say("· \(line)")
    }

    // MARK: Events

    private static var number = 0

    private static func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double, clicks: Int = 1) {
        guard let window else { return }
        number += 1
        guard let event = NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: number, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// The pointer over a place. AppKit works out where it is from the real
    /// one, so the views that follow it are told themselves.
    private static func hover(_ x: Double, _ y: Double) {
        guard let window, let root = window.contentView?.superview else { return }
        let place = NSPoint(x: x, y: window.frame.height - y)
        let now = ProcessInfo.processInfo.systemUptime
        guard let moved = NSEvent.mouseEvent(
            with: .mouseMoved, location: place, modifierFlags: [], timestamp: now,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0),
              let entered = NSEvent.enterExitEvent(
                with: .mouseEntered, location: place, modifierFlags: [], timestamp: now, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { return }
        var view = root.hitTest(place)
        while let under = view {
            for area in under.trackingAreas where area.options.contains(.mouseMoved) {
                (area.owner as? NSResponder)?.mouseEntered(with: entered)
                (area.owner as? NSResponder)?.mouseMoved(with: moved)
            }
            view = under.superview
        }
    }

    /// What the Edit menu would do. It asks the window in front, and this one
    /// isn't.
    private static let commands: [String: Selector] = [
        "a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)),
        "v": #selector(NSText.paste(_:)),
    ]

    private static let codes: [String: (UInt16, String)] = [
        "return": (36, "\r"), "tab": (48, "\t"), "delete": (51, "\u{7F}"), "escape": (53, "\u{1B}"),
        "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
        "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"),
        "space": (49, " "),
    ]

    /// "return", "cmd+a", "shift+tab".
    private static func press(_ name: String) {
        var parts = name.split(separator: "+").map(String.init)
        guard let last = parts.popLast() else { return }
        var flags: NSEvent.ModifierFlags = []
        if parts.contains("cmd") { flags.insert(.command) }
        if parts.contains("shift") { flags.insert(.shift) }
        if parts.contains("alt") { flags.insert(.option) }
        if parts.contains("ctrl") { flags.insert(.control) }
        if flags == .command, let command = commands[last] {
            window?.firstResponder?.tryToPerform(command, with: nil)
            return
        }
        if flags.contains(.command), last == "z" {
            let undo = window?.firstResponder?.undoManager
            flags.contains(.shift) ? undo?.redo() : undo?.undo()
            return
        }
        if let (code, text) = codes[last] { key(last == "tab" && flags.contains(.shift) ? "\u{19}" : text, code: code, flags: flags) } else { key(last, flags: flags) }
    }

    private static func key(_ text: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) {
        guard let window else { return }
        let code = text == "\r" ? 36 : code
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code) else { continue }
            if type == .keyDown, flags.contains(.command) {
                if window.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true { continue }
            }
            window.sendEvent(event)
        }
    }

    /// The window drawn by itself, for when the screens are off and nothing
    /// can be photographed. All of it comes out but the glass.
    private static func drawing(of window: NSWindow) -> NSBitmapImageRep? {
        guard let content = window.contentView, let frame = content.superview, let whole = drawn(frame, in: frame.bounds)
        else { return nil }
        guard chosen == nil, let page = scrollView(in: content)?.documentView,
              let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: whole.pixelsWide, pixelsHigh: whole.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return whole }
        out.size = frame.bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: out) else { return whole }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor(Theme.background).setFill()
            frame.bounds.fill()
        }
        // The page and the bar on it are left out of the whole: a scroll view
        // on macOS 26 shows them through the blur at its edges.
        let bars = content.subviews.filter { "\(type(of: $0))" == "ContainerView" }
        for part in [page] + bars {
            guard let picture = drawn(part, in: part.visibleRect) else { continue }
            lay(picture, on: part.convert(part.visibleRect, to: nil))
        }
        lay(whole, on: frame.bounds)
        return out
    }

    /// Over what is already there. A picture drawn by itself replaces it.
    private static func lay(_ picture: NSBitmapImageRep, on rect: NSRect) {
        let image = NSImage(size: rect.size)
        image.addRepresentation(picture)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
    }

    private static func drawn(_ view: NSView, in rect: NSRect) -> NSBitmapImageRep? {
        guard let picture = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: picture)
        return picture
    }

    /// The biggest one that shows: a page, not a field on it.
    private static func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view, !view.isHidden else { return nil }
        let all = [view as? NSScrollView] + view.subviews.map { scrollView(in: $0) }
        return all.compactMap { $0 }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private static func item(_ title: String, in menu: NSMenu?) -> NSMenuItem? {
        menu?.items.lazy.compactMap { $0.title == title ? $0 : item(title, in: $0.submenu) }.first
    }

    /// The entries of the last menu that was read, by their titles.
    private static var found: [String: NSMenuItem] = [:]

    /// What a menu says, without opening it over somebody's work: the one a
    /// click at x y brings, or with "right" in front a right click. The run
    /// has to be started with the helper that holds menus back and posts
    /// them here instead.
    private static func read(_ name: String, _ place: [Double]) async {
        guard place.count == 2 else { return }
        final class Held: @unchecked Sendable { var menu: NSMenu? }
        let held = Held()
        let hold = NotificationCenter.default.addObserver(forName: .init("SealDemoMenu"), object: nil, queue: nil) { note in
            held.menu = note.object as? NSMenu
        }
        let right = name.hasPrefix("right")
        mouse(right ? .rightMouseDown : .leftMouseDown, place[0], place[1])
        // An open menu would have taken the end of a right click.
        if !right { mouse(.leftMouseUp, place[0], place[1]) }
        await pause(0.5)
        NotificationCenter.default.removeObserver(hold)
        guard let menu = held.menu else { return say("no menu \(name)") }
        found = [:]
        func lines(_ menu: NSMenu, _ depth: Int) -> [String] {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.delegate?.menuWillOpen?(menu)
            menu.update()
            defer { menu.delegate?.menuDidClose?(menu) }
            return menu.items.flatMap { item -> [String] in
                let indent = String(repeating: "    ", count: depth)
                if item.isSeparatorItem { return ["\(indent)---"] }
                found[item.title] = item
                let mark = item.state == .on ? "[x] " : ""
                let line = "\(indent)\(mark)\(item.title)\(item.image == nil ? "" : " *")\(item.isEnabled ? "" : " (off)")\(item.keyEquivalent.isEmpty ? "" : " key \(item.keyEquivalent)")"
                return [line] + (item.submenu.map { lines($0, depth + 1) } ?? [])
            }
        }
        say("menu \(name):\n" + lines(menu, 0).joined(separator: "\n"))
    }

    private static func describe(_ what: String) -> String {
        switch what {
        case "focus": return "focus: \(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none") key=\(window?.isKeyWindow ?? false)"
        case "editor":
            guard let editor = window?.firstResponder as? NSTextView else { return "editor: none" }
            return "editor: \"\(editor.string)\" cursor=\(editor.selectedRange().location)+\(editor.selectedRange().length)"
        case "tracking":
            func dump(_ view: NSView, _ depth: Int) -> String {
                view.trackingAreas.map { "\(depth) \(type(of: view)) \($0.rect) \(String($0.options.rawValue, radix: 2)) \($0.owner.map { String(describing: type(of: $0)) } ?? "-")\n" }.joined()
                    + view.subviews.map { dump($0, depth + 1) }.joined()
            }
            return (window?.contentView?.superview).map { dump($0, 0) } ?? ""
        case "frame": return window.map { "frame: \($0.frame) least \($0.contentMinSize)" } ?? ""
        case "scroll":
            let page = scrollView(in: window?.contentView)
            return "scroll: \(page?.contentView.bounds ?? .zero) of \(page?.documentView?.frame.height ?? 0)"
        // The run's own clipboard: `NSPasteboard.seal` is never the Mac's here.
        case "copied": return "copied: \(NSPasteboard.seal.string(forType: .string) ?? "nothing")"
        case "views":
            func dump(_ view: NSView, _ depth: Int) -> String {
                String(repeating: " ", count: depth) + "\(type(of: view)) \(view.frame) \(view.toolTip ?? "")\n"
                    + view.subviews.map { dump($0, depth + 1) }.joined()
            }
            return (window?.contentView?.superview).map { dump($0, 0) } ?? ""
        default: return "? \(what)"
        }
    }
}
#endif
