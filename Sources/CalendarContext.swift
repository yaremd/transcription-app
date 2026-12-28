import Foundation
import EventKit

/// What a calendar event contributes to a recording (YAR-36, Pro): its title
/// and who was invited.
struct CalendarEventContext: Equatable {
    var title: String
    var attendees: [String]
    /// The event itself, so what was written ahead of it finds its way in
    /// (see `AheadNotes`).
    var id: String = ""
}

/// Opt-in, read-only calendar context. Consulted when a recording starts, and
/// for the home page's list of what is still ahead today (`UpcomingMeetings`);
/// access is requested from the Settings toggle or the home page's own offer,
/// never mid-recording. Like everything else, what it reads never leaves the
/// Mac.
enum CalendarContext {

    static var hasAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// The Settings toggle's flow: ask macOS for read access.
    static func requestAccess() async -> Bool {
        if hasAccess { return true }
        let store = EKEventStore()
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// The event this recording belongs to, if any.
    static func currentEvent(at now: Date = Date()) -> CalendarEventContext? {
        guard hasAccess else { return nil }
        let store = EKEventStore()
        // A meeting can already be hours old when the user starts recording
        // late, so look back generously and only a little forward.
        return pick(from: candidates(in: store, from: now.addingTimeInterval(-4 * 3600), to: now.addingTimeInterval(600)),
                    at: now)
    }

    static func candidates(in store: EKEventStore, from start: Date, to end: Date) -> [Candidate] {
        store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).map { event in
            let from = event.startDate ?? start
            return Candidate(title: event.title ?? "",
                             start: from,
                             end: event.endDate ?? from,
                             isAllDay: event.isAllDay,
                             attendees: (event.attendees ?? []).filter { !$0.isCurrentUser }.compactMap(\.name),
                             // Every time of a repeating event has the same
                             // identifier; its start tells them apart.
                             id: "\(event.calendarItemIdentifier)@\(Int(from.timeIntervalSince1970))",
                             declined: (event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined })
        }
    }

    // MARK: - The choice, pure and testable

    struct Candidate {
        var title: String
        var start: Date
        var end: Date
        var isAllDay: Bool
        var attendees: [String]
        var id: String = ""
        /// You said no to it, so it isn't yours to record.
        var declined = false
    }

    /// Which event a recording started at `now` belongs to:
    /// - all-day events never count — they are context, not meetings;
    /// - an event *covering* now wins, and the shortest covering event wins
    ///   outright (the 30-minute standup inside a week-long offsite is the
    ///   meeting being recorded, not the offsite);
    /// - with nothing covering, an event about to start (within 10 minutes)
    ///   is the meeting — people hit record early;
    /// - otherwise there is no calendar context, and that must stay nil —
    ///   naming a recording after a meeting that ended an hour ago is worse
    ///   than no name.
    static func pick(from candidates: [Candidate], at now: Date) -> CalendarEventContext? {
        let real = candidates.filter {
            !$0.isAllDay && !$0.title.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let covering = real
            .filter { $0.start <= now && $0.end > now }
            .min { $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start) }
        let upcoming = real
            .filter { $0.start > now && $0.start.timeIntervalSince(now) <= 600 }
            .min { $0.start < $1.start }
        guard let event = covering ?? upcoming else { return nil }
        return CalendarEventContext(title: event.title.trimmingCharacters(in: .whitespaces),
                                    attendees: tidy(event.attendees), id: event.id)
    }

    /// The invite list without blanks or repeats, and short enough to be a
    /// line of context rather than a page of it.
    static func tidy(_ attendees: [String]) -> [String] {
        var seen = Set<String>()
        return Array(attendees
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .prefix(12))
    }
}
