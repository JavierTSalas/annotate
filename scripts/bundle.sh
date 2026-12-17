#!/usr/bin/env bash
# Build Annotate.app in dist/ and sign it.
#
# Usage: scripts/bundle.sh [--install]
#   --install  Copy the app to /Applications and link the CLI to /usr/local/bin/annotate.
#
# Set ANNOTATE_SIGN_IDENTITY to sign with a real identity. The default is an ad hoc signature.
set -euo pipefail

# The release thread owns the full build in scripts/release/build-app.sh.
# When it exists, this script is only a wrapper around it.
release="$(dirname "${BASH_SOURCE[0]}")/release/build-app.sh"
if [[ -x "$release" ]]; then
  exec "$release" --debug --native "$@"
fi

install=0
for arg in "$@"; do
  case "$arg" in
    --install) install=1 ;;
    -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown option $arg" >&2; exit 2 ;;
  esac
done

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: Annotate.app builds only on macOS." >&2
  exit 1
fi

version="$(grep -E 'static let current = "' Sources/AnnotateCore/Session/Manifest.swift \
  | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/')"
if [[ -z "$version" ]]; then
  echo "error: cannot read AnnotateVersion.current from Manifest.swift." >&2
  exit 1
fi

echo "Building Annotate $version (release)..."
swift build -c release --product AnnotateApp
swift build -c release --product annotate
bin="$(swift build -c release --show-bin-path)"

app="$root/dist/Annotate.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/AnnotateApp" "$app/Contents/MacOS/Annotate"
cp "$bin/annotate" "$app/Contents/Resources/annotate"
sed "s/__VERSION__/$version/g" Resources/Info.plist > "$app/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
fi
plutil -lint "$app/Contents/Info.plist" >/dev/null

identity="${ANNOTATE_SIGN_IDENTITY:--}"
# codesign --deep skips executables in Resources, so sign the CLI first.
codesign --force --sign "$identity" "$app/Contents/Resources/annotate"
codesign --force --deep --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
echo "$app"

if [[ "$install" == 1 ]]; then
  rm -rf /Applications/Annotate.app
  cp -R "$app" /Applications/Annotate.app
  echo "Installed /Applications/Annotate.app"
  cli=/Applications/Annotate.app/Contents/Resources/annotate
  if [[ -w /usr/local/bin ]]; then
    ln -sf "$cli" /usr/local/bin/annotate
    echo "Linked /usr/local/bin/annotate"
  else
    echo "/usr/local/bin is not writable. To link the CLI, run:"
    echo "  sudo ln -sf $cli /usr/local/bin/annotate"
  fi
fi
