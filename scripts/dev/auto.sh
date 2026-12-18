#!/usr/bin/env bash
# Stage each new main line build by itself, every 2 minutes, with a LaunchAgent.
#
#   scripts/dev/auto.sh on       # start; it runs at login too
#   scripts/dev/auto.sh off      # stop and remove the LaunchAgent
#   scripts/dev/auto.sh status   # on or off, and the last lines of its log
#
# A check with nothing new is one `git fetch`. A new commit is built (about a minute,
# incremental) and shows as "Update ready" in Annotate. Nothing installs without a click.
set -euo pipefail
LABEL="app.annotate.devbuilds"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
STAGE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/stage.sh"
LOG="$HOME/Library/Application Support/Annotate/Dev Builds/stage.log"

case "${1:-status}" in
on)
    mkdir -p "$(dirname "$PLIST")" "$(dirname "$LOG")"
    cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key><array><string>/bin/bash</string><string>$STAGE</string></array>
    <key>StartInterval</key><integer>120</integer>
    <key>RunAtLoad</key><true/>
    <key>ProcessType</key><string>Background</string>
    <key>LowPriorityIO</key><true/>
    <key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
    <key>StandardOutPath</key><string>$LOG</string>
    <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PL
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    echo "On. New main line builds show in Annotate within about 3 minutes of a merge."
    ;;
off)
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "Off."
    ;;
status)
    if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then echo "On"; else echo "Off"; fi
    [[ -f "$LOG" ]] && tail -n 5 "$LOG" || true
    ;;
*) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
