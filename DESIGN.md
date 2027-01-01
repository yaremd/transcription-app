# Seal design system (macOS, SwiftUI)

One list, one page, one green button. That is the whole app: the list of meetings, or one meeting, and at the
bottom of either a bar that holds the next step. There is no sidebar and no side panel, so there is one place to
be and one way back. `Place` (Library.swift) names the places, `RootView` shows one of them.

Every token lives in `Sources/Theme.swift`. Use tokens, never raw colors or ad-hoc fonts. All colors adapt to
light and dark inside `Theme.dynamic`, with no `colorScheme` checks at call sites.

## Colors (light / dark)
- `background` #FCFDFB / #0C0F0E, the page and the window. `surface` #FFFFFF / #161A18, raised: a card, a chip.
  `inset` #F7F9F6 / #0F1312, sunken: a box to type in. `sidebar` #F6F8F4 / #0F1211, only the list in the template
  editor. Neutrals carry a faint green bias so they sit under the accent instead of fighting it.
- `border` 9 to 10% ink, `divider` 6 to 7%, `hover` 4.5 to 6%.
- `accent` forest #14513C / lime #D3F36B, the one saturated color, shared with the website: the green button, your
  own name in a transcript, words that do something. It **inverts** across appearances rather than lightening,
  because a mid-green can't be told from `green` under red-green color blindness.
- `onAccent` #FFFFFF / #0E1512. **Always** use it on an accent fill, never `.white`, which disappears on lime.
- `selection` #14513C / #2B8260, for what macOS draws itself: list selection, `.tint(…)`, toggle tracks, the tabs in
  Settings. The system puts white on these, so it stays dark enough for white and light enough to be read as text
  on the dark Settings window. Keep `AccentColor.colorset` equal to it.
  Rule of thumb: **we** draw the foreground, use `accent`; **macOS** draws it, use `selection`.
- `green` #2A8128 / #58B24C (heard, done), `red` #DC3E42 / #EB5757 (the recording dot, a problem, destructive),
  `amber` #BF7A18 / #E2A336 (stars, cautions).
- `inkAI` #676B66 / #9EA39D, words the model wrote. Your words are ink (`.primary`). The difference is the whole
  point of a meeting's page: grey is Seal's reading of the meeting, ink is yours, and editing a grey line makes it
  ink (`NotesProvenance`). No badge, no icon. 5.3:1 in light, 7.4:1 in dark.
- `categoricalPalette`, six equal colors for things that only have to be told apart: tags and the voices of a call.

## Type (SF Pro, the system font only)
- A page is a document: `docTitle` 26 semibold, `docHeading` 15 semibold, `docBody` 15 with `docLineSpacing` 5, on a
  column of `docMeasure` 640 (about 70 characters). 13 is Apple's *interface* size and reads as a form.
- Around it: `title` 15 semibold (sheets), `body` 13, `bodyMedium`, `sub` 12, `meta` 11. `SectionLabel` is 12
  medium, secondary, in sentence case.
- Seal never shrinks text to make it quieter. A line steps back by color (`.secondary`, `inkAI`), and nothing you are
  meant to read goes below `.secondary`.

## The page
`Page` (PagePieces.swift) is every screen: one centred column that scrolls under the toolbar at the top and under the
bar at the bottom.
- `pageMargin` 28 at the window's edges. The first `pageLead` 64 of the column says *when* or *who*: a row's time, a
  line's speaker. Text starts at the same place on every page.
- The toolbar: the way back at the left, one switch in the middle (`PageSwitch`: Meetings and To do, Notes and
  Transcript), and at the right only what this page needs. It has no background of its own; `ToolbarFade` takes the
  text away before it reaches the buttons.
- The bar: `barHeight` 50, `barWidth` 664, always in the same place (`BarStack`). It is the only glass on the page
  besides what rests on it.
- The narrowest window is 560 wide, and every page works there.

## The green button
`NextButton`, a filled capsule, and there is exactly one on every screen: Record, then Stop, then send the question.
Everything else is a word (`.word` in the accent, `.quietWord` in grey), a row, or in a menu. If a screen seems to
need two green buttons, one of them isn't the next step.

