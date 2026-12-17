#!/bin/bash
# Runs the tests in parallel: one xctest process per test class (or per test, for the
# slow classes), called directly, so no SwiftPM lock serializes them.
#
#   scripts/test.sh fast [--base REF] [--skip-build]   tests of the changed targets (every change)
#   scripts/test.sh fast --filter 'A.B|C' [--skip-build] the tests whose names match a regex, + safety tests
#   scripts/test.sh full [--skip-build]                every test (before a merge to main)
#
#   ANNOTATE_TEST_JOBS=N   parallel processes (default: min(cores, 6)). Use 2 or 3 when
#                          other builds run on an 8 GB Mac.
#   ANNOTATE_TEST_SERIAL_TIMING=1   run the timing tests alone, after the others, instead
#                          of a retry on failure. Slower; for a busy machine.
#
# The timing tests (names that end in Fast, Budget or Ceiling) run in parallel too. If
# one fails under load, it runs once more alone. Every other failure is a failure.
# Works with the bash 3.2 of macOS.
set -uo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-fast}"; shift || true
BASE=""; SKIP_BUILD=0; FILTER=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base) BASE="$2"; shift 2 ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        --filter) FILTER="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
case "$MODE" in fast|full) ;; *) echo "usage: scripts/test.sh fast|full [--base REF] [--skip-build]" >&2; exit 2 ;; esac

if [ "$(uname)" = Darwin ]; then CORES=$(sysctl -n hw.ncpu); else CORES=$(nproc); fi
JOBS="${ANNOTATE_TEST_JOBS:-$(( CORES < 6 ? CORES : 6 ))}"

# Classes whose tests run one per process: each test is slow, so one class would be the long pole.
SPLIT="SessionsWindowTests RecorderTests LocalAgentContextTests AgentOnboardingAppTests OnboardingSnapshotTests SpeechModelTests DictionaryViewTests RemuxerTests InsightsWorkerTests RestartScriptTests"
# Started first: the slowest jobs, so the run ends with short ones.
FIRST="SessionsWindowTests CueTests SpeechModelTests LibraryTests AgentOnboardingAppTests LocalAgentContextTests RecorderTests OnboardingSnapshotTests"
# Always in the fast tier: the tests that prove no test reaches real settings, keychain or clipboard.
SAFETY='/(testTestsNever|testATestHomeNever)'
TIMING='(Fast|Budget|Ceiling)$'

START=$(date +%s)
if [ "$SKIP_BUILD" = 0 ]; then
    swift build --build-tests 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | grep -v "^\[" | tail -20
    [ "${PIPESTATUS[0]}" = 0 ] || { echo "build failed"; exit 1; }
fi
BUILT=$(date +%s)

BIN="$(swift build --show-bin-path)"
if [ "$(uname)" = Darwin ]; then
    BUNDLE="$BIN/AnnotatePackageTests.xctest"
    run_xctest() { xcrun xctest -XCTest "$1" "$BUNDLE"; }
else
    BUNDLE="$BIN/AnnotatePackageTests.xctest"
    run_xctest() { "$BUNDLE" "$1"; }
