# Install

## Requirements

- macOS 26 or later. Annotate uses SpeechAnalyzer, which needs macOS 26.
- Swift 6 toolchain (Xcode 26), to build from source.
- Headphones in calls. See [Google Meet](google-meet.md#use-headphones).

## Download the app

**Planned.** A zip of `Annotate.app` will be on the [Releases](https://github.com/JavierTSalas/annotate/releases) page. Until the app has a Developer ID signature, macOS shows a Gatekeeper warning on first open. Right-click the app, click **Open**, then click **Open** again.

## Build from source

**Available** for the CLI.

```sh
git clone https://github.com/JavierTSalas/annotate.git
cd annotate
swift build -c release
swift test
```

Put the CLI in your PATH:

```sh
ln -sf "$PWD/.build/release/annotate" /usr/local/bin/annotate
annotate --version
```

The app bundle script `scripts/bundle.sh` is **planned**.

## Grant permissions

Annotate asks for each permission only when a step needs it. Drawing needs none.

| Permission | Needed for | Asked when |
| --- | --- | --- |
| Screen Recording | Video, system audio, moment screenshots | You click Record the first time, or onboarding step 3 |
| Microphone | Your voice on track 3 | Onboarding step 4, or the first recording |
| System Audio Recording | The sound of the call: the other people | Onboarding step 5, or the first recording |
| Speech Recognition | The on-device transcript | The first transcript (planned) |

After you grant Screen Recording, macOS may need the app to restart. Onboarding detects the grant and restarts Annotate for you. *(Planned)*

When you run the CLI from Terminal, macOS gives the permission to **Terminal** (or iTerm, or your editor), not to Annotate. Grant it there.

## Check the setup

**In review** (pull request 2).

```sh
annotate doctor
```

`doctor` prints the permissions, the displays, the audio inputs and the video encoders. It exits with code 1 when something is missing. The last line is `OK` when all is ready.

## Uninstall

1. Quit Annotate from the menu bar.
2. Delete `Annotate.app` and the `annotate` link.
3. Delete the settings: `~/Library/Application Support/Annotate/`.
4. Your sessions stay in `~/Movies/Annotate/`. Delete them yourself if you want to.
5. To reset the permissions: `tccutil reset ScreenCapture` and `tccutil reset Microphone`. This resets them for every app.
