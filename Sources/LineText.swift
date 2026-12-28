import SwiftUI
import AppKit

// One line typed right where it is read: a line of yours, a next step, the
// meeting's name. SwiftUI's own field selects everything in it when it is
// given the cursor in code, so the next key would replace what you had typed,
// and it can't say where in the words the cursor stands. Lines that follow
// each other as one text need both.

/// Where the cursor goes, among the lines of a page.
@MainActor
final class LineCursor: ObservableObject {
    enum Place: Equatable {
        case start, end, at(Int)
        /// As far across the screen as it was in the line it comes from: the
        /// one over this, or the one under it.
        case fromAbove(CGFloat), fromBelow(CGFloat)
    }

    private struct Line { weak var view: LineTextView? }
    private var lines: [UUID: Line] = [:]
    private var waiting: (line: UUID, place: Place)?

    /// Puts the cursor in a line. One that isn't on the page yet gets it as
    /// soon as it is.
    func go(to line: UUID, _ place: Place = .end) {
        waiting = nil
        if let view = lines[line]?.view, view.window != nil {
            view.takeCursor(place)
        } else {
            waiting = (line, place)
        }
    }

    func go(to landing: LineLanding) { go(to: landing.line, landing.place) }

    func isIn(_ line: UUID) -> Bool {
        guard let view = lines[line]?.view else { return false }
        return view.window?.firstResponder === view
    }

    /// Ends the typing.
    func leave() {
        waiting = nil
        let typed = lines.values.lazy.compactMap(\.view).first { $0.window?.firstResponder === $0 }
        typed?.window?.makeFirstResponder(nil)
    }

    fileprivate func arrived(_ view: LineTextView) {
        lines[view.line] = Line(view: view)
        guard let waiting, waiting.line == view.line else { return }
        self.waiting = nil
        view.takeCursor(waiting.place)
    }
}

/// What a line does with what is typed in it. The rest of the keys do what
/// they do in any text.
struct LineKeys {
    /// The words as they now are. Gives back the ones to show, which are
    /// fewer when a mark was typed in front of them.
    var typed: (String) -> String
    /// Return, with the words before the cursor and after it. Gives back the
    /// ones that stay in this line, or nil to leave it as it is.
    var enter: (_ before: String, _ after: String) -> String?
    /// Several lines pasted at once, between the words before and after the
    /// cursor. Gives back what stays, with the cursor before the words that
    /// were after it. Without this they become one line.
    var paste: ((_ before: String, _ lines: [String], _ after: String) -> String)? = nil
    /// Delete at the very start. Says whether it did anything.
    var join: () -> Bool = { false }
    /// An arrow that leaves the line: back (-1) or on (1). Says whether there
    /// was somewhere to go.
    var move: (_ step: Int, _ place: LineCursor.Place) -> Bool = { _, _ in false }
    var cancel: () -> Void = {}
    /// The cursor came, and went.
    var began: () -> Void = {}
    var left: () -> Void = {}
}

/// Something to do with a line, in the menu under the right button.
struct LineAction: Identifiable {
    let title: String
    var destroys = false
    let run: () -> Void
    var id: String { title }

    /// The same, for a menu that AppKit draws.
    var item: NSMenuItem {
        let runner = Runner(run: run)
        let item = NSMenuItem(title: title, action: #selector(Runner.go), keyEquivalent: "")
        item.target = runner
        item.representedObject = runner   // a menu item doesn't keep its target
        return item
    }

    private final class Runner: NSObject {
        let run: () -> Void
        init(run: @escaping () -> Void) { self.run = run }
        @objc func go() { run() }
    }
}

struct LineText: NSViewRepresentable {
    /// Half of the air between two lines. It belongs to the line, so a click
    /// between two of them lands in one.
    static let air: CGFloat = 4.5

    struct Look: Equatable {
        enum Ink { case yours, seals, quiet }

        var size: CGFloat = 15
        var weight = NSFont.Weight.regular
        /// Between two rows of the same line. TextKit sets this font a point
        /// tighter than the `Text` on the rest of the page, and puts the space
        /// under the last row as well.
        var spacing = Theme.docLineSpacing + 1
        /// How much of that is left out under the last one.
        var spare = Theme.docLineSpacing
        var ink = Ink.yours
        var struck = false

