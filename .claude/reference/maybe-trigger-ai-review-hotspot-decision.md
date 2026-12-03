# AI review trigger script hotspot decision

Issue #2510. KEEP `.claude/scripts/maybe-trigger-ai-review.sh` as one script. Header and inline comments that the code disproves were corrected in place. The diff changes comment lines only: no code moved, no behaviour changed, and no gate was loosened. Moving the review-request functions into a sourced library is deferred, not rejected.

This script decides when review requests and reviewer triggers are posted, including the paid BugBot guards (tier, refused HEAD, daily cap, owner approval). Behaviour stability outweighs layout here, so any later move has to keep the call order and every fail-closed or fail-open direction exactly as it is.

## What touched the file

The script dates from PR #441 (issue #362). Since 2026-11-05, ten merged commits touched it. The detector counts six. The other four changed 20 files or more, the default `--sweep-threshold`, so they count as sweeps: PR #1938 (50 files, the owner-approval rule for paid reviews, +21/-4 here), PR #1948 (29 files, the one-review owner grant, +41/-1 here), PR #1951 (82 files, Graphite's retirement, +18/-28 here) and PR #2334 (41 files, which moved the request gate's check-run read onto `check-runs-snapshot.sh` and added the required-context check, +25/-3 here). Each row below was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Lines / words after" is `git show <SHA>:.claude/scripts/maybe-trigger-ai-review.sh | wc -l -w`.

| PR | Merged | Files in PR | Parts touched | Change | Lines (+/-) | Lines / words after |
|---|---|---|---|---|---|---|
| #2011 | 2026-11-08 | 2 | Legacy BugBot guards (`bugbot_refused_head` moved up); legacy dry run (refused-HEAD precedence and text); legacy live post (old definition removed) | Legacy dry runs report a refused HEAD the way a real run acts on it (issue #1735) | +42/-28 | 760 / 4,762 |
| #2043 | 2026-11-08 | 10 | Tiered path (`bugbot_report` maps `escalation_off`); legacy BugBot guards (`bugbot_tier_excluded --why`, `BUGBOT_TIER_REASON`); legacy dry run and live post (skip text) | Escalation-off skips reported as `escalation_off`, not as a tier skip (issue #1816) | +16/-5 | 771 / 4,855 |
| #2248 | 2026-11-11 | 16 | Review-request gate (new: request state, claim, first-request guard, decision block); complexity-skip exit; `legacy_first_request` (new); tiered path (held CodeAnt step); legacy live post (once per HEAD, claim) | Ask for AI reviews once per HEAD after required CI is green (issue #2195) | +186/-2 | 955 / 6,061 |
| #2263 | 2026-11-12 | 15 | `availability_gate` and `settle_pending_skip` (both new); decision block, `legacy_first_request`, legacy held-request exit and tiered loop (calls) | Skip a request no free reviewer can answer (issue #2256) | +48/-0 | 1,003 / 6,420 |
| #2274 | 2026-11-12 | 7 | Request state (`REQ_REVIEWER`, `REQ_BODY`, choice fields); `availability_gate` (`choose`); `reserve_request_reviewer` and `record_request_choice` (both new); `legacy_first_request`; tiered loop; legacy live post and final JSON | Pick the free reviewer that can answer soonest (issue #2257) | +149/-17 | 1,135 / 7,427 |
| #2365 | 2026-11-14 | 9 | `availability_gate` (observation refresh before choosing) | Keep untimed free-reviewer refusals | +16/-0 | 1,173 / 7,793 |

`git log` on the path shows these six commits and the four sweeps since 2026-11-05. The last touch was #2365 on 2026-11-14. Nothing has touched the file in the 19 days since.

The script is one top-level flow, with small functions defined next to where they are used. The figures are from `origin/main` at `d61e0430`, before this change, measured with `sed -n <range>p | wc -l -w`. Blank separator lines make up the rest of the file.

| Part | Lines | Words | Counted PRs that touched it |
|---|---|---|---|
| Header (the `--help` text) | 1-50 | 50 / 473 | none |
| Arguments, config, helper checks, round and score reads | 51-191 | 141 / 628 | none |
| HEAD read, trigger state, `steps_incomplete` | 193-238 | 46 / 238 | none |
| Complexity gate | 240-259 | 20 / 84 | none |
| Request state, `claim`/`release`/`record_request_head`, `first_request_guard` | 261-312 | 52 / 377 | #2248, #2263, #2274 |
| `availability_gate` | 313-363 | 51 / 448 | #2263 (created), #2274, #2365 |
| `reserve_request_reviewer` | 365-399 | 35 / 298 | #2274 (created) |
| `record_request_choice` | 400-423 | 24 / 193 | #2274 (created) |
| `settle_pending_skip` | 425-442 | 18 / 153 | #2263 (created) |
| Request decision block | 443-522 | 80 / 547 | #2248 (created), #2263 |
| Complexity-skip exit | 524-544 | 21 / 108 | #2248 |
| Tier dispatch and `paid_grant_post_cursor` | 546-592 | 47 / 370 | none |
| `legacy_first_request` and the legacy held-request exit | 594-657 | 64 / 333 | #2248 (created), #2263, #2274 |
| Tiered path | 659-867 | 209 / 1,441 | #2043, #2248, #2263, #2274 |
| Legacy BugBot guards (tier, daily cap, approval, refused HEAD) | 869-973 | 105 / 835 | #2011, #2043 |
| Legacy dry run | 975-1024 | 50 / 238 | #2011, #2043 |
| Legacy live post and final report | 1026-1173 | 148 / 1,029 | #2011, #2043, #2248, #2274 |

