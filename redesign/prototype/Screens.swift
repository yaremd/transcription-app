// H · Floe design prototype: the six screens.
//
// Everything is placed by hand in the window's own 1280 x 800 points, because
// this is a picture of the design and not the app. Tokens, the mark, the pup's
// scene and the controls are in FloeProto.swift.

import SwiftUI

// MARK: - Home

struct HomeContent: View {
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Friday 13 November").font(Type.meta).foregroundStyle(p.secondary)
            Text("Two things are waiting on you.")
                .font(Type.title()).tracking(-1.5).foregroundStyle(p.ink)
                .padding(.top, 8)
            VStack(spacing: 0) {
                ActionRow(text: "Send legal the one-page summary of what stays on the device", due: "by Thursday")
                ActionRow(text: "Share two follow-up template examples with Marcus", due: nil, divider: false)
            }
            .padding(.top, 24)
            HStack(spacing: 8) {
                Text("Last meeting").foregroundStyle(p.secondary)
                Text("Support pilot review with Northwind").fontWeight(.semibold).foregroundStyle(p.ink)
                Text("11:00").foregroundStyle(p.secondary)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(p.secondary)
            }
            .font(.system(size: 14))
            .padding(.top, 18)
        }
        .frame(width: 680, alignment: .leading)
    }
}

struct HomeScreen: View {
    /// With the list of meetings open, the page gives up its left 388 points.
    var list = false
    @Environment(\.palette) private var p

    var body: some View {
        // The page centres itself in whatever the list leaves.
        let centre: CGFloat = list ? 834 : 640
        ZStack(alignment: .topLeading) {
            FloeScene(pup: .asleep, floeX: centre)
            HomeContent().offset(x: centre - 340, y: 84)
            StatusLine(symbol: "moon.zzz.fill", text: "Asleep. Nothing is listening.")
                .frame(width: 480)
                .offset(x: centre - 240, y: Chrome.captionTop)

            if !list {
                GlassPill(title: "All meetings", symbol: "sidebar.left")
                    .frame(width: 1280 - Chrome.inset, alignment: .trailing)
                    .offset(y: Chrome.buttonTop)
            }

            GlassCapsule(width: 640) {
                MarkView(size: 40, color: p.isDark ? p.lime : p.ink).padding(.leading, 10)
                Text("Search or ask across your meetings")
                    .font(.system(size: 16)).foregroundStyle(p.secondary)
                Spacer(minLength: 8)
                PrimaryButton(title: "Start a meeting", symbol: "record.circle.fill").padding(.trailing, 8)
            }
            .frame(width: 800)
            .offset(x: centre - 400, y: Chrome.capsuleTop)

            if list {
                MeetingsSheet().offset(x: Chrome.inset, y: Chrome.inset)
            }
        }
    }
}

// MARK: - During a meeting

struct NoteLine<Content: View>: View {
    var time: String
    @ViewBuilder var content: () -> Content
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(time)
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(p.secondary)
                .frame(width: 44, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .font(.system(size: 18))
    }
}

struct LiveScreen: View {
    @Environment(\.palette) private var p

