import XCTest
@testable import Seal

/// "Was this with Dana?" is only worth asking about somebody who was there.
final class SpeakerNamesTests: XCTestCase {
    private func names(_ answer: String, _ transcript: String, user: String = "Alex") -> [String] {
        NotesGenerator.farSideNames(in: answer, transcript: transcript, userName: user)
    }

    func testANameThatWasSaidIsKept() {
        XCTAssertEqual(names("You: Alex\nOthers: Dana", "Others: Hi, it's Dana.\nYou: Hi Dana."), ["Dana"])
    }

    func testANameNobodySaidIsMadeUp() {
        let transcript = "Others: Thanks for making time. Legal asked for a summary.\nYou: Yes, by Thursday."
        XCTAssertEqual(names("You: Alex\nOthers: Sarah, Alex", transcript), [])
        XCTAssertEqual(names("You: UNKNOWN\nOthers: UNKNOWN", transcript + " Unknown unknowns."), [])
    }

    func testYouAreNotTheFarSide() {
        XCTAssertEqual(names("Others: Alex, Dana", "Others: Alex, can you hear me?\nYou: Yes, Dana."), ["Dana"])
        XCTAssertEqual(names("Others: Alex", "Others: Alex, can you hear me?", user: ""), ["Alex"])
    }

    /// Who said a line is written in front of it, and isn't something said.
    func testLabelsAreNotNames() {
        XCTAssertEqual(names("Others: Others", "Others: Hello.\nYou: Hello."), [])
        XCTAssertEqual(names("Others: Dana", "Dana: Hello.\nYou: Hello."), [])
    }

    /// "До речі" was heard as "Дов'ячи" across a noisy room, and Seal asked
    /// whether that was somebody.
    func testAMisheardWordIsNoName() {
        let transcript = "Speaker 1: Дов'ячи, наша сусідка продає піаніно. Запитай у Тараса.\nSpeaker 2: Тарас уже знає."
        func names(_ well: Bool) -> [String] {
            NotesGenerator.farSideNames(in: "Others: Дов'ячи, Тарас", transcript: transcript, userName: "Alex", heardWell: well)
        }
        XCTAssertEqual(names(false), ["Тарас"])
        XCTAssertEqual(names(true), ["Дов'ячи", "Тарас"])
    }

    func testSeveralNames() {
        let transcript = "Others: Marcus is here too.\nYou: Hi Marcus, hi Dana, hi Priya."
        XCTAssertEqual(names("Others: Dana, Marcus and Priya", transcript), ["Dana", "Marcus", "Priya"])
        XCTAssertEqual(names("Others: Dana, Dana, Tom", transcript), ["Dana"])
    }

    func testOnlyThePartOfANameThatWasSaid() {
        XCTAssertEqual(names("Others: Dana Reyes", "You: Hi Dana."), ["Dana"])
        XCTAssertEqual(names("Others: Dana (customer success)", "You: Hi Dana, how is customer success?"), ["Dana"])
        XCTAssertEqual(names("Others: Jean-Luc O'Neil", "Others: This is Jean-Luc O'Neil."), ["Jean-Luc O'Neil"])
    }

    /// A name ends differently when its owner is spoken to.
    func testANameSpokenTo() {
        XCTAssertEqual(names("Others: Дана", "You: Привіт, Дано!"), ["Дана"])
        XCTAssertEqual(names("Others: Тарас", "You: Дякую, Тарасе."), ["Тарас"])
        XCTAssertEqual(names("Others: Mark", "You: Let's talk in March."), [])
        XCTAssertEqual(names("Others: Anna", "You: Hi Ann."), [])
    }

    func testAnAnswerThatIsntOne() {
        XCTAssertEqual(names("I can't tell who was speaking.", "Others: Hello."), [])
        XCTAssertEqual(names("", ""), [])
    }

    func testNamesInASentence() {
        XCTAssertEqual(HomeList.spoken([]), "")
        XCTAssertEqual(HomeList.spoken(["Dana"]), "Dana")
        XCTAssertEqual(HomeList.spoken(["Dana", "Marcus"]), "Dana and Marcus")
        XCTAssertEqual(HomeList.spoken(["Dana", "Marcus", "Priya"]), "Dana, Marcus and Priya")
    }

    func testAVoiceIsCalledWhatThePageCallsIt() {
        XCTAssertEqual(NotesGenerator.withPageLabels("- Спикер 1 запитав спікера 2. Наш спікер ще говорив 2 години.", asked: "Speaker 1: Привіт."),
                       "- Speaker 1 запитав Speaker 2. Наш спікер ще говорив 2 години.")
    }

    /// What the notes model made of "Speaker 1" on 2026-12-29, throughout the
    /// notes of an invented talk about a bicycle.
    func testAVoiceIsNotAPageUnlessSomebodySpokeOfPages() {
        let notes = "Сторінка 1 порадила сторінці 2 купити шолом. Лишилося 2 сторінки."
        XCTAssertEqual(NotesGenerator.withPageLabels(notes, asked: "Speaker 1: Купи шолом з обох сторін ринку.\nSpeaker 2: Добре."),
                       "Speaker 1 порадила Speaker 2 купити шолом. Лишилося 2 сторінки.")
        for said in ["Відкрий сторінку 2.", "На Сторінці 2 помилка.", "Там п'ять сторінок."] {
            XCTAssertEqual(NotesGenerator.withPageLabels(notes, asked: "Speaker 1: " + said), notes)
        }
    }
}
