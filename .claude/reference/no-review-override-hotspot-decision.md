# No-review override reference hotspot decision

Issue #2493. KEEP `.claude/reference/no-review-override.md` as one file. Three statements that no longer matched `no-review-override.sh` were corrected in place. No section moved and no heading changed.

The test suite for the same feature had its own KEEP decision: `merge-gate-no-review-override-test-hotspot-decision.md` (Issue #1958). The two decisions were made separately.

## What touched the file

PR #1930 created the file on 2026-11-06, inside the window, with 1,446 words. The detector skips the creating PR. Eleven PRs have touched the file since. Each row below was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Words after" is `git show <SHA>:.claude/reference/no-review-override.md | wc -w`.

| PR | Section | Change | Lines (+/-) | Words after |
|---|---|---|---|---|
| #1943 | What the gate waives; What counts as a verdict | Refusal classifier: a rate-limited check-run is not a verdict (Issue #1939) | +7/-2 | 1,645 |
| #1942 | The ledger | Backfill `--detail-json`, runner pointer (Issue #1900) | +1/-1 | 1,659 |
| #2146 | Merging; The ledger | Merge through `unreviewed-merge-ledger.sh merge`, snapshot lock, exit 7 | +2/-2 | 1,712 |
| #2151 | How agents apply it (new) | The waiting agent arms its own `Monitor` (Issue #2150) | +4/-0 | 1,804 |
| #2186 | Verified live (new) | Live check opened, "in progress" (Issue #2155) | +4/-0 | 1,901 |
| #2211 | Verified live | Live check results recorded (Issue #2155) | +7/-1 | 2,069 |
| #2223 | Review-request anchor (new) | The wait starts at the first review request (Issue #2194) | +19/-0 | 2,375 |
| #2246 | Review-request anchor | Fresh comment read at decision time | +2/-1 | 2,424 |
| #2365 | Verified live (closing paragraph) | An untimed refusal never shortens the window | +2/-0 | 2,460 |
| #2483 | The ledger | `merge --gate-json` exit 9 (Issue #2432) | +1/-1 | 2,530 |
| #2624 | The ledger | Exit 10 from the closing-keyword guard (Issue #2482) | +1/-1 | 2,603 |

The detector counts these eleven. The issue named nine because #2483 and #2624 merged after it was filed. `git log` on the path shows four other commits in the window, and the detector skips each one for a stated reason. #1930 created the file. #1938 (50 files), #2203 (40 files) and #2506 (31 files) are sweep commits over the 20-file threshold. Each of those three changed one or two lines here.

The edits spread across seven of the twelve sections, and each one comes from a different feature. Two pairs are follow-ups on a single section: #2186 then #2211 (the live check, opened and then filled in) and #2223 then #2246 (the request anchor, added and then hardened on the same day). The ledger's exit-code line carries the most repeated edits. Three separate PRs rewrote it (#2146, #2483, #2624), and each added one exit code for a new `unreviewed-merge-ledger.sh` refusal.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. Several of these PRs merged on the same day (#2186, #2211, #2223, #2246 on 2026-11-11), so a conflict between them was possible. None was recorded, but that does not prove none happened: a conflict resolved before either PR closed would leave no trace here.

## Why KEEP

The file describes one decision, the order in which it is made, and what happens after it. First, what the gate may waive. Then what counts as a verdict, how the window is anchored, and what the gate outputs. Then how the merge runs and what the ledger records. Each step reads the one before it. The hard-stop boundary in "What the gate waives" holds for every later section, and the ledger's `record` refuses unless the gate JSON from "Gate output" shows the override applied. A split would have to restate that boundary in each new file.

The churn comes from separate features that each touched their own section, not from competing edits to the same lines. Two sections took edits from more than one feature. "Verified live" took #2365's closing rule after the #2186/#2211 pair. "The ledger" took four PRs, but each edit was a single line, and three of them extended the same exit-code list.

The file is 2,749 words and 143 lines after this change. The largest section, "What counts as a verdict on HEAD", is about 380 words.

Rejected alternatives:

- **Extract "The ledger" into its own reference.** This section took four of the eleven PRs, so it is the strongest candidate. It is deferred, not rejected. The ledger's contract depends on the gate output above it, and `record` refuses without `no_review_override.applied`. `state-file-contracts.md` cites the section by name (`no-review-override.md` §The ledger), and `unreviewed-merge-ledger.sh` and `scripts/docs/merge-gate-sequencing.md` point here for the exit codes. A move would repoint three callers in return for one-line edits that conflict with nothing.
- **Move "Verified live" out.** That section is a dated record of one live check, plus one standing rule that #2365 appended. It has no reader of its own. Moving it would also take the untimed-refusal rule away from the verdict rules it qualifies.
- **Split by heading into verdict, timing and ledger files.** Each file would have to restate the waiver and hard-stop boundary, and the steps that depend on each other would sit in different files.

## The corrections made here

The review compared the file with `no-review-override.sh` on `origin/main` at `3ec07095` and found four statements that no longer matched. Each was corrected in place:

- **Verdict inventory.** The file said a `COMMENTED` review always counts. The script counts one only when its body still has text after HTML comments are stripped. The file said an inline comment counts when `commit_id` *or* `original_commit_id` names HEAD. The script requires both, falling back to `commit_id` when `original_commit_id` is absent, and counts top-level comments only.
- **Refusal notice.** The file said a same-second notice never counts. That holds only for a notice that does not name HEAD. A notice that names HEAD counts up to 60 seconds before the run start, and the same second is included.
- **Gate output.** The `reason` list left out `no_reviewer_available_until <ISO>`. That reason applies the override at once, from a request skip recorded for the current HEAD that still holds (Issue #2256). The skip rules stay in `review-request-timing.md`, and the file now links to them.
- **Helper failures.** The file said any helper failure leaves `missing[]` untouched. That holds for a missing apply library or a failed or unparseable `no-review-override.sh` run. A failed `review-availability.sh` call (`record`, `observe` or `check-skip`) only disables the immediate request skip; the window path still runs, so the override can still apply once the window elapses (CodeAnt nitpick on PR #2717).

These corrections add 146 words. They change what the file says, not how the code behaves.

## Contracts kept

- Only reviewer coverage is waived, and every hard stop stays. Keep "What the gate waives — and what it never waives" before any section that relies on it.
- The `## The ledger` heading, which `state-file-contracts.md` cites by name.
- The file path. `no-review-override.sh`, `unreviewed-merge-ledger.sh`, `review-ci-report.sh`, `review-coverage-measure.sh`, `cr-merge-gate.md`, `backfill-review.md`, `merge-gate-reviewer-paths.md`, `scripts/docs/merge-gate-sequencing.md`, `README.md` and `ARCHITECTURE.md` all point at it. `review-on-request-config.test.sh` also checks that `README.md` names it.
- Neighbouring documents keep their own topics: `review-request-timing.md` owns availability and skip rules, `backfill-review.md` owns the backfill runner, and `review-policy.md` and `merge-gate-reviewer-paths.md` own the reviewer paths. This file links to them and does not absorb them.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `3ec07095` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 11 PRs (#1942, #1943, #2146, #2151, #2186, #2211, #2223, #2246, #2365, #2483, #2624), with score 11 and no conflict rounds. The baseline is score 11 and count 11. A zero-conflict score of 22 brings the decision back, and so does a recorded conflict at any score. This PR is a twelfth touch, and it is not part of the baseline.

## When to reconsider

Reconsider if a conflict is recorded on this file, if "The ledger" keeps taking edits that touch nothing else in the file, if a section gains a reader outside the merge flow, or if the score reaches 22.

If the ledger trigger fires, extract as follows. Move `## The ledger` verbatim into a new reference such as `unreviewed-merge-ledger.md`, and leave a one-line pointer under the old heading so the `state-file-contracts.md` citation still resolves. Repoint the headers of `unreviewed-merge-ledger.sh` and `scripts/docs/merge-gate-sequencing.md`. Add the new file to the catalog and check that no test reads the moved text.