    var body: some View {
        ZStack(alignment: .topLeading) {
            FloeScene(pup: .awake, pupWidth: 208, pupSink: 30, voices: true)

            VStack(alignment: .leading, spacing: 0) {
                Text("Friday 13 November · started 11:00").font(Type.meta).foregroundStyle(p.secondary)
                Text("Support pilot review with Northwind")
                    .font(Type.title(40)).tracking(-1.2).foregroundStyle(p.ink)
                    .padding(.top, 8)
                VStack(alignment: .leading, spacing: 12) {
                    NoteLine(time: "11:00") { Text("support 70% daily, great").foregroundStyle(p.ink) }
                    NoteLine(time: "11:01") {
                        Image(systemName: "star").font(.system(size: 15)).foregroundStyle(p.star)
                        Text("Decision: “Let's keep the rollout to support for now.”").foregroundStyle(p.soft)
                    }
                    NoteLine(time: "11:03") {
                        Image(systemName: "star.fill").font(.system(size: 15)).foregroundStyle(p.star)
                        Text("legal one-pager by Thu").foregroundStyle(p.ink)
                    }
                    NoteLine(time: "11:12") { Text("Type a note").foregroundStyle(p.secondary.opacity(0.7)) }
                }
                .padding(.top, 28)
            }
            .frame(width: 680, alignment: .leading)
            .offset(x: 300, y: 84)

            // What is being said right now, above the pup that is hearing it.
            Text("\(Text("Marcus").fontWeight(.semibold).foregroundStyle(p.them))  …and people want the follow-up drafted before they hang up.")
                .foregroundStyle(p.soft)
                .font(.system(size: 19))
                .frame(width: 1280)
                .offset(y: 452)

            StatusLine(symbol: "lock.fill", text: "Awake. Listening on this Mac only.")
                .frame(width: 1280)
                .offset(y: Chrome.captionTop)

            GlassPill(title: "Transcript", symbol: "waveform")
                .frame(width: 1280 - Chrome.inset, alignment: .trailing)
                .offset(y: Chrome.buttonTop)

            GlassCapsule(width: 640) {
                Circle().fill(p.record).frame(width: 10, height: 10)
                    .shadow(color: p.record.opacity(0.7), radius: 6)
                    .padding(.leading, 22)
                Text("12:48").font(.system(size: 17, weight: .semibold).monospacedDigit()).foregroundStyle(p.ink)
                Text("Ask what was said").font(.system(size: 16)).foregroundStyle(p.secondary)
                Spacer(minLength: 8)
                Button {} label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(p.ink)
                        .frame(width: 44, height: 44)
                        .background(p.well, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pause")
                Button {} label: {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill").font(.system(size: 12, weight: .semibold))
                        Text("Stop and save").font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(p.isDark ? hex(0x0C1B22) : .white)
                    .padding(.horizontal, 20)
                    .frame(height: 44)
                    .background(p.isDark ? hex(0xF2F7F8) : hex(0x0C1B22), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 8)
            }
            .frame(width: 1280)
            .offset(y: Chrome.capsuleTop)
        }
    }
}

// MARK: - Notes after a meeting

struct NotesBody: View {
    /// An answer in the companion is pointing at these moments.
    var cited = false
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                SealedLine(markColor: p.isDark ? p.lime : p.ink)
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Text("General notes").font(Type.meta)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(p.secondary)
            }
            Text("Support pilot review with Northwind")
                .font(Type.title(44)).tracking(-1.4).foregroundStyle(p.ink)
                .fixedSize()
                .padding(.top, 8)
            HStack(spacing: 10) {
                Avatars()
                Text("You, Dana and Marcus").font(.system(size: 14)).foregroundStyle(p.secondary)
            }
            .padding(.top, 14)
            Text("The support pilot landed well: about 70% of the support team now uses Seal every day. Sales adopted it more slowly, because their calls are short and the follow-up has to be ready before the call ends.")
                .font(.system(size: 20)).lineSpacing(6).foregroundStyle(p.soft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 20)
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 13) {
                    SectionLabel(text: "Decisions")
                    Decision(number: 1, text: "Roll out to support on 25 November, if IT signs off by Wednesday.", time: "11:14", active: cited)
                    Decision(number: 2, text: "Hold the sales rollout until follow-ups are ready within a minute.", time: "11:09", active: cited)
                }
                .frame(width: 320, alignment: .leading)
                VStack(alignment: .leading, spacing: 13) {
                    SectionLabel(text: "Next steps")
                    NextStep(owner: "You", text: "send legal the one-page summary by Thursday.")
                    NextStep(owner: "You", text: "share two follow-up templates with Marcus.")
                    NextStep(owner: "Dana", text: "confirms the date with the support leads.")
                }
                .frame(width: 320, alignment: .leading)
            }
            .padding(.top, 28)
        }
        .frame(width: 680, alignment: .leading)
    }
}

struct NotesScreen: View {
    /// With the companion sheet open, the page gives up its right 358 points.
    /// It is the same page, moved over: nothing on it is redrawn smaller.
    var companion = false
    @Environment(\.palette) private var p

