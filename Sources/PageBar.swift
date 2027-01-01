import SwiftUI

// The bar at the bottom of every page: always there, always in the same
// place, and holding the one green button that is the next step. What Seal
// has to say while you work comes up right above it.

/// Holds a page's bar, and anything resting on it.
struct BarStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        FloatingGlassGroup(spacing: 8) {
            VStack(spacing: 10) { content() }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
    }
}

/// The bar of the home page: Record, and when the calendar's next meeting is
/// about to start, Record with its name. While a meeting is being recorded,
/// the clock, its name as the way back to it, and Stop.
struct HomeBar: View {
    @ObservedObject var monitor: AudioMonitor
    let soon: UpcomingMeeting?
    let now: Date
    let record: (UpcomingMeeting?) -> Void
    let openLive: () -> Void

    var body: some View {
        BarStack {
            SessionNotices(monitor: monitor)
            if monitor.isRunning {
                LiveElsewhereBar(monitor: monitor, open: openLive)
            } else {
                FeedbackAsk()
                if let soon {
                    SoonBar(meeting: soon, now: now) { record(soon) }
                } else {
                    RecordButton { record(nil) }
                }
            }
        }
    }
}

// MARK: - Record

struct RecordButton: View {
    let action: () -> Void
    @State private var hovering = false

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
            .frame(height: Theme.barHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accentGlass(hovering ? Theme.accentHover : Theme.accent)
        .onHover { hovering = $0 }
        .handOverButton()
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Start recording (⌘N)")
    }
}

extension View {
    /// The accent as glass, for the one button that floats on its own.
    @ViewBuilder
    fileprivate func accentGlass(_ fill: Color) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(fill).interactive(), in: .capsule)
        } else {
            background(fill, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        }
    }
}

/// The calendar's next meeting is about to start: the same button, and what
/// the recording will be called.
private struct SoonBar: View {
    let meeting: UpcomingMeeting
    let now: Date
    let action: () -> Void

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(meeting.startsInWords(now))
                    .font(Theme.sub)
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkAI)
            }
            NextButton(title: "Record", symbol: "circle.fill", action: action)
                .help("Start recording this meeting")
        }
        .padding(.leading, 22)
        .padding(.trailing, 7)
        .frame(height: Theme.barHeight)
        .frame(maxWidth: 460)
        .fixedSize(horizontal: true, vertical: false)
        .floatingGlass(in: Capsule())
    }
}

// MARK: - Recording

/// The dot and the time. It is also the pause button, which it says when the
/// pointer is on it. The dot's halo moves with the room, so a glance tells
/// that Seal hears it.
struct ClockButton: View {
    @ObservedObject var monitor: AudioMonitor
    @State private var hovering = false

    var body: some View {
        let paused = monitor.isPaused
        Button { monitor.pauseResume() } label: {
            HStack(spacing: 9) {
                ZStack {
                    BreathingDot(levels: monitor.levels, active: !paused)
                        .opacity(hovering || paused ? 0 : 1)
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11))
                        .opacity(hovering || paused ? 1 : 0)
                }
                .frame(width: 16, height: 16)
                if paused {
                    Text("Paused")
                        .foregroundStyle(.secondary)
                } else if let start = monitor.recordingStart {
                    RecordingTimerLabel(start: start)
                }
            }
            .font(.system(size: 14, weight: .medium))
            .frame(height: Theme.barHeight - 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(paused ? "Go on recording" : "Pause")
        .accessibilityLabel(paused ? "Paused. Go on recording" : "Recording. Pause")
    }
}

/// The clock at the start of a bar, and the line that sets it apart.
struct BarClock: View {
    let monitor: AudioMonitor

    var body: some View {
        HStack(spacing: 0) {
            ClockButton(monitor: monitor)
                .padding(.leading, 10)
            Rectangle()
                .fill(Theme.border)
                .frame(width: 1, height: 20)
                .padding(.horizontal, 14)
        }
        .fixedSize()
    }
}

struct StopButton: View {
    let monitor: AudioMonitor

    var body: some View {
        NextButton(title: "Stop", symbol: "stop.fill") { monitor.stop() }
            .help("Stop, and write the notes (⇧⌘R)")
    }
}

/// Recording, while you look at something else.
struct LiveElsewhereBar: View {
    @ObservedObject var monitor: AudioMonitor
    let open: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            BarClock(monitor: monitor)
            Button(action: open) {
                Text(monitor.sessionTitle)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Go back to this meeting")
            StopButton(monitor: monitor)
                .padding(.leading, 18)
        }
        .padding(.horizontal, 7)
        .frame(height: Theme.barHeight)
        .frame(maxWidth: 460)
        .fixedSize(horizontal: true, vertical: false)
        .floatingGlass(in: Capsule())
    }
}

