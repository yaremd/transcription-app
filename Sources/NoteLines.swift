import Foundation

// What the keys do to the lines you type, kept apart from the pages that show
// them: where a line's mark comes from, what Return splits, what Delete
// joins, and how pasted lines come in.

/// Where the cursor goes after the lines have changed.
struct LineLanding: Equatable {
    let line: UUID
    let place: LineCursor.Place
}

/// What Return did on a line.
enum LineEntered: Equatable {
    /// There is one more line. The one it was pressed on keeps these words,
    /// or all of them.
    case split(stays: String?, LineLanding)
    /// The line was empty: the list ended with it.
    case unmarked
    /// There was nothing on it to end but the typing.
    case ended
}

extension [NoteBlock] {
    func place(of id: UUID) -> Int? { firstIndex { $0.id == id } }

    /// Takes in what was typed on a line. Gives back the words to show.
    mutating func type(_ words: String, in id: UUID) -> String {
        guard let index = place(of: id) else { return words }
        let (text, shown) = NoteMark.typed(words, on: self[index].text)
        self[index].text = text
        return shown
    }

    /// Return. What stood after the cursor goes to a line of its own, with
    /// the same mark and the same moment. At the start of a line the new one
    /// opens over it. On an empty one it ends the list, and then the typing.
    mutating func enter(_ before: String, _ after: String, in id: UUID) -> LineEntered? {
        guard let index = place(of: id) else { return nil }
        let mark = NoteMark.parse(self[index].text)
        if before.isEmpty, after.isEmpty, !mark.isStar {
            if case .plain = mark { return .ended }
            self[index].text = ""
            return .unmarked
        }
        let isOver = before.isEmpty && !after.isEmpty
        let line = NoteBlock(text: mark.next(isOver ? "" : after), at: self[index].at)
        if !isOver { self[index].text = mark.marking(before) }
        insert(line, at: isOver ? index : index + 1)
        return .split(stays: isOver ? nil : before, LineLanding(line: line.id, place: .start))
    }

    /// Several lines pasted between the words before the cursor and after it.
    /// Gives back what this line keeps.
    mutating func paste(_ before: String, _ lines: [String], _ after: String, in id: UUID) -> (stays: String, landing: LineLanding?) {
        guard let index = place(of: id), let first = lines.first, let last = lines.last, lines.count > 1 else {
            return (before + lines.joined() + after, nil)
        }
        let mark = NoteMark.parse(self[index].text)
        let (text, shown) = NoteMark.typed(NoteMark.adding(first, to: before), on: self[index].text)
        self[index].text = text
        var more = lines.dropFirst().map { NoteBlock(text: mark.following($0), at: self[index].at) }
        more[more.endIndex - 1].text += after
        insert(contentsOf: more, at: index + 1)
        let words = NoteMark.parse(mark.following(last)).words
        return (shown, LineLanding(line: more[more.endIndex - 1].id, place: .at(words.utf16.count)))
    }

    /// Delete at the very start of a line. Its mark goes first, then the line
    /// itself becomes the end of the one above. Nil when there is nothing
    /// above; without a landing the cursor stays.
    mutating func join(_ id: UUID, shows: (NoteBlock) -> Bool) -> (done: Bool, landing: LineLanding?) {
        guard let index = place(of: id) else { return (false, nil) }
        let mark = NoteMark.parse(self[index].text)
        guard case .plain(let words) = mark else {
            self[index].text = mark.words
            return (true, nil)
        }
        guard let landing = append(words, before: index, shows: shows) else { return (false, nil) }
        remove(id)
        return (true, landing)
    }

    /// Puts words at the end of the last line shown before a place, and the
    /// cursor where they begin. Two lines were two thoughts, so a space comes
    /// between them.
    mutating func append(_ words: String, before place: Int, shows: (NoteBlock) -> Bool) -> LineLanding? {
        guard let above = self[..<place].lastIndex(where: shows) else { return nil }
        let mark = NoteMark.parse(self[above].text)
        guard !words.isEmpty else { return LineLanding(line: self[above].id, place: .end) }
        let there = mark.words.isEmpty || mark.words.last == " " ? mark.words : mark.words + " "
        self[above].text = mark.marking(there + words)
        return LineLanding(line: self[above].id, place: .at(there.utf16.count))
    }

    /// The cursor has gone from a line. A star says something without words;
    /// an empty line doesn't, and goes away.
    mutating func settle(_ id: UUID) {
        guard let index = place(of: id) else { return }
        let mark = NoteMark.parse(self[index].text)
        if mark.words.trimmingCharacters(in: .whitespaces).isEmpty, !mark.isStar { remove(at: index) }
    }

    mutating func remove(_ id: UUID) { removeAll { $0.id == id } }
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

    func type(_ words: String) -> String {
        let (line, shown) = NoteMark.typed(words, on: text)
        text = line
        return shown
    }

    /// Return: the words before the cursor are kept, and the ones after it
    /// begin the next line. A list goes on until Return on an empty line.
    func enter(_ before: String, _ after: String, keep: () -> Void) -> String? {
        let mark = NoteMark.parse(text)
        let isEmpty = before.isEmpty && !mark.isStar
        if isEmpty, !after.isEmpty { return nil }
        if !isEmpty {
            text = mark.marking(before)
            keep()
        }
        text = isEmpty ? "" : mark.next(after)
        return after
    }

    /// Several lines pasted: the last is still being typed.
    func paste(_ before: String, _ lines: [String], _ after: String, keep: () -> Void) -> String {
        let mark = NoteMark.parse(text)
        text = NoteMark.typed(NoteMark.adding(lines.first ?? "", to: before), on: text).text
        for words in lines.dropFirst() {
            keep()
            text = mark.following(words)
        }
        text += after
        return NoteMark.parse(text).words
    }

    /// Delete at the very start: the mark goes, and then the words go to the
    /// line above, if there is one.
    func join(append: (String) -> Bool) -> Bool {
        let mark = NoteMark.parse(text)
        guard case .plain(let words) = mark else {
            text = mark.words
            return true
        }
        guard append(words) else { return false }
        text = ""
        return true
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

    var isStar: Bool {
        switch self {
        case .highlight, .flagged: return true
        default: return false
        }
    }

    /// Takes in what was typed on a line that reads `text`: "- " or "[] " in
    /// front of the words becomes the line's mark, in place of a dot or a
    /// circle that was there already. Gives back the line as it is kept, and
    /// the words that are left to show.
    static func typed(_ words: String, on text: String) -> (text: String, shown: String) {
        let mark = parse(text), typed = parse(pasted(words))
        if case .plain = typed { return (mark.marking(words), words) }
        if mark.isStar { return (mark.marking(words), words) }
        return (typed.marking(typed.words), typed.words)
    }

    /// Other apps, and other people, write their dots in other ways.
    static func pasted(_ line: String) -> String {
        for dot in ["• ", "* ", "– ", "◦ "] where line.hasPrefix(dot) { return "- " + line.dropFirst(dot.count) }
        return line
    }

    /// The first pasted line, after what is there already. In the middle of a
    /// line its own mark means nothing.
    static func adding(_ line: String, to before: String) -> String {
        before.allSatisfy(\.isWhitespace) ? line : before + parse(pasted(line)).words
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
}
