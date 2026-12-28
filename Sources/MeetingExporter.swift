import AppKit
import UniformTypeIdentifiers

/// Exports a meeting to Markdown (clipboard or file) or PDF. The user's data
/// only ever leaves the app when they explicitly choose to export it.
enum MeetingExporter {
    static func markdown(_ m: Meeting) -> String {
        var s = "# \(m.title)\n\n"
        s += "_\(m.date.formatted(date: .abbreviated, time: .shortened))_\n\n"
        if let tags = m.tags, !tags.isEmpty {
            s += "Tags: \(tags.joined(separator: ", "))\n\n"
        }
        let notes = m.notesToShare
        if !notes.isEmpty {
            s += "## Notes\n\n\(notes)\n\n"
        }
        s += "## Transcript\n\n"
        for line in m.lines {
            s += "**\(m.displayName(for: line.speaker)):** \(line.text)\n\n"
        }
        return s
    }

    /// Puts the notes on the pasteboard twice: with their headings and lists
    /// for a mail, a document or a chat, and as Markdown for everything that
    /// only takes text.
    static func copyNotes(_ m: Meeting) {
        let text = "# \(m.displayTitle)\n\n\(m.notesToShare)"
        let board = NSPasteboard.seal
        board.clearContents()
        board.setString(NotesHTML.page(text), forType: .html)
        board.setString(text, forType: .string)
    }

    static func exportMarkdown(_ m: Meeting) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename(m) + ".md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? markdown(m).data(using: .utf8)?.write(to: url)
    }

    static func exportPDF(_ m: Meeting) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename(m) + ".pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let pageWidth: CGFloat = 540
        let inset: CGFloat = 32

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: pageWidth, height: 100))
        textView.appearance = NSAppearance(named: .aqua)   // force light rendering for the PDF
        textView.drawsBackground = true
        textView.backgroundColor = .white
        textView.textContainerInset = NSSize(width: inset, height: inset)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: pageWidth - inset * 2, height: .greatestFiniteMagnitude)
        textView.textStorage?.setAttributedString(attributed(m))

        if let container = textView.textContainer, let lm = textView.layoutManager {
            lm.ensureLayout(for: container)
            let used = lm.usedRect(for: container).size
            textView.frame = NSRect(x: 0, y: 0, width: pageWidth, height: used.height + inset * 2)
        }

        let pdf = textView.dataWithPDF(inside: textView.bounds)
        try? pdf.write(to: url)
    }

    private static func attributed(_ m: Meeting) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ text: String, size: CGFloat, bold: Bool = false,
                 color: NSColor = .black, spacingAfter: CGFloat = 6) {
            let para = NSMutableParagraphStyle()
            para.paragraphSpacing = spacingAfter
            let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
            out.append(NSAttributedString(string: text + "\n",
                                          attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para]))
        }
        add(m.title, size: 20, bold: true, spacingAfter: 2)
        add(m.date.formatted(date: .abbreviated, time: .shortened), size: 11, color: .darkGray, spacingAfter: 10)
        if let tags = m.tags, !tags.isEmpty {
            add("Tags: " + tags.joined(separator: ", "), size: 11, color: .darkGray, spacingAfter: 12)
        }
        let notes = m.notesToShare
        if !notes.isEmpty {
            add("Notes", size: 15, bold: true)
            for raw in notes.components(separatedBy: "\n") {
                let line = NotesLine(raw)
                guard !line.words.isEmpty else { continue }
                add(line.printed, size: line.kind.isHeading ? 13 : 12, bold: line.kind.isHeading, spacingAfter: 5)
            }
            add("", size: 6)
        }
        add("Transcript", size: 15, bold: true)
        for line in m.lines {
            add("\(m.displayName(for: line.speaker)):", size: 11, bold: true, color: .darkGray, spacingAfter: 1)
            add(line.text, size: 12, spacingAfter: 8)
        }
        return out
    }

    private static func filename(_ m: Meeting) -> String {
        let base = m.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (base.isEmpty ? "Meeting" : base)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }
}

// MARK: - The notes, for someone else

