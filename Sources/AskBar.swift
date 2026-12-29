import SwiftUI
import AppKit

// MARK: - What the bar can do

/// One thing the bar can do instead of answering a question: rewrite the
/// notes, find the next steps, save a PDF. Each is reached by typing "/" and
/// a word of it. Everything here is also in one of the page's two menus; the
/// "/" is for hands that are already on the keyboard. The page that owns the
/// bar supplies them, already gated.
struct AskBarAction: Identifiable {
    enum Group: Int, CaseIterable {
        case session, question, notes, meeting, transcript, share

        var title: String {
            switch self {
            case .session: return "This recording"
            case .question: return "With your question"
            case .notes: return "Notes"
            case .meeting: return "Meeting"
            case .transcript: return "Transcript"
            case .share: return "Share"
            }
        }
    }

    /// Unique, and the word typed after "/" to run it ("shorter").
    let id: String
    let title: String
    let symbol: String
    let group: Group
    var enabled = true
    /// Whether the row shows its "/word". Off for families reached through
    /// another word ("Rewrite as Sales call" lives under /as).
    var showsKeyword = true
    /// The shortcut that also runs it, shown at the row's end.
    var hint: String? = nil
    /// Registered while the bar is on screen — only for actions no menu
    /// command owns already.
    var shortcut: KeyboardShortcut? = nil
    /// Instead of running: put this in the box, so the list narrows to a
    /// family ("Rewrite as…" opens the templates).
    var refine: String? = nil
    var perform: () -> Void = {}
}

/// How "/query" picks actions: a prefix of the command word first, then a
/// word of the title, then anywhere in it. Ties keep the page's own order.
/// Pure, so it is tested on its own.
enum AskBarMatch {
    static func rank(id: String, title: String, query: String) -> Int? {
        let q = normalized(query)
        if q.isEmpty { return 0 }
        let key = normalized(id)
        let name = title.lowercased()
        if key.hasPrefix(q) { return 0 }
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { $0.hasPrefix(q) }) { return 1 }
        if name.contains(q) || key.contains(q) { return 2 }
        return nil
    }

    static func filter(_ actions: [AskBarAction], query: String) -> [AskBarAction] {
        actions.enumerated()
            .compactMap { offset, action in
                rank(id: action.id, title: action.title, query: query).map { (action, $0, offset) }
            }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
            .map(\.0)
    }

    /// "as-sales" and "as sales" are the same command to whoever types it.
    private static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Asking

/// A question about one meeting: the thread grows in `AskStore` and the
/// answer streams into it.
enum AskSession {
    @MainActor
    static func ask(_ question: String, attachments: [AskAttachment] = [], context: AskContext) {
        let store = AskStore.shared
        let id = context.meetingID
        guard !store.busy.contains(id), !context.lines().isEmpty else { return }
        store.threads[id, default: []].append(AskMessage(role: .user, text: question, attachments: attachments))
        store.threads[id, default: []].append(AskMessage(role: .assistant, text: "", streaming: true))
        store.busy.insert(id)
        let lines = context.lines()
        let text = context.transcriptText()
        let participants = context.participants()
        let documents = AskAttachmentReader.documents(from: attachments)
        let hint = context.languageHint
        let backend = context.backend
        let generator = NotesGenerator()
        Task {
            do {
                let stream = try await generator.ask(question: question, meetingID: id, lines: lines,
                                                     transcriptText: text, participants: participants,
                                                     languageHint: hint, backend: backend, documents: documents)
                for try await chunk in stream {
                    await MainActor.run { append(chunk, to: id, in: store) }
                }
                await MainActor.run { finish(id, in: store, error: nil) }
                if case .localEmbedded = backend {
                    await MLXEngine.shared.touch()   // idle counts from the answer's end
                }
            } catch {
                await MainActor.run { finish(id, in: store, error: error.localizedDescription) }
                if case .localEmbedded = backend {
                    await MLXEngine.shared.dropConversation(for: id)
                }
            }
        }
    }

    @MainActor
    private static func append(_ chunk: String, to id: UUID, in store: AskStore) {
        guard var thread = store.threads[id], let last = thread.indices.last,
              thread[last].role == .assistant else { return }
        thread[last].text += chunk
        store.threads[id] = thread
    }