The whole file was 1,173 lines and 7,793 words.

Two features produced all six counted PRs:

- **The free-reviewer request** (#2248, #2263, #2274, #2365): one feature built over four days. Together these PRs added 399 lines. They created the request gate (lines 261-522: 260 lines and 2,016 words, not counting two blank separators) and wired it into all three posting paths: the legacy first request, the tiered loop, and the legacy live post. Three of the four edited both the gate and at least two of those paths.
- **Legacy BugBot skip reporting** (#2011, #2043): two fixes on the same day. Each made a dry run or a report say what a real run does. Both touched the legacy guards, the legacy dry run and the legacy live post. #2043 also touched the tiered path's `bugbot_report`.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs.

## Why KEEP

- **The cut a split would make runs across the change, not along it.** The obvious seam is the request gate, which is also the largest block of new code. But its functions set and read the `REQ_*` globals that all three posting paths consume, in a fixed order: claim the HEAD, reserve the reviewer, post, record the choice, and give the claim back on failure. #2263 and #2274 each changed the gate and every posting path that calls it. If the gate lived in a library, each of those PRs would have edited two files, and none of its edits would have gone away.
- **The posting paths have to stay in one place.** The legacy and tiered paths each persist a step record before posting, claim before posting, and clear completion markers only when nothing is deferred. Splitting them into separate entry points would copy that ordering. It would also copy the paid-review boundary (`paid_grant_post_cursor` and the approval skip), which is the part that must never drift between copies.
- **The churn has stopped.** All six PRs merged between 2026-11-08 and 2026-11-14, and nothing has touched the file since. Both features are finished, so the score records them rather than an ongoing pattern.
- **The policy already lives elsewhere.** Tier, refusal, daily-cap, availability, CI-readiness and grant decisions each sit in their own helper (`review-triggers-allowed.sh`, `bugbot-tier-excluded.sh`, `bugbot-refused-head.sh`, `review-daily-cap.sh`, `review-availability.sh`, `review-request-gate.sh`, `paid-review-grant.sh`). What stays here is ordering and state writes, which are easiest to review in one file.

Rejected alternatives:

- **Separate entry points for the tiered and legacy paths.** That would copy the step-record, claim and completion ordering and the paid-grant exception into two files. Four of the six PRs (#2043, #2248, #2263, #2274) touched both paths and would have had to edit both files.
- **One shared function for legacy BugBot skip precedence**, used by both the dry run and the live post. CodeRabbit's plan named this seam. #2011 and #2043 both touched both sides. But the two sides do different things on the same answer. The live side marks a refused HEAD as handled, leaves the tier, cap and approval skips open, and may spend a grant. The dry side only reports. A shared function would have to return the precedence and leave the side effects to each caller, which saves about ten lines. Only two PRs, both on one day, touched this pair. This is deferred to the triggers below.
- **Move the request-gate functions to `lib/review-request.sh` now.** This is deferred, not rejected, for the reasons above.

## The corrections made here

The comments were compared with the code on `origin/main` at `d61e0430`. Only comment lines changed. `git diff -U0` shows no added or removed line that is not a comment, and `bash -n` passes under bash 3.2 and bash 5.

- **The step-1 request.** The header said the script posts `@codeant-ai review`. Since #2274, a legacy after-ci first request posts `@coderabbitai review` when `review-availability.sh choose` picks CodeRabbit. The tiered path always asks CodeAnt. The header now says both.
- **The review-request gate.** The header did not mention #2195, #2256 or #2257. It now has a paragraph covering them: the REVIEW_REQUEST setting decides when the request may post (after-ci waits for this HEAD's checks to finish green, on-push keeps the old timing, never holds it). The rest applies under after-ci only, since on-push has no CI wait, claim or availability check: the first request for a HEAD is claimed by compare-and-set, the legacy cadence posts no second request for that HEAD, the first request may post in the legacy path before the cadence is due, and is skipped (with the skip recorded) when no free reviewer can answer inside the override window.
- **Escalation off.** The header and the legacy tier comment listed only the `ci-only` and `ci+codeant-one-round` gates. Since #1807, `REVIEW_ESCALATION=off` rules BugBot out on any gate, and since #2043 it is reported as `escalation_off`. Both comments now say so.
- **"Fails open ... posts".** Four comments, in the header's daily-cap paragraph and above the tier guard, the cap guard and the refusal guard, said an unknown or failed check "posts" the BugBot nudge. Since #1938 (issue #1897) nothing posts `@cursor review` without an owner grant: a check that fails open is only "no skip from this check", and the step goes on to the next guard and ends at the owner-approval check, which skips unless an owner grant is spent. `maybe-trigger-bugbot-tier.test.sh` case (d) already asserts this for a missing tier helper. The four comments now describe it.
- **Timestamp ordering.** A comment said this file orders timestamps with `norm_ts()`. Since `bugbot_refused_head` became a delegate of `bugbot-refused-head.sh`, this file sources no timestamp library; the helper does. The comment now says the helper does.
- **"Before any state write".** Two comments said a held legacy request ends the tick before any state write. A non-dry run may already have written `review_request_seen_sha` and `review_request_seen_epoch`, which start the CI grace period. Both comments now say "before any trigger-step write".
- **Exit codes.** The header listed exits 0, 2, 3, 4, 5 and 70. A non-zero exit from `cycle-count.sh` or `complexity-score.sh` is passed through as is. The header now says so.

Two of the script's stderr lines were also misleading, but changing them would change runtime output, so they were left to Issue #2730. The daily-cap fallback lines ended in "posting", but nothing is posted without approval. The "already requested" line named `@codeant-ai review` even when the request went to CodeRabbit. Issue #2730 reworded both: the fallbacks now say "no cap skip", and the dedupe line names no reviewer. No posting decision changed.

## Contracts kept

- The command line: `maybe-trigger-ai-review.sh <pr_number> [--dry-run] [--json]`, `--help` (the leading comment block), and exits 0, 2, 3, 4, 5 and 70, plus pass-through of the round and score helpers' exits.
- The `--json` shapes: the skip object (`status`, `reason`, `cr_rounds`, `score`, `threshold`, `head_sha`), the legacy dry-run object, the legacy triggered object with `bugbot_skipped`, `bugbot_daily_cap` and `request_reviewer`, the tiered object with `trigger_mode`, `trigger_skips` and `deferred`, and the `review_request_first` objects.
- The skip reasons: `cr_rounds_lt_2`, `below_complexity_threshold`, `before_first_trigger_round`, `cadence_gate`, `state_behind_current_rounds`, `duplicate_poll_tick`, `pending_new_cr_round_after_push`, `review_request_<reason>`, `tier_deferred` and `tier_excluded`. Also the `bugbot_skipped` reasons `review_tier`, `escalation_off`, `refused_head`, `daily_cap` and `approval_required`.
- The session-state fields under `.prs["<N>"]`: `ai_review_trigger_last_cr_round`, `ai_review_trigger_head_sha`, `ai_review_trigger_last_at`, `ai_review_trigger_steps` (`head_sha`, `cr_rounds`, `codeant`, `cursor`), `review_request_head_sha` (compare-and-set), `review_request_seen_sha` and `review_request_seen_epoch`.
- The order and failure direction of every guard. The trigger helper and the paid grant fail closed. The tier, refusal and cap checks fail open toward the approval skip. The availability check and the reviewer choice fail toward asking. The CI-readiness checks hold the request when they cannot read their inputs: unreadable check runs, unreadable or unsatisfied required checks, or a missing `review-request-gate.sh`. Claims and step records are written before posting, and a failed post gives back the claim.
- The helpers it calls beside itself: `session-state.sh`, `cycle-count.sh`, `complexity-score.sh`, `review-tier.sh`, `review-request-gate.sh`, `check-runs-snapshot.sh`, `required-checks.sh`, `lib/required-context-state.jq`, `pr-authorship.sh`, `review-availability.sh`, `cr-review-hourly.sh`, `review-triggers-allowed.sh`, `paid-review-grant.sh`, `bugbot-tier-excluded.sh`, `review-daily-cap.sh` and `bugbot-refused-head.sh`.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `d61e0430` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 6 PRs (#2011, #2043, #2248, #2263, #2274, #2365), with score 6, no conflict rounds, and `existing_hotspot_issue` 2510. #1938, #1948, #1951 and #2334 changed 20 files or more and were skipped as sweeps. The six PRs match the ones the issue was filed with. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back, and so does a recorded conflict at any score. This PR is another touch, and it is not part of the baseline.

The suites that drive the script passed on this branch under bash 5: `maybe-trigger-bugbot-daily-cap.test.sh`, `maybe-trigger-bugbot-suppression.test.sh`, `maybe-trigger-bugbot-tier.test.sh`, `maybe-trigger-reviewer-choice.test.sh`, `maybe-trigger-tier-triggers.test.sh` and `no-review-override-availability.test.sh`.

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 12, if a second script needs the request-gate functions, if two counted PRs in a row touch only the request gate (lines 261-522 today) and none of the posting paths, or if two more PRs have to change the legacy dry-run and live BugBot precedence together.

If the request-gate trigger fires, move the request-state variables and the functions from `record_request_head` through `settle_pending_skip` into `lib/review-request.sh`. Source it from this script at the same point, and keep the function names, the `REQ_*` globals and the call order unchanged. Keep the six suites above passing without edits before adding tests for the new file. If the precedence trigger fires, add one function that returns the legacy BugBot skip reason in precedence order (tier, refused HEAD, daily cap, approval), and leave each side effect with its caller.
