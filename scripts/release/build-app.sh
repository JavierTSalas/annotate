#!/usr/bin/env bash
# Builds Annotate.app from the SwiftPM targets and signs it.
#
#   scripts/release/build-app.sh                 # release, universal, ad hoc signature
#   scripts/release/build-app.sh --debug --native  # fast local build
#   ANNOTATE_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/release/build-app.sh
#
# Output: dist/Annotate.app. Then run verify.sh and package.sh.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos

CONFIG=release
ARCHS=(arm64 x86_64)
IDENTITY="${ANNOTATE_SIGN_IDENTITY:--}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug) CONFIG=debug ;;
        --release) CONFIG=release ;;
        --native) ARCHS=() ;;
        --arch) ARCHS+=("$2"); shift ;;
        --sign) IDENTITY="$2"; shift ;;
        --out) DIST="$2"; APP="$DIST/$APP_NAME.app"; shift ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done

VERSION="$(annotate_version)"
BUILD="$(annotate_build_number)"
COMMIT="$(annotate_git_commit)"
[[ -n "$VERSION" ]] || die "cannot read AnnotateVersion.current"

ARCH_FLAGS=()
# ${a[@]+"${a[@]}"}: macOS bash 3.2 rejects an empty array under set -u.
for a in ${ARCHS[@]+"${ARCHS[@]}"}; do ARCH_FLAGS+=(--arch "$a"); done

ARCH_LABEL="${ARCHS[*]+${ARCHS[*]}}"
[[ -n "$ARCH_LABEL" ]] || ARCH_LABEL=native
log "Build $APP_NAME $VERSION ($BUILD), $CONFIG, $ARCH_LABEL"
cd "$ROOT"
swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN="$(swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"
[[ -x "$BIN/AnnotateApp" ]] || die "missing $BIN/AnnotateApp"
[[ -x "$BIN/annotate" ]] || die "missing $BIN/annotate"

log "Assemble $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/AnnotateApp" "$APP/Contents/MacOS/$APP_NAME"
# The CLI lives in Helpers: "annotate" and "Annotate" collide in MacOS/ on
# a case-insensitive disk.
cp "$BIN/annotate" "$APP/Contents/Helpers/annotate"
cp "$ROOT/scripts/release/install-cli.sh" "$APP/Contents/Resources/install-cli.sh"
chmod 755 "$APP/Contents/Resources/install-cli.sh"

# SwiftPM resource bundles, if a target declares resources.
shopt -s nullglob
for b in "$BIN"/*.bundle; do cp -R "$b" "$APP/Contents/Resources/"; done
shopt -u nullglob

sed -e "s/@BUNDLE_ID@/$BUNDLE_ID/" \
    -e "s/@VERSION@/$VERSION/" \
    -e "s/@BUILD@/$BUILD/" \
    -e "s/@GIT_COMMIT@/$COMMIT/" \
    "$PACKAGING/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$APP/Contents/PkgInfo"

"$ROOT/scripts/release/make-icon.sh" "$APP/Contents/Resources/AppIcon.icns" \
    || log "No icon. The app uses the generic icon."

"$ROOT/scripts/release/sign.sh" "$APP" "$IDENTITY"

log "Done: $APP"