    @MainActor
    private static func finish(_ id: UUID, in store: AskStore, error: String?) {
        store.busy.remove(id)
        guard var thread = store.threads[id], let last = thread.indices.last,
              thread[last].role == .assistant else { return }
        thread[last].streaming = false
        if let error {
            thread[last].text = thread[last].text.isEmpty ? error : thread[last].text + "\n\n" + error
        } else if thread[last].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            thread[last].text = "No answer came back. Try asking again."
        }
        store.threads[id] = thread
    }
}

// MARK: - The bar

/// The bar under a meeting: one box to ask in, with whatever the page puts at
/// its ends. While recording that is the clock and Stop; on a saved meeting
/// it is the button that sends the question. The answer comes up right above
/// it. A "/" lists what else the meeting can do, and a file dropped or
/// pasted goes along with the question.
struct AskBar<Leading: View, Trailing: View>: View {
    let context: AskContext
    let prompt: String
    let actions: [AskBarAction]
    /// Puts an answer into the meeting's notes.
    let addToNotes: (String) -> Void
    /// The question being written. It belongs to the meeting, so it is still
    /// there when the recording becomes the saved page.
    @ObservedObject var draft: AskDraft
    /// What stands at the bar's end instead of the button that sends.
    var hasTrailing = true
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    @EnvironmentObject private var entitlements: EntitlementService
    @ObservedObject private var store = AskStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var input: String {
        get { draft.text }
        nonmutating set { draft.text = newValue }
    }
    private var attachments: [AskAttachment] {
        get { draft.attachments }
        nonmutating set { draft.attachments = newValue }
    }
    @State private var note: String?
    @State private var height: CGFloat = 18
    @State private var focused = false
    @State private var dropTargeted = false
    /// Escape, or a click elsewhere, put the list away; it stays away until
    /// the text changes.
    @State private var dismissed = false
    /// The row the arrows or the pointer chose, as an index into `rows`.
    @State private var chosen: Int?
    @State private var focusPulse = 0
    /// Where the bar and its list are, in the window, for telling a click
    /// outside them from one inside.
    @State private var area: CGRect = .zero
    @State private var clickMonitor: Any?

    private static var inset: CGFloat { 7 }
    private static var control: CGFloat { Theme.barHeight - 2 * inset }
    private static var radius: CGFloat { Theme.barHeight / 2 }

    private var thread: [AskMessage] { store.threads[context.meetingID] ?? [] }
    private var busy: Bool { store.busy.contains(context.meetingID) }

