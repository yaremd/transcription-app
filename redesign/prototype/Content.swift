// The invented meetings the prototype shows. Nobody here is real, and nothing
// is read from a Seal library: every word on screen comes from this file.

import Foundation

/// Something to do after a meeting. No owner means it is yours.
struct Step: Identifiable, Hashable {
    let id: String
    var text: String
    var owner: String? = nil
    var done = false
}

/// One turn of the transcript.
struct Line: Identifiable, Hashable {
    let id: Int
    var speaker: String
    var text: String
    /// A slide Seal caught at this moment, shown under the line.
    var slide = false
}

struct Meeting: Identifiable, Hashable {
    let id: String
    var title: String
    var time: String
    var people: [String] = []
    /// Nil until the meeting has happened.
    var minutes: Int? = nil
    /// Set while the meeting is still ahead: "in 25 min".
    var startsIn: String? = nil
    /// What the person typed during the meeting.
    var jots: [String] = []
    /// What Seal wrote.
    var summary = ""
    var decisions: [String] = []
    var steps: [Step] = []
    var lines: [Line] = []

    /// "Dana, Marcus · 28 min"
    var subline: String {
        let who = people.joined(separator: ", ")
        guard let minutes else { return who }
        return who.isEmpty ? "\(minutes) min" : "\(who) · \(minutes) min"
    }
}

struct Day: Identifiable, Hashable {
    let id: String
    var name: String
    /// Only today has one: it is the page's title.
    var date: String? = nil
    var meetings: [Meeting]
}

/// A meeting the search found, with the line that matched.
struct Found: Identifiable, Hashable {
    let id: String
    var meeting: Meeting
    var line: String
}

struct FoundDay: Identifiable, Hashable {
    let id: String
    var name: String
    var found: [Found]
}

struct Answer: Equatable {
    var question: String
    var text: String
}

enum Sample {
    static let review = Meeting(
        id: "review", title: "Design review: onboarding flow", time: "15:30",
        people: ["Priya", "Tom"], startsIn: "in 25 min",
        jots: [
            "merge the two permission screens",
            "step 2 is too wordy, Tom cuts it",
            "ask Priya for the recording of test 4",
        ],
        lines: [
            Line(id: 1, speaker: "Priya", text: "Four of five people stopped at the second permission screen. They thought they had already said yes."),
            Line(id: 2, speaker: "Tom", text: "We could merge them. One screen, two switches, and a line about why each one is needed."),
            Line(id: 3, speaker: "You", text: "Let's do that. Can you cut the text on step two as well?"),
            Line(id: 4, speaker: "Tom", text: "Yes, you'll have it tomorrow."),
        ])

    /// The same meeting once it is over and written up.
    static var reviewDone: Meeting {
        var meeting = review
        meeting.startsIn = nil
        meeting.minutes = 24
        meeting.summary = "Four of five people stopped at the second permission screen, because they thought they had already said yes. The two screens become one, with a line about why each permission is needed."
        meeting.decisions = [
            "Merge the two permission screens into one, with two switches.",
            "Cut the text on step two.",
        ]
        meeting.steps = [
            Step(id: "recording", text: "Ask Priya for the recording of test 4"),
            Step(id: "copy", text: "Send the shorter text for step two tomorrow", owner: "Tom"),
        ]
        return meeting
    }

