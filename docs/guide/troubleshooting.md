# Troubleshooting

Start with:

```sh
annotate doctor
```

It checks the permissions, the displays, the audio inputs and the encoders. *(In review)*

## Permissions

### Annotate asks for Screen Recording again every month

This is macOS behavior since macOS 15. macOS asks again about once a month for every app that records the screen. Annotate cannot remove the prompt.

Click **Allow**. Your settings and sessions do not change.

### I allowed Screen Recording, but the video is black or only shows the wallpaper

1. Open **System Settings** › **Privacy & Security** › **Screen & System Audio Recording**.
2. Turn Annotate off, then on.
3. Quit Annotate and open it again. macOS applies the grant only after a restart.

For the CLI, the permission belongs to your terminal app (Terminal, iTerm, VS Code), not to Annotate. Turn it on for that app and restart it.

### Every new build asks for the permissions again

A build with an ad hoc signature gets a new identity each time. macOS drops the grant. This stops when the app has a Developer ID signature. For development, reset and grant again:

```sh
tccutil reset ScreenCapture
tccutil reset Microphone
```

These commands reset the grant for every app.

## Audio

### The recording has no sound from the other people

- Check that `record_system_audio` is `true` in [Settings](settings.md).
- Check that the Screen Recording permission is on. It also covers system audio.
- Play a sound and run `annotate capture record --seconds 5 --json`. The `system_audio` track must show `frames` more than 0, and `silenceFilled` must be `false`.

### The recording has no sound from me

- Open **System Settings** › **Privacy & Security** › **Microphone**. Turn Annotate (or your terminal) on.
- Check `record_microphone` in [Settings](settings.md).
- Choose the right input. List the devices with `annotate doctor`, then pass `--microphone-id`.
- Check that Meet has not muted your microphone at the system level.

### The transcript shows the same words twice

You used speakers. The microphone recorded the call again. Annotate removes most repeated lines. Use headphones for a clean transcript.

### AirPods sound bad during the call

macOS switches AirPods to a lower-quality mode when any app uses their microphone. This is Bluetooth behavior. The recording stays correct.

## Ink

### The others in Meet do not see my ink

Share **Entire screen**. A window or tab share leaves out the ink. See [Google Meet](google-meet.md).

### My ink disappeared

All ink fades 60 s after your last action. Press **Undo** to bring it back. Change the time with `expiry_seconds`. `0` means never.

### My clicks do not reach my apps

The pen is live. Press **Esc**, or tap the hotkey. Check the menu bar: the outline icon means pen off.

### The hotkey does nothing

Another app may use the same chord. Choose another hotkey in Settings.

## Sessions

### Annotate quit during a meeting

The recording keeps all but the last 2 s. Repair the session:

```sh
annotate sessions rebuild "~/Movies/Annotate/<session>"
annotate sessions verify "~/Movies/Annotate/<session>"
```

### `sessions verify` reports an error

Each line names the file and the rule. The rules are in [session format](../session-format.md#rules-that-annotate-sessions-verify-checks). Exit code 1 means at least one error. Warnings do not fail.

### Where are my sessions?

`~/Movies/Annotate/`, unless you changed `sessions_root`. List them with `annotate sessions list`.

## Get help

Open an issue on [GitHub](https://github.com/JavierTSalas/annotate/issues). Attach the output of `annotate doctor --json` and `annotate sessions verify --json <session>`. Do not attach a recording unless you want others to see it.
