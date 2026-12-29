import Foundation

/// One recording's way from sound to words: the two sides being cut into
/// utterances, the gate those wait at until the speech model is ready, and the
/// conversation they add up to.
///
/// It outlives the recording. After Stop the last words are still on their way,
/// and when the model had to be prepared first that can be all of them, a
/// minute or more later, with the next recording already running. So what was
/// said is gathered here, and the recorder's screen only shows it.
///
/// For the main thread, except where it says otherwise.
final class SpeechSession {
    let id: UUID
    let log: DiagnosticsLog
    /// Whether the sound is saved too, so that words nobody could wait for can
    /// still be written down from it.
    let keepsSound: Bool
    /// From any thread.
    let gate = SpeechGate()
    let you: TranscriptionStream
    let others: TranscriptionStream
    var conversation = Conversation()

    /// What is spoken in it. It can be changed while it records.
    var language: TranscriptLanguage
    /// The model works for this recording now, and no longer for the one
    /// before it.
    var hasModel = false
    /// Everything said until Stop, on its way into the saved meeting. Nil
    /// while it records.
    var words: Task<Void, Never>?

    /// Set at Stop: the meeting was saved ahead of its words.
    private(set) var savedAhead = false

    /// `startedAt` is for sound that was recorded earlier.
    init(id: UUID, log: DiagnosticsLog, language: TranscriptLanguage, keepsSound: Bool,
         transcriber: any SpeechModel, sides: (you: String, others: String), startedAt: Date? = nil) {
        self.id = id
        self.log = log
        self.language = language
        self.keepsSound = keepsSound
        let gate = gate
        func stream(_ speaker: String) -> TranscriptionStream {
            TranscriptionStream(label: speaker, gate: gate, startedAt: startedAt) { samples, mode in
                await transcriber.transcribe(samples, source: speaker, mode: mode)
            }
        }
        you = stream(sides.you)
        others = stream(sides.others)
    }

    /// Utterances that have been said and not been written down. From any
    /// thread.
    var waiting: Int { you.waitingUtterances + others.waitingUtterances }

    /// Something was said that the transcript doesn't have, because the model
    /// wasn't ready in time. The meeting on disk says so (`Meeting.unwritten`),
    /// so that the words aren't forgotten when the app ends before they come.
    var isUnwritten: Bool { savedAhead || (words == nil && gate.isBehind && waiting > 0) }

    /// Asked when the gate opens and after every line. True once: when the
    /// words have caught up with the sound, which on most days is a second
    /// after the recording began.
    func catchesUp() -> Bool {
        guard gate.isBehind, gate.isOpen, waiting == 0 else { return false }
        gate.caughtUp()
        return true
    }

    /// Stop: what is being said ends here, and what isn't written down yet is
    /// noted before the meeting is saved.
    func close() {
        you.flush()
        others.flush()
        savedAhead = gate.isBehind && waiting > 0
    }

    /// Returns once every utterance has been through the model, or been given
    /// up on. From any thread.
    func drain() async {
        await you.drain()
        await others.drain()
    }
}

/// What was said in one recording, turn by turn, from both sides.
struct Conversation {
    private(set) var lines: [TranscriptLine] = []

    /// Echo guard: with the raw mic (no echo cancellation), call audio played
    /// through speakers reaches the mic too, so the other side's phrase can
    /// land twice: once as "Others", once as a ghost "You". A "You" line that
    /// closely matches an "Others" line said around the same time is dropped,
    /// and when the "Others" copy arrives *after* the ghost, the ghost already
    /// in the transcript is removed.
    private struct Heard {
        let id = UUID()
        let isYou: Bool
        let normalized: String
        /// The utterance exactly as it was placed, so it can be pulled back
        /// out of a turn that has since merged other utterances into it.
        let fragment: String
        /// When it was said, by the sound's own clock. When it was written
        /// down says nothing: with the model late, a minute of talk is written
        /// down in a few seconds, and one side can be far ahead of the other.
        let end: Date
        let lineID: UUID
    }
    private var heard: [Heard] = []
    private static let echoWindow: TimeInterval = 12

    /// A speaker's continuous turn reaches us as several utterances (the
    /// stream cuts one at every 0.85 s pause), and shown as separate lines it
    /// reads as stutter rather than speech. Utterances this close together are
    /// rejoined into one turn, the way the offline polisher already does.
    private static let turnMergeGap: TimeInterval = 2.0
    /// …but a turn stops absorbing once it is this long, so a speaker who
    /// barely pauses still produces readable paragraphs instead of one wall.
    private static let turnMergeCharacterCap = 600

    /// Places an utterance at the moment it was spoken, merged into the
    /// speaker's turn when it continues one. False when it was only the mic's
    /// echo of the call, and was dropped.
    mutating func add(speaker: String, isYou: Bool, text: String, timing: UtteranceTiming) -> Bool {
        let normalized = AudioMonitor.normalizedForEcho(text)
        let twins = heard.filter {
            $0.isYou != isYou && abs($0.end.timeIntervalSince(timing.end)) <= Self.echoWindow
                && AudioMonitor.isEchoPair(normalized, $0.normalized)
        }
        if isYou {
            // The call's phrase already landed as "Others"; this is its echo.
            if !twins.isEmpty { return false }
        } else {
            // The echo was written down *before* the real thing: take the
            // ghost "You" copy back out.
            twins.forEach { remove($0) }
        }
        let lineID = lines.place(speaker: speaker, text: text, timing: timing,
                                 mergeGap: Self.turnMergeGap, characterCap: Self.turnMergeCharacterCap)
        heard.append(Heard(isYou: isYou, normalized: normalized, fragment: text, end: timing.end, lineID: lineID))
        return true
    }

    /// Pulls one echoed utterance back out. Its turn may have merged other
    /// utterances in since, so only the matching fragment goes: the line
    /// survives unless that fragment was all of it.
    private mutating func remove(_ ghost: Heard) {
        heard.removeAll { $0.id == ghost.id }
        guard let index = lines.firstIndex(where: { $0.id == ghost.lineID }) else { return }
        lines[index].fragments.removeAll { $0 == ghost.fragment }
        if lines[index].fragments.isEmpty { lines.remove(at: index) }
    }
}
