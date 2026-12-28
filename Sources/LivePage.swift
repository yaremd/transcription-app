import SwiftUI

/// The meeting being recorded: a page to type on while Seal listens. What was
/// said so far is on the other half, for when you missed something.
struct LivePage: View {
    @ObservedObject var monitor: AudioMonitor
    let go: (Place) -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: MeetingStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var tab: PageTab
    @State private var discarding = false
    /// Moves with every click that should put the cursor in the line being
    /// typed.
    @State private var wanted = 0
    /// New lines pull the page along until you scroll up to read.
    @State private var following = true
    @State private var highlighted: Set<UUID> = []

    init(monitor: AudioMonitor, tab: PageTab = .notes, go: @escaping (Place) -> Void) {
        self.monitor = monitor
        self.go = go
        _tab = State(initialValue: tab)
    }

    private enum Spot { case draft }

    var body: some View {
        let said = tab == .transcript ? saidSoFar : []
        ScrollViewReader { proxy in
            Page(part: tab, clicked: tab == .notes ? { wanted += 1 } : nil) {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        TitleField(title: monitor.sessionTitle == AudioMonitor.untitled ? "" : monitor.sessionTitle) {
                            monitor.liveTitle = $0
                        }
                        MetaLine(text: meta)
                    }
                    switch tab {
                    case .notes:
                        VStack(alignment: .leading, spacing: 9) {
                            YourLines(blocks: $monitor.noteBlocks, shows: { !$0.isSeals }) { moment in
                                show(moment, proxy)
                            }
                            DraftLine(draft: monitor.draft, prompt: "Type what you want to remember. Seal writes the rest.",
                                      enter: monitor.commitDraft, wanted: wanted)
                                .id(Spot.draft)
                        }
                    case .transcript:
                        SaidSoFar(monitor: monitor, items: said, highlighted: highlighted, following: $following)
                    }
                }
            } bar: {
                BarStack {
                    SessionNotices(monitor: monitor)
                    AskBar(context: context, prompt: "Ask what you missed", actions: actions,
                           addToNotes: monitor.addNoteBlock, draft: AskStore.shared.draft(for: monitor.currentMeetingID)) {
                        BarClock(monitor: monitor)
                    } trailing: {
                        StopButton(monitor: monitor)
                    }
                }
            }
            .onChange(of: monitor.noteBlocks.count) { before, now in
                if tab == .notes, now > before { Task { @MainActor in proxy.scrollTo(Spot.draft) } }
            }
            .onChange(of: said.count &+ (said.last?.text.count ?? 0), initial: true) { before, now in
                guard following, let last = said.last else { return }
                Task { @MainActor in
                    withAnimation(reduceMotion || before == now ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) { BackButton { go(.home) } }
            ToolbarItem(placement: .principal) { PageSwitch(tabs: PageTab.titles, selection: $tab) }
            ToolbarItem(placement: .primaryAction) { LiveMoreMenu(monitor: monitor) { discarding = true } }
        }
        .confirmationDialog("Discard this recording?", isPresented: $discarding, titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                go(.home)
                monitor.discard()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What was said and what you typed will be deleted. This can't be undone.")
        }
        .onChange(of: tab) { _, now in
            if now == .notes {
                following = true
                highlighted = []
            }
        }
    }

    private var meta: String {
        let people = HomeList.brief(HomeList.tidy(monitor.sessionEvent?.attendees ?? [], without: settings.userName))
        return people.isEmpty ? "Now" : "Now · \(people)"
    }

    /// What was said, with the slides in between, and what is being said
    /// right now at the end.
    private var saidSoFar: [TranscriptItem] {
        let spoken = monitor.transcript.map { line in
            TranscriptItem(id: line.id, speaker: line.speaker, text: line.text, at: line.at, isYou: line.speaker == "You",
                           voiceIndex: nil, voice: nil, live: false)
        }
        let items = TranscriptItem.merging(spoken, frames: monitor.frames) {
            store.frameURL(for: monitor.currentMeetingID, fileName: $0.fileName)
        }
        return items + Self.speaking.compactMap { speaker, id in
            guard let text = monitor.liveLines[speaker], !text.isEmpty else { return nil }
            return TranscriptItem(id: id, speaker: speaker, text: text, at: nil, isYou: speaker == "You",
                                  voiceIndex: nil, voice: nil, live: true)
        }
    }
    private static let speaking = [("You", UUID()), ("Others", UUID())]

