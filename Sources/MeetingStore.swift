import Foundation
import Combine

/// Loads and saves meetings as individual JSON files in
/// ~/Library/Application Support/Seal/Meetings — one file per meeting.
/// The data is transparent (plain JSON the user can inspect or back up) and
/// never leaves the Mac. For personal use the whole set is small enough to keep
/// in memory, so `meetings` is the single source of truth the UI observes.
///
/// A session that is still recording isn't a meeting yet, but it is on disk
/// all the same, beside the library: its state every few seconds
/// (`writeCheckpoint`), its audio (`recordingAudioURL`), and a marker that it
/// is running (`recordingMarkerURL`). Stop turns those into a meeting; if the
/// app never gets to Stop, `SessionRecovery` does at the next launch.
final class MeetingStore: ObservableObject {
    @Published private(set) var meetings: [Meeting] = []
    /// Meetings whose far-side voices are being identified right now — the
    /// detail view shows progress and keeps the button from double-running.
    @Published var identifyingSpeakers: Set<UUID> = []
    /// Meetings rebuilt at launch from sessions that never reached Stop. The
    /// window says so once, then clears it.
    @Published var recovered: [Meeting] = []
    /// A meeting that couldn't be written to disk. The window shows it and
    /// offers another try; nil once shown.
    @Published var saveFailure: SaveFailure?
    /// Moves when audio files beside the meetings change (a session's
    /// recording becoming its `.m4a` after Stop), so a view that asked
    /// `hasAudio` a moment too early looks again.
    @Published private(set) var audioRevision = 0

    struct SaveFailure: Identifiable, Equatable {
        let id = UUID()
        let meetingID: UUID
        let title: String
        /// The system's own sentence for what went wrong.
        let reason: String
    }

    let directory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    /// Meetings held in memory that are not (or not fully) on disk.
    private var unsaved: Set<UUID> = []
    private var lastFailureShown = Date.distantPast

    /// Checkpoints are written off the main thread, in order, with an encoder
    /// only this queue touches.
    private let checkpointQueue = DispatchQueue(label: "com.yarem.Seal.checkpoint", qos: .utility)
    private let checkpointEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    convenience init() {
        self.init(directory: Self.defaultDirectory())
    }

