#!/usr/bin/env bash
# Builds the newest main line and stages it for the "Restart to update" button of Annotate.
#
#   scripts/dev/stage.sh            # build the main line head, if it is new
#   scripts/dev/stage.sh REF        # build a branch or commit instead
#   scripts/dev/stage.sh --force    # build again, also when that commit is staged
#
# It changes nothing in /Applications and does not quit Annotate. The app reads
# ~/Library/Application Support/Annotate/Dev Builds/latest.json and shows the update
# in the menu bar panel and the sidebar. The person's click installs it.
#
# The build is incremental in its own worktree (Dev Builds/src), so agents'
# worktrees are never touched. No tests run here: only merged, gated code is on the main line.
# Signs with ANNOTATE_SIGN_IDENTITY, else with the Developer ID Application identity of the
# keychain. Grants (Screen Recording, Microphone) stay with one team.
set -euo pipefail

BRANCH="${ANNOTATE_DEV_BRANCH:-claude/project-thread-6q9s1f}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEV="$HOME/Library/Application Support/Annotate/Dev Builds"
SRC="$DEV/src"
INSTALLED="${ANNOTATE_INSTALLED_APP:-/Applications/Annotate.app}"
REF="" FORCE=0
for a in "$@"; do
    case "$a" in
        --force) FORCE=1 ;;
        -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) REF="$a" ;;
    esac
done

say() { printf '\033[1;38;2;255;91;69m==>\033[0m %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
[[ "$(uname -s)" == Darwin ]] || die "run this on the Mac"

mkdir -p "$DEV"
# One build at a time. A lock older than 30 minutes is from a run that died.
LOCK="$DEV/.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
    if [[ -n "$(find "$LOCK" -maxdepth 0 -mmin +30 2>/dev/null)" ]]; then rmdir "$LOCK"; mkdir "$LOCK"
    else say "Another build runs. Nothing to do."; exit 0; fi
fi
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

# Another build or test run on this Mac goes first: two at once give its timing tests wrong
# numbers. The LaunchAgent tries again at its next interval. ANNOTATE_DEV_IGNORE_BUSY=1 skips this.
if [[ "${ANNOTATE_DEV_IGNORE_BUSY:-0}" != 1 ]]; then
    busy="$(pgrep -fl 'swift-build|swift-test|xctest' 2>/dev/null | grep -v "$SRC" | head -1 || true)"
    if [[ -n "$busy" ]]; then
        say "$(date '+%H:%M:%S') Another build or test runs (${busy%% *}). Skipped; next try at the next interval."
        exit 0
    fi
fi

T0=$(date +%s)
# 1. The source: a worktree of this repo, at the head of the main line.
if [[ ! -d "$SRC/.git" && ! -f "$SRC/.git" ]]; then
    say "First run: worktree at $SRC (the first build takes a few minutes, later ones seconds)"
    git -C "$REPO" worktree add --detach "$SRC" HEAD >/dev/null
fi
if [[ -z "$REF" ]]; then
    git -C "$SRC" fetch -q origin "$BRANCH"
    TARGET="$(git -C "$SRC" rev-parse FETCH_HEAD)"
else
    git -C "$SRC" fetch -q origin "$REF" 2>/dev/null && TARGET="$(git -C "$SRC" rev-parse FETCH_HEAD)" \
        || TARGET="$(git -C "$SRC" rev-parse "$REF")"
fi
SHORT="${TARGET:0:7}"
LABEL="${REF:-$BRANCH}"

if [[ "$FORCE" == 0 && -f "$DEV/latest.json" ]] && grep -q "\"commit\": \"$SHORT\"" "$DEV/latest.json" \
    && [[ -d "$DEV/staged/Annotate.app" ]]; then
    say "Build of $SHORT is staged already. Nothing to do."; exit 0
fi
INSTALLED_COMMIT="$(/usr/libexec/PlistBuddy -c 'Print :ANNGitCommit' "$INSTALLED/Contents/Info.plist" 2>/dev/null || true)"
if [[ "$FORCE" == 0 && -n "$INSTALLED_COMMIT" && "$TARGET" == "$INSTALLED_COMMIT"* ]]; then
    say "Annotate runs $SHORT already. Nothing to do."; exit 0
fi
git -C "$SRC" checkout -q --detach "$TARGET"

# 2. The signing identity.
if [[ -z "${ANNOTATE_SIGN_IDENTITY:-}" ]]; then
    # The identity of the installed copy keeps the grants: Developer ID first, never Apple Development.
    ANNOTATE_SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -1)"
fi
[[ -n "$ANNOTATE_SIGN_IDENTITY" ]] || die "no Developer ID identity. An ad hoc build would reset Screen Recording and Microphone."
export ANNOTATE_SIGN_IDENTITY

# 3. Build, native release, into a fresh folder. The .build folder of $SRC stays: the build is incremental.
OUT="$DEV/building"
rm -rf "$OUT"
say "Build $SHORT"
nice -n 5 "$SRC/scripts/release/build-app.sh" --release --native --out "$OUT"
APP="$OUT/Annotate.app"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

# The app only swaps a build that meets the designated requirement of the installed copy. Check it here too.
if [[ -d "$INSTALLED" ]]; then
    REQ="$(codesign -d -r- "$INSTALLED" 2>&1 | sed -n 's/^#* *designated => //p')"
    [[ -z "$REQ" ]] || codesign --verify -R "=$REQ" "$APP" \
        || die "the build does not meet the signing requirement of $INSTALLED: the swap would refuse it"
fi

# 4. What changed since the installed build, newest first, at most 30 lines.
CHANGES=()
if [[ -n "$INSTALLED_COMMIT" ]] && git -C "$SRC" cat-file -e "$INSTALLED_COMMIT^{commit}" 2>/dev/null; then
    while IFS= read -r line; do CHANGES+=("$line"); done \
        < <(git -C "$SRC" log --no-merges --format=%s -n 30 "$INSTALLED_COMMIT..$TARGET")
fi

# 5. Stage: move the app in place, then write latest.json last, so the app never sees half a build.
rm -rf "$DEV/staged"
mkdir -p "$DEV/staged"
mv "$APP" "$DEV/staged/Annotate.app"
rm -rf "$OUT"
python3 - "$DEV" "$VERSION" "$BUILD" "$SHORT" "$LABEL" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/stage.sh" "${CHANGES[@]+"${CHANGES[@]}"}" <<'PY'
import json, os, sys, datetime
dev, version, build, commit, branch, stage, *changes = sys.argv[1:]
doc = {"version": version, "build": int(build), "commit": commit, "branch": branch,
       "built_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
       "changes": changes, "app": os.path.join(dev, "staged", "Annotate.app"), "stage": stage}
tmp = os.path.join(dev, "latest.json.tmp")
with open(tmp, "w") as f: json.dump(doc, f, indent=2, sort_keys=True)
os.replace(tmp, os.path.join(dev, "latest.json"))
PY
say "Staged build $BUILD ($SHORT) in $(( $(date +%s) - T0 )) s. Annotate shows \"Update ready\"."
