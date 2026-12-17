#!/usr/bin/env bash
# Zips Annotate.app for download, with a SHA-256 file next to it.
#
#   scripts/release/package.sh [dist/Annotate.app]
#
# Output: dist/Annotate-<version>-<build>.zip and .zip.sha256.
# The script prints the zip path on its last line.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos

TARGET="${1:-$APP}"
PLIST="$TARGET/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
ZIP="$(dirname "$TARGET")/$APP_NAME-$VERSION-$BUILD.zip"

rm -f "$ZIP" "$ZIP.sha256"
# ditto keeps the signature, symlinks and extended attributes intact.
ditto -c -k --sequesterRsrc --keepParent "$TARGET" "$ZIP"
(cd "$(dirname "$ZIP")" && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
log "Zip: $ZIP ($(du -h "$ZIP" | cut -f1))"
echo "$ZIP"
