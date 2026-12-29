import Foundation
import Combine
import AppKit

struct TranscriptLine: Identifiable {
    var id = UUID()
    let speaker: String
    /// The utterances making up this turn, in speaking order. Kept apart so an
    /// echo ghost can be pulled back out of a merged turn without taking the
    /// rest of the turn with it.
    var fragments: [String]
    /// When the speech started, from the capture stream's own audio clock —
    /// not when transcription finished. This is what orders the mic and system
    /// streams against each other, and the anchor notes link to.
    let at: Date
    /// When the speech ended; decides whether the speaker's next utterance
    /// continues this turn or starts a new one.
    var end: Date
    /// The turn's span in its stream's saved audio, in seconds — from the
    /// first fragment's onset to the last one's end. Carried into StoredLine
    /// so speaker identification can match the audio back to these words.
    var startOffset: TimeInterval
    var endOffset: TimeInterval

    var text: String { fragments.joined(separator: " ") }
}

extension Array where Element == TranscriptLine {
    /// Places an utterance where it was spoken and returns the id of the line
    /// it landed in.
    ///
    /// Two jobs the live path used to do neither of. Order comes from the
    /// audio clock rather than from decode-completion order — the mic and
    /// system streams transcribe independently, so a long utterance routinely
    /// finishes after a short one that came later, and appending as results
    /// arrived put replies ahead of the lines they answered. And an utterance
    /// that simply continues the speaker's turn (the stream cuts one at every
    /// 0.85 s pause) is merged into it, so a paragraph reads as a paragraph
    /// instead of nine consecutive one-line turns — up to `characterCap`,
    /// past which a barely-pausing speaker starts a fresh one.
    mutating func place(speaker: String, text: String, timing: UtteranceTiming,
                        mergeGap: TimeInterval, characterCap: Int) -> UUID {
        // Usually an append: the scan starts at the end and stops at the first
        // line no later than this one.
        let insertAt = (lastIndex { $0.at <= timing.start }).map { $0 + 1 } ?? 0
        let previous = insertAt - 1
        if previous >= 0, previous < count,
           self[previous].speaker == speaker,
           timing.start.timeIntervalSince(self[previous].end) <= mergeGap,
           self[previous].text.count < characterCap {
            self[previous].fragments.append(text)
            self[previous].end = Swift.max(self[previous].end, timing.end)
            self[previous].endOffset = Swift.max(self[previous].endOffset, timing.endOffset)
            return self[previous].id
        }
        let line = TranscriptLine(speaker: speaker, fragments: [text],
                                  at: timing.start, end: timing.end,
                                  startOffset: timing.startOffset, endOffset: timing.endOffset)
        insert(line, at: insertAt)
        return line.id
    }
}

enum TranscriptLanguage: String, CaseIterable, Identifiable {
    case ukrainian
    case english
    case auto

    var id: String { rawValue }

    /// ISO code Whisper expects; nil = auto-detect.
    var code: String? {
        switch self {
        case .ukrainian: return "uk"
        case .english: return "en"
        case .auto: return nil
        }
    }

    /// Languages auto-detect may choose between. Left unrestricted, Whisper
    /// picks from 99 languages and mis-hears accented speech as Malay or
    /// Korean — then translates into it. Auto means "Ukrainian or English",
    /// matching what this picker offers. Ukrainian first: when nothing is
    /// known yet it romanizes less than a wrong English guess.
    var allowedCodes: [String] {
        switch self {
        case .ukrainian: return ["uk"]
        case .english: return ["en"]
        case .auto: return ["uk", "en"]
        }
    }

    var label: String {
        switch self {
        case .ukrainian: return "Ukrainian"
        case .english: return "English"
        case .auto: return "Auto-detect"
        }
    }

    /// How to instruct the notes model to write.
    var notesHint: String {
        switch self {
        case .ukrainian: return "Ukrainian"
        case .english: return "English"
        case .auto: return "the same language as the transcript"
        }
    }
}

enum TranscriptionSpeed: String, CaseIterable, Identifiable {
    case fast
    case accurate

    var id: String { rawValue }

    static let defaultsKey = "transcriptionSpeed"

    /// The speed last chosen in Settings; Fast until one is.
    static var saved: TranscriptionSpeed {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(TranscriptionSpeed.init(rawValue:)) ?? .fast
    }

    var label: String {
        switch self {
        case .fast: return "Fast"
        case .accurate: return "Accurate"
        }
    }

    /// Model preference order. Fast favors OpenAI's large-v3-turbo (v20240930,
    /// a 4-decoder-layer distillation — several times faster to decode than
    /// full large-v3 with nearly the same quality); Accurate favors full
    /// large-v3. Note "large-v3_turbo" is NOT the turbo model — it's full
    /// large-v3 in a different compilation. All are multilingual; "small" is a
    /// last resort.
    var modelCandidates: [String] {
        switch self {
        case .fast: return ["large-v3-v20240930_turbo", "large-v3-v20240930", "large-v3_turbo", "small"]
        case .accurate: return ["large-v3", "large-v3_turbo", "small"]
        }
    }
}

/// Mic/system level meters, isolated from AudioMonitor so their ~30 Hz updates
/// only re-render the meter bars — not the whole recording view with the
/// growing transcript in it.
final class AudioLevels: ObservableObject {
    @Published var mic: Float = 0 { didSet { if mic > Self.audible { heardMic = true } } }
    @Published var system: Float = 0 { didSet { if system > Self.audible { heardCall = true } } }
    /// Whether anything has come from each side since the recording began.
    private(set) var heardMic = false
    private(set) var heardCall = false
    private static let audible: Float = 0.12

    /// A new recording, in which nothing has been heard yet.
    func begin() {
        mic = 0
        system = 0
        heardMic = false
        heardCall = false
    }
}

/// The note being typed on the live page, before Return enters it.
final class LiveDraft: ObservableObject {
    @Published var text = ""
}

/// Coordinates capture + on-device transcription for both the mic ("You") and
/// system audio ("Others"), plus local-LLM notes generation. Publishes
/// everything the UI needs. All @Published mutations happen on the main thread.
final class AudioMonitor: ObservableObject {
    @Published var isRunning = false
    @Published var isPaused = false
    /// When the current recording started — drives the live elapsed timer.
    /// nil when not recording. Set once per session, so watching it never
    /// re-renders anything on a per-second cadence.
    @Published var recordingStart: Date?
    /// What the pages say while a recording waits for the speech model: that
    /// it is recording all the same, and when the words will come. Empty when
    /// there is nothing to wait for.
    @Published private(set) var modelStatus = ""
    @Published var errorMessage: String?
    /// Soft mic conditions (echo-cancellation restart, quiet input) — shown as
    /// a caption by the recording controls, separate from hard errors. A notice
    /// is a moment, not a state: `showNotice` clears it after a few seconds,
    /// and the diagnostics log keeps the durable record.
    @Published var noticeMessage: String?
    private var noticeClearTask: Task<Void, Never>?

