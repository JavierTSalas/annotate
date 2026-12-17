# Spike 3: Audio in a real call

**Workstream:** B. Capture and recording.
**Status:** Provisional. The real-Mac part is pending. CI cannot do this spike.

## Question

Record system audio and the microphone during a real Google Meet call.

1. **Tracks.** Are both tracks in the file? Is each track aligned with the video?
2. **Echo.** With speakers, the microphone records the remote voices again. Does the transcript echo filter remove those lines?
3. **AirPods.** When the microphone opens, Bluetooth switches to the HFP profile at a lower sample rate. Does the recording stay correct through the switch?
4. **Clock drift.** Over 30 to 60 minutes, do the audio tracks drift from the video? Are there gaps?
5. **Own audio.** Is the audio of Annotate itself left out of track 1?

## Background

### What the code does

| Item | Where | Behavior |
| --- | --- | --- |
| System audio | `ScreenCaptureSource` | `SCStreamConfiguration.capturesAudio`, 48 kHz, 2 channels. Written to track 1. |
| Own audio | `ScreenCaptureSource` | `excludesCurrentProcessAudio = true`. |
| Microphone | `ScreenCaptureSource` | `captureMicrophone`, optional device id from `annotate doctor`. Written to track 2. |
| Resampling | `AudioResampler` | Converts each buffer to 48 kHz float. Track 1 stereo, track 2 mono. |
| Format change | `AudioResampler` | A new input format makes a new converter and a new time anchor. |
| Gap | `AudioResampler` | A break of more than 100 ms in the input times makes a new time anchor. |
| Echo filter | `TranscriptMerger.merge` in AnnotateCore | Drops a microphone line that repeats a system line within 3 s, with text containment of 0.7 or more. Lines of fewer than 3 words never count as echo. |

### What the recorder reports

`annotate capture record --json` prints `recording.audio`: one `AudioTrackReport` for each track.

| Field | Meaning |
| --- | --- |
| `source`, `index` | `system_audio` 1, or `microphone` 2 |
| `frames` | Frames written, at 48 kHz |
| `inputSampleRates` | Every input rate seen. AirPods show 16000 or 24000 on the microphone. |
| `formatChanges` | Number of input format changes |
| `gaps` | Breaks in the input longer than 100 ms. Each one re-anchors the track. |
| `maxDriftMs` | Largest difference between the sample count and the host clock between two anchors |
| `dropped` | Buffers that the writer was not ready for |
| `silenceFilled` | True when the source delivered nothing and the track holds silence |

Duration in ms = `recording.endedHostMs` minus `recording.startedHostMs`. Expected frames for a track = duration in ms x 48. A large shortfall means lost audio.

## Method

Use a Mac with macOS 26. Use the repository in `/Users/jsalas/Projects`. Do the steps in a remote session.
A second person, or a second device, joins the Meet call and speaks.

### Setup

```sh
swift build
BIN="$(swift build --show-bin-path)/annotate"
"$BIN" doctor
```

`doctor` must print `OK`. Record the microphone list and the `bluetooth` marks.

### Sync marker

The CLI has no camera. Use a click track on the screen:

1. Open a page or a video that shows a white flash and plays a click at the same instant, once each 5 s.
2. Keep it visible on the recorded display. Play it through the Mac output.
3. Track 1 records the click directly. With speakers, track 2 records it through the air.
4. For each sync check, find the first video frame of a flash. Find the click onset in each audio track.
5. Offset = click time minus flash time. Measure it at the start and at the end of each recording.

Tools to measure:

```sh
F=recording_*.mp4
ffmpeg -i $F -map 0:a:0 -c:a pcm_s16le system.wav
ffmpeg -i $F -map 0:a:1 -c:a pcm_s16le microphone.wav
ffprobe -select_streams v:0 -show_frames -show_entries frame=pts_time $F > frames.txt
```

Open the WAV files in an audio editor to find the click onsets. Step through the video frame by frame in QuickTime Player to find the flash.
`ffmpeg` is a tool on the test Mac only. It is not a dependency of Annotate.
`afconvert` is an alternative for the WAV files. Check which audio track it reads.

### Runs

Run `mkdir -p ~/Movies/Spike3` first. Do each run in one Meet call in a browser. Speak in turns with the remote person. Run the click track for the first and the last minute.