        static let title = Look(size: 26, weight: .semibold, spacing: 0, spare: 0)
    }

    let id: UUID
    let words: String
    let cursor: LineCursor
    let label: String
    var look = Look()
    var prompt = ""
    var actions: [LineAction] = []
    let keys: LineKeys

    func makeNSView(context: Context) -> LineTextView {
        let view = LineTextView.make()
        view.line = id
        view.cursor = cursor
        return view
    }

    func updateNSView(_ view: LineTextView, context: Context) {
        view.keys = keys
        view.actions = actions
        view.setAccessibilityLabel(label)
        view.setAccessibilityPlaceholderValue(prompt)
        view.show(words, prompt: prompt, look: look)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LineTextView, context: Context) -> CGSize? {
        let width = min(max(proposal.width ?? Theme.docMeasure, 60), 4000)
        return CGSize(width: width, height: nsView.height(for: width))
    }
}

extension LineText {
    /// Sets the line on the baseline of what stands beside it.
    func onBaseline() -> some View {
        let baseline = LineTextView.baseline(look)
        return alignmentGuide(.firstTextBaseline) { _ in baseline }
    }
}

final class LineTextView: NSTextView {
    fileprivate(set) var line = UUID()
    fileprivate weak var cursor: LineCursor?
    fileprivate var keys = LineKeys(typed: { $0 }, enter: { _, _ in nil })
    fileprivate var actions: [LineAction] = []

    private var look = LineText.Look()
    private var prompt = ""
    private var storage: NSTextStorage?
    private let undo = UndoManager()
    private var measured: (width: CGFloat, height: CGFloat)?

    fileprivate static func make() -> LineTextView {
        // TextKit 1, as in the notes: its layout manager knows which row the
        // cursor is on.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: Theme.docMeasure, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)

        let view = LineTextView(frame: .zero, textContainer: container)
        view.storage = storage
        view.isRichText = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.focusRingType = .none
        view.textContainerInset = NSSize(width: 0, height: LineText.air)
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.insertionPointColor = NSColor(Theme.accent)
        view.typingAttributes = attributes(view.look)
        return view
    }

    override var undoManager: UndoManager? { undo }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { cursor?.arrived(self) }
    }

    // MARK: Looks

    private static func font(_ look: LineText.Look) -> NSFont { .systemFont(ofSize: look.size, weight: look.weight) }

