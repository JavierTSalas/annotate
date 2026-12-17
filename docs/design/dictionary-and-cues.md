# Smart dictionary, speech engine, AI providers, notifications and audio cues

Status: spec for PR 48, third pass. It follows `one-window.md` and uses the same design system.
The person's words, in short: the custom dictionary must be configurable and not "Claude Code first"
(Codex, Claude, OpenRouter, whatever is installed; see the Prospector repo for reliable structured
output). Do a pass on the audio: FluidAudio / Parakeet for speech-to-text with the dictionary. A smart
dictionary that updates itself from what is shown and said, stays live, and shows in the UI. Nice
notifications, above all when a recording starts and ends. Beautiful audio cues, "nothing AI slop".
Smart search on. Better onboarding for it. One coherent, beautiful design system.

Today: speech is Apple `SpeechAnalyzer` / `SpeechTranscriber` only (`Sources/AnnotateSpeech`). Insights
call `claude -p` only (`SessionInsights.swift`). There are no notifications and no sounds.

## 1. AI providers (not Claude Code first)

`AnnotateCore/AI`: one protocol, many providers, one structured-output path.

```swift
public protocol AIProvider: Sendable {
    var id: String { get }                      // "claude_code", "codex", "openrouter", "openai_compatible"
    func isAvailable() async -> AIAvailability  // installed? signed in? key present?
    func complete(_ request: AIRequest) async throws -> AIResponse   // system, user, JSON schema, model, timeout
}
```

- **Claude Code CLI** (`claude -p --output-format json`), **Codex CLI** (`codex exec` with its output schema
  option), **OpenRouter** (HTTPS, key in the Keychain, any model id), **OpenAI-compatible endpoint**
  (base URL + key; covers local servers such as Ollama and LM Studio).
- Detection finds what is installed (the Mac app does not get the shell PATH; reuse the lookup of
  `SessionInsights`). No provider is preferred in code: the first run lists what was found and the person
  picks. Settings > AI shows each provider with its state, a model field and a "Test" button.
  "Test" runs `AISelfTest.run(provider:model:)`: one call with a fixed sentence and no text of a session,
  no retry, at most one repair turn. The row then shows `Report.line`: "Works. 1.2 s, <model>." or the
  problem, ready to read. The click beside the name of the destination is the yes for that one call.
- **Reliable structured output**, the way the Prospector repo does it (`src/agent/schema.ts`,
  `src/agent/providers/openrouter.ts`, `retry.ts`). The pattern, to write again in Swift (copy no code):
  1. The answer is never free text. Each job has one terminal tool, for example `submit_dictionary_terms`,
     whose parameters are a JSON Schema with `additionalProperties: false` on every object and every field
     in `required` (nullable types for optional values), so the provider's strict mode accepts it.
  2. The call forces that tool (`tool_choice` on HTTP providers, with OpenRouter's
     `provider.require_parameters: true`, and one automatic fallback without the forced choice when an
     upstream model answers 400). CLI providers use their schema option (`claude -p --json-schema`,
     `codex exec --output-schema`) and get the same schema.
  3. Validate in three layers: JSON syntax, the strict schema (unknown keys are errors), then domain rules
     (a term appears in the evidence given, a line number exists, confidence is 0 to 1).
  4. On a validation error, send the errors back as the tool result and let the model submit again:
     2 repair turns at most, then a typed error. Nothing half-valid is stored.
  5. Transient errors (429, 5xx, network) retry with backoff and jitter inside a time budget and are marked
     `retryable`; the job goes back to the queue instead of failing the session.
  Every call has a timeout, an output-token cap and a log line (provider, model, ms, tokens, outcome).
- Session insights (title, summary, topics, chapters) and the dictionary jobs below all use this path.
  `session_insights_model` becomes `ai_provider` + `ai_model` (migrate old values: haiku/sonnet → claude_code).