| Run | Output | Microphone | Length | Command |
| --- | --- | --- | --- | --- |
| R1 | Built-in speakers | Built-in microphone | 10 min | `"$BIN" capture record --seconds 600 --json --out ~/Movies/Spike3 > r1.json` |
| R2 | Wired or USB headphones | Built-in microphone | 10 min | Same, `> r2.json` |
| R3 | AirPods | AirPods | 10 min | Same, `> r3.json`. Start the recording before you join the call, so the profile switch happens during the recording. |
| R4 | Built-in speakers | Built-in microphone | 30 min | `"$BIN" capture record --seconds 1800 --json --out ~/Movies/Spike3 > r4.json` |
| R5 | AirPods | AirPods | 60 min | `"$BIN" capture record --seconds 3600 --json --out ~/Movies/Spike3 > r5.json` |

For R3, add `--microphone-id ID` with the AirPods id from `annotate doctor` if the AirPods are not the default input.

### Checks for each run

1. Run `"$BIN" sessions verify SESSION` and `"$BIN" capture inspect FILE --audio-tracks 2 --decode`.
2. Read `recording.audio` from the JSON. Record `frames`, `inputSampleRates`, `formatChanges`, `gaps`, `maxDriftMs`, `dropped` and `silenceFilled`.
3. Compare `frames` with the duration in ms x 48 for each track.
4. Measure the sync offset at the start and at the end. The change is the drift.
5. Listen to both tracks. Note clicks, dropouts, wrong pitch or wrong speed.
6. Echo (R1 and R4): run `annotate transcribe SESSION` when workstream C lands it. Count microphone lines that repeat remote speech. Count real own lines that the filter dropped.
7. Own audio: the CLI makes no sound, so it cannot test `excludesCurrentProcessAudio`. Do this check when the app plays a sound. Until then, confirm that sounds from other apps (for example `afplay`) are in track 1.

## Result

All values are TBD.

| # | Check | Expected | Status | Value |
| --- | --- | --- | --- | --- |
| 1 | Two audio tracks, all runs | `inspect --audio-tracks 2` exits 0 | Real Mac: pending | TBD |
| 2 | Track 1 holds remote voices | Audible | Real Mac: pending | TBD |
| 3 | Track 2 holds own voice | Audible | Real Mac: pending | TBD |
| 4 | Sync offset at start, R1 to R3 | Within ±50 ms | Real Mac: pending | TBD |
| 5 | Drift over 30 min, R4 | Less than 40 ms | Real Mac: pending | TBD |
| 6 | Drift over 60 min, R5 | Less than 80 ms | Real Mac: pending | TBD |
| 7 | `frames` against duration in ms x 48 | Within 0.5% | Real Mac: pending | TBD |
| 8 | `gaps`, `dropped`, all runs | 0, or each one explained | Real Mac: pending | TBD |
| 9 | `maxDriftMs`, all runs | Less than 20 ms | Real Mac: pending | TBD |
| 10 | Echo on track 2 with speakers, R1 | Present, as predicted | Real Mac: pending | TBD |
| 11 | Echo lines dropped by `TranscriptMerger` | All, or most | Real Mac: pending | TBD |
| 12 | Own lines dropped by mistake | 0 | Real Mac: pending | TBD |
| 13 | No echo with headphones, R2 | No remote voices on track 2 | Real Mac: pending | TBD |
| 14 | AirPods input rates, R3 | Microphone shows 16000 or 24000. Track stays 48 kHz. | Real Mac: pending | TBD |
| 15 | AirPods format change, R3 | Counted. No dropout longer than 200 ms. | Real Mac: pending | TBD |
| 16 | System audio quality with AirPods in HFP | Note the quality drop | Real Mac: pending | TBD |
| 17 | Own audio excluded | Not in track 1 | App: pending | TBD |

## Decision

**Provisional.** Keep the current design:

- System audio on track 1 and the microphone on track 2, both from one `SCStream`.
- Resample each buffer to 48 kHz in `AudioResampler`. Re-anchor at each format change and each gap.
- Keep echo on track 2 in the file. Remove it in the transcript with `TranscriptMerger`.

If a check fails, use these fallbacks:

- **Drift above the limit.** Re-anchor the track to the host clock at a fixed interval, for example every 10 s. Or drop or insert samples to follow the video clock.
- **AirPods switch loses audio.** Capture the microphone with `AVCaptureSession` on a separate path, and feed it through the same resampler.
- **Echo filter misses lines.** Tune `echoWindowMs` and `echoSimilarity` in AnnotateCore, with tests. Or tell users to use headphones.
- **System audio quality with AirPods.** Document it. Users can select the built-in microphone in `annotate doctor` and keep AirPods for output only.

**Recommendation:** Do R1 and R3 first. They test the echo filter and the AirPods switch, which are the largest risks.
