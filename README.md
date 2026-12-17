<p align="center">
  <img src="docs/brand/hero.png" alt="Annotate. Mark the moment." width="100%">
</p>

<h1 align="center">Annotate</h1>

<p align="center"><b>Mark the moment.</b><br>
Draw on your screen in a meeting. Annotate records the screen with the meeting audio,<br>
and saves each drawing as a timestamped moment that you and your agents can find again.</p>

<p align="center">
  <a href="docs/guide/README.md">User guide</a> ·
  <a href="docs/cli.md">CLI</a> ·
  <a href="docs/session-format.md">Session format</a> ·
  <a href="docs/privacy.md">Privacy</a> ·
  <a href="docs/guide/troubleshooting.md">Troubleshooting</a>
</p>

---

> **Status: early build.** The menu bar app (ink, hotkey, wheel, bar), onboarding, settings, capture, the on-device transcript and the agent tools are merged.
> Drive sync and the meeting review page are in review. See [`docs/workstreams.md`](docs/workstreams.md).

## Screenshots

Onboarding takes less than a minute. Drawing comes first, because it needs no permission.

<table>
  <tr>
    <td><img src="docs/guide/images/onboarding-1-draw.png" alt="Onboarding step 1: draw something" width="400"></td>
    <td><img src="docs/guide/images/onboarding-2-hotkey.png" alt="Onboarding step 2: your hotkey" width="400"></td>
  </tr>
  <tr>
    <td><img src="docs/guide/images/onboarding-3-screen_recording.png" alt="Onboarding step 3: allow Screen Recording" width="400"></td>
    <td><img src="docs/guide/images/onboarding-6-meet_tip.png" alt="Onboarding step 6: share your entire screen in Meet" width="400"></td>
  </tr>
</table>

Settings: hotkey, wheel hold, ink fade time, color and width.

<p><img src="docs/guide/images/settings-general-dark.png" alt="Settings, General pane" width="400"></p>

These images are rendered by the app's own SwiftUI views in CI (`.github/workflows/onboarding-snapshots.yml`). Captures of ink on screen, the floating bar, the wheel and the sessions window follow from a real Mac.

## Why

In a call you circle a number and say "this one". Ten minutes later nobody can find that moment.
The recording has it somewhere. The screenshot has no time. The transcript has no picture.

Annotate puts all of them on one clock.

## What it does

| | |
| --- | --- |
| **Draw** | Pencil, eraser, undo, redo, clear all. Nothing else. One hotkey, ⌃⌥A. Hold it for a wheel. |
| **Fade** | All ink fades 60 s after your last stroke. One timer, so nothing disappears mid-thought. Undo brings it back. |
| **Record** | The screen, the meeting audio and your microphone, Three audio tracks: the mix, the others, you. Your disk first. |
| **Moments** | Each burst of drawing saves a screenshot at the last pen-up, the strokes, and the words spoken around it. |
| **One clock** | Every file name is a UTC time. Screenshot time minus recording time is the offset into the video. |
| **Sync** | The session folder goes to Google Drive. |
| **Review** | Double-click `review.html` in a session folder. Watch the meeting, jump to each moment, read who said what. No install, no account, no server. *(Planned)* |
| **Agents** | `SESSION.md` gives the whole meeting as text with image links. A model reads it without the video. |

Pen on is always obvious: a pen cursor, a thin coral glow at the screen edge, and a filled menu bar icon.
Every interaction responds in less than 300 ms. Most respond in one display frame.

## Install

The app requires **macOS 26** or later. The session commands of the CLI also build on Linux.

