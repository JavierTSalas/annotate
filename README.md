<p align="center">
  <img src="docs/brand/hero.png" alt="Annotate. Mark the moment." width="100%">
</p>

<h1 align="center">Annotate</h1>

<p align="center"><b>Mark the moment.</b><br>
Draw on your screen in a meeting. Annotate records the screen with the meeting audio,<br>
and saves each drawing as a timestamped moment.<br>
Then your AI agent reads the meeting, does the work, and marks it done.</p>

<p align="center">
  <a href="#your-agent-was-in-the-meeting"><b>Agents and MCP</b></a> ·
  <a href="docs/guide/README.md">User guide</a> ·
  <a href="docs/cli.md">CLI</a> ·
  <a href="docs/session-format.md">Session format</a> ·
  <a href="docs/privacy.md">Privacy</a> ·
  <a href="docs/guide/troubleshooting.md">Troubleshooting</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/guide/images/sessions-dark.png">
    <img src="docs/guide/images/sessions-light.png" alt="The Annotate window: every session by day, with the screenshot of its first moment, the people and the number of moments." width="820">
  </picture>
</p>

---

> **Status: early build.** The app (ink, hotkey, wheel, bar, sessions window), onboarding, settings, capture, the on-device transcript, the dictionary and the MCP server for agents are merged.
> There is no download yet: build from source. See [`docs/workstreams.md`](docs/workstreams.md).

## Why

In a call you circle a number and say "this one". Ten minutes later nobody can find that moment.
The recording has it somewhere. The screenshot has no time. The transcript has no picture.

Annotate puts all of them on one clock.

## Your agent was in the meeting

You circle a bug and say "fix this one". Your agent fixes it, and marks it done with the commit.

<p align="center">
  <a href="docs/media/annotate-story.mp4"><img src="docs/media/annotate-story-poster.jpg" alt="A frame of the story film: the 20 tasks of a review in Annotate, all done, beside the agent that closed each one with its commit." width="820"></a><br>
  <a href="docs/media/annotate-story.mp4"><b>Watch the story</b></a> · 42 seconds, with sound · <a href="docs/media/story/README.md">how it is made</a>
</p>

