import SwiftUI
import AppKit

// What was said, in the same column the notes are in: who on the left, the
// words beside it, and the slides where they were shown.

/// One line of a transcript as the page draws it, live or saved.
struct TranscriptItem: Identifiable, Equatable {
    let id: UUID
    let speaker: String
    let text: String
    let at: Date?
    let isYou: Bool
    let voiceIndex: Int?
    /// The identified far-side voice ("S2") this line belongs to, if any,
    /// which is what a name is given to.
    let voice: String?
    /// Still being spoken: shown quieter, after the finished lines.
    let live: Bool
    /// A screen capture at this moment rather than speech.
    var frame: ScreenFrame? = nil
    var frameURL: URL? = nil

    /// Speech with the meeting's screen captures slotted in at their moment,
    /// each before the first line spoken after it. Lines without times keep
    /// their order, and any captures follow them.
    static func merging(_ speech: [TranscriptItem], frames: [ScreenFrame], url: (ScreenFrame) -> URL) -> [TranscriptItem] {
        guard !frames.isEmpty else { return speech }
        let frames = frames.sorted { $0.at < $1.at }
        var out: [TranscriptItem] = []
        var next = 0
        func item(_ frame: ScreenFrame) -> TranscriptItem {
            TranscriptItem(id: frame.id, speaker: frame.label, text: frame.text, at: frame.at,
                           isYou: false, voiceIndex: nil, voice: nil, live: false,
                           frame: frame, frameURL: url(frame))
        }
        for line in speech {
            if let at = line.at {
                while next < frames.count, frames[next].at <= at {
                    out.append(item(frames[next]))
                    next += 1
                }
            }
            out.append(line)
        }
        while next < frames.count {
            out.append(item(frames[next]))
            next += 1
        }
        return out
    }

    /// A saved meeting's transcript.
    static func saved(_ meeting: Meeting, url: (ScreenFrame) -> URL) -> [TranscriptItem] {
        let order = meeting.voiceOrder
        return merging(meeting.lines.map { line in
            TranscriptItem(id: line.id, speaker: meeting.displayLabel(for: line), text: line.text, at: line.at,
                           isYou: line.speaker == "You", voiceIndex: meeting.voiceIndex(for: line, in: order),
                           voice: line.voice, live: false)
        }, frames: meeting.frames ?? [], url: url)
    }
}

/// Moments of a transcript: when each line was said, which line a moment
/// falls on, and which lines a star belongs to.
struct TranscriptMoments {
    let items: [TranscriptItem]
    /// For lines saved before times were kept: spread evenly over the
    /// meeting, so a moment still lands about where it was.
    var start: Date? = nil
    var duration: TimeInterval = 0

    func time(_ index: Int) -> Date? {
        if let at = items[index].at { return at }
        guard let start else { return nil }
        guard items.count > 1, duration > 0 else { return start }
        return start.addingTimeInterval(duration * Double(index) / Double(items.count - 1))
    }

    /// The last line begun by then, or the first line.
    func index(at moment: Date) -> Int? {
        guard !items.isEmpty else { return nil }
        return items.indices.last { index in time(index).map { $0 <= moment } ?? false } ?? 0
    }

    /// The lines around a moment, which light up when you are taken to it.
    func around(_ index: Int, within seconds: TimeInterval = 6) -> Set<UUID> {
        guard let moment = time(index) else { return [items[index].id] }
        return Set(items.indices.filter { other in
            time(other).map { abs($0.timeIntervalSince(moment)) < seconds } ?? false
        }.map { items[$0].id })
    }

    /// Each star at the line that was being said. Yours wins over Seal's.
    func stars(_ blocks: [NoteBlock]) -> [UUID: NoteBlock] {
        var stars: [UUID: NoteBlock] = [:]
        for block in blocks where NoteMark.parse(block.text).isStar {
            guard let index = index(at: block.at) else { continue }
            let id = items[index].id
            if let there = stars[id], !there.isSeals { continue }
            stars[id] = block
        }
        return stars
    }
}

extension NoteBlock {
    /// A moment Seal starred on its own, until you make it yours.
    var isSeals: Bool { if case .flagged = NoteMark.parse(text) { true } else { false } }
}

/// The transcript itself. It has no scroll view of its own: the page scrolls.
struct TranscriptColumn: View {
    let moments: TranscriptMoments
    var highlighted: Set<UUID> = []
    var stars: [UUID: NoteBlock] = [:]
    /// A click on a star: Seal's becomes yours, yours goes away.
    var toggleStar: (NoteBlock) -> Void = { _ in }
    /// Puts a line in your notes at this moment.
    var addNote: ((Date) -> Void)? = nil
    /// Names the voice behind a line. Without it names are only read.
    var name: ((TranscriptItem, String) -> Void)? = nil
    /// Who might it be: the people the calendar says were invited.
    var guests: [String] = []