- Privacy line in the UI for each provider: what leaves the Mac (transcript text, window titles; never audio
  or video) and where it goes. A CLI provider uses the person's own login. "Off" stays possible.

### No text leaves the Mac without a yes

Each provider says if it leaves the Mac (`AIProvider.leavesDevice`) and where the text goes
(`destination`: "Anthropic, through Claude Code", "OpenAI, through Codex", the host of an HTTP endpoint).
A local agent leaves the Mac: it runs here, but it sends the text to its service. Only an HTTP endpoint
on localhost stays.

1. The first pick of such a provider opens a sheet: "This sends text off your Mac". It says what goes
   (transcript, window titles, text on screen), what never goes (audio, video, screenshots), and where.
   Choices: "New sessions only" (default) or "All N sessions". Cancel is the default button.
2. The yes is stored as `AIConsent` (provider, destination, scope, time). Another provider or another
   endpoint needs a new yes. `covers(sessionStartedAt:)` keeps older sessions in for "New sessions only".
3. The loop reads the gate before each call (`StructuredOutput.run(…, consent:)`), so a switch to
   "On this Mac" or to off stops the retry and the repair calls. Without the yes the call throws
   `AIFailure.noConsent` and no request is made.
4. A switch also cancels the task. `LocalAgentRunner` stops the agent process on cancellation.
5. A session can be kept on this Mac for good ("Keep this session on this Mac"). No job sends it.
6. Tests never send a real session to a provider.

### The AI pass of the dictionary

Built: `AnnotateCore/AI/DictionaryAIJob.swift` (tool `submit_dictionary_terms`), on the one AI path.
- It gives the model the numbered transcript, the people, the window titles and the text read from the
  screens, and the terms that Annotate knows.
- The model cannot invent a term. Each term must be in the screen text or the people. Each heard form must
  be in the transcript line that the model names. A term that Annotate knows is refused. Errors go back
  to the model (2 repair turns), then a typed failure. Nothing half-valid is stored.
- A find is only **suggested** (`SmartDictionary.suggest`), with its heard forms. A suggestion changes no
  transcript. The person accepts it or ignores it. An active term never gets a heard form from this pass.
- The rules of a session are in `StructuredOutput.run(session:startedAt:…)`: a session marked "Keep Away
  from AI Services" goes to no provider that leaves the Mac (`AIFailure.kept`), and a yes for new sessions
  only does not cover an older session. The demo is never sent.
- A log line holds the place of a validation error, never its words.

### A local agent runs only in a controlled context

The person's words: "if they have a local agent isolate it in our new controlled context".
A local agent (Claude Code, Codex) is a program with the person's whole setup behind it: hooks, skills,
plugins, servers, memory, instruction files. A plain `claude -p` run loads all of that. A run from Annotate
loads none of it. `AnnotateCore/AI/LocalAgentContext.swift` is the one path for every such run:

1. **A folder of its own**: `<support>/agent-context/<uuid>/`, mode 0700, empty but for the files of the run,
   removed after the run. Leftovers of a crash go at the next start (`AgentContext.sweep`).
2. **Only the text that Annotate gives**, on standard input. Never as an argument: `ps` shows arguments.
3. **No tools.** Claude Code: `--tools ""`, `--disallowedTools "mcp__*"`, `--strict-mcp-config`. Codex:
   `--sandbox read-only`, and the check of rule 6 stops the run at the first command.
