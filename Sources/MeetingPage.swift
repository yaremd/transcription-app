import SwiftUI

/// A saved meeting: your lines, what Seal wrote, and what is left to do, with
/// everything that was said on the other half of the page. The bar asks it
/// questions.
struct MeetingPage: View {
    let meeting: Meeting
    let monitor: AudioMonitor
    @ObservedObject var jobs: MeetingJobs
    let prompts: LibraryPrompts
    let go: (Place) -> Void

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var entitlements: EntitlementService
    @ObservedObject private var custom = CustomTemplateStore.shared

    @State private var tab: PageTab
    /// Your lines as they are being typed. They reach the library a moment
    /// after you stop, not on every key.
    @State private var yours: [NoteBlock]
    @State private var savingYours: Task<Void, Never>?
    @StateObject private var cursor = LineCursor()
    /// There is a list of next steps to begin.
    @State private var addingStep = false
    @State private var tagging = false
    @State private var naming = false
    @State private var jump: Jump?
    @State private var highlighted: Set<UUID> = []
    /// Something that was just done, said for a moment above the bar.
    @State private var said: String?
    @State private var editingTemplates = false
    @State private var reporting = false

    private struct Jump: Equatable {
        let line: UUID
        let pulse: Int
    }

    init(meeting: Meeting, monitor: AudioMonitor, jobs: MeetingJobs, prompts: LibraryPrompts, tab: PageTab = .notes,
         go: @escaping (Place) -> Void) {
        self.meeting = meeting
        self.monitor = monitor
        self.jobs = jobs
        self.prompts = prompts
        self.go = go
        _tab = State(initialValue: tab)
        _yours = State(initialValue: meeting.yourLines)
    }

