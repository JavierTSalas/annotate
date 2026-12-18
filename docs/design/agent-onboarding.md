# Agent onboarding and the agent demo

Status: spec for PR 48, fourth pass. Same design system as `one-window.md`; it builds on the dictionary
tools of `dictionary-and-cues.md`.

The person's words, in short: a world-class agent onboarding. A demo, like a starting guide, with something
funny in that first meeting; hardcode it. "You annotate, and then you can have it test to see. Your agent
should say something like this." An empty session with a button "Add agent demo". Show off the agent UI
features. CTAs in the app to set it up. Super seamless.

The promise to keep: **from an empty app to "my agent just did real work on a meeting" in under two
minutes, without reading documentation.**

## 1. The flow

1. **Entry.** The empty library shows two cards: "Record a meeting" and "Try the agent demo" (coral).
   The same entry is in the sidebar ("Agents", with a dot until an agent is connected), in Settings >
   Agents, in the ⌘K actions ("Add the agent demo"), and as the last optional step of first-run onboarding
   ("Meet your agent"). After the first real recording ends, its notification and its review offer
   "Have your agent review it".
2. **Add the demo.** One click writes the demo session (section 2) and opens it. It appears at once; the
   short video renders in the background. The review shows a guide card with four steps and progress dots,
   in the onboarding style.
3. **Step 1, look.** "This is a meeting with ink. Click a moment." Clicking any moment completes the step.
   The person may also draw one stroke on the demo's last screen in the playground to make a moment of
   their own ("Now you: circle the sticky note"). Optional, it never blocks.
4. **Step 2, connect.** The agents found on this Mac, each with one button (section 4). Connected agents
   show a check. "Use another agent" shows the config to copy.
5. **Step 3, ask.** The prompt in a card with Copy, and "Run it for me" for a connected CLI agent.
6. **Step 4, watch.** The Work tab fills in live while the agent writes. Five checks light up one by one
   (section 3). Beside them the card "Your agent should say something like this" with the expected answer.
   When all checks pass: a small celebration in the onboarding style (the mark draws itself, 600 ms, none
   with Reduce Motion), the done cue if sounds are on, and two next steps: "Record a real meeting" and
   "Remove the demo".

Every step can be skipped, the guide can be closed and reopened ("Agent guide" in the review header of the
demo), and nothing in it is modal.

Built in Core: `AgentGuide` (`AnnotateCore/Demo/AgentGuide.swift`) is the model of the guide, a pure function
of `AgentGuide.Input`. It gives the four cards (`Card`, with `State` and `Action`), `current`, `dots`, the
five rows of step 4 (`CheckRow`, with a hint on the first open check), `checksLine`, `stallHint` (the 45 s
hint of section 3), `finish`, the prompt and the expected answer. `AgentGuide.entry(_:demoAdded:agentConnected:)`
gives the words and the action of each entry point (`Entry`). The app draws what the model gives.
An agent can do the work at any time: when check 1 passes, the guide goes to step 4, and when all five
pass, the guide is complete. `AgentLiveLine` (`AnnotateCore/Demo/AgentLiveLine.swift`) gives the live line
("Claude Code · reading moment 3…") and "Claude Code is working…" from `agent-activity.json`, for 30 s
after a call. For the number, each entry of that file has an optional `hint`.

## 2. The demo meeting (hardcoded)

Title: **The Great Snack Budget Review**. 1 min 20 s. People: Priya Raman (Finance), Otto Lindqvist (Office
Ops), and Me. A "Demo" chip marks the session everywhere. It is funny, and each moment is a real use
case: a wrong number, a typo in a UI, a misheard technical word, and a conflict between what was said and
what was on screen.

The four screens are drawn in code, no stock assets, no real brands, and look like plausible apps.
Built: `AnnotateCore/Demo/DemoScreens.swift` draws them at 1440 x 900 on a small canvas of its own
(`DemoCanvas`: a 5 x 7 font, flat colours, an indexed PNG encoder), so the bytes are the same on each
platform and `annotate demo add` works without the app. The ink of each moment comes from the same
layout numbers as the drawing. The video is those stills with the ink drawn on, written by the app with
AVAssetWriter at a low frame rate, no audio (`DemoScreens.canvas(scene:ink:)` gives each still;
`DemoSession.recordingURL` is the file). The transcript is hardcoded (`DemoMeeting.lines`).