4. **Nothing of the person's agent setup loads or changes.** Claude Code: `--safe-mode` (no CLAUDE.md, skills,
   plugins, hooks, servers, commands, agents, memory), `--setting-sources user`, `--disable-slash-commands`,
   `--no-chrome`, `--no-session-persistence`, `--system-prompt` (Annotate's own prompt replaces the default).
   Codex: `--ephemeral`, `--ignore-user-config`, `--ignore-rules`, and for the run `-c features.apps=false`,
   `features.browser_use=false`, `features.computer_use=false`, `project_doc_max_bytes=0` (no AGENTS.md; to
   verify on a Mac before the Codex provider ships). Annotate writes no agent config file.
   `--bare` is not used: it does not use the claude.ai sign-in.
5. **A short list of environment values**: home, language, proxy, and the sign-in names of that agent
   (`ANTHROPIC_`, `CLAUDE_CODE_`, `AWS_`, `GOOGLE_`; or `OPENAI_`, `CODEX_`). Tokens of other tools stay out.
6. **Annotate reads what the agent reports** (`AgentStreamCheck`). Claude Code runs with
   `--output-format stream-json --include-hook-events`: its first event lists the tools, servers and skills
   that loaded. A tool, a server, a skill, a hook, another folder, or a tool call that Annotate did not give
   stops the process at once, and the answer is not used. An item kind of Codex that the check does not know
   counts as a violation. Measured on Claude Code 2.1.337: tools, servers, skills and commands are empty, no
   hook runs, and the person's plugins are listed as turned off (so a listed plugin is no violation).
   Not in Annotate's control, and said in Settings: the agent's own telemetry to its maker, and the policy
   of an organization that manages the Mac.
7. **No isolation, no run.** An agent that does not know one of the flags is not started in a plain way.
   The person sees "Update Claude Code to use it with Annotate".

The demo of the agent guide ("Run it for me") is the one case with a tool: one Annotate server that sees
only the demo folder (`ScopedServer`), passed for that run (`--mcp-config` in the run folder; `-c` for Codex).
The person's own agent, when they connect it to Annotate themselves, is their context, not this one.

Settings > AI says this in one line for each local agent: "Runs apart from your setup: no tools, no hooks,
no memory. It gets the transcript text and nothing else." HTTP providers (OpenRouter, an OpenAI-compatible
endpoint) are not agents: they get one request and have no access to the Mac.

## 2. Speech engines

`SpeechRecognizing` already is the seam. Add an engine setting `speech_engine`: `apple` | `parakeet`.
- **Parakeet (FluidAudio)**: Swift package `FluidInference/FluidAudio` (Apache 2.0, pin the current
  release, ASR-only traits so TTS and diarization stay out of the binary), on device on the Neural Engine.
  Its README recommends `parakeet-ultra-coreml` over the default `parakeet-tdt-0.6b-v3-coreml`; measure
  both. Use its CTC custom-vocabulary boosting for the dictionary terms. The model downloads once from
  Hugging Face (a new network host: say so in `docs/privacy.md` and in the UI, with the size and a
  progress bar; the app never downloads without a click). Check each model's licence before shipping it.
- **Apple**: stays the default until a model is downloaded. Feed dictionary terms through the
  contextual-strings support of the Speech framework where the API allows it.
- **The download is optional, and onboarding offers it.** The person's words: "make dl optional an
  onboarding". One onboarding step: what it is (better transcripts, on this Mac), the facts (632 MB, one
  time, from huggingface.co/FluidInference, stored in Annotate's support folder, no audio leaves the Mac),
  "Download" and "Not now". "Not now" is a full choice: onboarding goes on, and nothing asks again.
  Nothing downloads without that click: not at first start, not at the first recording, not in a test.
  The download shows progress and bytes, can be cancelled and started again, and does not block the
  next steps. Settings has the same control: state, Download, Remove model.
- **Decision (17 Dec): Parakeet when its model is on the Mac, Apple as the fallback.** The person read
  the first numbers and wrote: "Use whichever one you think is better." On simulated software talk Parakeet
  had 13.6% wrong words against 20.0% (10.0% with the dictionary), noisy 17.1% against 29.3%, and it was
  about 3 times faster. Everyday talk was equal (1.1%). Open: person names ("Dana" came out as "Ainer");
  test the dictionary for names. Settings shows which engine is in use and lets the person change it.
  An old session gets a new transcript only on the person's click.
