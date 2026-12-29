import SwiftUI
import AppKit

// The parts every screen in the window is made of: one page, one row, one
// kind of button for whatever comes next.

/// The page every screen is: one centred column that scrolls under the
/// toolbar at the top and under the bar at the bottom.
struct Page<Content: View, Bar: View>: View {
    /// Which part of a place this is ("Notes", "Transcript"). Each part
    /// starts at its own top; the bar under them stays the same one.
    var part: AnyHashable = 0
    /// The row at the top of the page, for a list that should be where it
    /// was left when you come back to it. Its rows' stack has to be a
    /// `scrollTargetLayout`.
    var top: Binding<UUID?>? = nil
    /// What a click on the page itself does. By itself it ends what is being
    /// typed; the live page puts the cursor in its notes instead.
    var clicked: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let bar: () -> Bar

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: Theme.docMeasure, alignment: .leading)
                .padding(.horizontal, Theme.pageMargin)
                .padding(.top, 20)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
                .background { ClickAway(clicked: clicked) }
        }
        .rememberingTop(top)
        .id(part)
        .overlay { ToolbarFade() }
        .restingBar(bar)
    }
}

extension View {
    @ViewBuilder
    fileprivate func rememberingTop(_ top: Binding<UUID?>?) -> some View {
        if let top { scrollPosition(id: top, anchor: .top) } else { self }
    }

