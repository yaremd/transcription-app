import AVFoundation
import CryptoKit
import XCTest
@testable import Seal

#if DEBUG
/// A recording keeps the sound from its first second, whatever the speech
/// model is doing, and the words follow.
///
/// Until 2026-12 it waited for the model first. That is a second on most days,
/// but macOS clears the prepared copy of the model away when the disk runs
/// full, and then it is a minute and a half: 7 of 97 recordings on one Mac had
/// lost that much of their beginning. These tests play the microphone, the
/// call and the model themselves.
@MainActor
final class RecordFromTheFirstSecondTests: XCTestCase {
    private var root: URL!
    private var store: MeetingStore!
    private var settings: AppSettings!
    private var model: StandInModel!
    private var monitor: AudioMonitor!
    private var pitch = 200
    private let retryInterval = AudioMonitor.modelRetryInterval
    private let checkpointInterval = AudioMonitor.checkpointInterval

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecordFromTheFirstSecondTests-\(UUID().uuidString)", isDirectory: true)
        store = MeetingStore(directory: root)
        let name = root.lastPathComponent
        settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        model = StandInModel()
        monitor = AudioMonitor(store: store, vocabulary: VocabularyStore(), settings: settings, transcriber: model)
        monitor.isRehearsal = true
        AudioMonitor.checkpointInterval = 0.1
    }

    override func tearDown() async throws {
        AudioMonitor.modelRetryInterval = retryInterval
        AudioMonitor.checkpointInterval = checkpointInterval
        if monitor.isRunning { monitor.discard() }
        await model.becomeReady()   // nothing may be left waiting
        await monitor.settling?.value
        store.flushCheckpoints()
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private func until(_ what: String, timeout: TimeInterval = 10, line: UInt = #line,
                       _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out waiting for \(what)", line: line)
    }

    private func record() async throws {
        monitor.start()
        XCTAssertTrue(monitor.isRunning)
        try await until("the recording to begin") { monitor.isHoldingRecordingActivity }
    }

    private func play(_ sound: [Float], on side: CaptureTimeline.Side) {
        stride(from: 0, to: sound.count, by: 1_600).forEach {
            let piece = Array(sound[$0..<min($0 + 1_600, sound.count)])
            monitor.hear(piece, from: side)
            monitor.hear([Float](repeating: 0, count: piece.count), from: side == .call ? .microphone : .call)
        }
    }

    /// A sentence, and the second of quiet after it that ends an utterance.
    /// 2.2 seconds.
    private func sound(of sentence: String) async -> [Float] {
        pitch += 10
        await model.learn(sentence, at: pitch)
        return StandInModel.tone(at: pitch, seconds: 1.2) + [Float](repeating: 0, count: 16_000)
    }

    /// Said on one side, with the other side quiet.
    private func say(_ sentence: String, on side: CaptureTimeline.Side = .microphone) async {
        play(await sound(of: sentence), on: side)
    }

    private var said: [String] { monitor.transcript.map { "\($0.speaker): \($0.text)" } }
    private func saved(_ id: UUID) -> Meeting? { store.meetings.first { $0.id == id } }

    private func seconds(of url: URL?) throws -> Double {
        let file = try AVAudioFile(forReading: XCTUnwrap(url))
        return Double(file.length) / file.fileFormat.sampleRate
    }

    // MARK: - While it records

    func testWhatIsSaidBeforeTheModelIsReadyIsWrittenDownInOrder() async throws {
        try await record()
        await say("Shall we start?")
        await say("Yes, go ahead.", on: .call)
        await say("The lease is up in May.")
        XCTAssertEqual(said, [], "nobody can write it down yet")

        await model.becomeReady()
        try await until("the words to catch up") { said.count == 3 }
        XCTAssertEqual(said, ["You: Shall we start?", "Others: Yes, go ahead.", "You: The lease is up in May."])
        XCTAssertEqual(monitor.transcript.map(\.startOffset), [0, 2.2, 4.4].map { max(0, $0) }, accuracy: 0.35,
                       "each at the moment it was said, not when it was written down")
        let tooEarly = await model.askedTooEarly
        XCTAssertEqual(tooEarly, 0)
    }

    func testTheSoundIsKeptFromTheStart() async throws {
        try await record()
        let id = monitor.currentMeetingID
        for sentence in ["One.", "Two.", "Three."] { await say(sentence) }
        await model.becomeReady()
        try await until("the words to catch up") { !said.isEmpty }
        await say("Four.")
        monitor.stop()
        await monitor.settling?.value
        XCTAssertEqual(try seconds(of: store.existingAudioURLs(for: id).mic), 8.8, accuracy: 0.2)
        XCTAssertEqual(try seconds(of: store.existingAudioURLs(for: id).system), 8.8, accuracy: 0.2)
    }

    /// A preview of the sentence being said right now would only hold up the
    /// ones that wait. Once they are written down, it is back.
    func testThePreviewWaitsForTheRest() async throws {
        try await record()
        await say("One.")
        await say("Two.")
        await model.becomeReady()
        try await until("the words to catch up") { said == ["You: One. Two."] }
        var modes = await model.heard.map(\.mode)
        XCTAssertEqual(modes, [.final, .final])

        await say("Three.")
        try await until("the next words") { said == ["You: One. Two. Three."] }
        modes = await model.heard.map(\.mode)
        XCTAssertTrue(modes.contains(.live))
    }

    func testTheLanguageCanBeChosenWhileItWaits() async throws {
        try await record()
        monitor.language = .ukrainian
        await model.becomeReady()
        try await until("the model to be told") { await model.language == "uk" }
    }

    func testAModelThatWontLoadIsTriedAgain() async throws {
        AudioMonitor.modelRetryInterval = 0.2
        await model.fail(times: 3)
        try await record()
        await say("Can you hear me?")
        try await until("the page to say so") { monitor.errorMessage?.contains("Seal is recording and keeps trying") == true }
        XCTAssertTrue(monitor.isRunning)
        XCTAssertTrue(monitor.textIsLate)
        XCTAssertEqual(monitor.errorMessage?.components(separatedBy: "\n").count, 1, "said once, however often it is tried")

        await model.becomeReady()
        try await until("the words") { said == ["You: Can you hear me?"] }
        XCTAssertNil(monitor.errorMessage, "and taken back")
        XCTAssertFalse(monitor.textIsLate)
    }

    // MARK: - After Stop

    func testStoppingBeforeTheModelIsReadyLosesNothing() async throws {
        try await record()
        let id = monitor.currentMeetingID
        await say("Send me the contract.", on: .call)
        await say("Today.")
        monitor.stop()
        XCTAssertEqual(monitor.finishedMeetingID, id, "there is a meeting to open at once")
        XCTAssertFalse(monitor.isFinishing)
        XCTAssertEqual(saved(id)?.unwritten, true)
        XCTAssertEqual(saved(id)?.lines, [])
        let words = try XCTUnwrap(monitor.lastWords(of: id))

        await model.becomeReady()
        await words.value
        XCTAssertEqual(saved(id)?.lines.map(\.text), ["Send me the contract.", "Today."])
        XCTAssertNil(saved(id)?.unwritten)
        XCTAssertNil(monitor.lastWords(of: id), "nothing left to wait for")
        XCTAssertNil(monitor.noticeMessage)
        try await until("the model to be let go") { await model.events.last == "end" }
        XCTAssertFalse(monitor.needsSpeechModel)
    }

    func testStoppingWhileTheWordsCatchUpLosesNothing() async throws {
        await model.takeTime(0.15)
        try await record()
        let id = monitor.currentMeetingID
        for sentence in ["One.", "Two.", "Three.", "Four.", "Five."] { await say(sentence) }
        await model.becomeReady()
        try await until("the first of them") { !said.isEmpty }
        monitor.stop()
        XCTAssertEqual(saved(id)?.unwritten, true, "some are still missing")
        await monitor.lastWords(of: id)?.value
        XCTAssertEqual(saved(id)?.lines.map(\.text), ["One. Two. Three. Four. Five."])
        XCTAssertNil(saved(id)?.unwritten)
    }

    func testNothingSaidBeforeTheModelIsReadySavesNothing() async throws {
        try await record()
        play([Float](repeating: 0, count: 48_000), on: .microphone)
        monitor.stop()
        try await until("the notice") { monitor.noticeMessage != nil }
        XCTAssertNil(monitor.finishedMeetingID)
        XCTAssertEqual(store.meetings, [])
    }

    /// A door, a cough: something was heard, and there were no words in it.
    func testANoiseIsNoMeetingOnceTheModelHasHeardIt() async throws {
        try await record()
        let id = monitor.currentMeetingID
        await say("")
        monitor.stop()
        XCTAssertNotNil(saved(id), "it could have been anything")
        let words = monitor.lastWords(of: id)
        await model.becomeReady()
        await words?.value
        XCTAssertEqual(store.meetings, [])
        XCTAssertNotNil(monitor.noticeMessage)
    }

    func testANoiseWithNotesStaysAMeeting() async throws {
        try await record()
        let id = monitor.currentMeetingID
        monitor.addNoteBlock("call Dana about the lease")
        await say("")
        monitor.stop()
        let words = monitor.lastWords(of: id)
        await model.becomeReady()
        await words?.value
        XCTAssertEqual(saved(id)?.noteBlocks?.map(\.text), ["call Dana about the lease"])
        XCTAssertNil(saved(id)?.unwritten)
    }

    func testDiscardLeavesNothing() async throws {
        try await record()
        await say("Forget it.")
        monitor.discard()
        await monitor.settling?.value
        await model.becomeReady()
        try await until("the model to be let go") { await model.events.last == "end" }
        XCTAssertEqual(store.meetings, [])
        XCTAssertEqual(said, [])
        let heard = await model.heard.count
        XCTAssertEqual(heard, 0)
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(left.filter { !$0.hasSuffix(".diag.log") }, [])
    }

    func testAMeetingDeletedBeforeItsWordsStaysDeleted() async throws {
        try await record()
        let id = monitor.currentMeetingID
        for sentence in ["One.", "Two.", "Three."] { await say(sentence) }
        monitor.stop()
        let words = monitor.lastWords(of: id)
        store.delete(try XCTUnwrap(saved(id)))
        await model.becomeReady()
        await words?.value
        XCTAssertEqual(store.meetings, [])
    }

    func testTheNextRecordingWaitsItsTurnForTheModel() async throws {
        try await record()
        let first = monitor.currentMeetingID
        await say("This is the first one.")
        monitor.stop()
        monitor.resetFinishedSession()
        try await record()
        let second = monitor.currentMeetingID
        XCTAssertNotEqual(first, second)
        await say("This is the second one.", on: .call)
        XCTAssertEqual(said, [])

        await model.becomeReady()
        try await until("both") { !said.isEmpty }
        XCTAssertEqual(said, ["Others: This is the second one."])
        XCTAssertEqual(saved(first)?.lines.map(\.text), ["This is the first one."])
        XCTAssertNil(saved(first)?.unwritten)
        let events = await model.events
        XCTAssertEqual(events, ["begin", "load", "warm", "end", "begin", "load", "warm"],
                       "the model is never two recordings' at once")
        monitor.stop()
        XCTAssertEqual(saved(second)?.lines.map(\.text), ["This is the second one."])
    }

    // MARK: - When Seal doesn't stay to see it

    func testQuittingLeavesTheWordsToTheSound() async throws {
        try await record()
        let id = monitor.currentMeetingID
        await say("One more thing.")
        monitor.stop()
        XCTAssertFalse(monitor.hasWordsOnlyInMemory)
        monitor.stopWaitingForWords()
        await monitor.settling?.value   // at once, not when the model is ready
        let words = saved(id)
        XCTAssertEqual(words?.unwritten, true)
        XCTAssertTrue(store.hasAudio(for: id))
        let heard = await model.heard.count
        XCTAssertEqual(heard, 0)
    }

    /// Written down later, from what was saved, the meeting is the one it
    /// would have been: every line, in its place.
    func testTheSoundIsWrittenDownTheWayItWasRecorded() async throws {
        try await record()
        let id = monitor.currentMeetingID
        await say("The bakery wants the small room.", on: .call)
        await say("From when?")
        await say("From February.", on: .call)
        await say("Agreed.")
        monitor.stop()
        monitor.stopWaitingForWords()
        await monitor.settling?.value
        let meeting = try XCTUnwrap(saved(id))
        XCTAssertEqual(meeting.lines, [])

        await model.becomeReady()
        let log = DiagnosticsLog(url: store.diagnosticsURL(for: id), continuing: true)
        let lines = try await LateWords.write(meeting, from: store.existingAudioURLs(for: id), names: [], candidates: [],
                                              model: model, log: log)
        XCTAssertEqual(lines.map { "\($0.speaker): \($0.text)" },
                       ["Others: The bakery wants the small room.", "You: From when?", "Others: From February.", "You: Agreed."])
        XCTAssertEqual(lines.compactMap(\.start), [0, 2.2, 4.4, 6.6], accuracy: 0.35)
        XCTAssertEqual(lines.compactMap { $0.at?.timeIntervalSince(meeting.date) }, lines.compactMap(\.start), accuracy: 0.01)
        let heard = await model.heard
        XCTAssertTrue(heard.allSatisfy { $0.mode == .final }, "nobody is there to watch a preview")
    }

    func testWithoutTheSoundTheWordsAreWaitedFor() async throws {
        settings.keepAudio = false
        try await record()
        let id = monitor.currentMeetingID
        await say("One more thing.")
        monitor.stop()
        XCTAssertTrue(monitor.hasWordsOnlyInMemory)
        monitor.stopWaitingForWords()
        let words = monitor.lastWords(of: id)
        await model.becomeReady()
        await words?.value
        XCTAssertEqual(saved(id)?.lines.map(\.text), ["One more thing."])
        XCTAssertFalse(monitor.hasWordsOnlyInMemory)
    }

    /// The app ends while the words still wait. What is on disk at that
    /// moment has to be enough for the next launch.
    func testACrashBeforeTheModelIsReadyLeavesAMeetingToFinish() async throws {
        try await record()
        let id = monitor.currentMeetingID
        for _ in 0..<8 { await say("Remember the deposit.") }
        try await until("the checkpoint") { checkpoint(id)?.unwritten == true }
        let working = store.recordingAudioURL(for: id, stream: "mic")
        try await until("the sound") { ((try? Data(contentsOf: working))?.count ?? 0) > 2_000 }

        let after = try afterACrash()
        XCTAssertEqual(SessionRecovery.recover(in: after).map(\.id), [id])
        XCTAssertEqual(after.meetings.first?.unwritten, true)
        XCTAssertTrue(after.hasAudio(for: id))
    }

    func testACrashAfterTheWordsCaughtUpOwesNothing() async throws {
        try await record()
        let id = monitor.currentMeetingID
        await say("Remember the deposit.")
        await model.becomeReady()
        try await until("the checkpoint") { checkpoint(id).map { $0.unwritten == nil && !$0.lines.isEmpty } == true }
        let after = try afterACrash()
        XCTAssertNil(SessionRecovery.recover(in: after).first?.unwritten)
        XCTAssertEqual(after.meetings.first?.lines.map(\.text), ["Remember the deposit."])
    }

    func testACrashWithoutTheSoundLeavesNothingToFinish() async throws {
        settings.keepAudio = false
        try await record()
        let id = monitor.currentMeetingID
        await say("Remember the deposit.")
        try await until("the checkpoint") { checkpoint(id)?.unwritten == true }
        let after = try afterACrash()
        XCTAssertEqual(SessionRecovery.recover(in: after), [], "no words, no sound, nothing typed")
        XCTAssertEqual(after.meetings, [])
    }

    private func checkpoint(_ id: UUID) -> Meeting? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: store.checkpointURL(for: id))).flatMap { try? decoder.decode(Meeting.self, from: $0) }
    }

    /// The library as the next launch would find it if the app ended now.
    private func afterACrash() throws -> MeetingStore {
        let copy = root.appendingPathComponent("after", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where name != "after" {
            try FileManager.default.copyItem(at: root.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        }
        return MeetingStore(directory: copy)
    }

    // MARK: - When macOS has cleared the prepared model away

    func testAModelThatWasClearedAwayIsPreparedAgain() async throws {
        await model.becomeReady()
        await monitor.prepareModelAgain { true }
        XCTAssertFalse(monitor.needsSpeechModel, "it is still there")

        await model.clearAway()
        await monitor.prepareModelAgain { false }
        XCTAssertFalse(monitor.needsSpeechModel, "it would only be cleared away again")

        await monitor.prepareModelAgain { true }
        try await until("it") { await model.events == ["load"] }
        try await until("the end of it") { !monitor.needsSpeechModel }

        await model.clearAway()
        await monitor.prepareModelAgain { true }
        XCTAssertFalse(monitor.needsSpeechModel, "not twice within the hour")
    }

    func testARecordingComesBeforePreparingAgain() async throws {
        try await record()
        await model.becomeReady()
        await model.clearAway()
        try await until("the model to be the recording's") { await model.events == ["begin", "load", "warm"] }
        await monitor.prepareModelAgain { true }
        try await Task.sleep(nanoseconds: 50_000_000)
        let events = await model.events
        XCTAssertEqual(events, ["begin", "load", "warm"])
    }

    /// Pressing Record in the middle of it is as slow as the rest of it takes,
    /// and loses nothing.
    func testRecordingWhileItIsPreparedAgain() async throws {
        await model.clearAway()
        await monitor.prepareModelAgain { true }
        try await record()
        await say("Are you there?")
        XCTAssertEqual(said, [])
        await model.becomeReady()
        try await until("the words") { said == ["You: Are you there?"] }
        let events = await model.events
        XCTAssertEqual(events, ["load", "begin", "load", "warm"])
    }

    func testFilesThatWereThereAreMissed() throws {
        let caches = root.appendingPathComponent("caches", isDirectory: true)
        let model = caches.appendingPathComponent("26B131/ABCD/EF.bundle/H16S.bundle/main", isDirectory: true)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        let files = ["model.anehash", "program.bnnsir"].map { model.appendingPathComponent($0) }
        for file in files { try Data("prepared".utf8).write(to: file) }

        let prepared = PreparedModel(in: caches)
        XCTAssertFalse(prepared.isGone)
        try Data("another model".utf8).write(to: caches.appendingPathComponent("26B131/other"))
        XCTAssertFalse(prepared.isGone, "more is no loss")
        try FileManager.default.removeItem(at: files[1])
        XCTAssertTrue(prepared.isGone, "one of them is enough")
        XCTAssertFalse(PreparedModel(in: caches).isGone, "it isn't missed for ever")

        XCTAssertFalse(PreparedModel(in: root.appendingPathComponent("nothing")).isGone, "nothing was there to be missed")
        XCTAssertFalse(PreparedModel(in: nil).isGone)
    }

    // MARK: - Writing it down from the sound

    private func jobs() -> MeetingJobs {
        let entitlements = EntitlementService(fileURL: root.appendingPathComponent("entitlement.json"),
                                              macKey: SymmetricKey(size: .bits256)) { Date() }
        return MeetingJobs(store: store, settings: settings, vocabulary: VocabularyStore(), entitlements: entitlements,
                           staged: false, speechModel: { [model] in model! })
    }

    /// A meeting that was left to its sound, if it has any.
    private func unwritten(_ sound: [Float] = [], lines: [StoredLine] = []) throws -> UUID {
        let meeting = Meeting(id: UUID(), title: Meeting.defaultTitle, date: Date(), duration: 40, language: "auto",
                              lines: lines, notes: "", unwritten: true)
        store.save(meeting)
        guard !sound.isEmpty else { return meeting.id }
        let file = try AVAudioFile(forWriting: store.audioURL(for: meeting.id, stream: "mic"),
                                   settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(sound.count)))
        buffer.frameLength = buffer.frameCapacity
        for (index, sample) in sound.enumerated() { buffer.floatChannelData?[0][index] = sample }
        try file.write(from: buffer)
        return meeting.id
    }

    func testTheNextLaunchWritesTheWordsDown() async throws {
        let first = try unwritten(await sound(of: "What was said.")), second = try unwritten(await sound(of: "And this."))
        await model.becomeReady()
        await model.takeTime(0.05)
        let jobs = jobs()
        var recording = true
        jobs.getMissingWords(whenever: { !recording })
        jobs.getMissingWords(whenever: { !recording })   // the window was opened again
        try await Task.sleep(nanoseconds: 200_000_000)
        var events = await model.events
        XCTAssertEqual(events, [], "not while a recording needs the model")
        recording = false
        try await until("both") { [first, second].allSatisfy { saved($0)?.unwritten == nil } }
        XCTAssertEqual(saved(first)?.lines.map(\.text), ["What was said."])
        XCTAssertEqual(saved(second)?.lines.map(\.text), ["And this."])
        events = await model.events
        XCTAssertEqual(events, ["begin", "load", "warm", "begin", "load", "warm"], "each once, one after the other")
    }

    func testAModelThatWontLoadLeavesTheMeetingAsItWas() async throws {
        let id = try unwritten(await sound(of: ""))   // somebody mumbled
        await model.becomeReady()
        await model.fail(times: 1)
        let jobs = jobs()
        jobs.attend(to: id)
        try await until("the problem") { jobs.problem(.words, for: id) != nil }
        XCTAssertEqual(jobs.problem(.words, for: id), "The speech model couldn’t be loaded, so this recording has no text yet. "
                       + "Its sound is saved. The Internet connection appears to be offline.")
        XCTAssertEqual(saved(id)?.unwritten, true)

        jobs.attend(to: id)   // "Try again"
        try await until("another try") { saved(id)?.unwritten == nil }
        XCTAssertNil(jobs.problem(.words, for: id))
        XCTAssertEqual(saved(id)?.lines, [], "nothing could be made out, and it won't be tried for ever")
    }

    func testAMeetingWithNothingToWriteDownStopsWaiting() async throws {
        let line = StoredLine(speaker: "You", text: "This much was written down.", at: Date())
        let soundless = try unwritten(lines: [line]), silent = try unwritten([Float](repeating: 0, count: 48_000), lines: [line])
        let jobs = jobs()
        jobs.getMissingWords(whenever: { true })
        try await until("both") { [soundless, silent].allSatisfy { saved($0)?.unwritten == nil } }
        XCTAssertEqual(saved(soundless)?.lines, [line])
        XCTAssertEqual(saved(silent)?.lines, [line])
        let events = await model.events
        XCTAssertEqual(events, [], "no reason to load a model")
    }

    func testSoundThatIsntFinishedIsNotGivenUpOn() async throws {
        let id = try unwritten()
        try Data("sound".utf8).write(to: store.recordingAudioURL(for: id, stream: "mic"))
        let jobs = jobs()
        jobs.attend(to: id)
        try await until("the problem") { jobs.problem(.words, for: id) != nil }
        XCTAssertEqual(saved(id)?.unwritten, true)
    }

    // MARK: - The parts

    func testTheGate() async {
        let gate = SpeechGate()
        async let passed = gate.pass()
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertFalse(gate.isOpen)
        gate.open()
        let first = await passed, second = await gate.pass()
        XCTAssertTrue(first && second)
        gate.abandon()
        let third = await gate.pass()
        XCTAssertFalse(third, "also once it was open")
        gate.open()
        XCTAssertTrue(gate.isAbandoned, "for good")
    }

    /// The mic's echo of the call is known by when it was said. With the model
    /// late, everything is written down in the same few seconds.
    func testTheEchoIsMatchedByWhenItWasSaid() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ seconds: TimeInterval) -> UtteranceTiming {
            UtteranceTiming(start: start + seconds, end: start + seconds + 2, startOffset: seconds, endOffset: seconds + 2)
        }
        let words = "let us talk about the lease"
        var conversation = Conversation()
        XCTAssertTrue(conversation.add(speaker: "Others", isYou: false, text: words, timing: at(10)))
        XCTAssertFalse(conversation.add(speaker: "You", isYou: true, text: words, timing: at(10.5)), "its echo")
        XCTAssertTrue(conversation.add(speaker: "You", isYou: true, text: words, timing: at(60)), "really said")
        XCTAssertEqual(conversation.lines.map(\.speaker), ["Others", "You"])

        // The other way round: the echo is written down first.
        conversation = Conversation()
        XCTAssertTrue(conversation.add(speaker: "You", isYou: true, text: words, timing: at(10.5)))
        XCTAssertTrue(conversation.add(speaker: "You", isYou: true, text: "and the deposit", timing: at(13)))
        XCTAssertTrue(conversation.add(speaker: "Others", isYou: false, text: words, timing: at(10)))
        XCTAssertEqual(conversation.lines.map { "\($0.speaker): \($0.text)" }, ["Others: \(words)", "You: and the deposit"])
    }

    /// The page that waits for the first words can be left and come back to.
    func testWhatWasHeardStaysHeardUntilTheNextRecording() {
        let levels = AudioLevels()
        levels.mic = 0.05
        levels.system = 0.4
        levels.system = 0
        XCTAssertFalse(levels.heardMic, "a quiet room is not a voice")
        XCTAssertTrue(levels.heardCall)
        levels.begin()
        XCTAssertFalse(levels.heardCall)
    }

    func testTheProblemReportSaysHowLongTheModelTook() {
        let d = ProblemReport.diagnostics(fromLog: """
                0.00 session start — speed=fast language=auto keepAudio=true
                0.31 speech model ERROR: The Internet connection appears to be offline.
               92.40 speech model ready after 92.4s
            """)
        XCTAssertEqual(d.modelReadySeconds ?? 0, 92.4, accuracy: 0.01)
        XCTAssertEqual(d.modelErrors, 1)
    }

    func testABlankMeetingIsOneNobodyWouldMiss() {
        var meeting = Meeting(id: UUID(), title: Meeting.defaultTitle, date: Date(), duration: 5, language: "auto",
                              lines: [], notes: "")
        XCTAssertTrue(meeting.isBlank)
        meeting.title = "Weekly"
        XCTAssertFalse(meeting.isBlank, "somebody named it")
        meeting.calendarTitle = "Weekly"
        XCTAssertTrue(meeting.isBlank, "the calendar did")
        meeting.noteBlocks = [NoteBlock(text: "ask about the lease", at: Date())]
        XCTAssertFalse(meeting.isBlank)
    }
}