- Compare both on the person's real sessions (read only): word error on 3 sessions against a hand check of
  20 dictionary terms, speed, memory. Put the numbers in the report; recommend a default.
- Re-transcribe: "Transcribe again with <engine>" on a session; the old transcript is kept as a version.

## 3. The smart dictionary

A living list of the words this person's meetings use: product names, people, acronyms, code words.

**Store**: `dictionary.json` in Application Support (and readable by the CLI: `annotate dictionary list|add|remove|export`).
Each term: `text`, `sounds_like` (misheard forms seen), `kind` (person, product, acronym, code, other),
`sources` (where it was seen, with counts), `first_seen`, `last_seen`, `uses`, `state`
(`suggested` | `active` | `ignored`), `pinned`.

**Where terms come from** (all on device unless marked):
1. People: calendar invitees and participants of sessions.
2. What is shown: window and page titles of screen context; text in moment screenshots via Vision OCR
   (only tokens that look like names: CamelCase, ALLCAPS, words with digits, words not in the system lexicon).
3. What is said: tokens the recognizer gave low confidence, and words next to a correction.
4. Corrections: when the person edits a transcript line, the pair (heard → meant) is learned at once.
5. **Agent work, the strongest signal.** What an agent writes into a session through the work tools
   (`work.json` / `WORK.md`: the summary, action item titles and notes, screen names, themes, the work log)
   is treated as checked: the agent saw the screenshots and the context, and it knows the transcript can
   be wrong. Every name-like token in agent text becomes `active` at once, with source `agent` and a link
   to the item it came from. When an agent word sounds like a transcript token near the same moment
   (edit distance on a phonetic key), the transcript token is stored as its `sounds_like`, so the next
   recognition and the replace pass get it right. The library watches `work.json`, so this runs as soon
   as the agent writes, not at the next launch. Screenshots count the same way when the agent names what
   is on them (`screen_name`), and OCR of the screenshots stays a source of its own (item 2).
6. AI pass (provider of section 1, optional): given the term candidates and transcript excerpts, return
   structured `{term, kind, sounds_like[], confidence, evidence}`. It proposes; it never edits text alone.

**The agent can read and write the dictionary** (MCP server and CLI, same rules for both):
- `read_dictionary` (filter by state, kind, text): the terms with `sounds_like`, sources and uses.
- `add_dictionary_term` (`text`, `kind`, `sounds_like[]`, `evidence`: session + moment or line): active at
  once, source `agent`. `update_dictionary_term` (rename, add `sounds_like`, change kind, set `ignored`).
- `correct_transcript` (`session`, `line` or time, `from`, `to`, optional `term`): fixes one place, keeps
  `original_text`, and teaches the pair. This is the only way an agent changes transcript text.
- `read_transcript`, `read_timeline`, `read_moment` and `SESSION.md` say in one line that the transcript
  is machine-made and may mishear names and technical words, attach the dictionary terms that occur in
  the range, and mark corrected words, so the agent trusts screenshots over words where they differ.
- Limits: an agent cannot delete a term the person pinned or typed, and cannot un-ignore a term the person
  ignored; it gets a clear tool error instead. Every agent change is in the Dictionary view under
  "Added by agents" with its evidence and Undo, and counts toward the "new words" notification.
- CLI twins: `annotate dictionary list|add|update|remove|export`, `annotate transcript fix`.
- Docs: `docs/agents.md` gets a "Dictionary" section, and the tool descriptions tell the agent when to
  call them ("when a screenshot shows a name the transcript spells differently").

