# H · Floe: implementation plan

The chosen direction for Seal's redesign (founder's pick, 24 Nov 2026). This file is the handoff from design to build.

- **Design:** canvas page "H · Floe" at https://claude.ai/artifact/GpQ6kpiC2FSiPQ5Zh4Rky3 (private). Its boards are photographs of the native prototype below, six screens in light and in dark, plus a board of close-ups.
- **The reference is the prototype:** `redesign/prototype/`, a small SwiftUI program that draws the six screens with the system's own Liquid Glass and SF Symbols. Read its code for exact values; it is the design, the canvas only shows it.
  - `FloeProto.swift` is the kit: `Palette.light` / `.dark`, type sizes, `Chrome` (where the window's furniture sits), the mark, `FloeScene`, and every control.
  - `Screens.swift` lays out the six screens. `App.swift` is the window.
  - `build.sh`, then `run.sh` to look at it (arrows change the screen, D switches light and dark), `shoot-all.sh` to photograph it, `crops.sh` for close-ups, `export.sh` for the canvas and `redesign/previews/native/`.
- **Screens:** first run, home, all meetings, during a meeting, notes after a meeting, ask with sources.

The prototype is a picture: fixed at 1280 x 800, placed by hand, nothing recorded or stored. Do not copy its layout code into the app; copy its values and its rules.

## The idea in one paragraph

A calm, solid page with big type. One sentence on home says what is waiting on you. The pup lives on an ice floe at the bottom of the window and is the status: asleep when nothing is listening, awake during a meeting, holding the notes afterwards, holding the shield on first run. One glass capsule does everything: search, ask, start, pause, stop. Glass is used only for the capsule, the top buttons, the suggested actions and the two sheets (meeting list, transcript and Ask). Nothing is painted in to make the glass look glassy; the water under the capsule gives it colour.

## Tokens

The exact values are `Palette.light` and `Palette.dark` in `redesign/prototype/FloeProto.swift`. The main ones:

| | Light | Dark |
|---|---|---|
| Page | `#F9FBFC` → `#EAF1F4` (top to bottom) | `#050B10` → `#0A1B24` |
| Ink (you wrote it) | `#0C1B22` | `#F7FBFC` |
| Soft ink (Seal wrote it) | `#33464E` | `#B8C8CD` |
| Secondary text | `#45565E` | `#9FB2B8` |
| Hairline | ink at 9% | white at 10% |
| Well (quiet fills) | ink at 6% | white at 10% |
| Water | `#D4E6ED` → `#BAD4DF` | `#154354` → `#0B2835` |
| Ice edge | `#FFFFFF` band + thin `rgba(140,178,194,.6)` line | `#C3D8E0` band |
| Lime (main action, due chips, status) | `#D3F36B`, text on it `#1D3A08` | `#D3F36B`, text on it `#0A1A14` |
| Time chip | `#0F5F68` on teal 11%; cited: white on `#0F5F68` | lime on lime 14%; cited: `#0A1A14` on lime |
| Voices | you = ink, call = `#1F7FA8` | you = lime, call = `#8FD0F2` |
| Recording dot | `#E8402E` | `#FF5A46` |

- **Type:** SF Pro only. Title 44 to 46 pt, weight 700, tracking about -1.4 pt. Lead paragraph 20 pt with 6 pt extra line spacing. Lists 15.5 to 17 pt. Meta 13 to 13.5 pt.
- **Shapes:** capsule 60 pt high; glass buttons 36 pt high; follow-up chips 34 pt; list rows and quote cards radius 12.
- **Window furniture (`Chrome`):** a unified toolbar's title bar, so the traffic lights sit on a centre line 26 pt down and the window's corner is about 26 pt. Top buttons are centred on that line and sit 8 pt from the edge. Sheets sit 8 pt inside the window with an 18 pt corner (26 minus 8, so the corners are concentric). The capsule's top is 82 pt above the bottom edge.

## Glass and icons

- **Real glass only.** The capsule is `glassEffect(.regular.interactive(), in: Capsule())`. Top buttons and suggested actions are `.buttonStyle(.glass)`, grouped in a `GlassEffectContainer`. The two sheets are `glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))`. In the app, go through the existing `floatingGlass(in:frosted:)` in `Sources/Theme.swift`, which already falls back to a material on macOS 14 and 15. Where a top button can be a real toolbar item, make it one: the system then draws the glass.
- **No glass on glass.** Controls inside a sheet are plain: wells, a neutral two-part switch (`Segmented`), text. The system's segmented picker is not used there because it fills its selection with the accent colour.
- **Lime is for the main action and for status.** Nothing else is coloured. The recording dot is the only red.
- **Every icon is an SF Symbol**, never a font glyph: `sidebar.left`, `waveform`, `square.and.arrow.up`, `chevron.left`, `envelope`, `scissors`, `arrow.down.doc`, `paperclip`, `record.circle.fill`, `pause.fill`, `stop.fill`, `star` / `star.fill`, `circle`, `1.circle.fill`, `checkmark.circle.fill`, `lock.fill`, `moon.zzz.fill`, `magnifyingglass`, `checklist`, `folder`, `gearshape`, `xmark`, `arrow.turn.down.right`.
- **The mark:** the full cut (whiskers) above 20 pt, the small cut at 20 pt and below, as `Brand/BRAND.md` says. The app's `SealMark` has only the full cut today; the small cut's geometry is in the prototype's `SealMark(small:)` and in `Brand/gen-seal-mark.swift`.

## How the scene behaves

- **The water never moves.** The bay is one big circle centred on the window; pages and sheets slide over it. Only the floe drifts to where there is room: centre on home and during a meeting, right of the capsule on the notes page.
- **The pup stands in front of the ice edge**, with its head above it. The floe itself sits fully in the water, never across the edge.
- **The status line** ("Asleep. Nothing is listening." / "Awake. Listening on this Mac only.") sits on the pup's own axis, between the floe and the capsule, with a small symbol. It was moved there because beside the floe the ice edge cut through it.
- **No reflection** under the floe; it read as a smudge.
- **When a sheet opens, the page moves over as it is.** It keeps its 680 pt measure and centres itself in what is left; nothing is redrawn smaller and nothing is dimmed. The list of meetings is 380 pt wide on the left and holds the traffic lights; the companion (Transcript and Ask) is 350 pt wide on the right. With the companion open, the Transcript button and the suggested actions step aside, Share stays.
- **An answer lights up its sources.** Time chips the answer cites turn solid on the page as well as in the sheet.

## Build order

Each phase can ship on its own. Audio, transcription, models and storage are not touched.

1. **Foundation.** New palette and type in `Theme.swift` (and `AccentColor` in the asset catalog, which AppKit reads separately). A reusable `FloeScene` view: water bay, floe, pup; pup state asleep / awake / notes / shield; position centre / right. Add the shield and sitting pup to the asset catalog (sleeping, listening and notes are already there). The small cut of the mark. Restyle the capsule in `AskBar.swift`. No behaviour change.
2. **Home.** Replace `WelcomeView` in `RootView.swift` with the home screen: the sentence built from open action items, a link to the last meeting, the status line, the capsule with Start. Meeting list hidden by default and opened from "All meetings".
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

- **Meeting list:** the prototype shows the floating glass sheet. The cheaper start is the native sidebar, hidden by default. Suggested: native first if time is short, sheet as drawn otherwise.
- **Pup on the notes page:** on by default or off by default.
- **Default appearance:** follow the Mac's setting.
- **Other window sizes.** Only 1280 x 800 is drawn. Decide the smallest window, and what gives way first when it is narrow (suggested: the pup, then the suggested actions).

## Checking the work

Per phase: Debug and Release builds, the test suite, and window screenshots in light and dark through the demo hooks, then the founder tries the Debug build.

System glass shows its highlights and refraction only in the window that really has the focus; behind other windows macOS draws it flat and greys the traffic lights, in every app. So a screenshot that is meant to judge glass has to be taken while the app is active (the prototype does this, and takes the focus back if it loses it). Capture the app's own window by its id, never a region of the screen.

## Not yet verified

- The prototype was built against the macOS 26 SDK and photographed on this Mac, which runs macOS 27. How the same code looks on macOS 26, and the material fallback on 14 and 15, were not checked.
- Reduce Transparency, Increase Contrast, Reduce Motion and the macOS 27 clear-to-tinted glass slider were not exercised.
- The macOS 27 facts noted earlier (sidebars edge to edge again, smaller window corners) came from summaries of Apple's guidelines and reviews. What was measured here: a window with a unified toolbar has traffic lights centred 26 pt down and a corner of about 26 pt.
- Nothing in the prototype is interactive beyond the system's own hover and press on glass. Transitions between screens are not designed yet.
