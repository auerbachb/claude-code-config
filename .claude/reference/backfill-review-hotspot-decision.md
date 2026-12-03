# Backfill review reference hotspot decision

Issue #2500. KEEP `.claude/reference/backfill-review.md` as one file. Three statements that no longer matched `backfill-review.sh` were corrected in place, together with the runner's own `--help` text and one stale test-catalog line that repeated them. No section moved and no heading changed. Extracting range mode is deferred, not rejected.

## What touched the file

PR #1942 created the file on 2026-11-06, inside the window, with 1,526 words. The detector skips the creating PR. Six PRs have touched the file since. Each row below was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Words after" is `git show <SHA>:.claude/reference/backfill-review.md | wc -w`.

| PR | Merged | Section | Change | Lines (+/-) | Words after |
|---|---|---|---|---|---|
| #1955 | 2026-11-06 | Scheduling | launchd installer and uninstaller (Issue #1941) | +7/-1 | 1,683 |
| #1957 | 2026-11-06 | Capacity and fail-closed behavior; Filing and dedup; Configuration; Accepted residuals (new) | Per-row attempt cap, run-lock holder, same-anchor findings, deferred fail-closed edges (Issue #1946) | +18/-6 | 2,228 |
| #2331 | 2026-11-13 | Range mode (new) | Range mode for the overnight re-review (Issue #2324) | +39/-0 | 3,625 |
| #2357 | 2026-11-13 | Range mode | Net-empty stretches passed instead of stalling (Issue #2338) | +7/-5 | 3,869 |
| #2477 | 2026-11-19 | Range mode (Stop reasons) | Dropped a wrong exit-5 count | +1/-1 | 3,868 |
| #2487 | 2026-11-19 | Configuration; Range mode (Dry run) | The dry run names the files it still writes | +2/-2 | 3,981 |

The detector counts these six, the same six the issue named. `git log` on the path shows one other commit in the window, #1942, which created the file. No sweep commit touched it.

The edits fall in six of the file's eleven sections, and two of those sections did not exist when the window opened: #1957 added "Accepted residuals" and #2331 added "Range mode". Range mode carries the most edits. Four of the six PRs touch it: #2331 created it, #2357 added the net-empty rule a few hours later, and #2477 and #2487 each corrected one line of it six days after that. The other sections each took one PR, except "Configuration", where #1957 added a table row and #2487 changed one sentence about the dry run.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. The PRs came in same-day pairs (#1955 and #1957 on 2026-11-06, the day #1942 created the file; #2331 and #2357 on 2026-11-13; #2477 and #2487 on 2026-11-19), so a conflict between them was possible. None was recorded, but that does not prove none happened: a conflict resolved before either PR closed would leave no trace here.

## Why KEEP

The file documents one runner with two modes, and both modes run through the same contracts. Range mode says so itself: its findings "go through the same normalize, verify-against-`main`, dedup, and `issue-file.sh` path as per-PR mode", and its review step "runs as in the per-PR mode". The free-channel allowlist, the merged-diff review in a hook-free throwaway worktree, the bug threshold, the verification table and the exact-marker dedup are written once, in the per-PR sections, and range mode points back at them. A split would leave range mode reading most of its contract from the other file.

