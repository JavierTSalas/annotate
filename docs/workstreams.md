# Workstreams

Annotate is built by parallel workstreams. Each one owns its directories.
The design is in the [design doc](https://claude.ai/artifact/SxFwJBFmusJb6Kve95K3EB).
Read the design doc and this file before you write code.

## Rules for every workstream

1. **Base branch.** The base is `claude/project-thread-6q9s1f` until `master` exists. Branch from the base. Open a pull request into it. Push often. Keep pull requests small.
2. **Stay in your directories.** Edit shared files (`Package.swift`, `Sources/annotate/main.swift`, `README.md`, `Sources/AnnotateCore`) as little as possible. A change to AnnotateCore must be additive and must have tests.
3. **Do not re-implement the rules.** Expiry, moment grouping, undo, UTC names and the session folder are in AnnotateCore. If a rule is wrong, change AnnotateCore and its tests.
4. **Spikes first.** Each workstream starts with its spikes. Write the result in `docs/spikes/<number>-<name>.md`: question, method, result, decision. If a spike fails, stop and report two options and a recommendation.
5. **Every function has a CLI command and a test.** `swift test` must pass on Linux (AnnotateCore) and on macOS (all targets).
6. **A real Mac.** Hosted CI cannot grant Screen Recording or Microphone permission. Put the capture hardware behind a protocol and test with a synthetic source in CI. For steps that need a real Mac, ask the person for a remote session in `/Users/jsalas/Projects`.
7. **Target.** macOS 26 or later. Swift 6 language mode. No warnings.
8. **Licenses.** MIT, Apache 2.0 and BSD are acceptable. No GPL and no AGPL. List each dependency in `docs/third-party.md`.
9. **One clock.** Use `MonotonicClock.nowMs()` for every timestamp. Convert to UTC only through the `ClockAnchor` of the session.
10. **Budget.** Every interaction completes in less than 300 ms. The targets are in the design doc, section "Performance budget".

## Seams

The layers do not import each other. They meet in `Sources/AnnotateCore/Seams.swift`.

| Seam | Provided by | Used by |
| --- | --- | --- |
| `AnnotationEngine` effects | AnnotateCore | App: draws ink, asks for frames, commits moments |
| `FrameProviding.currentFramePNG()` | Capture | App: writes the frame to `SessionStore.pendingFrameURL(token:)` |
| `SessionStore.recordingStarted` / `recordingStopped` | AnnotateCore | Capture: registers the recording and gets the file to write |
| `AudioTranscribing.transcribe` | Speech | App and CLI: then `SessionStore.attachTranscript` |
| `AnnotateSettings` | AnnotateCore | Every layer reads it. Onboarding and Settings write it. |
| `SessionSyncing.sync` | Drive | App and CLI |

## A. Ink and interaction

**Owns:** `Sources/AnnotateApp/` except `Onboarding/`, `Settings/` and `Permissions/` (workstream G), `Tests/AnnotateAppTests/`, `scripts/bundle.sh`, `Resources/`.

**Spikes:** 2 (overlay in a Meet share) and 6 (hotkey hold).

**Scope:**

- Menu bar app with no Dock icon. The menu opens Record, Pen, Whiteboard, Playground, Sessions and Settings.
- One overlay window for each display. It stays above full-screen apps. It passes clicks through when the pen is off.
- Pencil with a contrast halo. Eraser that removes whole strokes. Undo, redo and clear all. Drive all of them through `AnnotationEngine`.
- Expiry: 1 s fade on `inkExpired`. Call `engine.tick` at `engine.nextWakeMs`.
- Pen-live signals: pen cursor, screen-edge glow, filled menu bar icon.
- Hotkey, default Control-Option-A: key-down arms the pen. A 180 ms hold opens the wheel at the cursor. A flick selects before the wheel draws. Esc switches the pen off.
- Wheel: Pencil, Eraser, Undo, Redo, Clear all. The center cancels.
- Floating bar: Pencil, Eraser, Undo, Redo, Clear all, Record. It slides in from the bottom-left corner when the pen goes live.
- Whiteboard mode and playground mode.
- Control socket: a Unix socket with JSON lines at `~/Library/Application Support/Annotate/control.sock`.
- CLI commands over that socket: `status`, `pen`, `tool`, `draw`, `undo`, `redo`, `clear`, `mode`, `bench`.
- `scripts/bundle.sh`: builds `Annotate.app` with `Info.plist`, usage strings and an ad hoc signature.
- Expose the window ids of the bar and the wheel, so that Capture can exclude them.
- Until Capture lands, use a stub `FrameProviding`.

**Done when:** `annotate draw` puts ink on screen through the mouse code path, `annotate bench` asserts the budget, and offscreen snapshot tests of the overlay pass in CI.

## B. Capture and recording

**Owns:** `Sources/AnnotateCapture/`, `Tests/AnnotateCaptureTests/`.

**Spikes:** 1 (recording format) and 3 (audio in a real call).

**Scope:**

- `ScreenRecorder`: one ScreenCaptureKit stream for one display. It excludes a given list of window ids.
- Video: HEVC, 30 fps, long edge capped at 2560 px.
- Audio: track 1 is system audio, track 2 is the microphone. Resample each buffer to 48 kHz. Exclude the audio of Annotate itself.
- Writer: `AVAssetWriter`, fragmented MP4. Do not use `SCRecordingOutput` (reported corruption with the microphone).
- Clock: convert the host time of the first video frame to milliseconds, and pass it to `SessionStore.recordingStarted(atMonotonicMs:)`.
- `FrameProviding`: return the latest stream frame as PNG. Use a one-shot capture when no recording runs.
- Recovery: a recording that was killed must play up to the last fragment.
- Synthetic frame and audio source behind a protocol, for CI.
- CLI: `annotate capture record --seconds N --out DIR`, `annotate capture screenshot`, `annotate doctor` (permissions, displays, audio devices).

**Done when:** `annotate capture record` writes a session that passes `annotate sessions verify`, the file has two audio tracks, and a killed recording plays.

## C. Drive sync

**Owns:** `Sources/AnnotateDrive/`, `Tests/AnnotateDriveTests/`, `Sources/AnnotateCore/Sync/`.

**Spike:** 5 (Drive).

**Scope:**

- Google sign-in for desktop apps: system browser, loopback redirect, PKCE. Scope `drive.file` only.
- The client id comes from settings or from `ANNOTATE_GOOGLE_CLIENT_ID`. No client id is in the repo.
- Tokens in the Keychain.
- Resumable upload with retry. The Drive folder mirrors the session folder: `Annotate/<session id>/...`.
- Order: `SESSION.md` and JSON first, screenshots second, the recording last. Upload the transcript when it is ready.
- A sync queue that survives quit, sleep and network loss. Its state machine is in AnnotateCore with tests.
- Drive-folder mode: find `~/Library/CloudStorage/GoogleDrive-*/My Drive` and copy the finished session there.
- Tests against a mock HTTP server through `URLProtocol`.
- CLI: `annotate sync login`, `logout`, `status`, `now SESSION`.
- `Examples/` has a session folder for upload tests.

**Done when:** `annotate sync now` uploads a session and resumes after a network loss.

## D. Brand

**Owns:** `Brand/`, `docs/brand/`.

Icon, menu bar glyph states, color and motion tokens, designs for the bar, the wheel and onboarding, README art.

Outputs that other workstreams use (pull request 1):

| Output | Path | Used by |
| --- | --- | --- |
| Tokens: color, type, motion, shapes of bar and wheel | `Brand/tokens/annotate-tokens.json` | A, G |
| App icon, every macOS size | `Brand/icon/AppIcon.appiconset`, master `Brand/icon/annotate-icon.svg` | H |
| README hero, 2560 x 1280 | `docs/brand/hero.png` | I |
| Brand guide | `docs/brand/README.md` | all |

The ink color is signal coral, `#FF5B45`. The halo is `#0D0D0F` at 55%, 2 pt.

## E. Foundation and integration

**Owns:** `Sources/AnnotateCore/` (shared rules), `Sources/annotate/main.swift`, `.github/workflows/ci.yml`, `docs/workstreams.md`, `docs/session-format.md`.

Core rules, session format, CLI root, CI. Merges the workstreams. Later: wiring of the layers in the app and `annotate selftest`.

## F. Transcript

**Owns:** `Sources/AnnotateSpeech/`, `Tests/AnnotateSpeechTests/`, `Sources/annotate/TranscribeCommands.swift`.

**Spike:** 4 (SpeechAnalyzer).

**Scope:**

- Extract each audio track of a recording. Transcribe it with SpeechAnalyzer: offline preset, audio time ranges on.
- Microphone track is speaker `me`. System track is speaker `others`.
- Segment time = recording `started_at` plus the position in the audio.
- Merge with `TranscriptMerger.merge`. Save with `SessionStore.attachTranscript`.
- Implement `AudioTranscribing` from `Seams.swift`.
- Handle the model download, a missing permission and an unsupported locale. Read `transcriptLocale` from `AnnotateSettings`.
- CLI: `annotate transcribe SESSION`, and `annotate transcribe --audio FILE` for a test with any audio file.
- CI has no microphone and may have no speech model. Put the recognizer behind a protocol and test the mapping and the merge with a fake.

**Done when:** `annotate transcribe` adds a transcript that passes `annotate sessions verify`, and one hour of audio takes less than 10 minutes on a real Mac.

## G. Onboarding and settings

**Owns:** `Sources/AnnotateApp/Onboarding/`, `Sources/AnnotateApp/Settings/`, `Sources/AnnotateApp/Permissions/`, `Sources/annotate/SettingsCommands.swift`.

**Scope:**

- Onboarding in six steps, less than 60 s: draw in the playground, choose the hotkey and try the wheel, grant Screen Recording, grant Microphone, connect Google Drive (optional), read the tip to share "Entire screen" in Meet.
- Drawing comes first, because it needs no permission.
- Permissions: check, request, deep link to System Settings, detect the grant, restart the app when macOS requires it.
- Settings window: expiry time, hotkey, ink color and width, audio sources, video quality, sessions folder, sync mode, transcript locale.
- Store every value in `AnnotateSettings` (AnnotateCore). Do not use a second store.
- Entry points for workstream A: `Onboarding.showIfNeeded()` and `SettingsWindow.show()`. Workstream A calls them from the menu.
- CLI: `annotate settings show`, `annotate settings set KEY VALUE`, `annotate doctor` section for permissions.
- SwiftUI. Use the tokens and designs of workstream D. Until they exist, use system colors and the coral ink color.

**Done when:** a new user reaches a first stroke in less than 20 s and completes onboarding in less than 60 s, and every setting changes behavior without a restart.

## H. Packaging and release

**Owns:** `Packaging/`, `scripts/release/`, `.github/workflows/release.yml`, `docs/release.md`.

**Scope:**

- `Annotate.app` from the SwiftPM build: `Info.plist` (no Dock icon, usage strings for Screen Recording, Microphone and Speech, minimum macOS 26), entitlements, icon from `Brand/`.
- Workstream A may land `scripts/bundle.sh` for its own runs. Build on it. Do not make a second bundle script.
- The `annotate` CLI inside the bundle, and a command that links it into the PATH.
- Signing: ad hoc now. Developer ID and notarization when the person supplies a Team ID. Keep both paths in the scripts.
- A workflow that builds the app on each push to the base branch and attaches a zip to a prerelease, so that the person can download and run it.
- Update feed plan (Sparkle, MIT). Implement it only after signing works.
- `docs/release.md`: how to build, sign, notarize, install, and reset permissions for a test.

**Done when:** the prerelease zip opens on a clean Mac with macOS 26 and the app starts.

## I. Docs and README

**Owns:** `README.md`, `docs/guide/`, `docs/cli.md`, `docs/privacy.md`, `docs/agents.md` (shared with K).

**Scope:**

- README: what Annotate is, a hero image from workstream D, install, a 60 s quick start, the session folder, links.
- User guide: hotkey and wheel, expiry, moments, recording, whiteboard, playground, Drive, Google Meet setup ("Entire screen" share), headphones.
- CLI reference, generated from the `--help` output where possible.
- Privacy: what is recorded, where it is stored, what leaves the Mac.
- Troubleshooting: permissions, the monthly Screen Recording prompt, missing audio.
- Write only what exists on the base branch or in an open pull request. Mark planned functions as planned.
- Style: short sentences, active voice, result first.

**Done when:** a new user can install, record a session and find a moment with only the README and the guide.

## J. Windows plan

**Owns:** `docs/windows.md`, `.github/workflows/windows.yml`.

**Scope:**

- Prove that AnnotateCore and the session commands of the CLI build and pass tests on Windows. Add a Windows CI job in its own workflow file.
- Write the port plan: overlay window, pen input, global hotkey with hold, screen capture (Windows.Graphics.Capture), system audio (WASAPI loopback), encoder (Media Foundation), transcript (Whisper), Drive, packaging.
- For each part: the Windows API, the open-source options with licenses, the risk, and an effort estimate.
- Compare two shells: Swift with WinRT bindings, and C# with WinUI 3 that reads the same session format. Give a recommendation.
- No Windows app code in this workstream.

**Done when:** the Windows CI job is green and `docs/windows.md` gives a plan that a new thread can execute.

## K. Agent tools

**Owns:** `Sources/AnnotateCore/Agent/`, `Sources/annotate/AgentCommands.swift`, `docs/agents.md`.

**Scope:**

- `annotate sessions export SESSION --for-agent`: one compact JSON or Markdown bundle with moments, the words around them, and screenshots scaled for a model.
- `annotate moments SESSION` and `annotate transcript SESSION --from T --to T`: answer by UTC time or by video offset.
- `annotate mcp`: a Model Context Protocol server over stdio with tools to list sessions, read a session, read a moment with its screenshot, and read a transcript window. Read-only.
- `docs/agents.md`: how an agent reads a session from disk, from the CLI, from MCP, and from Google Drive.
- Portable code only: it must build and pass tests on Linux.

**Done when:** an agent with only `annotate mcp` can answer "what was circled at 04:52, and what was said?" from the example session.