Annotate has a [Model Context Protocol](https://modelcontextprotocol.io) server inside. It gives your agent the screen with your ink on it, the words that were said, and the time of each. You upload no video. You copy no text.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/guide/images/agent-followup-dark.png">
    <img src="docs/guide/images/agent-followup-light.png" alt="The summary of a meeting in Annotate. One follow-up is done: an agent marked it, with the commit of the fix." width="820">
  </picture>
</p>

**Connect from the app.** Open **Agents** under Settings in the sidebar, and press **Connect** beside Claude Code, Codex, Claude desktop, Cursor or VS Code. Annotate shows the exact change to your agent's config first, and makes it when you press Connect again.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/guide/images/agent-connect-dark.png">
    <img src="docs/guide/images/agent-connect-light.png" alt="The Agents page of Annotate: one row for each agent with Connect, the change that Connect makes for Claude Code, and Connect read-only." width="700">
  </picture>
</p>

Or use one line:

```sh
claude mcp add annotate -- annotate mcp
```

Connect finds the `annotate` inside the app by itself. By hand, with no `annotate` in your PATH, use `/Applications/Annotate.app/Contents/Helpers/annotate`.

**Then ask in plain words.**

> What did I circle at 04:52, and what did Dana say about it?

> Go through the design review of this morning. Fix each thing that I circled. Mark each one done with its commit.

### The loop

```text
You        circle the total on the dashboard and say "this number is wrong"
Annotate   saves the moment: the screenshot with your ink, the words, the app, the window, the URL
           writes the summary, with the follow-up "Fix the forecast total"
Agent      list_action_items       finds F1: Fix the forecast total
           read_moment             sees your circle on the screenshot
           ...                     changes the code and opens PR 12
           update_action_item      F1 is done, with a note and the link to PR 12
You        see the follow-up as done in Annotate, with the link to PR 12
```

The summary comes from the AI provider that you choose in Annotate. With no provider, your agent records what it finds with `add_action_item`, and the loop is the same.

### 17 tools

| Your agent can | Tools | What it gets |
| --- | --- | --- |
| **See** what you drew | `read_moment`, `read_frame` | The screenshot with your ink, as an image. The recorded screen at any second. |
| **Hear** what was said | `read_transcript`, `read_timeline` | Who said what, minute by minute, on the same clock as the ink. |
| **Find** the meeting | `list_sessions`, `read_session`, `list_moments` | Any time spelling works: UTC, a clock time (`04:52`) or a video offset (`+00:03:14`). |
| **Track** the work | `add_action_item`, `list_action_items`, `read_work` | One item for each issue, tied to its screen: app, window and URL. |
| **Close** the loop | `update_action_item`, `log_work`, `set_summary` | A status, a note and the link of the fix. You see each change in the app as the agent writes it. |
| **Learn** your words | `read_dictionary`, `add_dictionary_term`, `update_dictionary_term`, `correct_transcript` | The screen shows `kubectl`. The transcript has "cube cuddle". The agent fixes the line, and the next transcript is right. |

### You stay in control

- **It runs on your Mac.** Your agent starts `annotate mcp` as a local process and talks to it on stdio. The server opens no port and needs no account. Your agent sends what it reads to its own model, as it does with your code.
- **Read-only, when you want that.** Use **Connect read-only** in the app, or `annotate mcp --read-only`.
- **One session, when you want that.** `annotate mcp --only "<session folder>"` serves that session and no other.
- **A private session stays private.** Mark a session with **Keep Away from AI Services**. The server does not list it and does not open it.
- **Small writes.** The work tools write two files in the session folder: `work.json` and `WORK.md`. A transcript fix keeps the original words. You can undo each dictionary change of an agent.
- **Your config is yours.** Annotate writes to an agent config only when you press Connect. Disconnect removes exactly that entry.

### Try it in 2 minutes

Click **Add Agent Demo**. Annotate adds "The Great Snack Budget Review", a made-up meeting of 80 seconds. It has 4 moments: a wrong number on a dashboard, a typo in a button, a word that the transcript got wrong, and a decision that conflicts with a sticky note on the screen.

Give the prompt to your agent. Annotate checks 5 facts while the agent works. The last check is "Read the sticky note". Those words are only in a screenshot, so it shows that your agent read a picture.

```sh
annotate demo add       # the same demo from the CLI
annotate demo prompt    # the text for your agent
annotate demo status    # the 5 checks
```

The server works with each MCP client that speaks stdio. It supports the protocol versions `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05`.
The full reference is [Annotate for agents](docs/agents.md): each tool, the CLI route, the Drive route and the rules for agents.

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
| **Agents** | An MCP server gives your agent each moment: the screenshot with ink, the words, the screen. The agent writes back action items, fixes and a summary. `SESSION.md` gives the same meeting as plain text. |

Pen on is always obvious: a pen cursor, a thin coral glow at the screen edge, and a filled menu bar icon.
Every interaction responds in less than 300 ms. Most respond in one display frame.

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
7. **Connect your agent.** Open Settings › Agents and press Connect. Ask it what you circled.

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
| [Annotate for agents](docs/agents.md) | The MCP server and its 17 tools, follow-ups, the demo, the CLI and Drive routes, the rules for agents |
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
| `Sources/AnnotateCore` | The rules: ink, undo, expiry, moments, UTC names, session folder, transcript merge. The MCP server is in `Agent/`. Portable Swift, tested on macOS and Linux. |
| `Sources/annotate` | The CLI, with `annotate mcp` |
| `Sources/AnnotateApp` | The macOS menu bar app |
| `Sources/AnnotateCapture` | Screen and audio recording |
| `Sources/AnnotateSpeech` | On-device transcript |
| `Sources/AnnotateDrive` | Google Drive sync |
| `Brand/` | Icon, menu bar glyphs, tokens |
| `docs/` | Guide, CLI, session format, spikes |

## License

To be decided by the owner. Dependencies are MIT, Apache 2.0 or BSD only. No GPL or AGPL code.
