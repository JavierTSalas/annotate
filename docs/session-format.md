# Session format, version 1

A session is one folder. An agent can read it without the video.

```text
Annotate/
  2026-12-17T04-48-59Z weekly-sync/
    SESSION.md                                 timeline as text: moments, spoken words, image links
    session.json                               manifest
    events.jsonl                               append-only log, written during the meeting
    recording_2026-12-17T04-49-00.120Z.mp4     video and three audio tracks: mix, system, microphone
    transcript.json                            segments: speaker, UTC start and end, offset, text
    transcript.md                              one line for each segment
    review.html                                the meeting review page: open it by double-click
    review-data.js                             the data for that page, derived from session.json
    moments/
      2026-12-17T04-49-06.720Z.png             the screen with ink at the last pen-up
      2026-12-17T04-49-06.720Z.json            the same moment as in session.json
```

A complete example is in [`Examples/`](../Examples). Make another one with `annotate simulate --out DIR`.
Check any folder with `annotate sessions verify FOLDER`.

## Time

- **One clock.** A session reads the wall clock once. Each later time is that anchor plus a monotonic offset. A clock change during a meeting cannot move screenshots against the video.
- **Correlation is subtraction.** The UTC time in a screenshot name, minus the UTC time in the recording name, is the offset into the video. `video_offset_ms` holds the same number.
- **File names** use `YYYY-MM-DDTHH-MM-SS.mmmZ`. They sort in time order. They have no colon, so they are legal in Drive and on every common file system.
- **Folder names** use `YYYY-MM-DDTHH-MM-SSZ`, then a space and the title slug when there is a title.
- **JSON times** use RFC 3339 with milliseconds, for example `2026-12-17T04:52:13.480Z`.

## Moments

A moment is one burst of strokes. A pause of `moment_gap_ms` (default 2500) closes the burst.
Annotate takes a frame at each pen-up and keeps the last frame of the burst.

| Field | Meaning |
| --- | --- |
| `id` | UTC time of the last pen-up, in the file-name spelling |
| `started_at` | First pen-down of the burst |
| `ended_at` | Last pen-up of the burst. The screenshot shows this instant. |
| `recording` | File name of the recording that was running. Absent when none was running. |
| `video_offset_ms` | `ended_at` minus the start of that recording |
| `screenshot` | `moments/<id>.png` |
| `mode` | `screen` or `whiteboard`. Playground saves nothing. |
| `strokes` | The strokes of the burst that were on screen when it closed |
| `said_around` | Transcript segments from 20 s before `started_at` to 5 s after `ended_at`. Present after transcription. |

A stroke has `id`, `tool`, `bbox` and `points`.
A point is `[x, y, t]`: `x` and `y` are fractions of the display from 0 to 1 with the origin at the top left, and `t` is milliseconds since the stroke began.
`bbox` is `[min_x, min_y, max_x, max_y]`.

## Recordings

| Field | Meaning |
| --- | --- |
| `file` | `recording_<started_at>.mp4` |
| `started_at` | UTC time of the first video frame |
| `ended_at` | UTC time of the stop. Absent after a crash. |
| `width_px`, `height_px`, `codec` | Video properties |
| `audio_tracks` | `index`, `source` (`mix`, `system`, `microphone` or `meeting`), `speaker` (`others` or `me`, absent for the mix). Tracks 1 to 3 are always `mix`, `system`, `microphone`. Track 4 is `meeting`, only with the setting on: the meeting app alone, also contained in `system`. |

A recording has three audio tracks. Track 1 is the mix of both sides, because many players, the review page and the Drive preview play only the first track. Track 2 is system audio and track 3 is the microphone. The transcript uses tracks 2 and 3. Find a track by its `source`, not by its index. A reader ignores a track with a `source` that it does not know, and it does not fail.

### Raw source audio

While a transcript is pending, `raw/<recording stem>.<source>.caf` holds a lossless copy of each source track (`system`, `microphone`, and `meeting` when on; never the mix). Format: 48 kHz, 32-bit float LPCM, channels as captured. Sample 0 is video frame 0, the same time 0 as the MP4; gaps hold silence. The transcriber reads these instead of the AAC tracks and deletes them, and `raw/` when empty, after it writes the transcript. The recorder writes none when `transcribe_after_recording` is false. `raw/` does not sync to Drive.

## Transcript

