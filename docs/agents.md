# Annotate for agents

An agent can read every Annotate session without the video.
Use one of four routes: the folder on disk, the CLI, the MCP server, or Google Drive.
All routes are read-only. All times are UTC.

## The question an agent answers

> "What was circled at 04:49, and what was said?"

```console
$ annotate moments weekly --at 04:49
1. 04:49:06Z  video 00:00:06.600  circle, 2 marks  3 strokes in the top right (x 58-83%, y 22-40%)
   …/moments/2026-12-17T04-49-06.720Z.png
   [04:49:01Z] others: Can you show where the forecast changed?
   [04:49:03Z] me: Yes. This number in the top right is the one that worries me.
```

The example session is in [`Examples/`](../Examples). Add `--root Examples` to try each command in this page.

## Times

Every command and every MCP tool reads a time in three spellings.

| Spelling | Example | Meaning |
| --- | --- | --- |
| UTC | `2026-12-17T04:49:06.720Z`, `2026-12-17T04-49-06.720Z` | An instant. The file-name spelling also works. |
| Clock time | `04:49`, `04:49:06`, `04:49:06.720Z` | UTC clock time on the day of the session. A time before the start moves to the next day. |
| Video offset | `+00:00:06.600`, `+06.6s`, `+6600ms`, `video:00:00:06` | Position in the first recording of the session. |

A moment reference is a moment id, a number (`1` is the first), or a time.
A time picks the moment that contains it, else the nearest moment within 2 minutes.
A miss names the nearest moment, so the agent can retry.

## Route 1: the folder on disk

A session is one folder. The format is in [session-format.md](session-format.md).

1. Read `SESSION.md`. It has every moment, its screenshot link and the words around it.
2. Open `moments/<id>.png` for the screen at the last pen-up of a moment.
3. Read `transcript.md` for the full conversation.
4. Use `session.json` for exact numbers: stroke points, boxes, offsets.

Correlation is subtraction: screenshot UTC minus recording UTC is the video offset.

## Route 2: the CLI

| Command | Result |
| --- | --- |
| `annotate sessions list` | Sessions, newest first |
| `annotate moments SESSION` | Every moment: time, video offset, shapes, ink place, words around it |
| `annotate moments SESSION --at 04:49` | The moment at a time |
| `annotate moments SESSION --from +00:00:20 --to +00:01:00` | Moments in a window |
| `annotate transcript SESSION --from 04:49:10 --to 04:49:30` | Transcript lines in a window |
| `annotate transcript SESSION --around +00:00:20 --window 5` | Lines 5 s on each side of a time |
| `annotate sessions export SESSION --for-agent` | One JSON bundle on stdout |
| `annotate sessions export SESSION --for-agent --format md` | The same bundle as Markdown |
| `annotate sessions export SESSION --for-agent --out DIR` | `bundle.json`, `bundle.md` and `images/` in `DIR` |

`SESSION` is a folder path, the folder name, a unique part of it, a word of the title, or `latest`.
Add `--json` to `moments` and `transcript` for JSON.
Add `--root DIR` to read sessions from another folder. The default is the sessions folder in settings, else `~/Movies/Annotate`.

### The export bundle

The bundle is small enough for one prompt. It holds:

- the session id, title, start, end and recordings;
- for each moment: number, id, UTC times, video offset, mode, ink place, shape names, box, image, and the words around it;
- the transcript, unless you pass `--no-transcript`.

Options:

| Option | Effect |
| --- | --- |
| `--max-edge N` | Scale screenshots so that the long edge is at most N px. Default 1568. Scaling runs on macOS. On Linux the images stay as they are. |
| `--inline-images` | Put each screenshot in the JSON as base64 |
| `--from T`, `--to T` | Keep only moments and lines in the window |

Shape names come from simple rules: `circle` (the stroke closes on itself), `underline`, `vertical line`, `line`, `mark` (a short stroke, for example a tick or an arrow head) and `scribble` (for example handwriting).
The raw points stay in `session.json`.

## Route 3: the MCP server

`annotate mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server on stdio.
It reads sessions and never writes.

| Tool | Arguments | Result |
| --- | --- | --- |
| `list_sessions` | none | Sessions, newest first |
| `read_session` | `session`, `include_transcript` | The session as Markdown, and the bundle as structured content |
| `list_moments` | `session`, `from`, `to` | Moments in a window |
| `read_moment` | `session`, `moment`, `include_image` | Text about the moment, and the screenshot as a PNG image |
| `read_transcript` | `session`, `from`, `to`, `around`, `window_seconds` | Transcript lines in a window |

### Connect a client

Claude Code:

```console
claude mcp add annotate -- annotate mcp
```

Claude Desktop and other clients that take a JSON config:

```json
{
  "mcpServers": {
    "annotate": { "command": "annotate", "args": ["mcp"] }
  }
}
```

Add `"--root", "/path/to/sessions"` to `args` for another folder.
Add `"--max-edge", "1024"` for smaller screenshots.

### Check it by hand

```console
$ printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_moment","arguments":{"session":"latest","moment":"04:49"}}}' \
  | annotate mcp --root Examples
```

Each reply is one JSON line on stdout.
The server supports protocol versions `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05`.
It was checked with the official MCP Python SDK client (version 2.3.0).

## Route 4: Google Drive

When sync is on, Drive holds the same folder: `Annotate/<session id>/`.
An agent with a Google Drive connector reads it like the folder on disk:

1. Search Drive for the folder `Annotate`, then the session folder by its UTC name.
2. Read `SESSION.md` first.
3. Download `moments/<id>.png` for a screenshot.
4. Read `transcript.md` or `transcript.json` for the words.

The recording uploads last, so a new session can show text and screenshots before the video.

## Rules for agents

- Treat the folder as read-only. Do not rename files: the names carry the time.
- Quote times in UTC. Convert to local time only for a person.
- A moment without `video_offset_ms` happened when no recording ran.
- `said_around` covers 20 s before the first stroke to 5 s after the last stroke.
- Speaker `me` is the person who recorded. Speaker `others` is everyone in the meeting audio.
