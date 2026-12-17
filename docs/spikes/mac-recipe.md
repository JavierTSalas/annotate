# Real-Mac recipe for spikes 1 and 3

Run from the repository root on branch `claude/project-thread-uhed2s` (or the base, after the merge).

## Permissions

| Permission | Process | Why |
| --- | --- | --- |
| Screen & System Audio Recording | The terminal app that runs `annotate` (Terminal, iTerm, or the Claude Code host) | ScreenCaptureKit video and system audio |
| Microphone | The same terminal app | Track 3 (microphone). Without it, track 3 is silence and the run still passes the format checks |

macOS attributes a command-line tool to its terminal. After you grant a permission, quit and reopen the terminal.

## 0. Build and check

```sh
swift build
BIN="$(swift build --show-bin-path)/annotate"
"$BIN" doctor                     # pass: exit 0, "Screen Recording: granted", a recording codec
```

## Spike 1: recording format

```sh
OUT=~/Movies/AnnotateSpike; mkdir -p "$OUT"
# 1a. Normal stop. Play a YouTube video in Chrome during the run.
"$BIN" capture record --seconds 60 --out "$OUT" --title "spike1 normal" --json > /tmp/s1.json
S="$(ls -d "$OUT"/*spike1-normal | tail -1)"
"$BIN" sessions verify "$S"
"$BIN" capture inspect "$S"/recording_*.mp4 --audio-tracks 3 --min-seconds 55 --decode
```

Pass: verify prints `OK`. Inspect shows 1 video track (`hvc1`, long edge 2560 or less, at most 30 fps: ScreenCaptureKit skips frames when the screen does not change) and 3 audio tracks (`aac`, 48000 Hz; channels 2, 2, 1). `optimized` is `true` and `dropped_video_frames` is 0 in `/tmp/s1.json`. The first frame comes in less than 1 s (the CLI prints it).

```sh
# 1b. kill -9 during a recording.
"$BIN" capture record --seconds 600 --out "$OUT" --title "spike1 killed" & PID=$!
sleep 20; kill -9 $PID
K="$(ls -d "$OUT"/*spike1-killed | tail -1)"
"$BIN" sessions rebuild "$K" && "$BIN" sessions verify "$K"
"$BIN" capture inspect "$K"/recording_*.mp4 --audio-tracks 3 --min-seconds 15 --decode
```

Pass: verify prints `OK` (a warning for the missing end time is fine). The video is at least 15 s.

```sh
# 1c. Players.
open -a "QuickTime Player" "$S"/recording_*.mp4      # plays, seeks, both sides audible
```

Pass: QuickTime plays the normal and the killed file.

**Browser seek check (1d).** Make `/tmp/seek.html` with `<video controls src="file:///…/recording_….mp4">` that points at the normal file. Open it in Safari and in Chrome. Seek to 50 % and to 90 %.
Pass: a frame shows in less than 1 s after each seek, and the audio is the mix (both sides). Record whether Chrome plays HEVC. If it does not, run 1a again with `--codec h264` and record the result.

**Drive (1e).** Upload the normal file to Drive and play it in the Drive preview. Pass: plays and seeks, with audio.

**Size (1f).** Record 60 min of a normal work screen: `"$BIN" capture record --seconds 3600 --out "$OUT" --title "spike1 hour" --json`. Record `bytes` and the stop time (time from the end of the command to the exit). Pass: under 2 GB.

## Spike 3: audio in a real Meet call

Run each case during a Google Meet call in Chrome with one other person who talks. Talk yourself too.

```sh
"$BIN" capture record --seconds 600 --out "$OUT" --title "spike3 <case>" --json > /tmp/s3-<case>.json
"$BIN" capture extract-audio "$(ls -d "$OUT"/*spike3-<case> | tail -1)" --out /tmp/s3-<case>
```

Cases: `speakers` (built-in microphone and speakers), `headphones` (wired or USB), `airpods` (AirPods as input and output).

Track 4 is off by default. For one extra run, add `--meeting-audio`; the command then prints the meeting apps that feed track 4, for example `com.google.Chrome.helper`.

Pass for each case:

- Track 1 (`*.track1-mix.m4a`): both people audible.
- Track 2 (`system`): the other person and other Mac sounds. Not your voice, except echo in `speakers`.
- Track 3 (`microphone`): your voice. In `speakers`, the other person faintly (echo) is expected.
- Track 4 (`meeting`, only with `--meeting-audio`): the other person only. No sound from other apps (play a YouTube video in Safari during the call to check, if Chrome runs Meet).
- In `/tmp/s3-<case>.json`, for each audio report: `gaps` is 0 or small, `max_drift_ms` under 40, `dropped` 0. In `airpods`, `input_sample_rates` lists the rate change.
- Sync: clap once near the microphone while the other person claps on camera. The clap in track 3 and track 2 is within 100 ms of the video frame.

Send back: the JSON files, the inspect output, and a pass or fail with a note for each line above.
