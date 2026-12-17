#!/usr/bin/env bash
# Notarizes and staples a Developer ID signed Annotate.app.
#
#   scripts/release/notarize.sh [dist/Annotate.app]
#
# Credentials, one of:
#   NOTARY_PROFILE=name   a profile saved by `xcrun notarytool store-credentials`
#   NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER_ID   an App Store Connect API key
#
# An ad hoc or self-signed app cannot be notarized. Sign with Developer ID first.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos

TARGET="${1:-$APP}"
# Read codesign output into a variable first: `cmd | grep -q` fails under
# pipefail when grep exits early and cmd gets SIGPIPE.
INFO="$(codesign -d --verbose=2 "$TARGET" 2>&1)"
if grep -q '^Signature=adhoc' <<<"$INFO"; then
    die "the app has an ad hoc signature; sign with Developer ID first"
fi
grep -q '^Authority=Developer ID Application' <<<"$INFO" \
    || die "the app is not signed with a Developer ID Application certificate"

AUTH=()
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    AUTH=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${NOTARY_KEY_PATH:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER_ID:-}" ]]; then
    AUTH=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
else
    die "set NOTARY_PROFILE, or NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER_ID"
fi

UPLOAD="$(mktemp -d)/$APP_NAME.zip"
ditto -c -k --sequesterRsrc --keepParent "$TARGET" "$UPLOAD"
log "Submit to Apple notary service (this takes a few minutes)"
xcrun notarytool submit "$UPLOAD" "${AUTH[@]}" --wait --timeout 30m
log "Staple"
xcrun stapler staple "$TARGET"
xcrun stapler validate "$TARGET"
spctl --assess --type execute --verbose "$TARGET"
log "Notarized: $TARGET"
