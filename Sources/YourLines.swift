import SwiftUI

// What you type yourself: the meeting's name, and your own lines. Both are
// typed right where they are read.

/// A meeting's name at the top of its page. It is plain text until it is
/// clicked: a live field here would take the cursor whenever the window comes
/// to the front, with the whole name selected.
struct TitleField: View {
    /// Empty while nobody and nothing has named the meeting.
    let title: String
    let save: (String) -> Void

    @State private var editing = false
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        Group {
            if editing {
                TextField(AudioMonitor.untitled, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .focused($typing)
                    .onSubmit(finish)
                    .onExitCommand { editing = false }
                    .onChange(of: typing) { _, now in if !now { finish() } }
                    .onDisappear(perform: finish)
            } else {
                Text(title.isEmpty ? AudioMonitor.untitled : title)
                    .foregroundStyle(title.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: begin)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityAction(named: "Rename", begin)
            }
        }
        .font(Theme.docTitle)
    }

    private func begin() {
        text = title
        editing = true
        Task { @MainActor in typing = true }
    }

    private func finish() {
        guard editing else { return }
        editing = false
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != title { save(name) }
    }
}

/// Your own lines, in ink, in the order you typed them. Each remembers its
/// moment: the time shows with the pointer on the line, and a click on it
/// goes to what was being said. Return starts another line, and an emptied
/// line goes away.
struct YourLines: View {
    @Binding var blocks: [NoteBlock]
    /// Lines that are shown somewhere else on the page are left out.
    var shows: (NoteBlock) -> Bool = { _ in true }
    /// Shows a moment of the conversation. Before a meeting there is none.
    var jump: ((Date) -> Void)? = nil
    /// A line that was just added elsewhere and wants the cursor.
    var typeIn: Binding<UUID?> = .constant(nil)

    @FocusState private var typing: UUID?

    var body: some View {
        ForEach($blocks) { $block in
            if shows(block) {
                YourLine(block: $block, typing: $typing, jump: jump,
                         next: { addLine(after: block) },
                         remove: { id in blocks.removeAll { $0.id == id } })
            }
        }
        .onChange(of: typeIn.wrappedValue, initial: true) { _, line in
            guard let line else { return }
            typeIn.wrappedValue = nil
            Task { @MainActor in typing = line }
        }
    }

    /// A line under this one, with its mark and its moment.
    private func addLine(after block: NoteBlock) {
        guard let index = blocks.firstIndex(where: { $0.id == block.id }) else { return }
        let mark: String
        switch NoteMark.parse(block.text) {
        case .bullet: mark = "- "
        case .task: mark = NoteMark.composeTask(done: false, body: "")
        default: mark = ""
        }
        let line = NoteBlock(text: mark, at: block.at)
        blocks.insert(line, at: index + 1)
        Task { @MainActor in typing = line.id }
    }
}

private struct YourLine: View {
    @Binding var block: NoteBlock
    var typing: FocusState<UUID?>.Binding
    let jump: ((Date) -> Void)?
    let next: () -> Void
    let remove: (UUID) -> Void

    /// The words as they are being typed, spaces and all; the line's mark is
    /// kept out of them.
    @State private var words = ""
    @State private var hovering = false

    private var mark: NoteMark { NoteMark.parse(block.text) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            LineMark(mark: mark) { done in block.text = NoteMark.composeTask(done: done, body: mark.words) }
            TextField("Your note", text: $words, prompt: prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.docBody)
                .lineSpacing(Theme.docLineSpacing)
                .foregroundStyle(isDone ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .strikethrough(isDone, color: .secondary)
                .focused(typing, equals: block.id)
                .onSubmit { words.isEmpty ? remove(block.id) : next() }
            if let jump {
                MomentButton(date: block.at, shown: hovering) { jump(block.at) }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            if let jump { Button("Show what was said then") { jump(block.at) } }
            Button("Delete this line", role: .destructive) { remove(block.id) }
        }
        .onAppear { words = mark.words }
        .onChange(of: words) { _, typed in store(typed) }
        .onChange(of: block.text) { _, _ in
            if typing.wrappedValue != block.id { words = mark.words }
        }
        .onChange(of: typing.wrappedValue) { old, now in
            guard old == block.id, now != block.id else { return }
            // A star says something without words; an empty line doesn't.
            if words.trimmingCharacters(in: .whitespaces).isEmpty, !mark.isStar { remove(block.id) }
        }
    }

    /// "- " or "[] " typed in front of a plain line gives it that mark.
    private func store(_ typed: String) {
        let now = mark
        guard typed != now.words else { return }
        if case .plain = now {
            block.text = typed
            let became = NoteMark.parse(typed)
            if case .plain = became { return }
            words = became.words
        } else {
            block.text = now.marking(typed)
        }
    }

    private var isDone: Bool {
        if case .task(let done, _) = mark { return done }
        return false
    }

    private var prompt: Text? {
        mark.isStar ? Text("Starred. Say why, if you like.").foregroundStyle(.secondary) : nil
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

/// The line being typed: Return enters it and the cursor stays for the next.
/// Its prompt says what the page is for until there is something on it.
struct DraftLine: View {
    @ObservedObject var draft: LiveDraft
    let prompt: String
    let enter: () -> Void
    /// The cursor waits here when the page opens, and comes back whenever
    /// this moves: a click on the empty page is a click on this line.
    var wanted = 0
    @FocusState private var typing: Bool

    var body: some View {
        TextField("Your notes", text: $draft.text, prompt: Text(prompt).foregroundStyle(.secondary), axis: .vertical)
            .textFieldStyle(.plain)
            .font(Theme.docBody)
            .lineSpacing(Theme.docLineSpacing)
            .focused($typing)
            .onSubmit {
                enter()
                typing = true
            }
            .task(id: wanted) { typing = true }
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