    /// Goes to what was being said at a moment of your notes.
    private func show(_ moment: Date, _ proxy: ScrollViewProxy) {
        let moments = TranscriptMoments(items: saidSoFar)
        guard let index = moments.index(at: moment) else { return }
        following = false
        highlighted = moments.around(index)
        tab = .transcript
        Task { @MainActor in
            // The other half has to be on the page before it can scroll.
            try? await Task.sleep(nanoseconds: 60_000_000)
            proxy.scrollTo(moments.items[index].id, anchor: .center)
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation(.easeOut(duration: 0.4)) { highlighted = [] }
        }
    }

    private var actions: [AskBarAction] {
        [
            AskBarAction(id: "pause", title: monitor.isPaused ? "Go on recording" : "Pause",
                         symbol: monitor.isPaused ? "play" : "pause", group: .session) { monitor.pauseResume() },
            AskBarAction(id: "stop", title: "Stop, and write the notes", symbol: "stop", group: .session, hint: "⇧⌘R") {
                monitor.stop()
            },
            AskBarAction(id: "star", title: "Star this moment", symbol: "star", group: .session, hint: "⇧⌘H") {
                monitor.addHighlight()
            },
            AskBarAction(id: "snap", title: "Save what's on the screen", symbol: "camera.viewfinder", group: .session,
                         hint: "⇧⌘S") { monitor.snapScreen() },
            AskBarAction(id: "transcript", title: tab == .notes ? "Show the transcript" : "Show your notes",
                         symbol: "text.quote", group: .transcript, hint: "⇧⌘T",
                         shortcut: KeyboardShortcut("t", modifiers: [.command, .shift])) {
                tab = tab == .notes ? .transcript : .notes
            },
        ]
    }

    private var context: AskContext {
        let monitor = monitor, userName = settings.userName
        return AskContext(meetingID: monitor.currentMeetingID, live: true, languageHint: monitor.language.notesHint,
                          backend: settings.notesBackend, lines: {
            let start = monitor.recordingStart ?? monitor.transcript.first?.at ?? Date()
            func label(_ at: Date, _ who: String) -> String { "\(AskTranscriptFeed.stamp(at.timeIntervalSince(start))) \(who)" }
            var lines = monitor.transcript.map {
                AskTranscriptFeed.Line(id: $0.id, label: label($0.at, $0.speaker), text: $0.text)
            }
            // Captures go in at the end, in the order they arrived: the
            // conversation is only ever added to.
            for frame in monitor.frames {
                lines.append(AskTranscriptFeed.Line(id: frame.id, label: label(frame.at, frame.label), text: frame.transcriptLine))
            }
            return lines
        }, transcriptText: {
            Meeting.interleaved(speech: monitor.transcript.map { (at: $0.at, text: "\($0.speaker): \($0.text)") },
                                frames: monitor.frames).joined(separator: "\n")
        }, participants: {
            let name = userName.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : "PARTICIPANTS: You = \(name)"
        })
    }
}

/// The other half of the live page.
private struct SaidSoFar: View {
    @ObservedObject var monitor: AudioMonitor
    let items: [TranscriptItem]
    let highlighted: Set<UUID>
    @Binding var following: Bool

    private struct Edge: Equatable {
        /// How far down the page is scrolled, and how much is left under it.
        var top: CGFloat
        var below: CGFloat
    }
    /// Where the page was a moment ago. Only compared with, so it is kept
    /// where changing it draws nothing.
    private final class Before { var top: CGFloat = 0 }
    @State private var before = Before()