extension Meeting {
    /// Everything on the Notes half of the page as one Markdown text: your
    /// lines, what Seal wrote, and the next steps with whose they are.
    var notesToShare: String {
        let name = (UserDefaults.standard.string(forKey: "userName") ?? "").trimmingCharacters(in: .whitespaces)
        return notesToShare(userName: name)
    }

    func notesToShare(userName: String) -> String {
        let yours = yourLines.compactMap { block -> String? in
            switch NoteMark.parse(block.text) {
            case .plain(let words): return words.trimmingCharacters(in: .whitespaces)
            case .bullet(let words): return words.isEmpty ? nil : "- " + words
            case .highlight(let words): return words.isEmpty ? nil : "★ " + words
            case .task, .flagged: return nil   // under the next steps; only Seal's own mark
            }
        }.filter { !$0.isEmpty }
        let steps = HomeList.steps(of: self, userName: userName).map { step in
            // "Yours" means nothing to whoever reads this.
            let owner = step.owner ?? (userName.isEmpty ? nil : userName)
            return "- [\(step.done ? "x" : " ")] " + (owner.map { "\($0): " } ?? "") + step.text
        }
        return [yours.joined(separator: "\n"), notes.trimmingCharacters(in: .whitespacesAndNewlines),
                steps.isEmpty ? "" : "### Next steps\n" + steps.joined(separator: "\n")]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

extension NotesLine {
    /// The line on paper: its dot, its number or its box, and its words.
    var printed: String {
        let words = Self.plain(words)
        let indent = String(repeating: "    ", count: Self.depth(of: mark))
        switch kind {
        case .plain, .heading: return words
        case .number: return indent + mark.trimmingCharacters(in: .whitespaces) + " " + words
        case .dot:
            for (typed, box) in [("[ ] ", "☐ "), ("[x] ", "☑ ")] where words.hasPrefix(typed) {
                return indent + box + words.dropFirst(typed.count)
            }
            return indent + "•  " + words
        }
    }

    /// A whole text the same way, for where its marks would only show.
    static func printed(_ text: String) -> String {
        text.components(separatedBy: "\n").map { NotesLine($0).printed }.joined(separator: "\n")
    }
}

/// The notes' few kinds of line as HTML, which is what mail, documents and
/// chats read from the pasteboard.
enum NotesHTML {
    static func page(_ markdown: String) -> String { "<meta charset=\"utf-8\">" + body(markdown) }

    static func body(_ markdown: String) -> String {
        var out = ""
        /// The lists that are open, the outermost first.
        var open: [String] = []
        func close(to depth: Int) { while open.count > depth { out += "</li></\(open.removeLast())>" } }
        for raw in markdown.components(separatedBy: "\n") {
            let line = NotesLine(raw)
            guard !line.words.isEmpty else { continue }
            let tag: String
            switch line.kind {
            case .heading(let level):
                close(to: 0)
                out += "<h\(min(level, 4))>\(inline(line.words))</h\(min(level, 4))>"
                continue
            case .plain:
                close(to: 0)
                out += "<p>\(inline(line.words))</p>"
                continue
            case .dot: tag = "ul"
            case .number: tag = "ol"
            }
            let depth = min(NotesLine.depth(of: line.mark), open.count)
            close(to: depth + 1)
            if open.count == depth + 1, open[depth] == tag {
                out += "</li>"
            } else {
                close(to: depth)
                out += "<\(tag)>"
                open.append(tag)
            }
            out += "<li>" + boxed(inline(line.words))
        }
        close(to: 0)
        return out
    }

    private static func boxed(_ words: String) -> String {
        if words.hasPrefix("[ ] ") { return "☐ " + words.dropFirst(4) }
        return words.hasPrefix("[x] ") ? "☑ " + words.dropFirst(4) : words
    }

    private static func inline(_ words: String) -> String {
        let styled = InlineMarkdown.styled(words)
        return styled.runs.map { run in
            let text = String(styled[run.range].characters)
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            let intent = run.inlinePresentationIntent ?? []
            let tags = [(intent.contains(.stronglyEmphasized), "b"), (intent.contains(.emphasized), "i"), (intent.contains(.code), "code")]
                .filter(\.0).map(\.1)
            return tags.reduce(text) { "<\($1)>\($0)</\($1)>" }
        }.joined()
    }
}
