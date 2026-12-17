#!/usr/bin/env bash
# Signs Annotate.app and the CLI inside it.
#
#   scripts/release/sign.sh dist/Annotate.app            # ad hoc ("-")
#   scripts/release/sign.sh dist/Annotate.app "Developer ID Application: Name (TEAMID)"
#   scripts/release/sign.sh dist/Annotate.app "Annotate Local"   # self-signed, see docs/release.md
#
# Every path uses the hardened runtime and Packaging/Annotate.entitlements.
# Only a real identity gets a secure timestamp; notarization needs it.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos

TARGET="${1:?usage: sign.sh APP [IDENTITY]}"
IDENTITY="${2:-${ANNOTATE_SIGN_IDENTITY:--}}"
ENT="$PACKAGING/Annotate.entitlements"

FLAGS=(--force --options runtime --entitlements "$ENT")
if [[ "$IDENTITY" == "-" ]]; then
    log "Sign ad hoc (grants reset on each new build; see docs/release.md)"
    FLAGS+=(--timestamp=none)
else
    log "Sign with \"$IDENTITY\""
    FLAGS+=(--timestamp)
    [[ -n "${ANNOTATE_KEYCHAIN:-}" ]] && FLAGS+=(--keychain "$ANNOTATE_KEYCHAIN")
fi

# Inside out: nested code first, then the app.
shopt -s nullglob
for b in "$TARGET"/Contents/Resources/*.bundle; do
    codesign --force --sign "$IDENTITY" "$b"
done
shopt -u nullglob
codesign "${FLAGS[@]}" --identifier "$CLI_ID" --sign "$IDENTITY" \
    "$TARGET/Contents/Helpers/annotate"
codesign "${FLAGS[@]}" --identifier "$BUNDLE_ID" --sign "$IDENTITY" "$TARGET"

codesign --verify --strict --deep --verbose=1 "$TARGET"
