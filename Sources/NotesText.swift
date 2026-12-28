import SwiftUI
import AppKit

// The notes as one document, read and typed in the same place. What makes a
// line a heading or a dot in the saved text ("## ", "- ") is kept out of
// sight: the page shows the heading and the dot.

/// A line of the notes taken apart: its mark, and its words.
struct NotesLine: Equatable {
    enum Kind: Equatable { case plain, heading(Int), dot, number(Int) }

    let mark: String
    let words: String

    init(_ raw: String) {
        let indent = raw.prefix { $0 == " " || $0 == "\t" }
        let rest = raw.dropFirst(indent.count)
        func cut(_ length: Int) -> String { rest.dropFirst(length).trimmingCharacters(in: .whitespaces) }

        let hashes = rest.prefix { $0 == "#" }.count
        let digits = rest.prefix { $0.isASCII && $0.isNumber }.count
        if (1...6).contains(hashes), rest.count == hashes || rest.dropFirst(hashes).first == " " {
            mark = String(repeating: "#", count: hashes) + " "
            words = cut(hashes)
        } else if let dot = rest.first, "-*•".contains(dot), rest.count == 1 || rest.dropFirst().first == " " {
            mark = "\(indent)\(dot) "
            words = cut(1)
        } else if (1...3).contains(digits), let stop = rest.dropFirst(digits).first, ".)".contains(stop),
                  rest.dropFirst(digits + 1).first == " " {
            mark = "\(indent)\(rest.prefix(digits + 1)) "
            words = cut(digits + 1)
        } else {
            mark = ""
            words = raw.trimmingCharacters(in: .whitespaces)
        }
    }

    var kind: Kind { Self.kind(of: mark) }

    static func kind(of mark: String) -> Kind {
        let mark = mark.trimmingCharacters(in: .whitespaces)
        guard let first = mark.first else { return .plain }
        if first == "#" { return .heading(mark.count) }
        return Int(mark.dropLast()).map { .number($0) } ?? .dot
    }

    /// How far in: two spaces, or a tab, to a level.
    static func depth(of mark: String) -> Int {
        guard kind(of: mark).isListed else { return 0 }
        return mark.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
    }

    /// The words as they read, without the asterisks around the bold ones.
    static func plain(_ words: String) -> String { String(InlineMarkdown.styled(words).characters) }
}

extension NotesLine.Kind {
    var isHeading: Bool { if case .heading = self { true } else { false } }
    var isListed: Bool { self != .plain && !isHeading }
}

/// The notes on the page. Click anywhere in them and type.
struct NotesText: NSViewRepresentable {
    let notes: String
    /// The model's own version, which tells its lines from yours.
    var generated: String? = nil
    var fallback = NotesProvenance.Source.ai
    /// Called a moment after you stop typing. Without it the notes can only
    /// be read, as while they are being written.
    var save: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NotesTextView {
        let view = NotesTextView.make()
        context.coordinator.wire(view)
        return view
    }

    func updateNSView(_ view: NotesTextView, context: Context) {
        view.isEditable = save != nil
        context.coordinator.save = save
        context.coordinator.show(notes, generated: generated, fallback: fallback)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NotesTextView, context: Context) -> CGSize? {
        let width = min(max(proposal.width ?? Theme.docMeasure, 60), 4000)
        return CGSize(width: width, height: nsView.height(for: width))
    }

    static func dismantleNSView(_ view: NotesTextView, coordinator: Coordinator) { coordinator.flush() }

    @MainActor
    final class Coordinator {
        var save: ((String) -> Void)?
        private weak var view: NotesTextView?
        /// The text as last shown or saved. Anything else coming in is a
        /// change from outside, such as a rewrite.
        private var known: String?
        private var generated: String?
        private var pending: Task<Void, Never>?
        private var quitting: NSObjectProtocol?

