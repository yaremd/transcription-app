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
        runs(in: levels(of: audio)).map { Double($0.lowerBound) * frame..<Double($0.upperBound) * frame }
    }

    /// Loudness is looked at a twentieth of a second at a time.
    private static let frame = 0.05

    /// How loud each frame is, in decibels.
    private static func levels(of audio: [Float]) -> [Float] {
        let size = Int(frame * sampleRate)
        return stride(from: 0, to: audio.count - size + 1, by: size).map { start in
            var sum: Float = 0
            for i in start..<start + size { sum += audio[i] * audio[i] }
            return 10 * log10(sum / Float(size) + 1e-12)
        }
    }

    /// The same stretches, in frames.
    private static func runs(in levels: [Float]) -> [Range<Int>] {
        // The room, from the quietest tenth of the minute around, because rooms
        // change. Whatever is as loud as a normal voice counts in any room.
        let block = 100, around = 600
        var out: [Range<Int>] = [], run: (first: Int, last: Int, loud: Int)?
        func close() {
            // Shorter than any word: a click.
            if let run, run.loud >= 3 { out.append(run.first..<run.last + 1) }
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

    // MARK: - Near and far voices

    /// Brings every voice to within `reach` decibels of the loud ones around
    /// it, for a recording of a room: whoever wears the watch or sits by the
    /// phone is far louder there than the rest of the table.
    ///
    /// After a loud voice Whisper sometimes leaves out one 20 decibels quieter
    /// and the rest of its window with it, and the voice detector misses some
    /// that are 30 quieter; up to 15 nothing was lost. Of 83 sentences read in
    /// 15 minutes, 7 were missing without this and none with it.
    ///
    /// Where the voices are known, nothing else is raised: the room can be
    /// heard for a second after the last word, and is no voice.
    static func evenOut(_ audio: inout [Float], voices known: [Span]? = nil, within reach: Float = 12) {
        let levels = levels(of: audio)
        let voices = known.map { known in
            joined(known, within: Double(levels.count) * frame, gap: 0.1, air: 0.1).map {
                Int($0.lowerBound / frame)..<min(levels.count, Int(($0.upperBound / frame).rounded(.up)))
            }
        } ?? runs(in: levels)
        guard let first = voices.first, let last = voices.last else { return }
        var talks = [Bool](repeating: false, count: levels.count)
        for run in voices { for i in run { talks[i] = true } }
        // How loud the voice is around a moment, because words have quiet ends.
        // A cup put down is louder than any voice, and over in no time.
        let loudness = levels.indices.map { i in
            let near = levels[max(0, i - 8)...min(levels.count - 1, i + 8)].sorted()
            return near[near.count * 4 / 5]
        }
        // The loud voices are looked for as far around as Whisper hears at once.
        var gains = [Float](repeating: 0, count: levels.count)
        let second = 20, around = 300
        for start in stride(from: 0, to: levels.count, by: second) {
            let near = (max(0, start - around)..<min(levels.count, start + second + around))
                .filter { talks[$0] }.map { loudness[$0] }.sorted()
            guard !near.isEmpty else { continue }
            let loudest = near[near.count * 19 / 20]
            for i in start..<min(levels.count, start + second) {
                // Nothing becomes louder than the loud voices, the cup least of all.
                let here = levels[max(0, i - 1)...min(levels.count - 1, i + 1)].max()!
                gains[i] = max(0, min(loudest - reach - loudness[i], loudest - here, 40))
            }
        }
        // Where nobody talks, the room is raised no more than the voices on
        // both sides of it.
        for i in gains.indices where i < first.lowerBound || i >= last.upperBound { gains[i] = 0 }
        for (one, next) in zip(voices, voices.dropFirst()) {
            let most = min(gains[one.upperBound - 1], gains[next.lowerBound])
            for i in one.upperBound..<next.lowerBound { gains[i] = min(gains[i], most) }
        }
        // From the middle of one frame to the middle of the next, so that there
        // is no step to be heard. What needs nothing stays as it was, to the bit.
        let size = Int(frame * sampleRate)
        for i in gains.indices {
            let next = i + 1 < gains.count ? gains[i + 1] : gains[i]
            guard gains[i] > 0 || next > 0 else { continue }
            let middle = i * size + size / 2
            for k in 0..<min(size, audio.count - middle) {
                audio[middle + k] *= pow(10, (gains[i] + (next - gains[i]) * Float(k) / Float(size)) / 20)
            }
        }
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
