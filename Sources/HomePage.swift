import SwiftUI

/// Which half of the home page is showing.
enum HomeTab: Hashable { case meetings, todo }

/// What the home page remembers while you are on a meeting's page, so coming
/// back finds it as you left it.
struct HomeState: Equatable {
    var tab: HomeTab = .meetings
    var searching = false
    var query = ""
    var narrowing = HomeList.Narrowing()
    /// The row at the top of the list.
    var top: UUID?

    mutating func endSearch() {
        searching = false
        query = ""
        narrowing = HomeList.Narrowing()
    }
}

/// Home: every meeting by day, newest first, with what is still ahead today
/// on top. What is left to do is the other half of the same page, and a
/// search takes its place. The one button at the bottom starts the next
/// meeting.
struct HomePage: View {
    let monitor: AudioMonitor
    @ObservedObject var upcoming: UpcomingMeetings
    let prompts: LibraryPrompts
    @Binding var state: HomeState
    let go: (Place) -> Void
    let record: (UpcomingMeeting?) -> Void

    @EnvironmentObject private var store: MeetingStore

    var body: some View {
        Page(part: state.searching ? "found" : state.tab == .todo ? "todo" : "meetings", top: $state.top) {
            if state.searching {
                FoundList(state: $state, prompts: prompts, open: open)
            } else if state.tab == .todo {
                TodoList(open: open)
            } else {
                MeetingList(monitor: monitor, now: upcoming.now, ahead: upcoming.today, prompts: prompts, go: go)
            }
        } bar: {
            HomeBar(monitor: monitor, soon: upcoming.soon, now: upcoming.now, record: record,
                    openLive: { go(.live) })
        }
        .toolbar { HomeToolbar(state: $state) }
    }

    private func open(_ id: UUID) { go(.meeting(id)) }
}

// MARK: - The top

private struct HomeToolbar: ToolbarContent {
    @Binding var state: HomeState

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            PageSwitch(tabs: [(HomeTab.meetings, "Meetings"), (.todo, "To do")], selection: tab)
        }
        ToolbarItem(placement: .primaryAction) {
            if state.searching {
                FindField(query: $state.query) { state.endSearch() }
            } else {
                Button("Find a meeting", systemImage: "magnifyingglass") { state.searching = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .help("Find a meeting (⌘F)")
            }
        }
    }

    /// Going to either half is also how a search is left.
    private var tab: Binding<HomeTab> {
        Binding(get: { state.tab }, set: { state.endSearch(); state.tab = $0 })
    }
}

/// The magnifier, opened: type, and the list below becomes the answers.
private struct FindField: View {
    @Binding var query: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Find a meeting", text: $query)
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .onExitCommand(perform: close)
            Button("Close search", systemImage: "xmark.circle.fill", action: close)
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 9)
        .frame(width: 210)
        .background { TakesCursor() }
    }
}

// MARK: - The meetings

private struct MeetingList: View {
    let monitor: AudioMonitor
    let now: Date
    let ahead: [UpcomingMeeting]
    let prompts: LibraryPrompts
    let go: (Place) -> Void

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let days = HomeList.days(store.meetings)
        let today = days.first { Calendar.current.isDate($0.start, inSameDayAs: now) }
        let folders = HomeList.folders(store.meetings)

        LazyVStack(alignment: .leading, spacing: 2) {
            PageHeader(title: "Today", meta: HomeList.date(now, now: now))
                .padding(.bottom, 12)
            CalendarOffer()
            // The day reads downward into the past, so the furthest ahead is
            // on top.
            ForEach(ahead.reversed()) { meeting in
                ListRow(time: HomeList.time(meeting.start), title: meeting.title,
                        line: AttributedString(HomeList.brief(HomeList.tidy(meeting.attendees, without: settings.userName))),
                        trailing: meeting.startsIn(now)) { go(.ahead(meeting)) }
            }
            LiveRow(monitor: monitor) { go(.live) }
            BringingLine()
            ForEach(today?.meetings ?? []) { meeting in
                row(meeting, folders: folders)
            }
            if today == nil, ahead.isEmpty, !store.meetings.isEmpty {
                QuietDay(monitor: monitor)
            }
            ForEach(days.filter { $0.id != today?.id }) { day in
                Text(HomeList.title(of: day.start, now: now))
                    .font(Theme.docHeading)
                    .padding(.top, 24)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(day.meetings) { meeting in
                    row(meeting, folders: folders)
                }
            }
            if store.meetings.isEmpty, ahead.isEmpty {
                EmptyLibrary(monitor: monitor)
            }
        }
        .scrollTargetLayout()
    }

    private func row(_ meeting: Meeting, folders: [String]) -> some View {
        ListRow(time: HomeList.time(meeting.date), title: meeting.displayTitle,
                line: AttributedString(HomeList.subline(meeting, userName: settings.userName))) {
            go(.meeting(meeting.id))
        }
        .contextMenu { MeetingRowMenu(meeting: meeting, folders: folders, prompts: prompts) }
        .id(meeting.id)
    }
}