## The places
- **Home** (`HomePage`): meetings by day, newest first, with what is still ahead today on top of today. A row is a time,
  a name, and one line to know it by (`ListRow`); it opens on a click, and its right-click menu files or deletes it.
  To do is the other half: every open step of yours, under its meeting. The magnifier (⌘F) turns the list into the
  answers, with the line that matched, and folders, people and tags narrow it (`NarrowMenu`). `HomeList` works out
  all of it and draws nothing, so it is tested directly.
  A recording made elsewhere (Voice Memos) is dropped anywhere on the window, or opened with ⌘O, and becomes a meeting
  on the day it was recorded (`AudioImport`).
- **A meeting ahead**: its name, when and who, and a page to type what you want to bring up. It becomes the top of the
  notes.
- **The live page** (`LivePage`): a page to type on. What was said is on the other half, and keeps up with the talk
  until somebody scrolls up to read (`ScrolledByHand`). Before the first words it says whether Seal can hear you and
  the call (`HearingYou`), because a meeting where only one arrives has to be found out about here.
- **A saved meeting** (`MeetingPage`): your lines, what Seal wrote, next steps, in one column. Everything is typed where it
  is read; there is no Edit and no Save. Work the model does lives in `MeetingJobs`, beside the library, so leaving the
  page neither stops it nor loses it.
- **The first time** (`FirstRunPage`): one page with the two things macOS has to allow. Recording doesn't wait for it.

## Components
- Your lines: `YourLines`, `TitleField` and next steps are all `LineText`, one AppKit line that behaves as part of one
  text: Return starts another, Delete at the start joins it to the line above, the arrows cross lines, a pasted list
  comes in as lines. "- " makes a dot and "[] " a step, as typed; a star comes from ⇧⌘H (NoteLines.swift, `NoteMark`). The time of a line shows on hover and
  leads to that moment of the conversation.
- Seal's notes: `NotesText`, one text view. The marks ("## ", "- ") are drawn, never shown as characters.
- Next steps: `StepRow` and `TickButton`. Yours has a circle; somebody else's begins with their name and has a dot.
- Transcript: `TranscriptColumn`. Who at the left, words beside it, slides where they were shown, stars in the margin.
  Click a name to change it.
- The bar while asking: `AskBar`. Typed text is a question and the answer rests on the bar (`AnswerCard`); "/" lists what
  else the meeting can do (`AskBarAction`), all of which is also in a menu; a file can be dropped or pasted. ⌘J puts
  the cursor there. Nothing else ever does, so the cursor stays in the notes.
- While recording the bar starts with the clock (`ClockButton`: `BreathingDot`, the time, click to pause) and ends with Stop.
- What Seal has to say is one sentence resting on the bar (`BarNotice`): it happened, it is under way, or it went wrong and
  here is what to do. Never a banner at the top, never a badge.
- Menus: Share holds the ways a meeting leaves Seal, "…" everything used less than once a meeting (PageMenus.swift).
- Sheets are for Settings-like things only (templates, the problem report): a title, fields under `SectionLabel`s, and
  capsule buttons (`.linearPrimaryCompact`, `.linearQuietCompact`), one of them green.
- Glass: `.floatingGlass(in:)` for what floats over the page, `frosted: true` when it is read and not glanced at;
  `surface` with a hairline and a soft shadow before macOS 26. Nothing else is glass.
- Chips: `TagChip`, a capsule with the tag's dot, only while tags are being changed.
- The seal (`LiveSeal`): the first page, an empty library, and in place of a spinner while the notes are written. It is
  alive, looks at the pointer and answers a click. The edge tab has pictures of it. Nowhere else on a page with work on it.
