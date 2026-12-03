# Hook-test runner hotspot decision

Issue #2526. KEEP `.github/scripts/run-hook-tests.sh` as one script. Comments and `--help` text that the code disproves were corrected in place, and one stale statement in `CONTRIBUTING.md` was corrected with them. In the script only comment lines changed: no code moved, and the runner's behaviour, exit codes, shard assignment and output format are unchanged.

This is the first record for this file. Two neighbouring records cover files the runner reads: `hook-test-weights-hotspot-decision.md` (Issue #2495) keeps the weights table, and `hook-test-serial-group.md` records why each serial-group entry stays serial. The weights record noted the stale round-robin comment above `SHARD_I=1` as "a separate fix"; it is corrected here.

The runner discovers and runs every bash test suite in CI. Behaviour stability matters more than layout: a change to it changes what every PR's `hook-tests` check runs.

## What touched the file

The file predates the window: PR #706 created it on 2026-07-22. Since 2026-11-05, `git log origin/main` on the path shows six commits, and the detector counts all six. No commit was skipped: none created the file, none touched more than the 20-file `--sweep-threshold`, and every squash subject ends in its `(#N)` PR marker. Three subjects carry an issue number before the PR marker (`(#2227)` on #2226, `(#2207)` on #2238 and #2249); the last marker is the PR.

Each row was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Lines / words after" is `git show <SHA>:.github/scripts/run-hook-tests.sh | wc -l -w`. Before #2066 the file was 190 lines and 1,160 words.

| PR | Merged | Files in PR | Sections touched | Change | Lines (+/-) | Lines / words after |
|---|---|---|---|---|---|---|
| #2066 | 2026-11-08 | 8 | Header | Record that `bash -n` does not cover runtime command-substitution parsing (Issue #1677) | +4/-0 | 194 / 1,208 |
| #2154 | 2026-11-11 | 7 | Header; arguments (`--only-file`); selection read (new); discovery (`is_selected`); summary and `--json` (`selection`, `discovered`, `skipped`) | Run only the suites a PR can affect (Issue #2153) | +77/-5 | 266 / 1,732 |
| #2200 | 2026-11-11 | 2 | Header; serial group (new); arguments (`--jobs`); concurrency and timeout (new); work directory, cleanup and signal traps (new); discovery (slots); suite execution (new); result reporting | Run the suites in parallel inside each job (Issue #2176) | +275/-26 | 515 / 3,085 |
| #2226 | 2026-11-11 | 2 | Suite execution (per-suite time, phase clocks); timing table (new) | Print per-suite timings and concurrency (Issue #2227) | +47/-1 | 561 / 3,416 |
| #2238 | 2026-11-11 | 5 | Header (`--shard`, `--list`); serial group (pointer to `hook-test-serial-group.md`); arguments; shard argument (new); discovery (pool and serial lists); round-robin split (new); `--list` (new) | Split the macOS full run across two shards (Issue #2207) | +98/-1 | 658 / 4,142 |
| #2249 | 2026-11-11 | 5 | Header (`--timing-file`, weights); arguments (`--timing-file`, empty-path check); selection read (timing-file path); weighted split (replaced round-robin); timing-file export (new) | Balance shards by weight, export timings, split the Linux full run (Issue #2207) | +107/-17 | 748 / 4,966 |

The figures below are from `origin/main` at `ecdc3597`, before this change, measured with `sed -n <range>p | wc -l -w`. The remaining 14 lines are `set -uo pipefail`, `shopt -s nullglob` and the 12 blank lines between sections.

| Section | Lines | Lines / words | Counted PRs that touched it |
|---|---|---|---|
| Header (the `--help` text) | 1-85 | 85 / 807 | #2066, #2154, #2200, #2238, #2249 |
| Serial group (`SERIAL_GROUP` and its reasons) | 89-159 | 71 / 411 | #2200 (created), #2238 |
| Argument parsing | 161-207 | 47 / 250 | #2154, #2200, #2238, #2249 |
| Concurrency and per-suite timeout | 209-224 | 16 / 145 | #2200 (created) |
| Shard argument | 226-245 | 20 / 136 | #2238 (created) |
| Selection read and timing-file path | 247-290 | 44 / 300 | #2154 (created), #2249 |
| Repo root, log, work directory, cleanup, signal traps | 292-343 | 52 / 332 | #2200 |
| Discovery | 345-370 | 26 / 59 | #2154, #2200, #2238 |
| Weighted shard split | 371-453 | 83 / 823 | #2238 (created), #2249 |
| Slot assignment | 454-464 | 11 / 30 | #2200, #2238 |
| `--list` | 466-483 | 18 / 139 | #2238 (created) |
| Suite execution (`run_suite`, kill helpers, `run_pool`) | 485-599 | 115 / 562 | #2200 (created), #2226 |
| Result reporting | 601-653 | 53 / 217 | #2200 |
| Timing table and `--timing-file` export | 655-699 | 45 / 369 | #2226 (created), #2249 |
| Summary, empty-discovery exit, `--json` | 701-748 | 48 / 380 | #2154 |

The six PRs come from three concerns, and five of them merged on one day:

- **A comment** (#2066): four header lines recording a decision about `bash -n`. No code.
- **Selecting fewer suites** (#2154): one feature, the `--only-file` contract with `select-hook-tests.sh`.
- **Making the full run fast** (#2200, #2226, #2238, #2249): one effort under Issue #2176 and Issue #2207. #2200 built the parallel pool and the serial group; #2226 measured it; #2238 split the run into shards; #2249 replaced the round-robin split with the weighted one that #2226's timings made possible. Each PR built on the one before it.

The header took five of the six PRs, because each PR documented its own flag there. Every other section was touched by at most four, and most by one or two. Every counted PR except #2066 changed what the runner does; none was a mechanical edit that a file boundary would have kept away from the others.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. #2154, #2200, #2226, #2238 and #2249 all merged on 2026-11-11, so a conflict was possible. None was recorded, but that does not prove none happened.

## Why KEEP

- **The sections are one ordered run.** Arguments feed the selection, the selection feeds discovery, discovery feeds the shard split, the split fills the slots, and the slots drive execution, reporting, timing and the exit gate. The cleanup trap needs the work directory and the kill helpers that execution uses; the signal hold in `start_suite` exists so that trap sees every live suite. Splitting these into separate scripts would turn shared shell state (`SUITE_PATH`, the slot arrays, `WORK`, `LAUNCHING`) into a calling convention spread across files.
- **The churn has stopped.** All six counted PRs merged between 2026-11-08 and 2026-11-11. Nothing has touched the file since #2249, three weeks before this record.
- **The data already lives elsewhere.** The weights are in `.github/hook-test-weights.tsv`, the serial-group reasons in `hook-test-serial-group.md`, and the selection logic in `select-hook-tests.sh`. What is left here is the runner itself.
- **An extraction has real costs.** `run-hook-tests-parallel.test.sh`, `run-tests-json.test.sh` and `select-hook-tests.test.sh` copy only this script into a scratch repo; `checkpoint-handoff-slow-bound.test.sh` scans it, whole, for any bound under 420 seconds; `help-output.test.sh` checks its `--help` extraction. A helper split out of the file would need each of those updated, and unless it sat under a `lib/` directory, `select-hook-tests.sh` would need to treat it as a shared runner so that changing it still selects every suite.

Rejected alternatives:

- **Split into scripts by phase** (selection, sharding, execution, reporting). Each would need the selection, the slot list and the work directory passed in, and the cleanup trap would have to reach into processes another script started. #2200 and #2238 each touched five or more sections and would have edited several files.
- **Extract `weighted_slice` into a library or a standalone awk file.** It is the one self-contained piece: a pure function of the suite list and the weights file. It is deferred, not rejected. Today one caller uses it, it has not changed since #2249, and an extraction would add a path dependency to the three fixtures that copy only this script.
- **New characterization tests in this PR.** With no code changing here there is nothing new for them to protect. The existing suites already cover the shard partition, the `--json` contract and the parallel pool.

## The corrections made here

The comments were compared with the code on `origin/main` at `ecdc3597`. In the script, only comment lines changed: `git diff -U0` adds or removes no line that is not a comment, and `bash -n` passes under bash 3.2 and bash 5.

- **The shard comment above `SHARD_I=1`.** It said shard i takes every n-th sorted entry. That was #2238's round-robin split, which #2249 replaced with the weighted split. It now describes the weighted split and points to `weighted_slice`.
- **Report order.** The header and the comment above discovery said suites are reported in discovery order. Under `--shard` with n > 1 the order is the shard's pool suites, then its serial suites, each sorted with `LC_ALL=C`. Both comments now say so.
- **`--shard` details.** The header did not say that a suite missing from the weights file gets the file's median weight, that 1/1 never reads the weights file, or that with n > 1 a weights path that exists but is not a readable regular file, or a split that loses a suite, exits 2. It now does.
- **`--list`.** The header did not describe its output, its `--json` form, or that it exits 0 even when discovery found nothing (only a failed JSON render exits 2). It now does.
- **`--json` fields.** The header's example did not mention the `selection`, `discovered` and `skipped` fields that `--only-file` adds, or that `total` counts only this invocation's suites. It now does.
- **`--jobs` default.** The header said the default is the CPU count. When that cannot be read the default is 2. It now says so.
- **Exit codes.** The header listed 0 to 3. It left out exit 1 when the script cannot reach the repo root, several exit 2 causes (a flag missing its value, a bad `--shard`, an empty `--timing-file` path, a selection file without its `# reason:` header, the weights and lost-suite checks, a failed `--list --json` render), exit 70 for internal failures, and 130 and 143 on INT and TERM. Exit 0 also covers an empty selection. All are now listed.

`CONTRIBUTING.md` said neither the runner nor CI bounds any suite. Since #2200 the runner bounds every suite at 900 seconds by default (`HOOK_TEST_SUITE_TIMEOUT`). It now says that, and keeps the rule that any bound on the slow checkpoint suite stays at 420 seconds or more. CI still sets no job timeout.

No behaviour bug was found, so no follow-up issue was filed.

## Contracts kept

- The command line: `--json`, `--only-file`, `--jobs`, `--shard`, `--timing-file`, `--list`, `--help`, and the environment overrides `HOOK_TEST_JOBS`, `HOOK_TEST_SUITE_TIMEOUT`, `HOOK_TEST_WEIGHTS_FILE` and `RUN_TESTS_LOG_DIR`.
- The exit codes as now listed in the header, including exit 3 when discovery finds nothing.
- The `--json` object (`ok`, `failed_tests`, `relevant_error`, `log_path`, `total`, `failed`, plus the selection fields), the `--list` lines and object, the timing table and the `--timing-file` TSV.
- The shard assignment: a pure function of the suite list and the weights file, so every shard computes the same partition, and the n shards together run each selected suite exactly once.
- The caller: `.github/workflows/hook-scripts.yml` runs it through `summarize-test-run.sh`, which reads `ok` and `log_path`.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `ecdc3597` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 6 PRs (#2066, #2154, #2200, #2226, #2238, #2249), with score 6, no conflict rounds, `created_in_window` false and `existing_hotspot_issue` 2526. The six PRs match the ones the issue was filed with. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back, and so does a recorded conflict at any score. This PR is another touch, and it is not part of the baseline.

The suites that drive the script passed on this branch under bash 5: `run-hook-tests-parallel.test.sh`, `run-hook-tests-shard.test.sh`, `run-tests-json.test.sh`, `select-hook-tests.test.sh`, `checkpoint-handoff-slow-bound.test.sh` and `help-output.test.sh`.

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 12, if a second script needs the weighted split, or if two more counted PRs in a row change only the weighted split.

If the weighted split is extracted, keep the runner's command line and exit codes unchanged, add the new file to what the three copying fixtures copy, make sure `select-hook-tests.sh` still selects every suite when it changes (it does for anything under `lib/`), and add a test that a missing helper fails the run rather than running an empty shard.
