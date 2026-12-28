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
                         remove: { blocks.remove(block.id) }, keys: keys(for: block.id))
            }
            if let draft {
                DraftLine(line: draft.line, prompt: shown.isEmpty ? draft.prompt : "", cursor: cursor, keep: draft.enter,
                          append: append,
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

    private func set(_ id: UUID, to text: String) {
        if let index = blocks.place(of: id) { blocks[index].text = text }
    }

    private func type(_ words: String, in id: UUID) -> String {
        let shown = blocks.type(words, in: id)
        if let block = blocks.first(where: { $0.id == id }), !shows(block) {
            blocks.remove(id)
            becameStep(shown)
        }
        return shown
    }

    private func enter(_ before: String, _ after: String, in id: UUID) -> String? {
        switch blocks.enter(before, after, in: id) {
        case .split(let stays, let landing):
            cursor.go(to: landing)
            return stays
        case .ended:
            cursor.leave()
            return nil
        case .unmarked, nil:
            return nil
        }
    }

    private func paste(_ before: String, _ lines: [String], _ after: String, in id: UUID) -> String {
        let (stays, landing) = blocks.paste(before, lines, after, in: id)
        if let landing { cursor.go(to: landing) }
        return stays
    }

    private func join(_ id: UUID) -> Bool {
        let (done, landing) = blocks.join(id, shows: shows)
        if let landing { cursor.go(to: landing) }
        return done
    }

    /// The draft's words go to the end of the last line.
    private func append(_ words: String) -> Bool {
        guard let landing = blocks.append(words, before: blocks.endIndex, shows: shows) else { return false }
        cursor.go(to: landing)
        return true
    }

    private func move(from id: UUID, by step: Int, to place: LineCursor.Place) -> Bool {
        let lines = blocks.filter(shows).map(\.id) + (draft == nil ? [] : [Draft.id])
        guard let here = lines.firstIndex(of: id), lines.indices.contains(here + step) else { return false }
        cursor.go(to: lines[here + step], place)
        return true
    }

    private func leave(_ id: UUID) {
        if !cursor.isIn(id) { blocks.settle(id) }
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
                   keys: LineKeys(typed: line.type,
                                  enter: { line.enter($0, $1, keep: keep) },
                                  paste: { line.paste($0, $1, $2, keep: keep) },
                                  join: { line.join(append: append) },
                                  move: move))
            .onAppear { cursor.go(to: YourLines.Draft.id) }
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
