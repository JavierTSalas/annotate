# Spike 6: Hotkey hold

## Question

Can the app detect a hold of the hotkey (Control-Option-A) without Accessibility permission?

The design needs a key-down and a key-up. Key-down arms the pen. A hold of 180 ms opens the wheel. A Carbon hotkey from `RegisterEventHotKey` needs no permission. We must know if it also sends `kEventHotKeyReleased` every time.

## Method

Use a real Mac with macOS 26. Do not give Annotate Accessibility permission or Input Monitoring permission. Check this in **System Settings > Privacy & Security** before you start.

1. Build and open the app: `scripts/run-app.sh`.
2. Run `annotate status --json`. Write down `hotkey_presses` and `hotkey_releases`. Make sure that the pen is off.
3. Tap the hotkey one time. Run `annotate status --json`. Both counts must increase by 1. The pen must be on.
4. Press Esc. Make sure that the pen is off.
5. Hold the hotkey 100 times. Hold it for about 0.5 s each time. Release it between holds. After every 10 holds, run `annotate status --json` and write down both counts.
   - Make sure that the wheel opens at each hold.
   - Make sure that the wheel closes or selects at each release.
6. Do 20 holds with a different focused app each time: Finder, Safari, Chrome with Meet, Terminal, a full-screen app, and the Annotate bar itself.
7. Measure the time from the hotkey to the pen:
   - Run `annotate hotkey tap` 30 times. Use `annotate status --json` after each one to confirm that the pen is on. Then press Esc.
   - Run `annotate hotkey hold` 30 times. Make sure that the wheel opens.
   - Run `annotate bench --samples 30` and read the hotkey rows, if the app reports them.
8. With a screen recorder at 120 fps or a phone slow-motion video, film 10 real hotkey taps. Count the frames from the key-down to the pen cursor.

## Pass criteria

- 100 of 100 holds are detected: `hotkey_presses` and `hotkey_releases` both increase by exactly 100 in step 5. The wheel opens for each hold.
- No permission prompt appears. Annotate is not in the Accessibility list or the Input Monitoring list.
- From the hotkey to the pen takes less than 50 ms (95th percentile) in step 7 and step 8.

## Result

**Pending: needs a real Mac.**

| Check | Value |
| --- | --- |
| Presses after 100 holds | |
| Releases after 100 holds | |
| Wheel opened | of 100 |
| Permission prompt | |
| Hotkey to pen, p95 | ms |

What the documents say:

- Carbon `RegisterEventHotKey` needs no Accessibility permission. One library reports that it registered a hotkey on macOS 26 with no dialog and no grant. See [go-macos/hotkey](https://pkg.go.dev/github.com/go-macos/hotkey).
- An app installs a Carbon handler for both `kEventHotKeyPressed` and `kEventHotKeyReleased`. A design note uses both events with `RegisterEventHotKey`, without Accessibility. See [Kentzo: hot key gist](https://gist.github.com/Kentzo/f8289d99c5d93d81f5ca60b7adc94fae) and [Building a Better RegisterEventHotKey](https://medium.com/@avaidyam/building-a-better-registereventhotkey-900afd68f11f). We did not find an Apple document that promises the release event on macOS 26. The test must confirm it.
- Since macOS Sequoia, a hotkey must use at least one modifier that is not Shift or Option. Control-Option-A has Control, so it is allowed. Do not let users pick Option-only or Option-Shift hotkeys. See [Apple Developer Forums thread 763878](https://developer.apple.com/forums/thread/763878).
- An event tap (`CGEventTap`) sees key-up for every key, but it needs Accessibility or Input Monitoring permission. See [Apple Developer Forums thread 735204](https://developer.apple.com/forums/thread/735204).

## Decision

- If the release event arrives for 100 of 100 holds: use `RegisterEventHotKey` with pressed and released handlers. Ask for no permission.
- If the release event is missing or late: fall back to tap-only. A tap toggles the pen. A second tap within 300 ms opens the wheel. The floating bar gives every tool. Offer the hold as an option that needs Input Monitoring permission, and use a listen-only `CGEventTap` for it.
- If hotkey to pen is over 50 ms: profile the path from the Carbon handler to the overlay. Show the pen cursor before other work.
