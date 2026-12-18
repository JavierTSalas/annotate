# The story film

`docs/media/annotate-story.mp4`: 42 seconds, 1920 x 1080, 60 frames a second, with sound.

It tells one real case from start to end: the review of build 433.

| Time | What you see | What is real |
| --- | --- | --- |
| 0:00 | An apple with a bite. The pen draws a ring around it. | The apple stands for the Mac. It is our own drawing, not the logo of Apple. |
| 0:04 | Record. Three faults, each with ink and a spoken line. Three moments. | The three faults of the review: menu choices twice (`c139e47`), ink color (`2d3eddd`), Clear all (`9e6d4dd`). |
| 0:13 | The banners "Saved" and "Transcript ready". | The words of `Notice.swift`. The start, stop, moment and new words cues of the app. |
| 0:14 | The session: the pictures of the moments, the transcript, the Work tab. | The Work tab of that session had the items A1 to A20. |
| 0:20 | A message to the agent. It reads the meeting through MCP, fixes, and closes each task. | The tool names of the MCP server. 21 files, +591 −21 for the three commits. 842 tests of the Mac gate. |
| 0:28 | "Your agent finished". 20 of 20 done. | The "All done" cue of the app. |
| 0:30 | PR 75 merged, build 467 installed, three proof pictures. | The pictures are cut from `docs/review/build-433/proof/`. |
| 0:36 | Annotate. Mark the moment. | The icon and the line of the brand. |

The spoken lines are short forms of the asks. No text of the real recording is in the film.

## How it is made

Each frame is a pure function of the time. There is no clock and no random number, so each build gives the same pictures and the same sound.

| File | What |
| --- | --- |
| `timeline.js` | The time of each event and the path of the camera. Pictures and sound both read it. The events sit on a grid of 0.25 s: 120 beats a minute. |
| `index.html`, `film.css`, `film.js` | The scenes. `render(t)` draws the frame of the time `t`. Open `index.html?t=26.5` in a browser to see one frame. |
| `render.cjs` | Takes a picture of each of the 2,520 frames with Playwright. |
| `mix.py` | The sound: music, the sounds of the story, and the real cues of the app. |
| `build.sh` | Pictures, sound, loudness, one MP4 and the poster. |
| `assets/` | The icon and four pictures cut from the proof pictures of build 433. |

## Build

```sh
annotate cues export --out /tmp/cues
CUES=/tmp/cues docs/media/story/build.sh
```

Needs node with Playwright, python3 with numpy and scipy, ffmpeg, and the fonts Inter and JetBrains Mono. About 5 minutes on 4 cores.

## Sound

- The voice is the soft mallet of the cues (`CueSynth.swift`): the same partials, decays and touch. Everything is in D major.
- The real cues play where the app plays them: start, stop, a tick for each moment, new words, and "All done" when the agent ends.
- The three tasks close on D, F sharp and A. These are the three notes of the "All done" cue, one for each task. The other 17 are a run up the scale.
- The music gets quieter under each cue. The loudness is −14 LUFS. The peaks stay under −1.5 dBFS.

## Rules

- No logo and no trademark of another company. The apple is a round red fruit with a leaf, a stem and a bite on the left.
- The agent has no brand name: "Your agent".
- A new number in the film needs a source in the repository.
