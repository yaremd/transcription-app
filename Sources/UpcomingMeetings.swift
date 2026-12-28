import Foundation
import EventKit
import Combine

/// A meeting that is in the calendar and hasn't been recorded yet.
struct UpcomingMeeting: Identifiable, Equatable, Hashable {
    /// The event, and for one that repeats, which time it is.
    let id: String
    let title: String
    let start: Date
    let end: Date
    let attendees: [String]

    /// How soon, for the end of its row: "in 25 min" within the hour, "now"
    /// once it has started. Further out the row's own time says enough.
    func startsIn(_ now: Date) -> String? {
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "now" }
        return minutes < 60 ? "in \(minutes) min" : nil
    }

    /// The same in a sentence, beside the button that records it.
    func startsInWords(_ now: Date) -> String {
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        switch minutes {
        case ..<0: return "Started \(-minutes) min ago"
        case 0: return "Starting now"
        default: return "Starts in \(minutes) min"
        }
    }

    /// Close enough that Record should offer this meeting by name.
    func isSoon(_ now: Date) -> Bool { start.timeIntervalSince(now) <= 5 * 60 }

    /// What the calendar adds to a recording of it.
    var context: CalendarEventContext { CalendarEventContext(title: title, attendees: attendees, id: id) }
}

/// The rest of today's calendar, and the minute it is. Read only with the
/// calendar turned on in Settings and allowed by macOS, and only ever read:
/// Seal shows what is next and names the recording after it.
@MainActor
final class UpcomingMeetings: ObservableObject {
    /// Today's meetings still ahead, soonest first.
    @Published private(set) var today: [UpcomingMeeting] = []
    /// The window's one clock. Moves at the start of every minute, so "in 25
    /// min" and "Today" are never stale.
    @Published private(set) var now = Date()

    private let ahead: AheadNotes
    private var eventStore: EKEventStore?
    private var enabled = false
    private weak var library: MeetingStore?

    init(ahead: AheadNotes? = nil) { self.ahead = ahead ?? .shared }

    /// The one Record should offer: about to start, or just started.
    var soon: UpcomingMeeting? { today.first { $0.isSoon(now) } }