    var body: some View {
        ScrollViewReader { proxy in
            Page(part: tab) {
                VStack(alignment: .leading, spacing: 24) {
                    MeetingHeader(meeting: meeting, jobs: jobs, tagging: $tagging)
                    switch tab {
                    case .notes:
                        NotesHalf(meeting: meeting, jobs: jobs, yours: $yours, cursor: cursor,
                                  addingStep: $addingStep, show: show)
                    case .transcript:
                        TranscriptHalf(meeting: meeting, jobs: jobs, yours: $yours, naming: $naming,
                                       highlighted: highlighted, addNote: addNote)
                    }
                }
            } bar: {
                BarStack {
                    ElsewhereBar(monitor: monitor) { go(.live) }
                    JobNotices(id: meeting.id, jobs: jobs, said: said)
                    AskBar(context: context, prompt: "Ask about this meeting", actions: actions,
                           addToNotes: { answer in store.update(meeting.id) { $0.addSealsWords(answer) } },
                           draft: AskStore.shared.draft(for: meeting.id)) {
                        Color.clear.frame(width: 14, height: 1)
                    }
                }
            }
            .task(id: jump) {
                guard let jump else { return }
                // The other half has to be on the page before it can scroll.
                try? await Task.sleep(nanoseconds: 60_000_000)
                proxy.scrollTo(jump.line, anchor: .center)
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.4)) { highlighted = [] }
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) { BackButton { go(.home) } }
            ToolbarItem(placement: .principal) { PageSwitch(tabs: PageTab.titles, selection: $tab) }
            ToolbarItemGroup(placement: .primaryAction) {
                ShareMenu(hasTranscript: !meeting.lines.isEmpty, perform: perform)
                MoreMenu(meeting: meeting, folders: HomeList.folders(store.meetings), prompts: prompts,
                         writing: jobs.isWriting(meeting.id) || meeting.unwritten == true, perform: perform)
            }
        }
        .sheet(isPresented: $editingTemplates) { TemplateEditorSheet() }
        .sheet(isPresented: $reporting) { ReportProblemView(meeting: meeting).environmentObject(store) }
        .onAppear { jobs.attend(to: meeting.id, after: monitor.lastWords(of: meeting.id)) }
        .onDisappear {
            saveYours()
            jobs.leave(meeting.id)
        }
        .onChange(of: yours) { _, _ in saveYoursSoon() }
        // A step taken off the list takes the line it came from with it.
        .onChange(of: meeting.noteBlocks) { _, saved in
            if savingYours == nil, (saved ?? []) != yours { yours = saved ?? [] }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in saveYours() }
        .task(id: said) {
            guard said != nil else { return }
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled { said = nil }
        }
    }

    // MARK: Your lines

    private func saveYoursSoon() {
        savingYours?.cancel()
        savingYours = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            if !Task.isCancelled { saveYours() }
        }
    }

    private func saveYours() {
        guard savingYours != nil else { return }
        savingYours?.cancel()
        savingYours = nil
        let lines = yours.filter { !NoteMark.parse($0.text).words.isEmpty || NoteMark.parse($0.text).isStar }
        store.update(meeting.id) { $0.setYourLines(lines) }
    }

    /// Starts a line of yours at a moment of the meeting.
    private func addNote(at moment: Date) {
        let line = NoteBlock(text: "", at: moment)
        let place = yours.firstIndex { $0.at > moment } ?? yours.endIndex
        yours.insert(line, at: place)
        tab = .notes
        cursor.go(to: line.id)
    }

    /// Goes to what was being said at a moment.
    private func show(_ moment: Date) {
        let moments = TranscriptMoments(items: TranscriptItem.saved(meeting) { store.frameURL(for: meeting.id, fileName: $0.fileName) },
                                        start: meeting.date, duration: meeting.duration)
        guard let index = moments.index(at: moment) else { return }
        tab = .transcript
        highlighted = moments.around(index)
        jump = Jump(line: moments.items[index].id, pulse: (jump?.pulse ?? 0) + 1)
    }

    // MARK: What can be done

    private func perform(_ action: PageAction) {
        let id = meeting.id
        switch action {
        case .write(let template):
            tab = .notes
            jobs.write(id, as: template)
        case .rewrite(let way):
            tab = .notes
            jobs.rewrite(id, way.instruction)
        case .undoRewrite: jobs.undoRewrite(id)
        case .editTemplates:
            allowed(.customTemplates) { editingTemplates = true }
        case .followUp: jobs.draftFollowUp(id)
        case .findSteps:
            tab = .notes
            allowed(.actionTracking) { jobs.findSteps(id) }
        case .addNote: addNote(at: yours.last?.at ?? meeting.lines.first?.at ?? meeting.date)
        case .addStep:
            tab = .notes
            allowed(.actionTracking) {
                addingStep = true
                cursor.go(to: AddStep.id)
            }
        case .tags: tagging = true
        case .nameSpeakers:
            tab = .transcript
            naming = true
        case .improveTranscript:
            tab = .transcript
            jobs.improveTranscript(id)
        case .showTranscript: tab = tab == .notes ? .transcript : .notes
        case .copyNotes:
            MeetingExporter.copyNotes(meeting)
            said = "Notes copied"
        case .copyTranscript:
            copyToPasteboard(meeting.transcriptText)
            said = "Transcript copied"
        case .save(let format): save(format)
        case .report: reporting = true
        case .delete: prompts.deleting = meeting
        }
    }

    private func save(_ format: SaveFormat) {
        switch format {
        case .pdf: MeetingExporter.exportPDF(meeting)
        case .markdown: MeetingExporter.exportMarkdown(meeting)
        case .word: allowed(.advancedExport) { AdvancedExporter.exportDocx(meeting) }
        case .srt: allowed(.advancedExport) { AdvancedExporter.exportSRT(meeting) }
        case .vtt: allowed(.advancedExport) { AdvancedExporter.exportVTT(meeting) }
        }
    }

    private func allowed(_ feature: ProFeature, _ run: () -> Void) {
        if entitlements.allows(feature) { run() } else { entitlements.requestUpgrade(for: feature) }
    }

    /// The same things under "/", for hands that are already on the keyboard.
    private var actions: [AskBarAction] {
        let spoken = !meeting.lines.isEmpty, complete = meeting.unwritten != true
        let idle = !jobs.isWriting(meeting.id) && complete
        func action(_ id: String, _ title: String, _ symbol: String, _ group: AskBarAction.Group, enabled: Bool = true,
                    showsKeyword: Bool = true, hint: String? = nil, shortcut: KeyboardShortcut? = nil,
                    _ what: PageAction) -> AskBarAction {
            AskBarAction(id: id, title: title, symbol: symbol, group: group, enabled: enabled, showsKeyword: showsKeyword,
                         hint: hint, shortcut: shortcut) { perform(what) }
        }
        var list = [
            action("rewrite", meeting.hasNotes ? "Write the notes again" : "Write the notes", "arrow.triangle.2.circlepath",
                   .notes, enabled: spoken && idle, .write(template: NotesTemplate.byID(meeting.templateID).id)),
            AskBarAction(id: "as", title: "Write them as…", symbol: "doc.text", group: .notes, enabled: spoken && idle,
                         refine: "/as "),
        ]
        let templates = NotesTemplate.all + (entitlements.allows(.customTemplates) ? custom.templates : [])
        list += templates.map { template in
            action("as-\(template.id)", "Write as \(template.name)", "doc.text", .notes, enabled: spoken && idle,
                   showsKeyword: false, .write(template: template.id))
        }
        list += Reshape.allCases.map { way in
            action(way.id, way.title, way.symbol, .notes, enabled: meeting.hasNotes && spoken && idle, .rewrite(way))
        }
        list += [
            action("templates", "Edit templates…", "slider.horizontal.3", .notes, .editTemplates),
            action("note", "Add a note", "square.and.pencil", .meeting, .addNote),
            action("step", "Add a next step", "plus.circle", .meeting, .addStep),
            action("steps", "Find the next steps", "checklist", .meeting, enabled: spoken, .findSteps),
            action("followup", "Draft a follow-up", "envelope", .meeting, enabled: spoken, .followUp),
            action("transcript", tab == .notes ? "Show the transcript" : "Show the notes", "text.quote", .transcript,
                   hint: "⇧⌘T", shortcut: KeyboardShortcut("t", modifiers: [.command, .shift]), .showTranscript),
            action("names", "Name the speakers…", "person.2", .transcript, enabled: spoken, .nameSpeakers),
            action("improve", "Improve the transcript", "wand.and.stars", .transcript,
                   enabled: complete && store.hasAudio(for: meeting.id), .improveTranscript),
            action("copy", "Copy notes", "doc.on.doc", .share, .copyNotes),
            action("pdf", "Save as PDF…", "doc.richtext", .share, .save(.pdf)),
            action("word", "Save as Word…", "doc", .share, .save(.word)),
            action("markdown", "Save as Markdown…", "number", .share, .save(.markdown)),
        ]
        return list
    }

    private var context: AskContext {
        let meeting = meeting, userName = settings.userName
        // Late words, or a recording that is still being listened to.
        let comesLater = meeting.unwritten == true || jobs.isRunning(.transcript, for: meeting.id)
        return AskContext(meetingID: meeting.id,
                          languageHint: TranscriptLanguage(rawValue: meeting.language)?.notesHint ?? "the same language as the transcript",
                          backend: settings.notesBackend, lines: { meeting.askLines },
                          transcriptText: { meeting.aiTranscript(userName: userName) },
                          participants: { meeting.aiParticipants(userName: userName) },
                          withoutLines: {
                              comesLater ? "This meeting's text isn't written down yet. Ask again in a few minutes."
                                  : "There is no transcript here to answer from."
                          })
    }
}

