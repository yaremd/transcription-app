import Foundation

/// Which of the two languages Seal offers a piece of a recording is in.
///
/// Whisper names one of 99, and from poor sound it names the wrong one. In a
/// recording made across a room, all of it Ukrainian, it took three pieces in
/// four for Russian, and the silence at the start for English (2026-12-29).
/// Hardly any of the talk sounded English to it, though. So it is asked what it
/// can tell: is this English, or a Slavic language?
///
/// One piece can still be misheard. It leaves the language of the recording
/// only when there is no doubt, and that language is what all the pieces say
/// together. Never what the opening says: that is often silence.
struct SpokenLanguage: Equatable {
    let english: Double
    let ukrainian: Double

    private static let slavic: Set<String> = ["uk", "ru", "be", "bg", "mk", "sr", "hr", "bs", "sl", "pl", "cs", "sk"]

    init(english: Double, ukrainian: Double) {
        self.english = english
        self.ukrainian = ukrainian
    }

    /// From the chance Whisper gives each language it knows.
    init(_ chances: [String: Double]) {
        english = chances["en"] ?? 0
        ukrainian = Self.slavic.reduce(0) { $0 + (chances[$1] ?? 0) }
    }

    /// The language, when there is no doubt about it. A noise sounds a little
    /// like everything, so it isn't enough to be ahead of the other one.
    var clear: String? {
        let most = max(english, ukrainian)
        guard most >= 0.5, most / (english + ukrainian) >= 0.85 else { return nil }
        return english > ukrainian ? "en" : "uk"
    }

    /// The language to write each piece down in: its own when that is clear,
    /// that of the recording when it isn't.
    ///
    /// Whisper hears a short piece with silence up to its 30 seconds, and
    /// silence sounds English. In that Ukrainian recording pieces of up to 5.5
    /// seconds passed for clear English, 1% of the talk together. Where one
    /// sentence in five really was English, it came to 13% and more. So English
    /// in a Ukrainian talk takes a long piece, or more than a scrap here and
    /// there. The other way round there is nothing to fear: no English sentence
    /// passed for Ukrainian.
    static func each(of pieces: [(heard: SpokenLanguage, seconds: Double)], likely: String) -> [String] {
        let main = Self.main(of: pieces) ?? likely
        let all = pieces.reduce(0) { $0 + $1.seconds }
        let english = pieces.reduce(0) { $0 + ($1.heard.clear == "en" ? $1.seconds : 0) }
        return pieces.map { piece in
            guard let clear = piece.heard.clear, clear != main else { return main }
            return clear == "uk" || piece.seconds >= 6 || english >= all * 0.05 ? clear : main
        }
    }

    /// The language of a whole recording: more talk, more say. nil when
    /// nothing in it sounds like either.
    static func main(of pieces: [(heard: SpokenLanguage, seconds: Double)]) -> String? {
        let english = pieces.reduce(0) { $0 + $1.heard.english * $1.seconds }
        let ukrainian = pieces.reduce(0) { $0 + $1.heard.ukrainian * $1.seconds }
        guard english + ukrainian > 0 else { return nil }
        return english > ukrainian ? "en" : "uk"
    }
}
