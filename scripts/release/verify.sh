#!/usr/bin/env bash
# Checks a built Annotate.app: plist keys, signature, architectures, launch.
#
#   scripts/release/verify.sh [dist/Annotate.app]
#
# Exits non-zero on the first failure. CI runs it on every build.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos

TARGET="${1:-$APP}"
PLIST="$TARGET/Contents/Info.plist"
fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok   %s\n' "$*"; }

[[ -d "$TARGET" ]] || fail "no app at $TARGET"
plutil -lint "$PLIST" >/dev/null || fail "Info.plist does not parse"
pass "Info.plist parses"

key() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null; }
[[ "$(key CFBundleIdentifier)" == "$BUNDLE_ID" ]] || fail "CFBundleIdentifier is $(key CFBundleIdentifier)"
[[ "$(key CFBundleExecutable)" == "$APP_NAME" ]] || fail "CFBundleExecutable"
[[ "$(key LSUIElement)" == "false" ]] || fail "LSUIElement must be false (Annotate keeps a Dock icon)"
[[ "$(key LSMinimumSystemVersion)" == "26.0" ]] || fail "LSMinimumSystemVersion"
for k in NSMicrophoneUsageDescription NSScreenCaptureUsageDescription \
         NSSpeechRecognitionUsageDescription NSAudioCaptureUsageDescription \
         NSAppleEventsUsageDescription; do
    [[ -n "$(key "$k")" ]] || fail "missing $k"
done
grep -q '@[A-Z_]*@' "$PLIST" && fail "unreplaced @TOKEN@ in Info.plist"
pass "Info.plist keys: $(key CFBundleShortVersionString) ($(key CFBundleVersion)), $(key CFBundleIdentifier)"

for exe in "$TARGET/Contents/MacOS/$APP_NAME" "$TARGET/Contents/Helpers/annotate"; do
    [[ -x "$exe" ]] || fail "missing $exe"
    pass "$(basename "$exe"): $(lipo -archs "$exe")"
done
[[ -f "$TARGET/Contents/Resources/AppIcon.icns" ]] && pass "icon present" || echo "warn no AppIcon.icns"

codesign --verify --strict --deep "$TARGET" || fail "signature does not verify"
# Capture first: `cmd | grep -q` fails under pipefail on SIGPIPE.
ENTS="$(codesign -d --entitlements - --xml "$TARGET" 2>/dev/null || true)"
INFO="$(codesign -d --verbose=2 "$TARGET" 2>&1)"
grep -q audio-input <<<"$ENTS" \
    || fail "entitlements missing audio-input"
grep -q automation.apple-events <<<"$ENTS" \
    || fail "entitlements missing automation.apple-events"
grep -q 'flags=.*runtime' <<<"$INFO" \
    || fail "hardened runtime is off"
AUTHORITY="$(sed -n 's/^Authority=//p' <<<"$INFO" | sed -n 1p)"
pass "signature: ${AUTHORITY:-ad hoc}"
spctl --assess --type execute "$TARGET" 2>/dev/null \
    && pass "Gatekeeper accepts" \
    || echo "info Gatekeeper rejects (expected without notarization)"

"$TARGET/Contents/Helpers/annotate" --help >/dev/null || fail "CLI does not run"
pass "CLI runs"

# What belongs to the person: settings, Drive state, sessions, and the clipboard.
person() {
    for d in "$HOME/Library/Application Support/Annotate" "$HOME/Movies/Annotate"; do
        [[ -d "$d" ]] && find "$d" -type f -exec stat -f "%m %z %N" {} + 2>/dev/null
    done | sort | shasum
    osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSPasteboard.generalPasteboard.changeCount' 2>/dev/null || true
}

# Launch smoke test: the app must stay up for 3 s, or exit 0.
# It gets settings, sessions and a support folder of its own, never those of the person.
SMOKE="$(mktemp -d)"
trap 'rm -rf "$SMOKE"' EXIT
mkdir -p "$SMOKE/sessions"
printf '{"onboarding_completed": true, "sessions_root": "%s"}\n' "$SMOKE/sessions" > "$SMOKE/settings.json"
BEFORE="$(person)"
# No window at the start: this test shows nothing on the screen of the person.
ANNOTATE_NO_START_WINDOW=1 \
ANNOTATE_SETTINGS_FILE="$SMOKE/settings.json" ANNOTATE_SUPPORT_DIR="$SMOKE" ANNOTATE_TOKEN_FILE="$SMOKE/tokens.json" \
    "$TARGET/Contents/MacOS/$APP_NAME" >/tmp/annotate-launch.log 2>&1 &
PID=$!
sleep 3
if kill -0 "$PID" 2>/dev/null; then
    kill "$PID"; wait "$PID" 2>/dev/null || true
    pass "app launches and stays up"
else
    wait "$PID" && pass "app launches and exits 0" \
        || { cat /tmp/annotate-launch.log >&2; fail "app crashed on launch"; }
fi
[[ "$(person)" == "$BEFORE" ]] && pass "settings, sessions and clipboard are as before" \
    || echo "info settings, sessions or the clipboard changed during the launch test (Annotate or you may have done it)"
