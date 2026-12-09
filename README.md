# Seal — private AI meeting notes for Mac

**[sealformac.com](https://sealformac.com/)** · [Download for Mac (free)](https://github.com/yaremd/transcription-app/releases/latest/download/Seal.dmg)

Seal records your meetings, transcribes both sides of the call, and writes the
notes — entirely on your Mac. No bot joins the call, nothing goes to a cloud,
and there is no account. It works with the Wi-Fi off.

- **Live, on-device transcription** with Whisper large-v3 turbo, in English and Ukrainian
- **AI meeting notes on your Mac** — summary, decisions, next steps and action items, written by a local model (Qwen 2.5 on MLX)
- **No meeting bot** — Seal listens from your own Mac, so it works with Zoom, Google Meet, Teams and other call apps
- **Speaker separation** — the notes say who said what
- **Ask the meeting** — questions answered from the transcript, during the call or months later
- **Your files** — export to Markdown, PDF, Word, SRT or VTT; search every meeting by meaning
- **Free** — every feature, no subscription, no meeting limits

Requires macOS 14 or later; on-device notes need an Apple-silicon Mac. The
speech and notes models (about 3–6 GB) download once on first use.

## Privacy

Seal has no server to send your meetings to and no analytics in the app.
[Every network connection the app makes](https://sealformac.com/privacy/) is
listed so you can check it with any network monitor.

## Compared with

- [Seal vs Granola](https://sealformac.com/granola-alternative/)
- [Seal vs Otter.ai](https://sealformac.com/otter-ai-alternative/)
- [Seal vs Fathom](https://sealformac.com/fathom-alternative/)
- [Seal vs Fireflies](https://sealformac.com/fireflies-alternative/)
- [AI meeting notes without a bot in the call](https://sealformac.com/meeting-notes-without-bots/)
- [Local, offline meeting notes on Mac](https://sealformac.com/local-meeting-notes-mac/)

## Building

The Xcode project is generated from `project.yml` with XcodeGen. Release
packaging lives in `scripts/`. The website is the static `docs/` folder,
served by GitHub Pages.

Source-available; see [LICENSE](LICENSE).