/// The elapsed recording time, ticking once a second next to the red dot: a
/// quiet, constant reassurance that capture is really happening. Wrapped in a
/// TimelineView so only these few digits redraw each second, never the page
/// around them. Wall-clock from the session's start, so it matches the
/// duration the finished meeting is saved with. Takes its size and colour
/// from where it stands.
struct RecordingTimerLabel: View {
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            Text(Self.format(context.date.timeIntervalSince(start)))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
    }

    static func format(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%d:%02d", m, s)
    }
}

/// The recording dot: steady red, with a soft halo that swells with whatever
/// is loudest, you or the call, so a glance says the room is being heard.
/// Paused, it goes grey and still; under Reduce Motion the halo holds still.
/// It observes the level meter itself, so only this dot redraws at the
/// meter's rate.
struct BreathingDot: View {
    @ObservedObject var levels: AudioLevels
    let active: Bool
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = active && !reduceMotion ? CGFloat(min(1, max(levels.mic, levels.system))) : 0.35
        ZStack {
            Circle()
                .fill(Theme.red.opacity(active ? 0.22 : 0))
                .frame(width: size * (1.6 + 0.8 * level), height: size * (1.6 + 0.8 * level))
            Circle()
                .fill(active ? Theme.red : Color.secondary)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.4, height: size * 2.4)
        .animation(.linear(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}

// MARK: - What Seal has to say

/// One sentence resting on the bar: something that just happened, something
/// under way, or something that went wrong and what to do about it.
struct BarNotice: View {
    enum Kind { case plain, busy, problem }

    let text: String
    var kind = Kind.plain
    /// One thing to do about it: "Undo", "Try again".
    var action: (title: String, perform: () -> Void)? = nil
    var close: (() -> Void)? = nil

    var body: some View {
        AtMost(width: 520) { line }
            .floatingGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), frosted: true)
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            switch kind {
            case .plain: EmptyView()
            case .busy:
                ProgressView()
                    .controlSize(.small)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
            case .problem:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.red)
                    .accessibilityLabel("Problem")
            }
            Text(text)
                .font(Theme.body)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let action {
                Button(action.title, action: action.perform)
                    .buttonStyle(.word)
                    .padding(.leading, 5)
            }
            if let close {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                .help("Close")
                .accessibilityLabel("Close")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, close == nil ? 16 : 10)
        .padding(.vertical, 9)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the recorder has to say: a problem and what to check, a model on its
/// way, or a word that something was done.
struct SessionNotices: View {
    @ObservedObject var monitor: AudioMonitor

    var body: some View {
        Group {
            if let error = monitor.errorMessage {
                BarNotice(text: error, kind: .problem) { monitor.errorMessage = nil }
            }
            if monitor.isRunning, !monitor.modelStatus.isEmpty {
                BarNotice(text: monitor.modelStatus, kind: .busy)
            } else if let notice = monitor.noticeMessage {
                BarNotice(text: notice)
            }
        }
        .transition(.opacity)
        .animation(.easeOut(duration: 0.2), value: monitor.noticeMessage)
    }
}

// MARK: - The one question

/// "How is Seal working for you?", asked once, after a few real meetings, and
/// gone after one click (see `Feedback`). Never while recording, and never in
/// a demo run.
struct FeedbackAsk: View {
    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var settings: AppSettings
    @AppStorage("feedbackAnswered") private var answered = false
    /// "Works well" was picked: the card stays to offer the email.
    @State private var thanking = false

    var body: some View {
        if thanking || Feedback.shouldAsk(meetings: store.meetings, answered: answered || DemoMode.isActive && !Self.staged,
                                          onboarded: settings.hasOnboarded, recording: false) {
            FeedbackCard(thanking: thanking, worksWell: {
                answered = true
                thanking = true
            }, somethingWrong: {
                answered = true
                NotificationCenter.default.post(name: .sealReportProblem, object: nil)
            }, writeEmail: {
                let environment = ProblemReport.Environment.current()
                DeveloperMail.compose(subject: Feedback.subject(environment), body: Feedback.note(environment))
                thanking = false
            }, close: {
                answered = true
                thanking = false
            })
        }
    }

    private static let staged = ProcessInfo.processInfo.environment["SEAL_DEMO_PAGE"] == "feedback"
}
