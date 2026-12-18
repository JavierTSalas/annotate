# Build, sign and release

Result: `dist/Annotate.app` and `dist/Annotate-<version>-<build>.zip`.
CI builds both when started by hand (Actions tab, Release, "Run workflow"). The latest build is the
[nightly prerelease](https://github.com/JavierTSalas/annotate/releases/tag/nightly).

## Install a build

1. Download `Annotate-….zip` from the nightly prerelease. Unzip it.
2. Move `Annotate.app` to `/Applications`.
3. Open it. The app has no Dock icon. Look for the caret in the menu bar.

The nightly build has an ad hoc signature and is not notarized. macOS blocks the first launch.
Do one of these once:

- System Settings → Privacy & Security → **Open Anyway**.
- Terminal: `xattr -dr com.apple.quarantine /Applications/Annotate.app`

Check the download: `shasum -a 256 -c Annotate-….zip.sha256`.

### CLI

```sh
/Applications/Annotate.app/Contents/Resources/install-cli.sh             # /usr/local/bin, else ~/.local/bin
/Applications/Annotate.app/Contents/Resources/install-cli.sh --uninstall
```

The script makes a link, not a copy. The CLI always matches the app.

## Build on a Mac

Needs macOS 26 and Xcode 26 (Swift 6.2).

```sh
scripts/release/build-app.sh                 # release, arm64 + x86_64, ad hoc
scripts/release/build-app.sh --debug --native  # fast local build
scripts/release/verify.sh                    # plist, signature, architectures, launch
scripts/release/package.sh                   # zip + sha256
open dist/Annotate.app
```

| Variable | Default | Use |
| --- | --- | --- |
| `ANNOTATE_SIGN_IDENTITY` | `-` (ad hoc) | Signing identity name |
| `ANNOTATE_BUNDLE_ID` | `app.annotate.Annotate` | Bundle id. Permissions are stored per bundle id. |
| `ANNOTATE_BUILD_NUMBER` | commit count | `CFBundleVersion` |
| `ANNOTATE_KEYCHAIN` | login keychain | Keychain with the identity |
| `ANNOTATE_DIST` | `dist/` | Output folder |

The version is `AnnotateVersion.current` in `Sources/AnnotateCore/Session/Manifest.swift`.
Change it there only.

## Signing paths

| Path | Who | Permissions after a rebuild | Gatekeeper |
| --- | --- | --- | --- |
| Ad hoc (`-`) | CI now, anyone | **Lost.** macOS asks again for Screen Recording and Microphone. | Blocked on first open |
| Self-signed "Annotate Local" | Local development | Kept | Not used (local build has no quarantine) |
| Developer ID + notarization | Releases for teammates | Kept | Opens with no warning |

All three use the hardened runtime and `Packaging/Annotate.entitlements`.

### Why ad hoc loses permissions

macOS stores privacy grants against the code signature. An ad hoc signature changes with every build.
So each new build asks again. A stable certificate fixes this.

### Self-signed identity for local work

1. Open Keychain Access → Certificate Assistant → Create a Certificate.
2. Name `Annotate Local`. Identity type: Self Signed Root. Certificate type: **Code Signing**.
3. Build with it:

```sh
ANNOTATE_SIGN_IDENTITY="Annotate Local" scripts/release/build-app.sh --debug --native
```

Grant Screen Recording once. Later builds keep it.

### Developer ID and notarization

Needs an Apple Developer Program membership (Team ID).

1. In Xcode → Settings → Accounts, create a **Developer ID Application** certificate.
2. Store notary credentials once:
   `xcrun notarytool store-credentials annotate --apple-id YOU --team-id TEAMID`
3. Build, notarize, package:

```sh
ANNOTATE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/release/build-app.sh
NOTARY_PROFILE=annotate scripts/release/notarize.sh
scripts/release/package.sh
```

`notarize.sh` refuses an ad hoc or self-signed app.

### Turn on signing in CI

Fast path, on your Mac (one command; the browser step is one upload):

```sh
curl -fsSL https://raw.githubusercontent.com/JavierTSalas/annotate/claude/project-thread-6q9s1f/scripts/release/setup-signing.sh | bash -s -- TEAM_ID ISSUER_ID
```

It makes the key and CSR, opens the Developer ID page, waits for the `.cer`,
imports the identity, stores every secret below with `gh`, and starts a build.
Put the App Store Connect key (`AuthKey_*.p8`) in `~/Downloads` first to turn on notarization.

Manual path:

Add these repository secrets (Settings → Secrets and variables → Actions).
CI signs with Developer ID when the first two exist, and notarizes when the notary key exists too.

| Secret | Value |
| --- | --- |
| `MACOS_CERT_P12_BASE64` | `base64 -i DeveloperID.p12` (certificate and private key) |
| `MACOS_CERT_PASSWORD` | Password of the .p12 |
| `APPLE_TEAM_ID` | 10-character Team ID |
| `NOTARY_KEY_P8_BASE64` | `base64 -i AuthKey_XXXX.p8` (App Store Connect API key, Developer role) |
| `NOTARY_KEY_ID` | Key ID |
| `NOTARY_ISSUER_ID` | Issuer ID |

No workflow change is needed.

## CI

`.github/workflows/release.yml` on `macos-26`:

It runs only by hand. Pushes and pull requests do not start it.

| Event | Result |
| --- | --- |
| Manual run | Build, verify, zip as a workflow artifact (14 days), then replace the `nightly` prerelease |

`verify.sh` fails the run on: a bad plist, a missing usage string, `LSUIElement` not false (the Dock icon),
a signature that does not verify, no hardened runtime, a CLI that does not run, or an app that crashes at launch.

## Reset permissions for a test

```sh
scripts/release/reset-permissions.sh            # Screen Recording, Microphone, Speech, Audio Capture, Automation
scripts/release/reset-permissions.sh --all-data # also app defaults; sessions stay
```

Then open the app again. Onboarding starts from the permission steps.

macOS 15 and later ask again for Screen Recording about once a month. This is system behavior.

## Dev builds on this Mac (one click)

The main line reaches the Mac without an agent, a Terminal window or a `.command` file.

1. `scripts/dev/stage.sh` fetches the main line head, builds it (native, release, incremental in
   `~/Library/Application Support/Annotate/Dev Builds/src`), signs it with the team identity
   and writes `Dev Builds/latest.json`. A commit that is staged or installed already is skipped.
2. Settings > General > Updates > **Build updates automatically**: while Annotate is open, it runs step 1
   every 2 minutes as its own child process. No LaunchAgent, nothing in Login Items. **Check now** runs it once.
3. Annotate reads `latest.json` every 15 s. A newer build shows as **Update ready** in the menu bar
   panel and the sidebar, with the changes since the installed build. **Restart** quits, swaps the
   app and starts the new build. Not during a recording.
4. The swap checks the signature and that the team is the same as the installed copy's. The old
   copy goes to `Dev Builds/previous/Annotate.app`. On any failure the old copy starts again;
   the reason is in the log (`log show --predicate 'senderImagePath CONTAINS "logger"' | grep annotate-update`).

The panel footer shows the running build and commit.

## Updates (planned)

Not built yet. Start after Developer ID signing works, because Sparkle needs a stable signature.

1. Add [Sparkle 2](https://github.com/sparkle-project/Sparkle) (MIT) as a SwiftPM dependency of `AnnotateApp`. List it in `docs/third-party.md`.
2. Make an EdDSA key with Sparkle's `generate_keys`. Private key: CI secret `SPARKLE_ED_PRIVATE_KEY`. Public key: `SUPublicEDKey` in `Packaging/Info.plist`.
3. Feed: `appcast.xml` as an asset of a stable `latest` release. `SUFeedURL` points to it.
4. CI: after notarization, `sign_update` the zip and write the appcast entry.
5. Sign `Sparkle.framework` and its XPC services inside out in `sign.sh`, before the app.
6. Menu: "Check for Updates…". Automatic checks once a day, off during a recording.

Nightly builds stay outside the feed. Only tagged releases update users.

## Release checklist

1. Change `AnnotateVersion.current`. Merge to `master`.
2. Check the nightly build opens on a clean Mac with macOS 26.
3. Tag `vX.Y.Z`. (A tag workflow comes with the Sparkle step.)