    /// The bar at the bottom of a page, and the page fading out under it as
    /// it scrolls: the way the system does it on macOS 26, and with a plain
    /// fade before that.
    @ViewBuilder
    fileprivate func restingBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .bottom)
                .safeAreaBar(edge: .bottom, spacing: 0, content: bar)
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) {
                bar().background {
                    LinearGradient(colors: [Theme.background.opacity(0), Theme.background],
                                   startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45))
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

/// The page is gone by the time it has scrolled up to the toolbar's buttons,
/// so nothing is read through them. The toolbar could do this itself, but
/// only as a band of its own colour with a line under it.
private struct ToolbarFade: View {
    /// How far under the toolbar it still shows.
    private static let below: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let toolbar = geometry.safeAreaInsets.top
            let height = toolbar + Self.below
            LinearGradient(stops: [.init(color: Theme.background, location: 0),
                                   .init(color: Theme.background, location: max(0, toolbar - 16) / height),
                                   .init(color: Theme.background.opacity(0.75), location: max(0, toolbar - 6) / height),
                                   .init(color: Theme.background.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: height)
                .offset(y: -toolbar)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Gives what it holds at most this much room, and takes only what that
/// needs. A `frame(maxWidth:)` takes all of it.
struct AtMost: Layout {
    var width = CGFloat.infinity
    var height = CGFloat.infinity

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(room(in: proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    private func room(in proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: width == .infinity ? proposal.width : min(proposal.width ?? width, width),
                         height: height == .infinity ? proposal.height : min(proposal.height ?? height, height))
    }
}

/// What a click on the page itself does: it ends whatever is being typed.
/// AppKit leaves the cursor where it was on a click that hits no control,
/// which on a page of text reads as the page not listening.
private struct ClickAway: View {
    let clicked: (() -> Void)?

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                if let clicked { clicked() } else { NSApp.keyWindow?.makeFirstResponder(nil) }
            }
    }
}

// MARK: - Words

/// The top of a page: what it is, and under it when, how long and who.
struct PageHeader: View {
    let title: String
    var meta: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.docTitle)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let meta {
                Text(meta)
                    .font(Theme.body)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Seal's words: a step quieter than yours.
struct SealText: View {
    let text: String

    var body: some View {
        Text(InlineMarkdown.styled(text))
            .font(Theme.docBody)
            .lineSpacing(Theme.docLineSpacing)
            .foregroundStyle(Theme.inkAI)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The dot before a line, in the width a step's circle takes, so the two
/// kinds of line start at the same place.
struct BulletDot: View {
    static let width: CGFloat = 26

    var body: some View {
        Text(verbatim: "•")
            .font(Theme.docBody)
            .foregroundStyle(Theme.inkAI.opacity(0.7))
            .padding(.leading, 5)
            .frame(width: Self.width, alignment: .leading)
            .accessibilityHidden(true)
    }
}

/// Bold and italics as the model marks them, and nothing else read into the
/// text. What isn't Markdown stays exactly as written.
enum InlineMarkdown {
    static func styled(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// Something under way, said in one line where its result will appear.
struct ProgressLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(Theme.docBody)
                .foregroundStyle(Theme.inkAI)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Something that didn't work, said where its result would have been, with
/// the way to try once more.
struct ProblemLine: View {
    let text: String
    var again: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(text)
                .font(Theme.docBody)
                .lineSpacing(Theme.docLineSpacing)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let again { Button("Try again", action: again).buttonStyle(.word) }
        }
    }
}

// MARK: - A step

/// The circle that ticks a step off.
struct TickButton: View {
    let done: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(done ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: BulletDot.width, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(done ? "Mark as not done" : "Mark as done")
    }
}

/// A next step. Yours has a circle to tick; somebody else's is only named.
struct StepRow: View {
    let step: HomeList.Step
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let owner = step.owner {
                BulletDot()
                SealText(text: "\(owner): \(step.text)")
            } else {
                TickButton(done: step.done, toggle: toggle)
                Text(InlineMarkdown.styled(step.text))
                    .font(Theme.docBody)
                    .lineSpacing(Theme.docLineSpacing)
                    .foregroundStyle(step.done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .strikethrough(step.done, color: .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Rows and buttons

/// A row of the list under the pointer: a wash a little wider than the
/// column, so the text in it stays on the column's edge.
struct ListRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.vertical, 9)
                .padding(.horizontal, 12)
                .background(hovering || configuration.isPressed ? Theme.hover : .clear,
                            in: RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .onHover { hovering = $0 }
                .padding(.horizontal, -12)
        }
    }
}

extension View {
    /// The pointing hand over a button, as Yarem wants it. macOS 14 has no
    /// way to ask for it that holds, and keeps the arrow.
    @ViewBuilder
    func handOverButton(_ on: Bool = true) -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(on ? .link : nil)
        } else {
            self
        }
    }
}

/// A small dip under the click, for the buttons that are filled.
struct PressDip: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The one green button on every screen: whatever comes next.
struct NextButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .bold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 16)
            .frame(height: Theme.barHeight - 14)
            .background(hovering ? Theme.accentHover : Theme.accent, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressDip())
        .onHover { hovering = $0 }
        .handOverButton()
        .animation(.easeOut(duration: 0.12), value: hovering)
        .fixedSize()
    }
}

/// A word that does something, set in the text around it: "Try again",
/// "Not now". Under the pointer a quiet one darkens, a green one gets a line.
struct WordButtonStyle: ButtonStyle {
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        Word(configuration: configuration, quiet: quiet)
    }

    private struct Word: View {
        let configuration: Configuration
        let quiet: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let lit = hovering && isEnabled
            configuration.label
                .font(Theme.bodyMedium)
                .foregroundStyle(!quiet ? AnyShapeStyle(Theme.accent)
                                 : lit ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .underline(lit && !quiet)
                .opacity(configuration.isPressed ? 0.6 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .handOverButton(isEnabled)
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

extension ButtonStyle where Self == WordButtonStyle {
    static var word: WordButtonStyle { WordButtonStyle() }
    static var quietWord: WordButtonStyle { WordButtonStyle(quiet: true) }
}

/// A way to narrow what is listed: says what is chosen, in the accent once
/// something is.
struct NarrowMenu<Extra: View>: View {
    let any: String
    let choices: [String]
    @Binding var chosen: String?
    /// What can be done with the chosen one, under the choices.
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        Menu {
            Toggle(any, isOn: Binding(get: { chosen == nil }, set: { _ in chosen = nil }))
            Divider()
            ForEach(choices, id: \.self) { choice in
                Toggle(choice, isOn: Binding(get: { chosen == choice }, set: { chosen = $0 ? choice : nil }))
            }
            if chosen != nil { extra() }
        } label: {
            HStack(spacing: 4) {
                Text(chosen ?? any)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(Theme.body)
            .foregroundStyle(chosen == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(chosen.map { "\(any), \($0)" } ?? any)
    }
}

extension NarrowMenu where Extra == EmptyView {
    init(any: String, choices: [String], chosen: Binding<String?>) {
        self.init(any: any, choices: choices, chosen: chosen) { EmptyView() }
    }
}

// MARK: - The toolbar's switch

/// The two halves of a place, at the top of the window.
struct PageSwitch<Tab: Hashable>: View {
    let tabs: [(Tab, String)]
    @Binding var selection: Tab

    var body: some View {
        Picker("Show", selection: $selection) {
            ForEach(tabs, id: \.0) { tab in Text(tab.1).tag(tab.0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

extension View {
    /// Seal's pages name themselves at the top of the column, so the toolbar
    /// says nothing about the window.
    @ViewBuilder
    func withoutWindowTitle() -> some View {
        if #available(macOS 15.0, *) {
            toolbar(removing: .title)
        } else {
            navigationTitle("")
        }
    }
}

// MARK: - Shared odds and ends

extension NSPasteboard {
    /// The clipboard. A demo run and the tests have one of their own: the
    /// Mac's belongs to whoever is using it.
    static let seal = DemoMode.isStaged || LocalScribeApp.isRunningTests ? NSPasteboard(name: .init("SealDemo")) : .general
}

func copyToPasteboard(_ text: String) {
    NSPasteboard.seal.clearContents()
    NSPasteboard.seal.setString(text, forType: .string)
}

/// The cursor in the app's own small fields, in the accent, as it is in the
/// notes and in the Ask bar. `.tint` could do that too, but it colours
/// selected words along with the cursor, and light words on lime can't be read.
@MainActor
enum Cursor {
    private static var watching: NSObjectProtocol?

    static func watch() {
        guard watching == nil else { return }
        watching = NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    guard let editor = note.object as? NSTextView, editor.isFieldEditor else { return }
                    editor.insertionPointColor = NSColor(Theme.accent)
                }
            }
    }
}

/// Puts the cursor in the text field it stands behind as soon as both are in
/// the window. For a field in the toolbar, which `@FocusState` doesn't reach.
struct TakesCursor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The field arrives in the same pass, so look once that is over.
            DispatchQueue.main.async { [weak self] in
                var around: NSView? = self
                while let view = around {
                    if let field = Self.field(in: view) { self?.window?.makeFirstResponder(field); return }
                    around = view.superview
                }
            }
        }

        private static func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
    }
}

/// Stands behind something on a scrolling page and says how much of the page
/// is left below, each time somebody scrolls it. A page that grows, or that
/// Seal moves itself, is not somebody scrolling, and SwiftUI's own measuring
/// can't tell the two apart.
struct ScrolledByHand: NSViewRepresentable {
    let left: (CGFloat) -> Void

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.left = left }

    final class Watcher: NSView {
        var left: (CGFloat) -> Void = { _ in }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let page = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                                   name: NSScrollView.didLiveScrollNotification, object: page)
        }

        @objc private func scrolled(_ note: Notification) {
            guard let page = note.object as? NSScrollView, let document = page.documentView else { return }
            left(document.frame.height + page.contentInsets.bottom - page.contentView.bounds.maxY)
        }
    }
}