// MARK: - The top

private struct MeetingHeader: View {
    let meeting: Meeting
    @ObservedObject var jobs: MeetingJobs
    @Binding var tagging: Bool

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TitleField(title: meeting.isUnnamed ? "" : meeting.title) { title in
                store.update(meeting.id) { $0.title = title.isEmpty ? Meeting.defaultTitle : title }
            }
            MetaLine(text: HomeList.meta(meeting, userName: settings.userName, now: Date()))
            if tagging {
                TagLine(tags: meeting.tags ?? [], known: HomeList.tagsByUse(store.meetings)) { tags in
                    store.update(meeting.id) { $0.tags = tags.isEmpty ? nil : tags }
                } done: {
                    tagging = false
                }
                .padding(.top, 8)
            }
            // Who the far side was, if the transcript gave it away. A
            // question with two answers, asked once.
            if let who = jobs.heardNames[meeting.id], !who.isEmpty, meeting.speakerNames == nil {
                HStack(spacing: 14) {
                    Text("Was this with \(HomeList.spoken(who))?")
                        .font(Theme.body)
                        .foregroundStyle(.secondary)
                    Button("Yes") { jobs.useNames(meeting.id) }.buttonStyle(.word)
                    Button("No") { jobs.declineNames(meeting.id) }.buttonStyle(.quietWord)
                }
                .padding(.top, 2)
            }
        }
    }
}

/// The meeting's tags, while you are changing them: what it has, a field for
/// another, and the ones used most to pick from.
private struct TagLine: View {
    let tags: [String]
    let known: [String]
    let save: ([String]) -> Void
    let done: () -> Void
    @State private var typed = ""
    @FocusState private var typing: Bool