    var body: some View {
        VStack(spacing: 10) {
            if listVisible {
                list
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            } else if store.showing.contains(context.meetingID), !thread.isEmpty {
                AnswerCard(thread: thread, addToNotes: addToNotes) { store.showing.remove(context.meetingID) }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
            if let note {
                BarNotice(text: note)
                    .transition(.opacity)
            }
            bar
        }
        .frame(maxWidth: Theme.barWidth)
        .animation(.easeOut(duration: 0.15), value: listVisible)
        .animation(.easeOut(duration: 0.15), value: store.showing)
        .animation(.easeOut(duration: 0.15), value: note)
        .background {
            GeometryReader { geo in
                Color.clear.onChange(of: geo.frame(in: .global), initial: true) { _, frame in area = frame }
            }
        }
        .onChange(of: focused) { _, engaged in
            engaged ? watchClicksOutside() : stopWatchingClicks()
        }
        .onDisappear { stopWatchingClicks() }
        .background { shortcutKeys }
        .onChange(of: input) { _, _ in
            dismissed = false
            chosen = nil
        }
        .onAppear { demoIfRequested() }
    }

    // MARK: Layout

    private var bar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty {
                VStack(spacing: 4) {
                    ForEach(attachments) { attachment in
                        AttachmentRow(attachment: attachment) {
                            attachments.removeAll { $0.id == attachment.id }
                        }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.top, 5)
            }
            HStack(alignment: .bottom, spacing: 0) {
                leading()
                    .frame(height: Self.control)
                GrowingTextView(text: $draft.text, height: $height, focused: $focused, dragTargeted: $dropTargeted,
                                placeholder: prompt, focusPulse: focusPulse, maxLines: 6,
                                onSend: submit, onFiles: attach,
                                onImage: { attach(image: $0, name: "Pasted image") },
                                onRecall: { thread.last(where: { $0.role == .user })?.text },
                                onMove: move, onCancel: cancel)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    // One line sits centred on the buttons; more grow upward.
                    .padding(.vertical, max(0, (Self.control - height) / 2))
                    .accessibilityLabel(prompt)
                if busy, !store.showing.contains(context.meetingID) {
                    // The answer's card is closed, so this is what says that
                    // one is on its way.
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: Self.control, height: Self.control)
                        .accessibilityLabel("Answering")
                } else if !hasTrailing || (!input.isEmpty && command == nil) {
                    SendButton(ready: canSend, quiet: hasTrailing, action: submit)
                        .padding(.leading, 10)
                }
                if hasTrailing {
                    trailing()
                        .frame(height: Self.control)
                        .padding(.leading, 10)
                }
            }
        }
        .padding(Self.inset)
        // A click anywhere on the bar that isn't a button puts the cursor in
        // the box, not just a click on the text itself.
        .contentShape(shape)
        .onTapGesture { focusPulse += 1 }
        .floatingGlass(in: shape)
        .overlay { shape.strokeBorder(dropTargeted ? Theme.accent : .clear, lineWidth: 1.5) }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { AskFiles.drop($0, onFiles: attach) }
        .animation(.easeOut(duration: 0.12), value: dropTargeted)
        .animation(.easeOut(duration: 0.12), value: height)
        .animation(.easeOut(duration: 0.12), value: input.isEmpty)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Self.radius, style: .circular) }

    /// ⌘J puts the cursor in the box from anywhere on the page; actions
    /// that carry a shortcut of their own answer to it while the bar shows.
    private var shortcutKeys: some View {
        ZStack {
            Button("Ask") { focusPulse += 1 }
                .keyboardShortcut("j", modifiers: .command)
            ForEach(actions.filter { $0.shortcut != nil }) { action in
                Button(action.title) { if action.enabled { action.perform() } }
                    .keyboardShortcut(action.shortcut!)
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: The list

    private struct ListSection: Identifiable {
        let title: String
        let rows: [AskBarAction]
        var id: String { title }
    }

    /// The words after a "/", when the box holds a command rather than a question.
    private var command: String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/") else { return nil }
        return String(text.dropFirst())
    }

    /// The page's own actions, and the two that belong to the box itself.
    private var everything: [AskBarAction] {
        actions + [
            AskBarAction(id: "file", title: "Add a file…", symbol: "doc", group: .question,
                         perform: { AskFiles.choose(attach) }),
            AskBarAction(id: "screen", title: "Add what's on the screen", symbol: "camera.viewfinder", group: .question,
                         perform: attachScreen),
        ]
    }

    private var sections: [ListSection] {
        guard let command else { return [] }
        let actions = everything
        if command.trimmingCharacters(in: .whitespaces).isEmpty {
            // A bare "/": everything, by kind. A family's members wait behind
            // the row that opens it ("Rewrite as…").
            return AskBarAction.Group.allCases.compactMap { group in
                let rows = actions.filter { $0.group == group && $0.showsKeyword }
                return rows.isEmpty ? nil : ListSection(title: group.title, rows: rows)
            }
        }
        // Inside an open family ("/as "), only its members: "Save as PDF"
        // matches the word too, and is not what anyone typing "/as" means.
        // The row that opened the family is noise by then as well.
        let typed = input.trimmingCharacters(in: .whitespaces).lowercased()
        var found = AskBarMatch.filter(actions, query: command)
        if let family = actions.compactMap({ $0.refine?.trimmingCharacters(in: .whitespaces).lowercased() })
            .first(where: { typed.hasPrefix($0) }) {
            let members = String(family.dropFirst()) + "-"
            found = found.filter { $0.id.lowercased().hasPrefix(members) }
        }
        return found.isEmpty ? [] : [ListSection(title: "Actions", rows: found)]
    }

    private var rows: [AskBarAction] { sections.flatMap(\.rows) }

    private var listVisible: Bool { !dismissed && !sections.isEmpty }

    /// What Return runs: the row chosen, or, once a word follows "/", the
    /// best match.
    private var highlighted: Int? {
        if let chosen, rows.indices.contains(chosen) { return chosen }
        if let command, !command.trimmingCharacters(in: .whitespaces).isEmpty, !rows.isEmpty { return 0 }
        return nil
    }

    private var list: some View {
        let all = rows
        let estimated = CGFloat(all.count) * 30 + CGFloat(sections.count) * 27 + 12
        return Group {
            if estimated > 360 {
                ScrollViewReader { proxy in
                    ScrollView { listContent }
                        .frame(height: 360)
                        .onChange(of: highlighted) { _, index in
                            guard let index, all.indices.contains(index) else { return }
                            proxy.scrollTo(all[index].id)
                        }
                }
            } else {
                listContent
            }
        }
        .floatingGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), frosted: true)
    }

    private var listContent: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(sections) { section in
                Text(section.title)
                    .font(Theme.metaMedium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 3)
                ForEach(section.rows) { action in
                    rowView(action, index: rows.firstIndex { $0.id == action.id } ?? 0)
                        .id(action.id)
                }
            }
        }
        .padding(8)
    }

    private func rowView(_ action: AskBarAction, index: Int) -> some View {
        Button { run(action) } label: {
            HStack(spacing: 10) {
                Image(systemName: action.symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(action.title)
                    .font(Theme.body)
                    .foregroundStyle(action.enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if action.refine != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                } else if let hint = action.hint ?? (action.showsKeyword ? "/" + action.id : nil) {
                    Text(hint)
                        .font(Theme.meta)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(highlighted == index ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!action.enabled)
        .onHover { if $0 { chosen = index } }
    }

    // MARK: Keys

    private func move(_ delta: Int) -> Bool {
        guard listVisible, !rows.isEmpty else { return false }   // ↑ in an empty box recalls the last question
        if delta > 0 {
            chosen = min((highlighted ?? -1) + 1, rows.count - 1)
        } else if let current = highlighted, current > 0 {
            chosen = current - 1
        }
        return true
    }

    /// Escape puts away the list, then the answer; after that it leaves the
    /// box, the way it leaves any field.
    private func cancel() -> Bool {
        if listVisible {
            dismissed = true
        } else if store.showing.contains(context.meetingID) {
            store.showing.remove(context.meetingID)
        } else {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        return true
    }

    /// Return: the highlighted row if there is one, else the question.
    private func submit() {
        if listVisible, let index = highlighted, rows.indices.contains(index) {
            run(rows[index])
            return
        }
        guard command == nil else { return }   // a "/word" that matches nothing
        send()
    }

    private func run(_ action: AskBarAction) {
        guard action.enabled else { return }
        if let refine = action.refine {
            input = refine
            return
        }
        input = ""
        if action.group != .question { NSApp.keyWindow?.makeFirstResponder(nil) }
        action.perform()
    }

    // MARK: Clicks outside

    /// A click anywhere else puts the list away and takes the cursor out of
    /// the box. Clicking a page of text doesn't move AppKit's focus, so
    /// without this the list stayed open over the page until Escape. The
    /// click itself goes on to whatever it landed on; if that was another
    /// field, it keeps the cursor.
    private func watchClicksOutside() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            guard let window = event.window, let content = window.contentView, area != .zero else { return event }
            let location = event.locationInWindow
            let point = CGPoint(x: location.x, y: content.bounds.height - location.y)
            guard !area.contains(point) else { return event }
            DispatchQueue.main.async {
                dismissed = true
                chosen = nil
                if window.firstResponder is ComposerTextView { window.makeFirstResponder(nil) }
            }
            return event
        }
    }

    private func stopWatchingClicks() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    // MARK: Sending

    private var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && command == nil
            && !busy && !attachments.contains(where: \.isReading)
    }

    private func send() {
        guard canSend else { return }
        guard entitlements.allows(.askMeeting) else { return entitlements.requestUpgrade(for: .askMeeting) }
        guard !context.lines().isEmpty else {
            say(context.withoutLines())
            return
        }
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments.filter { $0.text != nil }
        input = ""
        attachments = []
        ask(question, files: files)
    }

    private func ask(_ question: String, files: [AskAttachment]) {
        AskSession.ask(question, attachments: files, context: context)
        store.showing.insert(context.meetingID)
    }

    // MARK: Attachments

    /// Files chosen, dropped, or pasted: each is read into text right away,
    /// and the question waits until every one is read.
    private func attach(_ urls: [URL]) {
        for url in urls {
            guard attachments.count < AskAttachmentReader.maxAttachments else {
                say("Up to \(AskAttachmentReader.maxAttachments) files per question.")
                return
            }
            let item = AskAttachment(name: url.lastPathComponent, kind: AskAttachmentReader.kind(of: url))
            attachments.append(item)
            Task.detached(priority: .userInitiated) {
                let state: AskAttachment.State
                do {
                    state = .ready(try await AskAttachmentReader.read(url))
                } catch {
                    state = .failed(error.localizedDescription)
                }
                await settle(item.id, name: nil, state: state)
            }
        }
    }

    /// A picture from the pasteboard: the text on it is read, as a screen
    /// capture's is.
    private func attach(image: CGImage, name: String) {
        guard attachments.count < AskAttachmentReader.maxAttachments else {
            say("Up to \(AskAttachmentReader.maxAttachments) files per question.")
            return
        }
        let item = AskAttachment(name: name, kind: .image)
        attachments.append(item)
        Task.detached(priority: .userInitiated) {
            let state: AskAttachment.State
            do {
                let text = AskAttachmentReader.cleaned(try await ScreenTextReader.text(in: image))
                state = text.isEmpty ? .failed("No readable text on this image.") : .ready(AskAttachmentReader.clipped(text))
            } catch {
                state = .failed(error.localizedDescription)
            }
            await settle(item.id, name: nil, state: state)
        }
    }

    /// What is on the screen right now (the call's window when there is
    /// one, otherwise the display, never Seal itself), read into text and put
    /// beside the question. Nothing is kept.
    private func attachScreen() {
        guard entitlements.allows(.screenContext) else {
            entitlements.requestUpgrade(for: .screenContext)
            return
        }
        guard ScreenSnapper.hasPermission || ScreenSnapper.requestPermission() else {
            say("Allow Seal to record the screen in System Settings, Privacy & Security, then try again.")
            NSWorkspace.shared.open(ScreenSnapper.settingsURL)
            return
        }
        guard attachments.count < AskAttachmentReader.maxAttachments else {
            say("Up to \(AskAttachmentReader.maxAttachments) files per question.")
            return
        }
        let item = AskAttachment(name: "Screen", kind: .screen)
        attachments.append(item)
        Task.detached(priority: .userInitiated) {
            var name = "Screen"
            let state: AskAttachment.State
            do {
                let snapshot = try await ScreenSnapper.capture()
                if let app = snapshot.sourceApp { name = "Screen (\(app))" }
                let text = AskAttachmentReader.cleaned(try await ScreenTextReader.text(in: snapshot.image))
                state = text.isEmpty ? .failed("Nothing readable was on the screen.") : .ready(AskAttachmentReader.clipped(text))
            } catch {
                state = .failed(error.localizedDescription)
            }
            await settle(item.id, name: name, state: state)
        }
    }

    @MainActor
    private func settle(_ id: UUID, name: String?, state: AskAttachment.State) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }   // taken off meanwhile
        if let name { attachments[index].name = name }
        attachments[index].state = state
    }

    private func say(_ text: String) {
        note = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if note == text { note = nil }
        }
    }

    // MARK: Demo hooks

    /// Screenshot hooks (debug builds, isolated demo runs only): a draft in
    /// `SEAL_DEMO_ASK_DRAFT` and files in `SEAL_DEMO_ASK_ATTACH` (paths,
    /// colon-separated) fill the box without sending; `SEAL_DEMO_ASK_FOCUS=1`
    /// puts the cursor in it; the question in
    /// `SEAL_DEMO_ASK` is asked as soon as there is a transcript and every
    /// attached file is read, so the streaming answer can be seen and measured.
    private func demoIfRequested() {
        #if DEBUG
        guard DemoMode.isActive, thread.isEmpty, !busy else { return }
        let env = ProcessInfo.processInfo.environment
        if let text = env["SEAL_DEMO_ASK_DRAFT"], !text.isEmpty, input.isEmpty { input = text }
        if let paths = env["SEAL_DEMO_ASK_ATTACH"], !paths.isEmpty, attachments.isEmpty {
            attach(paths.split(separator: ":").map { URL(fileURLWithPath: String($0)) })
        }
        if env["SEAL_DEMO_ASK_FOCUS"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                focusPulse += 1
            }
        }
        guard let question = env["SEAL_DEMO_ASK"], !question.isEmpty else { return }
        Task { @MainActor in
            for _ in 0..<120 where context.lines().isEmpty || attachments.contains(where: \.isReading) {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard !context.lines().isEmpty else { return }
            let files = attachments.filter { $0.text != nil }
            attachments = []
            ask(question, files: files)
        }
        #endif
    }
}

