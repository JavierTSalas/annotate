# Spike 1: Recording format

**Workstream:** B. Capture and recording.
**Status:** Provisional. The CI part and the real-Mac part are pending.

## Question

1. **Kill recovery.** `AVAssetWriter` writes a fragmented MP4: HEVC video and two AAC 48 kHz tracks, with `movieFragmentInterval` set. Does the file survive `kill -9`? Does it play up to the last fragment?
2. **Players.** Does the file play in QuickTime Player? Does it play in the web preview of Google Drive?
3. **Second audio track.** Drive may preview only the first audio track. Track 1 is system audio, track 2 is the microphone. Is that acceptable?
4. **Size.** How many GB does one hour use at 2560 x 1440, 30 fps?
5. **Writer.** Why not `SCRecordingOutput`?

## Background

### What the code writes

`ScreenRecorder` in `Sources/AnnotateCapture/ScreenRecorder.swift` writes the file.

| Item | Value |
| --- | --- |
| Container | MP4 (`AVFileType.mp4`), fragmented |
| Fragment interval | `RecordingSettings.fragmentIntervalSeconds`, default 2 s. CLI: `--fragment-seconds`. |
| Video | HEVC. H.264 when no HEVC encoder exists. 30 fps. Long edge at most 2560 px. |
| Key frames | At most every 60 frames (2 s). No frame reordering. |
| Audio track 1 | System audio. AAC, 48 kHz, stereo, 128 kbit/s. |
| Audio track 2 | Microphone. AAC, 48 kHz, mono, 64 kbit/s. |
| Missing source | The track holds silence. Track numbers never move. |

### Size estimate

`RecordingSettings.bitRate` gives about 0.07 bits per pixel per frame for HEVC:

- Video: 2560 x 1440 x 30 x 0.07 ≈ 7.7 Mbit/s ≈ 3.48 GB per hour.
- Audio: 128 + 64 = 192 kbit/s ≈ 0.09 GB per hour.
- Total: about 3.5 GB per hour (decimal GB). This is the upper bound.

The bit rate is an average target, not a fixed rate. Screen content is mostly static, so the encoder can use fewer bits. The real size is probably lower. Measure it.

Note: the summary line of `annotate capture record` prints "GB per hour" as MB / 1024. That is GiB, about 7% less than decimal GB.

### Why not `SCRecordingOutput`

macOS 15 added `SCRecordingOutput`. It writes a file directly from an `SCStream`. We do not use it:

