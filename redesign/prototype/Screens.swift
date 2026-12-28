// The screens. There are two places, the list and a meeting, and each has one
// switch at the top and one bar at the bottom.

import SwiftUI

struct RootView: View {
    @Bindable var stage: Stage

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch stage.place {
                case .firstRun: FirstRunPage(stage: stage)
                case .home: HomePage(stage: stage)
                case .day: DayPage(stage: stage)
                case .page: MeetingPage(stage: stage)
                }
            }
            .frame(maxWidth: Metrics.measure, alignment: .leading)
            .padding(.horizontal, Metrics.margin)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .bottom, spacing: 0) { SealBar(stage: stage) }
        .background(Theme.background)
        .allowsHitTesting(!stage.still)
        .toolbar { SealToolbar(stage: stage) }
        .toolbar(removing: .title)
        .tint(Theme.selection)
    }
}

// MARK: - The top

struct SealToolbar: ToolbarContent {
    @Bindable var stage: Stage

    var body: some ToolbarContent {
        switch stage.place {
        case .firstRun:
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
                .sharedBackgroundVisibility(.hidden)
        case .home:
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $stage.homeTab) {
                    ForEach(HomeTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                if stage.searching {
                    FindField(stage: stage)
                } else {
                    Button("Find a meeting", systemImage: "magnifyingglass") { stage.searching = true }
                        .keyboardShortcut("f", modifiers: .command)
                }
            }
        case .day:
            ToolbarItemGroup(placement: .navigation) {
                Button("Day before", systemImage: "chevron.left") {}
                Button("Day after", systemImage: "chevron.right") {}
            }
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                Button("Find a meeting", systemImage: "magnifyingglass") {}
            }
        case .page:
            ToolbarItem(placement: .navigation) {
                Button("All meetings", systemImage: "chevron.left", action: stage.goHome)
            }
            if stage.phase != .ahead {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $stage.pageTab) {
                        ForEach(PageTab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !stage.isLive { ShareMenu() }
                    MoreMenu(live: stage.isLive)
                }
            }
        }
    }
}

/// The magnifier, opened: ⌘F, type, and the list below becomes the answers.
struct FindField: View {
    @Bindable var stage: Stage
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Find a meeting", text: $stage.find)
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .focused($typing)
                .onAppear { typing = !stage.still }
            Button("Close search", systemImage: "xmark.circle.fill") {
                stage.find = ""
                stage.searching = false
            }
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .foregroundStyle(.tertiary)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 9)
        .frame(width: 210)
    }
}

/// The ways a meeting leaves Seal.
struct ShareMenu: View {
    var body: some View {
        Menu("Share", systemImage: "square.and.arrow.up") {
            Button("Copy notes", systemImage: "doc.on.doc") {}
            Button("Copy transcript", systemImage: "text.quote") {}
            Divider()
            Button("Save as PDF…", systemImage: "doc.richtext") {}
            Button("Save as Word…", systemImage: "doc") {}
            Button("Save as Markdown…", systemImage: "number") {}
        }
        .menuIndicator(.hidden)
    }
}

/// Everything that used to be on screen all the time.
struct MoreMenu: View {
    let live: Bool

    var body: some View {
        Menu("More", systemImage: "ellipsis") {
            if live {
                Button("Star this moment", systemImage: "star") {}
                Button("Save what's on the screen", systemImage: "camera.viewfinder") {}
                Divider()
                Menu("Microphone", systemImage: "mic") { Button("Automatic") {} }
                Menu("Language", systemImage: "globe") { Button("Automatic") {} }
                Divider()
                Button("Discard recording…", systemImage: "trash", role: .destructive) {}
            } else {
                Menu("Rewrite notes", systemImage: "wand.and.sparkles") {
                    Button("Shorter") {}
                    Button("More detail") {}
                    Button("As bullet points") {}
                }
                Button("Draft a follow-up", systemImage: "envelope") {}
                Divider()
                Menu("Folder", systemImage: "folder") { Button("New folder…") {} }
                Button("Tags…", systemImage: "tag") {}
                Button("Name the speakers…", systemImage: "person.2") {}
                Divider()
                Button("Delete meeting…", systemImage: "trash", role: .destructive) {}
            }
        }
        .menuIndicator(.hidden)
    }
}

