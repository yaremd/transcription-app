import Foundation

/// One finalized line of a saved transcript.
struct StoredLine: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var speaker: String
    var text: String
    /// When the line was committed (nil for meetings saved before this existed).
    var at: Date? = nil
    /// Where this speech sits in its stream's saved audio, in seconds — the
    /// recording's own timeline, unmoved by pauses. What speaker labels are
    /// matched against. nil for meetings saved before this existed.
    var start: TimeInterval? = nil
    var end: TimeInterval? = nil
    /// Which far-side voice said this ("S1", "S2", …), once the meeting's
    /// audio has been through speaker identification. nil until then, and
    /// always nil for "You" — the mic needs no telling apart.
    var voice: String? = nil
    /// How sure Whisper was of the words, where they came from the saved
    /// sound: the mean log of their probability. About -0.2 for a voice at the
    /// microphone. nil for a line written during the meeting.
    var clarity: Double? = nil

    /// Whether it is any use to go by. Of the words Whisper was less sure of
    /// than this, four in five had never been said, and in recordings that can
    /// be made out there are none of them (2026-12-29, on invented talk).
    var isClear: Bool { clarity.map { $0 > -0.8 } ?? true }
}

/// One timestamped block of the user's own notes. `at` anchors it to the
/// moment of the conversation it was written in, linking notes to speech.
struct NoteBlock: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var text: String
    var at: Date

    /// Somebody put it there. Seal's own stars and empty lines are not that.
    var isYours: Bool {
        if case .flagged = NoteMark.parse(text) { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The lightweight formatting a note's text can carry, encoded in the text
/// itself — so it survives as plain text everywhere (userNotes, exports,
/// older versions of the app): "- " bullets, "[ ] " / "[x] " checkboxes,
/// "★" highlights stamped by the record-time star button, and "☆" moments
/// Seal starred on its own (`AutoStar`), with why and what was said.
enum NoteMark {
    case plain(String)
    case bullet(String)
    case task(done: Bool, body: String)
    case highlight(String)
    case flagged(String)

    static func parse(_ text: String) -> NoteMark {
        let s = text.trimmingCharacters(in: .whitespaces)
        for (prefix, done) in [("[x] ", true), ("[X] ", true), ("[ ] ", false), ("[] ", false)] {
            if s.hasPrefix(prefix) {
                return .task(done: done,
                             body: String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
            }
        }
        if s == "[x]" || s == "[X]" { return .task(done: true, body: "") }
        if s == "[]" || s == "[ ]" { return .task(done: false, body: "") }
        if s.hasPrefix("- ") { return .bullet(String(s.dropFirst(2))) }
        if s == "-", text.last == " " { return .bullet("") }   // a dot with nothing after it yet
        if s.hasPrefix("★") { return .highlight(String(s.dropFirst()).trimmingCharacters(in: .whitespaces)) }
        if s.hasPrefix("☆") { return .flagged(String(s.dropFirst()).trimmingCharacters(in: .whitespaces)) }
        return .plain(text)
    }

    static func composeTask(done: Bool, body: String) -> String {
        "\(done ? "[x]" : "[ ]") \(body)"
    }

    /// Canonical spelling for storage — typed variants like "[]" become "[ ]".
    static func normalized(_ text: String) -> String {
        if case .task(let done, let body) = parse(text) { return composeTask(done: done, body: body) }
        return text
    }
}

/// A single action item / task extracted from (or added to) a meeting.
struct ActionItem: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var text: String
    var done: Bool = false
}

/// A saved meeting: transcript + notes + metadata. Persisted on disk as JSON.
/// Everything about a Meeting lives on the user's Mac — it never leaves it.
struct Meeting: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var date: Date
    var duration: TimeInterval
    var language: String
    var lines: [StoredLine]
    var notes: String
    /// The notes exactly as the model last wrote them, kept beside the
    /// editable `notes` so the page can tell the model's lines from the
    /// user's (see `NotesProvenance`). nil for meetings saved before this
    /// existed, and for notes written entirely by hand.
    var generatedNotes: String? = nil
    /// The user's own rough notes jotted during the meeting (optional; nil for
    /// meetings saved before this field existed). Kept as joined plain text —
    /// notes generation and older meetings read this.
    var userNotes: String? = nil
    /// The same notes as timestamped blocks, each anchored to the moment it
    /// was written (nil for meetings saved before this existed).
    var noteBlocks: [NoteBlock]? = nil
    /// The id of the notes template used, if any.
    var templateID: String? = nil
    /// User-assigned tags for organizing meetings.
    var tags: [String]? = nil
    /// The sidebar folder this meeting is filed under (a project, a client).
    /// nil = unfiled — the meeting lives in the date-grouped library instead.
    var folder: String? = nil
    /// Action items / tasks for this meeting.
    var actionItems: [ActionItem]? = nil
    /// Real participant names, keyed by the raw speaker label ("You"/"Others").
    /// nil = never asked; empty = the user was asked and declined (so the
    /// suggestion isn't offered again); entries rename how speakers display.
    var speakerNames: [String: String]? = nil
    /// The calendar event this recording belonged to, when calendar context
    /// was on (YAR-36): its title, and who was invited. nil = no event, or
    /// the feature was off.
    var calendarTitle: String? = nil
    var calendarAttendees: [String]? = nil
    /// Screen captures the user took during the meeting, each read into text
    /// (see `ScreenFrame`). nil for meetings without any.
    var frames: [ScreenFrame]? = nil
    /// The name of the file this came from, for a recording made somewhere
    /// else (`AudioImport`). nil for everything Seal recorded itself.
    var importedFrom: String? = nil
    /// Something was said that isn't in `lines` yet: the recording ended, or
    /// was cut off, before the speech model was ready for it. It is still in
    /// the saved sound, and is written down from there if nobody is waiting
    /// for it any more (`MeetingJobs.writeDown`). nil for every other meeting.
    var unwritten: Bool? = nil

    /// The placeholder title for a meeting that hasn't been named yet. The
    /// date/time is shown separately in the UI, so the title's job is to say
    /// what the conversation was about — after Stop, the AI proposes one from
    /// the transcript, and anything still carrying this placeholder is fair
    /// game to rename automatically.
    static let defaultTitle = "New transcription"
}

extension Meeting {
    /// How sure Whisper was of the words on the whole, 0 being certain. Lines
    /// written during a meeting say nothing about it and count as certain.
    private var clarity: Double {
        lines.reduce(0) { $0 + ($1.clarity ?? 0) * Double($1.text.count) } / Double(max(1, letters))
    }

    private var letters: Int { lines.reduce(0) { $0 + $1.text.count } }

    /// So well that a word said once can be relied on: nine in ten are right.
    var isHeardWell: Bool { clarity > -0.25 }

    /// Said too far from the microphone, or in too much noise: four words in
    /// ten are wrong, or more. Enough to tell what the talk was about, not
    /// what was agreed.
    var isHardToHear: Bool { clarity < -0.5 }

    /// Most of it can't be made out. Notes of the little that is left are
    /// made up, down to the title.
    var isMostlyLost: Bool { heardClearly.letters * 2 < letters }

    /// The meeting as whatever is written from it should know it: without the
    /// lines that are mostly wrong. What the model can't make out, it makes up.
    var heardClearly: Meeting {
        var meeting = self
        meeting.lines = lines.filter(\.isClear)
        return meeting
    }

    /// The transcript rendered as "Speaker: text" lines — for copying and
    /// export. Far-side lines carry their identified voice when one is known.
    var transcriptText: String {
        lines.map { "\(displayLabel(for: $0)): \($0.text)" }.joined(separator: "\n")
    }

    /// How a raw speaker label ("You"/"Others") should display — the confirmed
    /// real name when one is known, the label itself otherwise.
    func displayName(for speaker: String) -> String {
        if let mapped = speakerNames?[speaker],
           !mapped.trimmingCharacters(in: .whitespaces).isEmpty {
            return mapped
        }
        return speaker
    }

    /// What one line's speaker is called on screen. A far-side line with an
    /// identified voice shows that voice — the user's name for it if given,
    /// "Speaker 2" otherwise; everything else falls back to the raw label.
    func displayLabel(for line: StoredLine) -> String {
        guard let voice = line.voice else { return displayName(for: line.speaker) }
        if let named = speakerNames?[voice],
           !named.trimmingCharacters(in: .whitespaces).isEmpty {
            return named
        }
        if voice.first == "S", let number = Int(voice.dropFirst()) {
            return "Speaker \(number)"
        }
        return voice
    }

    /// The identified far-side voices this transcript uses, in order.
    var identifiedVoices: [String] { SpeakerLabeler.voices(in: lines) }

    /// Each identified voice's position, which is what picks its colour.
    /// Built once and handed to the row loop: `identifiedVoices` walks the
    /// whole transcript, so asking per row would make drawing a meeting
    /// quadratic in its own length.
    var voiceOrder: [String: Int] {
        Dictionary(uniqueKeysWithValues: identifiedVoices.enumerated().map { ($1, $0) })
    }

    /// Which colour slot a line's voice occupies, given `voiceOrder`. Nil for
    /// an undiarized line — the plain "Others", which keeps slot 0 and so the
    /// colour it has always had.
    func voiceIndex(for line: StoredLine, in order: [String: Int]) -> Int? {
        guard let voice = line.voice else { return nil }
        return order[voice]
    }

    /// Transcript text for AI prompts: You/Others keep their baked-in
    /// semantics, far-side lines are labeled by voice (S1, S2, …) when it is
    /// known, and a participants header maps every label to a real name the
    /// user (or the name suggester) has provided. A voice nobody has named
    /// goes by what the page calls it ("Speaker 2"), since that is also what
    /// the notes will call them.
    var aiTranscript: String { aiTranscript(userName: nil) }

    /// `aiTranscript` with the app's user named: when the meeting has no
    /// confirmed name for "You" but Settings does, the participants header
    /// carries it, so the notes can say "Dmytro will…" instead of talking
    /// about "the user".
    func aiTranscript(userName: String?) -> String {
        let named = Set((speakerNames ?? [:]).filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }.keys)
        let body = Self.interleaved(
            speech: lines.map { line in
                let label = line.voice.map { named.contains($0) ? $0 : displayLabel(for: line) } ?? line.speaker
                return (at: line.at, text: "\(label): \(line.text)")
            },
            frames: frames ?? []
        ).joined(separator: "\n")
        var header: [String] = []
        if let participants = aiParticipants(userName: userName) {
            header.append(participants)
        }
        // Who the calendar says was invited — context for notes and the
        // speaker-name suggester, clearly labeled as the invite list rather
        // than who actually spoke.
        if let attendees = calendarAttendees, !attendees.isEmpty {
            header.append("INVITED (from calendar): " + attendees.joined(separator: ", "))
        }
        guard !header.isEmpty else { return body }
        return header.joined(separator: "\n") + "\n\n" + body
    }

    /// Speech and screen captures in one time order: a frame goes right
    /// before the first line spoken after it, so the model reads the slide
    /// where the conversation reached it. Lines saved without timestamps
    /// keep their order and any frames follow them.
    static func interleaved(speech: [(at: Date?, text: String)], frames: [ScreenFrame]) -> [String] {
        let frames = frames.sorted { $0.at < $1.at }
        var out: [String] = []
        var next = 0
        for line in speech {
            if let at = line.at {
                while next < frames.count, frames[next].at <= at {
                    out.append("\(frames[next].label): \(frames[next].transcriptLine)")
                    next += 1
                }
            }
            out.append(line.text)
        }
        while next < frames.count {
            out.append("\(frames[next].label): \(frames[next].transcriptLine)")
            next += 1
        }
        return out
    }

    /// The transcript as Ask's conversation reads it — every line and every
    /// screen capture, each with its own id so the conversation can tell
    /// what it has already been given (see `AskTranscriptFeed`).
    var askLines: [AskTranscriptFeed.Line] {
        var out: [AskTranscriptFeed.Line] = lines.map { line in
            var label = displayLabel(for: line)
            if let at = line.at {
                label = "\(AskTranscriptFeed.stamp(at.timeIntervalSince(date))) \(label)"
            }
            return AskTranscriptFeed.Line(id: line.id, label: label, text: line.text)
        }
        for frame in frames ?? [] {
            out.append(AskTranscriptFeed.Line(
                id: frame.id,
                label: "\(AskTranscriptFeed.stamp(frame.at.timeIntervalSince(date))) \(frame.label)",
                text: frame.transcriptLine))
        }
        return out
    }

    /// The transcript with everybody under the name the page shows them by:
    /// "You", "Dana", "Speaker 2". What people are going to read is made from
    /// this one, so that no label of ours ("S2") turns up in it.
    var namedTranscript: String {
        Self.interleaved(
            speech: lines.map { (at: $0.at, text: "\($0.speaker == "You" ? "You" : displayLabel(for: $0)): \($0.text)") },
            frames: frames ?? []
        ).joined(separator: "\n")
    }

    /// The "PARTICIPANTS: You = Dmytro; S1 = Daniel" header the prompts carry —
    /// every label the user (or the name suggester) has put a name to, plus
    /// the user's own name from Settings when the meeting has none for "You".
    /// Only where some line is theirs, though: told of a "You" who never
    /// speaks, as in a recording made elsewhere, the model gives that name to
    /// one of the voices, and the voice's tasks with it.
    /// nil when nobody is named.
    func aiParticipants(userName: String?) -> String? {
        var names = (speakerNames ?? [:])
            .filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
        if names["You"] == nil, lines.contains(where: { $0.speaker == "You" }),
           let userName = userName?.trimmingCharacters(in: .whitespaces), !userName.isEmpty {
            names["You"] = userName
        }
        guard !names.isEmpty else { return nil }
        let parts = names.map { "\($0.key) = \($0.value)" }.sorted()
        return "PARTICIPANTS: " + parts.joined(separator: "; ")
    }

    /// The title a session should persist with: a name the user (or a past
    /// save) already gave wins; then the calendar event's name; then the
    /// placeholder — which the AI titler later replaces, and it skips
    /// anything that no longer carries the placeholder.
    static func startingTitle(existing: String?, calendar: String?) -> String {
        if let existing {
            let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != defaultTitle { return existing }
        }
        if let calendar {
            let trimmed = calendar.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return defaultTitle
    }

    var hasNotes: Bool {
        !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Nothing in it that anybody would miss: nothing said, written or typed,
    /// and nothing done with it since. A name and guests from the calendar
    /// alone are not something.
    var isBlank: Bool {
        lines.isEmpty && !hasNotes && !yourLines.contains(where: \.isYours) && (isUnnamed || title == calendarTitle)
            && folder == nil && (tags ?? []).isEmpty && (actionItems ?? []).isEmpty
    }

    /// The title to show in lists (sidebar, the action-items inbox): the real
    /// title, or — when the meeting is still unnamed — its content preview, so a
    /// group is never an ambiguous "New transcription" among many identical ones.
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != Meeting.defaultTitle { return title }
        let p = preview
        if !p.isEmpty { return p }
        if let importedFrom, !importedFrom.isEmpty { return importedFrom }
        return trimmed.isEmpty ? Meeting.defaultTitle : title
    }

    /// A one-line preview of what the meeting was about, for the sidebar: the
    /// first real sentence of the generated notes (its summary) if there is
    /// one, otherwise the first spoken line. This keeps the list scannable even
    /// when a meeting still carries the placeholder title. Empty when there's
    /// nothing to show yet.
    var preview: String {
        if hasNotes {
            for raw in notes.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }   // skip blanks & headings
                var text = line
                while let first = text.first, "-*•>".contains(first) { text.removeFirst() }
                text = text.replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if text.isEmpty || text == "—" { continue }
                return text
            }
        }
        if let first = lines.first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return first.text.trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    var openActionItems: [ActionItem] {
        (actionItems ?? []).filter { !$0.done }
    }

    /// Folds checkbox notes ("[ ] task" / "[x] task") into the action items:
    /// unknown texts are added with their state; a checked note completes a
    /// matching open item. Never reopens or removes — the checklist UI owns
    /// those moves. Idempotent, so a session's repeated saves never duplicate.
    mutating func syncActionItems(fromNoteBlocks blocks: [NoteBlock]?) {
        var items = actionItems ?? []
        for block in blocks ?? [] {
            guard case .task(let done, let body) = NoteMark.parse(block.text), !body.isEmpty else { continue }
            if let idx = items.firstIndex(where: { $0.text.caseInsensitiveCompare(body) == .orderedSame }) {
                if done { items[idx].done = true }
            } else {
                items.append(ActionItem(text: body, done: done))
            }
        }
        actionItems = items.isEmpty ? nil : items
    }

    /// The user's notes as the AI should read them: checkbox state spelled
    /// out, starred moments marked IMPORTANT and grounded with what was being
    /// said around them — the prompt sees no timestamps otherwise.
    var notesForAI: String {
        guard let blocks = noteBlocks, !blocks.isEmpty else { return userNotes ?? "" }
        return blocks.map { block in
            switch NoteMark.parse(block.text) {
            case .plain(let s): return s
            case .bullet(let s): return "- " + s
            case .task(let done, let body): return (done ? "[done] " : "[todo] ") + body
            case .highlight(let s):
                var line = "★ IMPORTANT"
                if !s.isEmpty { line += ": " + s }
                if let quote = nearestLineText(to: block.at) {
                    line += " (said around then: \"\(quote)\")"
                }
                return line
            case .flagged(let s):
                return "★ IMPORTANT (flagged by Seal) — " + s
            }
        }.joined(separator: "\n")
    }

    /// The transcript line closest to a moment, if one is within 30 seconds —
    /// used to ground a starred moment in what was actually being said.
    private func nearestLineText(to date: Date) -> String? {
        let dated = lines.compactMap { line in line.at.map { (at: $0, text: line.text) } }
        guard let best = dated.min(by: {
            abs($0.at.timeIntervalSince(date)) < abs($1.at.timeIntervalSince(date))
        }), abs(best.at.timeIntervalSince(date)) < 30 else { return nil }
        return String(best.text.prefix(160))
    }
}
