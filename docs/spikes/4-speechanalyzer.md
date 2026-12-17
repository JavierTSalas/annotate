# Spike 4: SpeechAnalyzer

**Status:** desk research and code done. Measurements on a real Mac are PENDING.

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
- Speed: PENDING.
- Time accuracy: PENDING.
- Prompts: PENDING.
- Model download: PENDING.

## Decision

- Use the designated initializer, not a preset:
  `SpeechTranscriber(locale:, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])`.
  It gives final results only (no volatile results) and word time ranges. This is the offline configuration for files.
- Run at `.utility` priority. Transcription starts after the recording stops.
- Copy each audio track to a 16 kHz mono CAF file first (`AVAudioExtractor`). It reads any track by index, keeps the start offset of the track, and measures the peak. A silent track (a source that was off) is skipped.
- Choose tracks by `source`, never by index. Skip the `mix`. The microphone is `me`; every other source is `others`. If a dedicated meeting track (Google Meet audio only) is added later, it replaces the system track for `others`, so lines are not doubled.
- Cut lines at a sentence end, at a pause of 1.2 s, or at 20 s. Short lines make `said_around` precise.
- Download the model when it is missing, with progress. An unsupported language is an error that lists the supported ones and says how to change `transcriptLocale`.

## Open risks

- **Privacy prompt.** The `annotate` CLI has no `Info.plist`. If macOS asks for Speech Recognition permission, a binary with no usage string can be stopped. The real-Mac run checks this. Fallback: run transcription from `Annotate.app`, which has the usage strings.
- **Speed on older Apple silicon.** The run must confirm the benchmark on the person's Mac.
- **Missing time ranges.** One forum report shows results without `audioTimeRange`. The code then uses the range of the whole result, so a line can be long. The real-Mac run checks the share of timed tokens.
