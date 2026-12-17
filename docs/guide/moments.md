# Moments

**Available** in AnnotateCore, the session format and the CLI. In the app: **planned**.

A moment is one burst of drawing. You draw, you pause, Annotate saves the moment.

## What starts and ends a moment

- Your first pen-down starts a moment.
- Each pen-up extends it.
- A pause of 2.5 s with no new stroke closes it.

A handwritten word is many strokes. It still makes one moment.

## What a moment saves

| Item | Where |
| --- | --- |
| A screenshot of the screen with your ink, at the last pen-up | `moments/<time>.png` |
| The strokes, as points from 0 to 1 | `moments/<time>.json` and `session.json` |
| The UTC time of the first pen-down and the last pen-up | `session.json` |
| The offset into the recording, when one runs | `video_offset_ms` |
| The words spoken from 20 s before to 5 s after | `said_around`, after the transcript |

`<time>` is the UTC time of the last pen-up, for example `2026-12-17T04-49-06.720Z`.

Moments work without a recording. Then the video offset is empty.
Playground saves no moments. Whiteboard saves them with `mode: whiteboard`.

## Find a moment

### In SESSION.md

Open `SESSION.md` in the session folder. Each moment has a heading with its time and video offset:

```text
### 1. 04:49:06Z · video 00:00:06

![Moment 1](moments/2026-12-17T04-49-06.720Z.png)

- Video offset: 00:00:06.600 (6600 ms) in `recording_2026-12-17T04-49-00.120Z.mp4`
- Ink: 3 strokes in the top right (x 58-83%, y 22-40%)
- Said around this moment:
  - [04:49:01Z] others: Can you show where the forecast changed?
  - [04:49:03Z] me: Yes. This number in the top right is the one that worries me.
```

Open the recording in QuickTime and go to the offset.

### With the CLI

```sh
annotate sessions list
annotate sessions show "~/Movies/Annotate/2026-12-17T04-48-59Z weekly-sync"
annotate sessions show "~/Movies/Annotate/2026-12-17T04-48-59Z weekly-sync" --format json
```

`annotate moments` and `annotate transcript --from T --to T` are **planned**. See [CLI](../cli.md).

### By hand

The file names are UTC times. Subtract:

```text
moment     2026-12-17T04-49-06.720Z.png
recording  recording_2026-12-17T04-49-00.120Z.mp4
offset     6.600 s
```

## For agents

An agent reads `SESSION.md` alone and gets the full timeline as text with image links.
For structured data it reads `session.json` and `transcript.json`. The fields are in [session format](../session-format.md).
