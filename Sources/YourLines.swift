import SwiftUI

// What you type yourself: the meeting's name, and your own lines. Both are
// typed right where they are read.

/// A meeting's name at the top of its page.
struct TitleField: View {
    /// Empty while nobody and nothing has named the meeting.
    let title: String
    let save: (String) -> Void
    /// Where Return goes. Without it, it ends the typing.
    var next: (() -> Void)? = nil

    private static let id = UUID()
    @StateObject private var cursor = LineCursor()
    /// The name as it is being typed.
    @State private var typed: String?

    var body: some View {
        LineText(id: Self.id, words: typed ?? title, cursor: cursor, label: "Name", look: .title,
                 prompt: AudioMonitor.untitled,
                 keys: LineKeys(typed: { typed = $0; return $0 },
                                enter: { _, _ in
                                    finish()
                                    if let next { next() } else { cursor.leave() }
                                    return nil
                                },
                                move: { step, _ in
                                    guard step > 0, let next else { return false }
                                    next()
                                    return true
                                },
                                cancel: { typed = nil },
                                left: finish))
            .padding(.vertical, -LineText.air)
            .accessibilityAddTraits(.isHeader)
            .onLeaving(perform: finish)
    }

    private func finish() {
        guard let typed else { return }
        self.typed = nil
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != title { save(name) }
    }
}

/// Your own lines, in ink, in the order you typed them. Each remembers its
/// moment: the time shows with the pointer on the line, and a click on it
/// goes to what was being said. The keys work as they do in one text: Return
/// starts another line, Delete at the start of one joins it to the line
/// above, the arrows go from line to line, and an emptied line goes away.
struct YourLines: View {
    @Binding var blocks: [NoteBlock]
    let cursor: LineCursor
    /// Lines that are shown somewhere else on the page are left out.
    var shows: (NoteBlock) -> Bool = { _ in true }
    /// Takes the words of a line that was just given a circle, on a page that
    /// has its steps somewhere else.
    var becameStep: (String) -> Void = { _ in }
    /// Shows a moment of the conversation. Before a meeting there is none.
    var jump: ((Date) -> Void)? = nil
    var draft: Draft? = nil

    /// The line being typed under the others, on a page that is for typing.
    struct Draft {
        /// The cursor waits here when the page opens.
        static let id = UUID()

        let line: LiveDraft
        /// What the page is for, until there is something on it.
        let prompt: String
        /// Puts the line with the others.
        let enter: () -> Void
    }

