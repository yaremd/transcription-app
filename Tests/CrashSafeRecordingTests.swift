import XCTest
import AVFoundation
@testable import Seal

/// A meeting must survive the app ending without Stop.
///
/// Until 2026-11 it did not. The transcript lived in memory until Stop, and
/// the audio went into a container that is only readable once closed — so a
/// crash, a force-quit or a plain ⌘Q mid-meeting left nothing but files no
/// player could open. Fifteen such sessions were found in one library, three
/// of them half an hour long. These tests pin the three things that changed:
/// the audio is playable up to the moment it was cut off, the transcript is
/// on disk every few seconds, and the next launch makes a meeting of both.
final class CrashSafeRecordingTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrashSafeRecordingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // A test may have made the folder read-only to stand in for a full disk.
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private let fm = FileManager.default

    /// A 440 Hz tone at the level speech sits at, in the 16 kHz mono the
    /// capture pipeline delivers.
    private func tone(seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { 0.3 * sin(2 * .pi * 440 * Float($0) / 16_000) }
    }

    /// Feeds `seconds` of tone to a recorder the way capture does: in tenths
    /// of a second.
    private func record(_ seconds: Double, into recorder: SessionAudioRecorder) {
        let samples = tone(seconds: seconds)
        stride(from: 0, to: samples.count, by: 1_600).forEach {
            recorder.append(Array(samples[$0..<min($0 + 1_600, samples.count)]))
        }
    }

    /// What a player gets out of an audio file: how many frames, and how loud.
    private func contents(of url: URL) throws -> (frames: Int64, rms: Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(max(file.length, 1))))
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        let power = samples.reduce(0.0) { $0 + Double($1 * $1) }
        return (Int64(buffer.frameLength), buffer.frameLength > 0 ? (power / Double(buffer.frameLength)).squareRoot() : 0)
    }

    private func size(of url: URL) -> Int {
        ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    }

    /// Waits until a file being written has stopped growing — everything the
    /// recorder was handed is on disk, which is all a crash would leave.
    private func waitUntilWritten(_ url: URL, atLeast bytes: Int = 1) async throws {
        var last = -1
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds: 100_000_000)
            let now = size(of: url)
            if now >= bytes, now == last { return }
            last = now
        }
        XCTFail("\(url.lastPathComponent) never settled (last size \(last))")
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("timed out waiting for \(what)")
    }

    private func meeting(id: UUID = UUID(), lines: Int, duration: TimeInterval, title: String = "Pilot review") -> Meeting {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return Meeting(id: id, title: title, date: start, duration: duration, language: "en",
                       lines: (0..<lines).map {
                           StoredLine(speaker: $0 % 2 == 0 ? "You" : "Others", text: "Line \($0)",
                                      at: start.addingTimeInterval(Double($0) * 10))
                       },
                       notes: "")
    }

    /// The working audio a session killed mid-recording leaves behind: a real
    /// one, taken while its recorder is still writing, with its last packet
    /// torn the way an interrupted write tears it.
    private func killedRecording(seconds: Double, at destination: URL) async throws {
        let working = root.appendingPathComponent("scratch-\(UUID().uuidString).aac")
        let recorder = try XCTUnwrap(SessionAudioRecorder(
            recordingURL: working, finalURL: working.deletingPathExtension().appendingPathExtension("m4a")))
        record(seconds, into: recorder)
        try await waitUntilWritten(working, atLeast: 2_000)
        let data = try Data(contentsOf: working)
        try data.dropLast(3).write(to: destination)
        await recorder.finish(keep: false)
    }

    private func listing() -> [String] {
        ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
    }

    // MARK: - Audio that survives being cut off

    /// The ordinary case must not have changed: Stop yields an `.m4a` holding
    /// exactly what was recorded, to the sample, and no working file.
    func testARecordingThatEndsNormallyBecomesAnM4AOfExactlyWhatWasRecorded() async throws {
        let working = root.appendingPathComponent("a.mic.aac")
        let final = root.appendingPathComponent("a.mic.m4a")
        let recorder = try XCTUnwrap(SessionAudioRecorder(recordingURL: working, finalURL: final))
        record(3, into: recorder)
        let kept = await recorder.finish(keep: true)

        XCTAssertTrue(kept)
        XCTAssertFalse(fm.fileExists(atPath: working.path), "the working file is gone once the .m4a is in place")
        XCTAssertFalse(fm.fileExists(atPath: final.appendingPathExtension("partial").path))
        let audio = try contents(of: final)
        XCTAssertEqual(audio.frames, 48_000, "3 s at 16 kHz, with neither the encoder's lead-in nor its padding")
        XCTAssertEqual(audio.rms, 0.212, accuracy: 0.02, "and it is the tone, not silence")
    }

    /// The property everything else rests on: while a session runs, its audio
    /// is in a container where every packet stands alone. If the OS ever stops
    /// choosing ADTS for `.aac`, this fails before a user's meeting does.
    func testTheWorkingFileIsAStreamingContainer() async throws {
        let working = root.appendingPathComponent("b.mic.aac")
        let recorder = try XCTUnwrap(SessionAudioRecorder(
            recordingURL: working, finalURL: root.appendingPathComponent("b.mic.m4a")))
        record(2, into: recorder)
        try await waitUntilWritten(working, atLeast: 1_000)

        let head = try Data(contentsOf: working).prefix(2)
        XCTAssertEqual(head.first, 0xFF, "an ADTS frame opens with a twelve-bit sync word")
        XCTAssertEqual((head.last ?? 0) & 0xF0, 0xF0)
        await recorder.finish(keep: false)
    }

    /// The crash itself. What is on disk while the recorder is still running
    /// is exactly what a kill leaves; it must play, nearly to the end.
    func testARecordingCutOffMidSessionStillPlays() async throws {
        let cut = root.appendingPathComponent("c.mic.aac")
        let final = root.appendingPathComponent("c.mic.m4a")
        try await killedRecording(seconds: 5, at: cut)

        XCTAssertTrue(AudioRepackager.finalize(recording: cut, as: final))
        XCTAssertFalse(fm.fileExists(atPath: cut.path))
        let audio = try contents(of: final)
        XCTAssertGreaterThan(audio.frames, 4 * 16_000, "at most the last second of a cut-off recording is lost")
        XCTAssertLessThanOrEqual(audio.frames, 5 * 16_000 + 1_024)
        XCTAssertEqual(audio.rms, 0.212, accuracy: 0.03)
    }

    /// The same, torn at every kind of place a write can stop.
    func testATornFileKeepsEveryCompletePacket() async throws {
        let whole = root.appendingPathComponent("d.aac")
        try await killedRecording(seconds: 4, at: whole)
        let data = try Data(contentsOf: whole)
        var previous: Int64 = 0
        for length in [900, 2_500, data.count / 2, data.count - 1] {
            let torn = root.appendingPathComponent("torn-\(length).aac")
            try data.prefix(length).write(to: torn)
            let out = root.appendingPathComponent("torn-\(length).m4a")
            XCTAssertTrue(AudioRepackager.finalize(recording: torn, as: out), "cut at \(length) bytes")
            let frames = try contents(of: out).frames
            XCTAssertGreaterThan(frames, previous, "more of the file kept, more sound recovered")
            previous = frames
        }
    }

    /// A working file is removed once it has become an `.m4a` — but only if
    /// all of it did. One damaged in the middle yields what could be read,
    /// and keeps its original: beyond the damage, that is the only copy.
    func testADamagedRecordingKeepsItsOriginal() async throws {
        let working = root.appendingPathComponent("g.mic.aac")
        let final = root.appendingPathComponent("g.mic.m4a")
        try await killedRecording(seconds: 30, at: working)
        var data = try Data(contentsOf: working)
        let middle = data.count / 2
        data.replaceSubrange(middle..<middle + 3_000, with: Data(count: 3_000))
        try data.write(to: working)

        XCTAssertTrue(AudioRepackager.finalize(recording: working, as: final), "what precedes the damage is kept")
        XCTAssertGreaterThan(try contents(of: final).frames, 5 * 16_000)
        XCTAssertFalse(fm.fileExists(atPath: working.path))
        XCTAssertEqual(try Data(contentsOf: working.appendingPathExtension("unreadable")), data,
                       "and the damaged original is set aside whole, not deleted")
    }

    /// The walk that decides it: frame by frame, to the last whole one.
    func testWalkingAFileCountsItsWholeFrames() async throws {
        let working = root.appendingPathComponent("h.aac")
        try await killedRecording(seconds: 4, at: working)
        let whole = AudioRepackager.wholeFrames(inADTS: working)
        XCTAssertGreaterThan(whole.frames, 50, "4 s is about 62 frames of 1024 samples")
        XCTAssertLessThan(whole.unreadBytes, 8_192, "only the frame the cut landed in is left over")

        let copied = try AudioRepackager.repackage(adts: working, asM4A: root.appendingPathComponent("h.m4a"))
        XCTAssertLessThanOrEqual(abs(copied.packets - whole.frames), 1, "Core Audio and the walk agree")
        XCTAssertEqual(AudioRepackager.wholeFrames(inADTS: root.appendingPathComponent("missing.aac")).frames, 0)
    }

    func testADiscardedRecordingLeavesNothingBehind() async throws {
        let working = root.appendingPathComponent("e.mic.aac")
        let final = root.appendingPathComponent("e.mic.m4a")
        let recorder = try XCTUnwrap(SessionAudioRecorder(recordingURL: working, finalURL: final))
        record(1, into: recorder)
        let kept = await recorder.finish(keep: false)

        XCTAssertFalse(kept)
        XCTAssertEqual(listing(), [], "no working file, no .m4a, no partial")
    }

    /// Empty files and noise are not recordings. They are removed rather than
    /// turned into an `.m4a` nothing can play — and nothing crashes on them.
    func testNothingPlayableIsRemovedNotKept() throws {
        for (name, bytes) in [("empty", Data()), ("noise", Data((0..<4_000).map { _ in UInt8.random(in: 0...255) })),
                              ("stub", Data([0xFF, 0xF1, 0x60]))] {
            let working = root.appendingPathComponent("\(name).mic.aac")
            let final = root.appendingPathComponent("\(name).mic.m4a")
            try bytes.write(to: working)
            XCTAssertFalse(AudioRepackager.finalize(recording: working, as: final), name)
            XCTAssertFalse(fm.fileExists(atPath: final.path), "\(name): no .m4a is invented")
            XCTAssertFalse(fm.fileExists(atPath: final.appendingPathExtension("partial").path), name)
        }
    }

    /// With no working file there is nothing to do, and the answer is simply
    /// whether a finished file is already there.
    func testFinalizingTwiceIsHarmless() async throws {
        let working = root.appendingPathComponent("f.mic.aac")
        let final = root.appendingPathComponent("f.mic.m4a")
        XCTAssertFalse(AudioRepackager.finalize(recording: working, as: final))
        try await killedRecording(seconds: 2, at: working)
        XCTAssertTrue(AudioRepackager.finalize(recording: working, as: final))
        let first = try contents(of: final).frames
        XCTAssertTrue(AudioRepackager.finalize(recording: working, as: final), "already finished")
        XCTAssertEqual(try contents(of: final).frames, first)
    }

    // MARK: - A session's state on disk

    func testACheckpointIsOnDiskButIsNotAMeeting() throws {
        let store = MeetingStore(directory: root)
        let running = meeting(lines: 3, duration: 42)
        store.writeCheckpoint(running)
        store.flushCheckpoints()

        let data = try Data(contentsOf: store.checkpointURL(for: running.id))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(Meeting.self, from: data), running)
        XCTAssertEqual(MeetingStore(directory: root).meetings.count, 0,
                       "a session still recording must not show up in the library")
    }

    /// Stop removes the checkpoint; a write queued a moment earlier must not
    /// put it back, or the next launch would "recover" a meeting already saved.
    func testRemovingACheckpointWinsOverAWriteQueuedBeforeIt() {
        let store = MeetingStore(directory: root)
        let running = meeting(lines: 2, duration: 10)
        for _ in 0..<20 { store.writeCheckpoint(running) }
        store.removeCheckpoint(for: running.id)
        store.flushCheckpoints()
        XCTAssertFalse(fm.fileExists(atPath: store.checkpointURL(for: running.id).path))
    }

    func testAMarkerIsHeldExactlyWhileItsSessionRuns() throws {
        let url = root.appendingPathComponent("\(UUID().uuidString).recording")
        XCTAssertFalse(SessionMarker.isHeld(at: url), "no marker, no session")

        let marker = try XCTUnwrap(SessionMarker(url: url))
        XCTAssertTrue(SessionMarker.isHeld(at: url))
        XCTAssertNil(SessionMarker(url: url), "one session, one holder")

        marker.release()
        XCTAssertFalse(SessionMarker.isHeld(at: url))
        XCTAssertFalse(fm.fileExists(atPath: url.path))

        // What a crash leaves: the file, and nobody holding it.
        fm.createFile(atPath: url.path, contents: nil)
        XCTAssertFalse(SessionMarker.isHeld(at: url))
    }

    // MARK: - A meeting the disk refuses

    /// A full disk used to lose the meeting without a word: the save failed,
    /// the log got a line, and the meeting was not even kept in the window.
    func testAMeetingTheDiskRefusesStaysInTheWindowAndSaysSo() throws {
        let store = MeetingStore(directory: root)
        let finished = meeting(lines: 4, duration: 600)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)

        XCTAssertFalse(store.save(finished))
        XCTAssertEqual(store.meetings.map(\.id), [finished.id], "still there to read, copy or export")
        XCTAssertTrue(store.hasUnsavedMeetings)
        let failure = try XCTUnwrap(store.saveFailure)
        XCTAssertEqual(failure.meetingID, finished.id)
        XCTAssertEqual(failure.title, "Pilot review")
        XCTAssertFalse(failure.reason.isEmpty)

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        XCTAssertTrue(store.retryUnsaved())
        XCTAssertFalse(store.hasUnsavedMeetings)
        XCTAssertEqual(MeetingStore(directory: root).meetings, [finished], "and now it is really on disk")
    }

    /// Notes save as they are typed. A disk that stays full must not answer
    /// every keystroke with another alert.
    func testAFailingMeetingAlertsOnceNotOncePerSave() throws {
        let store = MeetingStore(directory: root)
        var draft = meeting(lines: 1, duration: 60)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)

        store.save(draft)
        XCTAssertNotNil(store.saveFailure)
        store.saveFailure = nil                       // the user dismissed it
        for character in "typing" {
            draft.notes.append(character)
            store.save(draft)
        }
        XCTAssertNil(store.saveFailure, "the same meeting, moments later: already said")
        XCTAssertEqual(store.meetings.first?.notes, "typing", "while every edit is still kept in memory")

        store.save(meeting(lines: 1, duration: 30, title: "Another"))
        XCTAssertEqual(store.saveFailure?.title, "Another", "a different meeting failing is news")
    }

    // MARK: - The next launch

    /// The whole point. Everything a killed session leaves — its last
    /// checkpoint, its cut-off audio, its marker — becomes a meeting with a
    /// playable recording, and nothing is left lying around.
    func testASessionThatNeverReachedStopBecomesAMeeting() async throws {
        let store = MeetingStore(directory: root)
        let session = meeting(lines: 3, duration: 1_861)
        store.writeCheckpoint(session)
        store.flushCheckpoints()
        try await killedRecording(seconds: 3, at: store.recordingAudioURL(for: session.id, stream: "mic"))
        try await killedRecording(seconds: 3, at: store.recordingAudioURL(for: session.id, stream: "system"))
        fm.createFile(atPath: store.recordingMarkerURL(for: session.id).path, contents: nil)
        try Data("    0.00 session start — speed=fast language=auto keepAudio=true\n".utf8)
            .write(to: store.diagnosticsURL(for: session.id))

        let recovered = SessionRecovery.recover(in: store)

        XCTAssertEqual(recovered, [session])
        XCTAssertEqual(store.meetings, [session])
        XCTAssertEqual(MeetingStore(directory: root).meetings, [session], "saved, not just held in memory")
        let audio = store.existingAudioURLs(for: session.id)
        XCTAssertGreaterThan(try contents(of: try XCTUnwrap(audio.mic)).frames, 2 * 16_000)
        XCTAssertGreaterThan(try contents(of: try XCTUnwrap(audio.system)).frames, 2 * 16_000)
        XCTAssertEqual(listing().filter { !$0.hasSuffix(".json") && !$0.hasSuffix(".m4a") && !$0.hasSuffix(".diag.log") },
                       [], "no checkpoint, working audio or marker left behind")

        let log = try String(contentsOf: store.diagnosticsURL(for: session.id), encoding: .utf8)
        XCTAssertTrue(ProblemReport.diagnostics(fromLog: log).recovered,
                      "a problem report on this meeting says it was recovered")
        XCTAssertEqual(SessionRecovery.recover(in: store), [], "and it is recovered once")
    }

    /// Two copies of Seal can share a library (an installed build and one
    /// under development). A session one of them is recording *right now* is
    /// not a crashed session, and its files must not be touched.
    func testASessionRecordingRightNowIsLeftAlone() async throws {
        let store = MeetingStore(directory: root)
        let session = meeting(lines: 2, duration: 90)
        store.writeCheckpoint(session)
        store.flushCheckpoints()
        try await killedRecording(seconds: 2, at: store.recordingAudioURL(for: session.id, stream: "mic"))
        let marker = try XCTUnwrap(SessionMarker(url: store.recordingMarkerURL(for: session.id)))
        let before = listing()

        XCTAssertEqual(SessionRecovery.recover(in: store), [])
        XCTAssertEqual(listing(), before, "not one file moved")
        XCTAssertEqual(store.meetings, [])

        // Its process ends without Stop: now it is a session to recover.
        marker.release()
        XCTAssertEqual(SessionRecovery.recover(in: store), [session])
    }

    /// Stop saves the meeting and then clears the checkpoint. If the app ends
    /// between the two, the older checkpoint must not replace the finished
    /// meeting — which may already have lines the checkpoint never saw.
    func testAFinishedMeetingIsNotReplacedByItsOlderCheckpoint() {
        let store = MeetingStore(directory: root)
        let id = UUID()
        let finished = meeting(id: id, lines: 5, duration: 200)
        store.save(finished)
        store.writeCheckpoint(meeting(id: id, lines: 4, duration: 195))
        store.flushCheckpoints()

        XCTAssertEqual(SessionRecovery.recover(in: store), [], "nothing was lost, so nothing is announced")
        XCTAssertEqual(store.meetings, [finished])
        XCTAssertFalse(fm.fileExists(atPath: store.checkpointURL(for: id).path))
    }

    /// The other way round: a checkpoint that ran on past an earlier save is
    /// the later record, and wins.
    func testACheckpointNewerThanTheSavedMeetingWins() {
        let store = MeetingStore(directory: root)
        let id = UUID()
        store.save(meeting(id: id, lines: 2, duration: 30))
        let later = meeting(id: id, lines: 9, duration: 400)
        store.writeCheckpoint(later)
        store.flushCheckpoints()

        XCTAssertEqual(SessionRecovery.recover(in: store), [later])
        XCTAssertEqual(MeetingStore(directory: root).meetings, [later])
    }

    /// A checkpoint that can't be read is neither deleted (it may be the only
    /// record of a meeting) nor tripped over at every launch.
    func testAnUnreadableCheckpointIsSetAsideNotDeleted() throws {
        let store = MeetingStore(directory: root)
        let id = UUID()
        try Data("{ not a meeting".utf8).write(to: store.checkpointURL(for: id))

        XCTAssertEqual(SessionRecovery.recover(in: store), [])
        XCTAssertEqual(listing(), ["\(id.uuidString).recovery.unreadable"])
        XCTAssertEqual(SessionRecovery.recover(in: store), [])
        XCTAssertEqual(listing(), ["\(id.uuidString).recovery.unreadable"], "set aside once, then left in peace")
    }

    /// Recovery acts on what an unfinished session leaves and on nothing
    /// else. A library full of finished meetings — and of the unplayable
    /// leftovers older builds produced — comes through untouched.
    func testFinishedMeetingsAndOlderLeftoversAreNotTouched() throws {
        let store = MeetingStore(directory: root)
        let finished = meeting(lines: 3, duration: 300)
        store.save(finished)
        try Data("m4a".utf8).write(to: store.audioURL(for: finished.id, stream: "mic"))
        try Data("log".utf8).write(to: store.diagnosticsURL(for: finished.id))
        try fm.createDirectory(at: store.framesDirectory(for: finished.id), withIntermediateDirectories: true)
        // An old build's orphan: audio and a log, no meeting, no checkpoint.
        let orphan = UUID()
        try Data("unplayable".utf8).write(to: store.audioURL(for: orphan, stream: "mic"))
        try Data("unplayable".utf8).write(to: store.audioURL(for: orphan, stream: "system"))
        try Data("log".utf8).write(to: store.diagnosticsURL(for: orphan))
        let before = listing()

        XCTAssertEqual(SessionRecovery.recover(in: store), [])
        XCTAssertEqual(listing(), before)
        XCTAssertEqual(try Data(contentsOf: store.audioURL(for: orphan, stream: "mic")), Data("unplayable".utf8))
    }

    /// Audio cut off before anything was transcribed has no meeting to belong
    /// to. It is made playable, not thrown away — and no meeting is invented.
    func testAudioWithNoTranscriptIsMadePlayableButNoMeetingIsInvented() async throws {
        let store = MeetingStore(directory: root)
        let id = UUID()
        try await killedRecording(seconds: 2, at: store.recordingAudioURL(for: id, stream: "mic"))

        XCTAssertEqual(SessionRecovery.recover(in: store), [])
        XCTAssertEqual(store.meetings, [])
        XCTAssertEqual(listing(), ["\(id.uuidString).mic.m4a"])
        XCTAssertGreaterThan(try contents(of: store.audioURL(for: id, stream: "mic")).frames, 16_000)
    }

    // MARK: - The session itself

    #if DEBUG
    /// A running session reaches the disk on its own, within seconds, and its
    /// marker is held for as long as it runs. (The scripted session stands in
    /// for a real one: same bookkeeping, no microphone.)
    func testARunningSessionIsOnDiskWithinSecondsAndStopTidiesUp() async throws {
        let interval = AudioMonitor.checkpointInterval
        AudioMonitor.checkpointInterval = 0.25
        defer { AudioMonitor.checkpointInterval = interval }

        let store = MeetingStore(directory: root)
        let settings = AppSettings()   // read, never written: these are the host app's real preferences
        let monitor = AudioMonitor(store: store, vocabulary: VocabularyStore(), settings: settings)
        await MainActor.run { monitor.beginDemoSession() }
        let id = monitor.currentMeetingID

        try await waitUntil("the first checkpoint") { self.fm.fileExists(atPath: store.checkpointURL(for: id).path) }
        XCTAssertTrue(SessionMarker.isHeld(at: store.recordingMarkerURL(for: id)))
        XCTAssertEqual(store.meetings, [], "not in the library until it is stopped")

        // Keeps up as the meeting goes on: a later checkpoint holds more.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func checkpointedLines() -> Int {
            (try? Data(contentsOf: store.checkpointURL(for: id)))
                .flatMap { try? decoder.decode(Meeting.self, from: $0) }?.lines.count ?? 0
        }
        try await waitUntil("a second line to be checkpointed") { checkpointedLines() >= 2 }
        if settings.keepAudio {
            for stream in ["mic", "system"] {
                try await waitUntilWritten(store.recordingAudioURL(for: id, stream: stream), atLeast: 500)
            }
            XCTAssertFalse(store.hasAudio(for: id), "while it runs, the audio is in its working files only")
        }

        let revision = store.audioRevision
        await MainActor.run { monitor.stop() }
        XCTAssertEqual(store.meetings.map(\.id), [id], "Stop saves the meeting")
        await monitor.settling?.value
        store.flushCheckpoints()
        XCTAssertFalse(fm.fileExists(atPath: store.checkpointURL(for: id).path), "and the checkpoint goes")
        XCTAssertFalse(SessionMarker.isHeld(at: store.recordingMarkerURL(for: id)))
        if settings.keepAudio {
            // Once the session has settled, the audio is where every reader looks for it.
            let audio = store.existingAudioURLs(for: id)
            XCTAssertGreaterThan(try contents(of: try XCTUnwrap(audio.mic)).frames, 16_000)
            XCTAssertGreaterThan(try contents(of: try XCTUnwrap(audio.system)).frames, 16_000)
            XCTAssertGreaterThan(store.audioRevision, revision, "and views asking whether there is audio are told to look again")
        }
        XCTAssertEqual(listing().filter { $0.hasSuffix(".aac") || $0.hasSuffix(".recording") || $0.hasSuffix(".partial") }, [])
        XCTAssertEqual(SessionRecovery.recover(in: store), [], "a session that was stopped is not one to recover")
    }
    #endif

    /// Quit stops a recording and then waits for its last words. `drain` is
    /// what it waits on: it must not return before the final pass has reported.
    func testDrainingAStreamWaitsForItsLastWords() async throws {
        let committed = expectation(description: "the final pass reported")
        let stream = TranscriptionStream(label: "You") { _, _ in
            try? await Task.sleep(nanoseconds: 300_000_000)   // a decode takes a while
            return "the last thing said"
        }
        var texts: [String] = []
        stream.onCommit = { _, text, _ in
            if let text { texts.append(text) }
            committed.fulfill()
        }
        let speech = tone(seconds: 1.5)
        stride(from: 0, to: speech.count, by: 1_600).forEach {
            stream.append(Array(speech[$0..<min($0 + 1_600, speech.count)]))
        }

        stream.flush()
        await stream.drain()
        XCTAssertEqual(texts, ["the last thing said"], "already reported when drain returns")
        await fulfillment(of: [committed], timeout: 2)
    }

    // MARK: - Hearing about it

    /// Seal has no telemetry. A recovered meeting saying so in its problem
    /// report is the only way a crash mid-meeting is ever heard about.
    func testARecoveredMeetingSaysSoInItsProblemReport() {
        let log = """
            0.00 session start — speed=fast language=auto keepAudio=true
          412.10 [You] commit #40 buffered=2.0s voiced=1.1s -> 1.6s to decode
                 recovered at launch — the session never reached Stop; 38 line(s), 410 s
        """
        let diagnostics = ProblemReport.diagnostics(fromLog: log)
        XCTAssertTrue(diagnostics.recovered)
        XCTAssertFalse(ProblemReport.diagnostics(fromLog: "    0.00 session start — speed=fast").recovered)

        let text = ProblemReport.text(description: "", meeting: meeting(lines: 38, duration: 410),
                                      diagnostics: diagnostics,
                                      environment: .init(appVersion: "1.6", build: "31", system: "macOS",
                                                         hardware: "Mac", memoryGB: 16),
                                      attachingLog: false)
        XCTAssertTrue(text.contains("Recovered"), text)
    }
}
