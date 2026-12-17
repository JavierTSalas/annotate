# Annotate

**Mark the moment.** Draw on your screen in a meeting. Annotate records the screen with the meeting audio and saves each drawing as a timestamped moment that an agent can read.

> Status: foundation. The core rules, the session format and the CLI work and are tested. The macOS app, capture, transcript and Drive sync are in progress. See [`docs/workstreams.md`](docs/workstreams.md).

## What it does

- **Draw.** Pencil, eraser, undo, redo, clear all. One hotkey. A wheel when you hold it.
- **Fade.** All ink fades 60 s after your last stroke. The time is configurable.
- **Record.** The screen, the meeting audio and your microphone, on your disk first.
- **Moments.** Each burst of drawing saves a screenshot, the strokes and the words spoken around it.
- **One clock.** Each file name carries a UTC time. Screenshot time minus recording time is the offset into the video.
- **Sync.** The session folder goes to Google Drive.

## The session folder

```text
2026-12-17T04-48-59Z weekly-sync/
  SESSION.md                                 timeline as text
  session.json                               manifest
  recording_2026-12-17T04-49-00.120Z.mp4     video and two audio tracks
  transcript.md                              who said what, in UTC
  moments/2026-12-17T04-49-06.720Z.png       the screen with your ink
```

[`Examples/`](Examples) has a complete folder. [`docs/session-format.md`](docs/session-format.md) is the contract.

## Try the CLI

Requirements: Swift 6. The session commands run on macOS and Linux.

```sh
swift build
swift run annotate simulate --out /tmp/sessions --title "Weekly sync"
swift run annotate sessions list --root /tmp/sessions
swift run annotate sessions show "/tmp/sessions/<folder>"
swift run annotate sessions verify "/tmp/sessions/<folder>"
swift run annotate sessions rebuild "/tmp/sessions/<folder>"
swift test
```

`simulate` writes a synthetic session through the real engine. It needs no screen and no permissions.

## Layout

| Path | Contents |
| --- | --- |
| `Sources/AnnotateCore` | The rules: ink, undo, expiry, moments, UTC names, session folder, transcript merge. Portable. |
| `Sources/annotate` | The CLI |
| `Sources/AnnotateApp` | The macOS menu bar app |
| `Sources/AnnotateCapture` | Screen and audio recording |
| `Sources/AnnotateSpeech` | On-device transcript |
| `Sources/AnnotateDrive` | Google Drive sync |
| `docs/` | Session format, workstreams, spike results |

## Requirements for the app

macOS 26 or later.