    var body: some View {
        let shown = blocks.filter(shows)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { block in
                YourLine(block: block, cursor: cursor, jump: jump, change: { set(block.id, to: $0) },
                         remove: { remove(block.id) }, keys: keys(for: block.id))
            }
            if let draft {
                DraftLine(line: draft.line, prompt: shown.isEmpty ? draft.prompt : "", cursor: cursor, keep: draft.enter,
                          append: { append($0, before: blocks.endIndex) },
                          move: { step, place in move(from: Draft.id, by: step, to: place) })
                    .id(Draft.id)
            }
        }
        .padding(.vertical, -LineText.air)
    }

    private func keys(for id: UUID) -> LineKeys {
        LineKeys(typed: { type($0, in: id) },
                 enter: { before, after in enter(before, after, in: id) },
                 paste: { before, lines, after in paste(before, lines, after, in: id) },
                 join: { join(id) },
                 move: { step, place in move(from: id, by: step, to: place) },
                 left: { leave(id) })
    }

    private func index(_ id: UUID) -> Int? { blocks.firstIndex { $0.id == id } }

    private func set(_ id: UUID, to text: String) {
        if let index = index(id) { blocks[index].text = text }
    }

    private func remove(_ id: UUID) { blocks.removeAll { $0.id == id } }

    private func type(_ words: String, in id: UUID) -> String {
        guard let index = index(id) else { return words }
        let (text, shown) = NoteMark.typed(words, on: blocks[index].text)
        if !shows(NoteBlock(text: text, at: blocks[index].at)) {
            remove(id)
            becameStep(shown)
            return shown
        }
        blocks[index].text = text
        return shown
    }

    /// Return. What stood after the cursor goes to a line of its own, with
    /// the same mark and the same moment.
    private func enter(_ before: String, _ after: String, in id: UUID) -> String? {
        guard let index = index(id) else { return nil }
        let mark = NoteMark.parse(blocks[index].text)
        if before.isEmpty, after.isEmpty, !mark.isStar {
            // On an empty line it ends the list, and then the typing.
            if case .plain = mark {
                if !move(from: id, by: 1, to: .start) { cursor.leave() }
            } else {
                blocks[index].text = ""
            }
            return nil
        }
        // At the start of a line the new one opens over it.
        let isOver = before.isEmpty && !after.isEmpty
        let line = NoteBlock(text: mark.next(isOver ? "" : after), at: blocks[index].at)
        if !isOver { blocks[index].text = mark.marking(before) }
        blocks.insert(line, at: isOver ? index : index + 1)
        cursor.go(to: line.id, .start)
        return isOver ? nil : before
    }

    private func paste(_ before: String, _ lines: [String], _ after: String, in id: UUID) -> String {
        guard let index = index(id), let first = lines.first, let last = lines.last else { return before + after }
        let mark = NoteMark.parse(blocks[index].text)
        let (text, shown) = NoteMark.typed(before + NoteMark.pasted(first), on: blocks[index].text)
        var more = lines.dropFirst().map { NoteBlock(text: mark.following($0), at: blocks[index].at) }
        blocks[index].text = text
        if let end = more.indices.last {
            more[end].text += after
            cursor.go(to: more[end].id, .at(NoteMark.parse(mark.following(last)).words.utf16.count))
        }
        blocks.insert(contentsOf: more, at: index + 1)
        return shown
    }

    /// Delete at the very start. The line's mark goes first, then the line
    /// itself becomes the end of the one above.
    private func join(_ id: UUID) -> Bool {
        guard let index = index(id) else { return false }
        let mark = NoteMark.parse(blocks[index].text)
        guard case .plain(let words) = mark else {
            blocks[index].text = mark.words
            return true
        }
        guard append(words, before: index) else { return false }
        remove(id)
        return true
    }

    /// Puts words at the end of the last line shown before a place, and the
    /// cursor where they begin.
    private func append(_ words: String, before place: Int) -> Bool {
        guard let above = blocks[..<place].lastIndex(where: shows) else { return false }
        let mark = NoteMark.parse(blocks[above].text)
        cursor.go(to: blocks[above].id, .at(mark.words.utf16.count))
        if !words.isEmpty { blocks[above].text = mark.marking(mark.words + words) }
        return true
    }

    private func move(from id: UUID, by step: Int, to place: LineCursor.Place) -> Bool {
        let lines = blocks.filter(shows).map(\.id) + (draft == nil ? [] : [Draft.id])
        guard let here = lines.firstIndex(of: id), lines.indices.contains(here + step) else { return false }
        cursor.go(to: lines[here + step], place)
        return true
    }

    /// A star says something without words. An empty line doesn't.
    private func leave(_ id: UUID) {
        guard !cursor.isIn(id), let index = index(id) else { return }
        let mark = NoteMark.parse(blocks[index].text)
        if mark.words.trimmingCharacters(in: .whitespaces).isEmpty, !mark.isStar { remove(id) }
    }
}

private struct YourLine: View {
    let block: NoteBlock
    let cursor: LineCursor
    let jump: ((Date) -> Void)?
    let change: (String) -> Void
    let remove: () -> Void
    let keys: LineKeys

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            MarkedLine(id: block.id, text: block.text, label: "Your note",
                       prompt: NoteMark.parse(block.text).isStar ? "Starred. Say why, if you like." : "",
                       cursor: cursor, actions: actions, change: change, keys: keys)
            if let jump {
                MomentButton(date: block.at, shown: hovering) { jump(block.at) }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            ForEach(actions) { action in
                Button(action.title, role: action.destroys ? .destructive : nil, action: action.run)
            }
        }
    }

    private var actions: [LineAction] {
        let show = jump.map { jump in LineAction(title: "Show what was said then") { jump(block.at) } }
        return [show, LineAction(title: "Delete this line", destroys: true, run: remove)].compactMap { $0 }
    }
}

/// The line being typed: Return puts it with the others, and the cursor
/// stays for the next.
private struct DraftLine: View {
    @ObservedObject var line: LiveDraft
    let prompt: String
    let cursor: LineCursor
    /// Puts it with the others.
    let keep: () -> Void
    /// Adds words to the line above. Says whether there is one.
    let append: (String) -> Bool
    let move: (Int, LineCursor.Place) -> Bool

    var body: some View {
        MarkedLine(id: YourLines.Draft.id, text: line.text, label: "Your notes", prompt: line.text.isEmpty ? prompt : "",
                   cursor: cursor, change: { line.text = $0 },
                   keys: LineKeys(typed: type, enter: enter, paste: paste, join: join, move: move))
            .onAppear { cursor.go(to: YourLines.Draft.id) }
    }

    private func type(_ words: String) -> String {
        let (text, shown) = NoteMark.typed(words, on: line.text)
        line.text = text
        return shown
    }

    /// A list goes on until Return on an empty line.
    private func enter(_ before: String, _ after: String) -> String? {
        let mark = NoteMark.parse(line.text)
        let isEmpty = before.isEmpty && !mark.isStar
        if isEmpty, !after.isEmpty { return nil }
        if !isEmpty {
            line.text = mark.marking(before)
            keep()
        }
        line.text = isEmpty ? "" : mark.next(after)
        return after
    }