    private static func attributes(_ look: LineText.Look) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = look.spacing
        let ink: NSColor = switch look.ink {
        case .yours: .labelColor
        case .seals: NSColor(Theme.inkAI)
        case .quiet: .secondaryLabelColor
        }
        var attributes: [NSAttributedString.Key: Any] = [.font: font(look), .foregroundColor: ink, .paragraphStyle: style]
        if look.struck {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = NSColor.secondaryLabelColor
        }
        return attributes
    }

    fileprivate static func baseline(_ look: LineText.Look) -> CGFloat {
        LineText.air + NSLayoutManager().defaultBaselineOffset(for: font(look))
    }

    fileprivate func show(_ words: String, prompt: String, look: LineText.Look) {
        if prompt != self.prompt {
            self.prompt = prompt
            measured = nil
            needsDisplay = true
        }
        // What an input method is still composing is left alone.
        guard !hasMarkedText() else { return }
        if look != self.look {
            self.look = look
            restyle()
        }
        // The spaces around the words aren't kept with them, but one that was
        // just typed is on the way to the next word.
        if words.trimmingCharacters(in: .whitespaces) != string.trimmingCharacters(in: .whitespaces) {
            replace(with: words, cursorAt: selectedRange().location)
        }
    }

    private func restyle() {
        let attributes = Self.attributes(look)
        typingAttributes = attributes
        if let textStorage { textStorage.setAttributes(attributes, range: NSRange(location: 0, length: textStorage.length)) }
        measured = nil
        needsDisplay = true
    }

    /// Other words in place of what was typed. They can't be undone, and
    /// neither can what was typed before them: it isn't there any more.
    private func replace(with words: String, cursorAt offset: Int) {
        textStorage?.setAttributedString(NSAttributedString(string: words, attributes: Self.attributes(look)))
        typingAttributes = Self.attributes(look)
        undo.removeAllActions()
        setSelectedRange(NSRange(location: min(max(offset, 0), (words as NSString).length), length: 0))
        measured = nil
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func height(for width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        guard let layoutManager, let textContainer else { return 0 }
        let row = layoutManager.defaultLineHeight(for: Self.font(look)) + look.spacing
        var rows: CGFloat = row
        if string.isEmpty {
            if !prompt.isEmpty { rows = max(rows, promptSize(for: width).height) }
        } else {
            let shown = textContainer.size
            textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: textContainer)
            rows = max(rows, layoutManager.usedRect(for: textContainer).height)
            // SwiftUI also asks how it would look at widths it never gives.
            if shown.width != width, bounds.width > 0 { textContainer.size = shown }
        }
        let height = ceil(rows - look.spare) + LineText.air * 2
        measured = (width, height)
        return height
    }

    private var promptAttributes: [NSAttributedString.Key: Any] {
        Self.attributes(look).merging([.foregroundColor: NSColor.secondaryLabelColor]) { _, quiet in quiet }
    }

    private func promptSize(for width: CGFloat) -> NSSize {
        (prompt as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                          options: .usesLineFragmentOrigin, attributes: promptAttributes).size
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard string.isEmpty, !prompt.isEmpty else { return }
        (prompt as NSString).draw(with: NSRect(origin: textContainerOrigin, size: NSSize(width: bounds.width, height: bounds.height)),
                                  options: .usesLineFragmentOrigin, attributes: promptAttributes)
    }

    // MARK: The cursor

    fileprivate func takeCursor(_ place: LineCursor.Place) {
        guard let window else { return }
        if window.firstResponder !== self { window.makeFirstResponder(self) }
        setSelectedRange(NSRange(location: offset(of: place), length: 0))
        scrollRangeToVisible(selectedRange())
    }

    private func offset(of place: LineCursor.Place) -> Int {
        let length = (string as NSString).length
        switch place {
        case .start: return 0
        case .end: return length
        case .at(let offset): return min(offset, length)
        case .fromAbove(let x): return offset(across: x, row: row(at: 0))
        case .fromBelow(let x): return offset(across: x, row: row(at: length))
        }
    }

    private func offset(across x: CGFloat, row: NSRect) -> Int {
        guard let window, !string.isEmpty else { return 0 }
        let across = convert(window.convertPoint(fromScreen: NSPoint(x: x, y: 0)), from: nil).x
        return characterIndexForInsertion(at: NSPoint(x: across, y: textContainerOrigin.y + row.minY + row.height / 3))
    }

    /// The row of the line that a place in its words is on.
    private func row(at offset: Int) -> NSRect {
        let length = (string as NSString).length
        guard let layoutManager, length > 0 else { return .zero }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(max(offset, 0), length - 1))
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    /// How far across the screen the cursor is, to go up or down from.
    private var column: CGFloat { firstRect(forCharacterRange: NSRange(location: selectedRange().location, length: 0), actualRange: nil).minX }

    /// The row the cursor is on. Where a row ends and the next begins is one
    /// and the same place in the words.
    private var cursorRow: NSRect {
        let offset = selectedRange().location
        return row(at: selectionAffinity == .upstream ? offset - 1 : offset)
    }

    /// A click in the air over the words or under them is a click on them.
    /// By itself it would put the cursor at the start or at the end.
    override func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        let top = textContainerOrigin.y + 1, bottom = bounds.height - LineText.air - 1
        guard at.y < top || at.y > bottom else { return super.mouseDown(with: event) }
        let on = convert(NSPoint(x: at.x, y: min(max(at.y, top), bottom)), to: nil)
        super.mouseDown(with: NSEvent.mouseEvent(
            with: event.type, location: on, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
            windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
            clickCount: event.clickCount, pressure: event.pressure) ?? event)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        // Later: this can come in the middle of SwiftUI putting the page up.
        if became { DispatchQueue.main.async { [keys] in keys.began() } }
        return became
    }

    override func resignFirstResponder() -> Bool {
        // Before it goes: placed after, the cursor would show again.
        if selectedRange().length > 0 { setSelectedRange(NSRange(location: selectedRange().location, length: 0)) }
        let resigned = super.resignFirstResponder()
        if resigned { DispatchQueue.main.async { [weak self, keys] in (self?.keys ?? keys).left() } }
        return resigned
    }

    // MARK: Typing

    override func didChangeText() {
        super.didChangeText()
        guard !hasMarkedText() else { return needsDisplay = true }
        // Dictation and dropped text can bring line ends in with them. And a
        // line doesn't begin with a space, such as the one after a "[]".
        let typed = string.components(separatedBy: .newlines).joined(separator: " ")
        let shown = keys.typed(String(typed.drop { $0 == " " }))
        if shown == string {
            restyle()
            invalidateIntrinsicContentSize()
        } else {
            let gone = (typed as NSString).length - (shown as NSString).length
            replace(with: shown, cursorAt: selectedRange().location - gone)
        }
        scrollRangeToVisible(selectedRange())
    }

    /// The words on both sides of the cursor.
    private var sides: (before: String, after: String) {
        let words = string as NSString, selected = selectedRange()
        return (words.substring(to: selected.location), words.substring(from: NSMaxRange(selected)))
    }

    override func insertNewline(_ sender: Any?) {
        let (before, after) = sides
        let stays = keys.enter(before.trimmingCharacters(in: .whitespaces), after.trimmingCharacters(in: .whitespaces))
        if let stays { replace(with: stays, cursorAt: 0) }
    }

    override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }
    override func insertParagraphSeparator(_ sender: Any?) { insertNewline(sender) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertNewline(sender) }

    override func deleteBackward(_ sender: Any?) {
        if selectedRange() == NSRange(location: 0, length: 0), keys.join() { return }
        super.deleteBackward(sender)
    }

    override func moveUp(_ sender: Any?) {
        if cursorRow.minY <= row(at: 0).minY, keys.move(-1, .fromBelow(column)) { return }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        if cursorRow.minY >= row(at: (string as NSString).length).minY, keys.move(1, .fromAbove(column)) { return }
        super.moveDown(sender)
    }

    override func moveLeft(_ sender: Any?) {
        if selectedRange() == NSRange(location: 0, length: 0), keys.move(-1, .end) { return }
        super.moveLeft(sender)
    }

    override func moveRight(_ sender: Any?) {
        if selectedRange() == NSRange(location: (string as NSString).length, length: 0), keys.move(1, .start) { return }
        super.moveRight(sender)
    }

    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }

    override func cancelOperation(_ sender: Any?) {
        keys.cancel()
        window?.makeFirstResponder(nil)
    }

    // MARK: The pasteboard and the menu

    override func paste(_ sender: Any?) {
        guard let text = NSPasteboard.seal.string(forType: .string) else { return }
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if lines.count > 1, let paste = keys.paste {
            let (before, after) = sides
            let stays = paste(before, lines.map { $0.trimmingCharacters(in: .whitespaces) }, after)
            replace(with: stays, cursorAt: (stays as NSString).length - (after as NSString).length)
        } else {
            insertText(lines.joined(separator: " "), replacementRange: selectedRange())
        }
    }

    /// The words only: in another app the ink they have here means nothing.
    override func copy(_ sender: Any?) {
        let selected = selectedRange()
        if selected.length > 0 { copyToPasteboard((string as NSString).substring(with: selected)) }
    }

    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        copy(sender)
        insertText("", replacementRange: selectedRange())
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        menu.dropLayoutOrientation()
        guard !actions.isEmpty else { return menu }
        menu.insertItem(.separator(), at: 0)
        for action in actions.reversed() { menu.insertItem(action.item, at: 0) }
        return menu
    }
}

extension NSMenu {
    /// Notes aren't set sideways, so a text view needn't offer it.
    func dropLayoutOrientation() {
        items.removeAll { $0.submenu?.items.contains { $0.action == #selector(NSTextView.changeLayoutOrientation(_:)) } == true }
    }
}

extension View {
    /// Runs when this goes off the page, and when the app quits with it on.
    func onLeaving(perform action: @escaping () -> Void) -> some View {
        onDisappear(perform: action)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in action() }
    }
}