**How terms are used**:
- Before recognition: active terms go to the engine as vocabulary.
- After recognition: a deterministic pass (`TranscriptFixer.apply`) replaces known `sounds_like` forms
  (word-bounded, case kept). The same pass writes a term that has a capital inside it (`HubSpot`,
  `OpenRouter`, `SwiftUI`, `NSHostingView`) where the recognizer wrote its parts apart or in another case
  (`hub spot`, `Swift UI`, `NS hosting view`, `hubspot`). No stored form is necessary for that. Parts that
  are common words stay apart (`linked in`, `we work`, `face time`); those terms match in one piece only.
  With a lexicon (`isKnownWord`), an ordinary word is not rewritten to a term that differs only in its
  capitals (`react` stays). Each of these fixes is a normal fix: it shows, and it can be undone;
  then the optional AI pass proposes fixes for technical typos ("cube control" → "kubectl") as structured
  edits `{line, from, to, term, confidence}`. Edits above the threshold apply; the original text stays in
  the transcript file (`original_text`), so every fix can be undone and is shown with a dotted underline.
- Search: active terms and their `sounds_like` forms are search synonyms.

**Self-updating rules**: a candidate seen in 2 sessions or from 2 sources becomes `suggested`; a person,
a term from agent work, or a term the person accepts or types, is `active` at once; a suggested term unused for 60 days fades out;
`ignored` never comes back. Caps: 500 active terms, so the vocabulary stays effective.

**UI** (sidebar item "Dictionary", onboarding card style):
- Header: count, "Add word", search. Tabs: Active, New (suggested, with a count badge in the sidebar), Ignored.
- A row: the word, kind chip, "heard as …", where it was seen (thumbnail or session link), uses, last seen.
  Accept (Return), Ignore (Delete), edit inline. Multi-select. Undo for 10 s.
- In a transcript: fixed words carry the dotted underline; click shows "Heard: … · Undo · Add to dictionary".
  Select any word → "Add to dictionary" / "This should be …".
- After each session a quiet line in the review: "3 new words: Rummage, kubectl, Dana Ruiz · Review".

## 4. Notifications

`UNUserNotificationCenter`, with in-app toasts of the same wording when the window is in front.
- Recording started: "Recording · Q4 forecast review" (silent banner, no sound of its own; the cue plays).
- Recording ended: "Saved · 32 min, 4 moments" with actions Open, Show in Finder.
- Transcript ready: "Transcript ready · 3 new words" with action Review.
- Sync done or failed (failure only by default). Meeting detected keeps its existing offer.
- Settings > Notifications: a switch for each kind; all respect Focus. Permission is asked in onboarding
  with a preview of the real banner, never at a random moment. Never more than one banner per event.
- As built (`Sources/AnnotateApp/Notices`): `NoticeCenter` posts the notices of `Notices` with
  `UNUserNotificationCenter` (silent, `.active`, one category for each set of buttons), or shows them as a toast at the
  top right of the window when it is in front (`NoticeToasts`, same words and buttons). The "Recording" banner leaves
  Notification Center after 3 s, so that it is not in the video for long. "Saved" comes only for a session with a
  recording. A new kind, `new_words` ("New words · Rummage, kubectl"), is for words that an agent or the CLI adds outside
  a transcript: `DictionaryWatch` stats `dictionary.json` every 4 s and announces once the file is still; a word that
  "Transcript ready" counted is not announced again. The settings keys `notify_*` and `sound_*` give `NoticeSettings`
  (`AnnotateSettings.notices`), so the CLI and the page change the same values. In a test, a hand pass
  (`ANNOTATE_SILENT`, synthetic capture, a test settings file or sessions folder) or a bare program, no banner is posted
  and macOS is not asked. The page is Settings > Sounds & banners; the onboarding step is "Know when it records".

## 5. Audio cues