// MARK: - The list

struct HomePage: View {
    @Bindable var stage: Stage

    var body: some View {
        switch stage.homeTab {
        case _ where stage.searching:
            FoundList(open: stage.open)
                .padding(.top, 20)
        case .meetings:
            VStack(alignment: .leading, spacing: 26) {
                ForEach(stage.days) { day in
                    DaySection(day: day, open: stage.open)
                }
            }
            .padding(.top, 20)
        case .todo:
            TodoList(stage: stage)
                .padding(.top, 20)
        }
    }
}

struct DaySection: View {
    let day: Day
    let open: (Meeting) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let date = day.date {
                PageHeader(title: day.name, meta: date)
                    .padding(.bottom, 12)
            } else {
                Text(day.name)
                    .font(Theme.docHeading)
                    .padding(.bottom, 4)
            }
            ForEach(day.meetings) { meeting in
                MeetingRow(meeting: meeting) { open(meeting) }
            }
        }
    }
}

struct MeetingRow: View {
    let meeting: Meeting
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(meeting.time)
                    .font(Face.small)
                    .monospacedDigit()
                    .foregroundStyle(meeting.time == "Now" ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.secondary))
                    .frame(width: Metrics.lead, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(meeting.title)
                        .font(Face.readingMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(meeting.subline)
                        .font(Face.small)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 16)
                if let startsIn = meeting.startsIn {
                    Text(startsIn)
                        .font(Face.small)
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, -12)
    }
}

/// The same list, with the line that matched in place of the people.
/// Folders, people and tags are ways to narrow it, not places to go.
struct FoundList: View {
    let open: (Meeting) -> Void

    private var count: Int { Sample.found.flatMap(\.found).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 9) {
                PageHeader(title: "\(count) meetings")
                HStack(spacing: 18) {
                    NarrowMenu(title: "Any folder", choices: ["Northwind", "Hiring", "Investors"])
                    NarrowMenu(title: "Anyone", choices: ["Ana", "Dana", "Leo", "Marcus", "Priya", "Tom"])
                    NarrowMenu(title: "Any tag", choices: ["Pilot", "Launch"])
                }
            }
            ForEach(Sample.found) { day in
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.name)
                        .font(Theme.docHeading)
                        .padding(.bottom, 4)
                    ForEach(day.found) { found in
                        FoundRow(found: found) { open(found.meeting) }
                    }
                }
            }
        }
    }
}

struct NarrowMenu: View {
    let title: String
    let choices: [String]
    @State private var chosen: String?

