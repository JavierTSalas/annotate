# Meeting review

Annotate shows each session as a review page, like a sales call page. It runs fully local. It needs no account, no internet server and no install.

## Open a session

Each session folder has two files for the page:

| File | What |
| --- | --- |
| `review.html` | The page. One file with inline CSS and JavaScript. It makes no network request. |
| `review-data.js` | The data of the session, as one JavaScript assignment. A `file://` page cannot read JSON, so the data is a script. |

Double-click `review.html`. It opens in Safari or Chrome. A teammate who syncs the shared Google Drive folder opens the file the same way.

`session.json` stays the source of truth. To make the two files again, run:

```sh
annotate sessions render "~/Movies/Annotate/2026-12-17T04-48-59Z weekly-sync"
```

Render again after the transcript arrives. The app will render each session when it finishes and when its transcript arrives.

## The page

- **Header:** title, date in your time zone, length, number of moments, talk share of Me and Others.
- **Player:** plays the recording with audio track 1, the mix. Speed 0.75× to 2×. Full screen.
- **Timeline:** one lane for Me and one for Others with their talk segments. A coral marker for each moment. Hover a marker to see its screenshot. Click anywhere to seek.
- **Transcript:** follows the playback. Click a line to play from it. If you scroll during playback, "Follow playback" brings it back. Moments show in the transcript at their time.
- **Search:** type in the transcript search. Matches are marked in the transcript and on the timeline. Enter goes to the next match, Shift-Enter to the one before.
- **Moments:** a card for each moment with the screenshot, the time, the place of the ink and the words around it. Click a card to play from the first pen-down. "Copy for agent" copies the moment as Markdown. "Copy link" copies a link to it.

### Keys

| Key | Action |
| --- | --- |
| Space or K | Play or pause |
| J / L | Back or forward 10 s |
| ← / → | Back or forward 5 s (Shift: 1 s) |
| N / P | Next or previous moment |
| / | Search the transcript |

### Links

| Link | Opens at |
| --- | --- |
| `review.html#t=194.3` | 194.3 s into the recording |
| `review.html#moment=2026-12-17T04-49-25.120Z` | That moment |

A link holds the path of the file on your computer. A teammate opens the same link inside their own synced folder.

### Without a recording or a transcript

- No recording: the page shows the moments and the transcript. The timeline starts at the session start.
- A recording that does not play (still syncing, or the browser cannot decode it): the page says so. The timeline, moments and transcript still work.
- No transcript: the speaker lanes and the talk share are hidden.

## Times

Time 0 of the page is the start of the first recording, or the start of the session when it has no recording. For the first recording, a page time is the position in the video. A moment's time is its `video_offset_ms`. A transcript line's time is its `offset_ms`.

Only the first recording plays. Moments of a later recording show at their UTC time minus the start of the first recording.

## The library: `annotate review`

```sh
annotate review                         # every session, newest first
annotate review "PATH/TO/SESSION"       # one session
annotate review --root "~/Library/CloudStorage/GoogleDrive-…/My Drive/Annotate" --port 4747
```

- The server listens on `127.0.0.1` only. Nothing outside your computer can reach it. It refuses requests with another `Host` name.
- The start page lists every session under the sessions folder, with search across all titles and transcripts. A match links to its time in the session.
- The sessions folder is `--root`, else `sessions_root` in the settings, else `~/Movies/Annotate`. It can be the shared Drive folder.
- The server renders the page data from `session.json` on each request. It writes nothing into the folders.
- It serves byte ranges, so the video seeks.
- Control-C stops it.

## For developers

| Path | What |
| --- | --- |
| `Viewer/review.html` | Source of the page |
| `Viewer/library.html` | Source of the library page |
| `Viewer/embed.sh` | Copies both pages into `Sources/AnnotateCore/Review/ReviewAssets.swift`. Run it after each change. A test fails when they differ. |
| `Sources/AnnotateCore/Review/ReviewData.swift` | The data of the page, built from the manifest and the transcript |
| `Sources/AnnotateCore/Review/ReviewPage.swift` | `ReviewPage.render(folder:)`: writes both files |
| `Sources/AnnotateCore/Review/ReviewServer.swift` | Routes of `annotate review`, with no socket |
| `Sources/AnnotateCore/Review/ReviewHTTPServer.swift` | The loopback HTTP server |
| `Tests/AnnotateCoreTests/ReviewTests.swift` | Data, files, routes, ranges, the loopback server |
| `Viewer/tests/review.test.mjs` | Browser tests with Playwright and Chromium |

Browser tests, against a copy of the example session:

```sh
swift build
cp -R Examples/ /tmp/review-test/
.build/debug/annotate sessions render "/tmp/review-test/2026-12-17T04-48-59Z weekly-sync"
.build/debug/annotate review --root /tmp/review-test --port 4799 --no-open &
node Viewer/tests/review.test.mjs "/tmp/review-test/2026-12-17T04-48-59Z weekly-sync" http://127.0.0.1:4799
```

The tests check that the page opens from `file://` with no error and no network request, the links, seeking, search, keys, "Copy for agent", a missing data file and the library search.
