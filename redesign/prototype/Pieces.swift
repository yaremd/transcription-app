// The parts every screen is made of: one column, one row, one bar.
// Colours and the reading type come from the app's own Sources/Theme.swift.

import SwiftUI

enum Metrics {
    /// The one column, everywhere.
    static let measure = Theme.docMeasure
    static let margin: CGFloat = 28
    /// The quiet strip at the column's left that says when, or who.
    static let lead: CGFloat = 64
    static let barHeight: CGFloat = 50
    /// As wide as the column and its hover wash, so text never shows beside it.
    static let barWidth = Theme.docMeasure + 24
}

enum Face {
    static let title = Font.system(size: 26, weight: .semibold)
    static let reading = Theme.docBody
    static let readingMedium = Theme.docBodyMedium
    static let heading = Theme.docHeading
    static let small = Font.system(size: 13)
    static let smallMedium = Font.system(size: 13, weight: .medium)
}

// MARK: - The column

struct PageHeader: View {
    let title: String
    var meta: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Face.title)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let meta {
                Text(meta)
                    .font(Face.small)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Seal's words: a step quieter than yours.
struct SealText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Face.reading)
            .lineSpacing(Theme.docLineSpacing)
            .foregroundStyle(Theme.inkAI)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SealBullet: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: "•")
                .font(Face.reading)
                .foregroundStyle(Theme.inkAI.opacity(0.7))
                .frame(width: 26, alignment: .leading)
                .padding(.leading, 5)
                .frame(width: 26, alignment: .leading)
            SealText(text: text)
        }
    }
}

/// A thing to do. Yours has a circle to tick; someone else's is only named.
struct StepRow: View {
    let step: Step
    let done: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let owner = step.owner {
                Text(verbatim: "•")
                    .font(Face.reading)
                    .foregroundStyle(Theme.inkAI.opacity(0.7))
                    .padding(.leading, 5)
                    .frame(width: 26, alignment: .leading)
                SealText(text: "\(owner): \(step.text.prefix(1).lowercased())\(step.text.dropFirst())")
            } else {
                Button(action: toggle) {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(done ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 26, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(done ? "Mark as not done" : "Mark as done")
                Text(step.text)
                    .font(Face.reading)
                    .lineSpacing(Theme.docLineSpacing)
                    .foregroundStyle(done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .strikethrough(done, color: .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - The bar

/// The one green button on every screen: whatever comes next.
struct NextButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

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
            .frame(height: Metrics.barHeight - 14)
            .background(Theme.accent, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressDip())
    }
}

struct PressDip: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Home: only this.
struct RecordButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 11))
                Text("Record")
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 26)
            .frame(height: Metrics.barHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(Theme.accent).interactive(), in: .capsule)
        .keyboardShortcut("n", modifiers: .command)
        .help("Start recording (⌘N)")
    }
}

/// Home, with the calendar's next meeting about to start: the same button,
/// and what it will be called.
struct SoonBar: View {
    let meeting: Meeting
    let action: () -> Void

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                Text("Starts in 2 min")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.inkAI)
            }
            NextButton(title: "Record", symbol: "circle.fill", action: action)
        }
        .padding(.leading, 22)
        .padding(.trailing, 7)
        .frame(height: Metrics.barHeight)
        .glassEffect(.regular, in: .capsule)
    }
}

/// The dot and the time. It is also the pause button.
struct ClockButton: View {
    let clock: String
    let still: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(Theme.red.opacity(0.22))
                    .frame(width: 16, height: 16)
                    .opacity(hovering ? 0 : 1)
                Circle()
                    .fill(Theme.red)
                    .frame(width: 8, height: 8)
                    .opacity(hovering ? 0 : 1)
                Image(systemName: "pause.fill")
                    .font(.system(size: 11))
                    .opacity(hovering ? 1 : 0)
            }
            .frame(width: 16, height: 16)
            Text(clock)
                .font(.system(size: 14, weight: .medium))
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        .onHover { hovering = !still && $0 }
        .help("Pause")
    }
}

