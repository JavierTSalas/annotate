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
| `SessionSyncing.sync` | Drive | App and CLI |

## A. Ink and interaction

**Owns:** `Sources/AnnotateApp/`, `Tests/AnnotateAppTests/`, `scripts/`, `Resources/`.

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

## C. Transcript and Drive

**Owns:** `Sources/AnnotateSpeech/`, `Sources/AnnotateDrive/`, `Tests/AnnotateSpeechTests/`, `Tests/AnnotateDriveTests/`.

**Spikes:** 4 (SpeechAnalyzer) and 5 (Drive).

**Scope, transcript:**

- Extract each audio track of a recording. Transcribe it with SpeechAnalyzer: offline preset, audio time ranges on.
- Microphone track is speaker `me`. System track is speaker `others`.
- Segment time = recording `started_at` plus the position in the audio.
- Merge with `TranscriptMerger.merge`. Save with `SessionStore.attachTranscript`.
- Handle the model download and an unsupported locale.
- CLI: `annotate transcribe SESSION`, and `annotate transcribe --audio FILE` for a test with any audio file.

**Scope, Drive:**

- Google sign-in for desktop apps: system browser, loopback redirect, PKCE. Scope `drive.file` only.
- The client id comes from settings or from `ANNOTATE_GOOGLE_CLIENT_ID`. No client id is in the repo.
- Tokens in the Keychain.
- Resumable upload with retry. The Drive folder mirrors the session folder: `Annotate/<session id>/...`.
- Order: `SESSION.md` and JSON first, screenshots second, the recording last. Upload the transcript when it is ready.
- A sync queue that survives quit, sleep and network loss. Put its state machine in AnnotateCore with tests.
- Drive-folder mode: find `~/Library/CloudStorage/GoogleDrive-*/My Drive` and copy the finished session there.
- Tests against a mock HTTP server through `URLProtocol`.
- CLI: `annotate sync login`, `logout`, `status`, `now SESSION`.
- `Examples/` has a session folder for upload tests.

**Done when:** `annotate transcribe` adds a transcript that passes `annotate sessions verify`, and `annotate sync now` uploads a session and resumes after a network loss.

## D. Brand and onboarding

**Owns:** `Brand/`, `docs/brand/`.

Icon, menu bar glyph states, color and motion tokens, designs for the bar, the wheel and onboarding, README art.

## E. Foundation and integration

**Owns:** `Sources/AnnotateCore/`, `Sources/annotate/`, `docs/`, `.github/`.

Core rules, session format, CLI root, CI. Later: wiring of the layers in the app, onboarding screens, `annotate selftest`, signing and the release build.