    var body: some View {
        Wrapping(spacing: 8) {
            ForEach(tags, id: \.self) { tag in
                TagChip(text: tag) { save(tags.filter { $0 != tag }) }
            }
            TextField("Tag", text: $typed, prompt: Text("Add a tag").foregroundStyle(.secondary))
                .textFieldStyle(.plain)
                .font(Theme.body)
                .focused($typing)
                .frame(width: 110)
                .onSubmit { typed.trimmingCharacters(in: .whitespaces).isEmpty ? done() : add(typed) }
                .onExitCommand(perform: done)
            ForEach(offered, id: \.self) { tag in
                Button(tag) { add(tag) }.buttonStyle(.quietWord)
            }
            Button("Done") {
                if !typed.trimmingCharacters(in: .whitespaces).isEmpty { add(typed) }
                done()
            }
            .buttonStyle(.word)
        }
        .onAppear { typing = true }
    }

    private var offered: [String] {
        let start = typed.trimmingCharacters(in: .whitespaces)
        return Array(known.filter { tag in
            !tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                && (start.isEmpty || tag.localizedCaseInsensitiveContains(start))
        }.prefix(5))
    }

    private func add(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        typed = ""
        guard !text.isEmpty, !tags.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) else { return }
        // "Pricing" and "pricing" are the same tag, spelled as it was first.
        save(tags + [known.first { $0.caseInsensitiveCompare(text) == .orderedSame } ?? text])
        typing = true
    }
}

/// Things side by side, going on to the next line when there is no more room.
struct Wrapping: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(in: proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(in: bounds.width, subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(in width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width { rows.append(Row()) }
            var row = rows.removeLast()
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
            rows.append(row)
        }
        return rows
    }
}

// MARK: - Notes

private struct NotesHalf: View {
    let meeting: Meeting
    @ObservedObject var jobs: MeetingJobs
    @Binding var yours: [NoteBlock]
    let cursor: LineCursor
    @Binding var addingStep: Bool
    let show: (Date) -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var entitlements: EntitlementService
    /// The step being typed under the others.
    @State private var newStep = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if yours.contains(where: Self.isShown) {
                YourLines(blocks: $yours, cursor: cursor, shows: Self.isShown,
                          becameStep: { words in
                              newStep = words
                              addingStep = true
                              cursor.go(to: AddStep.id)
                          },
                          jump: meeting.lines.isEmpty ? nil : show)
            }
            WriteUp(meeting: meeting, jobs: jobs)
            if entitlements.allows(.actionTracking), addingStep || jobs.isRunning(.steps, for: meeting.id)
                || !HomeList.steps(of: meeting, userName: settings.userName).isEmpty {
                NextSteps(meeting: meeting, jobs: jobs, cursor: cursor, new: $newStep)
            }
        }
    }

    /// What you marked as a task is under Next steps, and what Seal starred on
    /// its own is in the transcript until you keep it.
    private static func isShown(_ block: NoteBlock) -> Bool {
        switch NoteMark.parse(block.text) {
        case .task, .flagged: false
        default: true
        }
    }
}

/// What Seal wrote: appearing as it is written, and yours to change once it
/// is there.
private struct WriteUp: View {
    let meeting: Meeting
    @ObservedObject var jobs: MeetingJobs
    @EnvironmentObject private var store: MeetingStore

    var body: some View {
        let id = meeting.id, writing = jobs.isRunning(.notes, for: id)
        let shown = writing ? jobs.writing[id] ?? "" : meeting.notes
        VStack(alignment: .leading, spacing: 18) {
            if !shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                NotesText(notes: shown, generated: writing ? nil : meeting.generatedNotes,
                          fallback: meeting.lines.isEmpty ? .human : .ai,
                          save: jobs.isWriting(id) ? nil : { text in store.update(id) { $0.setNotes(text) } })
            }
            if writing {
                WritingLine()
            } else if let problem = jobs.problem(.notes, for: id) {
                ProblemLine(text: problem) { jobs.write(id) }
            } else if meeting.lines.isEmpty, meeting.importedFrom != nil {
                HearingLine(meeting: meeting, jobs: jobs)
            } else if !meeting.hasNotes, !meeting.lines.isEmpty, meeting.unwritten != true {
                Button("Write the notes") { jobs.write(id) }
                    .buttonStyle(.word)
            }
        }
    }
}

/// Said on both halves of an imported recording until it has a transcript.
private struct HearingLine: View {
    let meeting: Meeting
    @ObservedObject var jobs: MeetingJobs
    @EnvironmentObject private var store: MeetingStore