    var body: some View {
        Menu {
            Button(title) { chosen = nil }
            Divider()
            ForEach(choices, id: \.self) { choice in
                Button(choice) { chosen = choice }
            }
        } label: {
            HStack(spacing: 4) {
                Text(chosen ?? title)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(Face.small)
            .foregroundStyle(chosen == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct FoundRow: View {
    let found: Found
    let open: () -> Void
    @State private var hovering = false

    /// The line, with the word that matched in full ink.
    private var line: AttributedString {
        var line = AttributedString(found.line)
        line.foregroundColor = .secondary
        if let match = line.range(of: Sample.foundWord, options: .caseInsensitive) {
            line[match].foregroundColor = .primary
            line[match].font = Face.smallMedium
        }
        return line
    }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(found.meeting.time)
                    .font(Face.small)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: Metrics.lead, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(found.meeting.title)
                        .font(Face.readingMedium)
                        .foregroundStyle(.primary)
                    Text(line)
                        .font(Face.small)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, -12)
    }
}

/// Every open step from every meeting, under the meeting it came from.
struct TodoList: View {
    @Bindable var stage: Stage

    private var groups: [Meeting] {
        stage.days.flatMap(\.meetings).filter { !$0.steps.filter { $0.owner == nil }.isEmpty }
    }

    private var count: Int {
        groups.flatMap(\.steps).filter { $0.owner == nil && !stage.ticked.contains($0.id) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            PageHeader(title: count == 1 ? "1 thing to do" : "\(count) things to do")
            ForEach(groups) { meeting in
                VStack(alignment: .leading, spacing: 11) {
                    Button(meeting.title) { stage.open(meeting) }
                        .buttonStyle(.plain)
                        .font(Theme.docHeading)
                    ForEach(meeting.steps.filter { $0.owner == nil }) { step in
                        StepRow(step: step, done: stage.ticked.contains(step.id)) { stage.toggle(step) }
                    }
                }
            }
            Button("Show 6 done") {}
                .buttonStyle(.plain)
                .font(Face.small)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - A meeting

struct MeetingPage: View {
    @Bindable var stage: Stage

    private var meta: String {
        let meeting = stage.meeting
        let who = meeting.people.joined(separator: ", ")
        switch stage.phase {
        case .ahead:
            return ["Today, \(meeting.time)", meeting.startsIn, who.isEmpty ? nil : who]
                .compactMap { $0 }.joined(separator: " · ")
        case .live: return who.isEmpty ? "Now" : "Now · \(who)"
        case .writing, .saved:
            return ["Today, \(meeting.time)", meeting.minutes.map { "\($0) min" }, who.isEmpty ? nil : who]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: stage.meeting.title, meta: meta)
            switch stage.pageTab {
            case .notes: NotesBody(stage: stage)
            case .transcript: TranscriptBody(lines: stage.meeting.lines)
            }
        }
        .padding(.top, 20)
    }
}

struct NotesBody: View {
    @Bindable var stage: Stage

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Jots(stage: stage)
            switch stage.phase {
            case .ahead, .live: EmptyView()
            case .writing: WritingLine()
            case .saved: WriteUp(stage: stage)
            }
        }
    }
}

/// Your words, where you typed them.
struct Jots: View {
    @Bindable var stage: Stage
    @FocusState private var typing: Bool

    private var prompt: String { stage.phase == .ahead ? Prompt.before : Prompt.during }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(stage.meeting.jots, id: \.self) { jot in
                Text(jot)
                    .font(Face.reading)
                    .lineSpacing(Theme.docLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if stage.isTyping {
                if stage.still {
                    StillCaret(prompt: stage.meeting.jots.isEmpty ? prompt : " ")
                } else {
                    TextField("Your notes", text: $stage.draft,
                              prompt: Text(stage.meeting.jots.isEmpty ? prompt : "").foregroundStyle(.secondary))
                        .textFieldStyle(.plain)
                        .font(Face.reading)
                        .focused($typing)
                        .onSubmit { stage.commitDraft(); typing = true }
                        .onAppear { typing = true }
                }
            }
        }
    }
}

enum Prompt {
    static let before = "Type what you want to bring up."
    static let during = "Type what you want to remember. Seal writes the rest."
}

/// The cursor, for a photograph: a real one blinks.
struct StillCaret: View {
    let prompt: String

    var body: some View {
        Text(prompt)
            .font(Face.reading)
            .lineSpacing(Theme.docLineSpacing)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 3)
            .overlay(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Theme.accent)
                    .frame(width: 2, height: 19)
            }
    }
}

struct WritingLine: View {
    var body: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text("Writing your notes")
                .font(Face.reading)
                .foregroundStyle(Theme.inkAI)
        }
    }
}

struct WriteUp: View {
    @Bindable var stage: Stage

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            SealText(text: stage.meeting.summary)
            if !stage.meeting.decisions.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Decisions").font(Face.heading)
                    ForEach(stage.meeting.decisions, id: \.self) { SealBullet(text: $0) }
                }
            }
            if !stage.meeting.steps.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Next steps").font(Face.heading)
                    ForEach(stage.meeting.steps) { step in
                        StepRow(step: step, done: stage.ticked.contains(step.id)) { stage.toggle(step) }
                    }
                }
            }
        }
    }
}

struct TranscriptBody: View {
    let lines: [Line]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(line.speaker)
                        .font(Face.smallMedium)
                        .foregroundStyle(line.speaker == "You" ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                        .frame(width: Metrics.lead, alignment: .leading)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(line.text)
                            .font(Face.reading)
                            .lineSpacing(Theme.docLineSpacing)
                            .fixedSize(horizontal: false, vertical: true)
                        if line.slide { SlidePicture() }
                    }
                }
            }
        }
    }
}

