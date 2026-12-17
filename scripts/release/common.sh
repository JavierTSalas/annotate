# Shared values for the release scripts. Source this file; do not run it.
# shellcheck shell=bash

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PACKAGING="$ROOT/Packaging"
DIST="${ANNOTATE_DIST:-$ROOT/dist}"
APP_NAME="Annotate"
BUNDLE_ID="${ANNOTATE_BUNDLE_ID:-app.annotate.Annotate}"
CLI_ID="${BUNDLE_ID}.cli"
APP="$DIST/$APP_NAME.app"

# The marketing version comes from AnnotateCore, so the app, the CLI and
# session.json all report the same value.
annotate_version() {
    sed -n 's/.*static let current = "\(.*\)".*/\1/p' \
        "$ROOT/Sources/AnnotateCore/Session/Manifest.swift" | head -n 1
}

# The build number grows with each commit on the branch.
annotate_build_number() {
    if [[ -n "${ANNOTATE_BUILD_NUMBER:-}" ]]; then
        echo "$ANNOTATE_BUILD_NUMBER"
    elif git -C "$ROOT" rev-parse HEAD >/dev/null 2>&1; then
        git -C "$ROOT" rev-list --count HEAD
    else
        echo 1
    fi
}

annotate_git_commit() {
    git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo unknown
}

log() { printf '\033[1;38;2;255;91;69m==>\033[0m %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

require_macos() {
    [[ "$(uname -s)" == "Darwin" ]] || die "this step needs macOS (found $(uname -s))"
}
