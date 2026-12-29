import AVFoundation
import CoreML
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
    /// `voices` is where somebody talks in the system audio, when that has been
    /// found out already. Otherwise it goes by loudness.
    func polish(meeting: Meeting, micURL: URL?, systemURL: URL?, vocabulary: [String], models: [String]? = nil,
                voices: [VoicedWindows.Span]? = nil) async throws -> [StoredLine] {
        var pipe: WhisperKit?
        var lastError: Error?
        for name in models ?? Self.modelCandidates {
            do {
                let loaded = try await WhisperKit(WhisperModelStore.config(model: name, prewarm: true))
                // Before anything asks for its words: until it has loaded, it
                // has none, and the list of Russian letters below was empty.
                try await loaded.loadModels()
                pipe = loaded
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
        options.detectLanguage = false
        // By default WhisperKit gives up on a window whose first word it is
        // unsure of, without a word about it. From across a room it is unsure
        // of most of them.
        options.firstTokenLogProbThreshold = nil
        // nil in auto mode: it is found out below, piece by piece.
        options.language = TranscriptLanguage(rawValue: meeting.language)?.code
        let allowed = TranscriptLanguage(rawValue: meeting.language)?.allowedCodes ?? ["uk", "en"]
        let foreign = Self.foreignTokens(pipe: pipe)

        // When the sound has nothing usable to say about its language, the
        // meeting's own live transcript does: better than the allowed list's
        // order, which is a guess.
        let likely = Self.scriptMajorityLanguage(of: meeting.lines, allowed: allowed) ?? allowed[0]

        // A recording of a room has everybody in one stream, answering each
        // other without a pause. Its sentences are kept apart until the voices
        // are known (`Meeting.joiningTurns`).
        let gap = meeting.importedFrom == nil ? 1.2 : -.infinity

        var utterances: [Utterance] = []
        for (url, speaker, voices) in [(micURL, "You", nil), (systemURL, "Others", voices)] {
            guard let url, var audio = Self.loadAudio(url) else { continue }
            if let voices { VoicedWindows.evenOut(&audio, voices: voices) }
            utterances += try await transcribeStream(pipe: pipe, audio: audio, speaker: speaker, voices: voices,
                                                     options: options, likely: likely,
                                                     foreign: foreign, gap: gap)
        }
        guard !utterances.isEmpty else {
            throw PolishError(message: "The saved audio contained nothing transcribable.")
        }
        utterances.sort { $0.start < $1.start }

        // Interleave and drop echo ghosts: a "You" line that duplicates an
        // "Others" phrase spoken within the same ~12 s came from the speakers,
        // not the user.
        var lines: [StoredLine] = []
        for utterance in utterances {
            if utterance.speaker == "You" {
                let normalized = AudioMonitor.normalizedForEcho(utterance.text)
                let isGhost = utterances.contains {
                    $0.speaker == "Others"
                        && abs($0.start - utterance.start) < 12
                        && AudioMonitor.isEchoPair(normalized, AudioMonitor.normalizedForEcho($0.text))
                }
                if isGhost { continue }
            }
            lines.append(StoredLine(speaker: utterance.speaker,
                                    text: utterance.text,
                                    at: meeting.date.addingTimeInterval(utterance.start),
                                    start: utterance.start,
                                    end: max(utterance.end, utterance.start + 1),
                                    clarity: utterance.clarity))
        }
        // This pass replaces the transcript wholesale, so it has to repair the
        // names itself — the live path's correction went out with the lines it
        // is replacing. See `NameCorrector`.
        return NameCorrector.correcting(lines, names: vocabulary).lines
    }

    private struct Utterance {
        let speaker: String
        let start: Double
        var end: Double
        var text: String
        var clarity: Double
    }

    /// One stream, the parts of it where somebody talks. Whisper's
    /// sentence-ish segments are merged into utterances wherever the gap
    /// between them stays under `gap`. The two sides of a call can be in
    /// different languages, and so can two parts of one side.
    private func transcribeStream(pipe: WhisperKit, audio: [Float], speaker: String, voices: [VoicedWindows.Span]?,
                                  options: DecodingOptions, likely: String,
                                  foreign: (russian: [Int], latin: [Int]), gap: Double) async throws -> [Utterance] {
        let duration = Double(audio.count) / VoicedWindows.sampleRate
        let talk = VoicedWindows.joined(voices ?? VoicedWindows.loud(in: audio), within: duration)
        let pieces = talk.flatMap { VoicedWindows.cut($0, in: audio) }
        let windows: [(span: VoicedWindows.Span, kind: String)]
        if let language = options.language {
            windows = VoicedWindows.packed(pieces.map { ($0, language) })
        } else {
            windows = await languages(of: pieces, in: audio, pipe: pipe, likely: likely)
        }

        var merged: [Utterance] = []
        for window in windows {
            func transcribed(in language: String, without letters: [Int] = []) async throws -> [TranscriptionSegment] {
                var options = options
                options.language = language
                options.supressTokens = letters + (language == "uk" ? foreign.russian : [])
                return try await pipe.transcribe(audioArray: Transcriber.decodable(Self.slice(audio, window.span)),
                                                 decodeOptions: options).flatMap(\.segments)
            }
            var segments = try await transcribed(in: window.kind)
            let written = segments.map(\.text).joined()
            if window.kind == "en", options.language == nil, !Transcriber.scriptCompatible(written, with: "en") {
                // It wasn't English after all. Cyrillic that comes out of an
                // English decode is mostly Russian, whatever was said.
                segments = try await transcribed(in: "uk")
            } else if window.kind == "uk", SegmentQuality.isNeitherLanguage(written) {
                // Poor Ukrainian sound drifts into Polish as well.
                segments = try await transcribed(in: "uk", without: foreign.latin)
            }
            let said = SegmentQuality.unlooped(segments.map { segment in
                SegmentQuality.rejection(segment) == nil ? SegmentQuality.stripped(segment.text) : ""
            })
            for (segment, text) in zip(segments, said) {
                // A window is filled up to 30 seconds with silence. Nobody spoke there either.
                let start = min(window.span.lowerBound + Double(segment.start), window.span.upperBound)
                let end = min(window.span.lowerBound + Double(segment.end), window.span.upperBound)
                guard !SegmentQuality.isEmptyTalk(text),
                      // Whisper fills the silence between voices with thanks.
                      VoicedWindows.voiced(start..<max(start, end), in: talk) > 0.2 else { continue }
                let clarity = Double(segment.avgLogprob)
                if var last = merged.last, start - last.end <= gap {
                    let part = Double(text.count) / Double(last.text.count + text.count)
                    last.clarity += (clarity - last.clarity) * part
                    last.text += " " + text
                    last.end = end
                    merged[merged.count - 1] = last
                } else {
                    merged.append(Utterance(speaker: speaker, start: start, end: end, text: text, clarity: clarity))
                }
            }
        }
        return merged
    }

    // MARK: - Language

    /// The windows to transcribe, each with the language it is in.
    private func languages(of pieces: [VoicedWindows.Span], in audio: [Float], pipe: WhisperKit,
                           likely: String) async -> [(span: VoicedWindows.Span, kind: String)] {
        var heard: [(span: VoicedWindows.Span, heard: SpokenLanguage)] = []
        for (span, _) in VoicedWindows.packed(pieces.map { ($0, "") }) {
            let whole = await Self.listen(to: Self.slice(audio, span), pipe: pipe)
            if whole.clear == nil, span.upperBound - span.lowerBound > 10 {
                // Perhaps both languages are in it.
                for part in VoicedWindows.cut(span, in: audio, longest: 8) {
                    heard.append((part, await Self.listen(to: Self.slice(audio, part), pipe: pipe)))
                }
            } else {
                heard.append((span, whole))
            }
        }
        let kinds = SpokenLanguage.each(of: heard.map { ($0.heard, VoicedWindows.voiced($0.span, in: pieces)) }, likely: likely)
        return VoicedWindows.packed(zip(heard, kinds).map { ($0.span, $1) })
    }

    /// What a piece of up to 30 seconds sounds like. Whisper's first step
    /// gives every language a chance; WhisperKit's own detection only passes on
    /// the winner, and the winner alone is what goes wrong.
    private static func listen(to piece: [Float], pipe: WhisperKit) async -> SpokenLanguage {
        let nothing = SpokenLanguage(english: 0, ukrainian: 0)
        guard let tokenizer = pipe.tokenizer,
              let samples = AudioProcessor.padOrTrimAudio(fromArray: piece, startAt: 0, toLength: 480_000),
              let mel = try? await pipe.featureExtractor.logMelSpectrogram(fromAudio: samples),
              let encoded = try? await pipe.audioEncoder.encodeFeatures(mel) as? MLMultiArray,
              let inputs = try? pipe.textDecoder.prepareDecoderInputs(
                withPrompt: [tokenizer.specialTokens.startOfTranscriptToken]) as? DecodingInputs else { return nothing }
        inputs.inputIds[0] = NSNumber(value: tokenizer.specialTokens.startOfTranscriptToken)
        inputs.cacheLength[0] = 0
        let output = try? await pipe.textDecoder.predictLogits(TextDecoderMLMultiArrayInputType(
            inputIds: inputs.inputIds, cacheLength: inputs.cacheLength, keyCache: inputs.keyCache,
            valueCache: inputs.valueCache, kvCacheUpdateMask: inputs.kvCacheUpdateMask, encoderOutputEmbeds: encoded,
            decoderKeyPaddingMask: inputs.decoderKeyPaddingMask)) as? TextDecoderMLMultiArrayOutputType
        guard let logits = output?.logits else { return nothing }
        let scores = tokenizer.allLanguageTokens.filter { $0 < logits.count }.map { token in
            (tokenizer.decode(tokens: [token]).trimmingCharacters(in: CharacterSet(charactersIn: "<|>")),
             logits[token].doubleValue)
        }
        guard let top = scores.map(\.1).max(), top.isFinite else { return nothing }
        let sum = scores.reduce(0) { $0 + exp($1.1 - top) }
        return SpokenLanguage(Dictionary(scores.map { ($0.0, exp($0.1 - top) / sum) }, uniquingKeysWith: +))
    }

    private static func slice(_ audio: [Float], _ span: VoicedWindows.Span) -> [Float] {
        let first = max(0, Int(span.lowerBound * VoicedWindows.sampleRate))
        return Array(audio[first..<max(first, min(audio.count, Int(span.upperBound * VoicedWindows.sampleRate)))])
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

    /// Token ids with letters Ukrainian never uses. The Russian ones (ы э ъ ё)
    /// are suppressed whenever it decodes as Ukrainian, so Russian output is
    /// impossible. Latin ones only when they came out as a third language:
    /// people do say "meeting" and "Slack".
    private static func foreignTokens(pipe: WhisperKit) -> (russian: [Int], latin: [Int]) {
        guard let tokenizer = pipe.tokenizer else { return ([], []) }
        let russian = CharacterSet(charactersIn: "ыЫэЭъЪёЁ")
        let latin = CharacterSet(charactersIn: "a"..."z").union(CharacterSet(charactersIn: "A"..."Z"))
            .union(CharacterSet(charactersIn: "\u{C0}"..."\u{24F}"))
        var found: (russian: [Int], latin: [Int]) = ([], [])
        for id in 0..<tokenizer.specialTokens.specialTokenBegin {
            let text = tokenizer.decode(tokens: [id])
            if text.rangeOfCharacter(from: russian) != nil { found.russian.append(id) }
            if text.rangeOfCharacter(from: latin) != nil { found.latin.append(id) }
        }
        return found
    }

    /// Reads a saved stream back as 16 kHz mono Float (the recorder wrote it
    /// in that shape; resample defensively if a file ever differs).
    static func loadAudio(_ url: URL) -> [Float]? {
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
