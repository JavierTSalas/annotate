#!/usr/bin/env bash
# Resets the macOS privacy grants of Annotate, to test onboarding again.
#
#   scripts/release/reset-permissions.sh            # app.annotate.Annotate
#   scripts/release/reset-permissions.sh --all-data # also removes settings and support files
#
# Session folders are never removed.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos

for service in ScreenCapture Microphone SpeechRecognition AudioCapture AppleEvents; do
    tccutil reset "$service" "$BUNDLE_ID" >/dev/null 2>&1 \
        && log "Reset $service" || log "Skip $service (no grant)"
done

if [[ "${1:-}" == "--all-data" ]]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    defaults delete "$BUNDLE_ID" 2>/dev/null && log "Removed defaults" || true
    rm -rf "$HOME/Library/Application Support/Annotate/control.sock"
    log "Kept ~/Library/Application Support/Annotate (sessions, sync queue). Remove it by hand if needed."
fi