    static let pilot = Meeting(
        id: "pilot", title: "Support pilot review with Northwind", time: "11:00",
        people: ["Dana", "Marcus"], minutes: 28,
        jots: [
            "support 70% daily, great",
            "sales: draft follow-up before hang-up?",
            "legal one-pager by Thu",
        ],
        summary: "The support pilot landed well: about 70% of the support team now uses Seal every day. Sales adopted it more slowly, because their calls are short and the follow-up has to be ready before the call ends.",
        decisions: [
            "Roll out to the support team on 25 November, if IT signs off on the install by Wednesday.",
            "Hold the sales rollout until follow-up drafts are ready within a minute of the call.",
        ],
        steps: [
            Step(id: "legal", text: "Send legal a one-page summary of what stays on the device, by Thursday"),
            Step(id: "templates", text: "Share two follow-up templates with Marcus"),
            Step(id: "date", text: "Confirm the rollout date with the support leads", owner: "Dana"),
        ],
        lines: [
            Line(id: 1, speaker: "Dana", text: "Thanks for making time. I wanted to walk through where the pilot landed before we talk about the rollout."),
            Line(id: 2, speaker: "You", text: "Sounds good. I have the numbers from the last two weeks in front of me."),
            Line(id: 3, speaker: "Dana", text: "Short version: support went well. About seventy percent of the team uses it every day now.", slide: true),
            Line(id: 4, speaker: "Marcus", text: "Sales was slower. Our calls are short, and people want the follow-up drafted before they hang up."),
            Line(id: 5, speaker: "You", text: "Is that the training, or does the workflow just not fit?"),
            Line(id: 6, speaker: "Marcus", text: "Mostly the workflow. If the draft isn't ready a minute after the call, nobody goes back to it."),
            Line(id: 7, speaker: "You", text: "Okay. Let's keep the rollout to support for now and revisit sales once the follow-up timing is sorted."),
            Line(id: 8, speaker: "Dana", text: "Agreed. One more thing. Legal asked for a one-page summary of what stays on the device. Could you send that by Friday?"),
            Line(id: 9, speaker: "You", text: "Yes, I'll have it to you by Thursday."),
        ])

    static let sync = Meeting(
        id: "sync", title: "Weekly product sync", time: "09:30",
        people: ["Priya", "Tom", "Ana"], minutes: 42,
        summary: "Release notes are ready. The build ships on Thursday after one more round of checks.")

    static let oneToOne = Meeting(
        id: "priya", title: "1:1 with Priya", time: "16:00", people: ["Priya"], minutes: 31,
        steps: [Step(id: "plan", text: "Hand the research plan over to Priya")])

    static let hiring = Meeting(
        id: "hiring", title: "Hiring loop: product designer", time: "13:00", people: ["Ana"], minutes: 54)

    static let investor = Meeting(
        id: "investor", title: "Investor update prep", time: "14:00", people: ["Tom"], minutes: 36,
        steps: [
            Step(id: "chart", text: "Add the retention chart to the deck"),
            Step(id: "draft", text: "Send Tom the second draft"),
        ])

    static let pricing = Meeting(
        id: "pricing", title: "Pricing page copy", time: "10:15", people: ["Ana", "Leo"], minutes: 22)

    static let days = [
        Day(id: "today", name: "Today", date: "Tuesday 17 November", meetings: [review, pilot, sync]),
        Day(id: "yesterday", name: "Yesterday", meetings: [oneToOne, hiring]),
        Day(id: "friday", name: "Friday 13 November", meetings: [investor, pricing]),
    ]

    /// What "legal" finds.
    static let foundWord = "legal"
    static let found = [
        FoundDay(id: "today", name: "Today", found: [
            Found(id: "f1", meeting: pilot, line: "Dana: Legal asked for a one-page summary of what stays on the device."),
        ]),
        FoundDay(id: "yesterday", name: "Yesterday", found: [
            Found(id: "f2", meeting: oneToOne, line: "Priya wants legal to see the research plan first."),
        ]),
        FoundDay(id: "friday", name: "Friday 13 November", found: [
            Found(id: "f3", meeting: pricing, line: "Leo checks the refund line with legal."),
        ]),
    ]

    /// The day page's own words: a note and the day's to-dos.
    static let dayNote = "Ask Tom about the release date before lunch."
    static let daySteps = [
        Step(id: "d1", text: "Send legal a one-page summary, by Thursday"),
        Step(id: "d2", text: "Share two follow-up templates with Marcus"),
        Step(id: "d3", text: "Book the room for the workshop", done: true),
    ]

    static let reviewAnswer = Answer(
        question: "What did Tom promise?",
        text: "The shorter text for step two, by tomorrow.")

    static let answer = Answer(
        question: "What did we promise legal?",
        text: "A one-page summary of what stays on the device. Dana asked for it by Friday, and you said you would send it by Thursday.")
}