/// One meeting in a list: when it was, what it was called, and a line to
/// know it by.
struct ListRow: View {
    let time: String
    var timeIsNow = false
    let title: String
    let line: AttributedString
    var trailing: String? = nil
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(time)
                    .font(Theme.body)
                    .monospacedDigit()
                    .foregroundStyle(timeIsNow ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .frame(width: Theme.pageLead, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(Theme.docBodyMedium)
                        .foregroundStyle(.primary)
                    if !line.characters.isEmpty {
                        Text(line)
                            .font(Theme.body)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 16)
                if let trailing {
                    Text(trailing)
                        .font(Theme.body)
                        .monospacedDigit()
                        .foregroundStyle(Theme.accent)
                        .fixedSize()
                }
            }
        }
        .buttonStyle(ListRowStyle())
    }
}

/// The meeting being recorded, at the top of the day it belongs to.
private struct LiveRow: View {
    @ObservedObject var monitor: AudioMonitor
    @EnvironmentObject private var settings: AppSettings
    let open: () -> Void

    var body: some View {
        if monitor.isRunning {
            ListRow(time: "Now", timeIsNow: true, title: monitor.sessionTitle,
                    line: AttributedString(HomeList.brief(HomeList.tidy(monitor.sessionEvent?.attendees ?? [],
                                                                       without: settings.userName))),
                    open: open)
        }
    }
}

/// A recording from elsewhere on its way into the list.
private struct BringingLine: View {
    @EnvironmentObject private var jobs: MeetingJobs

    var body: some View {
        if let name = jobs.bringing {
            ProgressLine(text: "Importing “\(name)”").padding(.vertical, 8)
        }
    }
}

/// A row's own menu: file it, or delete it.
struct MeetingRowMenu: View {
    let meeting: Meeting
    let folders: [String]
    let prompts: LibraryPrompts

    var body: some View {
        FolderMenu(meeting: meeting, folders: folders, prompts: prompts)
        Divider()
        Button("Delete meeting…", systemImage: "trash", role: .destructive) { prompts.deleting = meeting }
    }
}

/// Nothing today, in a library that has other days.
private struct QuietDay: View {
    @ObservedObject var monitor: AudioMonitor

    var body: some View {
        if !monitor.isRunning {
            Text("Nothing yet.")
                .font(Theme.docBody)
                .foregroundStyle(.secondary)
        }
    }
}

/// The first day: the seal, asleep until there is something to listen to.
/// A click wakes it.
private struct EmptyLibrary: View {
    @ObservedObject var monitor: AudioMonitor

    var body: some View {
        if !monitor.isRunning {
            VStack(spacing: 14) {
                LiveSeal(mood: .sleep)
                Text("Press Record when your next meeting starts. Its notes will be here. You can also drop in a recording from your phone.")
                    .font(Theme.docBody)
                    .lineSpacing(Theme.docLineSpacing)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 72)
        }
    }
}

/// One quiet line that offers the calendar, until it is turned on or waved
/// away. Asking macOS for the calendar happens on the click, never before.
private struct CalendarOffer: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var entitlements: EntitlementService
    @EnvironmentObject private var store: MeetingStore
    @AppStorage("calendarOfferClosed") private var closed = false
    @State private var declined = false

    var body: some View {
        if !settings.calendarContextEnabled, !closed, entitlements.allows(.calendarContext), !store.meetings.isEmpty {
            HStack(spacing: 14) {
                Text(declined ? "Calendar access is off in System Settings."
                     : "Seal can show your next meetings here.")
                    .font(Theme.body)
                    .foregroundStyle(.secondary)
                Button(declined ? "Open settings" : "Use my calendar", action: connect)
                    .buttonStyle(.word)
                Button("Not now") { closed = true }
                    .buttonStyle(.quietWord)
            }
            .padding(.bottom, 12)
        }
    }

    private func connect() {
        if declined {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        // A demo run stands on made-up meetings, and asks macOS for nothing.
        guard !DemoMode.isStaged else { return }
        Task { @MainActor in
            if await CalendarContext.requestAccess() {
                settings.calendarContextEnabled = true
            } else {
                declined = true
            }
        }
    }
}

// MARK: - Found

/// The same list, with the line that matched in place of the people. Folders,
/// people and tags are ways to narrow it, not places to go.
private struct FoundList: View {
    @Binding var state: HomeState
    let prompts: LibraryPrompts
    let open: (UUID) -> Void

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings
    @State private var found: [HomeList.Found]?
    /// Moves when the library changes under an open search.
    private var search: Search {
        Search(query: state.query, narrowing: state.narrowing, count: store.meetings.count)
    }

    private struct Search: Equatable {
        let query: String
        let narrowing: HomeList.Narrowing
        let count: Int
    }

