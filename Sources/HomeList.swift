import Foundation

/// What the home page shows, worked out from the saved meetings: which day
/// each belongs to, who was there, what a search finds, and what is left to
/// do. Nothing here draws anything, so all of it is tested directly.
enum HomeList {

    // MARK: - Days

    struct Day: Identifiable, Equatable {
        /// The day's first moment, which is also what tells days apart.
        let start: Date
        let meetings: [Meeting]
        var id: Date { start }
    }

    /// The newest day first, and in each the newest meeting first.
    static func days(_ meetings: [Meeting], calendar: Calendar = .current) -> [Day] {
        Dictionary(grouping: meetings) { calendar.startOfDay(for: $0.date) }
            .map { Day(start: $0.key, meetings: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.start > $1.start }
    }

    /// "Today", "Yesterday", and from there on the date itself.
    static func title(of day: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        return date(day, now: now, calendar: calendar, locale: locale)
    }

    /// "Tuesday 17 November" the way this Mac writes it, with the year only
    /// when it isn't this one.
    static func date(_ day: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide).day().month(.wide)
        if !calendar.isDate(day, equalTo: now, toGranularity: .year) { style = style.year() }
        return day.formatted(style)
    }

    static func time(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour().minute())
    }

    /// "28 min", "1 h 5 min". Never "0 min": the meeting happened.
    static func length(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    // MARK: - People

    /// Who was in the meeting besides you: the voices you put names to, else
    /// the one name the far side goes by, else who the calendar says was
    /// invited. Empty when nobody is known.
    static func people(in meeting: Meeting, userName: String = "") -> [String] {
        let given = meeting.speakerNames ?? [:]
        var names = given
            .filter { $0.key != "You" && $0.key != "Others" }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map(\.value)
            .filter { !trimmed($0).isEmpty }
        if names.isEmpty, let others = given["Others"], !trimmed(others).isEmpty { names = [others] }
        if names.isEmpty { names = meeting.calendarAttendees ?? [] }
        return tidy(names, without: userName)
    }

    /// Names as they are shown: an address becomes the name in it, you are
    /// left out, and nobody is listed twice.
    static func tidy(_ names: [String], without userName: String) -> [String] {
        var seen = Set<String>()
        return names.map(readable)
            .filter { !$0.isEmpty && !isUser($0, userName: userName) && seen.insert($0.lowercased()).inserted }
    }

    /// "Dana, Marcus", and past three "Dana, Marcus, Priya and 4 more".
    static func brief(_ people: [String]) -> String {
        guard people.count > 4 else { return people.joined(separator: ", ") }
        return people.prefix(3).joined(separator: ", ") + " and \(people.count - 3) more"
    }

    /// "Dana, Marcus and Priya", as it is said in a sentence.
    static func spoken(_ people: [String]) -> String {
        guard people.count > 1, let last = people.last else { return people.first ?? "" }
        return people.dropLast().joined(separator: ", ") + " and " + last
    }

    /// The line under a meeting's title: who and how long, or, when nobody
    /// is known, how long and what it was about.
    static func subline(_ meeting: Meeting, userName: String = "") -> String {
        let who = brief(people(in: meeting, userName: userName))
        let long = length(meeting.duration)
        if !who.isEmpty { return "\(who) · \(long)" }
        // A meeting without a name already has its preview for a title.
        let preview = meeting.preview
        if preview.isEmpty || preview == meeting.displayTitle { return long }
        return "\(long) · \(preview)"
    }

    /// The line under a meeting's title on its own page.
    static func meta(_ meeting: Meeting, userName: String = "", now: Date,
                     calendar: Calendar = .current, locale: Locale = .current) -> String {
        [title(of: meeting.date, now: now, calendar: calendar, locale: locale) + ", "
            + time(meeting.date, calendar: calendar, locale: locale),
         length(meeting.duration),
         brief(people(in: meeting, userName: userName))]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// "dana.reyes@northwind.com" is what a calendar knows a guest by when
    /// it has no name for them.
    private static func readable(_ name: String) -> String {
        let name = trimmed(name)
        guard let at = name.firstIndex(of: "@"), at != name.startIndex else { return name }
        return name[..<at]
            .split(whereSeparator: { ".-_+".contains($0) })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// Whether a name is the person whose Mac this is. "Dmytro" in Settings
    /// is "Dmytro Yaremchuk" in the calendar, and the other way round.
    static func isUser(_ name: String, userName: String) -> Bool {
        let user = trimmed(userName).lowercased(), name = trimmed(name).lowercased()
        guard !user.isEmpty, !name.isEmpty else { return false }
        return name == user || name.hasPrefix(user + " ") || user.hasPrefix(name + " ")
    }

    // MARK: - Finding

    /// Folders, people and tags are ways to narrow a search, not places.
    struct Narrowing: Equatable {
        var folder: String?
        var person: String?
        var tag: String?

        var isOn: Bool { folder != nil || person != nil || tag != nil }

        func admits(_ meeting: Meeting, userName: String) -> Bool {
            if let folder, meeting.folder != folder { return false }
            if let tag, !(meeting.tags ?? []).contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { return false }
            if let person, !HomeList.people(in: meeting, userName: userName).contains(person) { return false }
            return true
        }
    }

    struct Found: Identifiable, Equatable {
        let meeting: Meeting
        /// The line that matched, cut to fit, or nil when it was the title,
        /// a person, a folder or a tag that did.
        let line: String?
        /// The matching words inside `line`.
        let match: Range<String.Index>?
        var id: UUID { meeting.id }
    }

    /// Every meeting that has all of the words somewhere, newest first, each
    /// with the line to recognise it by. With no words, everything the
    /// narrowing lets through.
    static func find(_ query: String, in meetings: [Meeting], narrowedTo narrowing: Narrowing = Narrowing(),
                     userName: String = "") -> [Found] {
        let phrase = trimmed(query)
        let words = phrase.split(whereSeparator: \.isWhitespace).map(String.init)
        var found: [Found] = []
        for meeting in meetings {
            if Task.isCancelled { return [] }
            guard narrowing.admits(meeting, userName: userName) else { continue }
            guard !words.isEmpty else {
                found.append(Found(meeting: meeting, line: nil, match: nil))
                continue
            }
            if let hit = look(for: phrase, words: words, in: meeting, userName: userName) { found.append(hit) }
        }
        return found.sorted { $0.meeting.date > $1.meeting.date }
    }

    private static let loosely: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    private static func look(for phrase: String, words: [String], in meeting: Meeting, userName: String) -> Found? {
        // What names the meeting, which the row shows anyway.
        let labels = [meeting.displayTitle, meeting.calendarTitle ?? "", meeting.folder ?? ""]
            + (meeting.tags ?? []) + people(in: meeting, userName: userName)
        if labels.contains(where: { $0.range(of: phrase, options: loosely) != nil }) {
            return Found(meeting: meeting, line: nil, match: nil)
        }
        // Then what is in it: the notes, your own lines, what was said.
        let texts = noteLines(of: meeting) + meeting.lines.map { "\(meeting.displayLabel(for: $0)): \($0.text)" }
        for text in texts {
            if let match = text.range(of: phrase, options: loosely) {
                let (line, inside) = clip(text, around: match)
                return Found(meeting: meeting, line: line, match: inside)
            }
        }
        guard words.count > 1 else { return nil }
        // No line has the whole phrase: every word has to be somewhere, and
        // the line shown is the one with the longest of them.
        let everywhere = labels + texts
        guard words.allSatisfy({ word in everywhere.contains { $0.range(of: word, options: loosely) != nil } }) else { return nil }
        for word in words.sorted(by: { $0.count > $1.count }) {
            for text in texts {
                if let match = text.range(of: word, options: loosely) {
                    let (line, inside) = clip(text, around: match)
                    return Found(meeting: meeting, line: line, match: inside)
                }
            }
        }
        return Found(meeting: meeting, line: nil, match: nil)
    }

    /// The notes and your own lines, without their marks.
    private static func noteLines(of meeting: Meeting) -> [String] {
        let written = meeting.notes.components(separatedBy: .newlines).map(plain)
        let yours = (meeting.noteBlocks?.map(\.text) ?? (meeting.userNotes ?? "").components(separatedBy: .newlines))
            .map(plain)
        return (written + yours).filter { !$0.isEmpty }
    }

    private static func plain(_ line: String) -> String {
        var text = Substring(line).drop { $0.isWhitespace || "#-*•>★☆".contains($0) }
        for box in ["[ ] ", "[] ", "[x] ", "[X] "] where text.hasPrefix(box) { text = text.dropFirst(box.count) }
        return trimmed(text.replacingOccurrences(of: "**", with: ""))
    }

    /// Cuts a long line so the match is in the part a row has room for, at
    /// a word's edge.
    static func clip(_ text: String, around match: Range<String.Index>, lead: Int = 32) -> (String, Range<String.Index>) {
        let before = text.distance(from: text.startIndex, to: match.lowerBound)
        let length = text.distance(from: match.lowerBound, to: match.upperBound)
        var cut = 0
        if before > lead + 16 {
            var start = text.index(match.lowerBound, offsetBy: -lead)
            while start < match.lowerBound, !text[text.index(before: start)].isWhitespace { start = text.index(after: start) }
            cut = text.distance(from: text.startIndex, to: start)
        }
        let line = (cut > 0 ? "…" : "") + String(text.dropFirst(cut).prefix(240))
        let from = line.index(line.startIndex, offsetBy: min(before - cut + (cut > 0 ? 1 : 0), line.count))
        let to = line.index(from, offsetBy: length, limitedBy: line.endIndex) ?? line.endIndex
        return (line, from..<to)
    }

    static func folders(_ meetings: [Meeting]) -> [String] {
        alphabetical(meetings.compactMap(\.folder))
    }

    static func tags(_ meetings: [Meeting]) -> [String] {
        alphabetical(meetings.flatMap { $0.tags ?? [] })
    }

    /// Tags as they are offered: the ones used most first.
    static func tagsByUse(_ meetings: [Meeting]) -> [String] {
        let uses = Dictionary(grouping: meetings.flatMap { $0.tags ?? [] }) { $0.lowercased() }
        return tags(meetings).sorted { (uses[$0.lowercased()]?.count ?? 0) > (uses[$1.lowercased()]?.count ?? 0) }
    }

    static func everyone(_ meetings: [Meeting], userName: String) -> [String] {
        alphabetical(meetings.flatMap { people(in: $0, userName: userName) })
    }

    private static func alphabetical(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { !trimmed($0).isEmpty && seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - To do

    /// A next step as the page shows it: yours to tick, or somebody else's
    /// and only named.
    struct Step: Identifiable, Equatable {
        let id: UUID
        let owner: String?
        let text: String
        let done: Bool
    }

    /// The steps a meeting left you with.
    struct Todo: Identifiable, Equatable {
        let meeting: Meeting
        let steps: [Step]
        var id: UUID { meeting.id }
    }

    static func steps(of meeting: Meeting, userName: String = "") -> [Step] {
        (meeting.actionItems ?? []).map { step($0, in: meeting, userName: userName) }
    }

    /// Whose step a line is. "Dana: send the deck" is Dana's. "You:", "Me:"
    /// and your own name are yours, and so is a line that names nobody.
    static func step(_ item: ActionItem, in meeting: Meeting? = nil, userName: String = "") -> Step {
        let text = trimmed(item.text)
        let whole = Step(id: item.id, owner: nil, text: text, done: item.done)
        guard let colon = text.firstIndex(of: ":") else { return whole }
        var name = trimmed(String(text[..<colon]).replacingOccurrences(of: "**", with: ""))
        let rest = trimmed(String(text[text.index(after: colon)...]).replacingOccurrences(of: "**", with: ""))
        guard !rest.isEmpty, looksLikeAName(name) else { return whole }
        if let meeting { name = known(name, in: meeting) }
        if ["you", "me", "i", "user", "the user"].contains(name.lowercased()) || isUser(name, userName: userName) {
            return Step(id: item.id, owner: nil, text: rest.prefix(1).uppercased() + rest.dropFirst(), done: item.done)
        }
        return Step(id: item.id, owner: name, text: rest, done: item.done)
    }

    /// The transcript's own labels ("S2", "Others") as the names they go by.
    private static func known(_ name: String, in meeting: Meeting) -> String {
        if name == "Others" { return meeting.displayName(for: name) }
        let number = name.hasPrefix("Speaker ") ? name.dropFirst(8) : name.dropFirst()
        guard name.hasPrefix("S"), Int(number) != nil else { return name }
        return meeting.displayLabel(for: StoredLine(speaker: "Others", text: "", voice: "S\(number)"))
    }

    /// Words that come before a colon without being anybody.
    private static let notNames: Set<String> = [
        "note", "notes", "todo", "to do", "to-do", "action", "action item", "task", "next step", "follow up",
        "follow-up", "reminder", "deadline", "due", "owner", "important", "optional", "fyi", "everyone", "everybody",
        "all", "team", "we", "both", "decision", "question", "idea", "link", "re", "q&a", "today", "tomorrow",
    ]

    private static func looksLikeAName(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        guard (1...3).contains(words.count), text.count <= 32, !notNames.contains(text.lowercased()) else { return false }
        if ["you", "me", "the user"].contains(text.lowercased()) { return true }
        return words.allSatisfy { word in
            guard let first = word.first, first.isUppercase else { return Int(word) != nil && words.count > 1 }
            return word.allSatisfy { $0.isLetter || $0.isNumber || "-'’.".contains($0) }
        }
    }

    /// Your steps, meeting by meeting, newest first. Open ones, plus any in
    /// `keeping`: what you have just ticked stays in its place, struck
    /// through, until you look away.
    static func todo(_ meetings: [Meeting], keeping ticked: Set<UUID> = [], showDone: Bool = false,
                     userName: String = "") -> [Todo] {
        meetings.sorted { $0.date > $1.date }.compactMap { meeting in
            let mine = steps(of: meeting, userName: userName)
                .filter { $0.owner == nil && (!$0.done || showDone || ticked.contains($0.id)) }
            return mine.isEmpty ? nil : Todo(meeting: meeting, steps: mine)
        }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
