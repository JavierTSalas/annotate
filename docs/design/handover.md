# Hand-over, 17 Dec 2026

For the four threads that branch from `claude/project-thread-b5y76w`: (1) dictionary and speech,
(2) notifications and cues, (3) smart search and AI providers, (4) agent onboarding and the demo.
No context is necessary to read this. Delete this file when the four parts are merged.

## State

- The shared base is commit `c8dc056`. On the Mac: 639 tests, 6 skipped, 0 failed, highest interaction 88 ms.
- Three lanes were started and stopped while they were still reading. **They wrote no code.** What exists for
  parts 2, 3 and 4 in the app is only the shared base below.
- The base puts each part in its place in the window with a **starter view that is almost empty**. Do not install
  a build of this branch on the Mac before the parts are merged: it has empty pages.
- Installed on the Mac: `a147b48`. An install needs a new yes from the person.

## What the base has

Each starter has its final name and its parameters. Fill the files in your folder; the shared files
have the one line that shows them.

| Part | Folder in `Sources/AnnotateApp` | Types that the window uses |
| --- | --- | --- |
| 1 | `Dictionary/` | `DictionaryModel` (`newCount` is the number in the sidebar), `DictionaryView(model:open:)` in `DictionaryView.swift` |
| 2 | `Notices/`, `Cues/` | `NoticeCenter.shared`, `NoticeToasts(state:)`, `NoticesPane(store:)`, `NoticesStep(model:)`, `CuePlayer.shared` |
| 3 | `Dictionary/` | `AIPane(store:state:)`, `SearchableStep(model:)`, `NamesFooter(state:)`, `InsightsWorker`, `ConsentSheet` (the last three moved here with no change of behaviour) |
| 4 | `Agents/` | `DemoCenter`, `WorkModel(folder:isDemo:)`, `WorkPanel(model:review:state:)`, `AgentsPane(store:state:)`, `AgentDemoStep(model:)`, `AgentConnection` (moved here) |

- Onboarding has 12 steps: draw, hotkey, screen, microphone, system audio, speech, context, drive,
  **searchable, notices**, meet tip, **agent**. The bold steps are optional starters. `OnboardingFacts.noticesAnswered`
  passes over the notices step when the person has answered macOS already.
- Settings pages: `notices` ("Sounds & banners", one page for both), `ai` ("Smart search"), `agents` ("Agents").
- Search actions "Open the dictionary" and "Try the agent demo" (calls `DemoCenter.open(in:)`).
- The Work tab shows for the demo and for a session with `work.json`. The group "Open items" is in the sidebar.
- `SessionHost.beforeCapture` (awaited before the capture starts) and `afterCapture` (after it stopped) call
  `CuePlayer.playStart()` and `playStop()`: this order keeps a cue out of the recording. The order test is not written.
- `PostSession` calls `NoticeCenter.recordingStarted`, `recordingEnded` and `workDone(outcome)`. `Outcome.newWords` is
  there for part 1 to fill.
- The demo never syncs (`SyncEngine.enqueue` refuses it), never counts in Storage, gets no name from a model, is no
  short clip, and has a "Demo" chip in the list (`LibraryEntry.isDemo`).

### PR 51 and this base

PR 51 registered its own page before this base was pushed. The merge is done: the starter `DictionaryPage` is gone and `KeptPages.swift` shows `DictionaryView`. The plan of that merge, for the record:
- `Dictionary/DictionaryModel.swift`: take the version of PR 51. Keep the name `newCount`, or change the one use in
  `Sidebar.swift`. Delete the starter `Dictionary/DictionaryPage.swift` and show the view of PR 51 in `KeptPages.swift`.
- `SessionsState.swift`: one page case `dictionary`, one property `dictionary`; keep `demo` from the base.
- `GlobalSearch.swift`: one action `dictionary`; keep `agentDemo` from the base.
- `Sidebar.swift` merges by itself, but then has the Dictionary row two times: keep one.

## Part 1: speech, what is done

Built, tested and on the branch:
- **Package**: FluidAudio `0.18.7` (exact, `traits: []`), in the target `AnnotateSpeech`.
- **Model**: Parakeet Ultra, `huggingface.co/FluidInference/parakeet-ultra-coreml`, revision
  `95eaa59a39d4394f047a4dc5cce480388a60d1b6`, 632,314,500 bytes, licence CC BY 4.0 (credit in `ParakeetModel.credit`).
  On disk: `~/Library/Application Support/Annotate/speech-models/parakeet-ultra`. It is there on this Mac. Do not
  download it again. `ParakeetModel` has state, size, download and remove; loading uses no network.