/// Stands in for the speech model. It is ready when a test says so, and knows
/// every sentence by the pitch it is "said" at.
actor StandInModel: SpeechModel {
    struct Offline: LocalizedError { var errorDescription: String? { "The Internet connection appears to be offline." } }

    private var sentences: [Int: String] = [:]
    private var ready = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var failures = 0
    private var decodeTime = 0.0

    /// What was asked of it, in order.
    private(set) var events: [String] = []
    private(set) var heard: [(source: String, mode: TranscribeMode)] = []
    /// Words handed over before it could take them: the real model would have
    /// dropped them without a word.
    private(set) var askedTooEarly = 0
    private(set) var language: String?

    func learn(_ sentence: String, at pitch: Int) { sentences[pitch] = sentence }
    func fail(times: Int) { failures = times }
    func takeTime(_ seconds: Double) { decodeTime = seconds }
    func becomeReady() {
        ready = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func load(candidates: [String]) async throws {
        if failures > 0 {
            failures -= 1
            throw Offline()
        }
        events.append("load")
        // Preparing it again takes as long as it takes.
        if isClearedAway, !ready { await withCheckedContinuation { waiting.append($0) } }
        isClearedAway = false
    }

    func warmUp() async throws {
        if !ready { await withCheckedContinuation { waiting.append($0) } }
        events.append("warm")
    }

    func releaseIfIdle(minIdle: TimeInterval) {}
    private(set) var isClearedAway = false
    func clearAway() { isClearedAway = true }
    func beginSession() { events.append("begin") }
    func endSession() { events.append("end") }
    func setLanguagePolicy(forced: String?, allowed: [String]) { language = forced }
    func setVocabulary(_ terms: [String]) {}
    func setDiagnostics(_ sink: (@Sendable (String) -> Void)?) {}

    func transcribe(_ samples: [Float], source: String, mode: TranscribeMode) async -> String {
        guard ready else {
            askedTooEarly += 1
            return ""
        }
        heard.append((source, mode))
        if decodeTime > 0 { try? await Task.sleep(nanoseconds: UInt64(decodeTime * 1_000_000_000)) }
        return sentences[Self.pitch(of: samples)] ?? "(\(Self.pitch(of: samples)) Hz)"
    }

    static func tone(at pitch: Int, seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { 0.3 * sin(2 * .pi * Float(pitch) * Float($0) / 16_000) }
    }

    private static func pitch(of samples: [Float]) -> Int {
        guard let first = samples.firstIndex(where: { abs($0) > 0.05 }),
              let last = samples.lastIndex(where: { abs($0) > 0.05 }), last > first else { return 0 }
        let crossings = zip(samples[first...last], samples[(first + 1)...last]).filter { ($0 >= 0) != ($1 >= 0) }.count
        let hertz = Double(crossings) / 2 / (Double(last - first) / 16_000)
        return Int((hertz / 10).rounded()) * 10
    }
}

private func XCTAssertEqual(_ values: [TimeInterval], _ expected: [TimeInterval], accuracy: TimeInterval,
                            _ message: String = "", line: UInt = #line) {
    XCTAssertEqual(values.count, expected.count, message, line: line)
    for (value, expected) in zip(values, expected) {
        XCTAssertEqual(value, expected, accuracy: accuracy, message, line: line)
    }
}
#endif
