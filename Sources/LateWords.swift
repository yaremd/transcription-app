import Foundation

/// Writes a meeting down from its saved sound, when nobody could wait for the
/// speech model any more: Seal quit, or was cut off, before it was ready.
///
/// The sound goes the way it went while it was recorded, cut into utterances
/// at the same pauses, through the same model and into the same conversation,
/// so the meeting reads as if its words had come in time. `TranscriptPolisher`
/// is not that. It takes half a minute of one side at a time, and a side that
/// is quiet at first, as in most conversations, comes out as one long line
/// from the very beginning, ahead of what it answers.
enum LateWords {
    /// No lines when nothing could be made out.
    static func write(_ meeting: Meeting, from audio: (mic: URL?, system: URL?), names: [String],
                      candidates: [String], model: any SpeechModel, log: DiagnosticsLog) async throws -> [StoredLine] {
        let language = TranscriptLanguage(rawValue: meeting.language) ?? .auto
        let speech = SpeechSession(id: meeting.id, log: log, language: language, keepsSound: true, transcriber: model,
                                   sides: (you: "You", others: "Others"), startedAt: meeting.date)
        defer { speech.gate.abandon() }   // nothing may be left waiting at it

        let lock = NSLock()
        var said: [(isYou: Bool, text: String, timing: UtteranceTiming)] = []
        for (stream, url) in [(speech.you, audio.mic), (speech.others, audio.system)] {
            guard let url, let sound = TranscriptPolisher.loadAudio(url) else { continue }
            let isYou = stream === speech.you
            stream.diagnostics = { log.write($0) }
            stream.onCommit = { _, text, timing in
                if let text { lock.withLock { said.append((isYou, text, timing)) } }
            }
            // In pieces as small as a microphone's, which is what the pauses
            // are found by.
            for start in stride(from: 0, to: sound.count, by: 800) {
                stream.append(Array(sound[start..<min(start + 800, sound.count)]))
            }
        }
        speech.close()
        guard speech.waiting > 0 else { return [] }

        await model.begin(in: language, names: names, log: log)
        try await model.load(candidates: candidates)
        try await model.warmUp()
        speech.gate.open()
        await speech.drain()

        for utterance in lock.withLock({ said }).sorted(by: { $0.timing.start < $1.timing.start }) {
            _ = speech.conversation.add(speaker: utterance.isYou ? "You" : "Others", isYou: utterance.isYou,
                                        text: AudioMonitor.correctingNames(utterance.text, names: names, log: log),
                                        timing: utterance.timing)
        }
        return AudioMonitor.stored(speech.conversation.lines)
    }
}
