import Foundation

/// Where somebody talks in a recording, and the pieces it is transcribed in.
///
/// Whisper answers every window it is given. Over a cup put down on a table it
/// writes "Thank you" or "Дякую за перегляд!", and it is surer of that than of
/// real words said across a room (-0.2 against -0.85 on the same recording,
/// 2026-12-29), so its confidence can't tell a quiet room from a quiet voice.
/// Its own "nobody speaks" can't either: WhisperKit reports it as 0, and the
/// fast model never raises it. So the sound says where the voices are first,
/// and Whisper is only asked what they said.
enum VoicedWindows {
    /// Seconds into the recording.
    typealias Span = Range<Double>

    static let sampleRate = 16_000.0
    /// Whisper hears 30 seconds at a time.
    static let longest = 28.0

    /// Neighbours with less than `gap` between them become one stretch, with a
    /// little air around it, so that no word loses its first sound.
    static func joined(_ spans: [Span], within duration: Double, gap: Double = 1, air: Double = 0.3) -> [Span] {
        var out: [Span] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let start = max(0, span.lowerBound - air), end = min(duration, span.upperBound + air)
            guard start < end else { continue }
            if let last = out.last, start - last.upperBound <= gap {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, end)
            } else {
                out.append(start..<end)
            }
        }
        return out
    }

    /// A stretch longer than Whisper hears at once, cut where it is quietest.
    static func cut(_ span: Span, in audio: [Float], longest: Double = longest) -> [Span] {
        var out: [Span] = [], start = span.lowerBound
        while span.upperBound - start > longest {
            // Neither piece may be a scrap: too short to hold a word.
            let end = min(start + longest, span.upperBound - 2)
            let at = quietest(from: start + longest * 0.55, to: end, in: audio)
            out.append(start..<at)
            start = at
        }
        out.append(start..<span.upperBound)
        return out
    }

    /// Pieces that belong together share a window: Whisper hears words better
    /// with more around them, and one long window takes less time than three
    /// short ones. Those with a longer `pause` between them stay apart.
    static func packed<Kind: Equatable>(_ pieces: [(span: Span, kind: Kind)], pause: Double = 4) -> [(span: Span, kind: Kind)] {
        var out: [(span: Span, kind: Kind)] = []
        for piece in pieces {
            if let last = out.last, last.kind == piece.kind,
               piece.span.lowerBound - last.span.upperBound <= pause,
               piece.span.upperBound - last.span.lowerBound <= longest {
                out[out.count - 1].span = last.span.lowerBound..<piece.span.upperBound
            } else {
                out.append(piece)
            }
        }
        return out
    }

    /// How much of a line was said while somebody talked. A line Whisper put
    /// into the pause between two voices is made up.
    static func voiced(_ span: Span, in voices: [Span]) -> Double {
        voices.reduce(0) { $0 + max(0, min(span.upperBound, $1.upperBound) - max(span.lowerBound, $1.lowerBound)) }
    }

    // MARK: - By loudness

    /// The stretches louder than the room, for a recording nobody has listened
    /// to for voices. It lets through a cup and a passing car as well, and is
    /// meant to: a word lost here is lost for good. On invented talk seven
    /// decibels over the noise, a bar of 5 lets all of it through and one of 8
    /// less than half.
    static func loud(in audio: [Float]) -> [Span] {
        let frame = 0.05, size = Int(frame * sampleRate)
        let levels = stride(from: 0, to: audio.count - size + 1, by: size).map { start -> Float in
            var sum: Float = 0
            for i in start..<start + size { sum += audio[i] * audio[i] }
            return 10 * log10(sum / Float(size) + 1e-12)
        }
        // The room, from the quietest tenth of the minute around, because rooms
        // change. Whatever is as loud as a normal voice counts in any room.
        let block = 100, around = 600
        var out: [Span] = [], run: (first: Int, last: Int, loud: Int)?
        func close() {
            // Shorter than any word: a click.
            if let run, run.loud >= 3 { out.append(Double(run.first) * frame..<Double(run.last + 1) * frame) }
            run = nil
        }
        var bar: Float = 0
        for (i, level) in levels.enumerated() {
            if i % block == 0 {
                let near = levels[max(0, i - around)..<min(levels.count, i + block + around)].sorted()
                bar = min(max(near[near.count / 10] + 5, -70), -34)
            }
            if level > bar {
                run = (run?.first ?? i, i, (run?.loud ?? 0) + 1)
            } else if let last = run?.last, i - last > 10 {
                close()
            }
        }
        close()
        return out
    }

    /// The middle of the quietest third of a second between two moments.
    private static func quietest(from: Double, to: Double, in audio: [Float]) -> Double {
        let width = 0.3
        var best = (at: to, energy: Float.infinity)
        for at in stride(from: from, through: max(from, to - width), by: 0.05) {
            let first = Int(at * sampleRate), last = min(audio.count, first + Int(width * sampleRate))
            guard first < last else { break }
            let energy = audio[first..<last].reduce(0) { $0 + $1 * $1 } / Float(last - first)
            if energy < best.energy { best = (at + width / 2, energy) }
        }
        return best.at
    }
}