        func wire(_ view: NotesTextView) {
            self.view = view
            view.changed = { [weak self] in self?.changed() }
            view.ended = { [weak self] in self?.flush() }
            quitting = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.flush() }
                }
        }

        deinit {
            if let quitting { NotificationCenter.default.removeObserver(quitting) }
        }

        func show(_ notes: String, generated: String?, fallback: NotesProvenance.Source) {
            guard let view else { return }
            if notes != known {
                pending?.cancel()
                pending = nil
                known = notes
                view.load(notes, generated: generated, fallback: fallback)
                view.invalidateIntrinsicContentSize()
            } else if generated != self.generated {
                view.attribute(to: generated, fallback: fallback)
            }
            self.generated = generated
        }

        private func changed() {
            view?.invalidateIntrinsicContentSize()
            pending?.cancel()
            pending = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !Task.isCancelled { self?.flush() }
            }
        }

        func flush() {
            guard pending != nil, let view else { return }
            pending?.cancel()
            pending = nil
            let text = view.markdown
            guard text != known else { return }
            known = text
            save?(text)
        }
    }
}

/// The text view under `NotesText`. Each paragraph carries its mark as an
/// attribute; the dot or the number is drawn beside it, so the cursor can't
/// get into it and a copy of the words doesn't pick it up by accident.
final class NotesTextView: NSTextView {
    var changed: () -> Void = {}
    var ended: () -> Void = {}

    private static let mark = NSAttributedString.Key("SealNoteMark")
    /// The line exactly as it was saved, for as long as nobody touches it.
    private static let original = NSAttributedString.Key("SealNoteOriginal")
    /// Bold, italic, code: 1, 2, 4.
    private static let emphasis = NSAttributedString.Key("SealNoteEmphasis")
    /// Whether an empty line came before it.
    private static let apart = NSAttributedString.Key("SealNoteApart")

    private var storage: NSTextStorage?
    private let undo = UndoManager()
    private var seals: Set<String> = []
    /// Who wrote the lines when there is no model's version to compare with.
    private var assumed: NotesProvenance.Source?
    /// The heading the notes open with ("Summary"). The page doesn't show it:
    /// what stands first under the title is the summary.
    private var opening: String?
    private var touched = NSRange()
    private var converting = false
    private var measured: (width: CGFloat, height: CGFloat)?

    static func make() -> NotesTextView {
        // TextKit 1: its layout manager answers how tall the text is, and
        // where a line's first word stands.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: Theme.docMeasure, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)

        let view = NotesTextView(frame: .zero, textContainer: container)
        view.storage = storage
        view.isRichText = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.focusRingType = .none
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.insertionPointColor = NSColor(Theme.accent)
        view.setAccessibilityLabel("Notes")
        return view
    }

    override var undoManager: UndoManager? { undo }

    // MARK: Showing