    var body: some View {
        // The page centres itself in whatever the sheet leaves.
        let room: CGFloat = companion ? 922 : 1280
        ZStack(alignment: .topLeading) {
            // The pup keeps its place to the right of the capsule, and comes
            // closer when the sheet takes the far side.
            FloeScene(pup: .notes, floeX: companion ? 809 : 1093, floeY: 690,
                      floeWidth: companion ? 170 : 210, pupWidth: companion ? 118 : 146,
                      pupSink: companion ? 17 : 21)

            NotesBody(cited: companion).offset(x: (room - 680) / 2, y: 74)

            GlassRound(symbol: "chevron.left", label: "Back to home")
                .offset(x: Chrome.afterLights, y: Chrome.buttonTop)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    // The sheet has its own Transcript and Ask switch.
                    if !companion { GlassPill(title: "Transcript", symbol: "waveform") }
                    GlassPill(title: "Share", symbol: "square.and.arrow.up")
                }
            }
            .frame(width: companion ? room - 14 : room - Chrome.inset, alignment: .trailing)
            .offset(y: Chrome.buttonTop)

            if !companion {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        GlassPill(title: "Draft the follow-up", symbol: "envelope")
                        GlassPill(title: "Make it shorter", symbol: "scissors")
                        GlassPill(title: "Export as PDF", symbol: "arrow.down.doc")
                    }
                }
                .frame(width: room)
                .offset(y: 668)
            }

            GlassCapsule(width: companion ? 470 : 600) {
                MarkView(size: 40, color: p.isDark ? p.lime : p.ink).padding(.leading, 10)
                Text(companion ? "Ask a follow-up" : "Ask Seal about this meeting")
                    .font(.system(size: 16)).foregroundStyle(p.secondary)
                Spacer(minLength: 8)
                Image(systemName: "paperclip").font(.system(size: 16)).foregroundStyle(p.secondary)
                KeyHint(keys: "⌘J").padding(.trailing, 18)
            }
            .frame(width: room)
            .offset(y: Chrome.capsuleTop)

            if companion {
                AskSheet().offset(x: 922, y: Chrome.inset)
            }
        }
    }
}

// MARK: - Ask, with sources

struct Quote: View {
    var speaker: String
    var color: Color
    var time: String
    var text: String
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(speaker).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
                Text(time).font(.system(size: 12).monospacedDigit()).foregroundStyle(p.secondary)
            }
            Text(text).font(.system(size: 13.5)).lineSpacing(2.5).foregroundStyle(p.ink.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.isDark ? Color.black.opacity(0.22) : Color.white.opacity(0.72),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        // White on light glass needs an edge to be a card at all.
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(p.isDark ? Color.clear : hex(0x0C1B22, 0.08), lineWidth: 1))
    }
}

struct FollowUp: View {
    var text: String
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.turn.down.right").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(p.secondary)
            Text(text).font(.system(size: 13.5)).foregroundStyle(p.ink)
        }
        .padding(.horizontal, 13)
        .frame(height: 34)
        .background(p.well, in: Capsule())
    }
}

struct AskSheet: View {
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Segmented(options: ["Transcript", "Ask"], selected: 1)
                Spacer()
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(p.ink)
                    .frame(width: 30, height: 30)
                    .background(p.well, in: Circle())
                    .accessibilityLabel("Close")
            }

            Text("What did we agree about the rollout?")
                .font(.system(size: 14.5))
                .foregroundStyle(p.ink)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(p.well, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 22)

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Support goes first. The rollout is \(Text("25 November").fontWeight(.semibold)), as long as IT signs off on the install by Wednesday.")
                        .fixedSize(horizontal: false, vertical: true)
                    TimeChip(time: "11:14", active: true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sales waits until follow-up drafts are ready within a minute of the call.")
                        .fixedSize(horizontal: false, vertical: true)
                    TimeChip(time: "11:09", active: true)
                }
            }
            .font(.system(size: 15)).lineSpacing(3.5).foregroundStyle(p.ink)
            .padding(.top, 18)

            SectionLabel(text: "From the transcript").padding(.top, 22)
            VStack(spacing: 8) {
                Quote(speaker: "You", color: p.you, time: "11:14",
                      text: "“The twenty-fifth works, as long as IT signs off on the install by Wednesday.”")
                Quote(speaker: "Marcus", color: p.them, time: "11:09",
                      text: "“If the draft isn't ready a minute after the call, nobody goes back to it.”")
            }
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 7) {
                FollowUp(text: "Who owns the IT sign-off?")
                FollowUp(text: "Draft a note to Dana about the date")
            }
            .padding(.top, 18)

            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.system(size: 10))
                Text("Answered from this meeting only, on your Mac.").font(.system(size: 12.5))
            }
            .foregroundStyle(p.secondary)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(width: 350, height: 800 - Chrome.inset * 2, alignment: .topLeading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Chrome.panelCorner, style: .continuous))
    }
}

