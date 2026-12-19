# Annotate for agents

An agent can read every Annotate session without the video, and record its work back into the session.
Use one of four routes: the folder on disk, the CLI, the MCP server, or Google Drive.
All times are UTC.

Reading never changes a session. The work tools write only `work.json` and `WORK.md` in the session folder: a summary, action items with a status, and a work log. The schema is in [session-format.md](session-format.md#agent-work).

The loop that Annotate is made for: you circle a problem in a meeting, your agent reads the moment, fixes it, and marks the follow-up as done with the link of its commit. See [Follow-ups of the summary](#follow-ups-of-the-summary).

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
| `annotate timeline SESSION` | The session minute by minute: moments, screenshots, words, action items |
| `annotate frame SESSION --at 04:49:30 --out f.png` | The recorded screen at any time (macOS) |
| `annotate work show SESSION` | `WORK.md`: summary, items by screen, themes, log |
| `annotate work items SESSION --status open --group-by theme` | Action items, filtered and grouped |
| `annotate work add SESSION --moment 1 --title T --theme billing --url U --screen-name N` | Add an action item |
| `annotate work set SESSION A1 --status done --note "Fixed the total" --link URL` | Change an item. `F1` in place of `A1` names a follow-up of the summary. `--link` logs the fix. |
| `annotate work log SESSION fix "Fixed the total" --item A1 --link URL` | Add a log entry |
| `annotate work summary SESSION "Text"` | Set the summary |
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
The read tools never write. The work tools write only `work.json` and `WORK.md`.
The dictionary tools write `dictionary.json` in the Annotate support folder, and `correct_transcript` writes the transcript of one session.
`annotate mcp --read-only` offers the read tools alone. `annotate mcp --no-dictionary` serves no dictionary.

Read tools:

| Tool | Arguments | Result |
| --- | --- | --- |
| `list_sessions` | none | Sessions, newest first |
| `read_session` | `session`, `include_transcript` | The session as Markdown, and the bundle as structured content |
| `list_moments` | `session`, `from`, `to` | Moments in a window |
| `read_moment` | `session`, `moment`, `include_image` | Text about the moment, and the screenshot as a PNG image |
| `read_transcript` | `session`, `from`, `to`, `around`, `window_seconds` | Transcript lines in a window |
| `read_timeline` | `session`, `from`, `to`, `bucket_minutes`, `include_empty` | Minute by minute: moments with screenshots, words, action items |
| `read_frame` | `session`, `at` | The recorded screen at any time, as a PNG image. Video frames need macOS. Elsewhere, or when the video is empty or unreadable, it returns the screenshot of a moment within 5 s. |
| `read_work` | `session` | `WORK.md`, and `work.json` as structured content. Then the follow-ups of the summary, each with its state. |
| `list_action_items` | `session`, `status`, `theme`, `screen`, `group_by` | Items filtered, grouped by `screen`, `theme`, `status` or `minute`, with counts. Then the follow-ups of the summary that no item tracks yet (`F1`, `F2`, …). |

Work tools:

| Tool | Arguments | Result |
| --- | --- | --- |
| `add_action_item` | `session`, `title`, `at` or `moment`, `detail`, `app`, `window`, `url`, `screen_name`, `themes`, `status`, `priority`, `owner` | The new item and its id (`A1`, `A2`, …). A moment gives the time and the screenshot. |
| `update_action_item` | `session`, `id` (`A3`, or a follow-up `F1`), `status`, `note`, `link`, any item field, `add_themes` | The changed item. A status change is kept in its notes. With `link`, the commit, pull request or ticket is logged as a fix for the item. |
| `log_work` | `session`, `kind` (`worked_on`, `fix`, `note`), `text`, `items` (item ids, or follow-up ids), `link` | The log entry |
| `set_summary` | `session`, `text` | The summary. It replaces the old one. |

Dictionary tools (see [The dictionary](#the-dictionary)):

| Tool | Arguments | Result |
| --- | --- | --- |
| `read_dictionary` | `state`, `kind`, `text`, `limit` | The terms: text, kind, state, heard forms, sources, uses. A read tool. |
| `add_dictionary_term` | `text`, `kind`, `sounds_like`, `session`, `moment` or `at`, `note` | The term, active at once. The session and the moment are the proof that the person sees. |
| `update_dictionary_term` | `text`, `rename`, `kind`, `add_sounds_like`, `remove_sounds_like`, `state`, `note` | The changed term |
| `correct_transcript` | `session`, `from`, `to`, `line` or `at`, `term`, `kind`, `teach` | The fixed line. The original text stays in `transcript.json`. The dictionary learns the pair, unless `teach` is false. Ordinary speech (`slot`, `any sort`) and acronyms (`ICPs`) are fixed in place and never learned as a heard form. |

### A work pass on a session

The server gives this order to the agent in its instructions:

1. `read_timeline`, then `read_moment` or `read_frame` for each screen.
2. `add_action_item` for each issue: one item per issue, with the time or moment, the screen (app, window, URL, a short screen name) and lowercase themes.
3. `update_action_item` to set `in_progress`, `done` or `wont_do`, with a note on what changed.
4. `log_work` for each piece of work. Give a fix its PR or commit link.
5. `set_summary` at the end: what the meeting covered, what was done, what is left.

The next agent starts with `read_work` or `list_action_items` with status `open`, and continues.
Each entry records the MCP client name as its author.
Two agents can write to one session at once: a lock file serializes the changes.

Annotate records the front app, window title and browser URL (`Moment.screen` and `screens` in `session.json`).
`read_moment`, `read_timeline` and the export show them as "On screen".
`add_action_item` fills every screen field that the agent leaves out from the screen recorded at that time. The agent adds `screen_name`, and can override any field.
Older sessions have no screen data. Then the agent reads the app and URL from the screenshot or the frame.

### Follow-ups of the summary

Annotate writes a summary of each session for the person, with follow-ups: plain lines such as "Fix the forecast total".
An agent sees each line with an id: `F1`, `F2`, … in the order of the summary. `read_session`, `read_work` and `list_action_items` show them.

```text
Follow-ups of the summary, with no action item yet:

- [ ] **F1** Fix the forecast total
- [ ] **F2** Send the new numbers to Dana
```

To settle one, the agent calls `update_action_item` with the follow-up id:

```json
{ "session": "latest", "id": "F1", "status": "done",
  "note": "The total now uses the Q3 forecast.",
  "link": "https://github.com/acme/app/pull/12" }
```

```text
Updated A1: [x] **A1** 04:48:59Z Fix the forecast total · done
It is the follow-up of the summary. Its id is A1 from now on.
Fix logged for A1: <https://github.com/acme/app/pull/12>
```

- At its first change the line becomes an action item (`A1`), in the screen group "From the summary". `F1` keeps its meaning: a later call with `F1` changes the same item, and never makes a second one.
- `link` is the commit, the pull request or the ticket of the change. It goes into the work log as a `fix` for the item, in the same write.
- The person sees the follow-up as done in the Summary panel of the session, with the link and the name of the agent. Nothing changes in the summary itself.
- `structuredContent.follow_ups` gives each line as `id`, `text`, `status`, `item`, `link`, `note` and `by`.
- An id that the summary does not have comes back as a tool error that names the ids that exist.

The CLI does the same: `annotate work set SESSION F1 --status done --note "…" --link URL`.

### Connect a client

The app does it for you: **Agents** under Settings in the sidebar, then **Connect** beside your agent (Claude Code, Codex, Claude desktop, Cursor or VS Code). The first click shows the exact change; the second makes it. **Connect read-only** gives the read tools alone. Annotate writes to an agent config only when you press Connect, and Disconnect removes exactly that entry. **Help › Connect Your AI Agent…** opens the same list. An agent that is not on the Mac has **Copy config**; **Use another agent** copies the entry as JSON, TOML or a command.

What Connect writes. The tool is the `annotate` inside the app: `/Applications/Annotate.app/Contents/Helpers/annotate`. Read-only adds `--read-only` after `mcp`.

| Agent | Change |
| --- | --- |
| Claude Code | `claude mcp add --scope user annotate -- <tool> mcp`, an entry in `~/.claude.json`. Without the `claude` command: the `mcpServers` entry in `~/.claude.json`. |
| Codex | `codex mcp add annotate -- <tool> mcp`. Without the `codex` command: `[mcp_servers.annotate]` in `~/.codex/config.toml`. |
| Claude desktop | `mcpServers.annotate` in `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Cursor | `mcpServers.annotate` in `~/.cursor/mcp.json` |
| VS Code | `servers.annotate` (`"type": "stdio"`) in `~/Library/Application Support/Code/User/mcp.json` |

After Connect, Annotate starts the server once and counts its tools.

By hand:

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
Add `"--only", "<folder name of a session>"` to serve one session and no other.
Add `"--dictionary", "/path/to/file.json"` to serve another dictionary file, or `"--no-dictionary"` for none.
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
It was checked with the official MCP Python SDK client (version 2.3.0), for the read tools and a full work pass.

### Try it on the demo

The demo is a made-up meeting of 80 seconds: "The Great Snack Budget Review". It has 4 moments, and each one is a real use: a wrong number on a dashboard, a typo in a button, a word that the transcript got wrong, and a decision that conflicts with a note on the screen. The app adds it with **Add agent demo**. The CLI does the same:

```console
$ annotate demo add          # writes the session, with "demo": true
$ annotate demo prompt       # the text to give to your agent
$ annotate demo status       # the 5 checks
○ Read the meeting
○ Looked at the screens
○ Caught the misheard word
○ Wrote a summary
○ Read the sticky note
$ annotate demo prompt --expected   # what a good answer looks like
$ annotate demo reset        # the first state again
$ annotate demo remove
```

The checks are facts in the files, not the words of an answer:

| Check | True when |
| --- | --- |
| Read the meeting | A client called a tool on the demo, or work is there. |
| Looked at the screens | The screenshot of each of the 4 moments went to the client (`read_moment`, `read_frame`), or each moment has an action item. |
| Caught the misheard word | The line with "cube cuddle" now has `kubectl`, or the dictionary has `kubectl` from the demo. |
| Wrote a summary | `set_summary` ran. |
| Read the sticky note | The summary, an item, a note or the log says what the note says ("do not move ..."). These words are in the screenshot only, so this check shows that the agent read a picture. |

The screens of the demo are drawn in code (`DemoScreens`), so the same start time gives the same bytes on each platform. A demo never syncs, and what it teaches the dictionary goes away with it.

## Route 4: Google Drive

When sync is on, Drive holds the same folder: `Annotate/<session id>/`.
An agent with a Google Drive connector reads it like the folder on disk:

1. Search Drive for the folder `Annotate`, then the session folder by its UTC name.
2. Read `SESSION.md` first.
3. Download `moments/<id>.png` for a screenshot.
4. Read `transcript.md` or `transcript.json` for the words.

The recording uploads last, so a new session can show text and screenshots before the video.

## The dictionary

The transcript is machine-made. It mishears names and technical words: `kubectl` comes out as "cube cuddle".
Annotate keeps a dictionary of the words that matter to this person, and what the recognizer writes for them.
The recognizer gets the active terms as its vocabulary, and a replace pass fixes the heard forms in new transcripts.

**An agent is the strongest source.** What an agent writes for a session is taken as verified, because the agent read the screenshots:

- The names in an action item, a log entry or a summary become active terms at once. Write them the way the screen shows them, and put code in backticks.
- When the transcript near an action item has words that sound like a new term, Annotate learns them as a heard form. The tool reply says so: `Dictionary: kubectl (heard as cube cuddle).`
- Text in quotes is a quote from a screen or a person, not a term. A typo that you report in quotes does not become a word.
- A screenshot outranks the transcript. Where they differ, trust the screenshot, and fix the transcript with `correct_transcript`.

`read_transcript` numbers its lines, marks fixed lines with `(fixed: cube cuddle → kubectl)`, and lists the dictionary terms in the window.

**Limits.** The person owns the dictionary. An agent cannot delete a term or pin one. It cannot change a term that the person typed or pinned, except to add a heard form. It cannot bring back a term that the person ignored. A heard form must be safe to replace everywhere: at least 3 letters, not only common words, not another term. Each refusal comes back as a tool error that says why.
Every change of an agent is in a list that the person can undo: `annotate dictionary changes`, `annotate dictionary undo C3`.

The person uses the app, or the CLI:

```sh
annotate dictionary                                   # the terms
annotate dictionary add kubectl --kind code --sounds-like "cube cuddle"
annotate dictionary update Rummage --add-sounds-like rummidge
annotate dictionary ignore Cofee                      # no source brings it back
annotate dictionary fix latest --from "cube cuddle" --to kubectl
annotate dictionary learn latest                      # people, screens and agent work of a session
annotate dictionary vocabulary                        # what the recognizer gets
```

## Rules for agents

- Change a session only through the work tools and `correct_transcript`. Do not rename files: the names carry the time.
- The person can keep a session away from AI services (the menu of the session in Annotate). The MCP server does not list such a session and does not open it. Do not read its folder by another route.
- The transcript can be wrong. Check a name or a number against a screenshot before you act on it.
- Quote times in UTC. Convert to local time only for a person.
- A moment without `video_offset_ms` happened when no recording ran.
- `said_around` covers 20 s before the first stroke to 5 s after the last stroke.
- Speaker `me` is the person who recorded. Speaker `others` is everyone in the meeting audio.