- **Setting**: `speech_engine` = `parakeet` (default) or `apple`.
- **Fallback rule** (`SpeechEngines.engine`): Parakeet when the setting is `parakeet`, the model is on the disk and the
  language is one that it knows; else Apple. `FallbackRecognizer`: an error of Parakeet gives the work to Apple, so
  that a recording always gets a transcript. Settings says which one is in use and why (`SpeechModelCenter`).
- **Vocabulary path**: `DictionaryStore` → `SmartDictionary.vocabulary()` → `SpeechEngines.choose(dictionary:)` →
  `ParakeetRecognizer(vocabulary:)` → FluidAudio `setCustomVocabulary`, boost 2. The default of 4.5 changed other words
  ("Claude Code" became "Cloud Code"). Give the right spelling only: aliases of misheard forms are boosted too. Apple's
  recognizer gets no words, because they changed nothing in the test.
- **After recognition**: `SessionTranscriber` runs `TranscriptFixer.apply(..., isKnownWord:)` with the word list of macOS
  (`AnnotateSpeech/EnglishWords.swift`). `annotate transcribe --audio` does the same.
- **Optional download**: onboarding step 6 (`Onboarding/SpeechStep.swift`), Settings > Recording > Transcript, and
  `annotate transcribe --prepare --engine parakeet`. Nothing downloads without a click or that command.
- **Word-error test**: `scripts/speech-bench/` (README, sentences and results; the audio is made by `say`, into a folder
  that you give). Software talk: Parakeet 13.6 % wrong, 3.6 % with 28 dictionary words. Names: 35.0 %, 28.8 % with the
  dictionary. Misheard forms help most: 8.8 % in a calculation that took the forms from its own output, so it is too good.

Not done: the app does not call `learnFromSession` or `learnFromScreenText`; no view shows a fixed word in a transcript;
"Transcribe again" is not there. Existing real sessions are not transcribed again and not changed.

## Part 2: notifications and cues

Done: the hooks and places above, and the settings keys `sound_cues`, `sound_volume`, `sound_on_moment`,
`notify_recording`, `notify_transcript`, `notify_new_words`, `notify_sync_failure`. Core has `Cue`, `CueSynth`, `Notice`,
`NoticeGate`. Check that the keys and `NoticeSettings` say the same.
Not done: everything that the person sees or hears. Ask for the permission only on a click in onboarding or Settings.

## Part 3: smart search and AI providers

Done: names and summaries on this Mac, the search index, consent for Claude (`ConsentSheet`, `AIConsent`).
Decision of the person: names stay on, with the model on this Mac only (`session_insights_model` = `device`). No
migration may change it.
Not done: the settings `ai_provider`, `ai_model`, `ai_endpoint`; keys in the Keychain (behind a protocol, with a fake in
tests); the page; the consent sheet for any provider; `InsightsWorker` on `StructuredOutput.run(session:...)`;
`DictionaryAIJob` after a session; the words of the dictionary as synonyms in the search; the onboarding step.

## Part 4: agent onboarding and the demo

Done: the places above and the hygiene of the demo. `AgentConnection` connects Claude Code only.
Not done: adding the demo in the app, its video, the guide, the Work tab, the other agents, the onboarding step.
`SessionWork` for the tab is read one time when a session opens; nothing watches the file yet.

## For all parts

- One build at a time on the Mac (8 GB of memory). A timing test gives wrong numbers while another build runs.
- Speed rules of the window: pages stay built, so a page does no work while it is hidden (`.whileShown`, `.onPageHide` in
  `KeptPages.swift`). Closures in a view struct stop SwiftUI from comparing it. A `Menu` with
  `.menuStyle(.button).buttonStyle(.plain)` is far cheaper than `.borderlessButton`. No expression over 150 ms and no body
  over 250 ms of type checking. `ScreenReader.text(of:)` (part 3) is at 265 ms: split its chain.
- Tests set `ANNOTATE_SETTINGS_FILE`, `ANNOTATE_SUPPORT_DIR` and `ANNOTATE_SESSIONS_ROOT` to temporary places. They never
  reach the Keychain, the general pasteboard, a real agent config or the real sessions, and play no sound.
- Colours and components: `Palette`, `BrandTokens`, `Sessions/Design.swift`, `Settings/SettingsCards.swift`. No others.
