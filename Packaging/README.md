# Packaging

Files that go into `Annotate.app`. The scripts in `scripts/release/` use them.

| File | Use |
| --- | --- |
| `Info.plist` | Bundle template. `build-app.sh` replaces `@BUNDLE_ID@`, `@VERSION@`, `@BUILD@` and `@GIT_COMMIT@`. |
| `Annotate.entitlements` | Hardened runtime entitlements for the app and the CLI. |

Bundle layout:

```
Annotate.app/Contents/
  Info.plist
  MacOS/Annotate                  the menu bar app (SwiftPM product AnnotateApp)
  Helpers/annotate                the CLI
  Resources/AppIcon.icns          from Brand/icon/
  Resources/install-cli.sh        links the CLI into the PATH
```

How to build, sign and ship: [docs/release.md](../docs/release.md).