    var body: some View {
        if jobs.isRunning(.transcript, for: meeting.id) {
            ProgressLine(text: "Listening to the recording. A long one takes a few minutes.")
        } else {
            ProblemLine(text: jobs.problem(.transcript, for: meeting.id) ?? "This recording has no transcript yet.",
                        again: store.hasAudio(for: meeting.id) ? { jobs.hear(meeting.id) } : nil)
        }
    }
}

/// Said where the notes are about to appear. The first time, the model that
/// writes them has to arrive before it can.
private struct WritingLine: View {
    @ObservedObject private var model = EmbeddedModelStatus.shared
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        if !settings.usingCloudNotes, case .downloading(let part) = model.phase {
            ProgressLine(text: "Getting the notes writer, \(Int(part * 100))%. This happens once.")
        } else {
            // The seal with its notepad, in place of a spinner.
            HStack(spacing: 10) {
                LiveSeal(mood: .write, size: 64)
                Text("Writing your notes")
                    .font(Theme.docBody)
                    .foregroundStyle(Theme.inkAI)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Next steps

private struct NextSteps: View {
    let meeting: Meeting
    @ObservedObject var jobs: MeetingJobs
    let cursor: LineCursor
    @Binding var new: String

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings
    /// Ticked on this visit: struck through, but still in their place.
    @State private var ticked: Set<UUID> = []
    @State private var showsDone = false
    @State private var hovering = false

    var body: some View {
        let steps = HomeList.steps(of: meeting, userName: settings.userName)
        let shown = steps.filter { !$0.done || showsDone || ticked.contains($0.id) }
        let folded = steps.filter { $0.done && !ticked.contains($0.id) }.count
        let lines = shown.map(\.id) + [AddStep.id]
        VStack(alignment: .leading, spacing: 0) {
            Text("Next steps")
                .font(Theme.docHeading)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 9 - LineText.air)
            ForEach(shown) { step in
                StepLine(step: step, cursor: cursor, tick: { toggle(step) }, change: { change(step.id, to: $0) },
                         next: { cursor.go(to: AddStep.id) }, move: { move(from: step.id, by: $0, to: $1, in: lines) },
                         remove: { store.update(meeting.id) { $0.removeStep(step.id) } })
            }
            if jobs.isRunning(.steps, for: meeting.id) {
                ProgressLine(text: "Looking for next steps").padding(.vertical, LineText.air)
            } else {
                AddStep(words: $new, cursor: cursor, hovering: hovering, move: { move(from: AddStep.id, by: $0, to: $1, in: lines) }) { text in
                    store.update(meeting.id) { $0.actionItems = ($0.actionItems ?? []) + [ActionItem(text: text)] }
                }
            }
            if folded > 0 {
                Button(showsDone ? "Hide what's done" : "Show \(folded) done") { showsDone.toggle() }
                    .buttonStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(.secondary)
                    .padding(.top, 9 - LineText.air)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func move(from id: UUID, by step: Int, to place: LineCursor.Place, in lines: [UUID]) -> Bool {
        guard let here = lines.firstIndex(of: id), lines.indices.contains(here + step) else { return false }
        cursor.go(to: lines[here + step], place)
        return true
    }

    private func toggle(_ step: HomeList.Step) {
        withAnimation(.easeOut(duration: 0.15)) {
            if step.done { ticked.remove(step.id) } else { ticked.insert(step.id) }
            store.setStep(step.id, done: !step.done, in: meeting.id)
        }
    }

    private func change(_ id: UUID, to text: String) {
        store.update(meeting.id) { meeting in
            guard let index = meeting.actionItems?.firstIndex(where: { $0.id == id }) else { return }
            meeting.actionItems?[index].text = text
        }
    }
}

/// One step, typed right where it is read. Somebody else's begins with their
/// name: take the name off and it is yours, put one on and it is theirs.
private struct StepLine: View {
    let step: HomeList.Step
    let cursor: LineCursor
    let tick: () -> Void
    let change: (String) -> Void
    let next: () -> Void
    let move: (Int, LineCursor.Place) -> Bool
    let remove: () -> Void
    /// The step as it is being typed.
    @State private var typed: String?

    private var saved: String { step.owner.map { "\($0): \(step.text)" } ?? step.text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if step.owner == nil {
                TickButton(done: step.done, toggle: tick)
            } else {
                BulletDot()
            }
            LineText(id: step.id, words: typed ?? saved, cursor: cursor, label: "Next step",
                     look: .init(ink: step.done ? .quiet : step.owner == nil ? .yours : .seals, struck: step.done),
                     actions: actions,
                     keys: LineKeys(typed: { typed = $0; return $0 },
                                    enter: { _, _ in
                                        if finish() { next() }
                                        return nil
                                    },
                                    join: join, move: move, cancel: { typed = nil }, left: { finish() }))
                .onBaseline()
        }
        .contextMenu {
            ForEach(actions) { action in
                Button(action.title, role: action.destroys ? .destructive : nil, action: action.run)
            }
        }
        .onLeaving { finish() }
    }

    private var actions: [LineAction] {
        let mine = step.owner.map { _ in
            LineAction(title: "This one is mine") { change(step.text.prefix(1).uppercased() + step.text.dropFirst()) }
        }
        return [mine, LineAction(title: "Delete this step", destroys: true, run: remove)].compactMap { $0 }
    }

    /// False once the step is gone: emptied, it goes away.
    @discardableResult
    private func finish() -> Bool {
        guard let typed else { return true }
        self.typed = nil
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            remove()
            return false
        }
        if text != saved { change(text) }
        return true
    }

    /// Delete in a step that is empty already takes it away.
    private func join() -> Bool {
        guard typed?.isEmpty == true else { return false }
        if !move(-1, .end) { cursor.leave() }
        finish()
        return true
    }
}

/// The empty circle after the last step, there when the pointer is.
private struct AddStep: View {
    static let id = UUID()

    @Binding var words: String
    let cursor: LineCursor
    let hovering: Bool
    let move: (Int, LineCursor.Place) -> Bool
    let add: (String) -> Void
    @State private var typing = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: "circle.dashed")
                .font(.system(size: 15))
                .foregroundStyle(.tertiary)
                .frame(width: BulletDot.width, alignment: .leading)
                .accessibilityHidden(true)
            LineText(id: Self.id, words: words, cursor: cursor, label: "Add a step", prompt: "Add a step",
                     keys: LineKeys(typed: { typed in
                                        // It has its circle: a "[]" or a "-" typed in front adds nothing.
                                        words = NoteMark.typed(typed, on: "[ ] ").shown
                                        return words
                                    },
                                    enter: { _, _ in
                                        if words.isEmpty { cursor.leave() } else { enter() }
                                        return ""
                                    },
                                    paste: { before, lines, after in
                                        let steps = lines.map { NoteMark.parse(NoteMark.pasted($0)).words }
                                        add(before + steps[0])
                                        steps.dropFirst().dropLast().forEach(add)
                                        words = steps[steps.count - 1] + after
                                        return words
                                    },
                                    join: { words.isEmpty && move(-1, .end) },
                                    move: move, began: { typing = true },
                                    left: {
                                        typing = false
                                        enter()
                                    }))
                .onBaseline()
        }
        .opacity(hovering || typing || !words.isEmpty ? 1 : 0)
        .onLeaving(perform: enter)
    }

