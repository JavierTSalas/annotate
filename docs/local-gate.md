# The local gate

The local gate builds and tests a change on the Mac. It replaces GitHub CI as the merge check.
Goal: less than 1 minute for a normal change.

```sh
scripts/gate.sh                                  # this checkout, changed tests only
scripts/gate.sh <branch-or-sha>                  # a pull request, in warm slot 1
scripts/gate.sh <branch> --base <base-branch>    # the pull request merged with its base (local only)
scripts/gate.sh <branch> --slot 2                # a second check at the same time
scripts/gate.sh --all                            # every test (before a merge to the main line)
scripts/gate.sh <branch> --app                   # also make dist/Annotate.app from the same build
scripts/gate.sh <branch> --print-filter          # show the chosen tests, build nothing
```

## Where the time went

Measured on 17 December 2026, on the 8 GB Mac.

| Check | Before | With the gate |
| --- | --- | --- |
| Build of a pull request | cold build in a new worktree: 78 s and 1.4 GB | warm slot: 16 to 17 s |
| GitHub macOS runner queue | 0 to 7 min | none (CI runs only by hand) |
| Tests of one change (0ae398a to 6e7c680) | 566 tests, 147 s | 83 tests, 3 jobs: 48 s |
| Whole check of that change | 166 s | 65 s |
| Every test (`--all`, 4 jobs) | 715 tests one after another: 177 s | 711 tests: 59 s; with build 75 s |

Each pull request check made a new worktree (for example `annotate-wt/pr54`, 1.8 GB of `.build`).
A new worktree has an empty `.build`, so FluidAudio and every target compile again.

## How it works

1. **Warm slots.** A slot is a worktree that stays on disk: `../annotate-slots/slot-N`.
   The next check is a `git checkout` in the same slot. Only the changed files compile.
   The first use of a slot is a full build. After that, use the slot again.
2. **One build.** `swift build --build-tests`, then `swift test --skip-build`.
3. **Changed tests only.** The gate compares the new head with the last head of the slot
   (or, in this checkout, with the base branch). It then picks:
   - a changed test file: that test class;
   - a changed source file: the test classes that name the file or a type it declares;
   - else the test classes named after its folder, else the tests of its target;
   - `Package.swift` or `Package.resolved`: every test.
4. **Parallel when possible.** With `scripts/test.sh` (PR 63) the chosen classes run in 3 parallel processes (`ANNOTATE_TEST_JOBS`). `ANNOTATE_GATE_SERIAL=1` runs plain `swift test`.
   **Each test runs once.** No repeat runs. Run again only the tests that failed.
5. **Safe.** `ANNOTATE_SILENT=1`: no sounds. Settings, support files, sessions and the agent home
   go to a new temporary folder (the gate prints it), unless you set
   `ANNOTATE_SETTINGS_FILE`, `ANNOTATE_SUPPORT_DIR`, `ANNOTATE_SESSIONS_ROOT` or `ANNOTATE_AGENT_HOME`.
   The gate does not set `ANNOTATE_SNAPSHOT_DIR`.

## Rules for the Mac

- Use at most 3 slots at once. The Mac has 8 GB.
- Keep a slot for each kind of work. Do not make a new worktree for each pull request.
- Do not delete `.build` and do not run `swift package clean`. Both make the next build cold.
- `--all` is required before a merge to the main line and before an install. The test choice
  goes by name. It can miss a test that uses a changed type only through another type.
  Use the changed tests for each fix.
- The gate never pushes. With `--base`, the merge stays in the slot.
- A branch name is always fetched from origin. A stale local branch is never tested.
- A failed or stopped run does not move the slot's pass mark. The next run tests the same changes again.
- `--app` makes the signed app from the debug build. It does not install it.
