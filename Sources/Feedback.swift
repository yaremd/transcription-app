import AppKit
import SwiftUI

/// The one question Seal ever asks: is it working for you?
///
/// Seal has no telemetry, so silence tells the developer nothing — a person
/// whose recordings come out empty looks the same as one who is happy. This
/// asks once, after the third finished meeting, when there is something to
/// answer. Both answers lead to an email the person reads, edits and sends
/// from their own mail app; closing the card ends it for good, and nothing is
/// ever sent from here.
enum Feedback {

    /// Enough real meetings to have an opinion.
    static let meetingsBeforeAsking = 3
    /// Shorter than this is somebody trying the button, not a meeting.
    static let shortestMeeting: TimeInterval = 60

    /// Whether the card belongs on screen. Never in the middle of a meeting or
    /// the first run, and never again once it has been answered or closed.
    static func shouldAsk(meetings: [Meeting], answered: Bool,
                          onboarded: Bool, recording: Bool) -> Bool {
        guard !answered, onboarded, !recording else { return false }
        return meetings
            .filter { $0.duration >= shortestMeeting && !$0.lines.isEmpty }
            .count >= meetingsBeforeAsking
    }

    static func subject(_ env: ProblemReport.Environment) -> String {
        "Seal feedback (\(env.appVersion))"
    }

    /// The email "Works well" opens: a start to write from, and which Seal and
    /// macOS it came from. Nothing about any meeting.
    static func note(_ env: ProblemReport.Environment) -> String {
        """
        Seal works well for me.

        What I use it for:


        Seal \(env.appVersion) (\(env.build)) · \(env.system)
        """
    }
}

/// Mail to the developer, always through a compose window the person sends
/// from. Not a server — a mailbox, so feedback is a message from a person and
/// never a silent upload.
enum DeveloperMail {
    static let address = "yaremchukdima@gmail.com"

    /// `NSSharingService` is what lets an attachment ride along; a `mailto:`
    /// URL cannot carry one, so without a mail client configured this falls
    /// back to the text alone and returns false.
    @MainActor @discardableResult
    static func compose(subject: String, body: String, attachment: URL? = nil) -> Bool {
        var items: [Any] = [body]
        if let attachment { items.append(attachment) }
        if let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: items) {
            service.recipients = [address]
            service.subject = subject
            service.perform(withItems: items)
            return true
        }
        if let url = mailto(subject: subject, body: body) { NSWorkspace.shared.open(url) }
        return false
    }

    static func mailto(subject: String, body: String) -> URL? {
        var components = URLComponents(string: "mailto:\(address)")
        components?.queryItems = [URLQueryItem(name: "subject", value: subject),
                                  URLQueryItem(name: "body", value: body)]
        return components?.url
    }
}

/// The question, at the foot of the sidebar: beside the meetings, over
/// nothing, and gone after one click.
struct FeedbackCard: View {
    /// True once "Works well" was picked, while the card offers the email.
    let thanking: Bool
    let worksWell: () -> Void
    let somethingWrong: () -> Void
    let writeEmail: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(thanking ? "Good to hear" : "How is Seal working for you?")
                    .font(Theme.bodyMedium)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(thanking ? "Close" : "Close and don't ask again")
                .accessibilityLabel(thanking ? "Close" : "Close and don't ask again")
            }
            Text(thanking
                 ? "What do you use it for? A sentence helps decide what comes next."
                 : "Seal can't see how it's going. Nothing is sent unless you send it.")
                .font(Theme.meta)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if thanking {
                Button("Write an email…", action: writeEmail)
                    .buttonStyle(.linearQuietCompact)
                    .help("Opens an email you can read and change before you send it")
            } else {
                // Side by side where the sidebar is wide enough, stacked where
                // it isn't: a clipped answer is no answer.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { answers }
                    VStack(alignment: .leading, spacing: 6) { answers }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfacePanel()
        .padding(10)
    }

    @ViewBuilder
    private var answers: some View {
        Button("Works well", action: worksWell)
            .buttonStyle(.linearQuietCompact)
            .fixedSize()
        Button("Something's wrong…", action: somethingWrong)
            .buttonStyle(.linearQuietCompact)
            .fixedSize()
    }
}

/// Help → Report a problem… A report used to start only from a finished
/// meeting's Share menu, which is no use to somebody whose meeting never
/// finished. Seal ships no help book, so this replaces the empty Seal Help.
struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Report a problem…") {
                if RootView.onScreen > 0 {
                    NotificationCenter.default.post(name: .sealReportProblem, object: nil)
                } else {
                    ReportProblemPresenter.waiting = true
                    openWindow(id: LocalScribeApp.mainWindowID)
                }
            }
        }
    }
}

/// Puts the report sheet over the library window, whether the Help menu or the
/// feedback card asked for it.
struct ReportProblemPresenter: ViewModifier {
    /// Asked for while no window was open; the window that opens shows it.
    static var waiting = false

    @Binding var isPresented: Bool
    @EnvironmentObject private var store: MeetingStore

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .sealReportProblem)) { _ in
                isPresented = true
            }
            .onAppear {
                guard Self.waiting else { return }
                Self.waiting = false
                isPresented = true
            }
            .sheet(isPresented: $isPresented) {
                ReportProblemView().environmentObject(store)
            }
    }
}

extension Notification.Name {
    /// Help → Report a problem…
    static let sealReportProblem = Notification.Name("SealReportProblem")
}