The churn is a feature arriving and settling, not competing edits. Range mode was added and finished in one evening (#2331, then #2357), and the two later range edits were one-line corrections. Nothing has touched the file since 2026-11-19. Outside range mode, the edits came from two separate features on the file's first day (the installer in #1955, the hardening pass in #1957), and each stayed in its own sections.

The file is 4,105 words and 134 lines after this change. "Range mode" is the largest section at about 1,750 words, then "Capacity and fail-closed behavior" at about 490.

Rejected alternatives:

- **Extract "Range mode" into its own reference.** This section took four of the six PRs and holds about 43% of the words, so it is the strongest candidate. It is deferred, not rejected. Its review, filing and verification steps defer to the per-PR sections, so a new file would either restate them or link back for most of what it says. The runner's help cites it by name (`backfill-review.md §Range mode`). Since the section settled, the only edits it took were two one-line corrections, and a move would not have prevented either.
- **Extract "Scheduling".** `SETUP.md` and the runner's help both cite `backfill-review.md §Scheduling`, and range mode's own "Scheduling" paragraph records the decision not to schedule range mode yet. Moving the section would repoint two callers and separate that decision from the installer it is about, for a section that took one PR.
- **Split by mode into a per-PR file and a range file.** The shared contracts would then sit in one of the two files, or in a third, and every reader of the other mode would need two files to follow one run.

## The corrections made here

The review compared the file with `backfill-review.sh` and `lib/backfill_review.py` on `origin/main` at `9d8bfa6d`. CodeRabbit's plan on Issue #2500 listed candidate drifts, and each was checked against the script before anything changed. Three statements in the reference no longer matched and were corrected in place:

- **Textless findings.** The file said a finding with no path or no text is `dropped: no file anchor or no text`. The runner drops only a bug with no path, as `dropped: no file anchor`. A bug with a path but no text is kept and filed with placeholder text, in both modes. The normalizer passes such a finding through, and both the per-PR and range paths of `backfill-review.sh` fill in "the reviewer flagged this location as a bug but gave no description".
- **Why a row is `skipped`.** The ledger section said `skipped` means no usable merge commit. A row is also `skipped` when it reaches `--max-row-attempts`, with `skip_reason: gave up after N failed review attempts`. The "Capacity and fail-closed behavior" section already said so, so the two sections disagreed.
- **When the range marker moves.** The "Start" paragraph said the marker is written "only after a verified run whose findings were all parsed and filed". That holds for a reviewed stretch. The uncovered-commit and net-empty-stretch writes, described later in the same section, also move it with no review. And "filed" covers only the bugs, since findings below bug severity are never filed. The paragraph now says both and points to the two writes.

The runner's `--help` text repeated two of these, so it was corrected to match. It said rows run oldest merge first (they run fewest failed attempts first, then oldest merge). It said the marker advances only after a verified run, without the uncovered and net-empty exceptions. It also carried a sentence fragment, "a lowered bound yields", left over from an earlier edit, which now reads that a commit over a lowered bound is reviewed alone, in full. The `# catalog:` header of `tests/backfill-range-review.test.sh` said the suite checks an "oversized commit recorded partial". The suite asserts the opposite (no partial record), so the header was corrected and `scripts/docs/tests.md` regenerated from it.

These corrections add 124 words to the reference. They change what the documents say, not how the code behaves.

## Contracts kept

- The `## Scheduling` and `## Range mode (issue #2324)` headings, which `SETUP.md` and the runner's help cite by name.
- The file path. `backfill-review.sh`, `SETUP.md`, `autofile-dedup.md`, `no-review-override.md` and `catalog/runbooks.md` all point at it.
- One copy of the shared contracts (channel allowlist, review method, bug threshold, verification table, marker dedup), written in the per-PR sections and referenced by range mode.
- Neighbouring documents keep their own topics: `no-review-override.md` owns the override and the ledger, `autofile-dedup.md` owns the dedup policy, and `local-review-cli-failure-modes.md` owns the CLI caps that range mode's bounds cite.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `9d8bfa6d` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 6 PRs (#1955, #1957, #2331, #2357, #2477, #2487), with score 6 and no conflict rounds. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back, and so does a recorded conflict at any score. This PR is a seventh touch, and it is not part of the baseline.

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 12, if range mode keeps taking edits that touch nothing else in the file, if range mode is scheduled (it would then gain an owner and readers of its own), or if range mode stops reusing the per-PR contracts.

If the range-mode trigger fires, extract as follows. Move `## Range mode (issue #2324)` verbatim into a new reference such as `backfill-range-review.md`, and leave a one-line pointer under the old heading so the runner's `§Range mode` citation still resolves. Repoint the runner's help, add the new file to the catalog, and check that no test reads the moved text.