extension AskBar where Trailing == EmptyView {
    /// The bar of a saved meeting: the box, and the button that sends.
    init(context: AskContext, prompt: String, actions: [AskBarAction], addToNotes: @escaping (String) -> Void,
         draft: AskDraft, @ViewBuilder leading: @escaping () -> Leading) {
        self.init(context: context, prompt: prompt, actions: actions, addToNotes: addToNotes, draft: draft,
                  hasTrailing: false, leading: leading, trailing: { EmptyView() })
    }
}

/// Sends the question. On a saved meeting it is the bar's one button, green
/// once there is something to send; beside Stop, which is the green one
/// there, it stays quiet.
private struct SendButton: View {
    let ready: Bool
    let quiet: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let green = ready && !quiet
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(green ? AnyShapeStyle(Theme.onAccent) : ready ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .frame(width: Theme.barHeight - 14, height: Theme.barHeight - 14)
                .background(green ? (hovering ? Theme.accentHover : Theme.accent) : Theme.hover, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressDip())
        .onHover { hovering = $0 }
        .handOverButton(ready)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .disabled(!ready)
        .help("Ask (Return)")
        .accessibilityLabel("Ask")
    }
}

// MARK: - The answer

/// The answer, resting on the bar it was asked in: the last question and what
/// came back, with the ones before it a click away. It comes from the
/// transcript on this Mac, and nothing of it is kept unless you add it to
/// the notes.
struct AnswerCard: View {
    let thread: [AskMessage]
    let addToNotes: (String) -> Void
    let close: () -> Void
    @State private var showsEarlier = false
    @State private var added = false
    @State private var copied = false