    func load(_ notes: String, generated: String?, fallback: NotesProvenance.Source) {
        claim(generated, fallback)
        undo.removeAllActions()
        opening = nil
        let text = NSMutableAttributedString()
        var apart = false
        for raw in notes.components(separatedBy: "\n") {
            let line = NotesLine(raw)
            guard !line.words.isEmpty else {
                if line.mark.isEmpty { apart = true }
                continue
            }
            if text.length == 0, opening == nil, line.kind.isHeading, source(of: raw) == .ai {
                opening = raw
                continue
            }
            text.append(Self.words(of: line, raw: raw, apart: apart))
            apart = false
        }
        if text.length > 0 { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
        textStorage?.setAttributedString(text)
        restyle()
    }

    /// The notes stayed as they are, and only whose they are has changed.
    func attribute(to generated: String?, fallback: NotesProvenance.Source) {
        claim(generated, fallback)
        restyle()
    }

    private func claim(_ generated: String?, _ fallback: NotesProvenance.Source) {
        assumed = generated == nil ? fallback : nil
        seals = Set((generated ?? "").components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    private func source(of raw: String) -> NotesProvenance.Source {
        assumed ?? (seals.contains(raw.trimmingCharacters(in: .whitespaces)) ? .ai : .human)
    }

    private static func words(of line: NotesLine, raw: String, apart: Bool) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let styled = InlineMarkdown.styled(line.words)
        for run in styled.runs {
            let intent = run.inlinePresentationIntent ?? []
            let bits = (intent.contains(.stronglyEmphasized) ? 1 : 0) | (intent.contains(.emphasized) ? 2 : 0)
                | (intent.contains(.code) ? 4 : 0)
            text.append(NSAttributedString(string: String(styled[run.range].characters), attributes: [emphasis: bits]))
        }
        text.append(NSAttributedString(string: "\n", attributes: [emphasis: 0]))
        text.addAttributes([mark: line.mark, original: raw, Self.apart: apart],
                           range: NSRange(location: 0, length: text.length))
        return text
    }

    // MARK: Saving

    /// The notes as they are saved.
    var markdown: String {
        var out: [String] = []
        var before = NotesLine.Kind.plain
        for range in paragraphs() {
            let kind = NotesLine.kind(of: mark(in: range))
            let raw = raw(range)
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let apart = range.length > 0 && textStorage?.attribute(Self.apart, at: range.location, effectiveRange: nil) as? Bool == true
            if !out.isEmpty, kind.isHeading || apart || (kind == .plain && before.isListed) { out.append("") }
            out.append(raw)
            before = kind
        }
        guard !out.isEmpty else { return "" }
        return ([opening].compactMap { $0 } + out).joined(separator: "\n")
    }

    /// A line as it is saved: exactly as it came, unless it was changed.
    private func raw(_ range: NSRange) -> String {
        let words = contents(range), mark = mark(in: range)
        if range.length > 0,
           let original = textStorage?.attribute(Self.original, at: range.location, effectiveRange: nil) as? String {
            let line = NotesLine(original)
            if line.mark == mark, NotesLine.plain(line.words) == words { return original }
        }
        return mark + emphasized(range)
    }

    private func emphasized(_ range: NSRange) -> String {
        guard range.length > 0, let textStorage else { return "" }
        var out = ""
        textStorage.enumerateAttribute(Self.emphasis, in: range) { value, run, _ in
            let text = contents(run), bits = value as? Int ?? 0
            let core = text.trimmingCharacters(in: .whitespaces)
            guard bits != 0, !core.isEmpty else { out += text; return }
            let open = (bits & 1 != 0 ? "**" : "") + (bits & 2 != 0 ? "*" : "") + (bits & 4 != 0 ? "`" : "")
            out += text.prefix { $0 == " " } + open + core + open.reversed()
            out += String(text.reversed().prefix { $0 == " " })
        }
        return out
    }

    // MARK: Paragraphs

    private func paragraphs() -> [NSRange] {
        let text = string as NSString
        var ranges: [NSRange] = [], start = 0
        while start < text.length {
            let range = text.paragraphRange(for: NSRange(location: start, length: 0))
            ranges.append(range)
            start = NSMaxRange(range)
        }
        // The empty line after a last Return, or an empty page.
        if text.length == 0 || text.hasSuffix("\n") { ranges.append(NSRange(location: text.length, length: 0)) }
        return ranges
    }

    private func paragraph(at location: Int) -> NSRange {
        (string as NSString).paragraphRange(for: NSRange(location: min(location, (string as NSString).length), length: 0))
    }

    private func contents(_ range: NSRange) -> String {
        (string as NSString).substring(with: range).trimmingCharacters(in: .newlines)
            .replacingOccurrences(of: "\u{2028}", with: " ")
    }

    private func mark(in range: NSRange) -> String {
        guard range.length > 0 else { return typingAttributes[Self.mark] as? String ?? "" }
        return textStorage?.attribute(Self.mark, at: range.location, effectiveRange: nil) as? String ?? ""
    }

    private func setMark(_ new: String, at location: Int) {
        let range = paragraph(at: location), old = mark(in: range)
        guard new != old else { return }
        undo.registerUndo(withTarget: self) { view in
            view.setMark(old, at: location)
            view.settle()
        }
        if range.length > 0 { textStorage?.addAttribute(Self.mark, value: new, range: range) }
        let caret = selectedRange().location
        if caret >= range.location, caret <= NSMaxRange(range) { typingAttributes[Self.mark] = new }
    }

    // MARK: Looks

    private static func font(_ kind: NotesLine.Kind, emphasis: Int) -> NSFont {
        let weight: NSFont.Weight = switch kind {
        case .heading(let level): level > 2 ? .medium : .semibold
        default: emphasis & 1 != 0 ? .semibold : .regular
        }
        if emphasis & 4 != 0 { return .monospacedSystemFont(ofSize: 13.5, weight: weight) }
        let font = NSFont.systemFont(ofSize: 15, weight: weight)
        return emphasis & 2 != 0 ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
    }

    /// The air above a line: a section's worth over a heading, a line's worth
    /// over anything else. TextKit puts the space between lines under the last
    /// one too, so that much is already there. And it sets this font a point
    /// tighter than the `Text` on the rest of the page.
    private static func style(_ mark: String, first: Bool) -> NSParagraphStyle {
        let kind = NotesLine.kind(of: mark)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Theme.docLineSpacing + 1
        style.paragraphSpacingBefore = first ? 0 : (kind.isHeading ? 26 : 9) - Theme.docLineSpacing
        let lead = kind.isListed ? BulletDot.width + CGFloat(NotesLine.depth(of: mark)) * 18 : 0
        style.firstLineHeadIndent = lead
        style.headIndent = lead
        return style
    }

    private func restyle() {
        guard let textStorage else { return }
        measured = nil
        textStorage.beginEditing()
        for (index, range) in paragraphs().enumerated() where range.length > 0 {
            let mark = mark(in: range), kind = NotesLine.kind(of: mark)
            // Two lines joined by a Delete are one line, and the first one's.
            textStorage.addAttribute(Self.mark, value: mark, range: range)
            let ink = kind.isHeading || source(of: raw(range)) == .human ? NSColor.labelColor : NSColor(Theme.inkAI)
            textStorage.addAttributes([.foregroundColor: ink, .paragraphStyle: Self.style(mark, first: index == 0)], range: range)
            textStorage.enumerateAttribute(Self.emphasis, in: range) { value, run, _ in
                textStorage.addAttribute(.font, value: Self.font(kind, emphasis: value as? Int ?? 0), range: run)
            }
        }
        textStorage.endEditing()
        let mark = typingAttributes[Self.mark] as? String ?? "", kind = NotesLine.kind(of: mark)
        typingAttributes[.font] = Self.font(kind, emphasis: typingAttributes[Self.emphasis] as? Int ?? 0)
        typingAttributes[.foregroundColor] = NSColor.labelColor
        typingAttributes[.paragraphStyle] = Self.style(mark, first: (string as NSString).length == 0)
        needsDisplay = true
    }

    /// The dots and the numbers.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, textContainer != nil else { return }
        let origin = textContainerOrigin
        for range in paragraphs() {
            let mark = mark(in: range), kind = NotesLine.kind(of: mark)
            let label: String
            switch kind {
            case .dot: label = "•"
            case .number: label = mark.trimmingCharacters(in: .whitespaces)
            default: continue
            }
            let baseline: CGFloat
            if range.length > 0 {
                let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
                baseline = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                    + layoutManager.location(forGlyphAt: glyph).y
            } else {
                baseline = layoutManager.extraLineFragmentRect.minY + Self.style(mark, first: range.location == 0).paragraphSpacingBefore
                    + Self.font(kind, emphasis: 0).ascender
            }
            let font = Self.font(.plain, emphasis: 0)
            let left = CGFloat(NotesLine.depth(of: mark)) * 18 + (kind == .dot ? 5 : 0)
            (label as NSString).draw(at: NSPoint(x: origin.x + left, y: origin.y + baseline - font.ascender),
                                     withAttributes: [.font: font, .foregroundColor: NSColor(Theme.inkAI).withAlphaComponent(kind == .dot ? 0.7 : 1)])
        }
    }

    func height(for width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        guard let layoutManager, let textContainer else { return 0 }
        let shown = textContainer.size
        textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer).union(layoutManager.extraLineFragmentRect)
        // SwiftUI also asks how it would look at widths it never gives.
        if shown.width != width, bounds.width > 0 { textContainer.size = shown }
        let height = max(ceil(used.maxY), layoutManager.defaultLineHeight(for: Self.font(.plain, emphasis: 0)))
        measured = (width, height)
        return height
    }