| Way | Status |
| --- | --- |
| Download `Annotate.app` from the [Releases](https://github.com/JavierTSalas/annotate/releases) page | Planned |
| Build from source | Available (CLI) |

Build from source:

```sh
git clone https://github.com/JavierTSalas/annotate.git
cd annotate
swift build -c release
swift test
```

Run the tests in parallel. `fast` runs only the tests of the changed targets, for every change. `full` runs every test, before a merge to main:

```sh
scripts/test.sh fast        # tests of the targets that the branch changes
scripts/test.sh full        # every test
ANNOTATE_TEST_JOBS=2 scripts/test.sh full   # fewer processes when other builds run
```

The CLI is at `.build/release/annotate`. Put it in your PATH:

```sh
ln -sf "$PWD/.build/release/annotate" /usr/local/bin/annotate
```

The full steps, including the first-launch permissions, are in [Install](docs/guide/install.md).

## Quick start (60 s)

1. **Open Annotate.** Onboarding starts in the playground. Draw something. No permission is needed yet.
2. **Press ⌃⌥A.** The pen goes live. Draw over any app. Press Esc to stop.
3. **Hold ⌃⌥A.** The wheel opens at the cursor: Pencil, Eraser, Undo, Redo, Clear all. Flick and release.
4. **Click Record** in the menu bar or the floating bar. Allow Screen Recording and Microphone once.
5. **In Google Meet, share "Entire screen".** A tab or window share hides your ink from the others.
6. **Stop.** Open the session folder. Open `SESSION.md`. Each moment has its screenshot, its video offset and what was said.

You can try the session format today, with no screen and no permissions:

```sh
annotate simulate --out /tmp/sessions --title "Weekly sync"
annotate sessions list --root /tmp/sessions
annotate sessions show "/tmp/sessions/<folder>"
```

## The session folder

```text
~/Movies/Annotate/
  2026-12-17T04-48-59Z weekly-sync/
    SESSION.md                                 the timeline as text: moments, words, image links
    session.json                               the manifest
    events.jsonl                               append-only log, written during the meeting
    recording_2026-12-17T04-49-00.120Z.mp4     video, audio tracks: 1 mix, 2 others, 3 me
    review.html                                the meeting page: video, timeline, transcript, moments (planned)
    transcript.md                              who said what, in UTC
    moments/2026-12-17T04-49-06.720Z.png       the screen with your ink, at the last pen-up
    moments/2026-12-17T04-49-06.720Z.json      the strokes of that moment
```

Find a moment in the video with subtraction:

```text
04:49:06.720  moment
04:49:00.120  recording start
-------------
00:00:06.600  video offset
```

`SESSION.md` already prints that offset for each moment. [`Examples/`](Examples) has a complete folder.
[`docs/session-format.md`](docs/session-format.md) is the contract.

## Documentation

| Page | For |
| --- | --- |
| [User guide](docs/guide/README.md) | Drawing, the wheel, expiry, moments, recording, whiteboard, playground, Drive, Meet |
| [CLI reference](docs/cli.md) | Every `annotate` command and option |
| [Session format](docs/session-format.md) | The folder, file names, JSON fields, time rules |
| [Meeting review](docs/guide/review.md) | The local meeting page, and how a teammate opens it |
| [Privacy](docs/privacy.md) | What is recorded, where it is stored, what leaves your Mac |
| [Troubleshooting](docs/guide/troubleshooting.md) | Permissions, the monthly prompt, missing audio |
| [Brand](docs/brand/README.md) | Mark, color, type, motion |
| [Workstreams](docs/workstreams.md) | How the build is split. For contributors. |

## Project layout

| Path | Contents |
| --- | --- |
| `Sources/AnnotateCore` | The rules: ink, undo, expiry, moments, UTC names, session folder, transcript merge. Portable Swift, tested on macOS and Linux. |
| `Sources/annotate` | The CLI |
| `Sources/AnnotateApp` | The macOS menu bar app |
| `Sources/AnnotateCapture` | Screen and audio recording |
| `Sources/AnnotateSpeech` | On-device transcript |
| `Sources/AnnotateDrive` | Google Drive sync |
| `Brand/` | Icon, menu bar glyphs, tokens |
| `docs/` | Guide, CLI, session format, spikes |

## License

To be decided by the owner. Dependencies are MIT, Apache 2.0 or BSD only. No GPL or AGPL code.
