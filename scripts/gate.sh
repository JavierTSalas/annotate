#!/usr/bin/env bash
# The local gate: build and test a change on this Mac in about a minute.
#
#   scripts/gate.sh                      # this checkout as it is, changed tests only
#   scripts/gate.sh <ref> [--base <ref>] # a branch or commit, in a warm slot
#
# Options:
#   --base <ref>     Merge this branch into <ref> locally first (no push). Also the
#                    branch to compare with when the slot has no earlier run.
#   --slot <n>       Warm slot to use (default 1). Use at most 3 at once on an 8 GB Mac.
#   --filter <expr>  Run these tests (swift test --filter) instead of the chosen ones.
#   --all            Run every test.
#   --no-tests       Build only.
#   --app            After the tests, assemble and sign dist/Annotate.app from the
#                    same debug build (no install).
#   --print-filter   Print the chosen tests and stop. Builds nothing.
#
# Tests run through scripts/test.sh (parallel, ANNOTATE_TEST_JOBS, default 3) when it
# exists. ANNOTATE_GATE_SERIAL=1 uses plain `swift test` instead.
#
# Why it is fast:
#   - A slot is a checkout that stays on disk with its .build folder. The next
#     ref is a `git checkout` in the same folder, so only the changed files
#     compile. A new worktree for each pull request has an empty .build and
#     compiles everything again (FluidAudio included): minutes, not seconds.
#   - One `swift build --build-tests`, then `swift test --skip-build`.
#   - Only the tests that the change touches run, each once.
#
# It never pushes, never deletes a folder, never runs `swift package clean`,
# plays no sounds (ANNOTATE_SILENT=1), and gives the tests temporary folders for
# settings, support files, sessions and the agent home (ANNOTATE_SETTINGS_FILE,
# ANNOTATE_SUPPORT_DIR, ANNOTATE_SESSIONS_ROOT, ANNOTATE_AGENT_HOME) unless set.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ref="" base="" slot=1 filter="" all=0 tests=1 app=0 print_only=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) base="$2"; shift ;;
    --slot) slot="$2"; shift ;;
    --filter) filter="$2"; shift ;;
    --all) all=1 ;;
    --no-tests) tests=0 ;;
    --app) app=1 ;;
    --print-filter) print_only=1 ;;
    -h|--help) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "error: unknown option $1" >&2; exit 2 ;;
    *) [[ -z "$ref" ]] || { echo "error: one ref only" >&2; exit 2; }; ref="$1" ;;
  esac
  shift
done

now() { date +%s; }
t0=$(now)
declare -a timings=()
phase() { timings+=("$(printf '%-10s %4ss' "$1" "$(( $(now) - $2 ))")"); }
log() { printf '\033[1m==> %s\033[0m\n' "$*"; }

# ---- 1. Pick the folder: this checkout, or a warm slot ----------------------
t=$(now)
prev=""

# A commit id is used as it is. A name is fetched from origin first, so a stale
# local branch is never tested by mistake. Only a name that origin lacks is local.
resolve() {
  if [[ "$1" =~ ^[0-9a-f]{7,40}$ ]] && git rev-parse -q --verify "$1^{commit}" >/dev/null; then
    git rev-parse "$1^{commit}"
  elif git fetch -q origin "$1" 2>/dev/null; then
    git rev-parse "FETCH_HEAD^{commit}"
  elif git rev-parse -q --verify "$1^{commit}" >/dev/null; then
    echo "warning: origin has no $1; using the local one" >&2
    git rev-parse "$1^{commit}"
  else
    return 1
  fi
}

if [[ -z "$ref" ]]; then
  dir="$repo"
  cd "$dir"
  # Compare with the base branch, or with origin/HEAD.
  if [[ -n "$base" ]]; then cmp="$(resolve "$base")"
  else cmp="$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || echo HEAD)"; fi
  prev="$(git merge-base HEAD "$cmp" 2>/dev/null || git rev-parse HEAD)"
else
  slots="${ANNOTATE_SLOTS:-$(dirname "$repo")/annotate-slots}"
  dir="$slots/slot-$slot"
  if [[ ! -d "$dir" ]]; then
    log "Make warm slot $dir (first use: a full build)"
    mkdir -p "$slots"
    git -C "$repo" worktree add --detach "$dir" HEAD >/dev/null
  fi
  cd "$dir"
  # The last commit that passed in this slot. A failed or stopped run does not move it,
  # so the next run tests the same changes again.
  passfile="$(git rev-parse --git-dir)/gate-last-pass"
  sha="$(resolve "$ref")" || { echo "error: cannot find $ref" >&2; exit 1; }
  basesha=""
  if [[ -n "$base" ]]; then basesha="$(resolve "$base")" || { echo "error: cannot find $base" >&2; exit 1; }; fi
  # --force: a slot holds no work of its own; a merge left from the last run goes.
  git checkout -q --detach --force "$sha"
  if [[ -n "$basesha" ]]; then
    git -c user.name=gate -c user.email=gate@localhost merge -q --no-edit "$basesha" \
      || { git merge --abort; echo "error: $base does not merge into $sha" >&2; exit 1; }
    # The tests follow what the pull request changes, not what the slot held before.
    prev="$basesha"
  elif [[ -s "$passfile" ]] && git cat-file -e "$(cat "$passfile")^{commit}" 2>/dev/null; then
    prev="$(cat "$passfile")"
  else
    prev=""   # No earlier pass: every test.
  fi
  log "Slot $slot at $(git rev-parse --short HEAD)$([[ -n "$base" ]] && echo " (${sha:0:7} + $base)")"