    var body: some View {
        let folders = HomeList.folders(store.meetings)
        LazyVStack(alignment: .leading, spacing: 2) {
            VStack(alignment: .leading, spacing: 9) {
                PageHeader(title: title)
                NarrowRow(narrowing: $state.narrowing, folders: folders, prompts: prompts)
            }
            .padding(.bottom, 2)
            ForEach(days) { day in
                Text(HomeList.title(of: day.start, now: Date()))
                    .font(Theme.docHeading)
                    .padding(.top, 24)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(day.meetings) { meeting in
                    ListRow(time: HomeList.time(meeting.date), title: meeting.displayTitle, line: line(meeting)) {
                        open(meeting.id)
                    }
                    .contextMenu { MeetingRowMenu(meeting: meeting, folders: folders, prompts: prompts) }
                    .id(meeting.id)
                }
            }
        }
        .scrollTargetLayout()
        // Looking through a large library takes longer than a key press, so
        // it waits for a pause in the typing and stays off the main thread.
        .task(id: search) {
            if found != nil { try? await Task.sleep(nanoseconds: 120_000_000) }
            guard !Task.isCancelled else { return }
            let meetings = store.meetings, userName = settings.userName, search = search
            let result = await Task.detached(priority: .userInitiated) {
                HomeList.find(search.query, in: meetings, narrowedTo: search.narrowing, userName: userName)
            }.value
            guard !Task.isCancelled else { return }
            found = result
        }
    }

    private var title: String {
        guard let found else { return " " }
        switch found.count {
        case 0: return "Nothing found"
        case 1: return "1 meeting"
        default: return "\(found.count) meetings"
        }
    }

    private var days: [HomeList.Day] { HomeList.days((found ?? []).map(\.meeting)) }

    /// The line that matched, with the word itself in full ink.
    private func line(_ meeting: Meeting) -> AttributedString {
        guard let hit = found?.first(where: { $0.id == meeting.id }), let text = hit.line, let match = hit.match else {
            return AttributedString(HomeList.subline(meeting, userName: settings.userName))
        }
        var word = AttributedString(text[match])
        word.foregroundColor = .primary
        word.font = Theme.bodyMedium
        return AttributedString(text[..<match.lowerBound]) + word + AttributedString(text[match.upperBound...])
    }
}

/// "Any folder", "Anyone", "Any tag": each only when there is one to choose.
private struct NarrowRow: View {
    @Binding var narrowing: HomeList.Narrowing
    let folders: [String]
    let prompts: LibraryPrompts

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let people = HomeList.everyone(store.meetings, userName: settings.userName)
        let tags = HomeList.tags(store.meetings)
        if !(folders.isEmpty && people.isEmpty && tags.isEmpty) {
            HStack(spacing: 18) {
                if !folders.isEmpty {
                    NarrowMenu(any: "Any folder", choices: folders, chosen: $narrowing.folder) {
                        if let folder = narrowing.folder {
                            Divider()
                            Button("Rename folder…") { prompts.renaming = folder }
                            Button("Remove folder, keep its meetings") { remove(folder) }
                        }
                    }
                }
                if !people.isEmpty { NarrowMenu(any: "Anyone", choices: people, chosen: $narrowing.person) }
                if !tags.isEmpty { NarrowMenu(any: "Any tag", choices: tags, chosen: $narrowing.tag) }
            }
        }
    }

    private func remove(_ folder: String) {
        narrowing.folder = nil
        store.file(store.meetings.filter { $0.folder == folder }, in: nil)
    }
}

// MARK: - To do

/// Every open step of yours from every meeting, under the meeting it came
/// from.
private struct TodoList: View {
    let open: (UUID) -> Void

    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var entitlements: EntitlementService
    /// Ticked here and now: they stay in place, struck through, until you
    /// look away.
    @State private var ticked: Set<UUID> = []
    @State private var showDone = false

    var body: some View {
        if entitlements.allows(.actionTracking) { list } else { ProLockedPane(feature: .actionTracking) }
    }

    private var list: some View {
        let all = HomeList.todo(store.meetings, showDone: true, userName: settings.userName)
        let left = all.flatMap(\.steps).filter { !$0.done }.count
        let done = all.flatMap(\.steps).filter { $0.done && !ticked.contains($0.id) }.count
        let groups = showDone ? all
            : HomeList.todo(store.meetings, keeping: ticked, userName: settings.userName)

        return LazyVStack(alignment: .leading, spacing: 26) {
            PageHeader(title: left == 0 ? "Nothing to do" : left == 1 ? "1 thing to do" : "\(left) things to do",
                       meta: all.isEmpty ? "The next steps from your meetings will be here." : nil)
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 11) {
                    MeetingLink(title: group.meeting.displayTitle) { open(group.id) }
                    ForEach(group.steps) { step in
                        StepRow(step: step) { toggle(step, in: group.id) }
                    }
                }
                .id(group.id)
            }
            if done > 0 {
                Button(showDone ? "Hide what's done" : "Show \(done) done") { showDone.toggle() }
                    .buttonStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(.secondary)
            }
        }
        .scrollTargetLayout()
    }

    private func toggle(_ step: HomeList.Step, in id: UUID) {
        withAnimation(.easeOut(duration: 0.15)) {
            if step.done { ticked.remove(step.id) } else { ticked.insert(step.id) }
            store.setStep(step.id, done: !step.done, in: id)
        }
    }
}

/// A meeting's name as the way to it.
private struct MeetingLink: View {
    let title: String
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            Text(title)
                .font(Theme.docHeading)
                .foregroundStyle(hovering ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open this meeting")
    }
}