    /// Shows a transient notice by the recording controls; it dismisses itself
    /// after `seconds` (a fresh notice restarts the clock).
    func showNotice(_ message: String, for seconds: TimeInterval = 8) {
        noticeMessage = message
        noticeClearTask?.cancel()
        noticeClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.noticeMessage = nil
        }
    }

    private func clearNotice() {
        noticeClearTask?.cancel()
        noticeMessage = nil
    }
    @Published var transcript: [TranscriptLine] = [] { didSet { sessionChanged() } }
    @Published var liveLines: [String: String] = [:]
    /// Set when Stop saves a meeting — the UI navigates to it and clears this.
    @Published var finishedMeetingID: UUID?
    /// Stopped with no words yet, and the last ones still being made out.
    @Published private(set) var isFinishing = false
    let levels = AudioLevels()
    /// Whether this session records system audio — a per-session snapshot of
    /// the setting, so the UI describes the session actually running.
    @Published private(set) var systemAudioOn = true
    private var liveUtterance: [String: Int] = [:]   // which utterance each live line shows
    @Published var language: TranscriptLanguage = .auto {
        didSet {
            guard isRunning, let speech else { return }
            speech.language = language
            // One that is still waiting for the model hands it over when its
            // turn comes (`getReady`).
            guard speech.hasModel else { return }
            Task { [transcriber, language] in
                await transcriber.setLanguagePolicy(forced: language.code, allowed: language.allowedCodes)
            }
        }
    }
    /// Chosen in Settings → Recording, and remembered. Never changed while a
    /// recording runs. The next one loads the matching model (`Transcriber.load`).
    @Published var speed: TranscriptionSpeed = .saved {
        didSet { UserDefaults.standard.set(speed.rawValue, forKey: TranscriptionSpeed.defaultsKey) }
    }

    /// What you type while it runs: timestamped lines, so each one anchors to
    /// the moment of the conversation it was written in.
    @Published var noteBlocks: [NoteBlock] = [] { didSet { sessionChanged() } }
    /// A title typed on the live page; saved with the meeting at Stop (and
    /// on every save after), where it outranks the calendar's and the
    /// placeholder the auto-titler later replaces.
    @Published var liveTitle = "" { didSet { sessionChanged() } }
    /// Screen captures taken during this session, each already read into
    /// text, in time order.
    @Published var frames: [ScreenFrame] = [] { didSet { sessionChanged() } }
    /// Watches the call's window for new slides while recording.
    private let slideCatcher = SlideCatcher()
    /// The catcher's start, so a stop is never handled before it.
    private var slideCatcherStart: Task<Void, Never>?
    /// When each kind of moment was last starred on its own, this session.
    private var lastAutoStar: [AutoStar.Reason: Date] = [:]

    /// Your lines as plain text, which is what the notes writer and the
    /// exports read.
    private var joinedNotes: String {
        noteBlocks.map(\.text)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: "\n")
    }

    /// Appends a note block stamped with the current moment.
    func addNoteBlock(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        noteBlocks.append(NoteBlock(text: NoteMark.normalized(trimmed), at: Date()))
    }

    /// Stamps the current moment as important: a ★ note block the notes
    /// generator is told to cover, anchored like any note so its time links
    /// back to what was being said.
    func addHighlight() {
        guard isRunning else { return }
        noteBlocks.append(NoteBlock(text: "★", at: Date()))
        showNotice("Starred. The notes will cover this moment.", for: 4)
    }

    /// The line being typed on the live page and not entered yet. It lives
    /// here so that Stop keeps it, from whichever window, menu or call-ended
    /// signal the Stop comes, and in an object of its own so that a key press
    /// redraws one field and not everything that watches the recording.
    let draft = LiveDraft()

    /// Enters the line being typed, as Return would.
    func commitDraft() {
        if let line = draft.take() { addNoteBlock(line) }
    }

    /// What the running session is called for now: the name typed on its
    /// page, else the calendar's.
    var sessionTitle: String {
        let typed = liveTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return sessionEvent?.title ?? Self.untitled
    }

    /// A meeting nobody has named yet, while it is still running.
    static let untitled = "New meeting"

    // Persistence — hands finished sessions to the on-disk MeetingStore.
    private let store: MeetingStore
    private let vocabulary: VocabularyStore
    private let settings: AppSettings
    private var sessionStart = Date()
    private var sessionEnd = Date()
    /// The meeting this session is (or was) saving into. Read by the live
    /// page so an Ask conversation begun mid-meeting carries straight over
    /// to the saved page after Stop.
    private(set) var currentMeetingID = UUID()
    /// The calendar event the running session belongs to, when calendar
    /// context is on: its title and guests on the live page, and applied at
    /// save time (YAR-36).
    @Published private(set) var sessionEvent: CalendarEventContext?
    private var discarding = false
    private var titlingMeetingID: UUID?   // meeting with an auto-title request in flight

    /// Below this much RAM the speech and notes models are kept from being
    /// resident at once (they run at different times — recording vs. post-meeting
    /// notes); at or above it, both stay loaded for speed.
    private static let bothModelsRAMFloor: UInt64 = 16 * 1_073_741_824   // 16 GB
    /// How long the speech model may sit unused before it is released, and
    /// how often that is checked.
    private static let speechIdleUnloadAfter: TimeInterval = 30 * 60
    private static let speechIdleCheckEvery: TimeInterval = 5 * 60

    init(store: MeetingStore, vocabulary: VocabularyStore, settings: AppSettings,
         transcriber: any SpeechModel = Transcriber()) {
        self.store = store
        self.vocabulary = vocabulary
        self.settings = settings
        self.transcriber = transcriber
        // On memory-tight Macs, free the speech model before the notes model
        // loads. The hook runs at each notes-model load and no-ops unless Whisper
        // is genuinely idle (not recording, and settled after the last meeting).
        if ProcessInfo.processInfo.physicalMemory < Self.bothModelsRAMFloor {
            let t = transcriber
            Task { await MLXEngine.shared.setPreLoadHook { await t.releaseIfIdle(minIdle: 3) } }
        }
        // The speech model holds ~1.5 GB from the moment it is warmed until the
        // app quits. Once it has sat unused for half an hour it is released;
        // the next recording (or a detected call — see MeetingDetector) loads
        // it again in a few seconds, from disk. `releaseIfIdle` never touches
        // a model that is recording or mid-decode.
        Task { [weak self, transcriber] in
            while self != nil {
                try? await Task.sleep(nanoseconds: UInt64(Self.speechIdleCheckEvery * 1_000_000_000))
                await transcriber.releaseIfIdle(minIdle: Self.speechIdleUnloadAfter)
                await self?.prepareModelAgain()
            }
        }
    }

    private let speakerYou = "You"
    private let speakerOthers = "Others"

    private let mic = MicCapturer()
    private let system = SystemAudioCapturer()
    private let transcriber: any SpeechModel
    private let notesGenerator = NotesGenerator()
    /// The recording on the screen, from its first sound until the next one
    /// starts. Nil for a scripted session, which has no sound to write down.
    private var speech: SpeechSession?
    /// Recordings that are over and still have words on their way.
    private var unfinished: [SpeechSession] = []
    /// The last thing in line for the speech model, and how many there are.
    /// See `queueForModel`.
    private var modelQueue: Task<Void, Never>?
    private var inLineForModel = 0
    private var micStream: TranscriptionStream?
    private var systemStream: TranscriptionStream?
    private var micRecorder: SessionAudioRecorder?
    private var systemRecorder: SessionAudioRecorder?
    /// Notices when either side has lost sound. A new one for each session.
    private var timeline = CaptureTimeline()

    // A running session is kept on disk as it goes, so that the app ending
    // without Stop — a crash, a force-quit, a dead battery — costs a few
    // seconds, not the meeting. See `SessionRecovery`.

    /// Held for as long as this session records, so a second copy of Seal
    /// launched mid-meeting doesn't take it for one that crashed.
    private var sessionMarker: SessionMarker?
    private var checkpointTask: Task<Void, Never>?
    /// Moves whenever something a checkpoint carries changes — the
    /// transcript, the notes, the title, the captures. A checkpoint is only
    /// written when it has moved since the last one.
    private var sessionRevision = 0
    private var checkpointedRevision = -1
    private var lastCheckpointAt = Date.distantPast
    /// How often the timer looks for something to write. A line is normally
    /// on disk within a second of being transcribed (`sessionChanged`); this
    /// picks up what changed inside that second. What a crash can cost is this
    /// much of the transcript, plus the sentence still being spoken.
    /// (A variable only so tests needn't wait for it.)
    static var checkpointInterval: TimeInterval = 2
    /// The least time between two checkpoints. Each one rewrites the whole
    /// session, so the gap grows with the transcript: a second for the first
    /// hour or so, a few seconds for a recording that runs all afternoon —
    /// rather than rewriting a megabyte every second.
    private var checkpointSpacing: TimeInterval {
        min(15, max(1, Double(transcript.count) / 400))
    }
    /// Held while a recording runs: tells macOS this is work the user asked
    /// for, so the app isn't napped in the background — the timers that save
    /// the session and watch the capture paths keep their pace — and the Mac
    /// doesn't drift into idle sleep in the middle of a meeting the user is
    /// only listening to. The display may still sleep.
    private var recordingActivity: NSObjectProtocol?
    /// Whether that is held right now.
    var isHoldingRecordingActivity: Bool { recordingActivity != nil }
    /// Finishes when the session that last ended has nothing left in flight:
    /// its audio is in its final file and its last words are in the saved
    /// meeting. Quit waits on it; so does speaker identification.
    private(set) var settling: Task<Void, Never>?
    /// The first half of that — the recording closed and in its final file —
    /// which needs nothing from the main thread, and so can be waited for
    /// even when the main thread is busy being asked to quit.
    private(set) var audioSettling: Task<Void, Never>?

    /// This session's transcription decision trail, written next to the
    /// meeting. Always on: it is small, local, and the only thing that explains
    /// a session that went wrong in a way its audio doesn't reproduce.
    private var diagnosticsLog: DiagnosticsLog?
    private var micMeterLast = Date.distantPast
    private var systemMeterLast = Date.distantPast

    /// Seconds of plausible speech each channel has carried this session, and
    /// whether we have already ruled on the microphone.
    ///
    /// Only meaningful when `MicCapturer` substituted the Mac's own mic for a
    /// Bluetooth default. A substitute that hears nothing while the other side
    /// talks and talks is not a quiet room — it is the wrong microphone, and on
    /// 2026-08-03 that cost a whole meeting's worth of one speaker. Neither
    /// channel can tell on its own: the mic alone cannot distinguish a deaf
    /// device from a listener who says nothing, and the system channel alone
    /// says nothing about the mic. Together they can.
    ///
    /// Both counters are written from their own capture thread, so both live
    /// under one lock.
    private let voicedLock = NSLock()
    private var micVoicedSeconds = 0.0
    private var systemVoicedSeconds = 0.0
    private var micVerdictReached = false
    /// Level a real voice clears on a mic that is actually picking it up
    /// (−40 dBFS). The failing built-in mic spent 99.4% of the meeting below it.
    private static let plausibleSpeechLevel: Float = 0.01
    /// How much of the other side we listen to before doubting a substitute mic
    /// that has heard nothing. Long enough that a brief silence never triggers
    /// it, short enough to rescue most of the meeting.
    static let farSideSecondsBeforeDoubt = 90.0
    /// Speech the substitute must have caught in that time to keep the job.
    static let micSecondsThatProveItHears = 2.0

    /// Whether a substituted microphone has proved it cannot hear the user.
    ///
    /// Deliberately asymmetric. A quiet participant and a deaf microphone look
    /// identical on the mic channel alone, so the far side supplies the second
    /// opinion: a meeting where the other side has talked for a minute and a
    /// half is one where a working mic near a participant picks up *something*
    /// — a word, an "mhm", a chair. Getting this wrong in one direction costs
    /// playback fidelity until the recording stops; in the other it costs a
    /// whole speaker, permanently. So a couple of seconds is enough to keep the
    /// job, and we only ever doubt a device the user did not choose.
    static func substituteMicIsDeaf(farSideSeconds: Double, micSeconds: Double) -> Bool {
        farSideSeconds >= farSideSecondsBeforeDoubt && micSeconds < micSecondsThatProveItHears
    }

    /// Loads the transcription model in the background, so that the words of
    /// the next recording have nothing to wait for.
    func prewarmModel() {
        let candidates = speed.modelCandidates
        queueForModel { [transcriber] in try? await transcriber.load(candidates: candidates) }
    }

    /// Prepares the model again when macOS has cleared the prepared one away,
    /// before a recording finds out. Not while anybody needs the model, not
    /// without the space for it, and not over and over on a disk that is full
    /// again within the hour. (On the main thread, like everything else that
    /// lines up for the model. The loop that asks for it isn't.)
    @MainActor
    func prepareModelAgain(hasSpace: () -> Bool = { PreparedModel.hasSpace }) async {
        guard !needsSpeechModel, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              Date().timeIntervalSince(lastPreparedAgainAt) >= 60 * 60,
              await transcriber.isClearedAway, !needsSpeechModel, hasSpace() else { return }
        lastPreparedAgainAt = Date()
        prewarmModel()
    }

    private var lastPreparedAgainAt = Date.distantPast

    /// Everything that needs the speech model for itself takes its turn here:
    /// a warm-up in advance, a recording until the model is ready for it, and
    /// the end of a recording until its last word is written down. So nobody
    /// loads a second copy beside the first, and the model never changes hands
    /// in the middle of a sentence.
    private func queueForModel(_ work: @escaping () async -> Void) {
        let before = modelQueue
        inLineForModel += 1
        modelQueue = Task { [weak self] in
            await before?.value
            await work()
            await MainActor.run { self?.inLineForModel -= 1 }
        }
    }

    /// A recording is running, or somebody is in line for the model.
    var needsSpeechModel: Bool { isRunning || inLineForModel > 0 }

    func toggle() { isRunning ? stop() : start() }

    /// Starts listening. With an event (Record on a meeting the calendar
    /// knows), the recording is that meeting from its first second; without
    /// one, the calendar is asked what is on right now. Either way, what was
    /// written ahead of the meeting is the top of its notes.
    func start(for event: CalendarEventContext? = nil) {
        #if DEBUG
        // A demo run is a window put up for a screenshot, and whoever is at
        // the Mac may click it or type into it while it is up. On 2026-10-14
        // one stray click on New meeting recorded ten seconds of the room into
        // a scratch container. Demo runs never capture; the scripted session
        // (`beginDemoSession`) shows the live page without a microphone.
        if DemoMode.isActive, !isRehearsal, ProcessInfo.processInfo.environment["SEAL_DEMO_ALLOW_CAPTURE"] != "1" {
            if ProcessInfo.processInfo.environment["SEAL_DEMO_SCRIPT"] == "1" {
                beginDemoSession(for: event)
            } else {
                showNotice("Demo run: recording is off.", for: 4)
            }
            return
        }
        #endif
        errorMessage = nil
        clearNotice()
        speech = nil
        modelStatus = ""
        modelProblem = nil
        transcript = []
        liveLines = [:]
        liveUtterance = [:]
        voicedLock.lock()
        micVoicedSeconds = 0
        systemVoicedSeconds = 0
        micVerdictReached = false
        voicedLock.unlock()
        noteBlocks = []
        liveTitle = ""
        frames = []
        isPaused = false
        isFinishing = false
        discarding = false
        sessionStart = Date()
        sessionEnd = sessionStart
        recordingStart = sessionStart
        currentMeetingID = UUID()
        // Calendar context (YAR-36, Pro, opt-in): fetched once, right now,
        // off the main thread — a Start must never wait on EventKit. The
        // result names the session at save time; access was granted (or not)
        // back in Settings, never prompted here.
        begin(for: event)
        if event == nil, !isRehearsal, settings.calendarContextEnabled,
           EntitlementService.shared?.allows(.calendarContext) == true {
            let startedAt = sessionStart
            let startedID = currentMeetingID
            Task.detached { [weak self] in
                let context = CalendarContext.currentEvent(at: startedAt)
                await MainActor.run { [weak self] in
                    guard let self, self.currentMeetingID == startedID else { return }
                    self.begin(for: context)
                    if let context {
                        self.diagnosticsLog?.write("calendar: \"\(context.title)\", \(context.attendees.count) attendee(s)")
                    }
                }
            }
        }
        levels.begin()
        lastAutoStar = [:]
        isRunning = true
        if !isRehearsal { startSlideCatcher() }

        // The sound is kept from here on. The speech model may still have to
        // get ready, and then the words catch up with the sound: waiting for
        // it first, as this did until 2026-12, lost up to three minutes of a
        // meeting on the days macOS had cleared its prepared copy away.
        let id = currentMeetingID
        Task { @MainActor [weak self] in
            guard let self, self.isRunning, self.currentMeetingID == id else { return }   // stopped already
            self.beginCapture()
        }
    }

    private func beginCapture() {
        let diag = DiagnosticsLog(url: store.diagnosticsURL(for: currentMeetingID))
        diagnosticsLog = diag
        mic.preferredUID = settings.preferredMicUID.isEmpty ? nil : settings.preferredMicUID
        systemAudioOn = settings.captureSystemAudio
        diag.write("session start — speed=\(speed.rawValue) language=\(language.rawValue) keepAudio=\(settings.keepAudio) mic=\(settings.preferredMicUID.isEmpty ? "automatic" : settings.preferredMicName) systemAudio=\(settings.captureSystemAudio ? "on" : "off")")

        let speech = makeSpeechSession(log: diag)
        self.speech = speech
        micStream = speech.you
        systemStream = speech.others
        timeline = CaptureTimeline()

        // Keep the session's audio (locally, next to the meeting) so the
        // finished meeting can be re-transcribed with the accurate model.
        if settings.keepAudio {
            micRecorder = makeRecorder(stream: "mic")
            if settings.captureSystemAudio {
                systemRecorder = makeRecorder(stream: "system")
            }
        }
        beginKeepingSession()

        mic.onSamples = { [weak self] samples in self?.handleMic(samples) }
        // Soft mic conditions (e.g. echo cancellation silenced the input and
        // capture restarted on the raw mic) go to the status line; hard ones
        // (no signal at all, with what to check) go to the error area.
        mic.onNotice = { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.isRunning else { return }
                self.showNotice(message)
                // A status line the user may not be looking at is not a record.
                // A mic that dropped out mid-meeting has to be readable off the
                // meeting afterwards, next to the audio it explains.
                self.diagnosticsLog?.write("mic: \(message)")
            }
        }
        mic.onError = { [weak self] message in
            DispatchQueue.main.async {
                self?.appendError(message)
                self?.diagnosticsLog?.write("mic ERROR: \(message)")
            }
        }
        system.onSamples = { [weak self] samples in self?.handleSystem(samples) }
        // The call side gets what the microphone has: a restart is a status
        // line, a failure is an error, and both go in the meeting's log — a
        // call side that fell silent has to be explicable afterwards, and
        // until now nothing about it was written down at all.
        system.onNotice = { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.isRunning else { return }
                self.showNotice(message)
                self.diagnosticsLog?.write("call audio: \(message)")
            }
        }
        system.onError = { [weak self] message in
            DispatchQueue.main.async {
                self?.appendError(message)
                self?.diagnosticsLog?.write("call audio ERROR: \(message)")
            }
        }

        getReady(for: speech)
        guard !isRehearsal else { return }
        do {
            try mic.start()
        } catch {
            appendError("Microphone: \(error.localizedDescription)")
        }
        if settings.captureSystemAudio { system.start() }
    }

    #if DEBUG
    /// Set by tests, which play the microphone and the call themselves
    /// (`hear`). Nothing on this Mac is listened to or looked at then, and no
    /// other model is asked about what was said.
    var isRehearsal = false

    /// Sound, as if it had just been captured.
    func hear(_ samples: [Float], from side: CaptureTimeline.Side) {
        side == .microphone ? handleMic(samples) : handleSystem(samples)
    }
    #else
    private let isRehearsal = false
    #endif

    // MARK: - Getting the speech model ready

    /// How long a failed load is left alone before it is tried again.
    /// (A variable only so tests needn't wait for it.)
    static var modelRetryInterval: TimeInterval = 20

    /// Gets the speech model ready for a recording that is already running,
    /// and lets the words through that have been waiting for it.
    ///
    /// A model that won't load doesn't end the recording: the sound is being
    /// kept, so it is tried again for as long as the recording runs. After
    /// that the words are left to the sound (`MeetingJobs.writeDown`).
    private func getReady(for speech: SpeechSession) {
        let candidates = speed.modelCandidates, asked = Date()
        queueForModel { [weak self, transcriber] in
            // Asked for here, when it is this recording's turn, and not when
            // the recording began: until now the model may have been writing
            // down the one before.
            guard !speech.gate.isAbandoned, let chosen = await self?.takeModel(for: speech) else {
                return speech.gate.abandon()
            }
            await transcriber.begin(in: chosen.language, names: chosen.names, log: speech.log)
            while !speech.gate.isAbandoned {
                do {
                    try await transcriber.load(candidates: candidates)
                    try await transcriber.warmUp()
                    speech.log.write(String(format: "speech model ready after %.1fs", Date().timeIntervalSince(asked)))
                    speech.gate.open()
                    await self?.modelIsReady(for: speech)
                    return
                } catch {
                    await self?.modelFailed(error, for: speech)
                    guard !speech.gate.isAbandoned else { return }
                    try? await Task.sleep(nanoseconds: UInt64(Self.modelRetryInterval * 1_000_000_000))
                }
            }
        }
        // On most days it is there within a few seconds, and that is not worth
        // saying.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, self.isRunning, self.speech === speech, !speech.gate.isOpen,
                  self.modelProblem == nil else { return }
            self.modelStatus = candidates.contains { WhisperModelStore.cachedFolder(for: $0) != nil }
                ? "Recording already. The text will catch up in a few minutes."
                : "Recording already. The text follows once the speech model has arrived, which happens only once."
        }
    }

    @MainActor
    private func takeModel(for speech: SpeechSession) -> (language: TranscriptLanguage, names: [String]) {
        speech.hasModel = true
        return (speech.language, vocabulary.terms)
    }

    @MainActor
    private func modelIsReady(for speech: SpeechSession) {
        if self.speech === speech {
            modelStatus = ""
            if let problem = modelProblem { takeBack(problem) }
        }
        noteProgress(of: speech)
    }

    /// Said once on the page, however often it is tried.
    @MainActor
    private func modelFailed(_ error: Error, for speech: SpeechSession) {
        speech.log.write("speech model ERROR: \(error.localizedDescription)")
        // Over, and the words are in the saved sound as well: nobody has to
        // wait any longer. Without the sound, this is the only place they are.
        if speech.words != nil, speech.keepsSound { return speech.gate.abandon() }
        guard self.speech === speech, isRunning, modelProblem == nil else { return }
        let problem = "The speech model couldn’t be loaded, so there is no text yet. Seal is recording and keeps trying. "
            + error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
        modelProblem = problem
        modelStatus = ""
        appendError(problem)
    }

    /// What the page was told about a model that wouldn't load.
    private var modelProblem: String?

    /// The words are behind the sound, or not coming for now.
    var textIsLate: Bool { !modelStatus.isEmpty || modelProblem != nil }

    private func takeBack(_ problem: String) {
        modelProblem = nil
        let others = (errorMessage ?? "").components(separatedBy: "\n").filter { $0 != problem && !$0.isEmpty }
        errorMessage = others.isEmpty ? nil : others.joined(separator: "\n")
    }

    /// The model is ready, or has written another line down. Once nothing is
    /// waiting any more, the recording on disk no longer has to say that its
    /// words are missing.
    private func noteProgress(of speech: SpeechSession) {
        if speech.catchesUp(), self.speech === speech { sessionChanged() }
    }

    /// Applies the microphone choice from Settings or the session popover.
    /// Mid-recording this rebuilds capture on the new device (a fraction of a
    /// second); otherwise the next session simply reads the setting.
    func applyMicrophoneSelection() {
        let uid = settings.preferredMicUID.isEmpty ? nil : settings.preferredMicUID
        guard isRunning else {
            mic.preferredUID = uid
            return
        }
        mic.switchInput(toUID: uid)
        let label = uid == nil ? "Automatic" : settings.preferredMicName
        diagnosticsLog?.write("mic: user switched input to \(label)")
        showNotice(uid == nil ? "Microphone set to Automatic."
                              : "Recording from \(settings.preferredMicName).")
    }

    /// Makes the session a calendar event's, and puts what was written ahead
    /// of that meeting at the top of its notes.
    private func begin(for event: CalendarEventContext?) {
        sessionEvent = event
        guard let event, !event.id.isEmpty else { return }
        let at = sessionStart
        let written = MainActor.assumeIsolated { AheadNotes.shared.take(event.id) }
        noteBlocks.insert(contentsOf: written.map { NoteBlock(text: NoteMark.normalized($0), at: at) }, at: 0)
    }

    /// Whether the session has anything a person would miss: something said,
    /// written down or not, or something typed. Seal's own stars alone are
    /// not.
    private var isWorthKeeping: Bool {
        !transcript.isEmpty || speech?.isUnwritten == true || noteBlocks.contains(where: \.isYours)
    }

    func stop() {
        guard isRunning else { return }
        commitDraft()
        #if DEBUG
        if isDemoSession { endDemoSession(); return }
        #endif
        teardownCapture(flush: true)
        sessionEnd = Date()
        // The meeting is saved: the checkpoint that stood in for it can go.
        // If the save failed it stays, and the next launch recovers from it.
        if persistCurrentSession() { store.removeCheckpoint(for: currentMeetingID) }
        suggestTitle(for: currentMeetingID)
        identifySpeakersAfterStop()
        finish()
    }

    /// Hands the saved session to the window. With nothing in it yet, the
    /// last words may still be on their way through the model, so it waits for
    /// them before it says that there is nothing to open.
    private func finish() {
        guard !isWorthKeeping else { return finishedMeetingID = currentMeetingID }
        let meetingID = currentMeetingID, words = speech?.words
        isFinishing = true
        Task { @MainActor [weak self] in
            await words?.value
            guard let self else { return }
            if self.currentMeetingID == meetingID {
                self.commitDraft()   // typed while it was being finished
                if !self.store.meetings.contains(where: { $0.id == meetingID }) { self.persistCurrentSession() }
                self.isFinishing = false
            }
            if self.store.meetings.contains(where: { $0.id == meetingID }) {
                if self.currentMeetingID == meetingID { self.finishedMeetingID = meetingID }
            } else {
                // Nothing said and nothing typed saves nothing, and what was
                // on the screen goes with it.
                self.store.deleteFrames(for: meetingID)
                if self.currentMeetingID == meetingID { self.showNotice(Self.nobodySpoke) }
            }
        }
    }

    /// The words of a meeting that is over, still on their way into it. Nil
    /// for any other.
    func lastWords(of meeting: UUID) -> Task<Void, Never>? {
        unfinished.first { $0.id == meeting }?.words
    }

    /// Everything said before Stop has been through the model, or been given
    /// up on. What a meeting saved ahead of its words is still owed follows
    /// here, once and with all of them.
    private func wordsAreIn(of speech: SpeechSession) {
        unfinished.removeAll { $0 === speech }
        guard speech.savedAhead else { return }
        // Nobody could wait for the words. The sound has them, and the meeting
        // goes on saying that it lacks them: `MeetingJobs.writeDown`.
        guard !speech.gate.isAbandoned else { return }
        store.update(speech.id) { $0.unwritten = nil }
        guard let meeting = store.meetings.first(where: { $0.id == speech.id }) else { return }
        guard meeting.isBlank else { return suggestTitle(for: speech.id) }
        // Somebody pressed Record and then Stop, and what the microphone took
        // for a voice wasn't one. A longer recording stays, with its sound:
        // that nothing could be made out of it isn't proof that nothing was
        // said.
        guard meeting.duration < 60 || !speech.keepsSound else { return }
        store.delete(meeting)
        if !isRunning, self.speech === speech { showNotice(Self.nobodySpoke) }
    }

    private static let nobodySpoke = "Seal didn't hear anyone speak, so there was no meeting to save."

    /// Seal is quitting, and that can't wait for a model that is still being
    /// prepared. Words that are in the saved sound are left to the next
    /// launch, which writes them down from there.
    func stopWaitingForWords() {
        for speech in unfinished where speech.savedAhead && speech.keepsSound { speech.gate.abandon() }
    }

    /// Words that would be gone if Seal quit now: not written down yet, and
    /// with "Keep meeting audio" off there is no sound to do it from later.
    var hasWordsOnlyInMemory: Bool { unfinished.contains { $0.savedAhead && !$0.keepsSound } }

    /// After Stop: tell the far side's voices apart in the saved system audio
    /// and write them onto the meeting's lines. Fire-and-forget on purpose —
    /// takes ~10–30 s for a long meeting on Apple silicon, arrives alongside
    /// the auto-title, and failure leaves the transcript exactly as saved.
    /// First ever run downloads the diarization models, like Whisper's.
    private func identifySpeakersAfterStop() {
        let meetingID = currentMeetingID
        guard settings.keepAudio, !isRehearsal else { return }
        // Speaker identification is on the Pro side of the line (during the
        // trial it's on for everyone). The manual button carries the same
        // gate, plus the upgrade sheet.
        guard EntitlementService.shared?.allows(.speakerSplit) == true else { return }
        let log = speech?.log
        // The call audio only becomes its final file once the session has
        // settled — and by then the last lines said are in the meeting too,
        // unless it was left to the sound (`stopWaitingForWords`).
        let settled = settling
        Task { @MainActor [weak self] in
            await settled?.value
            guard let self, let meeting = self.store.meetings.first(where: { $0.id == meetingID }),
                  meeting.unwritten != true, meeting.lines.contains(where: { $0.speaker == self.speakerOthers })
            else { return }
            if let problem = await SpeakerLabeler.identify(meetingID: meetingID, store: self.store) {
                log?.write("diarize: \(problem)")
            } else if let meeting = self.store.meetings.first(where: { $0.id == meetingID }) {
                let voices = SpeakerLabeler.voices(in: meeting.lines)
                let labeled = meeting.lines.filter { $0.voice != nil }.count
                log?.write("diarize: \(voices.count) voice(s), \(labeled) lines labeled")
            }
        }
    }

    /// Clears a finished session off the recording screen ("New Recording"
    /// always starts fresh — the session itself is already in the library).
    /// Rotating the meeting id reroutes any still-in-flight transcription or
    /// notes results into the stored meeting instead of the cleared screen.
    func resetFinishedSession() {
        guard !isRunning else { return }
        draft.text = ""
        guard !transcript.isEmpty || !noteBlocks.isEmpty || !liveLines.isEmpty else { return }
        currentMeetingID = UUID()
        titlingMeetingID = nil
        speech = nil
        transcript = []
        liveLines = [:]
        liveUtterance = [:]
        noteBlocks = []
        liveTitle = ""
        frames = []
        errorMessage = nil
        clearNotice()
    }

    /// Names the finished session after its content ("New transcription" →
    /// e.g. "Q3 pricing and rollout plan"). Runs in the background and stays
    /// hands-off: it only ever replaces the placeholder title, so a name the
    /// user typed is never overwritten. Silent on failure (e.g. Ollama not
    /// running) — the placeholder simply remains.
    private func suggestTitle(for meetingID: UUID) {
        // One that was saved ahead of its words is named when it has them all.
        guard let meeting = store.meetings.first(where: { $0.id == meetingID }), !isRehearsal,
              meeting.title == Meeting.defaultTitle, meeting.unwritten != true else { return }
        let text = meeting.lines.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
        guard text.count >= 80 else { return }   // too little content to name
        guard titlingMeetingID != meetingID else { return }   // one attempt at a time
        titlingMeetingID = meetingID
        let hint = (TranscriptLanguage(rawValue: meeting.language) ?? language).notesHint
        // Titles are a quick job — run them on the light model, not the heavy
        // notes model, so a name appears fast.
        let backend: NotesBackend = settings.usingCloudNotes
            ? .cloudOpenAICompatible(baseURL: settings.cloudBaseURL, apiKey: settings.cloudAPIKey, model: settings.cloudModel)
            : .localEmbedded(model: settings.embeddedModelID)
        Task { [weak self] in
            guard let self else { return }
            let title = try? await self.notesGenerator.suggestTitle(transcript: text, languageHint: hint, backend: backend)
            await MainActor.run {
                self.titlingMeetingID = nil   // allow a retry if a late line re-triggers
                guard let title,
                      var meeting = self.store.meetings.first(where: { $0.id == meetingID }),
                      meeting.title == Meeting.defaultTitle else { return }
                meeting.title = title
                self.store.save(meeting)
            }
        }
    }

    /// Pause/resume without ending the session: the capture engines keep running
    /// but incoming audio is ignored while paused, so nothing is transcribed.
    /// Pausing finalizes whatever was just said, so the text lands immediately.
    func pauseResume() {
        guard isRunning else { return }
        isPaused.toggle()
        if isPaused {
            timeline.pause()
            micStream?.flush()
            systemStream?.flush()
            levels.mic = 0
            levels.system = 0
        } else {
            timeline.resume()
        }
    }

    /// Abandon the current session: stop capture, delete anything already saved
    /// for it, and clear the transcript/notes. Nothing is persisted.
    func discard() {
        discarding = true
        let idToRemove = currentMeetingID
        #if DEBUG
        demoTask?.cancel()
        demoTask = nil
        #endif
        teardownCapture(flush: false)
        store.removeCheckpoint(for: idToRemove)
        if let existing = store.meetings.first(where: { $0.id == idToRemove }) {
            store.delete(existing)   // removes its audio and captures too
        } else {
            store.deleteAudio(for: idToRemove)   // nothing persisted yet, but audio may be
            store.deleteFrames(for: idToRemove)
        }
        transcript = []
        liveLines = [:]
        noteBlocks = []
        draft.text = ""
        frames = []
    }

    /// Ends capture. `flush` is true for Stop — what is buffered is transcribed
    /// and the audio kept — and false for Discard, which keeps nothing.
    private func teardownCapture(flush: Bool) {
        isRunning = false   // set first, so that a capture that hasn't begun yet won't
        isPaused = false
        checkpointTask?.cancel()
        checkpointTask = nil
        if let activity = recordingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            recordingActivity = nil
        }
        let starting = slideCatcherStart
        Task { [slideCatcher] in
            await starting?.value
            await slideCatcher.stop()
        }
        mic.stop()
        system.stop()
        let recorders = [micRecorder, systemRecorder].compactMap { $0 }
        micRecorder = nil
        systemRecorder = nil
        let speech = speech
        if flush { speech?.close() } else { speech?.gate.abandon() }
        micStream = nil
        systemStream = nil
        modelStatus = ""
        if let problem = modelProblem { takeBack(problem) }
        // What the session still has in flight after this returns: its audio
        // being closed and repackaged (or removed), and the final pass over
        // whatever was being said. `settling` is how anything waits for both.
        let marker = sessionMarker
        sessionMarker = nil
        let audio = Task {
            await withTaskGroup(of: Void.self) { group in
                for recorder in recorders {
                    group.addTask { _ = await recorder.finish(keep: flush) }
                }
            }
            // The recording files are finished with: a second copy of Seal
            // may now treat this session as over.
            marker?.release()
        }
        audioSettling = audio
        // Words that still have to wait for the model are work the user asked
        // for, as the recording was, and macOS mustn't nap it.
        let activity = speech?.savedAhead == true
            ? ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Writing down a meeting") : nil
        let words = Task {
            await speech?.drain()
            // Whoever waits for words that were left to the sound looks for
            // the sound next.
            if speech?.savedAhead == true { await audio.value }
            // A commit reports on the main queue; one turn of it and the last
            // line is in the transcript, and saved.
            await MainActor.run { [weak self] in
                if flush, let speech { self?.wordsAreIn(of: speech) }
            }
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
        }
        if let speech {
            speech.words = words
            if flush { unfinished.append(speech) }
            // The model is this recording's until then, and may be let go or
            // work for the next one afterwards.
            queueForModel { [transcriber] in
                await words.value
                await transcriber.endSession()
                await transcriber.setDiagnostics(nil)
                speech.log.write("session end")
            }
        }
        settling = Task { [store] in
            await audio.value
            await MainActor.run { store.audioDidChange() }
            await words.value
        }
        levels.mic = 0
        levels.system = 0
        recordingStart = nil
        clearNotice()
        diagnosticsLog = nil   // closed once nothing writes to it any more
    }

    // MARK: - Screen captures

    /// Captures what's on screen right now, reads its text, and files it at
    /// this moment of the meeting — the slide, the shared document — so the
    /// notes and Ask can see it. One picture per press; nothing streams. The
    /// first use asks macOS for screen capture permission.
    func snapScreen() {
        guard EntitlementService.shared?.allows(.screenContext) == true else {
            EntitlementService.shared?.requestUpgrade(for: .screenContext)
            return
        }
        guard isRunning else {
            showNotice("Start recording first. A picture of the screen is kept at its moment of the meeting.", for: 5)
            return
        }
        guard ScreenSnapper.hasPermission || ScreenSnapper.requestPermission() else {
            showNotice("Allow Seal to record the screen in System Settings, Privacy & Security, then try again.", for: 12)
            NSWorkspace.shared.open(ScreenSnapper.settingsURL)
            return
        }
        let at = Date()
        let meetingID = currentMeetingID
        Task { [weak self] in
            do {
                let snapshot = try await ScreenSnapper.capture()
                await self?.file(snapshot.image, sourceApp: snapshot.sourceApp, at: at, meetingID: meetingID)
            } catch {
                await MainActor.run {
                    self?.showNotice("The screen couldn't be saved. \(error.localizedDescription)", for: 8)
                }
            }
        }
    }

    /// Catches shared slides from the call's window while this recording runs
    /// (see `SlideCatcher`), each filed like a snap. Never in a demo run: a
    /// window put up for a screenshot must not read whatever call is on.
    private func startSlideCatcher() {
        let meetingID = currentMeetingID
        slideCatcherStart = Task { [slideCatcher] in
            await slideCatcher.start(
                watching: { [weak self] in
                    guard let self else { return false }
                    #if DEBUG
                    if DemoMode.isActive { return false }
                    #endif
                    return self.isRunning && !self.isPaused && self.currentMeetingID == meetingID
                        && self.settings.catchSlides
                        && EntitlementService.shared?.allows(.screenContext) == true
                },
                keep: { [weak self] caught in
                    guard let self, self.currentMeetingID == meetingID else { return }
                    Task {
                        await self.file(caught.image, text: caught.text, sourceApp: caught.sourceApp,
                                        at: caught.at, meetingID: meetingID, caught: true)
                    }
                },
                unreadable: { [weak self] error in self?.logUnreadable(error) })
        }
    }

    /// macOS couldn't read a picture of the screen. The log keeps why, and the
    /// problem report counts these and names the reason (`ProblemReport`).
    private func logUnreadable(_ error: Error) {
        let error = error as NSError
        diagnosticsLog?.write("screen: unreadable picture, \(error.domain) \(error.code): \(error.localizedDescription)")
    }

    /// Reads the capture's text (unless the catcher already has), writes the
    /// image beside the meeting, and adds the frame to the session (and to
    /// the saved meeting, if it has been saved yet).
    private func file(_ image: CGImage, text known: String? = nil, sourceApp: String?, at: Date,
                      meetingID: UUID, caught: Bool = false) async {
        var text = known ?? ""
        var unread = false
        if known == nil {
            do {
                text = try await ScreenTextReader.text(in: image)
            } catch {
                unread = true
                await MainActor.run { logUnreadable(error) }
            }
        }
        let fileName = "\(Int(at.timeIntervalSince1970)).jpg"
        do {
            let directory = store.framesDirectory(for: meetingID)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try ScreenTextReader.writeJPEG(image, to: directory.appendingPathComponent(fileName))
        } catch {
            await MainActor.run { showNotice("The picture of the screen couldn't be saved. \(error.localizedDescription)", for: 8) }
            return
        }
        let frame = ScreenFrame(at: at, text: text, sourceApp: sourceApp, fileName: fileName,
                                caught: caught ? true : nil)
        await MainActor.run {
            // Read after Stop, it joins the saved meeting.
            store.update(meetingID) { $0.frames = (($0.frames ?? []) + [frame]).sorted { $0.at < $1.at } }
            guard currentMeetingID == meetingID else { return }   // the session moved on
            frames.append(frame)
            frames.sort { $0.at < $1.at }
            let lines = text.split(separator: "\n").count
            diagnosticsLog?.write("screen: \(caught ? "caught" : "captured") \(sourceApp ?? "display"), \(text.count) chars in \(lines) lines")
            if caught, !settings.slideCatchIntroduced {
                settings.slideCatchIntroduced = true
                showNotice("Seal kept a slide that was shared. You can turn this off in Settings, Recording.", for: 12)
            } else if caught {
                showNotice("Kept the slide that was shared.", for: 4)
            } else if unread {
                showNotice("Saved the screen. The text on it couldn't be read.", for: 5)
            } else {
                showNotice(text.isEmpty ? "Saved the screen. There was no text on it to read."
                                        : "Saved the screen, and read the text on it.", for: 5)
            }
        }
        // A slide snapped by hand isn't caught again.
        if !caught { await slideCatcher.noteSnapped(text: text) }
    }

    #if DEBUG
    /// Screenshot hook: files an image from disk as if it had just been
    /// captured, so the capture path can be seen without touching the real
    /// screen (or its permission) from a session. `SEAL_DEMO_SNAP_TEXT` says
    /// what is on it: a freshly signed copy spends its first minute preparing
    /// the reader.
    func snapDemoImage(_ url: URL) {
        guard isRunning, let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let at = Date()
        let meetingID = currentMeetingID
        let text = ProcessInfo.processInfo.environment["SEAL_DEMO_SNAP_TEXT"]
        Task { [weak self] in await self?.file(image, text: text, sourceApp: "Zoom", at: at, meetingID: meetingID) }
    }
    #endif

    #if DEBUG
    // MARK: - Demo session (debug builds only)

    private var demoTask: Task<Void, Never>?
    var isDemoSession: Bool { demoTask != nil }

    /// A scripted session with no capture and no model: lines arrive every
    /// couple of seconds as if spoken, so the live page can be seen and
    /// measured from a session without a microphone or a call. Stop saves
    /// it like any other; it lands in whatever store the app is using, so
    /// pair it with `SEAL_DEMO_CONTAINER`. Compiled out of release builds.
    func beginDemoSession(for event: CalendarEventContext? = nil) {
        guard !isRunning else { return }
        errorMessage = nil
        clearNotice()
        speech = nil
        transcript = []
        liveLines = [:]
        noteBlocks = []
        liveTitle = ""
        frames = []
        isPaused = false
        isFinishing = false
        discarding = false
        sessionStart = Date()
        sessionEnd = sessionStart
        recordingStart = sessionStart
        currentMeetingID = UUID()
        begin(for: event)
        isRunning = true
        // The scripted session is kept on disk like a real one, so what a
        // crash leaves behind — and what the next launch makes of it — can be
        // seen without a microphone.
        beginKeepingSession()
        // …audio included: a tone on the stream each line would have been
        // recorded on, through the same recorders a real session uses.
        if settings.keepAudio {
            micRecorder = makeRecorder(stream: "mic")
            systemRecorder = makeRecorder(stream: "system")
        }
        let you = speakerYou, others = speakerOthers
        let script: [(String, String)] = [
            (others, "Thanks for making time. I wanted to walk through where the pilot landed before we talk about the rollout."),
            (you, "Sounds good. I have the numbers from the last two weeks in front of me."),
            (others, "So the short version: adoption in the support team went well, about seventy percent of them are using it daily now. Sales was slower."),
            (you, "Slower how? Is it the training, or does the workflow not fit?"),
            (others, "Mostly the workflow. Their calls are shorter and they want the follow-up drafted before they hang up, not after."),
            (you, "Okay, that's useful. Let's keep the rollout to support for now and revisit sales once the follow-up timing is sorted."),
            (others, "Agreed. One more thing — legal asked for a one-page summary of what stays on the device. Can you send that by Friday?"),
            (you, "Yes, I'll have it to you by Thursday."),
        ]
        demoTask = Task { @MainActor [weak self] in
            var offset: TimeInterval = 0
            for (speaker, text) in script {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard let self, self.isRunning, !Task.isCancelled else { return }
                let now = Date()
                offset += 1.8
                self.transcript.append(TranscriptLine(speaker: speaker, fragments: [text], at: now, end: now,
                                                      startOffset: offset, endOffset: offset + 1.5))
                self.considerAutoStar(text, speaker: speaker, at: now)
                (speaker == you ? self.micRecorder : self.systemRecorder)?.append(Self.demoTone(seconds: 1.5))
                self.levels.mic = speaker == you ? 0.55 : 0.08
                self.levels.system = speaker == you ? 0.08 : 0.5
            }
        }
    }

    /// A 440 Hz tone at the level a voice sits at, in the capture format.
    private static func demoTone(seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { 0.3 * sin(2 * .pi * 440 * Float($0) / 16_000) }
    }

    private func endDemoSession() {
        demoTask?.cancel()
        demoTask = nil
        // The ending a real session gets: recorders closed and repackaged,
        // marker released, `settling` set for whoever waits on it.
        teardownCapture(flush: true)
        sessionEnd = Date()
        if persistCurrentSession() { store.removeCheckpoint(for: currentMeetingID) }
        finish()
    }
    #endif

    /// Saves the session as a meeting, once, when it ends. False only when
    /// there was something to save and the disk refused it.
    @discardableResult
    private func persistCurrentSession() -> Bool {
        guard let meeting = sessionMeeting(endingAt: sessionEnd) else { return true }
        return store.save(meeting)
    }

    /// A line that landed after Stop. It joins the saved meeting and changes
    /// nothing else there: the meeting's page is open by then, and may have
    /// been typed on. A meeting that isn't in the library was still waiting
    /// for its first words, or has been deleted, and then it stays deleted.
    func saveLateLine() {
        if store.meetings.contains(where: { $0.id == currentMeetingID }) {
            store.update(currentMeetingID) { $0.lines = Self.stored(transcript) }
        } else if isFinishing {
            persistCurrentSession()
        }
        suggestTitle(for: currentMeetingID)   // there is more to go by now
    }

    /// The transcript as a saved meeting keeps it. Each line's time is what
    /// lets a note jump to the moment it was written in, and its id is what
    /// Ask's conversation remembers it by, so the saved copy goes on with the
    /// conversation the live one began.
    static func stored(_ lines: [TranscriptLine]) -> [StoredLine] {
        lines.map {
            StoredLine(id: $0.id, speaker: $0.speaker, text: $0.text, at: $0.at,
                       start: $0.startOffset, end: $0.endOffset)
        }
    }

    // MARK: - Keeping a running session on disk

    private func makeRecorder(stream: String) -> SessionAudioRecorder? {
        SessionAudioRecorder(recordingURL: store.recordingAudioURL(for: currentMeetingID, stream: stream),
                             finalURL: store.audioURL(for: currentMeetingID, stream: stream))
    }

    /// From here until the session ends, it is on disk: marked as running,
    /// and written out every few seconds for as long as it keeps changing.
    private func beginKeepingSession() {
        let meetingID = currentMeetingID
        sessionMarker = SessionMarker(url: store.recordingMarkerURL(for: meetingID))
        if recordingActivity == nil {
            recordingActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
        }
        checkpointedRevision = -1
        lastCheckpointAt = .distantPast   // the first thing said is written at once
        checkpointTask?.cancel()
        checkpointTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.checkpointInterval * 1_000_000_000))
                guard let self, !Task.isCancelled, self.isRunning, self.currentMeetingID == meetingID else { return }
                if Date().timeIntervalSince(self.lastCheckpointAt) >= self.checkpointSpacing { self.checkpoint() }
            }
        }
    }

    /// Writes the running session to disk as it stands, unless nothing has
    /// changed since the last time. `synchronously` is for the moment the app
    /// is about to end and there may be no later.
    func checkpoint(synchronously: Bool = false) {
        guard isRunning, sessionRevision != checkpointedRevision,
              let meeting = sessionMeeting(endingAt: Date()) else { return }
        checkpointedRevision = sessionRevision
        lastCheckpointAt = Date()
        store.writeCheckpoint(meeting, synchronously: synchronously)
    }

    /// Something a checkpoint carries has changed — a line was transcribed, a
    /// note typed. Write it now, unless a checkpoint was written a moment
    /// ago; then the timer follows up. Writing on the change rather than on
    /// the clock is what puts a line on disk within a second of being said,
    /// and it holds even when the system slows a background app's timers.
    private func sessionChanged() {
        sessionRevision &+= 1
        guard isRunning, checkpointTask != nil,
              Date().timeIntervalSince(lastCheckpointAt) >= checkpointSpacing else { return }
        checkpoint()
    }

    /// The session as a Meeting: what Stop saves, and what a checkpoint
    /// carries while the recording runs. Nil until something has been said or
    /// typed.
    private func sessionMeeting(endingAt end: Date) -> Meeting? {
        guard isWorthKeeping else { return nil }
        let yours = joinedNotes
        var meeting = Meeting(
            id: currentMeetingID,
            title: Meeting.startingTitle(existing: liveTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                                         calendar: sessionEvent?.title),
            date: sessionStart,
            duration: max(0, end.timeIntervalSince(sessionStart)),
            language: language.rawValue,
            lines: Self.stored(transcript),
            notes: "",
            userNotes: yours.isEmpty ? nil : yours,
            noteBlocks: noteBlocks.isEmpty ? nil : noteBlocks,
            calendarTitle: sessionEvent?.title,
            calendarAttendees: sessionEvent?.attendees,
            frames: frames.isEmpty ? nil : frames,
            unwritten: speech?.isUnwritten == true ? true : nil)
        // Checkbox notes taken during the call flow into the action items.
        meeting.syncActionItems(fromNoteBlocks: meeting.noteBlocks)
        return meeting
    }

    /// The way from sound to words for THIS recording. What comes out of it
    /// belongs to this recording's meeting, also when another one is on the
    /// screen by the time a slow pass lands.
    private func makeSpeechSession(log: DiagnosticsLog) -> SpeechSession {
        let speech = SpeechSession(id: currentMeetingID, log: log, language: language, keepsSound: settings.keepAudio,
                                   transcriber: transcriber, sides: (you: speakerYou, others: speakerOthers))
        for (stream, speaker) in [(speech.you, speakerYou), (speech.others, speakerOthers)] {
            stream.diagnostics = { [log] in log.write($0) }
            stream.onWaiting = { [weak self, weak speech] in
                DispatchQueue.main.async {
                    // The recording on disk has to know that there is more in
                    // its sound than in its transcript.
                    guard let self, let speech, self.speech === speech, speech.isUnwritten else { return }
                    self.sessionChanged()
                }
            }
            stream.onLive = { [weak self, weak speech] id, text in
                DispatchQueue.main.async {
                    guard let self, let speech, self.speech === speech, self.isRunning, !self.discarding else { return }
                    self.liveLines[speaker] = text
                    self.liveUtterance[speaker] = id
                }
            }
            stream.onCommit = { [weak self, weak speech] id, rawText, timing in
                DispatchQueue.main.async {
                    guard let self, let speech else { return }
                    if self.speech === speech, let shown = self.liveUtterance[speaker], shown <= id {
                        // Clear the live preview only if it still shows this
                        // utterance — never wipe the preview of the next
                        // utterance already underway.
                        self.liveLines[speaker] = nil
                        self.liveUtterance[speaker] = nil
                    }
                    if let rawText { self.write(rawText, from: speaker, timing: timing, in: speech) }   // nil is silence
                    self.noteProgress(of: speech)
                }
            }
        }
        return speech
    }

    /// Takes a finished line into the conversation it was said in, and that to
    /// wherever it is shown or kept.
    private func write(_ rawText: String, from speaker: String, timing: UtteranceTiming, in speech: SpeechSession) {
        let isOnScreen = self.speech === speech
        if isOnScreen, discarding { return }
        // Names are repaired here, at the one point every finished line
        // passes through, so the live transcript, the notes, the title
        // and the saved meeting all see the same corrected text.
        let text = Self.correctingNames(rawText, names: vocabulary.terms, log: speech.log)
        guard !text.isEmpty,
              speech.conversation.add(speaker: speaker, isYou: speaker == speakerYou, text: text, timing: timing)
        else { return }
        if isOnScreen {
            transcript = speech.conversation.lines
            considerAutoStar(text, speaker: speaker, at: timing.start)
            if !isRunning { saveLateLine() }
        } else {
            store.update(speech.id) { $0.lines = Self.stored(speech.conversation.lines) }
        }
        // Deleted while its words were still coming: nobody needs the rest.
        if speech.savedAhead, !store.meetings.contains(where: { $0.id == speech.id }) { speech.gate.abandon() }
    }

    /// Repairs the spelling of the user's known names in one finished line.
    ///
    /// The custom vocabulary used to be handed to Whisper as a decoder prompt.
    /// That reached the model on roughly one pass in ten, cost a second decode
    /// on the rest, and still spelled the names wrong; see `NameCorrector`.
    /// Fixing the text afterwards is a string scan that cannot lose a line —
    /// and every substitution is written to the meeting's diagnostics, so a
    /// transcript never changes in a way no one can check.
    static func correctingNames(_ text: String, names: [String], log: DiagnosticsLog) -> String {
        guard !names.isEmpty else { return text }
        let (corrected, found) = NameCorrector.correcting(text, names: names)
        for correction in found {
            log.write("name: \"\(correction.heard)\" -> \"\(correction.name)\"")
        }
        return corrected
    }

    /// Stars a moment worth finding again, on Seal's own (see `AutoStar`):
    /// someone saying your name, a decision, a task with a deadline. Never a
    /// cluster — one of a kind every minute and a half, none within 20 seconds
    /// of another star, yours included — and at most 40 in a meeting.
    private func considerAutoStar(_ text: String, speaker: String, at: Date) {
        guard settings.autoStars, isRunning,
              let hit = AutoStar.detect(text, fromOthers: speaker == speakerOthers, userName: settings.userName)
        else { return }
        var stars: [Date] = []
        var flagged = 0
        for block in noteBlocks {
            switch NoteMark.parse(block.text) {
            case .highlight: stars.append(block.at)
            case .flagged: stars.append(block.at); flagged += 1
            default: break
            }
        }
        guard flagged < 40,
              !stars.contains(where: { abs($0.timeIntervalSince(at)) < 20 }),
              lastAutoStar[hit.reason].map({ at.timeIntervalSince($0) >= 90 }) ?? true else { return }
        lastAutoStar[hit.reason] = at
        noteBlocks.append(NoteBlock(text: AutoStar.noteText(for: hit), at: at))
        diagnosticsLog?.write("star: \(hit.reason.rawValue)")
    }

    /// Lowercased, punctuation-free, single-spaced text for echo comparison.
    static func normalizedForEcho(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// True when two committed lines are almost certainly the same phrase heard
    /// twice. Requires enough words that ordinary short replies ("yes, yes",
    /// "thank you") are never deduplicated, then accepts containment or a high
    /// word-set overlap — the two transcriptions of one phrase rarely match
    /// verbatim.
    static func isEchoPair(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        let wordsA = a.split(separator: " ")
        let wordsB = b.split(separator: " ")
        guard min(wordsA.count, wordsB.count) >= 4 else { return false }
        if a == b || a.contains(b) || b.contains(a) { return true }
        let setA = Set(wordsA)
        let setB = Set(wordsB)
        let overlap = Float(setA.intersection(setB).count)
        return overlap / Float(setA.union(setB).count) >= 0.85
    }

    /// Sound lost on the way leaves its place behind, as silence in the saved
    /// track and as time on the transcript's clock, so that what this side
    /// says next still lines up with the other.
    private func keepPlace(of side: CaptureTimeline.Side, before samples: [Float],
                           in recorder: SessionAudioRecorder?, and stream: TranscriptionStream?) {
        let lost = timeline.silenceDue(side, before: Double(samples.count) / 16_000)
        guard lost > 0 else { return }
        recorder?.appendSilence(seconds: lost)
        stream?.skip(lost)
    }

    private func handleMic(_ samples: [Float]) {
        if isPaused { return }
        keepPlace(of: .microphone, before: samples, in: micRecorder, and: micStream)
        micRecorder?.append(samples)
        let rms = AudioMonitor.rms(of: samples)
        if rms >= Self.plausibleSpeechLevel {
            voicedLock.lock()
            micVoicedSeconds += Double(samples.count) / 16_000
            voicedLock.unlock()
        }
        let now = Date()
        if now.timeIntervalSince(micMeterLast) > 0.033 {
            micMeterLast = now
            let level = AudioMonitor.displayLevel(rms)
            DispatchQueue.main.async { self.levels.mic = level }
        }
        micStream?.append(samples)
    }

    /// Decides whether a substituted microphone is earning its place. Runs on
    /// the main queue, where the capturer's device state is settled, and is
    /// triggered from the system-audio path because that is where the evidence
    /// accrues: the other side keeps talking and the mic keeps hearing nothing.
    private func judgeSubstituteMic(farSideSeconds: Double, micSeconds: Double) {
        guard isRunning, mic.substitutedForBluetooth else { return }
        let deaf = Self.substituteMicIsDeaf(farSideSeconds: farSideSeconds, micSeconds: micSeconds)
        diagnosticsLog?.write(String(
            format: "substitute mic check: %.0fs of far-side speech, %.1fs heard on the mic -> %@",
            farSideSeconds, micSeconds,
            deaf ? "FALLING BACK to the default input" : "keeping it"))
        guard deaf else { return }
        mic.fallBackToDefaultInput()
    }

    private func handleSystem(_ samples: [Float]) {
        if isPaused { return }
        keepPlace(of: .call, before: samples, in: systemRecorder, and: systemStream)
        systemRecorder?.append(samples)
        let rms = AudioMonitor.rms(of: samples)
        if rms >= Self.plausibleSpeechLevel {
            voicedLock.lock()
            systemVoicedSeconds += Double(samples.count) / 16_000
            let farSide = systemVoicedSeconds
            let heard = micVoicedSeconds
            let due = !micVerdictReached && farSide >= Self.farSideSecondsBeforeDoubt
            if due { micVerdictReached = true }
            voicedLock.unlock()
            if due {
                DispatchQueue.main.async { [weak self] in
                    self?.judgeSubstituteMic(farSideSeconds: farSide, micSeconds: heard)
                }
            }
        }
        let now = Date()
        if now.timeIntervalSince(systemMeterLast) > 0.033 {
            systemMeterLast = now
            let level = AudioMonitor.displayLevel(rms)
            DispatchQueue.main.async { self.levels.system = level }
        }
        systemStream?.append(samples)
    }

    private func appendError(_ message: String) {
        if let existing = errorMessage {
            errorMessage = existing + "\n" + message
        } else {
            errorMessage = message
        }
    }

    static func rms(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for v in samples { sum += v * v }
        return (sum / Float(samples.count)).squareRoot()
    }

    static func displayLevel(_ rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        let clamped = max(-60, min(0, db))
        return (clamped + 60) / 60
    }
}