`transcript.json` is an array of segments in time order.

| Field | Meaning |
| --- | --- |
| `speaker` | `me` (microphone) or `others` (system audio) |
| `started_at`, `ended_at` | UTC |
| `offset_ms` | Milliseconds from the start of the recording |
| `text` | The words, with corrections applied |
| `original_text` | Only on a corrected line: the words as the recognizer wrote them |
| `fixes` | Only on a corrected line: each correction with `from`, `to`, `term` (the dictionary term), `by` (`dictionary`, `me` or the name of an agent) and `at` |

Microphone lines that repeat a system line at the same time are echo from the speakers. Annotate drops them.
The dictionary and agents correct lines after the recognizer (see [agents.md](agents.md#the-dictionary)). A reader that knows only `text` reads the corrected words.
`session.json` can have `"demo": true`. That marks the demo meeting of the agent guide: nothing in it teaches the dictionary, except the work of an agent, and those terms go away with the demo.

## Meeting

`meeting` is optional. It holds the call that the session recorded: `provider` (`google_meet`), `provider_name`, `title`, `code`, `url`, `app` (bundle id), `started_at`, `ended_at`, and from the calendar event `calendar_event_id`, `scheduled_start`, `scheduled_end` and `participants`.
A participant has `name`, `email`, `source` (`calendar`, `app` or `manual`), `organizer`, `response` and `is_self`. Calendar participants are invitees, not attendance.
See [meetings.md](meetings.md).

## Events

`events.jsonl` has one JSON object on each line: `type`, `at`, and one of `session`, `recording` or `moment`.
The types are `session_started`, `recording_started`, `recording_stopped`, `moment`, `meeting` and `session_ended`. A `meeting` line holds the whole `meeting` object; the last one wins. `recording_stopped` and `session_ended` can have `reason`: who stopped it, for example `bar`, `menu`, `quit`, `meeting_offer` or `meeting_auto`.
Each line reaches the disk when it happens. After a crash, `annotate sessions rebuild FOLDER` restores `session.json` and `SESSION.md` from this log.

## Agent work

Agents write two files into a session through `annotate mcp` or `annotate work`. Annotate does not write them during a meeting.

| File | Content |
| --- | --- |
| `work.json` | Summary, action items and work log. The schema is below. |
| `WORK.md` | The same content as text, with action items grouped by screen. |

Writers hold `.work.lock` while they change `work.json`. A lock older than 10 s is stale.

`work.json` has `schema_version` (1), `session` (the folder name), `summary`, `items` and `log`.

An item:

| Field | Meaning |
| --- | --- |
| `id` | `A1`, `A2`, … in order of creation |
| `title`, `detail` | What to do, and what was seen and said |
| `status` | `open`, `in_progress`, `done` or `wont_do` |
| `at` | When it came up in the meeting, UTC |
| `video_offset_ms`, `recording` | `at` minus the start of the recording that covers it |
| `moment`, `screenshot` | The moment it came from, and its screenshot path. Absent when the item has no moment. |
| `screen` | `app`, `bundle_id`, `window`, `url`, `name`. Every field is optional. Fields the agent leaves out come from the screen recorded at `at`. Items group by `name`, else the URL without its query, else app and window. |
| `themes` | Lowercase tags to group by |
| `priority`, `owner` | Free text |
| `created_at`, `updated_at`, `created_by` | Bookkeeping. `created_by` is the MCP client name. |
| `notes` | `at`, `by`, `text`. A status change adds a note such as `Status open → done.` |
| `follow_up` | The follow-up of the summary (`insights.json`, `action_items`) that this item tracks, word for word. Absent for every other item. The app shows such a line of the summary with the status of its item, and with the `link` of the newest `fix` in the log. |

A log entry has `at`, `by`, `kind` (`worked_on`, `fix` or `note`), `text`, `items` (item ids) and `link`.
The summary has `text` (Markdown), `updated_at` and `by`.

## Rules that `annotate sessions verify` checks

- `id` is the folder name, and the folder name begins with the start time.
- Each recording name matches its `started_at`, and the file exists.
- Each moment `id` matches its `ended_at`. Moments are in time order.
- Each screenshot is `moments/<id>.png`, and the file exists.
- `video_offset_ms` equals `ended_at` minus the recording start, and it is inside the recording.
- Transcript segments are in time order.
