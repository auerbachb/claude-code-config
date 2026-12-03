# No-review override script hotspot decision

Issue #2525. KEEP `.claude/scripts/no-review-override.sh` as one script. Header and help statements that the code disproves were corrected in place. The diff changes comment lines only: no code moved, no behaviour changed, no gate was loosened and no window was shortened.

This record covers the script. The reference document that describes it, `.claude/reference/no-review-override.md`, has its own KEEP record: `no-review-override-hotspot-decision.md` (Issue #2493). The test suite has a third: `merge-gate-no-review-override-test-hotspot-decision.md` (Issue #1958). Three of the PRs below (#1943, #2223, #2246) also appear in the reference document's list, because each changed the script and its documentation together.

The script decides whether a PR may merge with no AI review. Behaviour stability matters more than layout here. Any later move has to keep the stage order and every fail-closed direction exactly as they are.

## What touched the file

PR #1930 created the file on 2026-11-06, inside the window, at 269 lines. The detector skips the creating PR. Since 2026-11-05, `git log origin/main` on the path shows nine commits: #1930, the six counted PRs below, and two more that the detector does not count:

- **PR #2203** changed 40 files, over the 20-file `--sweep-threshold`, so the detector skips it as a sweep. Here it removed the retired Graphite bot from `reviewer_bots` and `reviewer_slugs` and added `active_check_runs` (+8/-5).
- **PR #2684** (merged 2026-12-02, Issue #2680) added the CodeAnt author-license notice to `failure_notice` (+1/-1). Its squash subject carries no `(#N)` marker, and the git-path detector counts only PR-marked commits, so it is not counted. It would not have changed the verdict.

Each row below was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Lines / words after" is `git show <SHA>:.claude/scripts/no-review-override.sh | wc -l -w`.

| PR | Merged | Files in PR | Stages touched | Change | Lines (+/-) | Lines / words after |
|---|---|---|---|---|---|---|
| #1943 | 2026-11-06 | 3 | Header (verdict list); notice comment block; decision (`$notices`, `$titled_refusals`, `$refused`, `$check_verdicts`) | A rate-limited reviewer check-run is a refusal, not a verdict (Issue #1939) | +48/-12 | 305 / 2,622 |
| #2223 | 2026-11-11 | 6 | Header (request anchor); output skeleton (`request_ts`, `push_anchor_ts`); review-request stage (new); window decision | Start the no-review wait at the first review request (Issue #2194) | +48/-5 | 351 / 3,118 |
| #2246 | 2026-11-11 | 4 | Shared jq (`issue_comment_verdicts` moved there); verdict inventory (calls it); review-request stage (fresh comment read, late verdict exit, author parse) | Read fresh comments before waiving review coverage | +39/-20 | 370 / 3,240 |
| #2263 | 2026-11-12 | 15 | Header (`skip_reason`); availability `record` and `observe` (new); recorded request skip (new) | Apply the override at once when no free reviewer can answer (Issue #2256) | +47/-1 | 416 / 3,701 |
| #2273 | 2026-11-12 | 3 | Header (verdict list); verdict inventory (empty `COMMENTED` body, inline replies) | Reviewer acknowledgement replies are not verdicts (Issue #2268) | +10/-4 | 422 / 3,776 |
| #2329 | 2026-11-13 | 2 | Verdict inventory (inline `original_commit_id` fence) | Reject retargeted old inline verdicts | +4/-1 | 425 / 3,807 |

After #2684 the file was 425 lines and 3,811 words on `origin/main` at `48d0a4c4`, before this change.

The script runs top to bottom as stages. The figures are from `origin/main` at `48d0a4c4`, measured with `sed -n <range>p | wc -l -w`. Blank separator lines make up the rest of the file.

| Stage | Lines | Lines / words | Counted PRs that touched it |
|---|---|---|---|
| Header (the `--help` text) | 1-86 | 86 / 842 | #1943, #2223, #2263, #2273 |
| Arguments and payload check (exits 2 and 4) | 88-102 | 15 / 89 | none |
| Shared jq (`JQ_DEFS`) | 104-137 | 34 / 219 | #2246 |
| `emit`, availability `record` and `observe` | 139-165 | 27 / 253 | #2263 (created) |
| Output skeleton and early returns | 167-183 | 17 / 136 | #2223 |
| Verdict inventory | 185-207 | 23 / 204 | #2246, #2273, #2329 |
| Notice comment, refusal classification, verdict exit | 209-282 | 74 / 714 | #1943 |
| HEAD anchor | 284-340 | 57 / 542 | none |
| Review-request stage, fresh read, late verdicts | 342-389 | 48 / 464 | #2223 (created), #2246 |
| Recorded request skip | 391-408 | 18 / 200 | #2263 (created) |
| Window decision | 410-425 | 16 / 148 | #2223 |

The six PRs come from three separate concerns:

- **What counts as a verdict on HEAD** (#1943, #2273, #2329): three fixes over a week, each closing a way a non-review could hold the waiver off or a stale finding could count. #1943 changed the refusal classification; #2273 and #2329 each changed one `select` in the inventory.
- **The review-request anchor** (#2223, #2246): one feature and its same-day hardening. #2223 created the stage; #2246 made it read comments fresh and moved the Greptile and CodeAnt comment verdicts into `JQ_DEFS` so the inventory and the fresh read share one definition.
- **Reviewer availability** (#2263): one feature that added two stages, one before the early returns and one before the window.

The stages overlap twice. The verdict inventory took three PRs (#2246, #2273, #2329), and the request stage took two (#2223, #2246). Every counted PR changed what the gate decides. None was a mechanical edit that a file boundary would have kept away from the others.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. #2223 and #2246 merged on the same day, as did #2263 and #2273, so a conflict was possible. None was recorded, but that does not prove none happened.

## Why KEEP

- **The stages are one ordered decision.** Each stage reads what the one before it produced: the inventory feeds the decision, the decision's `OUT` object carries into every later exit, the HEAD anchor is the floor for the request anchor, and the recorded skip runs only after both anchors are read. The order is part of the safety contract. A fresh verdict must end the run before the skip is consulted, and `observe` must run before any early exit. Splitting the stages into separate scripts would turn that order into a calling convention spread across files.
- **The shared rules already live in one place.** `JQ_DEFS` holds `reviewer_bots`, `reviewer_slugs`, `active_check_runs`, `ts`, `failure_notice` and `issue_comment_verdicts`. #2246 created the last of these exactly so that the inventory and the fresh comment read could not drift apart.
- **The policy already lives elsewhere.** `lib/no-review-override-apply.sh` owns which `missing[]` reasons may be waived and how the result is applied. `review-availability.sh` owns the availability record and the skip rules, and `review-tier.sh` reads the window setting. What remains here is the decision itself.
- **The churn has stopped.** The counted PRs merged between 2026-11-06 and 2026-11-13. Since then the only change is #2684's one-line classifier addition.

Rejected alternatives:

- **Split into shell helpers by stage** (inventory, anchor, request, skip). Each would need the payload, the shared jq and the previous stage's output passed in, and the fail-closed exits would be spread across scripts. #2223 and #2246 each touched two or three stages and would have edited several files.
- **Extract the deterministic jq stages into `lib/*.jq`** (the inventory, the refusal classification and the anchor). CodeRabbit's plan named this as the reconsideration path, following `pr-state-hotspot-decision.md`. It is deferred, not rejected. Today no test has to read jq out of the script, no second script consumes the inventory, and an extraction would add a script-relative `jq -L` dependency. Under `set -uo pipefail` without `set -e`, a missing library would leave an empty string where the stage's output belongs, and every guard after it would have to be re-checked for that case.
- **New characterization tests in this PR.** CodeRabbit's plan proposed tests for stage precedence and the exit contract. With no code changing here there is nothing for them to protect against yet. They become the first step if an extraction trigger fires, below.

## The corrections made here

The comments were compared with the code on `origin/main` at `48d0a4c4`, and with `no-review-override.md` in both directions. In the script, only comment lines changed. `git diff -U0` shows no added or removed line that is not a comment, and `bash -n` passes under bash 3.2 and bash 5.

- **Output fields.** The header's output list left out `request_ts` and `push_anchor_ts`, which every output carries since #2223. Both are now listed. The header now also gives the `missing_reviewers` reasons in the order the code tries them.
- **Exit 4.** The header said exit 4 means an unusable payload. It is also the exit when the verdict inventory fails to evaluate. The header now says both.
- **Reviews.** The header said "a non-PENDING review" counts. The code also drops `DISMISSED` reviews. The header now says neither counts.
- **Inline comments.** The header said "an inline comment anchored to HEAD" without saying what anchored means. Since #2329 the code requires `commit_id` and, when present, `original_commit_id` both to name HEAD. The header now says so.
- **The refusal classifier.** The header listed four phrases. `failure_notice` matches seven: it also matches "could not run", "no PR Review subscription" and, since #2684, "assigned AI Code Review license". All seven are now listed.
- **Notice timing.** The header said a notice discounts a run when written "at or after" the run's `started_at`. A notice that does not name HEAD has to be written strictly after the run's start second; only a notice naming HEAD may be up to 60 seconds earlier, with that second included. The inline comment block already said this; the header now matches it.
- **The HEAD anchor.** The header named only `pull_request` workflow runs. The code also takes `pull_request_target` and matches the head repo as well as the ref. Retired Graphite runs are excluded from the check-run start time. The ineligibility list also missed a payload without owner, repo or PR number and an unreadable head repo or ref. All of these are now in the header.
- **The fresh comment read.** The header did not mention #2246. It now says the request stage reads comments from the API, not from the payload, and that a Greptile or CodeAnt verdict on HEAD in that read ends the run as `verdict_on_head`.
- **The recorded request skip.** The header mentioned #2256 only through the `skip_reason` field. It now has a short section: when the skip is checked, what it sets, and the cases where no skip is used (helper missing, a failed `record` or `observe`, a failed or unreadable `check-skip`).

The reference document was checked the other way. Four statements were incomplete or wrong and were corrected in place:

- Its classifier list did not include the author-license refusal from #2684.
- Its gate-output example left out `request_ts` and `push_anchor_ts`.
- Its ineligibility list missed a payload without owner, repo or PR number and an unreadable head repo or ref.
- Its ineligibility list said a repo without a `pull_request` workflow never takes the override. A `pull_request_target` run also anchors the window, so only a repo with neither kind of workflow is excluded.

One comment outside these two files was also wrong. `lib/cr-retry-window.jq` listed `no-review-override.sh` as a direct consumer. The script never loads that library; it reaches it only through `review-availability.sh`. The comment now says so.

No behaviour bug was found, so no follow-up issue was filed.

## Contracts kept

- The command line: one JSON object on stdin, `--help` (the leading comment block, printed by `print_usage`), exit 0 for every decision, 2 for a usage error, and 4 for an unusable payload or a failed inventory.
- The output object's fields, and the `reason` values `disabled`, `not_needed`, `tier_requires_no_review`, `verdict_on_head`, `draft_pr`, `anchor_unavailable: …`, `anchor_malformed: …`, the skip's `no_reviewer_available_until <ISO>`, `window_running` and `window_elapsed`.
- The stage order and every fail-closed direction: availability `record` and `observe` before the early returns; the inventory and decision before any GitHub API call; GitHub reads only, never writes; any unreadable anchor input makes the override ineligible; a fresh verdict ends the run before the skip; a failed `record`, `observe` or `check-skip` disables only the skip; "now" is the real clock with no override.
- The callers: `lib/no-review-override-apply.sh` (sourced by `merge-gate.sh`) runs it by path next to itself, and `review-availability.sh` is found the same way.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `48d0a4c4` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 6 PRs (#1943, #2223, #2246, #2263, #2273, #2329), with score 6, no conflict rounds, `creation_pr` 1930 and `existing_hotspot_issue` 2525. The six PRs match the ones the issue was filed with. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back, and so does a recorded conflict at any score. This PR is another touch, and it is not part of the baseline.

The suites that drive the script passed on this branch under bash 5: `no-review-override-request-anchor.test.sh`, `no-review-override-availability.test.sh`, `no-review-override-ack-replies.test.sh` and `merge-gate-no-review-override.test.sh`.

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 12, if a second script needs the verdict inventory or `issue_comment_verdicts`, if a test has to read jq out of this script, or if two more counted PRs in a row change only the verdict inventory.

If an extraction trigger fires, first add characterization tests to the existing direct suites for the stage order (a fresh verdict ends the run before the skip; an anchor failure stops the run before the fresh comment read; the request anchor wins over the push anchor) and for the exit and output contract. Then move only the deterministic jq stages (the inventory, the refusal classification, the anchor) into `lib/*.jq`, as `pr-state-hotspot-decision.md` did. Keep the shell sequencing, the API reads and the exit codes here, and add a test that a missing library makes the override not apply.
