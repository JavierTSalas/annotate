# One window: Sessions and Settings

Status: spec for PR 48, second pass. The person's feedback on the first pass:
- "Consolidate these two UIs. Throw everything on the left."
- "Update the logo at the top."
- "Improve the auto-generated stuff." (Most rows say "Untitled session".)
- "The onboarding UX was really good. Apply that level of polish here."
- "I need to be able to see everything. Put a global search."
- "It feels like three different UIs. Take from onboarding, redesign everything else. Accessible, sub-200 ms everywhere."

## 1. One design language: the onboarding one

Onboarding is the reference (`Sources/AnnotateApp/Onboarding`, `docs/guide/images/onboarding-*.png`):
- Near-black ground `#0A0A0C`, surface `#141417`, raised `#1F1F23`, hairline white 8 %.
- Big, plain type: title 22 semibold, body 15, labels 12 semibold. Short sentences.
- Content sits in rounded cards (radius 12, continuous) on the ground, generous padding (20 to 24).
- One coral primary button (`CoralButtonStyle`, dark text on coral), quiet secondary buttons (`QuietButtonStyle`). Height 40 for main actions, 28 for small ones.
- Motion: 150 ms ease-out (`BrandTokens.easeOut`), press scale 0.96 for 80 ms, reduce motion respected.

Apply it everywhere in the new window, Settings panes included. `Palette` keeps a light variant built
from the same structure (ground, surface, raised, hairline, three text levels, coral), so light mode
reads as the same design, not as a different app. Dark is the default look; Automatic follows macOS.
Retire the ad-hoc styles: `HeaderButton`, `QuietSmallButton`, `CoralSmallButton` become two sizes of the
onboarding button styles. One `Chip`, one `SearchField`, one `Card`, one `SectionTitle`.

## 2. One window, everything on the left

The app has one main window, "Annotate". The separate Settings window goes away: ⌘, and every
"Settings…" item open this window on Settings > General (`SettingsWindow.show(pane)` routes here, so
onboarding, permission guides and the status menu keep working).

Sidebar, top to bottom:
1. **Brand row**: the gradient A mark (`AnnotateMark`) at 22 pt and the word "Annotate" (15 semibold),
   beside the window buttons. A coral **Record** button (or "Stop 12:04" with a pulsing dot while recording).
2. **Global search field** ("Search everything  ⌘K"). Click or ⌘K opens the search panel (section 4).
3. **Library**: All sessions, Pinned, Today, Last 7 days, With moments, Not in Drive. Counts at the right.
4. **People** and **Topics** (top 6 each, "Show all" expands).
5. **Views**: Calendar, Storage.
6. **Settings**: General, Recording, Meetings, Sessions & Drive, Permissions. A small dot on Permissions
   when something is not allowed.
7. Footer: Smart search state.

The sidebar can collapse (⌃⌘S); collapsed, it keeps a 52 pt icon rail, never disappears.
Settings panes show in the main area at a readable width (max 640), as onboarding-style cards,
with the same controls and bindings as `SettingsPanes.swift` today.

## 3. See everything

- The list column shows every session. Very short sessions (no moments, no transcript, under 30 s)
  are not hidden; they are dimmed and grouped at the end of their day under "Short clips (n)", expandable.
- No clipped text anywhere: titles wrap to 2 lines in the review header; rows truncate with full text in
  the tooltip and the accessibility label.
- Review: everything of a session is reachable without hunting: header (title, date, length, people, sync),
  player, timeline, then tabs Transcript, Moments, Summary. Empty states say what to do in one sentence.

## 4. Global search (⌘K)

A centered panel (onboarding card style, 640 wide), over a dimmed window, opened from any view:
- One field. Results update on each key, off the main thread, newest generation wins.
- Groups, in this order, up to 5 each with "Show all n": **Sessions** (title, people, topics),
  **Said** (transcript lines with time and speaker, excerpt with the match highlighted),
  **Moments** (ink descriptions and words around them, with the thumbnail),
  **Settings** (each pane and each control label, e.g. "Hotkey", "Ink fades after"),
  **Actions** (Start recording, Open Calendar, Appearance: Dark/Light/Automatic, Free up space).
- ↑/↓ move, Return opens (a transcript hit opens the session and seeks to the line), Esc closes,
  ⌘1…⌘5 jump to a group. Mouse hover selects.
- Fully keyboard and VoiceOver usable: the field announces the result count; each row has a label.

## 5. Better automatic names

`LibraryEntry.displayTitle` today: meeting title, session title, Claude title, else "Untitled session".
New fallback chain, computed when the library reads a session (no cost at draw time):
1. Meeting or calendar title.
2. Session title, unless it is a bare meeting code like `jeq-vbmw-sdv`; then "Google Meet call".
3. Claude Code insights title.
4. Screen context of the moments: the most common window or page title, cleaned
   (strip " - Google Chrome", app names, URLs to their host), e.g. "Q4 forecast (Sheets)".
5. The first transcript sentence with 4 or more words, cut to 6 words with "…".
6. "<Weekday> <time> recording", e.g. "Thursday 10:38 PM recording". Never "Untitled session".
Keep a `titleSource` so the UI can show automatic titles in secondary color with a sparkle tooltip
("Named from the transcript"). Rename from the review header (click the title) writes `title` to
`session.json` through an AnnotateCore function with a test.

## 6. Menu bar logo

The status item glyph becomes the A of the brand mark, same geometry as `AnnotateMark`.
Pen off: template outline A. Pen live: the full-color gradient A (not a template), so the live state
is obvious. Recording: the A with a small coral dot. Render both at 18 pt @1x and @2x; update
`Brand/menubar/*.svg|png` and `MarkIcon.swift`, and the docs image test.

### Menu bar panel

A click on the A opens a small panel (288 pt wide, `StatusPanel.swift`) in the onboarding look,
light and dark from `Palette`. Top to bottom: the gradient A, "Annotate" and one status word
(Ready, Pen live, or the moment count while recording); a coral **Record** button ("Stop 12:04"
while recording); a card with the Pen switch, its hotkey and Screen / Whiteboard / Playground;
"Open Sessions"; a footer with Settings and Quit. Ink lifetime and About moved out: they live in
Settings > General. The panel is built once at launch, shows without animation, and every change
redraws under 200 ms (`StatusPanelTests`). Esc or a click outside closes it.

## 7. Accessibility

- Every control has a label; icon buttons have help text; rows are one element with a full sentence
  ("Q4 forecast review, today 5:45 AM, 32 minutes, 4 moments, with Dana Ruiz and 2 more").
- Full keyboard: Tab order sidebar → list → detail; focus ring visible (coral, 2 pt).
- Contrast 4.5:1 for text in both modes (check `Palette` values with a test that computes contrast).
- Respect Reduce Motion and Increase Contrast (hairlines become 20 %).

## 8. Speed budget: 200 ms

Keep the timing tests from the first pass and add: open ⌘K panel, type in ⌘K (200 sessions, each key),
open a settings pane, switch Settings ↔ Sessions, expand "Short clips", rename a session.
Every limit 200 ms; never loosen one.

## 9. Snapshots

Light and dark of: Sessions, a review, ⌘K with results in each group, each Settings pane,
Calendar, Storage, the collapsed rail, an empty library. The menu bar glyph in three states.
