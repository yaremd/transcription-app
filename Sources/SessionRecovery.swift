import Foundation
import OSLog

/// Turns a session that never reached Stop into a saved meeting.
///
/// Until 2026-11 a recording lived in memory until Stop: the transcript was
/// written once, at the end, and the audio's container was only readable once
/// closed. Anything that ended the app first — a crash, a force-quit, a quit
/// with no warning, a dead battery — took the whole meeting with it, and left
/// behind audio nothing could open. Now a running session keeps three things
/// on disk beside the library (`MeetingStore`): its state every few seconds
/// (`.recovery`), its audio in a container that survives being cut off
/// (`.aac`), and a marker that it is running (`.recording`). Stop clears all
/// three. Finding any of them at launch means a session ended without it, and
/// this is what picks the pieces up.
///
/// Nothing here deletes a recording it could not turn into something better:
/// audio that can't be repackaged yet stays as it is, and a state file that
/// can't be read is set aside, not removed.
enum SessionRecovery {
    private static let log = Logger(subsystem: "com.yarem.Seal", category: "SessionRecovery")
    private static let streams = ["mic", "system"]

    /// Recovers every unfinished session in the store's folder and returns
    /// the meetings that came out of it, newest first. Cheap when there is
    /// nothing to do — one directory listing.
    ///
    /// A session another copy of Seal is recording *right now* is left alone:
    /// its marker is locked (see `SessionMarker`).
    @discardableResult
    static func recover(in store: MeetingStore) -> [Meeting] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: store.directory.path)) ?? []
        let suffixes = [".recovery", ".recording"] + streams.flatMap { [".\($0).aac", ".\($0).m4a.partial"] }
        var sessions = Set<UUID>()
        for name in names {
            for suffix in suffixes where name.hasSuffix(suffix) {
                if let id = UUID(uuidString: String(name.dropLast(suffix.count))) { sessions.insert(id) }
            }
        }
        guard !sessions.isEmpty else { return [] }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var recovered: [Meeting] = []

        for id in sessions {
            let marker = store.recordingMarkerURL(for: id)
            guard !SessionMarker.isHeld(at: marker) else {
                log.notice("session \(id.uuidString, privacy: .public) is recording in another copy of Seal; leaving it alone")
                continue
            }

            // The audio first: it is the part that can't be rebuilt from
            // anything else, and repackaging it is safe to repeat.
            for stream in streams {
                let final = store.audioURL(for: id, stream: stream)
                AudioRepackager.finalize(recording: store.recordingAudioURL(for: id, stream: stream), as: final)
                try? fm.removeItem(at: final.appendingPathExtension("partial"))
            }

            let checkpointURL = store.checkpointURL(for: id)
            if let data = try? Data(contentsOf: checkpointURL) {
                if var checkpoint = try? decoder.decode(Meeting.self, from: data), checkpoint.id == id {
                    // What was still waiting for the speech model is written
                    // down from the sound, when the meeting is opened. Without
                    // the sound it is gone.
                    if !store.hasAudio(for: id), !store.hasUnfinishedAudio(for: id) { checkpoint.unwritten = nil }
                    // A meeting already saved under this id outranks the
                    // checkpoint only when it is the later of the two: Stop
                    // saved it and the app ended before tidying up.
                    let saved = store.meetings.first { $0.id == id }
                    if checkpoint.lines.isEmpty, (checkpoint.noteBlocks ?? []).isEmpty, checkpoint.unwritten != true {
                        try? fm.removeItem(at: checkpointURL)   // nothing said or typed; nothing to bring back
                    } else if let saved, saved.duration >= checkpoint.duration {
                        try? fm.removeItem(at: checkpointURL)
                    } else if store.save(checkpoint) {
                        try? fm.removeItem(at: checkpointURL)
                        recovered.append(checkpoint)
                        note(in: store.diagnosticsURL(for: id),
                             "recovered at launch — the session never reached Stop; \(checkpoint.lines.count) line(s), \(Int(checkpoint.duration)) s\(checkpoint.unwritten == true ? ", more in the sound" : "")")
                        log.notice("recovered an unfinished session: \(checkpoint.lines.count) lines, \(Int(checkpoint.duration)) s")
                    }
                    // A save that failed leaves the checkpoint for next time.
                } else {
                    // Unreadable. Set it aside rather than delete it or trip
                    // over it at every launch.
                    let aside = checkpointURL.appendingPathExtension("unreadable")
                    try? fm.removeItem(at: aside)
                    try? fm.moveItem(at: checkpointURL, to: aside)
                    log.error("couldn't read the checkpoint for session \(id.uuidString, privacy: .public); set aside")
                }
            }
            try? fm.removeItem(at: marker)
        }
        return recovered.sorted { $0.date > $1.date }
    }

    /// Adds a line to a session's diagnostics log, so a problem report on a
    /// recovered meeting says that it is one.
    private static func note(in logURL: URL, _ line: String) {
        guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("         \(line)\n".utf8))
    }
}