/// A slide Seal caught, at the moment it was shown.
struct SlidePicture: View {
    private let rows = [("70%", "of support agents use it every day"),
                        ("4.6 / 5", "average rating from the team"),
                        ("36 sec", "median time to a finished summary")]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Support pilot: week 2")
                .font(.system(size: 11, weight: .bold))
                .padding(.bottom, 3)
            ForEach(rows, id: \.0) { row in
                HStack(spacing: 0) {
                    Text(row.0).font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(red: 0.08, green: 0.32, blue: 0.24))
                        .frame(width: 44, alignment: .leading)
                    Text(row.1).font(.system(size: 7.5))
                }
            }
        }
        .foregroundStyle(Color(white: 0.13))
        .padding(14)
        .frame(width: 208, height: 117, alignment: .topLeading)
        .background(Color(red: 0.99, green: 0.995, blue: 0.985), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border, lineWidth: 1))
        .accessibilityLabel("A slide: Support pilot, week 2")
    }
}

// MARK: - The first time

struct FirstRunPage: View {
    @Bindable var stage: Stage

    var body: some View {
        VStack(spacing: 0) {
            Pup(name: "seal-listening", width: 150, ratio: 300.0 / 175.0)
                .padding(.bottom, 18)
            Text("Seal takes the notes")
                .font(Face.title)
                .padding(.bottom, 10)
            Text("Talk as usual. Seal listens, and writes the notes when you stop. Everything stays on this Mac.")
                .font(Face.reading)
                .lineSpacing(Theme.docLineSpacing)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .padding(.bottom, 34)
            VStack(spacing: 0) {
                AllowRow(title: "Your voice", detail: "The microphone", on: $stage.microphoneOn)
                ThemeDivider()
                AllowRow(title: "Everyone else on the call", detail: "The sound your Mac plays", on: $stage.callAudioOn)
                ThemeDivider()
                DownloadRow(title: "The notes writer", detail: "Downloads once, then works offline", done: 0.38)
            }
            .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 44)
    }
}

struct AllowRow: View {
    let title: String
    let detail: String
    @Binding var on: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Face.readingMedium)
                Text(detail).font(Face.small).foregroundStyle(.secondary)
            }
            Spacer()
            if on {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.trailing, 12)
                    .accessibilityLabel("Allowed")
            } else {
                Button("Allow") { on = true }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .tint(Theme.accent)
            }
        }
        .padding(.vertical, 14)
    }
}

/// The model that writes the notes, on its way. Recording works meanwhile.
struct DownloadRow: View {
    let title: String
    let detail: String
    let done: Double

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Face.readingMedium)
                Text(detail).font(Face.small).foregroundStyle(.secondary)
            }
            Spacer()
            Text(done, format: .percent.precision(.fractionLength(0)))
                .font(Face.small)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.trailing, 12)
        }
        .padding(.vertical, 14)
    }
}

/// The mascot, read straight from the app's own pictures.
struct Pup: View {
    let name: String
    let width: CGFloat
    let ratio: CGFloat

    var body: some View {
        if let image = NSImage(contentsOfFile: "\(Pictures.folder)/\(name)@2x.png") {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: width, height: width / ratio)
                .accessibilityHidden(true)
        }
    }
}

enum Pictures {
    static let folder = ProcessInfo.processInfo.environment["SEAL_PROTO_PICTURES"] ?? "."
}

// MARK: - The other idea: a page a day

struct DayPage: View {
    @Bindable var stage: Stage

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "Tuesday 17 November")
            VStack(alignment: .leading, spacing: 11) {
                Text(Sample.dayNote).font(Face.reading)
                ForEach(Sample.daySteps) { step in
                    StepRow(step: step, done: step.done) {}
                }
            }
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Sample.days[0].meetings) { meeting in
                    DayMeeting(meeting: meeting)
                }
            }
            .padding(.top, 4)
        }
        .padding(.top, 20)
    }
}

struct DayMeeting: View {
    let meeting: Meeting

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(meeting.time)
                .font(Face.small)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: Metrics.lead, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(meeting.title).font(Face.readingMedium)
                    Spacer(minLength: 16)
                    if let startsIn = meeting.startsIn {
                        Text(startsIn).font(Face.small).foregroundStyle(Theme.accent)
                    }
                }
                if meeting.minutes == nil {
                    Text(meeting.subline).font(Face.small).foregroundStyle(.secondary)
                } else {
                    SealText(text: meeting.summary)
                }
            }
        }
    }
}