    private func enter() {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        words = ""
        if !text.isEmpty { add(text) }
    }
}

// MARK: - Transcript

private struct TranscriptHalf: View {
    let meeting: Meeting
    @ObservedObject var jobs: MeetingJobs
    @Binding var yours: [NoteBlock]
    @Binding var naming: Bool
    let highlighted: Set<UUID>
    let addNote: (Date) -> Void

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let items = TranscriptItem.saved(meeting) { store.frameURL(for: meeting.id, fileName: $0.fileName) }
        let moments = TranscriptMoments(items: items, start: meeting.date, duration: meeting.duration)
        VStack(alignment: .leading, spacing: 24) {
            if naming { NamesPanel(meeting: meeting, jobs: jobs) { naming = false } }
            if items.isEmpty, meeting.importedFrom != nil {
                HearingLine(meeting: meeting, jobs: jobs)
            } else if items.isEmpty {
                Text(meeting.unwritten == true ? "What was said will appear here."
                     : store.hasAudio(for: meeting.id) ? "Seal couldn't make out any words in this one."
                     : "Nothing was recorded for this one.")
                    .font(Theme.docBody)
                    .foregroundStyle(.secondary)
            } else {
                TranscriptColumn(moments: moments, highlighted: highlighted, stars: moments.stars(yours),
                                 toggleStar: { yours.toggleStar($0) }, addNote: addNote,
                                 name: { item, name in store.update(meeting.id) { $0.name(item.voice ?? (item.isYou ? "You" : "Others"), name) } },
                                 guests: HomeList.tidy(meeting.calendarAttendees ?? [], without: settings.userName))
            }
        }
    }
}

