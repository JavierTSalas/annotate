# Annotate brand

![Annotate: Mark the moment.](hero.png)

Version 1, 17 December 2026. Review board: [Annotate identity board](https://claude.ai/artifact/MVGB3Sr11Bu6HNRRz5FiBa).

## The mark

A caret, drawn as one pen stroke. The tail fades.

- The caret is the proofreader's sign for "insert here".
- It is also an A with no crossbar.
- The fading tail is the product's ink: it disappears.

Line: **Mark the moment.**

![Icon and menu bar glyph](marks.png)

## Files

| Path | What |
| --- | --- |
| `Brand/icon/annotate-icon.svg` | App icon master, 1024 px, macOS grid (824 px body, 185 px radius) |
| `Brand/icon/AppIcon.appiconset/` | Every macOS icon size. Drop into `Assets.xcassets`. |
| `Brand/mark/annotate-mark.svg` | Mark in coral, transparent ground |
| `Brand/mark/annotate-mark-black.svg` | Mark in one color |
| `Brand/menubar/glyph-pen-off.*` | Pen off. Template image: set `isTemplate = true`. |
| `Brand/menubar/glyph-pen-live.*` | Pen live. Coral tile. Not a template image. |
| `Brand/menubar/glyph-recording-dot.*` | Recording dot. The app draws the timer as text. |
| `Brand/tokens/annotate-tokens.json` | Color, type, motion and shape tokens |
| `docs/brand/source/` | HTML sources and the scripts that render every PNG |

At 32 px and 16 px the icon stroke is thicker and the fade is shorter, so the tail stays visible.

## Menu bar

Pen and Recording are separate switches. Each has its own sign.

| State | Menu bar |
| --- | --- |
| Pen off | Outline caret (template) |
| Pen live | Coral tile, caret knocked out |
| Recording | Caret, coral dot, timer `12:34` in SF Mono, tabular digits |
| Pen live and recording | Coral tile, coral dot, timer |

## Color

![Identity and tokens](identity.png)

| Token | Value | Use |
| --- | --- | --- |
| `signal.coral` | `#FF5B45` | Ink, brand, record dot, focus |
| `coral.hover` | `#FF7A66` | Hover, text links |
| `coral.press` | `#E2412D` | Pressed |
| `ink.halo` | `#0D0D0F` at 55%, 2 pt | Edge around ink on light screens |
| `ground` | `#0A0A0C` | Background |
| `surface` | `#141417` | Cards, windows |
| `raised` | `#1F1F23` at 86%, 20 pt blur | Floating bar, wheel |
| `text` | `#F5F5F7` | Primary text |
| `text.secondary` | `#A1A1A8` | 7.4:1 on ground |
| `text.tertiary` | `#8A8A93` | 5.4:1 on ground |

Rules:

- Text on coral is `ground`, never white. White on coral is 3.1:1.
- Recording uses coral, not system red. Two near reds compete. The dot and the timer mark recording.
- Coral shows only when something is live.

## Type

SF Pro and SF Mono (the system fonts). Web pages use Inter and JetBrains Mono.

| Style | Size / weight |
| --- | --- |
| Display | 48 / 700, tracking −3.5% |
| Title | 22 / 600 |
| Body | 15 / 400, line height 1.5 |
| Mono | 13, for times and file names |
| Label | 12 / 600, uppercase, tracking +14% |

Voice: short sentences, active verbs. "Pen on." "Moment saved." "Recording, 12:34."

## Motion

| Token | Value | Use |
| --- | --- | --- |
| `ack` | ≤ 50 ms | Any press shows a response |
| `press` | 80 ms, scale 0.96 | Button press |
| `bar` | 150 ms | Bar slides out of the bottom-left corner |
| `wheel` | 120 ms, scale 0.9 to 1 | Opens after a 180 ms hold |
| `glow` | 200 ms | Screen-edge glow in and out |
| `inkFade` | 1000 ms | All ink fades at expiry |
| `ease.out` | `cubic-bezier(.2, .9, .25, 1)` | Default. No bounce. |

Reduce Motion: slides become 100 ms crossfades. The ink fade stays, because it tells you the ink is gone.

## Floating bar and wheel

- Bar: 56 pt high, 16 pt radius, 44 pt targets, 12 pt from the screen corner.
- Bar order: mark, Pencil, Eraser, Undo, Redo, Clear all, divider, Record.
- Tucked: a 44 pt tab in the bottom-left corner while the pen is off.
- A window filter keeps the bar out of the recording.
- Wheel: 280 pt. Clockwise from the top: Pencil, Redo, Clear all, Eraser, Undo. The center cancels.

## Onboarding

![Onboarding](onboarding.png)

1. **Draw something.** Playground. No permission needed.
2. **Your hotkey.** ⌃⌥A. Tap to draw, hold for the wheel, Esc to stop.
3. **Allow Screen Recording.** The app finds the grant and restarts itself.
4. **Allow Microphone.** Two tracks: "Me" and "Others".
5. **Connect Google Drive.** Can be skipped.
6. **One tip for Meet.** Share your entire screen. Meet hides ink in a window or tab share.

Window: 560 × 520 pt. Steps crossfade in 150 ms.

## Rebuild the PNGs

The scripts in `source/` need Python 3, Node and Playwright. Edit the paths at the top of each, then run:

```sh
python3 build.py && python3 boards.py && node render.js
```
