# Google Meet

Annotate is a native app. It does not join the call and it needs no Meet extension.

## Share "Entire screen"

Your ink is a window on top of your apps. Meet sends only what you share.

| Meet share | The others see your ink | Your recording has your ink |
| --- | --- | --- |
| **Entire screen** | Yes | Yes |
| A window | No | Yes |
| A Chrome tab | No | Yes |

1. In Meet, click **Present now** (or **Share screen**).
2. Click **Entire screen**.
3. Choose the display you draw on.
4. Press **⌃⌥A** and draw.

With two displays, share the display you draw on. Annotate records one display: the main display by default.

The floating bar may show in the Meet share. Spike 2 tests this. When the pen is off, the bar tucks into a small tab in the corner.

## Use headphones

With speakers, your microphone records the other people a second time.

- The transcript then has their words twice. Annotate removes most of these lines, but not all.
- Headphones give a clean "me" track and a clean "others" track.

AirPods work. When the microphone opens, macOS lowers their audio quality. This is normal Bluetooth behavior. Annotate converts the audio, so the recording stays correct.

## Record the meeting audio

Annotate records system audio. This includes Meet in Chrome, Safari or the Meet app. No virtual audio device is needed.

Check before an important call:

```sh
annotate doctor
annotate capture record --seconds 10 --json
```

In the JSON, `recording.audio` has one entry for each track. `frames` must be more than 0 for the system and microphone tracks. *(In review)*

## Tell the others

You record other people. Tell them before you start. Your company or your local law can require consent. See [Privacy](../privacy.md).