// MARK: - All meetings

struct MeetingRow: View {
    var title: String
    var gist: String
    var time: String
    var selected = false
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(p.ink).lineLimit(1)
                Spacer(minLength: 8)
                Text(time).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(p.secondary)
            }
            Text(gist).font(.system(size: 13)).foregroundStyle(p.secondary).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        // On light glass a white row disappears, so the selection is a tint of ink.
        .background(selected ? (p.isDark ? Color.white.opacity(0.14) : hex(0x0C1B22, 0.07)) : .clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct MeetingsSheet: View {
    @Environment(\.palette) private var p

    private func quickLink(_ title: String, _ symbol: String, count: String, lime: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 20)
            Text(title).font(.system(size: 14.5, weight: .medium))
            Spacer(minLength: 4)
            Text(count)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(lime ? p.onLime : p.secondary)
                .padding(.horizontal, lime ? 8 : 0).padding(.vertical, 1)
                .background(lime ? p.lime : .clear, in: Capsule())
        }
        .foregroundStyle(p.ink)
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The window's own three buttons sit at the left of this row; the
            // button that opened the list closes it from the right.
            HStack {
                Spacer()
                Image(systemName: "sidebar.left")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(p.secondary)
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("Close the list")
            }
            .frame(height: 28)

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium))
                Text("Search meetings").font(.system(size: 15))
                Spacer()
            }
            .foregroundStyle(p.secondary)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(p.well, in: Capsule())
            .padding(.top, 12)

            VStack(spacing: 0) {
                quickLink("Action items", "checklist", count: "2", lime: true)
                quickLink("Northwind", "folder", count: "2", lime: false)
            }
            .padding(.top, 10)

            SectionLabel(text: "Today").padding(.leading, 12).padding(.top, 14).padding(.bottom, 6)
            MeetingRow(title: "Support pilot review with Northwind",
                       gist: "The pilot landed well. Support goes first.", time: "11:00", selected: true)
            MeetingRow(title: "Design review: onboarding flow",
                       gist: "The two permission screens become one.", time: "09:15")
            SectionLabel(text: "Yesterday").padding(.leading, 12).padding(.top, 14).padding(.bottom, 6)
            MeetingRow(title: "1:1 with Priya", gist: "Priya takes over the research plan.", time: "16:00")
            MeetingRow(title: "Weekly product sync", gist: "Release notes are ready; the build ships Thursday.", time: "10:00")
            SectionLabel(text: "Earlier").padding(.leading, 12).padding(.top, 14).padding(.bottom, 6)
            MeetingRow(title: "Investor update prep", gist: "Lead with retention, then the pilot results.", time: "11 Nov")
            MeetingRow(title: "Hiring loop: product designer", gist: "Move the candidate to the research exercise.", time: "10 Nov")

            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Image(systemName: "gearshape").font(.system(size: 14))
                Text("Settings").font(.system(size: 13.5))
            }
            .foregroundStyle(p.secondary)
            .padding(.leading, 12)
        }
        .padding(.horizontal, 14).padding(.top, Chrome.barCentre - Chrome.inset - 14).padding(.bottom, 16)
        .frame(width: 380, height: 800 - Chrome.inset * 2, alignment: .topLeading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Chrome.panelCorner, style: .continuous))
    }
}

// MARK: - First run

