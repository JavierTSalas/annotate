# Spike 4: SpeechAnalyzer

**Status:** first real-Mac run done (2026-12-17). The 1 h speed test and the 10-line time check are PENDING.

## Question

What are the speed, the time accuracy, the permission prompts and the model download of Apple SpeechAnalyzer for a 1 h file?

**Pass when:** one hour of audio finishes in under 10 minutes, and segment times are within 0.5 s of the audio.

## Method

### Desk research (done)

- [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer) is in macOS 26. It is an actor that runs modules, for example [SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber).
- `analyzeSequence(from: AVAudioFile)` reads a file. `finalizeAndFinish(through:)` ends the session and closes the result stream.
- `AssetInventory.assetInstallationRequest(supporting:)` returns a request when the model is missing. `downloadAndInstall()` installs it. The request has a `Progress`.
- `SpeechTranscriber.supportedLocale(equivalentTo:)` maps a locale to a supported one. It returns nil for an unsupported language.
- With the `audioTimeRange` attribute option, each run of the result text has a `CMTimeRange` in the audio. Apple says final results have time ranges at about word level ([forum thread](https://developer.apple.com/forums/thread/795798)).
- The documented presets are `transcription`, `transcriptionWithAlternatives`, `timeIndexedTranscriptionWithAlternatives`, `progressiveTranscription` and `timeIndexedProgressiveTranscription`. The WWDC25 sample name `offlineTranscription` is not in the current API.
- The open-source CLI [yap](https://github.com/finnvoor/yap) (CC0) transcribes files with the same calls and requests no Speech Recognition permission. We read it for reference. No code is copied.
- A [July 2026 benchmark](https://www.gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/) gives 1.5 to 5 minutes of work per hour of audio.

### Measurements on a real Mac (PENDING)

Run these in `/Users/jsalas/Projects/annotate`:

```sh
swift build
swift run annotate transcribe --list-locales
swift run annotate transcribe --prepare --locale en-US       # model download: time it
ANNOTATE_SPEECH_E2E=1 swift test --filter AppleSpeechRecognizerTests
swift run annotate transcribe --audio ONE_HOUR.m4a --started-at 2026-12-17T00:00:00.000Z > /tmp/lines.md
swift run annotate transcribe "SESSION_FOLDER" && swift run annotate sessions verify "SESSION_FOLDER"
```

Record:

1. The time for 1 h of audio. The command prints it.
2. Each prompt that macOS shows, and when.
3. The model download: size and time.
4. Time accuracy: compare 10 line start times with the audio in an editor.

## Result

- Desk research: the API does what the design needs.
- Mac: MacBook Air, Apple silicon, macOS 26.2, Swift 6.2.1.
- Locales: 9 English locales installed, 30 supported. No download was needed for en-US.
- Short clip: a 7.2 s clip gave 4 correct lines in 0.8 s (real-time factor 0.11).
- Real 62 s recording, microphone track: 6 lines, all text correct, 62 s of audio in 1.0 s, time error 0 s on 3 of 3 sentences.
- Prompts: none. The CLI transcribed with no Speech Recognition prompt.
- E2E test (`ANNOTATE_SPEECH_E2E=1`): pass.
- Speed for 1 h: PENDING.
- Time accuracy (10 lines within 0.5 s): PENDING.
- Model download size and time: PENDING (the model was already installed).

## Decision

- Use the designated initializer, not a preset:
  `SpeechTranscriber(locale:, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])`.
  It gives final results only (no volatile results) and word time ranges. This is the offline configuration for files.
- Run at `.utility` priority. Transcription starts after the recording stops.
- Copy each audio track to a 16 kHz mono CAF file first (`AVAudioExtractor`). It reads any track by index, keeps the start offset of the track, and measures the peak. A silent track (a source that was off) is skipped.
- Choose tracks by `source`, never by index. Skip the `mix`. The microphone is `me`; every other source is `others`. When a `meeting` track (the meeting app alone, for example Google Meet) has sound, it is read for `others` in place of `system`, so lines are not doubled. A silent `meeting` track falls back to `system`.
- Cut lines at a sentence end, at a pause of 1.2 s, or at 20 s. Short lines make `said_around` precise.
- Download the model when it is missing, with progress. An unsupported language is an error that lists the supported ones and says how to change `transcriptLocale`.

## Open risks

- **Privacy prompt.** Closed: the first run showed no prompt for the CLI.
- **Speed on older Apple silicon.** The run must confirm the benchmark on the person's Mac.
- **Missing time ranges.** One forum report shows results without `audioTimeRange`. The code then uses the range of the whole result, so a line can be long. The real-Mac run checks the share of timed tokens.

## Addendum: original audio

The person asked to compress recordings but to transcribe the original audio. Hand-off agreed with the capture workstream:

- The recorder writes `raw/<recording stem>.<source>.caf` for system, microphone and meeting: 48 kHz float LPCM, channels as captured, sample 0 = first video frame, late starts padded with silence. Sidecars never sync to Drive.
- The transcriber reads a sidecar in place of the MP4 track when it exists, and deletes `raw/` once the transcript is saved (`RawAudio.release`). The recorder deletes it when transcription is off or failed.
- raw/ is kept after a failed transcription, so a retry uses the original audio. `RawAudio.pruneExpired` deletes raw/ folders older than 7 days (about 2 GB per recorded hour). The app calls it at launch; `annotate transcribe` calls it first.
- Compression happens in the encoder during recording; nothing waits on raw/.
