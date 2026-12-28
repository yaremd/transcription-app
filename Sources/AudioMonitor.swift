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
    @Published var mic: Float = 0
    @Published var system: Float = 0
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
    @Published var statusMessage = "Press Start. You and the call will both be transcribed."
    @Published var modelStatus = ""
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
    let levels = AudioLevels()
    /// Whether this session records system audio — a per-session snapshot of
    /// the setting, so the UI describes the session actually running.
    @Published private(set) var systemAudioOn = true
    private var liveUtterance: [String: Int] = [:]   // which utterance each live line shows
    @Published var language: TranscriptLanguage = .auto {
        didSet {
            let lang = language
            Task { await transcriber.setLanguagePolicy(forced: lang.code, allowed: lang.allowedCodes) }
        }
    }
    /// Chosen in Settings → Recording, and remembered. Never changed while a
    /// recording runs: switching unloads the model the session is using.
    @Published var speed: TranscriptionSpeed = .saved {
        didSet {
            UserDefaults.standard.set(speed.rawValue, forKey: TranscriptionSpeed.defaultsKey)
            Task { await transcriber.reset() }   // reload the matching model on next Start
        }
    }

    // Notes (Stage 3)
    @Published var notes: String = ""
    @Published var isGeneratingNotes = false
    @Published var notesError: String?

    // Human-in-the-loop rough notes + selected template (Stage 4).
    // Notes are timestamped blocks so each one anchors to the moment of the
    // conversation it was written in.
    @Published var noteBlocks: [NoteBlock] = [] { didSet { sessionChanged() } }
    @Published var template: NotesTemplate = .general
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

    /// The notes as plain text — what generation prompts and exports consume.
    var joinedNotes: String {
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

    func deleteNoteBlock(_ id: UUID) {
        noteBlocks.removeAll { $0.id == id }
    }

    /// The live session's notes as the AI reads them: checkbox state spelled
    /// out, starred moments marked IMPORTANT and grounded with what was being
    /// said around them (mirrors Meeting.notesForAI for the saved copy).
    var notesForAIDuringSession: String {
        noteBlocks.map { block in
            switch NoteMark.parse(block.text) {
            case .plain(let s): return s
            case .bullet(let s): return "- " + s
            case .task(let done, let body): return (done ? "[done] " : "[todo] ") + body
            case .highlight(let s):
                var line = "★ IMPORTANT"
                if !s.isEmpty { line += ": " + s }
                if let near = transcript.min(by: {
                    abs($0.at.timeIntervalSince(block.at)) < abs($1.at.timeIntervalSince(block.at))
                }), abs(near.at.timeIntervalSince(block.at)) < 30 {
                    line += " (said around then: \"\(near.text.prefix(160))\")"
                }
                return line
            case .flagged(let s):
                return "★ IMPORTANT (flagged by Seal) — " + s
            }
        }.joined(separator: "\n")
    }

    /// Describes where notes are generated, for the UI.
    var notesEngineLabel: String {
        settings.usingCloudNotes ? "your cloud model" : "on-device AI"
    }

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

    init(store: MeetingStore, vocabulary: VocabularyStore, settings: AppSettings) {
        self.store = store
        self.vocabulary = vocabulary
        self.settings = settings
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
        Task { [transcriber] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.speechIdleCheckEvery * 1_000_000_000))
                await transcriber.releaseIfIdle(minIdle: Self.speechIdleUnloadAfter)
            }
        }
    }

    private let speakerYou = "You"
    private let speakerOthers = "Others"

    /// Echo guard: with the raw mic (no echo cancellation), call audio played
    /// through speakers reaches the mic too, so the other side's phrase can
    /// land twice — once as "Others", once as a ghost "You". Committed lines
    /// are remembered briefly; a "You" line that closely matches a recent
    /// "Others" line is dropped, and when the "Others" copy arrives *after*
    /// the ghost, the already-shown ghost is removed retroactively.
    private struct RecentCommit {
        let id = UUID()
        let speaker: String
        let normalized: String
        /// The utterance exactly as committed, so it can be pulled back out of
        /// a turn that has since merged other utterances into it.
        let fragment: String
        let at: Date
        let lineID: UUID
    }
    private var recentCommits: [RecentCommit] = []
    private let echoWindowSeconds: TimeInterval = 12

    /// A speaker's continuous turn reaches us as several utterances — the
    /// stream cuts one at every 0.85 s pause — and shown as separate lines it
    /// reads as stutter rather than speech. Utterances this close together are
    /// rejoined into one turn, the way the offline polisher already does.
    private let turnMergeGap: TimeInterval = 2.0
    /// …but a turn stops absorbing once it is this long, so a speaker who
    /// barely pauses still produces readable paragraphs instead of one wall.
    private let turnMergeCharacterCap = 600

    private let mic = MicCapturer()
    private let system = SystemAudioCapturer()
    private let transcriber = Transcriber()
    private let notesGenerator = NotesGenerator()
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

    /// Loads the transcription model in the background so the first ⌘N of the
    /// app run starts hearing immediately instead of behind a warm-up.
    func prewarmModel() {
        let candidates = speed.modelCandidates
        Task { [transcriber] in
            guard !(await transcriber.isLoaded) else { return }
            try? await transcriber.load(candidates: candidates)
        }
    }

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
        if DemoMode.isActive, ProcessInfo.processInfo.environment["SEAL_DEMO_ALLOW_CAPTURE"] != "1" {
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
        transcript = []
        liveLines = [:]
        liveUtterance = [:]
        recentCommits = []
        voicedLock.lock()
        micVoicedSeconds = 0
        systemVoicedSeconds = 0
        micVerdictReached = false
        voicedLock.unlock()
        notes = ""
        notesError = nil
        noteBlocks = []
        liveTitle = ""
        frames = []
        isPaused = false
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
        if event == nil, settings.calendarContextEnabled, EntitlementService.shared?.allows(.calendarContext) == true {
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
        levels.mic = 0
        levels.system = 0
        lastAutoStar = [:]
        isRunning = true
        statusMessage = "Getting ready…"
        startSlideCatcher()

        // Load (and warm up) the model BEFORE capturing, so the first phrase
        // isn't lost and the first transcription isn't slow. After the first
        // time in a session the model is already loaded, so this is instant.
        Task { [weak self] in
            guard let self else { return }
            if !(await self.transcriber.isLoaded) {
                await MainActor.run { self.modelStatus = "Preparing the speech model…" }
                do {
                    try await self.transcriber.load(candidates: self.speed.modelCandidates)
                } catch {
                    await MainActor.run {
                        self.appendError("Model load failed: \(error.localizedDescription)")
                        self.modelStatus = ""
                        self.statusMessage = "Couldn't start."
                        self.isRunning = false
                    }
                    return
                }
            }
            await self.transcriber.beginSession()
            await self.transcriber.setLanguagePolicy(forced: self.language.code, allowed: self.language.allowedCodes)
            await self.transcriber.setVocabulary(self.vocabulary.terms)
            await MainActor.run {
                guard self.isRunning else { return }   // user pressed Stop while loading
                // Once capture is live the control bar itself is the proof —
                // a lingering "ready" message would just be noise.
                self.modelStatus = ""
                self.beginCapture()
            }
        }
    }

    private func beginCapture() {
        let diag = DiagnosticsLog(url: store.diagnosticsURL(for: currentMeetingID))
        diagnosticsLog = diag
        mic.preferredUID = settings.preferredMicUID.isEmpty ? nil : settings.preferredMicUID
        systemAudioOn = settings.captureSystemAudio
        diag.write("session start — speed=\(speed.rawValue) language=\(language.rawValue) keepAudio=\(settings.keepAudio) mic=\(settings.preferredMicUID.isEmpty ? "automatic" : settings.preferredMicName) systemAudio=\(settings.captureSystemAudio ? "on" : "off")")
        Task { [transcriber] in
            await transcriber.setDiagnostics { diag.write($0) }
        }

        micStream = makeStream(for: speakerYou)
        systemStream = makeStream(for: speakerOthers)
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

        do {
            try mic.start()
        } catch {
            appendError("Microphone: \(error.localizedDescription)")
        }
        if settings.captureSystemAudio {
            system.start()
            statusMessage = "Listening… speak, and play the call for the \"Others\" side."
        } else {
            statusMessage = "Listening… (call audio is off — only your microphone is recorded)."
        }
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
    /// or something typed. Seal's own stars alone are not.
    private var isWorthKeeping: Bool {
        !transcript.isEmpty || noteBlocks.contains { block in
            if case .flagged = NoteMark.parse(block.text) { return false }
            return !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func stop() {
        commitDraft()
        #if DEBUG
        if isDemoSession { endDemoSession(); return }
        #endif
        teardownCapture(flush: true)
        Task { await transcriber.endSession() }   // recording done — Whisper may be freed for notes once idle
        sessionEnd = Date()
        // The meeting is saved: the checkpoint that stood in for it can go.
        // If the save failed it stays, and the next launch recovers from it.
        if persistCurrentSession() { store.removeCheckpoint(for: currentMeetingID) }
        // A session with nothing said and nothing typed saves nothing — its
        // captures go with it.
        if !isWorthKeeping { store.deleteFrames(for: currentMeetingID) }
        statusMessage = isWorthKeeping ? "Saved to your library." : "Stopped."
        autoTitleCurrentSession()
        identifySpeakersAfterStop()
        finish()
    }

    /// Hands a saved session to the window, or says why there is nothing to
    /// open.
    private func finish() {
        if isWorthKeeping {
            finishedMeetingID = currentMeetingID
        } else {
            showNotice("Nothing was said, so there was nothing to save.")
        }
    }

    /// After Stop: tell the far side's voices apart in the saved system audio
    /// and write them onto the meeting's lines. Fire-and-forget on purpose —
    /// takes ~10–30 s for a long meeting on Apple silicon, arrives alongside
    /// the auto-title, and failure leaves the transcript exactly as saved.
    /// First ever run downloads the diarization models, like Whisper's.
    private func identifySpeakersAfterStop() {
        let meetingID = currentMeetingID
        guard settings.keepAudio,
              transcript.contains(where: { $0.speaker == speakerOthers }) else { return }
        // Speaker identification is on the Pro side of the line (during the
        // trial it's on for everyone). The manual button carries the same
        // gate, plus the upgrade sheet.
        guard EntitlementService.shared?.allows(.speakerSplit) == true else { return }
        let diag = diagnosticsLog
        // The call audio only becomes its final file once the session has
        // settled — and by then the last lines said are in the meeting too.
        let settled = settling
        Task { @MainActor [weak self] in
            await settled?.value
            guard let self else { return }
            if let problem = await SpeakerLabeler.identify(meetingID: meetingID, store: self.store) {
                diag?.write("diarize: \(problem)")
            } else if let meeting = self.store.meetings.first(where: { $0.id == meetingID }) {
                let voices = SpeakerLabeler.voices(in: meeting.lines)
                let labeled = meeting.lines.filter { $0.voice != nil }.count
                diag?.write("diarize: \(voices.count) voice(s), \(labeled) lines labeled")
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
        guard !transcript.isEmpty || !noteBlocks.isEmpty || !notes.isEmpty || !liveLines.isEmpty else { return }
        currentMeetingID = UUID()
        titlingMeetingID = nil
        transcript = []
        liveLines = [:]
        liveUtterance = [:]
        recentCommits = []
        notes = ""
        notesError = nil
        noteBlocks = []
        liveTitle = ""
        frames = []
        errorMessage = nil
        clearNotice()
        statusMessage = "Press Start. You and the call will both be transcribed."
    }

    /// Names the finished session after its content ("New transcription" →
    /// e.g. "Q3 pricing and rollout plan"). Runs in the background and stays
    /// hands-off: it only ever replaces the placeholder title, so a name the
    /// user typed is never overwritten. Silent on failure (e.g. Ollama not
    /// running) — the placeholder simply remains.
    private func autoTitleCurrentSession() {
        let meetingID = currentMeetingID
        let text = transcript.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
        guard text.count >= 80 else { return }   // too little content to name
        guard store.meetings.first(where: { $0.id == meetingID })?.title == Meeting.defaultTitle else { return }
        guard titlingMeetingID != meetingID else { return }   // one attempt at a time
        titlingMeetingID = meetingID
        let hint = language.notesHint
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
            statusMessage = "Paused."
        } else {
            timeline.resume()
            statusMessage = "Listening…"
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
        notes = ""
        noteBlocks = []
        draft.text = ""
        frames = []
        statusMessage = "Discarded."
    }

    /// Ends capture. `flush` is true for Stop — what is buffered is transcribed
    /// and the audio kept — and false for Discard, which keeps nothing.
    private func teardownCapture(flush: Bool) {
        isRunning = false   // set first so an in-flight model-load Task won't start capture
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
        if flush {
            micStream?.flush()
            systemStream?.flush()
        }
        let streams = flush ? [micStream, systemStream].compactMap { $0 } : []
        micStream = nil
        systemStream = nil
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
        settling = Task { [store] in
            await audio.value
            await MainActor.run { store.audioDidChange() }
            for stream in streams { await stream.drain() }
            // A commit reports on the main queue; one turn of it and the last
            // line is in the transcript, and saved.
            await MainActor.run {}
        }
        levels.mic = 0
        levels.system = 0
        recordingStart = nil
        clearNotice()
        // Detach the tap before closing, so a straggling final pass can't write
        // into a closed file. Closing is idempotent either way.
        let finished = diagnosticsLog
        diagnosticsLog = nil
        Task { [transcriber] in
            await transcriber.setDiagnostics(nil)
            finished?.write("session end")
            finished?.close()
        }
    }

    /// Sends the finished transcript to the local LLM and produces notes.
    func generateNotes() {
        let text = transcript
            .map { "\($0.speaker): \($0.text)" }
            .joined(separator: "\n")
        guard !text.isEmpty else {
            notesError = "There's no transcript to summarize yet."
            return
        }
        notes = ""
        notesError = nil
        isGeneratingNotes = true
        let hint = language.notesHint
        let jotted = notesForAIDuringSession
        let tmpl = template
        let backend: NotesBackend = settings.usingCloudNotes
            ? .cloudOpenAICompatible(baseURL: settings.cloudBaseURL, apiKey: settings.cloudAPIKey, model: settings.cloudModel)
            : .localEmbedded(model: settings.embeddedModelID)
        let meetingID = currentMeetingID
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.notesGenerator.generate(transcript: text, userNotes: jotted, template: tmpl, languageHint: hint, backend: backend)
                await MainActor.run {
                    self.isGeneratingNotes = false
                    if self.currentMeetingID == meetingID {
                        self.notes = result
                        self.persistCurrentSession()   // save the generated notes into the stored meeting
                    } else if var meeting = self.store.meetings.first(where: { $0.id == meetingID }) {
                        // The screen moved on to a new session meanwhile —
                        // the notes still belong to their meeting.
                        meeting.notes = result
                        self.store.save(meeting)
                    }
                }
            } catch {
                await MainActor.run {
                    self.isGeneratingNotes = false
                    if self.currentMeetingID == meetingID { self.notesError = error.localizedDescription }
                }
            }
        }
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
                })
        }
    }

    /// Reads the capture's text (unless the catcher already has), writes the
    /// image beside the meeting, and adds the frame to the session (and to
    /// the saved meeting, if it has been saved yet).
    private func file(_ image: CGImage, text known: String? = nil, sourceApp: String?, at: Date,
                      meetingID: UUID, caught: Bool = false) async {
        let text: String
        if let known {
            text = known
        } else {
            text = (try? await ScreenTextReader.text(in: image)) ?? ""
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
            guard currentMeetingID == meetingID else { return }   // the session moved on
            frames.append(frame)
            frames.sort { $0.at < $1.at }
            if store.meetings.contains(where: { $0.id == meetingID }) { persistCurrentSession() }
            let lines = text.split(separator: "\n").count
            diagnosticsLog?.write("screen: \(caught ? "caught" : "captured") \(sourceApp ?? "display"), \(text.count) chars in \(lines) lines")
            if caught, !settings.slideCatchIntroduced {
                settings.slideCatchIntroduced = true
                showNotice("Seal kept a slide that was shared. You can turn this off in Settings, Recording.", for: 12)
            } else if caught {
                showNotice("Kept the slide that was shared.", for: 4)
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
        transcript = []
        liveLines = [:]
        notes = ""
        notesError = nil
        noteBlocks = []
        liveTitle = ""
        frames = []
        isPaused = false
        discarding = false
        sessionStart = Date()
        sessionEnd = sessionStart
        recordingStart = sessionStart
        currentMeetingID = UUID()
        begin(for: event)
        isRunning = true
        statusMessage = "Listening…"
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
        statusMessage = isWorthKeeping ? "Saved to your library." : "Stopped."
        finish()
    }
    #endif

    /// Saves the current session as a meeting (idempotent by id). Called after
    /// Stop, when a late transcript line arrives, and after notes are generated.
    /// False only when there was something to save and the disk refused it.
    @discardableResult
    private func persistCurrentSession() -> Bool {
        guard let meeting = sessionMeeting(endingAt: sessionEnd) else { return true }
        return store.save(meeting)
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
    /// typed. Preserves an existing title/notes so a re-save never clobbers
    /// them.
    private func sessionMeeting(endingAt end: Date) -> Meeting? {
        guard isWorthKeeping else { return nil }
        // Carry each line's commit time into the saved meeting — it's what lets
        // notes anchor to the transcript moment they were written in. Without
        // it every saved line has a nil timestamp and note→transcript jumps
        // have nothing to aim at.
        // The live line's id is kept too: Ask's conversation remembers lines
        // by id, so the meeting's saved copy continues the conversation its
        // live copy started instead of re-reading the whole transcript.
        let lines = transcript.map {
            StoredLine(id: $0.id, speaker: $0.speaker, text: $0.text, at: $0.at,
                       start: $0.startOffset, end: $0.endOffset)
        }
        let existing = store.meetings.first { $0.id == currentMeetingID }
        let joined = joinedNotes
        let jottedToStore: String? = joined.isEmpty ? existing?.userNotes : joined
        let blocksToStore: [NoteBlock]? = noteBlocks.isEmpty ? existing?.noteBlocks : noteBlocks
        var meeting = Meeting(
            id: currentMeetingID,
            title: Meeting.startingTitle(existing: liveTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                    ? existing?.title : liveTitle,
                                         calendar: sessionEvent?.title),
            date: sessionStart,
            duration: max(0, end.timeIntervalSince(sessionStart)),
            language: language.rawValue,
            lines: lines,
            notes: notes.isEmpty ? (existing?.notes ?? "") : notes,
            userNotes: jottedToStore,
            noteBlocks: blocksToStore,
            templateID: template.id,
            tags: existing?.tags,
            folder: existing?.folder,
            actionItems: existing?.actionItems,
            calendarTitle: sessionEvent?.title ?? existing?.calendarTitle,
            calendarAttendees: sessionEvent?.attendees ?? existing?.calendarAttendees,
            frames: frames.isEmpty ? existing?.frames : frames)
        // Checkbox notes taken during the call flow into the action items.
        meeting.syncActionItems(fromNoteBlocks: blocksToStore)
        return meeting
    }

    private func makeStream(for speaker: String) -> TranscriptionStream {
        // The stream belongs to THIS session's meeting. If a slow final pass
        // lands after the screen was reset (or a new session started), its
        // line goes straight into the stored meeting, not the fresh screen.
        let sessionMeetingID = currentMeetingID
        let stream = TranscriptionStream(label: speaker) { [transcriber] samples, mode in
            await transcriber.transcribe(samples, source: speaker, mode: mode)
        }
        if let diagnosticsLog { stream.diagnostics = { diagnosticsLog.write($0) } }
        stream.onLive = { [weak self] id, text in
            DispatchQueue.main.async {
                guard let self, self.isRunning, !self.discarding,
                      self.currentMeetingID == sessionMeetingID else { return }
                self.liveLines[speaker] = text
                self.liveUtterance[speaker] = id
            }
        }
        stream.onCommit = { [weak self] id, rawText, timing in
            DispatchQueue.main.async {
                guard let self else { return }
                // Names are repaired here, at the one point every finished line
                // passes through, so the live transcript, the notes, the title
                // and the saved meeting all see the same corrected text.
                let text = rawText.map { self.correctingNames($0) }
                guard self.currentMeetingID == sessionMeetingID else {
                    // Straggler from a session no longer on screen.
                    if let text, !text.isEmpty {
                        self.appendToStoredMeeting(sessionMeetingID, speaker: speaker,
                                                   text: text, at: timing.start)
                    }
                    return
                }
                // Clear the live preview only if it still shows this utterance —
                // never wipe the preview of the next utterance already underway.
                if let shown = self.liveUtterance[speaker], shown <= id {
                    self.liveLines[speaker] = nil
                    self.liveUtterance[speaker] = nil
                }
                guard let text, !self.discarding else { return }   // silence, or dropped session
                self.commitLine(speaker: speaker, text: text, timing: timing)
                if !self.isRunning {
                    // A late line landed after Stop: save it, and (re)try the
                    // auto-title now that there is more/any content.
                    self.persistCurrentSession()
                    self.autoTitleCurrentSession()
                }
            }
        }
        return stream
    }

    /// Repairs the spelling of the user's known names in one finished line.
    ///
    /// The custom vocabulary used to be handed to Whisper as a decoder prompt.
    /// That reached the model on roughly one pass in ten, cost a second decode
    /// on the rest, and still spelled the names wrong; see `NameCorrector`.
    /// Fixing the text afterwards is a string scan that cannot lose a line —
    /// and every substitution is written to the meeting's diagnostics, so a
    /// transcript never changes in a way no one can check.
    private func correctingNames(_ text: String) -> String {
        let terms = vocabulary.terms
        guard !terms.isEmpty else { return text }
        let (corrected, found) = NameCorrector.correcting(text, names: terms)
        for correction in found {
            diagnosticsLog?.write("name: \"\(correction.heard)\" -> \"\(correction.name)\"")
        }
        return corrected
    }

    /// Appends a straggler line to an already-saved meeting (no echo dedupe —
    /// by this point the session is closed and the line was worth keeping).
    private func appendToStoredMeeting(_ meetingID: UUID, speaker: String, text: String, at: Date) {
        guard var meeting = store.meetings.first(where: { $0.id == meetingID }) else { return }
        meeting.lines.append(StoredLine(speaker: speaker, text: text, at: at))
        store.save(meeting)
    }

    /// Places a final line in the transcript: at the moment it was spoken,
    /// merged into the speaker's turn when it continues one, and dropped
    /// outright when it is only the mic's echo of the call audio.
    private func commitLine(speaker: String, text: String, timing: UtteranceTiming) {
        let now = Date()
        recentCommits.removeAll { now.timeIntervalSince($0.at) > echoWindowSeconds }
        let normalized = AudioMonitor.normalizedForEcho(text)

        if speaker == speakerYou {
            // The call's phrase already landed as "Others"; this is its echo.
            let isGhost = recentCommits.contains {
                $0.speaker == speakerOthers && AudioMonitor.isEchoPair(normalized, $0.normalized)
            }
            if isGhost { return }
        } else {
            // The echo transcribed *faster* than the real thing: remove the
            // ghost "You" copy that is already on screen.
            let ghosts = recentCommits.filter {
                $0.speaker == speakerYou && AudioMonitor.isEchoPair(normalized, $0.normalized)
            }
            if !ghosts.isEmpty {
                ghosts.forEach(removeGhostFragment)
                let ghostIDs = Set(ghosts.map(\.id))
                recentCommits.removeAll { ghostIDs.contains($0.id) }
            }
        }

        let lineID = transcript.place(speaker: speaker, text: text, timing: timing,
                                      mergeGap: turnMergeGap, characterCap: turnMergeCharacterCap)
        recentCommits.append(RecentCommit(speaker: speaker, normalized: normalized,
                                          fragment: text, at: now, lineID: lineID))
        considerAutoStar(text, speaker: speaker, at: timing.start)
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

    /// Pulls one echoed utterance back out of the transcript. Its turn may have
    /// merged other utterances in since, so only the matching fragment goes —
    /// the line survives unless that fragment was all of it.
    private func removeGhostFragment(_ ghost: RecentCommit) {
        guard let index = transcript.firstIndex(where: { $0.id == ghost.lineID }) else { return }
        transcript[index].fragments.removeAll { $0 == ghost.fragment }
        if transcript[index].fragments.isEmpty { transcript.remove(at: index) }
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
