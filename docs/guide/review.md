# Meeting review

**Planned.** A thread builds it now. The design is in [workstreams, section K](../workstreams.md#k-meeting-review).

Each session folder gets one page, `review.html`. It shows the whole meeting on one screen. It needs no install, no account and no internet.

## Open a session

Double-click `review.html` in the session folder. It opens in Safari or Chrome.

| Part | What it shows |
| --- | --- |
| Header | Title, date, length, and the talk share of `me` and `others` |
| Video | The recording, with speed control |
| Timeline | One lane for each speaker, and a marker for each moment. Hover a marker to see the screenshot. Click to jump. |
| Transcript | Follows the video. Click a line to jump. Search the words. |
| Moments | A card for each moment: screenshot, time, place of the ink, words around it. Click to jump. **Copy** gives the moment as Markdown for an agent. |

Keys: Space plays and pauses. J, K and L go back, pause and forward. The arrows step.

The page works without a recording (moments only) and without a transcript.

## Link to a point

| Link | Opens at |
| --- | --- |
| `review.html#t=194.3` | 194.3 s into the video |
| `review.html#moment=2026-12-17T04-49-06.720Z` | That moment |

## Share with a teammate

1. Sync the session to a shared Google Drive folder. See [Google Drive](drive.md).
2. Your teammate opens the folder with Google Drive for desktop on their Mac.
3. They double-click `review.html`.

The page reads only the files next to it. It sends nothing anywhere.

## All sessions

```sh
annotate review
```

This opens a library of every session, newest first, with search across the transcripts. It runs on `127.0.0.1` only. Point `sessions_root` at a shared Drive folder to browse the team's sessions.

Open one session:

```sh
annotate review "~/Movies/Annotate/<session>" --port 8765
```

Write the page again, for example after a transcript arrives:

```sh
annotate sessions render "~/Movies/Annotate/<session>"
```
