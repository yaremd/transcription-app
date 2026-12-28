// What the prototype is showing right now.

import SwiftUI

enum HomeTab: String, CaseIterable, Identifiable {
    case meetings = "Meetings", todo = "To do"
    var id: Self { self }
}

enum PageTab: String, CaseIterable, Identifiable {
    case notes = "Notes", transcript = "Transcript"
    var id: Self { self }
}

@MainActor @Observable
final class Stage {
    enum Place { case firstRun, home, day, page }
    /// Ahead: opened from the calendar before it starts, to jot things down.
    enum Phase { case ahead, live, writing, saved }

    var place = Place.home
    var homeTab = HomeTab.meetings
    var pageTab = PageTab.notes
    var phase = Phase.saved
    var meeting = Sample.pilot
    var days = Sample.days
    /// Steps ticked off, by id.
    var ticked: Set<String> = []

    /// Seconds into the live recording.
    var elapsed = 760
    /// A meeting from the calendar is about to start.
    var soon = false
    var searching = false
    var find = ""
    /// The line being typed on the live page.
    var draft = ""
    var question = ""
    var answer: Answer?
    var microphoneOn = false
    var callAudioOn = false

    /// Being photographed: no pointer, no blinking, no running clock.
    var still = false

    var clock: String { String(format: "%d:%02d", elapsed / 60, elapsed % 60) }
    var isLive: Bool { phase == .live }
    /// Your own lines can be typed before and during a meeting.
    var isTyping: Bool { phase == .live || phase == .ahead }

    // MARK: What the buttons do

    func open(_ meeting: Meeting) {
        self.meeting = meeting
        if meeting.startsIn != nil {
            self.meeting.jots = []
            self.meeting.lines = []
            phase = .ahead
        } else {
            phase = .saved
        }
        pageTab = .notes
        answer = nil
        place = .page
    }

    func record() {
        commitDraft()
        // Recording from the meeting's own page keeps what you typed before it.
        let before = place == .page && phase == .ahead ? meeting.jots : []
        meeting = Sample.review
        meeting.jots = before
        meeting.lines = []
        searching = false
        elapsed = 0
        phase = .live
        pageTab = .notes
        answer = nil
        place = .page
    }

    func stop() {
        commitDraft()
        phase = .writing
        place = .page
        pageTab = .notes
        meeting.minutes = max(1, elapsed / 60)
        meeting.startsIn = nil
        meeting.lines = Sample.review.lines
    }

    /// The write-up arrives: the text is the sample's, the notes are yours.
    func finishWriting() {
        let done = Sample.reviewDone
        meeting.summary = done.summary
        meeting.decisions = done.decisions
        meeting.steps = done.steps
        phase = .saved
        if let row = days[0].meetings.firstIndex(where: { $0.id == meeting.id }) {
            days[0].meetings[row] = meeting
        }
    }

    func goHome() {
        answer = nil
        if phase == .ahead { phase = .saved }
        place = .home
    }

    func commitDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        guard !text.isEmpty else { return }
        meeting.jots.append(text)
    }

    func ask() {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        question = ""
        guard !asked.isEmpty else { return }
        let known = meeting.id == Sample.review.id ? Sample.reviewAnswer : Sample.answer
        answer = Answer(question: asked, text: known.text)
    }

    func toggle(_ step: Step) {
        if ticked.remove(step.id) == nil { ticked.insert(step.id) }
    }
}