/// Every voice in the meeting with a field for its name, and something it
/// said to know it by.
private struct NamesPanel: View {
    let meeting: Meeting
    @ObservedObject var jobs: MeetingJobs
    let done: () -> Void

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings
    /// What stands in each voice's field.
    @State private var typed: [String: String] = [:]
    /// The voice whose name is being typed.
    @FocusState private var typing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Who was there?")
                .font(Theme.docHeading)
            ForEach(voices, id: \.self) { voice in
                NameRow(name: Binding(get: { typed[voice] ?? "" }, set: { typed[voice] = $0 }),
                        label: label(voice), sample: sample(voice)) { goOn(from: voice) }
                    .focused($typing, equals: voice)
            }
            if !invited.isEmpty {
                Wrapping(spacing: 12) {
                    Text("Invited")
                        .font(Theme.body)
                        .foregroundStyle(.secondary)
                    ForEach(invited, id: \.self) { guest in
                        Button(guest) { pick(guest) }.buttonStyle(.word)
                    }
                }
            }
            HStack(spacing: 18) {
                Button("Done", action: done).buttonStyle(.word)
                if meeting.identifiedVoices.isEmpty, jobs.canTellVoicesApart(meeting) {
                    Button("Tell the voices apart") { jobs.tellVoicesApart(meeting.id) }.buttonStyle(.quietWord)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.border, lineWidth: 1))
        .padding(.horizontal, -18)
        .onAppear {
            typed = names
            typing = voices.first { typedName($0).isEmpty } ?? voices.first
        }
        .onChange(of: names) { _, now in typed.merge(now) { _, new in new } }
        .onChange(of: typing) { before, _ in if let before { save(before) } }
        .onDisappear { voices.forEach(save) }
    }

    private var names: [String: String] { meeting.speakerNames ?? [:] }

    private var voices: [String] {
        if !meeting.identifiedVoices.isEmpty { return meeting.identifiedVoices }
        return meeting.lines.contains { $0.speaker == "Others" } ? ["Others"] : []
    }

    /// Who the calendar says was coming, and no voice has been given to yet.
    private var invited: [String] {
        let given = names.values.joined(separator: ", ")
        return Array(HomeList.tidy(meeting.calendarAttendees ?? [], without: settings.userName)
            .filter { !given.localizedCaseInsensitiveContains($0) }.prefix(8))
    }

    private func typedName(_ voice: String) -> String {
        (typed[voice] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save(_ voice: String) {
        let name = typedName(voice)
        guard name != names[voice] ?? "" else { return }
        store.update(meeting.id) { $0.name(voice, name) }
    }

    /// Somebody from the invitation, for the voice being named. Several
    /// people can share the one voice of a call's other side.
    private func pick(_ guest: String) {
        guard let voice = typing ?? voices.first(where: { typedName($0).isEmpty }) ?? voices.first else { return }
        let so = names[voice] ?? ""
        typed[voice] = voice == "Others" && !so.isEmpty ? "\(so), \(guest)" : guest
        save(voice)
        if let next = after(voice) { typing = next }
    }

    /// Return goes on to the next voice, and from the last one it is done.
    private func goOn(from voice: String) {
        save(voice)
        if let next = after(voice) { typing = next } else { done() }
    }

    private func after(_ voice: String) -> String? {
        voices.drop { $0 != voice }.dropFirst().first
    }

    private func label(_ voice: String) -> String {
        guard voice != "Others", let number = Int(voice.dropFirst()) else { return voice }
        return "Speaker \(number)"
    }

    /// The longest thing they said near the start, which gives a voice away
    /// better than its first "hi".
    private func sample(_ voice: String) -> String {
        meeting.lines.filter { voice == "Others" ? $0.speaker == "Others" : $0.voice == voice }
            .prefix(6).max { $0.text.count < $1.text.count }?.text ?? ""
    }
}

private struct NameRow: View {
    @Binding var name: String
    let label: String
    let sample: String
    let next: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            TextField(label, text: $name, prompt: Text(label).foregroundStyle(.secondary))
                .textFieldStyle(.plain)
                .font(Theme.body)
                .onSubmit(next)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(width: 170)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border, lineWidth: 1))
            Text(sample)
                .font(Theme.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

// MARK: - On the bar

/// Still recording something else while you look at this meeting.
private struct ElsewhereBar: View {
    @ObservedObject var monitor: AudioMonitor
    let open: () -> Void

    var body: some View {
        if monitor.isRunning { LiveElsewhereBar(monitor: monitor, open: open) }
    }
}

/// What the model is doing for this meeting, what it couldn't do, and what
/// can be taken back.
private struct JobNotices: View {
    let id: UUID
    @ObservedObject var jobs: MeetingJobs
    let said: String?
    @EnvironmentObject private var store: MeetingStore

    var body: some View {
        Group {
            if let draft = jobs.followUps[id] {
                FollowUpCard(text: draft) { jobs.closeFollowUp(id) }
            }
            if let busy {
                BarNotice(text: busy, kind: .busy)
            } else if let (job, problem) = problem {
                BarNotice(text: problem, kind: .problem,
                          action: job == .words ? ("Try again", { jobs.attend(to: id) }) : nil) { jobs.forget(job, for: id) }
            } else if let said {
                BarNotice(text: said)
            } else if jobs.before[id] != nil {
                BarNotice(text: "Notes rewritten", action: ("Undo", { jobs.undoRewrite(id) })) { jobs.keepRewrite(id) }
            }
        }
        .transition(.opacity)
        .animation(.easeOut(duration: 0.2), value: busy)
        .animation(.easeOut(duration: 0.2), value: said)
    }

    private var busy: String? {
        if jobs.isRunning(.words, for: id) { return "Writing down what was said" }
        if jobs.isRunning(.rewrite, for: id) { return "Rewriting the notes" }
        if jobs.isRunning(.followUp, for: id) { return "Drafting a follow-up" }
        if store.identifyingSpeakers.contains(id) { return "Telling the voices apart" }
        if jobs.isRunning(.transcript, for: id), !pageSaysIt { return "Listening to the recording again" }
        return nil
    }

    /// An import that has no words yet: its page shows how the listening goes.
    private var pageSaysIt: Bool {
        store.meetings.contains { $0.id == id && $0.importedFrom != nil && $0.lines.isEmpty }
    }

    private var problem: (MeetingJobs.Job, String)? {
        for job in [MeetingJobs.Job.words, .rewrite, .followUp, .transcript, .speakers, .steps] {
            if job == .transcript, pageSaysIt { continue }
            if let text = jobs.problem(job, for: id) { return (job, text) }
        }
        return nil
    }
}

/// A follow-up to copy into an email. Nothing is sent from here.
private struct FollowUpCard: View {
    let text: String
    let close: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Follow-up")
                    .font(Theme.docBodyMedium)
                Spacer(minLength: 16)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close")
                .accessibilityLabel("Close the follow-up")
            }
            AtMost(height: 320) {
                ViewThatFits(in: .vertical) {
                    words
                    ScrollView { words }
                }
            }
            Button(copied ? "Copied" : "Copy") {
                // An email shows asterisks as asterisks.
                copyToPasteboard(NotesLine.printed(text))
                copied = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    copied = false
                }
            }
            .buttonStyle(.word)
            .padding(.top, 2)
        }
        .padding(.leading, 21)
        .padding(.trailing, 14)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .frame(maxWidth: Theme.barWidth, alignment: .leading)
        .floatingGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), frosted: true)
    }

    private var words: some View {
        SealText(text: text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 7)
    }
}

