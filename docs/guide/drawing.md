# Draw

**Planned** in the app. The rules below (undo, expiry, moments) are **available** in AnnotateCore and tested. The overlay, the hotkey, the wheel and the bar are in progress.

## Pen on, pen off

| Signal | Pen off | Pen live |
| --- | --- | --- |
| Cursor | System arrow | Coral pen dot |
| Screen edge | Nothing | Thin coral glow |
| Floating bar | A small tab in the bottom-left corner | Slides out of the bottom-left corner |
| Menu bar icon | Outline caret | Coral tile |
| Clicks | Go to your apps | Draw |

When the pen is off, Annotate does not touch your clicks.

## The hotkey

The default is **⌃⌥A** (Control-Option-A). Change it in onboarding or in [Settings](settings.md).

| Do | Result |
| --- | --- |
| Tap ⌃⌥A | Pen on. Tap again: pen off. |
| Press Esc | Pen off. The ink stays until it expires. |
| Hold ⌃⌥A for 180 ms | The wheel opens at the cursor |

The hotkey needs no Accessibility or Input Monitoring permission.

## The wheel

Hold the hotkey. The wheel opens at the cursor in 120 ms.

```text
              Pencil
      Undo              Redo
            ( cancel )
     Eraser           Clear all
```

Clockwise from the top: Pencil, Redo, Clear all, Eraser, Undo. Move toward a segment and release the key.
A fast flick selects before the wheel draws, when the pen is already on. When the key switches the pen on, a move is just a move to where you write: it never undoes or clears. Release in the center to cancel.

## The floating bar

The bar holds six controls, in this order:

```text
[ ^ ]  Pencil  Eraser  Undo  Redo  Clear all  |  ● Record
```

- It slides out of the bottom-left corner in 150 ms when the pen goes live.
- It tucks into the corner when the pen goes off.
- It is not in your recording. A window filter removes it.

## The tools

| Tool | What it does |
| --- | --- |
| **Pencil** | Draws in coral with a thin dark halo, so the ink reads on light and dark screens |
| **Eraser** | Removes a whole stroke when you touch it |
| **Undo** | Removes the last change. Undo also brings back ink after Clear all or after expiry. |
| **Redo** | Puts back what Undo removed |
| **Clear all** | Removes all ink now, and on the screen it switches the pen off, so your next click reaches the app under it. On a whiteboard or in the playground the pen stays on. Undo brings the ink back until your next stroke. |

There are no shapes, text, stickers or colors. This is deliberate.

## Expiry

All ink shares **one timer**.

- Each pen-up, erase, undo or redo restarts the timer.
- At 60 s after your last action, all ink fades in 1 s.
- The pen then switches off.
- Undo brings the ink back until your next stroke.

So ink never vanishes while you are still drawing. Change the time in [Settings](settings.md). **0** means the ink never fades.