    // MARK: Typing

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        if !converting {
            touched = NSRange(location: affectedCharRange.location, length: (replacementString as NSString?)?.length ?? 0)
        }
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        guard !converting, !hasMarkedText() else { return }
        takeTypedMarks()
        settle()
    }

    private func settle() {
        restyle()
        changed()
        scrollRangeToVisible(selectedRange())
    }

    /// "- ", "1. " and "# " at the start of a line become what they mean, in
    /// what is typed and in what is pasted.
    private func takeTypedMarks() {
        let text = string as NSString
        let ranges = paragraphs().filter {
            $0.length > 0 && NSMaxRange($0) > touched.location && $0.location <= NSMaxRange(touched)
        }
        converting = true
        defer { converting = false }
        for range in ranges.reversed() {
            let words = text.substring(with: range)
            let line = NotesLine(words.trimmingCharacters(in: .newlines))
            guard !line.mark.isEmpty, words.hasPrefix(line.mark) else { continue }
            let typed = NSRange(location: range.location, length: (line.mark as NSString).length)
            guard super.shouldChangeText(in: typed, replacementString: "") else { continue }
            textStorage?.replaceCharacters(in: typed, with: "")
            super.didChangeText()
            setMark(line.mark, at: range.location)
        }
    }

    override func insertNewline(_ sender: Any?) {
        let caret = selectedRange(), range = paragraph(at: caret.location), mark = mark(in: range)
        // Return on an empty dot ends the list.
        if caret.length == 0, contents(range).isEmpty, !mark.isEmpty {
            setMark("", at: caret.location)
            return settle()
        }
        let atStart = caret.length == 0 && caret.location == range.location && !contents(range).isEmpty
        super.insertNewline(sender)
        let next = selectedRange().location
        switch NotesLine.kind(of: mark) {
        case .heading: setMark("", at: atStart ? caret.location : next)
        case .number(let number) where !atStart:
            setMark(mark.replacingOccurrences(of: String(number), with: String(number + 1)), at: next)
        default: break
        }
        // The line under it stands on its own only if it is a paragraph.
        let fresh = paragraph(at: next)
        let apart = NotesLine.kind(of: self.mark(in: fresh)) == .plain
        if fresh.length > 0 { textStorage?.addAttribute(Self.apart, value: apart, range: fresh) }
        typingAttributes[Self.apart] = apart
        typingAttributes[Self.original] = nil
        typingAttributes[Self.emphasis] = 0
        settle()
    }

    override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }

    /// Delete at the start of a dot makes it a plain line first.
    override func deleteBackward(_ sender: Any?) {
        let caret = selectedRange(), range = paragraph(at: caret.location)
        if caret.length == 0, caret.location == range.location, !mark(in: range).isEmpty {
            setMark("", at: caret.location)
            return settle()
        }
        super.deleteBackward(sender)
    }

    override func insertTab(_ sender: Any?) { shift(1) }
    override func insertBacktab(_ sender: Any?) { shift(-1) }

    private func shift(_ step: Int) {
        let caret = selectedRange().location, mark = mark(in: paragraph(at: caret))
        guard NotesLine.kind(of: mark).isListed else {
            _ = step > 0 ? window?.selectNextKeyView(self) : window?.selectPreviousKeyView(self)
            return
        }
        let depth = min(max(NotesLine.depth(of: mark) + step, 0), 4)
        setMark(String(repeating: "  ", count: depth) + mark.trimmingCharacters(in: .whitespaces) + " ", at: caret)
        settle()
    }

    override func cancelOperation(_ sender: Any?) { window?.makeFirstResponder(nil) }

    override func resignFirstResponder() -> Bool {
        // Before it goes: placed after, the cursor would show again.
        if selectedRange().length > 0 { setSelectedRange(NSRange(location: selectedRange().location, length: 0)) }
        let resigned = super.resignFirstResponder()
        if resigned { ended() }
        return resigned
    }

    // MARK: The pasteboard

    override func paste(_ sender: Any?) {
        guard let text = NSPasteboard.seal.string(forType: .string) else { return }
        insertText(text, replacementRange: selectedRange())
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        menu?.dropLayoutOrientation()
        return menu
    }

    /// More than one line is copied with its dots and numbers.
    override func copy(_ sender: Any?) {
        let selected = selectedRange()
        guard selected.length > 0 else { return }
        let whole = paragraphs().filter { NSIntersectionRange($0, selected).length > 0 }
        guard whole.count > 1 else {
            return copyToPasteboard((string as NSString).substring(with: selected).trimmingCharacters(in: .newlines))
        }
        copyToPasteboard(whole.map { range in
            let mark = mark(in: range)
            let words = contents(NSIntersectionRange(range, selected))
            return NotesLine.kind(of: mark).isListed && selected.location <= range.location ? mark + words : words
        }.joined(separator: "\n"))
    }

    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        copy(sender)
        insertText("", replacementRange: selectedRange())
    }
}