    private func paste(_ before: String, _ lines: [String], _ after: String) -> String {
        let mark = NoteMark.parse(line.text)
        line.text = NoteMark.typed(before + NoteMark.pasted(lines.first ?? ""), on: line.text).text
        for words in lines.dropFirst() {
            keep()
            line.text = mark.following(words)
        }
        line.text += after
        return NoteMark.parse(line.text).words
    }

    private func join() -> Bool {
        let mark = NoteMark.parse(line.text)
        guard case .plain(let words) = mark else {
            line.text = mark.words
            return true
        }
        guard append(words) else { return false }
        line.text = ""
        return true
    }
}

/// A line's mark, and its words.
private struct MarkedLine: View {
    let id: UUID
    let text: String
    let label: String
    let prompt: String
    let cursor: LineCursor
    var actions: [LineAction] = []
    let change: (String) -> Void
    let keys: LineKeys

    var body: some View {
        let mark = NoteMark.parse(text)
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            LineMark(mark: mark) { done in change(NoteMark.composeTask(done: done, body: mark.words)) }
            LineText(id: id, words: mark.words, cursor: cursor, label: label,
                     look: .init(ink: mark.isDone ? .quiet : .yours, struck: mark.isDone),
                     prompt: prompt, actions: actions, keys: keys)
                .onBaseline()
        }
    }
}

/// What stands before a line: a dot, a circle to tick, a star, or nothing.
private struct LineMark: View {
    let mark: NoteMark
    let tick: (Bool) -> Void

    var body: some View {
        switch mark {
        case .plain: EmptyView()
        case .bullet: BulletDot()
        case .task(let done, _): TickButton(done: done) { tick(!done) }
        case .highlight, .flagged:
            Image(systemName: "star.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.amber)
                .frame(width: BulletDot.width, alignment: .leading)
                .accessibilityLabel("Starred")
        }
    }
}

/// The time at the end of a line, there when the pointer is on the line, and
/// the way to that moment of the conversation. Its place is always kept, so
/// nothing moves when it shows.
struct MomentButton: View {
    static let width: CGFloat = 56

    let date: Date
    let shown: Bool
    let show: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: show) {
            Text(HomeList.time(date))
                .font(Theme.body)
                .monospacedDigit()
                .foregroundStyle(hovering ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .opacity(shown || hovering ? 1 : 0)
        .frame(width: Self.width, alignment: .trailing)
        .help("Show what was said then")
        .accessibilityLabel("Show what was said at \(HomeList.time(date))")
    }
}

extension LiveDraft {
    /// The line as it is kept, and the draft left empty for the next one. Nil
    /// when there is nothing in it, or only a mark.
    func take() -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let mark = NoteMark.parse(text)
        text = ""
        return line.isEmpty || (mark.words.isEmpty && !mark.isStar) ? nil : NoteMark.normalized(line)
    }
}

extension NoteMark {
    /// The line without its mark.
    var words: String {
        switch self {
        case .plain(let words), .bullet(let words), .highlight(let words), .flagged(let words), .task(_, let words):
            return words
        }
    }

    var isDone: Bool {
        if case .task(let done, _) = self { return done }
        return false
    }

    /// Takes in what was typed on a line that reads `text`: "- " or "[] " in
    /// front of the words becomes the line's mark, in place of a dot or a
    /// circle that was there already. Gives back the line as it is kept, and
    /// the words that are left to show.
    static func typed(_ words: String, on text: String) -> (text: String, shown: String) {
        let mark = parse(text), typed = parse(words)
        if case .plain = typed { return (mark.marking(words), words) }
        if mark.isStar { return (mark.marking(words), words) }
        return (typed.marking(typed.words), typed.words)
    }

    /// Other apps write their dots in other ways.
    static func pasted(_ line: String) -> String {
        for dot in ["• ", "* ", "– ", "◦ "] where line.hasPrefix(dot) { return "- " + line.dropFirst(dot.count) }
        return line
    }

    /// A pasted line that comes after this one: with its own mark if it has
    /// one, else with this one's.
    func following(_ line: String) -> String {
        let line = Self.pasted(line)
        if case .plain = Self.parse(line) { return next(line) }
        return Self.normalized(line)
    }

    /// The line after this one: a list goes on, a star doesn't.
    func next(_ words: String) -> String {
        switch self {
        case .bullet: return "- " + words
        case .task: return Self.composeTask(done: false, body: words)
        case .plain, .highlight, .flagged: return words
        }
    }

    /// The same mark on other words, the way it is stored.
    func marking(_ words: String) -> String {
        switch self {
        case .plain: return words
        case .bullet: return "- " + words
        case .task(let done, _): return Self.composeTask(done: done, body: words)
        case .highlight: return words.isEmpty ? "★" : "★ " + words
        case .flagged: return words.isEmpty ? "☆" : "☆ " + words
        }
    }

    var isStar: Bool {
        switch self {
        case .highlight, .flagged: return true
        default: return false
        }
    }
}
