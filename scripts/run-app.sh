#!/usr/bin/env bash
# Build Annotate.app with bundle.sh and open it.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$root/scripts/bundle.sh"
# Quit a running copy, so that the new build takes the control socket.
osascript -e 'tell application id "com.annotate.app" to quit' >/dev/null 2>&1 || true
sleep 0.5
open "$root/dist/Annotate.app"
echo "Opened Annotate. Run 'annotate status' to check it."
