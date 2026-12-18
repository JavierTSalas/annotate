# CLI reference

`annotate` controls the app and works with session folders. Every function of Annotate has a command, so a script or an agent can test it without a mouse.

The text below follows the `--help` output of each command. Run `annotate help <command>` for the current text.

| Command | Status | Runs on |
| --- | --- | --- |
| [`sessions list`](#sessions-list) | Available | macOS, Linux |
| [`sessions show`](#sessions-show) | Available | macOS, Linux |
| [`sessions verify`](#sessions-verify) | Available | macOS, Linux |
| [`sessions rebuild`](#sessions-rebuild) | Available | macOS, Linux |
| [`simulate`](#simulate) | Available | macOS, Linux |
| [`capture record`](#capture-record) | In review (PR 2) | macOS |
| [`capture screenshot`](#capture-screenshot) | In review (PR 2) | macOS |
| [`capture inspect`](#capture-inspect) | In review (PR 2) | macOS |
| [`doctor`](#doctor) | In review (PR 2) | macOS |
| [`dictionary`](#dictionary) | Available | macOS, Linux |
| [`demo`](#demo) | Available | macOS, Linux |
| [Planned commands](#planned-commands) | Planned | |

Common rules:

- A session argument is the path of a session folder. Quote it: folder names contain a space.
- `--json` prints JSON with snake_case keys, for scripts and agents.
- Exit code 0 is success. Exit code 1 means a check failed. Other codes are usage errors.
- `~` expands in every path.

```text
annotate [--version] [--help] <command>
```

## sessions list

List the sessions in a folder, newest first.

```text
annotate sessions list [--root <root>] [--json]
```

| Option | Meaning |
| --- | --- |
| `--root <root>` | The folder that holds the sessions. Default: `~/Movies/Annotate` |
| `--json` | Print JSON: `id`, `path`, `started_at`, `moments`, `recordings`, `transcript` |

```text
$ annotate sessions list --root Examples
2026-12-17T04-48-59Z weekly-sync  moments: 2  recordings: 1  transcript: yes
```

## sessions show

Print a session as Markdown or JSON.

```text
annotate sessions show <folder> [--format md|json]
```

| Option | Meaning |
| --- | --- |
| `<folder>` | The session folder |
| `--format md` | Default. The same text as `SESSION.md`, built from the manifest and the transcript. |
| `--format json` | The manifest, as in `session.json` |

## sessions verify

Check a session folder against the [session format](session-format.md). Exit code 1 on errors.

```text
annotate sessions verify <folder> [--json]
```

| Option | Meaning |
| --- | --- |
| `<folder>` | The session folder |
| `--json` | Print `valid`, `moments`, `recordings` and `issues` (each with `severity` and `message`) |

```text
$ annotate sessions verify "Examples/2026-12-17T04-48-59Z weekly-sync"
OK: 2 moments, 1 recordings, 0 warnings
```

## sessions rebuild

Restore `session.json` and `SESSION.md` from `events.jsonl`, for example after a crash.

```text
annotate sessions rebuild <folder>
```

Run `sessions verify` after it.

## simulate

Write a synthetic session through the real engine. It needs no screen and no permissions.

```text
annotate simulate --out <out> [--start <utc>] [--title <title>]
```

| Option | Meaning |
| --- | --- |
| `--out <out>` | The folder to create the session in. Required. |
| `--start <utc>` | Session start as UTC, for example `2026-12-17T04:48:59.120Z`. Default: now. |
| `--title <title>` | Session title. Default: `Simulated session` |

It prints the path of the new session folder.

```sh
annotate sessions verify "$(annotate simulate --out /tmp/sessions)"
```

## capture record

**In review.** Record a session: video, system audio and microphone.

The session format now has three audio tracks: 1 mix, 2 system, 3 microphone. The help text in PR 2 still names two tracks. Find a track by its `source`, not by its index.
Ctrl-C stops early and keeps the recording.

```text
annotate capture record [--seconds <n>] [--out <dir>] [--title <title>]
                        [--synthetic] [--display <id>] [--exclude-window <id> ...]
                        [--microphone-id <id>] [--no-system-audio] [--no-microphone]
                        [--codec hevc|h264] [--fragment-seconds <n>]
                        [--max-long-edge <px>] [--json]
```

| Option | Default | Meaning |
| --- | --- | --- |
| `--seconds <n>` | `10` | Seconds to record |
| `--out <dir>` | `~/Movies/Annotate` | The folder to create the session in |
| `--title <title>` | none | Session title |
| `--synthetic` | off | Use a synthetic source. It needs no screen and no permission. |
| `--display <id>` | main display | The display to record, from `annotate doctor` |
| `--exclude-window <id>` | none | A window id to leave out of the video. Repeat for more. |
| `--microphone-id <id>` | system default | Microphone device id, from `annotate doctor` |
| `--no-system-audio` | off | Do not record system audio. That track holds silence. |
| `--no-microphone` | off | Do not record the microphone. That track holds silence. |
| `--codec <codec>` | `hevc`, then `h264` | Video codec |
| `--fragment-seconds <n>` | `2` | Seconds between fragments. A killed recording keeps all but the last fragment. |
| `--max-long-edge <px>` | `2560` | Long edge of the video, in pixels |
| `--json` | off | Print the result as JSON, with one audio report for each track |

Test the whole pipeline with no permissions:

```sh
annotate capture record --synthetic --seconds 5 --out /tmp/sessions
```

## capture screenshot

**In review.** Write one PNG of the display now.

```text
annotate capture screenshot [--out <file>] [--max-long-edge <px>]
                            [--synthetic] [--display <id>] [--exclude-window <id> ...]
```

| Option | Default | Meaning |
| --- | --- | --- |
| `--out <file>` | `./screenshot_<UTC>.png` | The PNG file |
| `--max-long-edge <px>` | `2560` | Long edge of the image, in pixels |

The source options are the same as for `capture record`.

## capture inspect

**In review.** Read a recording as a player does. Exit code 1 when it does not meet the expectations.

```text
annotate capture inspect <file> [--audio-tracks <n>] [--min-seconds <s>] [--decode] [--json]
```

| Option | Meaning |
| --- | --- |
| `<file>` | The recording file |
| `--audio-tracks <n>` | Expected number of audio tracks |
| `--min-seconds <s>` | Minimum video duration in seconds |
| `--decode` | Decode every video frame |
| `--json` | Print JSON |

## doctor

**In review.** Check permissions, displays, audio inputs and encoders. Exit code 1 on problems.

```text
annotate doctor [--json]
```

## dictionary

The names and technical words that Annotate knows. The file is `dictionary.json` in the support folder (`ANNOTATE_SUPPORT_DIR` selects another folder, `--file` another file). These commands act as the person. An agent works through `annotate mcp`, with limits. See [agents.md](agents.md#the-dictionary).

```text
annotate dictionary [list] [--state suggested|active|ignored] [--kind <kind>] [--search <text>] [--json]
annotate dictionary add <text> [--kind <kind>] [--sounds-like <words>]... [--pin]
annotate dictionary update <text> [--rename <text>] [--kind <kind>] [--add-sounds-like <words>]...
                           [--remove-sounds-like <words>]... [--state <state>] [--pin|--no-pin]
annotate dictionary ignore <text>
annotate dictionary remove <text>
annotate dictionary changes          # what agents changed
annotate dictionary undo <change>    # for example C3
annotate dictionary vocabulary       # the terms that the recognizer gets
annotate dictionary learn <session>  # learn from the people, the screens and the agent work of a session
annotate dictionary fix <session> --from <wrong words> --to <right words> [--line <n>|--at <time>]
```

Run `annotate help dictionary <subcommand>` for each option.

## demo

The agent demo: a made-up meeting of 80 seconds, "The Great Snack Budget Review", to try an agent on. See [agents.md](agents.md#try-it-on-the-demo).

```text
annotate demo add [--root <folder>] [--json]   # write the demo session
annotate demo prompt [--expected]              # the text for your agent, or what a good answer looks like
annotate demo [status] [--root <folder>] [--json]   # the 5 checks
annotate demo reset [--root <folder>]          # the first state again
annotate demo remove [--root <folder>]
```

```console
$ annotate demo add
/Users/you/Movies/Annotate/2026-12-17T18-12-40Z the-great-snack-budget-review
Next: annotate demo prompt
$ annotate demo status
2026-12-17T18-12-40Z the-great-snack-budget-review
✓ Read the meeting
✓ Looked at the screens
✓ Caught the misheard word
✓ Wrote a summary
○ Read the sticky note
4 of 5. Give your agent the prompt: annotate demo prompt
```

## cues

The 6 audio cues of the app: `start`, `stop`, `moment`, `new_words`, `error` and `done`. The Core library makes them from numbers, so each machine gets the same files. These commands write files and print figures. They do not play a sound.

```text
annotate cues export --out <folder>   # write the 6 WAV files: 48 kHz, 16-bit, stereo
annotate cues [check] [--json]        # the figures of each cue. Exit code 1 when a cue is outside its limits.
```

```console
$ annotate cues export --out ~/Desktop/cues
annotate-start.wav        340 ms  -12.0 dBFS
annotate-stop.wav         430 ms  -12.0 dBFS
annotate-moment.wav       120 ms  -18.0 dBFS
annotate-new-words.wav    270 ms  -12.0 dBFS
annotate-error.wav        380 ms  -12.0 dBFS
annotate-done.wav         600 ms  -12.0 dBFS
$ annotate cues check
cue        length    peak dBFS  loudness dBFS  DC offset  centroid Hz  zero ends  clipped
start      340 ms      -12.0          -20.7       none          816        yes       no
stop       430 ms      -12.0          -19.1       none          720        yes       no
moment     120 ms      -18.0          -30.5       none         1203        yes       no
new_words  270 ms      -12.0          -20.2       none         1812        yes       no
error      380 ms      -12.0          -19.6       none          324        yes       no
done       600 ms      -12.0          -20.4       none          821        yes       no
All 6 cues are inside their limits.
```

The loudness is the RMS level of the loudest 100 ms. The centroid is the center of the power spectrum: a dark cue has a low figure.

## Planned commands

These commands are designed and not built. The names can change.

| Command | Does |
| --- | --- |
| `annotate status` | Pen, tool, mode and recording state of the running app |
| `annotate pen on\|off` | Switch the pen |
| `annotate tool pencil\|eraser` | Choose the tool |
| `annotate draw` | Draw a stroke through the mouse code path |
| `annotate undo`, `redo`, `clear` | Edit the ink. `clear` also switches the pen off when the canvas is the screen; on a whiteboard or in the playground the pen stays on. |
| `annotate mode screen\|whiteboard\|playground` | Change the mode |
| `annotate bench` | Measure the performance budget. Fails when a target is missed. |
| `annotate selftest` | 10 s recording with scripted strokes, then verify |
| `annotate transcribe <session>` | Transcribe a session on device |
| `annotate transcribe --audio <file>` | Transcribe any audio file |
| `annotate transcribe ... --engine parakeet\|apple` | Choose the recognizer. Default: the setting `speech_engine`. Without its model, Parakeet by name is an error; the default falls back to Apple's. |
| `annotate transcribe --prepare --engine parakeet` | Download the Parakeet model (632 MB, one time) |
| `annotate sync login\|logout\|status` | Google Drive sign-in and queue state |
| `annotate sync now <session>` | Upload a session now |
| `annotate settings show` | Print the settings |
| `annotate settings set <key> <value>` | Change a setting |
| `annotate moments <session>` | List moments by UTC time or video offset |
| `annotate transcript <session> --from <t> --to <t>` | Read a transcript window |
| `annotate sessions export <session> --for-agent` | One compact bundle for a model |
| `annotate sessions render <session>` | Write `review.html` and `review-data.js` into a session folder |
| `annotate review [<session>] [--port <n>]` | Serve the review page, or a library of all sessions, on `127.0.0.1` |
| `annotate mcp` | An MCP server over stdio for agents: read tools, work tools and dictionary tools. `--read-only` offers the read tools alone. See [agents.md](agents.md#route-3-the-mcp-server). |

The app commands talk to the running app over a Unix socket at `~/Library/Application Support/Annotate/control.sock`.