// MARK: - Changing a meeting

extension Meeting {
    /// Nobody and nothing has named it yet.
    var isUnnamed: Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || title == Meeting.defaultTitle
    }

    /// Your own lines, also from before they had moments of their own.
    var yourLines: [NoteBlock] {
        if let noteBlocks { return noteBlocks }
        return (userNotes ?? "").components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { NoteBlock(text: $0, at: lines.first?.at ?? date) }
    }

    /// The notes after you changed them. The model's version is kept the first
    /// time, so its lines and yours can be told apart from then on.
    mutating func setNotes(_ text: String) {
        if generatedNotes == nil, !lines.isEmpty { generatedNotes = notes }
        notes = text
    }

    /// An answer put into the notes. The words are still Seal's.
    mutating func addSealsWords(_ text: String) {
        let written = generatedNotes ?? (lines.isEmpty ? "" : notes)
        let gap = hasNotes ? "\n\n" : ""
        notes = notes.trimmingCharacters(in: .newlines) + gap + text
        generatedNotes = written + "\n" + text
    }

    /// Puts a name to a voice, or takes it off again.
    mutating func name(_ voice: String, _ name: String) {
        var names = speakerNames ?? [:]
        names[voice] = name.isEmpty ? nil : name
        speakerNames = names
    }
}
