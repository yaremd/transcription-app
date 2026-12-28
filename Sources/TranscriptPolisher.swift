import AVFoundation
import Foundation
import WhisperKit

/// Re-transcribes a finished meeting from its saved audio with the accurate
/// model, replacing the rough live lines with a clean, full-context pass —
/// the live view optimizes for speed, this pass optimizes for the record.
/// Loads its own WhisperKit instance so the live transcriber is untouched,
/// and releases it when the pass ends.
actor TranscriptPolisher {
    struct PolishError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Accuracy first — full large-v3 before the faster distillations.
    private static let modelCandidates = ["large-v3", "large-v3_turbo", "large-v3-v20240930_turbo", "small"]

    /// Transcribes both saved streams and interleaves them chronologically.
    /// `meeting.date` anchors segment times to wall-clock so note links keep
    /// working after the replacement.
    /// `models` is for a first transcript of a recording made elsewhere, which
    /// is made with the model chosen in Settings rather than the slow one.
    func polish(meeting: Meeting, micURL: URL?, systemURL: URL?, vocabulary: [String],
                models: [String]? = nil) async throws -> [StoredLine] {
        var pipe: WhisperKit?
        var lastError: Error?
        for name in models ?? Self.modelCandidates {
            do {
                pipe = try await WhisperKit(WhisperModelStore.config(model: name, prewarm: true))
                break
            } catch {
                lastError = error
            }
        }
        guard let pipe else {
            throw PolishError(message: "Couldn't load the speech model. \(lastError?.localizedDescription ?? "")")
        }

        var options = DecodingOptions()
        options.task = .transcribe
        options.skipSpecialTokens = true
        options.suppressBlank = true
        options.temperatureFallbackCount = 2
        options.withoutTimestamps = false   // times are what let the two sides interleave
        if let code = TranscriptLanguage(rawValue: meeting.language)?.code {
            options.language = code
            options.detectLanguage = false
        }
        // In auto mode the language is chosen per stream below — but always
        // from the languages the user actually speaks, never free detection
        // across Whisper's 99 (which loves calling Ukrainian "Russian").
        let allowed = TranscriptLanguage(rawValue: meeting.language)?.allowedCodes ?? ["uk", "en"]
        if !vocabulary.isEmpty, let tokenizer = pipe.tokenizer {
            options.promptTokens = Array(
                tokenizer.encode(text: " " + vocabulary.joined(separator: ", "))
                    .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
                    .prefix(120))
        }
        let ruSuppress = Self.russianMarkerTokens(pipe: pipe)

        // When acoustic detection has nothing usable to say, the meeting's own
        // live transcript is real evidence of its language — better than the
        // allowed list's order, which is a guess.
        let scriptFallback = Self.scriptMajorityLanguage(of: meeting.lines, allowed: allowed)

        // A recording of a room has everybody in one stream, answering each
        // other without a pause. Its sentences are kept apart until the voices
        // are known (`Meeting.joiningTurns`).
        let gap = meeting.importedFrom == nil ? 1.2 : -.infinity

        var utterances: [(speaker: String, start: Double, text: String)] = []
        if let micURL, let audio = Self.loadAudio(micURL) {
            utterances += try await transcribeStream(pipe: pipe, audio: audio, speaker: "You",
                                                     options: options, allowed: allowed,
                                                     fallback: scriptFallback, ruSuppress: ruSuppress, gap: gap)
        }
        if let systemURL, let audio = Self.loadAudio(systemURL) {
            utterances += try await transcribeStream(pipe: pipe, audio: audio, speaker: "Others",
                                                     options: options, allowed: allowed,
                                                     fallback: scriptFallback, ruSuppress: ruSuppress, gap: gap)
        }
        guard !utterances.isEmpty else {
            throw PolishError(message: "The saved audio contained nothing transcribable.")
        }
        utterances.sort { $0.start < $1.start }

        // The pass reports where each utterance starts but not where it ends;
        // for matching voices to lines, a line plausibly runs until its own
        // stream speaks again — capped, since a monologue arrives as many
        // separate utterances anyway.
        var endsAt: [Int: Double] = [:]
        var lastIndexBySpeaker: [String: Int] = [:]
        for (index, utterance) in utterances.enumerated() {
            if let previous = lastIndexBySpeaker[utterance.speaker] {
                endsAt[previous] = utterance.start
            }
            lastIndexBySpeaker[utterance.speaker] = index
        }

        // Interleave and drop echo ghosts: a "You" line that duplicates an
        // "Others" phrase spoken within the same ~12 s came from the speakers,
        // not the user.
        var lines: [StoredLine] = []
        for (index, utterance) in utterances.enumerated() {
            if utterance.speaker == "You" {
                let normalized = AudioMonitor.normalizedForEcho(utterance.text)
                let isGhost = utterances.contains {
                    $0.speaker == "Others"
                        && abs($0.start - utterance.start) < 12
                        && AudioMonitor.isEchoPair(normalized, AudioMonitor.normalizedForEcho($0.text))
                }
                if isGhost { continue }
            }
            let end = min(endsAt[index] ?? utterance.start + 15, utterance.start + 15)
            lines.append(StoredLine(speaker: utterance.speaker,
                                    text: utterance.text,
                                    at: meeting.date.addingTimeInterval(utterance.start),
                                    start: utterance.start,
                                    end: max(end, utterance.start + 1)))
        }
        // This pass replaces the transcript wholesale, so it has to repair the
        // names itself — the live path's correction went out with the lines it
        // is replacing. See `NameCorrector`.
        return NameCorrector.correcting(lines, names: vocabulary).lines
    }

    /// One stream, full length. Whisper's sentence-ish segments are merged
    /// into utterances wherever the gap between them stays under `gap`.
    /// In auto mode the stream's language is decided here — detected once on
    /// the stream's opening, clamped to the allowed set — so the two sides of
    /// a call can be different languages, but neither can drift off into one
    /// nobody was speaking.
    private func transcribeStream(pipe: WhisperKit, audio: [Float], speaker: String,
                                  options: DecodingOptions, allowed: [String],
                                  fallback: String?,
                                  ruSuppress: [Int], gap: Double) async throws -> [(String, Double, String)] {
        guard audio.count >= 1600 else { return [] }
        var options = options
        if options.language == nil {
            // interpretDetection, not raw langProbs: WhisperKit reports only
            // the winning language (as a LOG prob), and reading the absent one
            // as 0 used to *invert* the choice — an English meeting polished
            // itself into forced-Ukrainian. Out-of-set picks fall back to the
            // script of the live transcript, then the allowed list's head.
            if allowed.count == 1 {
                options.language = allowed.first
            } else if let detection = try? await pipe.detectLangauge(audioArray: Array(audio.prefix(30 * 16_000))),
                      let top = Transcriber.interpretDetection(detection, allowed: allowed) {
                options.language = top.code
            } else {
                options.language = fallback ?? allowed.first
            }
            options.detectLanguage = false
        }
        if options.language == "uk" {
            options.supressTokens = ruSuppress
        }
        let results = try await pipe.transcribe(audioArray: audio, decodeOptions: options)

        var merged: [(String, Double, String)] = []
        var text = ""
        var start = 0.0
        var lastEnd = -10.0
        for segment in results.flatMap({ $0.segments }) {
            guard SegmentQuality.rejection(segment) == nil else { continue }
            let piece = SegmentQuality.stripped(segment.text)
            guard !piece.isEmpty else { continue }
            if Double(segment.start) - lastEnd > gap, !text.isEmpty {
                merged.append((speaker, start, text))
                text = ""
            }
            if text.isEmpty { start = Double(segment.start) }
            text += (text.isEmpty ? "" : " ") + piece
            lastEnd = Double(segment.end)
        }
        if !text.isEmpty { merged.append((speaker, start, text)) }
        return merged.filter {
            !SegmentQuality.hallucinationPhrases.contains(AudioMonitor.normalizedForEcho($0.2))
        }
    }

    /// Which allowed language the live transcript's script points to — real
    /// evidence from the meeting itself, for when detection is unusable.
    static func scriptMajorityLanguage(of lines: [StoredLine], allowed: [String]) -> String? {
        var cyrillic = 0, latin = 0
        for scalar in lines.map(\.text).joined().unicodeScalars {
            switch scalar.value {
            case 0x0400...0x04FF: cyrillic += 1
            case 0x0041...0x005A, 0x0061...0x007A: latin += 1
            default: break
            }
        }
        guard cyrillic != latin else { return nil }
        let code = cyrillic > latin ? "uk" : "en"
        return allowed.contains(code) ? code : nil
    }

    /// Token ids containing letters Ukrainian never uses (ы э ъ ё) —
    /// suppressed while decoding as Ukrainian so Russian output is impossible.
    private static func russianMarkerTokens(pipe: WhisperKit) -> [Int] {
        guard let tokenizer = pipe.tokenizer else { return [] }
        let markers = CharacterSet(charactersIn: "ыЫэЭъЪёЁ")
        var found: [Int] = []
        for id in 0..<tokenizer.specialTokens.specialTokenBegin
        where tokenizer.decode(tokens: [id]).rangeOfCharacter(from: markers) != nil {
            found.append(id)
        }
        return found
    }

    /// Reads a saved stream back as 16 kHz mono Float (the recorder wrote it
    /// in that shape; resample defensively if a file ever differs).
    private static func loadAudio(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        do { try file.read(into: buffer) } catch { return nil }
        if format.sampleRate == 16_000, format.channelCount == 1,
           format.commonFormat == .pcmFormatFloat32, let data = buffer.floatChannelData {
            return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        }
        return AudioResampler().resample(buffer)
    }
}
