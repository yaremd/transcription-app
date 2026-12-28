# A simpler Seal

December 2026. This folder holds the clickable version the direction was judged
on, built with the app's own colours and type. The app has been rebuilt after
it since, on the same branch: `DESIGN.md` describes the result.

## The idea

One list, one page, one green button.

- **The list.** Meetings by day, with the next one from the calendar in the same
  list. The switch at the top goes to To do. The magnifier searches.
- **The page.** A meeting is one column of text. The switch at the top goes from
  Notes to Transcript. Your lines are in black, what Seal wrote is in grey.
- **The button.** The green one is always the next step: Record, then Stop, then
  send a question.

There is no sidebar and no side panel. Everything used less than once a meeting
sits in Share or in the "…" menu.

## Where things went

| Today | In the simple version |
| --- | --- |
| Sidebar | The list, which is the home page |
| Search field | The magnifier, or Cmd-F |
| Folders and tags | Filters in search; changed from the "…" menu on a meeting |
| Action Items page | To do |
| Next steps and Action items on a meeting | One list, Next steps |
| Add a note, Add an action item | Click in the page and type |
| Transcript panel | Transcript, next to Notes |
| Ask panel and Ask bar | The bar at the bottom; the answer opens above it |
| Paperclip and "/" commands | Drop or paste a file on the bar; "/" still works |
| Recording chip and its menu | The bar while recording: time (click to pause) and Stop |
| Star, screen picture, microphone, language | The "…" menu while recording |
| The time beside each of your notes | On hover |
| Seal's own stars in your notes | Marked in the transcript |
| Copy, PDF, Word, Markdown | Share |
| Rewrite, follow-up, speakers, delete | The "…" menu on a finished meeting |
| Welcome sheet | One page with two Allow buttons |
| Menu bar item, edge seal | The same, in plainer words |
| Settings, templates, problem report | The same content, in the new look |

## The other idea

A page a day (`DayPage`): Seal opens on today, with a note and to-dos on the day
and the meetings under them. It needs storage for a day, which Seal doesn't
have.

## Running it

    redesign/prototype/build.sh            build, a few seconds
    redesign/prototype/run.sh              click through it (D: light or dark)
    redesign/prototype/shoot.sh home live  photograph screens into .build/shots

Every meeting in it is invented, and it never records.

The window that `shoot.sh` photographs overrides private AppKit methods, so that
the picture shows an active window while another app is in front. That is for
pictures only and must never reach the app.