struct SetupStep<Trailing: View>: View {
    var symbol: String
    var done = false
    var current = false
    var title: String
    var detail: String?
    var progress: Double?
    var divider = true
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Group {
                    if done {
                        Image(systemName: symbol).symbolRenderingMode(.palette).foregroundStyle(p.onLime, p.lime)
                    } else {
                        Image(systemName: symbol).foregroundStyle(current ? p.ink : p.secondary)
                    }
                }
                .font(.system(size: 28, weight: current ? .regular : .light))
                VStack(alignment: .leading, spacing: progress == nil ? 2 : 8) {
                    Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(p.ink)
                    if let detail {
                        Text(detail).font(.system(size: 14)).foregroundStyle(p.secondary)
                    }
                    if let progress {
                        ZStack(alignment: .leading) {
                            Capsule().fill(p.well).frame(width: 320, height: 6)
                            Capsule().fill(p.ink).frame(width: 320 * progress, height: 6)
                        }
                        .accessibilityLabel("Downloading")
                    }
                }
                Spacer(minLength: 12)
                trailing()
            }
            .frame(height: 68)
            if divider { Rectangle().fill(p.hairline).frame(height: 1) }
        }
    }
}

struct FirstRunScreen: View {
    @Environment(\.palette) private var p

    var body: some View {
        ZStack(alignment: .topLeading) {
            FloeScene(pup: .shield, floeX: 1064, floeY: 700, floeWidth: 250, pupWidth: 196, pupSink: 22)

            VStack(alignment: .leading, spacing: 0) {
                Text("Welcome to Seal · step 2 of 3").font(Type.meta).foregroundStyle(p.secondary)
                Text("What is said here stays here.")
                    .font(Type.title()).tracking(-1.5).foregroundStyle(p.ink)
                    .padding(.top, 8)
                Text("Seal listens, writes and answers on this Mac. Nothing is uploaded.")
                    .font(.system(size: 19)).foregroundStyle(p.secondary)
                    .padding(.top, 10)
                VStack(spacing: 0) {
                    SetupStep(symbol: "checkmark.circle.fill", done: true, title: "Your microphone",
                              detail: "So Seal can hear your side.") {
                        Text("Allowed").font(.system(size: 14)).foregroundStyle(p.secondary)
                    }
                    SetupStep(symbol: "2.circle", current: true, title: "The call's sound",
                              detail: "So Seal can hear the other side. macOS will ask once.") {
                        PrimaryButton(title: "Allow", symbol: nil)
                    }
                    SetupStep(symbol: "3.circle", title: "The notes model", detail: nil, progress: 0.5, divider: false) {
                        Text("1.2 of 2.4 GB · downloads once")
                            .font(.system(size: 14).monospacedDigit()).foregroundStyle(p.secondary)
                    }
                }
                .padding(.top, 28)
            }
            .frame(width: 680, alignment: .leading)
            .offset(x: 300, y: 84)

            GlassCapsule(width: 500) {
                MarkView(size: 40, color: p.isDark ? p.lime : p.ink).padding(.leading, 10)
                Text("This is where you will start meetings and ask Seal anything.")
                    .font(.system(size: 15)).foregroundStyle(p.soft)
                Spacer(minLength: 8)
            }
            .frame(width: 1280)
            .offset(y: Chrome.capsuleTop)
        }
    }
}

// MARK: - Glass lab

/// Not a design: the same capsule in each kind of system glass, over the pup,
/// to see what the material really does.
struct GlassLab: View {
    @Environment(\.palette) private var p

    private func row(_ name: String) -> some View {
        HStack(spacing: 12) {
            MarkView(size: 40, color: p.isDark ? p.lime : p.ink).padding(.leading, 10)
            Text(name).font(.system(size: 16)).foregroundStyle(p.secondary)
            Spacer(minLength: 8)
            PrimaryButton(title: "Start a meeting", symbol: "record.circle.fill").padding(.trailing, 8)
        }
        .frame(width: 640, height: 60)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            FloeScene(pup: .asleep, floeY: 520, floeWidth: 700, pupWidth: 520, pupSink: 60, bayTop: 150, voices: true)
            VStack(spacing: 30) {
                row("regular").glassEffect(.regular, in: Capsule())
                row("regular, interactive").glassEffect(.regular.interactive(), in: Capsule())
                row("clear").glassEffect(.clear, in: Capsule())
                row("clear, interactive").glassEffect(.clear.interactive(), in: Capsule())
                row("regular, lime tint").glassEffect(.regular.tint(p.lime.opacity(0.35)), in: Capsule())
            }
            .frame(width: 1280)
            .offset(y: 250)
        }
    }
}