- Edge tab: `EdgeTabView` in an `EdgeTabPanel` (borderless, non-activating) — shown while a recording runs
  and Seal isn't in front. Folded, a 44pt tab with the seal peeking out of the screen's edge —
  its fur rippling while somebody talks, asleep while paused, mirrored on the left, its body cut off by the
  edge — and the recording dot off its head. After the pointer rests 0.3s (not on contact, so
  crossing to another screen leaves it folded) it slides out, laid out from the edge outwards: the seal and
  the time, then the quick actions — pause, stop, snap, star. No note box: notes are typed on the page. The
  open width is measured off the face itself (`openWidth`), so it fits its contents and grows a digit at a
  time. The seal is the handle in both states: a click opens Seal, a press that travels drags the tab
  (folded or open). The panel grows before the face opens and shrinks after it folds, so nothing draws
  outside the window. Dropped, it settles on the nearer side of the screen it is dropped on — never a side
  another display sits against, so it doesn't hang in the seam between two screens; screen, side and height
  persist (`edgeTabScreen`, `edgeTabSide`, `edgeTabHeight`). Never folds while dragged, never opens while
  pressed.
- Caught slides: `SlideCatcher` (an actor) watches the call's window only — a call app's biggest window, or a
  browser window titled like a meeting, never the rest of the screen — as a 320pt thumbnail every 1.5s,
  reduced to a 64 × 36 grey `Thumbprint`. `SettleWatch` learns the cells that keep changing (video tiles) and
  leaves them out, so a picture counts as settled once the rest holds still for two glances (~3s) after a
  change. A settled, unread picture is captured in full and read (at most every 8s); it is kept only if its
  content lines — the call app's top and bottom bars left out — read like content (two lines of three
  words, or one of five, not name labels) and a third of their words weren't in the last three kept. At most
  one every 20s, 150 a meeting. Filed like a snap with `caught: true` ("· CAUGHT" on its transcript row); a
  hand snap counts as caught. On by default (`catchSlides`, Settings → Recording → While you record); the
  first catch says so once (`slideCatchIntroduced`). Never in a demo run.
- Seal's own stars: `AutoStar` — phrase cues in English and Ukrainian, no model call, run on every committed
  utterance: your first name from the call's side (as typed, whole word; in the other alphabet, the stem with
  Ukrainian case endings — "Дмитре", "Дмитра"), a decision ("we decided", "let's go with", "домовились"), or a
  task (an explicit "action item"/"дедлайн", or an ask or a commitment with a deadline — "by Friday", "до
  п'ятниці"; a bare "tomorrow" only with a direct ask). Filed as a "☆ Reason: “quote”" note (`NoteMark.flagged`):
  an outlined amber star and quieter text, below the user's filled ★; clicking the star keeps it as the
  user's own. The notes model reads both as IMPORTANT. One of a kind per 90s, none within 20s of another
  star, 40 a meeting (`autoStars`, on by default).
- The one question: `FeedbackCard`, resting on the home page's bar, asked once after the third finished meeting
  (`Feedback.shouldAsk`), never while recording. Any click ends it for good.

## Rules
- Radii: capsule for buttons, bars and chips; 8 for fields and wells; 14 for a card in the page; 18 to 24 for what rests
  on the bar.
- Spacing: 6, 8, 10, 12, 14, 16, 18, 24, 28.
- Motion: ease-out, 0.12 to 0.2 seconds, for hover, press and things that come and go. Nothing decorative, nothing that
  loops except the recording dot and the seal, which moves only in the window in front. Honor Reduce Motion.
- A line of text never sits on a control: lay it beside, or let it scroll away first.
- Every button answers the pointer: a green one lightens to `accentHover`, a quiet word darkens to ink, a green word
  gets a line under it. The pointer turns into the hand over them (`handOverButton`, macOS 15 and up).
- Hover may show more (the time of a line, an empty circle for a new step), but its place is always kept, and whatever
  it does can also be reached from a menu.
- Icon buttons have a `.help` and a label for VoiceOver.
- Copy: sentence case everywhere, short, concrete, no em dashes. A button says what happens. "…" on what asks first.
- Permissions are asked for on a click, never before, and the page says why in one line.
- Pro gating: everything is free (`Monetization.enabled = false`). The gates stay in the code behind that switch.

## Looking at it without a person
A debug build started with `SEAL_DEMO_CONTAINER` runs on a library of its own and touches nothing of yours, and
`SEAL_DEMO_STEPS` names a file of clicks, keys and pictures for it to work through (`DemoDriver`). Look at every change in
light and dark, at 880 and at 560 wide, and at twice the size before calling it done.