    var body: some View {
        let items = moments.items
        let lead = Self.lead(for: Set(items.lazy.filter { $0.frame == nil }.map(\.speaker)))
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let before = index > 0 ? items[index - 1] : nil
                let continues = before.map { $0.frame == nil && $0.speaker == item.speaker } ?? false
                Group {
                    if let frame = item.frame {
                        SlideRow(frame: frame, url: item.frameURL, lead: lead)
                    } else {
                        TranscriptRow(item: item, showsSpeaker: !continues, time: moments.time(index), lead: lead,
                                      name: name, guests: guests)
                    }
                }
                .background {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(highlighted.contains(item.id) ? Theme.hover : .clear)
                        .padding(.horizontal, -8)
                        .padding(.vertical, -6)
                }
                .overlay(alignment: .topLeading) {
                    if let star = stars[item.id] {
                        StarMark(star: star) { toggleStar(star) }
                            .offset(x: -26, y: 1)   // clear of the highlight, inside the margin
                    }
                }
                .accessibilityActions {
                    ForEach(actions(item, at: moments.time(index))) { Button($0.title, action: $0.run) }
                }
                .padding(.top, index == 0 ? 0 : item.frame != nil ? 12 : continues ? 8 : 16)
                .overlay { RightClicks(actions: actions(item, at: moments.time(index))) }
                .id(item.id)
            }
        }
    }

    private func actions(_ item: TranscriptItem, at moment: Date?) -> [LineAction] {
        var actions: [LineAction] = []
        if let addNote, let moment {
            actions.append(LineAction(title: "Add a note here") { addNote(moment) })
        }
        if let url = item.frameURL {
            actions.append(LineAction(title: "Open the picture") { NSWorkspace.shared.open(url) })
            if !item.text.isEmpty {
                actions.append(LineAction(title: "Copy the text on it") { copyToPasteboard(item.text) })
            }
        } else {
            actions.append(LineAction(title: "Copy this line") { copyToPasteboard("\(item.speaker): \(item.text)") })
        }
        return actions
    }

    /// The strip the names are in: as wide as the longest one needs, within
    /// reason. Past that a name is cut.
    static func lead(for names: Set<String>) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let widest = names.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(max(Theme.pageLead, widest.rounded(.up) + 16), 116)
    }
}

/// The menu under the right button, for the whole of a row. Words that can be
/// selected bring a menu of their own, with fonts and writing directions in
/// it and nothing about the line. So this lies over them, takes the right
/// clicks, and lets everything else through.
private struct RightClicks: NSViewRepresentable {
    let actions: [LineAction]

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.actions = actions }

    final class Catcher: NSView {
        var actions: [LineAction] = []

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let right = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return right ? super.hitTest(point) : nil
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            // Words that are selected can still be copied by themselves.
            if let holder = window?.firstResponder, holder.responds(to: #selector(NSText.copy(_:))) {
                let copy = menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
                copy.target = holder
                menu.update()   // asks it whether there is anything to copy
                if copy.isEnabled { menu.addItem(.separator()) } else { menu.removeItem(copy) }
            }
            for action in actions { menu.addItem(action.item) }
            return menu
        }
    }
}