    /// A store over any folder — the app's own goes through `init()`.
    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        load()
    }

    /// Where the library lives for this run.
    private static func defaultDirectory() -> URL {
        let fm = FileManager.default

        // Screenshot / QA runs read an isolated container and, critically, skip
        // the legacy migration below — that migration MOVES the real meetings
        // folder, which a demo run has no business doing.
        if let demo = DemoMode.directory("Meetings") { return demo }

        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("Seal/Meetings", isDirectory: true)
        let legacy = base.appendingPathComponent("LocalScribe/Meetings", isDirectory: true)

        // One-time move for the 2026 LocalScribe → Seal rename: relocate the whole
        // meetings folder (JSON + its sibling audio) to the new location. A single
        // atomic directory move — and if it can't complete, we fall back to the
        // legacy folder so meetings are never lost. Runs only until it succeeds
        // (once the new folder exists, this is skipped).
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: legacy.path) {
            try? fm.createDirectory(at: base.appendingPathComponent("Seal", isDirectory: true),
                                    withIntermediateDirectories: true)
            do {
                try fm.moveItem(at: legacy, to: dir)
            } catch {
                NSLog("MeetingStore: LocalScribe→Seal migration failed, keeping legacy folder — \(error.localizedDescription)")
                return legacy
            }
        }
        return dir
    }

    /// Reads every saved meeting from disk, newest first.
    func load() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        meetings = urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(Meeting.self, from: data)
            }
            .sorted { $0.date > $1.date }
    }

    /// Creates or updates a meeting (keyed by id) and writes it to disk
    /// atomically. Returns whether it reached the disk.
    ///
    /// The copy in memory is updated either way. A meeting the disk refused —
    /// no space left is the realistic case — used to vanish from the window
    /// with nothing said; now it stays in front of the user, `saveFailure`
    /// says what happened, and `retryUnsaved` tries again.
    @discardableResult
    func save(_ meeting: Meeting) -> Bool {
        if let idx = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[idx] = meeting
        } else {
            meetings.append(meeting)
        }
        meetings.sort { $0.date > $1.date }
        do {
            let data = try encoder.encode(meeting)
            try data.write(to: fileURL(for: meeting.id), options: .atomic)
            unsaved.remove(meeting.id)
            return true
        } catch {
            NSLog("MeetingStore: save failed — \(error.localizedDescription)")
            noteSaveFailure(meeting, error)
            return false
        }
    }

    /// Changes the stored copy of a meeting. Everything that edits one goes
    /// through here or does the same by hand: a page, a finished recording
    /// and the notes writer can all have something to add to the same meeting
    /// in the same minute, and each must add to what the others left.
    @discardableResult
    func update(_ id: UUID, _ change: (inout Meeting) -> Void) -> Bool {
        guard let stored = meetings.first(where: { $0.id == id }) else { return false }
        var meeting = stored
        change(&meeting)
        return meeting == stored ? true : save(meeting)
    }

    /// Ticks a next step off, or back on.
    func setStep(_ step: UUID, done: Bool, in meeting: UUID) {
        update(meeting) { meeting in
            guard let index = meeting.actionItems?.firstIndex(where: { $0.id == step }) else { return }
            meeting.actionItems?[index].done = done
        }
    }

    /// Puts meetings in a folder, or, with none, takes them out of theirs.
    /// A folder is only what its meetings say it is, so an empty one is gone.
    func file(_ meetings: [Meeting], in folder: String?) {
        for meeting in meetings { update(meeting.id) { $0.folder = folder } }
    }

    /// Whether every meeting in memory is also on disk.
    var hasUnsavedMeetings: Bool { !unsaved.isEmpty }

    /// Writes again every meeting an earlier save couldn't. Returns whether
    /// all of them are on disk now.
    @discardableResult
    func retryUnsaved() -> Bool {
        // A second failure should speak up again rather than sit behind the
        // quiet period that follows the first.
        lastFailureShown = .distantPast
        for id in unsaved {
            if let meeting = meetings.first(where: { $0.id == id }) { save(meeting) } else { unsaved.remove(id) }
        }
        return unsaved.isEmpty
    }

    /// One alert per meeting that fails, and for a meeting already known to be
    /// failing no more than one every two minutes — notes save as they are
    /// typed, and a full disk must not put up an alert per keystroke.
    private func noteSaveFailure(_ meeting: Meeting, _ error: Error) {
        let firstForThisMeeting = unsaved.insert(meeting.id).inserted
        guard saveFailure == nil,
              firstForThisMeeting || Date().timeIntervalSince(lastFailureShown) > 120 else { return }
        lastFailureShown = Date()
        saveFailure = SaveFailure(meetingID: meeting.id, title: meeting.title,
                                  reason: error.localizedDescription)
    }

    func delete(_ meeting: Meeting) {
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL(for: meeting.id))
        try? fm.removeItem(at: diagnosticsURL(for: meeting.id))
        deleteAudio(for: meeting.id)
        deleteFrames(for: meeting.id)
        removeCheckpoint(for: meeting.id)
        unsaved.remove(meeting.id)
        meetings.removeAll { $0.id == meeting.id }
    }

    // MARK: - A session still recording

    /// A running session's state, rewritten every few seconds. Not `.json`,
    /// so `load` never mistakes it for a meeting.
    func checkpointURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).recovery")
    }

    /// Exists, and is locked, for as long as a session records (`SessionMarker`).
    func recordingMarkerURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).recording")
    }

    /// Where a stream's audio is written while its session runs — a container
    /// that survives the app stopping without warning. It becomes
    /// `audioURL(for:stream:)` when the session ends (`SessionAudioRecorder`).
    func recordingAudioURL(for id: UUID, stream: String) -> URL {
        directory.appendingPathComponent("\(id.uuidString).\(stream).aac")
    }

    /// Puts a running session on disk as it stands, replacing its last
    /// checkpoint. Off the main thread unless `synchronously` — which is for
    /// the moment the app is told it is about to quit.
    func writeCheckpoint(_ meeting: Meeting, synchronously: Bool = false) {
        let url = checkpointURL(for: meeting.id)
        let write = { [checkpointEncoder] in
            do {
                try checkpointEncoder.encode(meeting).write(to: url, options: .atomic)
            } catch {
                NSLog("MeetingStore: checkpoint failed — \(error.localizedDescription)")
            }
        }
        if synchronously { checkpointQueue.sync(execute: write) } else { checkpointQueue.async(execute: write) }
    }

    /// Removes a session's checkpoint — after any write still queued for it,
    /// so a late checkpoint can't bring it back.
    func removeCheckpoint(for id: UUID) {
        let url = checkpointURL(for: id)
        checkpointQueue.async { try? FileManager.default.removeItem(at: url) }
    }

    /// Returns once every checkpoint write and removal asked for so far is done.
    func flushCheckpoints() {
        checkpointQueue.sync {}
    }

    // MARK: - Meeting audio (sibling .m4a files, written only when the user
    // keeps meeting audio on; they enable "Improve transcript")

    func audioURL(for id: UUID, stream: String) -> URL {
        directory.appendingPathComponent("\(id.uuidString).\(stream).m4a")
    }

    /// Where this meeting's transcription decision trail is written. Sits next
    /// to the audio so a bug report is the files beside one meeting.
    func diagnosticsURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).diag.log")
    }

    /// The meeting's saved audio files that actually exist on disk.
    func existingAudioURLs(for id: UUID) -> (mic: URL?, system: URL?) {
        let mic = audioURL(for: id, stream: "mic")
        let system = audioURL(for: id, stream: "system")
        let fm = FileManager.default
        return (fm.fileExists(atPath: mic.path) ? mic : nil,
                fm.fileExists(atPath: system.path) ? system : nil)
    }

    func hasAudio(for id: UUID) -> Bool {
        let urls = existingAudioURLs(for: id)
        return urls.mic != nil || urls.system != nil
    }

    /// Whether a recording is still only in its working files, because there
    /// was no room to put it into its final ones. Every launch tries again.
    func hasUnfinishedAudio(for id: UUID) -> Bool {
        ["mic", "system"].contains { FileManager.default.fileExists(atPath: recordingAudioURL(for: id, stream: $0).path) }
    }

    func deleteAudio(for id: UUID) {
        let fm = FileManager.default
        for stream in ["mic", "system"] {
            try? fm.removeItem(at: audioURL(for: id, stream: stream))
            let working = recordingAudioURL(for: id, stream: stream)
            try? fm.removeItem(at: working)
            // A damaged working file kept beside its .m4a (`AudioRepackager`).
            try? fm.removeItem(at: working.appendingPathExtension("unreadable"))
        }
    }

    /// A session's audio just changed on disk; anything showing whether a
    /// meeting has audio should look again.
    func audioDidChange() {
        audioRevision &+= 1
    }

    // MARK: - Screen captures (a sibling folder of JPEGs, one per capture;
    // their text lives in the meeting's JSON)

    func framesDirectory(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).frames", isDirectory: true)
    }

    func frameURL(for id: UUID, fileName: String) -> URL {
        framesDirectory(for: id).appendingPathComponent(fileName)
    }

    func deleteFrames(for id: UUID) {
        try? FileManager.default.removeItem(at: framesDirectory(for: id))
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }
}