Short, quiet, musical, made for this product; no stock chimes, no speech, no synthetic "whoosh".
- A small family in one key (D major, soft mallet/felt-piano timbre, slight room, peak −12 dBFS):
  **start** two rising notes (D5 → A5), **stop** the mirror (A5 → D5, longer tail),
  **moment saved** one soft tick (optional, off by default), **new words** a single high A6 grace note,
  **error** two low muted notes (F#4 → D4), **done** a short rising figure (D5 → F#5 → A5) for "all checks
  pass". As built: start 340 ms, stop 430 ms, moment 120 ms at −18 dBFS, new words 270 ms, error 380 ms,
  done 600 ms. Fade-out without clicks, loudness matched within 3 dB.
- The cues are made in Core by `CueSynth` (`Sources/AnnotateCore/Cues`), not by a script, and no sound file
  is committed. `CueSynth.render` gives the samples and `CueSynth.wav` gives a 48 kHz, 16-bit, stereo WAV.
  The reasons: each machine gets the same bytes, and the tests run on Linux. The synth uses additive sine
  partials with an exponential decay for each, one partial a little out of tune for the mallet touch, and
  6 quiet early reflections for the room. It has no random number, no clock, and no system math library:
  its sine and its exponential are made from plain arithmetic, which is exact on each machine.
- Verify by analysis, not by ear alone: `CueAnalysis` gives duration, peak, loudness, DC offset, clipping,
  spectrum centroid, and start and end at zero. `CueTests` holds the limits. `annotate cues check` prints
  the table and `annotate cues export --out <folder>` writes the 6 files. Neither plays a sound.
- Never in the recording: the start cue ends before the system-audio tap starts; the stop cue starts after
  the tap stops. A test asserts that order.
- Settings > Sounds: on/off, volume (default 50 % of system), a Preview button for each cue.
  Do not play cues during automated tests or the hand pass; the person previews them in Settings.
- As built (`Sources/AnnotateApp/Cues/CuePlayer.swift`): one `AVAudioPlayer` for each cue, from `CueSynth.wav` in memory,
  start and stop loaded at launch. `playStart()` returns when the cue is over plus 60 ms for the speakers
  (`CueTiming.waitBeforeCaptureMs`), and `SessionHost` starts the capture after it; `playStop()` runs after the capture
  stopped. `NoticeAppTests.testACueIsNeverInTheRecording` asserts that order. The player is silent under XCTest, with
  `ANNOTATE_SILENT=1`, with synthetic capture, and with a test settings file or sessions folder: it writes down the cue
  and keeps its timing. A refused Record plays the error cue; the moment tick plays only with `sound_on_moment`.

## 6. Smart search on, and its onboarding

- Smart search (insights + dictionary AI pass) is on when a provider is available. For this person: turn it
  on now with the provider found on the Mac, and report which.
- Onboarding gets one new step after the Drive step, "Make it searchable": what it does in one sentence,
  the providers found with their privacy line, a model choice with a sane default, "Turn on" (coral) and
  "Not now". Then a notifications step with the banner preview and the start cue Preview button.
  Same visual language as the other steps; the step count updates. "Show again" from Settings works.
- The sidebar footer shows provider and state ("Smart search · Codex · up to date"), never just "off".

## 7. Design system

One file of tokens and components (`DesignSystem/`): colors (Palette), type scale, spacing (4-pt grid),
radii, motion, and the components Button (primary, quiet, small), Card, Chip, SearchField, Row, Toast,
EmptyState, SectionTitle, Toggle row. Onboarding, the main window, the dictionary, toasts and the permission
guide all build from it. A gallery test renders every component in light and dark to one snapshot.

## 8. Tests and budgets

- Provider tests with fake transports: schema validation, repair turn, timeout, each provider's request shape.
- Dictionary tests: learning rules, fade-out, deterministic replace keeps case and boundaries, undo.
- Agent tests over JSON-RPC: a term added by `add_action_item` text shows up active with source `agent`;
  `add_dictionary_term`, `update_dictionary_term` and `correct_transcript` round-trip; the limits return
  tool errors; `read_transcript` carries the note and the terms. `sessions verify` still passes after each.
- Every new interaction under 200 ms on a 200-session library and a 500-term dictionary.
- Accessibility: labels, keyboard for every dictionary action, contrast test covers new colors.
