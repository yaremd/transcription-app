import XCTest
@testable import Seal

/// A recording made across a room: which parts of it are transcribed, and in
/// which language. All of it is decided without a model, so it is held here.
final class VoicedWindowsTests: XCTestCase {
    private let rate = VoicedWindows.sampleRate

    /// A noise of the same loudness throughout, made the same way every time.
    private func noise(_ seconds: Double, decibels: Double) -> [Float] {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        let size = Float(pow(10, decibels / 20) * 3.0.squareRoot())
        return (0..<Int(seconds * rate)).map { _ in
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return (Float(state % 20_001) / 10_000 - 1) * size
        }
    }

    // MARK: - Pieces

    func testVoicesCloseTogetherAreOneStretchWithAirAroundIt() {
        let stretches = VoicedWindows.joined([20..<21, 10..<12, 12.5..<14], within: 21.1)
        XCTAssertEqual(stretches.count, 2)
        XCTAssertEqual(stretches[0].lowerBound, 9.7, accuracy: 0.001)
        XCTAssertEqual(stretches[0].upperBound, 14.3, accuracy: 0.001)
        XCTAssertEqual(stretches[1].lowerBound, 19.7, accuracy: 0.001)
        XCTAssertEqual(stretches[1].upperBound, 21.1, accuracy: 0.001, "the air must not reach past the end")
    }

    func testALongTalkIsCutWhereItIsQuietest() {
        let audio = noise(20, decibels: -30) + noise(0.4, decibels: -70) + noise(20, decibels: -30)
        let pieces = VoicedWindows.cut(0..<40.4, in: audio)
        XCTAssertEqual(pieces.count, 2)
        XCTAssertTrue((20...20.4).contains(pieces[0].upperBound), "cut at \(pieces[0].upperBound)")
    }