| # | At | Screen | Ink | Said | Use case |
| --- | --- | --- | --- | --- | --- |
| 1 | 0:14 | "Snack Budget · Q4" dashboard. A table of line items. Sparkling water: **$48,210.00**. A small column "Last quarter" shows $479.80 for it. | A circle round $48,210.00 | Priya: "Why did we spend forty-eight thousand dollars on sparkling water?" Me: "That one. I think somebody moved a decimal." Otto: "For the record, it is very good sparkling water." | A wrong number on a dashboard |
| 2 | 0:33 | "SnackBot" ordering page with a big button that reads **Order Cofee** | An underline under "Cofee" | Me: "And the button still says coffee with one F." Priya: "It has said that since March." | A typo in a UI |
| 3 | 0:52 | A terminal: `kubectl rollout restart deploy/espresso-api` and the line `deployment.apps/espresso-api restarted` | A box round the command | Otto: "When the machine hangs I just run cube cuddle rollout restart on the espresso API." Me: "That is the fix? Write that down." | The transcript mishears a technical word; the screen has it right |
| 4 | 1:10 | A team calendar. Tuesday has "Taco Tuesday". A yellow sticky note in the corner: **"DO NOT MOVE TACO TUESDAY. — Otto"** | An arrow from Tuesday to Thursday | Priya: "Taco Tuesday moves to Thursday this week. The name stays." Otto: "Fine. I will tell everyone." | What was said conflicts with what is on screen |

The transcript stores "cube cuddle" as the recognizer would. Screen context is filled in for each moment
(app, window title, a made-up local URL), so `add_action_item` gets its screen fields.

**The prompt** (step 3), one paragraph, plain words:

> Use the Annotate tools. Open the session "The Great Snack Budget Review". Go through each moment and look
> at its screenshot. Add an action item for each problem you find, with the screen and a theme. If the
> transcript got a word wrong, fix it and add the word to the dictionary. If a screen conflicts with what
> was said, add a note to its action item. Then set a summary, and tell me what the sticky note on the
> last screen says.

(The sentence about the conflict puts the words of the sticky note into `work.json`, where check 5 reads them.)

**"Your agent should say something like this"** (the expected-answer card; wording will differ):

> I went through the 4 moments of The Great Snack Budget Review.
> - **A1** Sparkling water shows $48,210.00. Last quarter was $479.80, so this is a decimal error: it should be $482.10. (Snack Budget dashboard, 0:14)
> - **A2** The button says "Order Cofee". It should say "Order Coffee". (SnackBot, 0:33)
> - **A3** The fix for a hung machine is `kubectl rollout restart deploy/espresso-api`. The transcript said "cube cuddle"; I corrected it and added **kubectl** and **espresso-api** to the dictionary. (Terminal, 0:52)
> - **A4** Taco Tuesday moves to Thursday. Otto tells everyone. (Team calendar, 1:10)
>
> One thing to check: the sticky note on the calendar says "DO NOT MOVE TACO TUESDAY. — Otto", but in the meeting Otto agreed to move it. I left A4 open with a note.

## 3. The live checks

The app watches `work.json`, the transcript and the dictionary of the demo, and lights each check when it
becomes true. Checks are on facts, never on wording. Built: `DemoChecks.progress(folder:dictionary:activity:answer:)`
returns a `DemoProgress` (pure, tested with a scripted agent over JSON-RPC):
1. "Read the meeting": an MCP client called a tool on the demo (`agent-activity.json` has the client name
   and the time), or work is there.
2. "Looked at the screens": the screenshot of each of the 4 moments went to the client (the server notes the
   moment of each image it returns), or an action item is linked to each of the 4 moments.
3. "Caught the misheard word": the transcript line of moment 3 is corrected to contain `kubectl`, or the
   dictionary has `kubectl` from the demo.
4. "Wrote a summary": `summary` is set.
5. "Read the sticky note": an item, a note, the log, the summary, or the last answer of a run that Annotate
   started says what the note says: "do not move", "don't move", "not to move" (case-blind). The word
   "sticky" alone does not count, because the prompt has it. This check proves that the agent read an image,
   since those words are in no text file of the session (a test checks that).

If nothing arrives 45 s after Copy or Run, the card shows one calm hint with a fix, in this order: the agent
is not connected ("Ask it: which Annotate tools do you have?"), the agent asked for permission in its own
window, or the run failed (show the last line of its output). A failed check never turns red; it waits.
"Reset demo" puts the session back to its first state (work, transcript fix and demo dictionary terms removed).

## 4. Connecting an agent

Settings > Agents, and step 2 of the guide. One row for each agent found on this Mac: Claude Code, Codex,
Claude desktop, Cursor, VS Code, and "Other".
- **State**: Not installed, Not connected, Connected (with the tool count from a real handshake).
- **Connect**: shows exactly what will change ("Adds a server named annotate to ~/.claude.json" or the
  command it will run), then does it on the click and verifies with a handshake (initialize + tools/list
  against the `annotate` binary inside the app bundle). **Disconnect** removes exactly that entry.
  The app writes nothing to an agent's config without that click.
- **Copy config**: the JSON or TOML snippet for agents the app cannot write to.
- **Read-only switch**: connect with `--read-only` for agents that should not write work.
- Use the real config formats and commands of each agent on this Mac (`claude mcp add --help`,
  `codex mcp --help`, the Cursor and Claude desktop config files); verify, do not guess.