    var body: some View {
        if items.isEmpty {
            HearingYou(levels: monitor.levels, callAudioOn: monitor.systemAudioOn)
        } else {
            let moments = TranscriptMoments(items: items)
            TranscriptColumn(moments: moments, highlighted: highlighted, stars: moments.stars(monitor.noteBlocks),
                             toggleStar: toggleStar)
                // Whether you are at the end is decided by what you do, not
                // by the page growing under you.
                .onGeometryChange(for: Edge.self) { geometry in
                    let shown = geometry.bounds(of: .scrollView) ?? .zero
                    return Edge(top: shown.minY, below: geometry.size.height - shown.maxY)
                } action: { now in
                    if now.below < 40 {
                        if highlighted.isEmpty { following = true }
                    } else if now.top < before.top - 1 {
                        following = false
                    }
                    before.top = now.top
                }
        }
    }

    private func toggleStar(_ star: NoteBlock) { monitor.noteBlocks.toggleStar(star) }
}

extension [NoteBlock] {
    /// Seal's star becomes yours, with nothing to say yet. Yours goes away,
    /// and if there were words with it, they stay as a note.
    mutating func toggleStar(_ star: NoteBlock) {
        guard let index = firstIndex(where: { $0.id == star.id }) else { return }
        switch NoteMark.parse(star.text) {
        case .flagged(let why): self[index].text = NoteMark.highlight(why).marking(why)
        case .highlight(let words) where !words.isEmpty: self[index].text = words
        default: remove(at: index)
        }
    }
}

/// When, how long and who, and a word if the notes go through a cloud model:
/// the only time anything leaves the Mac.
struct MetaLine: View {
    let text: String
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(text)
                .font(Theme.body)
                .foregroundStyle(.secondary)
            if settings.usingCloudNotes { PrivacyBadge(usingCloud: true, compact: true) }
        }
    }
}

// MARK: - Before it starts

/// A meeting that is in the calendar and hasn't started. What you type here
/// is waiting at the top of its notes when it does.
struct AheadPage: View {
    let meeting: UpcomingMeeting
    let now: Date
    let monitor: AudioMonitor
    let go: (Place) -> Void
    let record: (UpcomingMeeting) -> Void

    @EnvironmentObject private var settings: AppSettings
    @State private var lines: [NoteBlock]
    @StateObject private var draft = LiveDraft()
    @State private var wanted = 0
    /// The recording has the lines now.
    @State private var handedOver = false

    init(meeting: UpcomingMeeting, now: Date, monitor: AudioMonitor, go: @escaping (Place) -> Void,
         record: @escaping (UpcomingMeeting) -> Void) {
        self.meeting = meeting
        self.now = now
        self.monitor = monitor
        self.go = go
        self.record = record
        _lines = State(initialValue: AheadNotes.shared.lines(for: meeting).map { NoteBlock(text: $0, at: meeting.start) })
    }

    var body: some View {
        Page(clicked: { wanted += 1 }) {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: meeting.title, meta: meta)
                VStack(alignment: .leading, spacing: 9) {
                    YourLines(blocks: $lines)
                    DraftLine(draft: draft, prompt: "Type what you want to bring up.", enter: enter, wanted: wanted)
                }
            }
        } bar: {
            AheadBar(monitor: monitor, openLive: { go(.live) }) {
                enter()
                save()
                handedOver = true
                record(meeting)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) { BackButton { go(.home) } }
        }
        .onChange(of: lines) { _, _ in save() }
        .onDisappear(perform: leave)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in leave() }
    }

    private var meta: String {
        let people = HomeList.brief(HomeList.tidy(meeting.attendees, without: settings.userName))
        return (["Today, \(HomeList.time(meeting.start))", meeting.startsIn(now), people].compactMap { $0 })
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func enter() {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.text = ""
        if !text.isEmpty { lines.append(NoteBlock(text: NoteMark.normalized(text), at: meeting.start)) }
    }

    private func save() {
        guard !handedOver else { return }
        AheadNotes.shared.set(lines.map(\.text), for: meeting)
    }

    private func leave() {
        guard !handedOver else { return }
        enter()
        save()
    }
}

private struct AheadBar: View {
    @ObservedObject var monitor: AudioMonitor
    let openLive: () -> Void
    let record: () -> Void

    var body: some View {
        BarStack {
            SessionNotices(monitor: monitor)
            if monitor.isRunning {
                LiveElsewhereBar(monitor: monitor, open: openLive)
            } else {
                RecordButton(action: record)
            }
        }
    }
}
