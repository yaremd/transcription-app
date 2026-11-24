# H · Floe: implementation plan

The chosen direction for Seal's redesign (founder's pick, 24 Nov 2026). This file is the handoff from design to build.

- **Design:** canvas page "H · Floe" at https://claude.ai/artifact/GpQ6kpiC2FSiPQ5Zh4Rky3 (private).
- **Sources:** `redesign/canvas/project/H-*.dc.html` (inline styles carry the exact values). Previews: `redesign/previews/H-*.png`.
- **Screens:** first run, home, all meetings, during a meeting, notes after a meeting, ask with sources.

## The idea in one paragraph

A calm, solid page with big type. One sentence on home says what is waiting on you. The pup lives on an ice floe at the bottom of the window and is the status: asleep when nothing is listening, awake during a meeting, holding the notes afterwards, holding the shield on first run. One glass capsule does everything: search, ask, start, pause, stop. Glass is used only for the capsule, the top buttons, the suggestion chips and the two sheets (meeting list, transcript/Ask). Nothing is painted in to make the glass look glassy; the water under the capsule gives it colour.

## Tokens

| | Light | Dark |
|---|---|---|
| Page | `#F9FBFC` → `#EAF1F4` (top to bottom) | `#050B10` → `#0A1B24` |
| Ink (you wrote it) | `#0C1B22` | `#F7FBFC` |
| Soft ink (Seal wrote it) | `#33464E` | `#B8C8CD` |
| Secondary text | `#45565E` | `#9FB2B8` |
| Hairline | ink at 9% | white at 10% |
| Water | `#D4E6ED` → `#BAD4DF` | `#154354` → `#0B2835` |
| Ice edge | `#FFFFFF` + thin `rgba(140,178,194,.6)` line | `#C3D8E0` |
| Lime (main action, due chips) | `#D3F36B`, text on it `#1D3A08` | `#D3F36B`, text on it `#0A1A14` |
| Time chip | `#0F5F68` on teal 11% | `#0A1A14` on lime |
| Voices | you = ink, call = sky | you = lime, call = `#8FD0F2` |
| Recording dot | `#E8402E` | `#FF5A46` |

- **Type:** SF Pro only. Title 44–46 pt, weight 700, tracking −0.034 em. Lead paragraph 19–20 pt at 1.48. Lists 15.5–17 pt. Meta 13–13.5 pt.
- **Shapes:** capsule 60 pt high (radius 30); glass buttons 36 pt (radius 18); chips 34 pt; sheets radius 26, inset 14 pt from the window edge.
- **Glass:** use the existing `floatingGlass(in:frosted:)` in `Sources/Theme.swift` (Liquid Glass on macOS 26 and later, material fallback on 14 and 15). Must stay readable with Reduce Transparency on and at both ends of the macOS 27 clear-to-tinted slider.

## Build order

Each phase can ship on its own. Audio, transcription, models and storage are not touched.

1. **Foundation.** New palette and type in `Theme.swift` (and `AccentColor` in the asset catalog, which AppKit reads separately). A reusable `FloeScene` view: water bay, floe, pup, reflection; pup state asleep / awake / notes / shield; position centre / left / right. Add the shield and sitting pup to the asset catalog (sleeping, listening and notes are already there). Restyle the capsule in `AskBar.swift`. No behaviour change.
2. **Home.** Replace `WelcomeView` in `RootView.swift` with the home screen: the sentence built from open action items, a link to the last meeting, the capsule with Start. Meeting list hidden by default and opened from "All meetings".
3. **Notes page.** `MeetingDetailView.swift` and `MeetingPageLayout.swift`: single column, "Sealed today at…" line, big title, lead paragraph, Decisions and Next steps side by side, time chips that open the transcript at that moment. The companion column becomes a floating sheet. Three suggested actions above the capsule, taken from the existing "/" actions.
4. **Live page.** `RecordingView.swift` and `RecordingChip.swift`: the capsule is the recorder (time, pause, Stop and save). Pup awake. Two water lines driven by the level meters that already exist (you and the call). Last spoken line as a quiet caption. With Reduce Motion the lines hold still.
5. **First run.** `OnboardingView.swift`: three steps with the real permission prompts and the model download progress, replacing today's single page of text.
6. **Separate, later.** Asking across all meetings is a new capability, not a restyle. Until it exists the home capsule searches and starts. Ideas K · Globe and L · Perch are parked on the canvas.

## Rules to keep

- Nothing loops. The scene is still when idle; movement comes only from real audio levels and from state changes.
- The pup never covers content. On the notes page it drifts to the side, and a setting can hide it.
- Everything stays on the Mac, no telemetry, macOS 14 and later still supported.
- Sentence case, short concrete copy, no em dashes in the interface.

## Decisions still open

- **Meeting list:** start with the native sidebar hidden by default (cheap; macOS 27 draws it edge to edge), or build the floating glass sheet as drawn (more work). Suggested: native first, sheet later.
- **Pup on the notes page:** on by default or off by default.
- **Default appearance:** follow the Mac's setting.

## Checking the work

Per phase: Debug and Release builds, the test suite, and window screenshots in light and dark through the demo hooks, then the founder tries the Debug build.

## Not yet verified

- The macOS 27 facts used here (sidebars edge to edge, the glass slider, smaller window corners) come from summaries of Apple's guidelines and reviews. Check them on this Mac while building.
- The boards were checked by rendering the files locally, not inside the canvas page.