    /// Keeps the list right until the task it runs in is cancelled.
    func run(enabled: Bool, library: MeetingStore) async {
        self.enabled = enabled
        self.library = library
        refresh()
        while !Task.isCancelled {
            let untilNextMinute = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
            try? await Task.sleep(nanoseconds: UInt64((untilNextMinute + 0.05) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    /// Reads the calendar again: every minute, when it changes, and when the
    /// window comes back to the front.
    func refresh() {
        now = Date()
        guard let library else { return }
        let found = Self.upcoming(from: events(), at: now, recorded: library.meetings)
        if found != today { today = found }
        ahead.settle(at: now, into: library)
    }

    private func events() -> [CalendarContext.Candidate] {
        #if DEBUG
        if let staged = Self.staged() { return staged }
        #endif
        guard enabled, !DemoMode.isStaged, CalendarContext.hasAccess else { return [] }
        let store = eventStore ?? EKEventStore()
        eventStore = store
        let day = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? now.addingTimeInterval(86_400)
        return CalendarContext.candidates(in: store, from: day, to: end)
    }

    /// Which of the day's events are still ahead. All-day events are context,
    /// not meetings; one you declined isn't yours; one you have already
    /// recorded is in the list as itself. A meeting that has just started
    /// stays, because that is when Record is most often forgotten.
    nonisolated static func upcoming(from candidates: [CalendarContext.Candidate], at now: Date,
                                     recorded: [Meeting] = [], calendar: Calendar = .current) -> [UpcomingMeeting] {
        candidates
            .filter { event in
                !event.isAllDay && !event.declined
                    && !event.title.trimmingCharacters(in: .whitespaces).isEmpty
                    && calendar.isDate(event.start, inSameDayAs: now)
                    && event.start.timeIntervalSince(now) > -10 * 60 && event.end > now
                    && !recorded.contains { was(it: $0, a: event) }
            }
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
            .map { event in
                UpcomingMeeting(id: event.id, title: event.title.trimmingCharacters(in: .whitespaces),
                                start: event.start, end: event.end,
                                attendees: CalendarContext.tidy(event.attendees))
            }
    }

    /// Whether a saved meeting is this event's recording.
    nonisolated private static func was(it meeting: Meeting, a event: CalendarContext.Candidate) -> Bool {
        meeting.calendarTitle == event.title.trimmingCharacters(in: .whitespaces)
            && meeting.date > event.start.addingTimeInterval(-15 * 60) && meeting.date < event.end
    }

    #if DEBUG
    /// A demo run's calendar: a file of `{title, inMinutes, minutes, people}`,
    /// so the screens that need one can be looked at without anybody's own.
    private static func staged() -> [CalendarContext.Candidate]? {
        struct Event: Decodable {
            let title: String
            let inMinutes: Double
            let minutes: Double
            let people: [String]
        }
        guard DemoMode.isActive, let path = ProcessInfo.processInfo.environment["SEAL_DEMO_CALENDAR"],
              let data = FileManager.default.contents(atPath: path),
              let events = try? JSONDecoder().decode([Event].self, from: data) else { return nil }
        return events.map { event in
            let start = launched.addingTimeInterval(event.inMinutes * 60)
            return CalendarContext.Candidate(title: event.title, start: start,
                                             end: start.addingTimeInterval(event.minutes * 60),
                                             isAllDay: false, attendees: event.people, id: event.title)
        }
    }
    private static let launched = Date()
    #endif
}

/// What you typed for a meeting before it started. Kept in a small file of
/// its own until the meeting is recorded, and then it is the top of its
/// notes.
@MainActor
final class AheadNotes: ObservableObject {
    static let shared = AheadNotes()

    struct Entry: Codable, Equatable {
        var title: String
        var start: Date
        var end: Date
        var attendees: [String]
        var lines: [String]
    }

    @Published private(set) var entries: [String: Entry] = [:]
    private let file: URL

    init(file: URL? = nil) {
        self.file = file ?? Self.defaultFile
        if let data = try? Data(contentsOf: self.file),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) { entries = saved }
    }

    private static var defaultFile: URL {
        let base = DemoMode.directory("Ahead")
            ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory).appendingPathComponent("Seal", isDirectory: true)
        return base.appendingPathComponent("ahead.json")
    }

    func lines(for meeting: UpcomingMeeting) -> [String] { entries[meeting.id]?.lines ?? [] }

    func set(_ lines: [String], for meeting: UpcomingMeeting) {
        let kept = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard kept != self.lines(for: meeting) else { return }
        entries[meeting.id] = kept.isEmpty ? nil : Entry(title: meeting.title, start: meeting.start, end: meeting.end,
                                                         attendees: meeting.attendees, lines: kept)
        write()
    }

    /// The lines for a meeting that is starting, which are its own from now on.
    func take(_ id: String) -> [String] {
        guard let entry = entries.removeValue(forKey: id) else { return [] }
        write()
        return entry.lines
    }

    /// A meeting you wrote something for and never recorded goes into the
    /// library with what you wrote, an hour after it ended: typed words are
    /// never thrown away.
    func settle(at now: Date, into library: MeetingStore) {
        for (id, entry) in entries where entry.end.addingTimeInterval(3600) < now {
            var meeting = Meeting(title: entry.title, date: entry.start,
                                  duration: max(60, entry.end.timeIntervalSince(entry.start)),
                                  language: "auto", lines: [], notes: "")
            meeting.noteBlocks = entry.lines.map { NoteBlock(text: $0, at: entry.start) }
            meeting.userNotes = entry.lines.joined(separator: "\n")
            meeting.calendarTitle = entry.title
            meeting.calendarAttendees = entry.attendees.isEmpty ? nil : entry.attendees
            guard library.save(meeting) else { continue }
            entries[id] = nil
            write()
        }
    }

    private func write() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
        } catch {
            NSLog("AheadNotes: couldn't save — \(error.localizedDescription)")
        }
    }
}
