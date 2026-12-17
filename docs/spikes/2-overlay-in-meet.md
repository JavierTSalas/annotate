# Spike 2: Overlay in a Meet share

## Question

Does a second participant in a Google Meet call see the ink when the presenter shares the entire screen? Does the floating bar stay out of the share?

The ink must show in the share. The floating bar and the wheel must not show in the share.

## Method

Use a real Mac with macOS 26. Use a second device, or a second browser profile on another computer, as the viewer. Do the steps in order. Write each result in the Result table.

1. Build and open the app: `scripts/run-app.sh`. Give Screen Recording permission when macOS asks. Open the app again after you give it.
2. Run `annotate status`. Make sure that the pen is off and the version is correct. Write down the display list and the window ids of the overlays, the bar and the wheel.
3. If there are two displays, make sure that `annotate status` lists two overlay windows.
4. In Chrome, start a Google Meet call. Join the same call from the viewer device.
5. In Meet, select **Present now**, then **Entire screen**. Select display 0.
6. Run `annotate pen on`. Make sure that the floating bar slides in from the bottom-left corner.
7. Run `annotate draw --shape circle`. Look at the viewer device.
   - Does the viewer see the circle?
   - Does the viewer see the floating bar?
8. Run `annotate draw --shape arrow --at 0.3,0.6`, then `annotate draw --shape box --at 0.7,0.4`. Make sure that the viewer sees all three shapes.
9. Hold the hotkey for 1 s, so that the wheel opens. Does the viewer see the wheel? Press Esc.
10. Open an app in full-screen mode (for example Keynote in play mode or Safari full screen). Run `annotate pen on` and `annotate draw --shape check`. Does the ink show above the full-screen app on the presenter screen? Does the viewer see it?
11. If there are two displays: in Meet, stop the share and share display 1. Run `annotate draw --display 1 --shape underline`. Does the viewer see the ink?
12. Repeat steps 5 to 8 in Safari. Repeat them in the Zoom desktop app, if it is available. Write each result in its own row.
13. Run `annotate clear` and `annotate pen off`. Stop the share.

Note: macOS 15.4 and later can ignore `sharingType = .none` for apps that capture through ScreenCaptureKit. So, test each browser and app separately.

## Pass criteria

All of these must be true in Chrome:

- The viewer sees the ink in an **Entire screen** share (steps 7 and 8).
- The ink shows above a full-screen app (step 10).
- The ink shows on the second display, and the viewer sees it there (step 11).
- The viewer does not see the floating bar or the wheel. One of these two must be true:
  - The app sets `NSWindow.sharingType = .none` on the bar and the wheel, and the share does not show them.
  - The bar tucks away while a screen share is active, so that the share does not show it.

## Result

**Pending: needs a real Mac.**

| Step | Chrome | Safari | Zoom |
| --- | --- | --- | --- |
| 7: viewer sees ink | | | |
| 7: viewer sees bar | | | |
| 9: viewer sees wheel | | | |
| 10: ink above full-screen app | | | |
| 11: ink on second display | | | |

What the documents say:

- On macOS 15.4 and later, a window with `sharingType = .none` can still show in a ScreenCaptureKit capture. An Apple DTS engineer says that no public API prevents screen capture. See [Apple Developer Forums thread 792152](https://developer.apple.com/forums/thread/792152) and [thread 859592](https://developer.apple.com/forums/thread/859592).
- A write-up from early 2026 says that the legacy CoreGraphics capture path still obeys `sharingType = .none`. It says that Chrome `getDisplayMedia` still uses that path, so Meet in Chrome hides the window. It says that the Zoom desktop app, new Teams and Safari use ScreenCaptureKit, so they show the window. See [How apps hide windows from screen capture, and what broke in macOS 15](https://www.producthunt.com/p/jobpath/how-apps-hide-windows-from-screen-capture-and-what-broke-in-macos-15). We did not find a document for macOS 26.
- Ink is in a normal overlay window. A share of the entire screen includes normal windows. So, the ink is likely to show. The test must confirm it.
- Our own recording does not depend on `sharingType`. Capture gives the bar and wheel window ids to `SCContentFilter` as excluded windows (`ControlStatus.windows.excludedFromCapture`).

## Decision

- If `sharingType = .none` hides the bar in Chrome: keep it. Also add the tuck rule below, because Safari, Zoom and a future Chrome can show the bar.
- If `sharingType = .none` does not hide the bar: the bar tucks away during a share. It shows again when the pen goes live and the pointer is near the bottom-left corner. The wheel is short-lived, so the wheel can show in a share.
- If the ink does not show in the share: stop and report it. Annotate has no value in a meeting without it. Try a different window level and collection behavior for the overlay, then test again.