- Developers report corrupt files when the stream also captures the microphone. See [Apple Developer Forums thread 805892](https://developer.apple.com/forums/thread/805892).
- It gives no control of the track layout. We need system audio on track 1 and the microphone on track 2, both at 48 kHz.
- It gives no control of fragments. Kill recovery needs fragments.
- It gives no sample buffers to the app. `FrameProviding` needs the newest frame, and the resampler needs each audio buffer.

## Method

### Part A: CI (synthetic source)

CI has no Screen Recording permission. `SyntheticCaptureSource` makes frames and audio. The writer path is the same as on a real Mac.

| Check | Where | What it does |
| --- | --- | --- |
| Killed file plays | `testKilledRecordingPlays` in `Tests/AnnotateCaptureTests/CaptureTests.swift` | Records with 0.5 s fragments. Copies the live file after 3 s, while the writer is open. The copy is the file that a killed process leaves. Expects: playable, 2 audio tracks, video longer than 1.5 s, more than 30 decoded frames. |
| Two tracks after a normal stop | `testRecordingPassesVerifyWithTwoAudioTracks` | Records, stops, checks the session with `sessions verify`. |
| Real `kill -9` | Step "Kill recovery" in `.github/workflows/ci.yml` | Starts `annotate capture record --synthetic --seconds 60 --fragment-seconds 1`. Sends `kill -9` after 8 s. Runs `sessions rebuild`, `sessions verify`, and `capture inspect --audio-tracks 2 --min-seconds 3 --decode`. |

CI cannot test QuickTime, Drive or real screen content.

### Part B: real Mac

Use a Mac with macOS 26. Use the repository in `/Users/jsalas/Projects`. Do the steps in a remote session.

**B1. Build and check.**

```sh
swift build
BIN="$(swift build --show-bin-path)/annotate"
"$BIN" doctor
```

`doctor` must print `OK`. Grant Screen Recording and Microphone permission to the terminal if it reports a problem. Record the encoder line and the recording size.

**B2. Normal recording, 60 s.**

```sh
"$BIN" capture record --seconds 60 --out ~/Movies/AnnotateSpike
S="$(ls -d ~/Movies/AnnotateSpike/*/ | tail -1)"
"$BIN" sessions verify "$S"
"$BIN" capture inspect "$S"recording_*.mp4 --audio-tracks 2 --min-seconds 59 --decode
```

Play a video with sound during the recording, and speak. Then both tracks hold signal.

**B3. Kill recovery.**

```sh
"$BIN" capture record --seconds 600 --out ~/Movies/AnnotateKill &
PID=$!
sleep 30
kill -9 "$PID"
wait "$PID"
K="$(ls -d ~/Movies/AnnotateKill/*/ | tail -1)"
"$BIN" sessions rebuild "$K"
"$BIN" sessions verify "$K"
"$BIN" capture inspect "$K"recording_*.mp4 --audio-tracks 2 --min-seconds 26 --decode
```

Expected video duration: 30 s minus the start time, minus at most one fragment (2 s).
Do the procedure 3 times. Also do it once with `--fragment-seconds 1`.

**B4. QuickTime Player.**

Open the files from B2 and B3:

```sh
open -a "QuickTime Player" "$S"recording_*.mp4
open -a "QuickTime Player" "$K"recording_*.mp4
```

Check: the file opens, it plays to the end, seek works, sound plays. Open Window > Movie Inspector and record the tracks that it shows.

**B5. Google Drive web preview.**

1. Upload both files to Drive in a browser.
2. Open each file in the Drive preview. Wait for the processing to finish.
3. Check: the video plays, it plays to the end, seek works.
4. Check which audio track plays. Speak on the microphone and play a different sound on the system during B2, so you can tell the tracks apart.
5. Record whether a track selector is present.

**B6. Size per hour.**

```sh
mkdir -p ~/Movies/AnnotateHour
"$BIN" capture record --seconds 3600 --out ~/Movies/AnnotateHour --json > ~/Movies/AnnotateHour/result.json
```

Use the Mac normally during the hour: slides, a browser, a video for 5 minutes. Read `recording.bytes`, `recording.startedHostMs` and `recording.endedHostMs` from the JSON. Duration in ms = `endedHostMs` minus `startedHostMs`. GB per hour = bytes / 1e9 x 3 600 000 / duration in ms.
Also record `droppedVideoFrames`.

## Result

Real Mac: MacBook Air (arm64), macOS 26.2, base 472e26f, 2026-12-17. Rows marked TBD wait for the person.

| # | Check | Expected | Status | Value |
| --- | --- | --- | --- | --- |
| 1 | `testKilledRecordingPlays` passes | Playable, 4 audio tracks, > 30 frames | CI: pass | 2.5 s copy, 4 audio tracks, plays |
| 2 | CI step "Kill recovery" passes | `verify` and `inspect` exit 0 | CI: pass | 7.0 s after kill at 8 s, 171 frames |
| 3 | `annotate doctor` | `OK`, HEVC hardware encoder | Real Mac: pass | OK, HEVC hardware |
| 4 | 60 s recording passes `inspect --decode` | 4 audio tracks; frame count depends on screen motion | Real Mac: pass | 63.4 s, 2560x1658 hvc1, 1,347 frames (21 fps, mostly still screen), 4 AAC 48 kHz (2, 2, 1, 2 ch), 0 dropped, drift 0 ms |
| 5 | `kill -9` after 20 s | Plays to within 2 s of the kill | Real Mac: pass (1 run) | 18.2 s, 456 frames, 4 audio tracks; verify OK after rebuild |
| 6 | `kill -9` with 1 s fragments | Plays to within 1 s of the kill | Real Mac: pending | TBD |
| 7 | QuickTime Player, normal file | Plays, seeks, sound | Real Mac: pending | TBD |
| 8 | QuickTime Player, killed file | Plays, seeks, sound | Real Mac: pending | TBD |
| 9 | Drive preview, normal file | Plays, seeks | Real Mac: pending | TBD |
| 10 | Drive preview, killed file | Plays, seeks | Real Mac: pending | TBD |
| 11 | Drive preview, audio track | Which track plays. Track selector present or not. | Real Mac: pending | TBD |
| 12 | Size per hour, 2560 x 1658 | Less than 3.5 GB | Real Mac: partial | About 1.2 GB per hour on a mostly still screen (21.1 MB per 63 s). 1-hour run TBD. |
| 13 | Dropped video frames in 1 hour | 0 or near 0 | Real Mac: pending | TBD |
| 14 | `RemuxerTests` passes | Remuxed file has `moov` first and no `moof`. Same tracks and frame count. | CI: pass | Note: `AVAssetWriter` already writes no `moof` after a normal finish |
| 15 | Safari, `file://` page, seek to 50% and 90% | Frame shows in less than 1 s | Real Mac: pending | TBD |
| 16 | Chrome, `file://` page, seek to 50% and 90% | Frame shows in less than 1 s | Real Mac: pending | TBD |
| 17 | Chrome, HEVC file | Plays with hardware decode. If not, record the error. | Real Mac: pending | TBD |

### Findings from the real Mac

- **Frame rate follows screen motion.** ScreenCaptureKit sends a frame only when the screen changes. Idle frames are skipped by design, and the writer holds the last frame. A still screen gives 20 to 25 fps on average. That is correct. The pass criterion is now "no dropped frames", not "about 30 fps".
- **First frame after 11.4 s.** The start waited for the Microphone prompt. Fixed: the start no longer waits. When nobody has asked yet, Annotate asks in the background, and that recording has a silent microphone track. Onboarding asks before the first recording.
- **System track had 1 gap.** A gap is a break in the input longer than 100 ms. macOS sends no system audio while nothing plays, so a gap is expected. The track re-anchors to the host clock.

## Decision

**Provisional.** Write a fragmented MP4 with 2 s fragments while recording. After a normal stop, rewrite it with `Remuxer.optimizeForPlayback`: no fragments, `moov` first, no re-encode, same track order. Confirm or change after the real-Mac part.

- A killed recording keeps the fragmented file. It plays up to the last fragment (CI checks this).
- A stopped recording is a plain MP4 that browsers, QuickTime and Drive read and seek.
- If the rewrite fails, the fragmented file stays. `ScreenRecorder.Result.optimized` is then false.
- Cost: the stop takes longer, and the disk needs twice the file size for a short time. Measure both in part B.

**Fallback:** if QuickTime or Drive still fails, write `AVFileType.mov`. That changes the session format, so ask first.

**Audio layout:** track 1 is the mix of system audio and microphone. Browsers and the Drive preview play only track 1, so both sides of the meeting are audible there. Track 2 is system audio, track 3 is the microphone, track 4 is the meeting app alone.

## Browser seek check

### What the code does

After a normal stop, the recorder rewrites the file. `Remuxer.optimizeForPlayback` in `Sources/AnnotateCapture/Remuxer.swift` does the rewrite.

- It copies each sample to a regular MP4. It does not re-encode.
- It puts the `moov` box (the sample index) before the `mdat` box (the media data).
- It keeps the track order and the timing.
- It writes a hidden temporary file in the same folder. Then it replaces the recording.
- If the rewrite fails, the original file stays.

A killed recording does not get the rewrite. It keeps the fragmented file.

### Why

A fragmented MP4 has no full sample index. The index is in many `moof` boxes across the file. A `<video>` element on a `file://` page must read the file to find a seek target. Seek is slow or fails. A regular MP4 with `moov` first gives the full index in the first bytes.

`Remuxer.isFastStart` reads only the top-level box headers. It is true when `moov` comes before the first `mdat` and no `moof` box exists. `RemuxerTests` in `Tests/AnnotateCaptureTests/RemuxerTests.swift` checks this in CI.

### Manual check on a real Mac

1. Use the recording from B2. Put this HTML file in the same folder as the recording:

   ```html
   <!doctype html>
   <video controls src="recording_....mp4" width="960"></video>
   ```

   Replace `recording_....mp4` with the file name.
2. Open the HTML file in Safari with `file://`.
3. Let the video load. Seek to 50%. Measure the time until the frame shows.
4. Seek to 90%. Measure the time until the frame shows.
5. Do steps 2 to 4 in Chrome.
6. Record the times in rows 15 and 16 of the result table.

Chrome decodes HEVC only with the hardware decoder of macOS. If Chrome does not play the HEVC file, record the error in row 17. Then record a file with `--codec h264` and do the check again.