struct LiveBar: View {
    @Bindable var stage: Stage

    var body: some View {
        HStack(spacing: 0) {
            ClockButton(clock: stage.clock, still: stage.still)
                .padding(.leading, 17)
            Rectangle()
                .fill(Theme.border)
                .frame(width: 1, height: 20)
                .padding(.horizontal, 14)
            TextField("Ask what you missed", text: $stage.question)
                .textFieldStyle(.plain)
                .font(Face.reading)
                .onSubmit(stage.ask)
            NextButton(title: "Stop", symbol: "stop.fill", action: stage.stop)
                .padding(.leading, 10)
                .padding(.trailing, 7)
        }
        .frame(height: Metrics.barHeight)
        .frame(maxWidth: Metrics.barWidth)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Recording, while you look at something else.
struct LiveElsewhereBar: View {
    @Bindable var stage: Stage

    var body: some View {
        HStack(spacing: 0) {
            ClockButton(clock: stage.clock, still: stage.still)
                .padding(.leading, 17)
            Rectangle()
                .fill(Theme.border)
                .frame(width: 1, height: 20)
                .padding(.horizontal, 14)
            Button {
                stage.place = .page
            } label: {
                Text(stage.meeting.title)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            NextButton(title: "Stop", symbol: "stop.fill", action: stage.stop)
                .padding(.leading, 18)
                .padding(.trailing, 7)
        }
        .frame(height: Metrics.barHeight)
        .glassEffect(.regular, in: .capsule)
    }
}

struct AskField: View {
    @Bindable var stage: Stage

    var body: some View {
        HStack(spacing: 0) {
            TextField("Ask about this meeting", text: $stage.question)
                .textFieldStyle(.plain)
                .font(Face.reading)
                .padding(.leading, 21)
                .onSubmit(stage.ask)
            Button(action: stage.ask) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(stage.question.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Theme.onAccent))
                    .frame(width: Metrics.barHeight - 14, height: Metrics.barHeight - 14)
                    .background(stage.question.isEmpty ? Theme.hover : Theme.accent, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(PressDip())
            .accessibilityLabel("Ask")
            .padding(.leading, 10)
            .padding(.trailing, 7)
        }
        .frame(height: Metrics.barHeight)
        .frame(maxWidth: Metrics.barWidth)
        .glassEffect(.regular, in: .capsule)
    }
}

/// The answer, resting on the bar it was asked in.
struct AnswerCard: View {
    let answer: Answer
    let addToNotes: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(answer.question)
                    .font(Face.readingMedium)
                    .foregroundStyle(.primary)
                Spacer(minLength: 16)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close the answer")
            }
            SealText(text: answer.text)
            HStack(spacing: 18) {
                Button("Add to notes", action: addToNotes)
                Button("Copy") {}
            }
            .buttonStyle(.plain)
            .font(Face.smallMedium)
            .foregroundStyle(Theme.accent)
            .padding(.top, 2)
        }
        .padding(.leading, 21)
        .padding(.trailing, 14)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .frame(maxWidth: Metrics.barWidth, alignment: .leading)
        .glassEffect(.regular.tint(Theme.background.opacity(0.86)), in: .rect(cornerRadius: 24))
    }
}

/// Always at the bottom, always in the same place.
struct SealBar: View {
    @Bindable var stage: Stage

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 10) {
                if stage.place == .page, let answer = stage.answer {
                    AnswerCard(answer: answer,
                               addToNotes: { stage.meeting.jots.append(answer.text); stage.answer = nil },
                               close: { stage.answer = nil })
                }
                if stage.place == .page {
                    switch stage.phase {
                    case .ahead: RecordButton(action: stage.record)
                    case .live: LiveBar(stage: stage)
                    case .writing, .saved: AskField(stage: stage)
                    }
                } else if stage.isLive {
                    LiveElsewhereBar(stage: stage)
                } else if stage.soon {
                    SoonBar(meeting: Sample.review, action: stage.record)
                } else {
                    RecordButton(action: stage.record)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
    }
}
