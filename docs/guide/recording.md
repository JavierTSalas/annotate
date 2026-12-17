# Record

**In review** (pull request 2) as `annotate capture record`. The Record button in the app is **planned**.

## Start and stop

- **App (planned):** click **Record** in the menu bar or on the floating bar. Click again to stop.
- **CLI (in review):**

```sh
annotate capture record --seconds 600 --title "Weekly sync"
```

Ctrl-C stops early and keeps the recording.

While you record, the menu bar shows a coral dot and a timer: `● 12:34`.
Pen and Recording are separate. You can draw without recording, and record without drawing.

## What is recorded

| Track | Source | Speaker in the transcript |
| --- | --- | --- |
| Video | One display, HEVC, 30 fps, long edge up to 2560 px | |
| Audio track 1 | The mix of both sides. Players, the review page and the Drive preview play this track. | none |
| Audio track 2 | System audio: the other people in the call | `others` |
| Audio track 3 | Your microphone | `me` |

- Your ink is in the video. The floating bar and the wheel are not.
- Sounds from Annotate itself are not in the recording.
- Each audio buffer is converted to 48 kHz, so AirPods and other Bluetooth devices do not break the track.
- Size: up to about 3.5 GB per hour at 2560 × 1440. The measured figure is pending (spike 1).

There is no pause. Stop, then start again. The new recording gets its own UTC name in the same session.

## Crash safety

The recording is a fragmented MP4. A fragment reaches the disk every 2 s.
If Annotate or the Mac stops, the file plays up to the last fragment.

To repair the session after a crash:

```sh
annotate sessions rebuild "~/Movies/Annotate/<session>"
annotate sessions verify "~/Movies/Annotate/<session>"
```

## The transcript

**Planned.**

- After you stop, Annotate transcribes tracks 2 and 3 on your Mac with Apple SpeechAnalyzer. Nothing goes to a server.
- One hour of audio takes about 2 to 5 minutes. It runs at low priority.
- The result is `transcript.json` and `transcript.md`. Each moment then gets the words spoken around it.
- With speakers, your microphone also hears the call. Annotate drops microphone lines that repeat a system line. Headphones still give a cleaner result.
- The CLI command is `annotate transcribe SESSION`.

## Where the files go

`~/Movies/Annotate/<UTC start> <title>/`. Change the folder in [Settings](settings.md).