private struct TranscriptRow: View {
    let item: TranscriptItem
    let showsSpeaker: Bool
    let time: Date?
    let lead: CGFloat
    let name: ((TranscriptItem, String) -> Void)?
    let guests: [String]
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Group {
                if showsSpeaker {
                    if let name, !item.live {
                        SpeakerName(item: item, guests: guests) { name(item, $0) }
                    } else {
                        SpeakerLabel(name: item.speaker, isYou: item.isYou)
                    }
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: lead, alignment: .leading)
            Text(item.text)
                .font(Theme.docBody)
                .lineSpacing(Theme.docLineSpacing)
                .foregroundStyle(item.live ? AnyShapeStyle(Theme.inkAI) : AnyShapeStyle(.primary))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .topLeading) {
            if hovering, let time {
                Text(HomeList.time(time))
                    .font(Theme.meta)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .offset(y: showsSpeaker ? 21 : 3)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

private struct SpeakerLabel: View {
    let name: String
    let isYou: Bool

    var body: some View {
        Text(name)
            .font(Theme.bodyMedium)
            .foregroundStyle(isYou ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
            .lineLimit(1)
            .padding(.trailing, 8)
    }
}

/// A speaker you can put a name to: click it, and type or pick one.
private struct SpeakerName: View {
    let item: TranscriptItem
    let guests: [String]
    let give: (String) -> Void
    @State private var asking = false
    @State private var hovering = false

    var body: some View {
        Button { asking = true } label: {
            SpeakerLabel(name: item.speaker, isYou: item.isYou)
                .opacity(hovering || asking ? 0.65 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Name this speaker")
        .popover(isPresented: $asking, arrowEdge: .bottom) {
            NameField(current: item.speaker, guests: guests) { name in
                asking = false
                give(name)
            }
            .padding(14)
            .frame(width: 230)
        }
    }
}

/// One field for one voice, with the people who were invited to pick from.
struct NameField: View {
    let current: String
    let guests: [String]
    let give: (String) -> Void
    @State private var name = ""
    @FocusState private var typing: Bool

    private var isUnnamed: Bool {
        current == "You" || current == "Others" || current.hasPrefix("Speaker ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(current, text: $name, prompt: Text("Name").foregroundStyle(.secondary))
                .textFieldStyle(.roundedBorder)
                .focused($typing)
                .onSubmit { give(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
            ForEach(guests.filter { $0 != current }.prefix(6), id: \.self) { guest in
                Button(guest) { give(guest) }
                    .buttonStyle(.word)
            }
        }
        .onAppear {
            name = isUnnamed ? "" : current
            typing = true
        }
    }
}

/// A star in the margin, at the line that was being said. Seal's own is an
/// outline until you make it yours.
private struct StarMark: View {
    let star: NoteBlock
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: star.isSeals ? "star" : "star.fill")
                .font(.system(size: 11))
                .foregroundStyle(star.isSeals ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.amber))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 18, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(star.isSeals ? "Seal marked this moment. Click to keep it for the notes" : "Take the star off")
        .accessibilityLabel(star.isSeals ? "Marked by Seal. Star it" : "Starred. Take the star off")
    }
}

/// A slide or a shared window, where it came up.
private struct SlideRow: View {
    let frame: ScreenFrame
    let url: URL?
    let lead: CGFloat
    @State private var picture: NSImage?

    private static let size = CGSize(width: 208, height: 117)

    var body: some View {
        Button { if let url { NSWorkspace.shared.open(url) } } label: {
            Group {
                if let picture {
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    Rectangle().fill(Theme.inset)
                }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .padding(.leading, lead)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("\(frame.label), \(HomeList.time(frame.at)). Click to open it")
        .accessibilityLabel(frame.text.isEmpty ? "A picture of the screen" : "\(frame.label): \(frame.text)")
        .task(id: url) {
            guard let url else { return }
            picture = await Task.detached(priority: .utility) { NSImage(contentsOf: url) }.value
        }
    }
}

/// Before the first words: whether Seal can hear you, and whether it can hear
/// the call. A meeting where only one of the two arrives is found out about
/// here, not afterwards.
struct HearingYou: View {
    let levels: AudioLevels
    let callAudioOn: Bool
    /// The words are behind the sound: the speech model isn't ready yet.
    let textIsLate: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(textIsLate ? "Go ahead and talk, nothing is lost. What's said will appear here once the speech model is ready."
                            : "What's said will appear here, a few seconds after it's said.")
                .font(Theme.docBody)
                .lineSpacing(Theme.docLineSpacing)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 9) {
                HearingRow(levels: levels, level: \.mic, heard: "Hearing you", waiting: "Say something, to check the microphone")
                if callAudioOn {
                    HearingRow(levels: levels, level: \.system, heard: "Hearing the call", waiting: "Nothing from the call yet")
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        BulletDot()
                        Text("The call's sound is turned off in Settings")
                            .font(Theme.docBody)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// One of the two sounds, ticked once it has been heard.
private struct HearingRow: View {
    @ObservedObject var levels: AudioLevels
    let level: KeyPath<AudioLevels, Float>
    let heard: String
    let waiting: String
    @State private var arrived = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: arrived ? "checkmark" : "circle.dotted")
                .font(.system(size: 13, weight: arrived ? .semibold : .regular))
                .foregroundStyle(arrived ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                .frame(width: BulletDot.width, alignment: .leading)
                .accessibilityHidden(true)
            Text(arrived ? heard : waiting)
                .font(Theme.docBody)
                .foregroundStyle(arrived ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        }
        .onChange(of: levels[keyPath: level], initial: true) { _, now in
            if now > 0.12, !arrived { withAnimation(.easeOut(duration: 0.2)) { arrived = true } }
        }
        .accessibilityElement(children: .combine)
    }
}