fi
phase checkout "$t"

# ---- 2. Choose the tests ----------------------------------------------------
[[ -n "$prev" ]] || all=1
changed="$( { git diff --name-only "${prev:-HEAD}" HEAD; git diff --name-only HEAD; git ls-files --others --exclude-standard; } 2>/dev/null | sort -u)"

common='Action|Coordinator|Config|Entry|Error|Event|Filter|Group|Header|Helper|Option|Options|Result|Section|Settings|Status|Target|Button|Content|Context|Detail|Layout|Metrics|Preview|Record|Session|Sessions|Source|Storage|Summary|Window'
# The XCTestCase classes in a test file, as Target.Class.
classes_of() {
  local t="${1#Tests/}"; t="${t%%/*}"
  grep -oE 'class [A-Za-z0-9_]+[[:space:]]*:[[:space:]]*XCTestCase' "$1" 2>/dev/null \
    | awk -v t="$t" '{print t "." $2}' | tr -d ':'
}
choose_tests() {
  local f stem target out=() hits
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    case "$f" in
      Package.swift|Package.resolved) echo "__ALL__"; return ;;
      Tests/*/*.swift)
        target="${f#Tests/}"; target="${target%%/*}"
        stem="$(basename "$f" .swift)"
        local own; own="$(classes_of "$f")"
        if [[ -n "$own" ]]; then while IFS= read -r c; do out+=("$c"); done <<< "$own"
        else
          # A support file: the test classes of its target that use its types, else the target.
          local sn sh
          sn="$( { echo "$stem"; grep -hoE '^[[:space:]]*(final |private |fileprivate |@MainActor )*(class|struct|enum|actor|protocol|func) [A-Za-z][A-Za-z0-9_]*' "$f" 2>/dev/null \
                  | awk '{print $NF}'; } | awk 'length($0) >= 6' | sort -u | paste -sd'|' -)"
          sh="$(grep -lwE -- "$sn" "Tests/$target"/*Tests.swift 2>/dev/null || true)"
          if [[ -n "$sh" ]]; then
            while IFS= read -r h; do while IFS= read -r c; do [[ -n "$c" ]] && out+=("$c"); done < <(classes_of "$h"); done <<< "$sh"
          else out+=("$target"); fi
        fi ;;
      Sources/*/*.swift|Sources/*/*/*.swift|Sources/*/*/*/*.swift)
        target="${f#Sources/}"; target="${target%%/*}"
        stem="$(basename "$f" .swift)"
        # Test classes that name this file or a type it declares. Extensions and
        # short, common names (View, Row, Entry...) would match unrelated tests.
        local names
        names="$( { echo "$stem"; grep -hoE '^[[:space:]]*(public |internal |private |fileprivate |final |@MainActor )*(class|struct|enum|actor|protocol) [A-Z][A-Za-z0-9_]*' "$f" 2>/dev/null \
                    | awk '{print $NF}'; } | awk 'length($0) >= 6' \
                    | grep -vxE "$common" | sort -u | paste -sd'|' -)"
        hits=""
        [[ -n "$names" ]] && hits="$(grep -rlwE -- "$names" Tests --include='*Tests.swift' 2>/dev/null || true)"
        # Else test classes named after the folder in the same target's tests (Sessions -> Sessions*Tests, Agents -> Agent*Tests).
        if [[ -z "$hits" ]]; then
          local folder; folder="$(basename "$(dirname "$f")")"; folder="${folder%s}"
          local tdirs="Tests/${target}Tests"
          [[ "$target" == AnnotateApp ]] && tdirs="Tests/AnnotateAppTests Tests/AnnotateOnboardingTests"
          if [[ "$folder" != "${target%s}" ]]; then
            hits="$(for d in $tdirs; do ls "$d/$folder"*Tests.swift 2>/dev/null; done || true)"
          fi
        fi
        if [[ -n "$hits" ]]; then
          while IFS= read -r h; do
            while IFS= read -r c; do [[ -n "$c" ]] && out+=("$c"); done < <(classes_of "$h")
          done <<< "$hits"
        else
          case "$target" in
            AnnotateApp) out+=("AnnotateAppTests" "AnnotateOnboardingTests") ;;
            annotate) out+=("AnnotateCoreTests") ;;
            *) out+=("${target}Tests") ;;
          esac
        fi ;;
    esac
  done <<< "$changed"
  ((${#out[@]})) && printf '%s\n' "${out[@]}" | sort -u | paste -sd'|' - || true
}

if [[ -n "$filter" ]]; then sel="$filter"
elif ((all)); then sel="__ALL__"
else sel="$(choose_tests)"
fi
# On Linux only the portable targets exist.
if [[ "${GATE_PLATFORM:-$(uname -s)}" != Darwin && -n "$sel" && "$sel" != __ALL__ ]]; then
  sel="$(tr '|' '\n' <<< "$sel" | grep -E '^AnnotateCoreTests' | paste -sd'|' - || true)"
fi

if ((print_only)); then
  echo "changed files: $(wc -l <<< "$changed" | tr -d ' ')"
  echo "tests: ${sel:-none}"
  exit 0
fi

# ---- 3. Build once ----------------------------------------------------------
t=$(now)
log "Build (incremental)"
swift build --build-tests 2>&1 | grep -vE '^\[[0-9]+/[0-9]+\] (Compiling|Write|Emitting|Linking|Applying)' || { echo "error: build failed" >&2; exit 1; }
phase build "$t"

# ---- 4. Test ----------------------------------------------------------------
status=0
if ((tests)); then
  t=$(now)
  export ANNOTATE_SILENT=1
  # Test folders: a test that forgets its own folder never reaches the real ones.
  # Set them yourself to keep them; else each run gets a fresh temporary folder.
  sandbox="$(mktemp -d "${TMPDIR:-/tmp}/annotate-gate.XXXXXX")"
  : "${ANNOTATE_SETTINGS_FILE:=$sandbox/settings.json}"
  : "${ANNOTATE_SUPPORT_DIR:=$sandbox/support}"
  : "${ANNOTATE_SESSIONS_ROOT:=$sandbox/sessions}"
  : "${ANNOTATE_AGENT_HOME:=$sandbox/agent-home}"
  export ANNOTATE_SETTINGS_FILE ANNOTATE_SUPPORT_DIR ANNOTATE_SESSIONS_ROOT ANNOTATE_AGENT_HOME
  mkdir -p "$ANNOTATE_SUPPORT_DIR" "$ANNOTATE_SESSIONS_ROOT" "$ANNOTATE_AGENT_HOME"
  log "Test folders: settings $ANNOTATE_SETTINGS_FILE, support $ANNOTATE_SUPPORT_DIR, sessions $ANNOTATE_SESSIONS_ROOT, agent home $ANNOTATE_AGENT_HOME"
  # scripts/test.sh (when present) runs test classes in parallel processes.
  # 3 jobs by default: the person's Mac has 8 GB and may run other builds.
  runner=""
  [[ -x scripts/test.sh && -z "${ANNOTATE_GATE_SERIAL:-}" ]] && runner=scripts/test.sh
  export ANNOTATE_TEST_JOBS="${ANNOTATE_TEST_JOBS:-3}"
  testlog="$sandbox/test.log"; : > "$testlog"
  if [[ "$sel" == __ALL__ ]]; then
    log "Test: all"
    if [[ -n "$runner" ]]; then "$runner" full --skip-build 2>&1 | tee "$testlog" || status=1; else swift test --skip-build || status=1; fi
  elif [[ -z "$sel" ]]; then
    log "Test: none (no source or test change)"
  else
    log "Test: $sel"
    if [[ -n "$runner" ]]; then "$runner" fast --skip-build --filter "$sel" 2>&1 | tee "$testlog" || status=1
    else swift test --skip-build --filter "$sel" || status=1; fi
  fi
  phase tests "$t"
fi

# ---- 5. App from the same build ---------------------------------------------
if ((app)) && ((status == 0)); then
  t=$(now)
  log "Assemble dist/Annotate.app (debug, native, same build)"
  scripts/release/build-app.sh --debug --native
  phase app "$t"
fi

# A pass moves the slot's mark. --no-tests and --filter do not: they test less.
if [[ -n "${passfile:-}" && $status == 0 && $tests == 1 && -z "$filter" ]]; then
  git rev-parse HEAD > "$passfile"
fi
if ((tests)) && [[ -z "$sel" ]]; then
  log "NO TESTS RAN: no source or test file changed since $(git rev-parse --short "${prev:-HEAD}")."
fi

# ---- Summary ----------------------------------------------------------------
echo
log "Gate $([[ $status == 0 ]] && echo PASS || echo FAIL) in $(( $(now) - t0 ))s at $(git rev-parse --short HEAD) ($dir)"
printf '    %s\n' "${timings[@]}"
# Timing tests that failed under load and passed only alone stay in view.
if [[ -n "${testlog:-}" && -s "$testlog" ]] && grep -q "timing test passed alone" "$testlog"; then
  log "Slow under load (failed in parallel, passed alone):"
  grep "timing test passed alone" "$testlog" | sed 's/^timing test passed alone: /    /'
fi
exit $status