    /// The most of the page the card may cover before it scrolls.
    private static let tallest: CGFloat = 320

    private var answer: AskMessage? { thread.last { $0.role == .assistant } }
    private var question: AskMessage? { thread.last { $0.role == .user } }
    private var earlier: [AskMessage] { Array(thread.dropLast(2)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(question?.text ?? "")
                    .font(Theme.docBodyMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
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
                .accessibilityLabel("Close the answer")
            }
            // As tall as the answer, until that is too tall for the page.
            AtMost(height: Self.tallest) {
                ViewThatFits(in: .vertical) {
                    words
                    ScrollView { words }
                        .defaultScrollAnchor(showsEarlier ? .bottom : answer?.streaming == true ? .bottom : .top)
                }
            }
            if let answer, !answer.streaming {
                HStack(spacing: 18) {
                    Button(added ? "Added" : "Add to notes") {
                        addToNotes(answer.text)
                        flash($added)
                    }
                    .disabled(added)
                    Button(copied ? "Copied" : "Copy") {
                        copyToPasteboard(answer.text)
                        flash($copied)
                    }
                    if !earlier.isEmpty {
                        Spacer()
                        Button(showsEarlier ? "Hide earlier" : "Earlier questions") { showsEarlier.toggle() }
                            .buttonStyle(.quietWord)
                    }
                }
                .buttonStyle(.word)
                .padding(.top, 2)
                .padding(.trailing, 7)
            }
        }
        .padding(.leading, 21)
        .padding(.trailing, 14)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .floatingGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), frosted: true)
        .onChange(of: question?.id) { _, _ in showsEarlier = false }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsEarlier {
                ForEach(earlier) { message in
                    if message.role == .user {
                        Text(message.text)
                            .font(Theme.docBodyMedium)
                            .foregroundStyle(.primary)
                    } else {
                        SealText(text: message.text)
                    }
                }
                Text(question?.text ?? "")
                    .font(Theme.docBodyMedium)
                    .foregroundStyle(.primary)
            }
            if let answer {
                if answer.streaming, answer.text.isEmpty {
                    ProgressLine(text: "Looking through the transcript")
                } else {
                    SealText(text: answer.text)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 7)
    }

    private func flash(_ flag: Binding<Bool>) {
        flag.wrappedValue = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            flag.wrappedValue = false
        }
    }
}