fi
[ -e "$BUNDLE" ] || { echo "no test bundle at $BUNDLE: build with 'swift build --build-tests'"; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/annotate-tests.XXXXXX")
ALL="$WORK/all.txt"
swift test list --skip-build 2>/dev/null | grep -E '^[A-Za-z]+Tests\.[A-Za-z0-9_]+/test' > "$ALL"
[ -s "$ALL" ] || { echo "no tests listed"; exit 1; }

# The test targets that a change touches.
targets_for_change() {
    local base="$BASE"
    if [ -z "$base" ]; then
        for ref in origin/main origin/master origin/HEAD; do
            git rev-parse -q --verify "$ref" >/dev/null && { base="$ref"; break; }
        done
    fi
    local files
    files=$( { [ -n "$base" ] && git diff --name-only "$(git merge-base HEAD "$base")" HEAD; git diff --name-only HEAD; git ls-files --others --exclude-standard; } | sort -u)
    echo "$files" | while read -r f; do
        case "$f" in
            Package.swift|Package.resolved|scripts/test.sh) echo ALL ;;
            Sources/AnnotateCore/*|Sources/annotate/*) echo AnnotateCoreTests ;;
            Sources/AnnotateApp/*|Resources/*) echo AnnotateAppTests; echo AnnotateOnboardingTests ;;
            Sources/AnnotateSpeech/*) echo AnnotateSpeechTests; echo AnnotateOnboardingTests ;;
            Sources/AnnotateDrive/*) echo AnnotateDriveTests ;;
            Sources/*/*) echo "$f" | sed -E 's|Sources/([^/]+)/.*|\1Tests|' ;;
            Tests/*/*) echo "$f" | sed -E 's|Tests/([^/]+)/.*|\1|' ;;
        esac
    done | sort -u
}

SELECTED="$WORK/selected.txt"
if [ "$MODE" = full ]; then
    cp "$ALL" "$SELECTED"
elif [ -n "$FILTER" ]; then
    { grep -E "$FILTER" "$ALL"; grep -E "$SAFETY" "$ALL"; } | sort -u > "$SELECTED"
    echo "fast tier: tests matching '$FILTER' + safety tests"
else
    TARGETS=$(targets_for_change)
    if echo "$TARGETS" | grep -qx ALL; then
        cp "$ALL" "$SELECTED"
    else
        : > "$SELECTED"
        for t in $TARGETS; do grep -E "^$t\." "$ALL" >> "$SELECTED"; done
        grep -E "$SAFETY" "$ALL" >> "$SELECTED"
        sort -u -o "$SELECTED" "$SELECTED"
    fi
    echo "fast tier: $(echo $TARGETS | tr '\n' ' ')+ safety tests"
fi

# With serial timing tests, a class that holds one runs test by test, so the timing test runs only alone.
if [ "${ANNOTATE_TEST_SERIAL_TIMING:-0}" = 1 ]; then
    SPLIT="$SPLIT $(grep -E "$TIMING" "$SELECTED" | sed -E 's|^[^.]+\.([^/]+)/.*|\1|' | sort -u | tr '\n' ' ')"
fi

# One job per class, or per test for the split classes. Slow ones first.
JOBLIST="$WORK/jobs.txt"
awk -F'[./]' -v splitlist=" $SPLIT " -v first=" $FIRST " '{
    cls = $1 "." $2
    if (index(splitlist, " " $2 " ")) job = $0; else job = cls
    if (seen[job]++) next
    print (index(first, " " $2 " ") ? 0 : 1) "\t" job
}' "$SELECTED" | sort -s -k1,1 | cut -f2 > "$JOBLIST"
SERIAL="$WORK/serial.txt"
: > "$SERIAL"
if [ "${ANNOTATE_TEST_SERIAL_TIMING:-0}" = 1 ]; then
    grep -E "$TIMING" "$SELECTED" > "$SERIAL"
    grep -vxF -f "$SERIAL" "$JOBLIST" > "$JOBLIST.tmp"; mv "$JOBLIST.tmp" "$JOBLIST"
fi
COUNT=$(wc -l < "$SELECTED" | tr -d ' ')
echo "$COUNT tests in $(wc -l < "$JOBLIST" | tr -d ' ') processes, $JOBS at a time"

mkdir -p "$WORK/logs"
run_job() {
    local job="$1" log="$WORK/logs/$(echo "$1" | tr '/' '_').log" t0 t1
    # Each process gets its own test folders: no real settings, sessions or agent configs,
    # and no two processes share a file. No sound plays.
    local home="$WORK/home/$(echo "$1" | tr '/' '_')"
    mkdir -p "$home/support" "$home/sessions" "$home/agent"
    t0=$(date +%s)
    if ANNOTATE_SILENT=1 ANNOTATE_SETTINGS_FILE="$home/settings.json" ANNOTATE_SUPPORT_DIR="$home/support" \
       ANNOTATE_SESSIONS_ROOT="$home/sessions" ANNOTATE_AGENT_HOME="$home/agent" \
       run_xctest "$job" > "$log" 2>&1; then status=pass; else status=fail; fi
    t1=$(date +%s)
    echo "$status $((t1 - t0)) $job" >> "$WORK/results.txt"
}
export -f run_job run_xctest
export WORK BUNDLE
: > "$WORK/results.txt"
[ -s "$JOBLIST" ] && tr '\n' '\0' < "$JOBLIST" | xargs -0 -n1 -P "$JOBS" bash -c 'run_job "$0"'
while read -r t; do [ -n "$t" ] && run_job "$t"; done < "$SERIAL"

RAN=$(wc -l < "$WORK/results.txt" | tr -d ' ')
WANTED=$(( $(wc -l < "$JOBLIST") + $(wc -l < "$SERIAL") ))
[ "$RAN" = "$WANTED" ] || { echo "only $RAN of $WANTED test processes reported"; exit 1; }

# Failed tests, by name, from the logs.
FAILED="$WORK/failed.txt"
: > "$FAILED"
grep -E '^fail ' "$WORK/results.txt" | while read -r _ _ job; do
    log="$WORK/logs/$(echo "$job" | tr '/' '_').log"
    # macOS: -[Target.Class testName] ; Linux: Target.Class.testName or Class.testName
    names=$(grep -E "Test Case .* failed" "$log" | sed -E "s/.*Test Case '-?\[?([A-Za-z0-9_.]+)[ .]([A-Za-z0-9_]+)\]?' failed.*/\1\/\2/" | sort -u)
    if [ -z "$names" ]; then echo "$job" >> "$FAILED"; continue; fi
    for n in $names; do
        case "$n" in *.*/*) echo "$n" ;; *) echo "${job%%.*}.$n" ;; esac
    done >> "$FAILED"
done

# A timing test that failed under load runs once more, alone.
REAL_FAIL="$WORK/real-failures.txt"
: > "$REAL_FAIL"
while read -r t; do
    [ -z "$t" ] && continue
    if echo "$t" | grep -qE "$TIMING" && run_job "$t" && tail -1 "$WORK/results.txt" | grep -q '^pass '; then
        echo "timing test passed alone: $t"
    else
        echo "$t" >> "$REAL_FAIL"
    fi
done < "$FAILED"

END=$(date +%s)
echo
echo "Slowest processes (s):"
sort -k2 -n -r "$WORK/results.txt" | head -5 | awk '{print "  " $2 "  " $3}'
echo "build $((BUILT - START)) s, tests $((END - BUILT)) s, logs in $WORK"
if [ -s "$REAL_FAIL" ]; then
    echo "FAILED:"
    sed 's/^/  /' "$REAL_FAIL"
    for job in $(grep -E '^fail ' "$WORK/results.txt" | awk '{print $3}'); do
        log="$WORK/logs/$(echo "$job" | tr '/' '_').log"
        grep -E "error|failed" "$log" | head -5 | sed 's/^/    /'
    done
    exit 1
fi
echo "PASS: $COUNT tests"
