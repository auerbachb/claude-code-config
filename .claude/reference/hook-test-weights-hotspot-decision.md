# Hook-test weights hotspot decision

Issue #2495. KEEP `.github/hook-test-weights.tsv` as one table, and stop the habit that made it churn: a PR that adds a test suite no longer adds a row for it.

## What touched the file

PR #2249 created the table with 293 measured rows (306 lines with the header). Every later change is one PR adding a row, or two rows, for a suite created in that same PR. No PR changed or removed an existing row. Checked with `git log --follow`, `git show <SHA>:.github/hook-test-weights.tsv | wc -l` and each commit's diff and name-status.

| PR | Rows added (seconds, suite) | Lines after |
|---|---|---|
| #2306 | 20 `desk/tests/stoppage-offline.test.sh`, 0 `desk/tests/stoppage.test.sh` | 308 |
| #2319 | 45 `issue-claim-batch.test.sh` | 309 |
| #2335 | 2 `issue-claim-guard.test.sh` (hooks) | 310 |
| #2340 | 2 `pr-claim-check.test.sh` | 311 |
| #2397 | 1 `board-model-cell.test.sh` | 312 |
| #2399 | 1 `board-actual-vs-plan.test.sh` | 313 |
| #2413 | 4 `claude-status-reading.test.sh` | 314 |
| #2419 | 3 `ai-quotas-antigravity.test.sh` | 315 |
| #2424 | 6 `claude-usage-observe.test.sh` | 316 |
| #2426 | 45 `ai-quotas-columns.test.sh` | 317 |
| #2599 | 2 `silence-detector-away.test.sh` (hooks) | 318 |

Unmarked suites are under `.claude/scripts/tests/`. #2426 changed 20 paths, so the detector's sweep cutoff drops it. #2599 merged after the issue was filed.

No conflict rounds are recorded for this file. That signal can under-report, but the edits are single-line inserts at different sorted positions, and none of them changed a line another PR wrote.

## Why KEEP

The runner already makes the rows optional. A suite with no row gets the median weight of the listed rows, 5 seconds today. The table is read only for `--shard i/n` with `n > 1`. Absent or empty tables give every suite weight 1. Discovery and selection never read it. 382 suites exist today and 305 have rows. 77 of the 89 suites added since #2249 have no row and still run and shard normally. The 12 that do have one were added by habit, not by need.

Rejected alternatives:

- **Per-directory tables or a `# weight:` header in each suite.** These still edit one place per new suite, and they spread one measurement across many files.
- **Generate the table from CI.** This would give a workflow write access to the repo, and nothing shows the shards are badly balanced.
- **Require a row for every suite.** This would make every new-suite PR edit the file, which is the churn this issue reports.

## What changed

- The table's header now says not to add a row for a new suite, and to change rows only by replacing the whole table from one full run on both macOS shards.
- `CONTRIBUTING.md` "Adding a Test" says the same thing and links here.
- No data row changed. `--list --shard` for 1/2, 2/2, 1/3, 2/3 and 3/3 gives the same suites with the old and new files, and `run-hook-tests-shard.test.sh` passes 54 of 54 with no parser warning.

The comment above `SHARD_I=1` in `run-hook-tests.sh` still describes the old round-robin split. That is a separate fix and is not part of this decision.

## Baseline

On 2026-12-02 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1` on `origin/main` at `3ee857b2` scanned 406 PRs. It counted 10 PRs (#2306, #2319, #2335, #2340, #2397, #2399, #2413, #2419, #2424, #2599), with score 10 and no conflict rounds. It dropped the creating PR #2249 and the sweep #2426. The default 14-day window counted only #2599, which is below the two-PR floor. The baseline is score 10 and count 10. A zero-conflict score of 20 brings the decision back. A recorded conflict brings it back at any score.

Reconsider if recorded conflicts appear on this file, if measured macOS shard times drift apart enough to matter, or if new rows keep arriving after this change.