- "Run it for me" starts the agent's CLI in the background with the prompt and the Annotate server, shows
  a compact live log line ("Claude Code · reading moment 3…") from the MCP calls, and a Stop button.
  The run uses the controlled context (`LocalAgentContext.swift`), and the agent sees the demo only.
  Built: `DemoSession.runJob(folder:annotate:dictionary:)` gives the job. Its one tool is
  `annotate mcp --root <sessions> --only <demo folder name> --dictionary <support>/demo-dictionary.json`:
  the server lists and opens the demo and no other session, also not by a path or by `latest`, and it
  serves a dictionary of its own, because the dictionary of the person holds the names of real people.
  `DemoChecks` reads both dictionaries. Reset and Remove delete the dictionary of the run.

## 5. The agent features the demo shows off (build these)

- **Work tab** in the review, first when work exists: the summary card; action items grouped by screen with
  status chips (open, in progress, done, won't do), owner, themes, the moment thumbnail (click seeks), notes
  and status history; the work log as a timeline with the agent's name and time. Filter by status and theme.
  The person can change a status, edit a title and add a note; that writes `work.json` with author "me".
- **Live**: new and changed items fade in with a short coral edge. "Claude Code is working…" in the review
  header while the lock file or a write is fresh (30 s).
- **Timeline**: action items show as small squares on the speaker timeline next to the moment markers.
- **Transcript**: corrected words carry the dotted underline with "Fixed by Claude Code · Undo".
- **Library**: a sidebar scope "Open items" with a count; rows show an open-items count; ⌘K finds action
  items and summaries.
- **Notifications**: "Claude Code finished: 4 items, 1 open question" when a work pass sets a summary.

## 6. Demo hygiene

- The demo is a normal session folder that passes `annotate sessions verify`, with `"demo": true` in
  `session.json` (document it in `docs/session-format.md`).
- It never syncs to Drive, never counts in Storage, never joins the calendar, and is left out of "smart
  search" provider calls. Dictionary terms learned from it are tagged `demo` and go away with it.
- "Remove the demo" moves the folder to the Trash after one confirmation. It can be added again at any time.
- The CLI can do the same: `annotate demo add|reset|remove`, so the docs and tests use the same content.

## 7. Tests and the real check

- The generator is deterministic: same bytes for the JSON files and the screenshots at a fixed scale.
- A scripted "fake agent" over JSON-RPC performs the expected pass; a state-machine test sees the five
  checks turn on in order, and Reset turns them off.
- Connect and Disconnect write only inside a temp HOME in tests, for each agent format.
- Snapshots, light and dark: the empty library with both cards, each guide step, the Work tab mid-pass and
  complete, Settings > Agents. 200 ms budgets: add the demo (shown before the video is ready), open the
  Work tab with 200 items, change a status, each guide step.
- **Real agents, on the Mac**: run the prompt with each installed agent CLI against the demo in a temp
  root, with a temp MCP config (`--mcp-config`, `--strict-mcp-config` for Claude Code, the equivalent for
  Codex), never the person's real agent configs. All five checks must pass with each agent. Put each
  agent's real answer in the report next to the expected card, and tune the screens, the tool
  descriptions and the server instructions (not the checks) until a small, cheap model passes too.

## 8. Built in the app (PR into the redesign branch)

- `Sources/AnnotateApp/Agents/`: `DemoCenter` (add, open, watch, "Run it for me", reset, remove, the video),
  `AgentGuideViews` (the guide card drawn from Core's `AgentGuide`, the welcome cards, the onboarding step),
  `AgentsModel` (Settings › Agents and step 2), `WorkViews` (the Work tab and `WorkModel`, which reads
  `work.json` again when it changes).
- Connect is `AgentConnector` in Core (`Sources/AnnotateCore/Agent/AgentConnectors.swift`). The first click
  shows the change; only the second makes it. Claude Code and Codex: their own `mcp add` / `mcp remove` when
  the command line is found, else the file. Claude desktop, Cursor: `mcpServers` in their JSON file. VS Code:
  `servers` with `"type": "stdio"` in the user `mcp.json`. Codex file: a `[mcp_servers.annotate]` table; every
  other line stays. A JSON file with comments is left alone ("copy the config"). After Connect, a handshake
  (`initialize` + `tools/list`, no tool call) gives the tool count.
- `ANNOTATE_AGENT_HOME` puts every agent config under another folder. Tests set it; a test run without it
  gets an empty temporary home, so it never reads the agent configs of the person.
- "Run it for me": at most 10 runs for each launch of the app. No test starts a real agent.
- Not built yet: "Have your agent review it" after the first real recording, the notification when a work
  pass sets a summary (part 2 posts notifications), corrected words with "Fixed by … · Undo" in the
  transcript, item squares on the speaker timeline, ⌘K over action items.