    func testNothingIsLostBetweenPiecesAndNoneIsLongerThanWhisperHears() {
        for length in [28.4, 29, 56.5, 100] {
            let pieces = VoicedWindows.cut(3..<3 + length, in: noise(length + 5, decibels: -30))
            XCTAssertEqual(pieces.first?.lowerBound, 3)
            XCTAssertEqual(pieces.last?.upperBound, 3 + length)
            for (one, next) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(one.upperBound, next.lowerBound) }
            for piece in pieces {
                let seconds = piece.upperBound - piece.lowerBound
                XCTAssertLessThanOrEqual(seconds, VoicedWindows.longest)
                XCTAssertGreaterThan(seconds, 1.5, "a scrap holds no word")
            }
        }
    }

    func testPiecesShareAWindowUnlessTheyAreFarApartOrOfAnotherKind() {
        let windows = VoicedWindows.packed([(0..<5, "uk"), (7..<12, "uk"), (12.5..<16, "en"), (17..<20, "uk"), (24.5..<26, "uk")])
        XCTAssertEqual(windows.map(\.span), [0..<12, 12.5..<16, 17..<20, 24.5..<26])
        XCTAssertEqual(windows.map(\.kind), ["uk", "en", "uk", "uk"])
        XCTAssertEqual(VoicedWindows.packed([(0..<20, "uk"), (21..<30, "uk")]).count, 2, "together they are too long")
    }

    // MARK: - Loudness

    func testTalkIsFoundOverTheNoiseOfTheRoom() {
        let audio = noise(8, decibels: -55) + noise(3, decibels: -46) + noise(8, decibels: -55)
        let found = VoicedWindows.loud(in: audio)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.lowerBound ?? 0, 8, accuracy: 0.1)
        XCTAssertEqual(found.first?.upperBound ?? 0, 11, accuracy: 0.1)
    }

    /// A phone at the far end of the table, its gain turned down.
    func testAVeryQuietVoiceIsStillAVoice() {
        XCTAssertEqual(VoicedWindows.loud(in: noise(8, decibels: -85) + noise(3, decibels: -66) + noise(8, decibels: -85)).count, 1)
    }

    func testAnEvenNoiseAClickAndSilenceAreNoTalk() {
        XCTAssertTrue(VoicedWindows.loud(in: noise(20, decibels: -55)).isEmpty)
        XCTAssertTrue(VoicedWindows.loud(in: [Float](repeating: 0, count: Int(20 * rate))).isEmpty)
        let click = noise(5, decibels: -55) + noise(0.05, decibels: -10) + noise(5, decibels: -55)
        XCTAssertTrue(VoicedWindows.loud(in: click).isEmpty)
        XCTAssertTrue(VoicedWindows.loud(in: []).isEmpty)
    }

    /// Whoever speaks at a normal loudness is heard, however little silence
    /// there is to compare it with.
    func testTalkFromTheFirstSecondToTheLastIsFound() {
        XCTAssertEqual(VoicedWindows.loud(in: noise(60, decibels: -25)).count, 1)
    }

    // MARK: - Near and far voices

    private func loudness(_ audio: [Float], from: Double, to: Double) -> Double {
        let part = audio[Int(from * rate)..<Int(to * rate)]
        return 10 * log10(Double(part.reduce(0) { $0 + $1 * $1 }) / Double(part.count) + 1e-12)
    }

    /// Whoever wears the watch, and then somebody across the room. Whisper used
    /// to write the first down and drop the second.
    func testAFarVoiceComesUpToTheNearOneBeforeIt() {
        let before = noise(3, decibels: -70) + noise(6, decibels: -22) + noise(0.5, decibels: -70)
            + noise(6, decibels: -52) + noise(3, decibels: -70)
        var after = before
        VoicedWindows.evenOut(&after)
        XCTAssertEqual(after.count, before.count)
        XCTAssertEqual(loudness(after, from: 9.8, to: 15.2), -34, accuracy: 1)
        XCTAssertEqual(Array(after[..<Int(9.2 * rate)]), Array(before[..<Int(9.2 * rate)]), "the near voice stays as it was")
        XCTAssertEqual(Array(after[Int(15.8 * rate)...]), Array(before[Int(15.8 * rate)...]), "and so does the empty room")
    }

    func testVoicesOfAboutTheSameLoudnessStayAsTheyAre() {
        for far in [-22.0, -28, -32] {
            let before = noise(3, decibels: -70) + noise(6, decibels: -22) + noise(1, decibels: -70)
                + noise(6, decibels: far) + noise(3, decibels: -70)
            var after = before
            VoicedWindows.evenOut(&after)
            XCTAssertEqual(after, before, "\(far) dB")
        }
    }

    /// With nobody loud near it a quiet voice has nothing to be lost behind.
    func testAQuietVoiceOnItsOwnStaysAsItIs() {
        let before = noise(6, decibels: -22) + noise(40, decibels: -70) + noise(6, decibels: -52) + noise(40, decibels: -70)
        var after = before
        VoicedWindows.evenOut(&after)
        XCTAssertEqual(after, before)
    }

    /// Knocks on the table are no voice for the others to be compared with.
    func testKnocksDoNotMakeAVoiceFarAway() {
        var before = noise(3, decibels: -60) + noise(20, decibels: -42) + noise(3, decibels: -60)
        for at in [4.0, 7, 11, 16, 20] {
            before.replaceSubrange(Int(at * rate)..<Int((at + 0.05) * rate), with: noise(0.05, decibels: -8))
        }
        var after = before
        VoicedWindows.evenOut(&after)
        XCTAssertEqual(after, before)
    }

    /// Some recorders are silent until somebody speaks, and let the room be
    /// heard for a second after the last word.
    func testTheRoomAfterAWordIsNoFarVoice() {
        let before = noise(3, decibels: -90) + noise(8, decibels: -20) + noise(1, decibels: -58)
            + noise(2, decibels: -90) + noise(6, decibels: -55) + noise(3, decibels: -90)
        var after = before
        VoicedWindows.evenOut(&after, voices: [3..<11, 14..<20])
        XCTAssertEqual(loudness(after, from: 11.3, to: 12), -58, accuracy: 0.5)
        XCTAssertEqual(loudness(after, from: 14.5, to: 19.5), -32, accuracy: 1)
    }

    /// Two people at once, and one going on where the other stops.
    func testVoicesOverEachOtherAreEvenedOutOnce() {
        var after = noise(10, decibels: -20) + noise(10, decibels: -50)
        VoicedWindows.evenOut(&after, voices: [0..<10, 10.02..<16, 13..<20, 15..<15.5])
        XCTAssertEqual(loudness(after, from: 0, to: 9), -20, accuracy: 0.5)
        XCTAssertEqual(loudness(after, from: 11, to: 19.5), -32, accuracy: 1)
    }

    func testACupPutDownBetweenTwoFarVoicesGetsNoLouder() {
        let cup = 11.0..<11.05
        let before = noise(5, decibels: -22) + noise(0.5, decibels: -70) + noise(4, decibels: -52) + noise(1.5, decibels: -70)
            + noise(0.05, decibels: -15) + noise(1.5, decibels: -70) + noise(4, decibels: -52) + noise(3, decibels: -70)
        var after = before
        VoicedWindows.evenOut(&after)
        XCTAssertGreaterThan(loudness(after, from: 6, to: 9), -36)
        XCTAssertEqual(loudness(after, from: cup.lowerBound, to: cup.upperBound), loudness(before, from: cup.lowerBound, to: cup.upperBound), accuracy: 0.1)
    }

    func testARecordingWithoutAVoiceStaysAsItIs() {
        for before in [[], noise(0.02, decibels: -20), noise(20, decibels: -55), [Float](repeating: 0, count: Int(20 * rate))] {
            var after = before
            VoicedWindows.evenOut(&after)
            XCTAssertEqual(after, before)
        }
    }

    func testALineBetweenTheVoicesWasSaidByNobody() {
        let talk = [10.0..<20, 30.0..<40]
        XCTAssertEqual(VoicedWindows.voiced(21..<29, in: talk), 0)
        XCTAssertEqual(VoicedWindows.voiced(18..<32, in: talk), 4)
    }

    // MARK: - Language

    /// What Whisper makes of Ukrainian said far from the phone.
    func testBadlyHeardUkrainianIsStillUkrainian() {
        XCTAssertEqual(SpokenLanguage(["ru": 0.81, "uk": 0.06, "en": 0.02, "pl": 0.02]).clear, "uk")
        XCTAssertEqual(SpokenLanguage(["pl": 0.32, "ru": 0.28, "pt": 0.06, "en": 0.05, "uk": 0.02]).clear, "uk")
    }

    /// What it makes of an empty room: a bit of everything, English first.
    func testSilenceIsNoLanguage() {
        XCTAssertNil(SpokenLanguage(["en": 0.37, "pt": 0.14, "es": 0.14, "ja": 0.13, "ru": 0.06]).clear)
        XCTAssertNil(SpokenLanguage([:]).clear)
    }

    func testAPieceWithBothLanguagesIsNotClear() {
        XCTAssertNil(SpokenLanguage(["uk": 0.34, "ru": 0.31, "en": 0.31]).clear)
        XCTAssertEqual(SpokenLanguage(["en": 0.89, "ru": 0.06, "uk": 0.03]).clear, "en")
    }

    /// The bug this came from: the first half a minute was an empty room, and
    /// that made the whole of a Ukrainian talk English.
    func testTheOpeningDoesNotDecideForTheWholeRecording() {
        let room = SpokenLanguage(["en": 0.47, "ru": 0.08]), talk = SpokenLanguage(["ru": 0.5, "uk": 0.25, "en": 0.16])
        XCTAssertEqual(SpokenLanguage.main(of: [(room, 28), (talk, 28), (talk, 20)]), "uk")
        XCTAssertNil(SpokenLanguage.main(of: []))
        XCTAssertNil(SpokenLanguage.main(of: [(SpokenLanguage([:]), 10)]))
    }

    func testLongerTalkHasMoreSay() {
        let english = SpokenLanguage(english: 0.9, ukrainian: 0.05), ukrainian = SpokenLanguage(english: 0.05, ukrainian: 0.9)
        XCTAssertEqual(SpokenLanguage.main(of: [(ukrainian, 5), (english, 25), (ukrainian, 5)]), "en")
    }

    private let english = SpokenLanguage(["en": 0.96, "ru": 0.01]), ukrainian = SpokenLanguage(["uk": 0.6, "ru": 0.3])
    private let unclear = SpokenLanguage(["en": 0.3, "ru": 0.3])

    /// Two seconds in the middle of a Ukrainian talk sounded 96% English.
    func testAScrapOfSoundInAUkrainianTalkIsNoEnglish() {
        let talk = Array(repeating: (heard: ukrainian, seconds: 28.0), count: 10)
        XCTAssertEqual(SpokenLanguage.each(of: talk + [(english, 2.4), (english, 4.8), (unclear, 9)], likely: "en").suffix(3),
                       ["uk", "uk", "uk"])
    }

    func testEnglishInEveryOtherSentenceStaysEnglish() {
        XCTAssertEqual(SpokenLanguage.each(of: [(ukrainian, 5), (english, 2.4), (ukrainian, 5), (english, 1.8), (unclear, 2)],
                                           likely: "en"), ["uk", "en", "uk", "en", "uk"])
    }

    func testALongPieceOfEnglishStaysEnglish() {
        let talk = Array(repeating: (heard: ukrainian, seconds: 28.0), count: 20)
        XCTAssertEqual(SpokenLanguage.each(of: talk + [(english, 12)], likely: "uk").last, "en")
    }

    /// No English sentence ever passed for Ukrainian, so a short one counts.
    func testAShortAnswerInUkrainianStaysUkrainian() {
        XCTAssertEqual(SpokenLanguage.each(of: [(english, 28), (ukrainian, 1.5), (unclear, 3)], likely: "uk"), ["en", "uk", "en"])
        XCTAssertEqual(SpokenLanguage.each(of: [(SpokenLanguage([:]), 3)], likely: "uk"), ["uk"])
    }

    func testPolishIsNeitherLanguage() {
        XCTAssertTrue(SegmentQuality.isNeitherLanguage("Так, добре. Zdobyć się, nasza cukierka."))
        XCTAssertFalse(SegmentQuality.isNeitherLanguage("Зустрінемось у café після meeting, запиши в Slack."))
    }

    /// Seal offers no Russian, so what looks like it is Ukrainian heard badly.
    func testNotesOfATalkHeardAsRussianAreWrittenInUkrainian() {
        XCTAssertEqual(NotesGenerator.writeLanguage(hint: TranscriptLanguage.auto.notesHint, transcript: """
        Others: Я думаю, что мы можем сделать это завтра утром.
        Others: Хорошо, тогда я позвоню вам вечером, и мы всё решим.
        """), "Ukrainian")
    }

    // MARK: - What a stuck decoder writes

    func testAPhraseSaidOverAndOverStaysOnce() {
        XCTAssertEqual(SegmentQuality.unlooped(["Чай, і цукор. Чай, і цукор. Чай, і цукор. Чай, і"]), ["Чай, і цукор."])
        XCTAssertEqual(SegmentQuality.unlooped(["Дощ іде.", "Чай, і цукор.", "Чай, і цукор.", "Чай, і цукор.", "Вже ні."]),
                       ["Дощ іде.", "Чай, і цукор.", "", "", "Вже ні."])
        XCTAssertEqual(SegmentQuality.unlooped(["no no no no no no"]), ["no"])
    }

    func testPeopleMayRepeatThemselves() {
        for said in ["Ні, ні, ні, не треба.", "Дуже, дуже дякую!", "Йди сюди, йди сюди.", "", "Так."] {
            XCTAssertEqual(SegmentQuality.unlooped([said]), [said])
        }
    }

    func testWordsAfterALoopAreKept() {
        XCTAssertEqual(SegmentQuality.unlooped(["чай і цукор чай і цукор чай і цукор чай добре"]), ["чай і цукор чай добре"])
    }

    /// Over a silent minute the same goodbye came twice, and as one line it
    /// equalled no phrase in the list.
    func testStockPhrasesInARowAreStillEmptyTalk() {
        for line in ["Дякую за перегляд!", "Дякую за перегляд! Дякую за перегляд!", "Thanks for watching. Please subscribe", "—", "…"] {
            XCTAssertTrue(SegmentQuality.isEmptyTalk(line), line)
        }
        for line in ["Дякую.", "Thank you.", "Дякую за перегляд договору.", "Дякую за перегляд! Тепер питання.", "12"] {
            XCTAssertFalse(SegmentQuality.isEmptyTalk(line), line)
        }
    }

    func testSoundsBetweenAsterisksAreNotWords() {
        XCTAssertEqual(SegmentQuality.stripped("*CLICK* Привіт, *сміється* заходь."), "Привіт, заходь.")
        XCTAssertEqual(SegmentQuality.stripped("2 * 3 * 4"), "2 * 3 * 4")
    }

    // MARK: - Hard to hear

    private func line(_ text: String, _ clarity: Double?, _ start: Double = 0) -> StoredLine {
        StoredLine(speaker: "Others", text: text, start: start, end: start + 2, voice: "S1", clarity: clarity)
    }

    /// Four in five words of such a line were never said, and the model makes
    /// a decision out of them all the same.
    func testNothingIsWrittenFromLinesThatAreMostlyWrong() {
        let meeting = Meeting(title: "", date: Date(), duration: 60, language: "auto",
                              lines: [line("Зустрінемось у п'ятницю.", -0.3), line("Відвічні зіхові гриму.", -1.1), line("Said on the call.", nil)], notes: "")
        for written in [meeting.heardClearly.aiTranscript(userName: nil), meeting.heardClearly.namedTranscript] {
            XCTAssertTrue(written.contains("п'ятницю") && written.contains("Said on the call"))
            XCTAssertFalse(written.contains("зіхові"))
        }
        XCTAssertTrue(meeting.transcriptText.contains("зіхові"), "the page still shows it")
    }

    func testARecordingIsHardToHearWhenMostOfItIs() {
        func hard(_ lines: [StoredLine]) -> Bool {
            Meeting(title: "", date: Date(), duration: 60, language: "auto", lines: lines, notes: "").isHardToHear
        }
        XCTAssertTrue(hard([line("A long line that nobody could make out at all.", -0.9), line("Yes.", -0.2)]))
        XCTAssertFalse(hard([line("A long line that everybody could make out well.", -0.3), line("Hm.", -1.2)]))
        XCTAssertFalse(hard([line("Said on a call.", nil)]))
        XCTAssertFalse(hard([]))
    }

    /// Three lines in ten made out are no meeting to write notes of.
    func testNotesAreNotWrittenFromTheLittleThatIsLeft() {
        func lost(_ clarity: [Double?]) -> Bool {
            Meeting(title: "", date: Date(), duration: 60, language: "auto", lines: clarity.map { line("Ten words.", $0) }, notes: "").isMostlyLost
        }
        XCTAssertTrue(lost([-0.6, -0.9, -1.1, -1.0]))
        XCTAssertFalse(lost([-0.6, -0.7, -0.5, -1.0]))
        XCTAssertFalse(lost([nil, nil]), "written during the meeting")
        XCTAssertFalse(lost([]))
    }

    /// Joined to a clear line, a badly heard one would come back into the notes.
    func testABadlyHeardLineStaysOnItsOwn() {
        let lines = Meeting.joiningTurns([line("One two.", -0.2, 0), line("Three four.", -0.4, 2), line("Mumble.", -1.2, 4), line("Five.", -0.3, 6)])
        XCTAssertEqual(lines.map(\.text), ["One two. Three four.", "Mumble.", "Five."])
        XCTAssertEqual(lines[0].clarity ?? 0, -0.32, accuracy: 0.01)
    }

    /// Libraries from before this was kept have to open as they did.
    func testALineSavedBeforeThisStillOpens() throws {
        let saved = try JSONEncoder().encode(line("Hello.", nil))
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("clarity"))
        XCTAssertTrue(try JSONDecoder().decode(StoredLine.self, from: saved).isClear)
        XCTAssertEqual(try JSONDecoder().decode(StoredLine.self, from: JSONEncoder().encode(line("Hello.", -0.9))).clarity, -0.9)
    }

    /// Asked for decisions, the notes model finds some in any text at all.
    func testNotesOfWordsNobodyCouldMakeOutAreAskedToSayLess() {
        let writer = NotesGenerator()
        func notes(_ hard: Bool) -> String {
            writer.buildPrompt(transcript: "Others: hi", userNotes: "", template: .general, language: "Ukrainian", hardToHear: hard).system
        }
        XCTAssertTrue(notes(true).contains("hard to hear"))
        XCTAssertFalse(notes(true).contains("## Decisions"), "a place for decisions is a place the model fills")
        XCTAssertFalse(notes(false).contains("hard to hear"))
        XCTAssertTrue(notes(false).contains("## Decisions"))
        for (template, yours) in [(NotesTemplate.general, "- ask about Friday"), (.oneOnOne, "")] {
            let system = writer.buildPrompt(transcript: "Others: hi", userNotes: yours, template: template, language: "Ukrainian", hardToHear: true).system
            for section in template.sections { XCTAssertTrue(system.contains("## \(section)"), section) }
        }
        XCTAssertTrue(writer.stepsPrompt(language: "Ukrainian", hardToHear: true).contains("hard to hear"))
        XCTAssertFalse(writer.stepsPrompt(language: "Ukrainian").contains("hard to hear"))
    }
}
