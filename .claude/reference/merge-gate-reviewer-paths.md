# Merge Gate — Reviewer Path Details

Full path-specific rules extracted from `.claude/rules/cr-merge-gate.md` Step 1 (authoritative for gate policy and intent). The rule file keeps the polling exit criterion and step headers; this file holds expanded per-path semantics. **`merge-gate.sh` is authoritative for runtime behavior and enforced JSON output** — re-read its output when implementation details are in doubt.

## Check-run dedup — all paths (#675)

**Authoritative source:** `.claude/scripts/check-runs-dedup.sh` — all grouping and ordering logic lives there; this section is prose explanation only.

Every check-run read goes through `.claude/scripts/check-runs-dedup.sh` before anything classifies it: `ci-status.sh`, `merge-gate.sh`, `pr-state.sh` (and so `escalate-review.sh`), and `pr-preflight.sh`.

GitHub keeps a record for **every** run of a check on a commit, and each re-trigger opens a new check suite — so the `commits/{sha}/check-runs` endpoint returns an old failed run right next to the new passing one. The endpoint's `filter=latest` does not help; it is latest-per-*suite*. GitHub's own PR page resolves each check name to its newest run, and the dedup does the same:

- Runs are grouped by `(app, check name)`; only the group's newest `check_suite.id` survives.
- **All** runs in that newest suite are kept, so matrix legs sharing a name stay separate and a failing leg is never masked by a passing sibling.
- Ordering is by `check_suite.id`, not `completed_at` — an in-progress run has no `completed_at`, and a still-running newest run must read as *pending*, not as the older run's failure.
- Same-named checks from different apps never collapse into each other.
- A run with no `check_suite.id` is retained regardless: dropping a run can only mask a failure, so unknown data fails toward blocking.

**Consequence for polling:** a check that failed and was re-run stops blocking the moment the newer run lands — no rebase or new push required. If tooling still reports a failure GitHub's merge box shows as green, suspect the fetch bypassed the helper, not the dedup rule.

## Required status checks — all paths (issue #1361)

**Authoritative source:** `.claude/scripts/merge-gate.sh` (required-context block) — this section is prose explanation.

The gate used to aggregate whatever check-runs existed on HEAD and read the absence of failures as a pass. Nothing asked which checks were *supposed* to report. On 2026-08-26 two required workflows ended in `startup_failure` with zero jobs, so they created no check-runs at all; the four surviving non-required checks were green and every layer said merge (`ci_status: 4/4 passed`, `met: true`, `missing: []`). The failure mode inverts the gate — **the less CI reports, the cleaner the PR looks**, and a total CI outage produces the most confident green.

`merge-gate.sh` now reads branch protection's required contexts for the PR's base branch and asserts each **by name** against HEAD:

- **Present** — a deduped check-run *or* a legacy commit status of that exact name. Absent is `unsatisfied`, never vacuously passing.
- **Complete, and ended `success`, `neutral`, or `skipped`** — a run that has not finished is not a pass, and neither is any other conclusion (issue #1846). This is GitHub's own satisfaction rule, written as a **whitelist** so a conclusion nobody has listed fails closed. `cancelled` is therefore **unsatisfied** for a required context (state `cancelled`), as are `failure`, `timed_out`, `action_required`, `startup_failure`, `stale`, and a completed run with no conclusion (state `none`). `cancelled` stays non-blocking only for checks that are **not** required — see below.
- **Consumes the deduped list (#675)**, so a superseded failure never marks a context failed. Two same-named runs in one suite are matched together — still-point publishes a `build` from TestFlight and a `build` from Web Build, both GitHub Actions, both in one suite — and the skipped leg does not veto its successful sibling.
- Reported as `required_contexts` on every result: `source`, `base`, `contexts`, `unsatisfied[{context, state}]`, `error`.

**Cancelled: required versus not (issue #1846).** On sales-kit PR 319 (2026-10-05) the required `install` job was cancelled when GitHub could not acquire a hosted runner, which skipped its five dependents; the old blacklist scored all of it as passing and the gate answered `met: true` while GitHub said `BLOCKED`. The two classifiers now differ on purpose:

| Check | `cancelled` | Why |
|---|---|---|
| Branch-protection **required** context (`merge-gate.sh`) | **Unsatisfied** | GitHub does not accept it; a required check that never reached a verdict is not a pass. |
| Any other check (`ci-status.sh`, the `ci_status` count) | Non-blocking | A superseded or concurrency-cancelled optional run is noise (issues #211, #1361; `cr-github-review.md` CI health check). |

`ci-status.sh` has no notion of required contexts, so its `passing` count still includes a cancelled required check; **do not read `ci_status` as "every required check passed"** — the `required_contexts` block and `missing[]` are the verdict. `ci-status.sh` itself now also fails closed on a completed run whose conclusion is missing or unrecognized (it counts as blocking), so a value GitHub adds later cannot pass silently in either place.

**`BLOCKED` stays a diagnostic.** `merge-gate.sh` reports `merge_state: BLOCKED` but adds no `missing[]` entry for it (only `BEHIND`, `DIRTY`, `UNKNOWN` and `CONFLICTING` do), because `BLOCKED` also covers required reviews and code-owner bots that the gate evaluates through their own paths. `/wrap` Step 2.4 (which Phase C runs) already stops on any state other than `CLEAN` or a verified clean `BEHIND`, so a consumer must never read `BLOCKED` beside `met: true` as permission to merge. A cancelled required check now appears in `missing[]` by name regardless.

Nothing re-runs a cancelled required job automatically: `/fixpr` fires on blocking conclusions only, so the gate now reports the PR unmet and it waits for a human re-run.

**Resolution order and degraded mode.** The protection endpoint (`branches/{base}/protection/required_status_checks`) needs admin access, so a collaborator token gets 403 there — but the branch object's own `.protection.required_status_checks` carries the same list and is readable by anyone with repo read, so it is the fallback (`source: branch_object`). `.protected` on that object is what separates "unprotected" from "unreadable", a distinction no HTTP status makes reliably. An unprotected base, or protection with no required checks, yields `source: none` and **exactly the pre-#1361 behaviour**. Only when *both* reads fail does the gate report `source: unavailable` — and that **blocks**, because a required check that never reported is indistinguishable from no requirement. Degraded means say so, not score clean. `--allow-unverified-required-checks` is the explicit per-PR user override covering **only** the unreadable-list case; a list that *was* read and contains an absent context stays blocking with or without it.

## Stale-approval guard — all review paths (issue #836)

**Authoritative source:** `.claude/scripts/merge-gate.sh` (`LAST_COMMIT_TS` comparison logic) — this section is prose explanation of the mechanism and its scope.

GitHub retargets a review's `commit_id` to the new HEAD SHA after a force-push (when diff context persists), but `submitted_at` is never changed. An approval submitted _before_ the force-push therefore shows `commit_id == HEAD` with a `submitted_at` that predates the HEAD commit's `committer.date`. `merge-gate.sh` rejects such approvals even when `commit_id` matches, using `LAST_COMMIT_TS` (HEAD committer date, already fetched for the Greptile freshness gate). Applies to: CR/CodeAnt `APPROVED` reviews, CodeAnt clean check-run `completed_at`, and BugBot reviews. Guard is disabled when `LAST_COMMIT_TS` is empty (API failure). Distinct `missing[]` reason: "predates the HEAD commit (force-push retargeting) — re-review required".

## CR path

Applies when neither BugBot nor Greptile was triggered (`merge-gate.sh` reviewer `cr`).

- **Gate:** at least one of **CodeRabbit** (`coderabbitai[bot]`) or **CodeAnt** (`codeant-ai[bot]`) with `state: "APPROVED"` and `commit_id == current HEAD SHA`. Either bot satisfies the primary review; you do not need both when only one reviewed.
- **Routing (live scan):** CodeAnt or CodeRabbit in PR history → CR path; cursor-only → BugBot (`merge-gate.sh`, `reviewer-of.sh`).
- **SHA freshness:** stale approvals do not count (wrong `commit_id`); re-trigger `@coderabbitai full review` or `@codeant-ai review` for the bot that must refresh, subject to the rate cap, and keep polling.
- **Retraction:** a newer same-SHA `CHANGES_REQUESTED` from the **same** bot retracts that bot's earlier `APPROVED` until findings are fixed, pushed, and re-approved (same rule as legacy CR-only, evaluated per bot).
- **Stale bot `CHANGES_REQUESTED`:** A bot review with `state: CHANGES_REQUESTED` but `commit_id` **not** equal to the current PR head is obsolete after you push fixes. **`/fixpr` dismisses these** via `.claude/scripts/dismiss-stale-bot-changes.sh` after every push (bots only — never humans). If `merge-gate.sh` or GitHub still shows `reviewDecision: CHANGES_REQUESTED` because of leftover bot reviews on old SHAs, **dismiss those reviews** (automation or GitHub UI) rather than treating it as a human change request. Human-authored `CHANGES_REQUESTED` on the current HEAD still blocks until addressed or withdrawn by that reviewer.
- CodeAnt or CodeRabbit in PR history routes to the CR path. Cursor-only history routes to BugBot (`reviewer-of.sh`). A hollow approval carries no substantive footprint, predates the bot's run, follows a capability failure, or names another SHA. Check `review_evidence` and the CodeAnt exceptions below.
- **Not approvals:**
  - The "Actions performed — Full review triggered" ack comment (review started, not finished).
  - "0 unresolved threads right now" without an APPROVED review on the current SHA.
  - Absence of findings in the first N minutes after triggering (CR can run slowly or time out).
  - CR check-run `status: "completed"` without an accompanying APPROVED review object on the current SHA.
- **Re-trigger policy:** after 12 min without approval, re-trigger `@coderabbitai full review` up to 2 times on the same SHA, capped at 2 explicit triggers/PR/hour. Rate-limit signals override the timeout. After the free retries, follow the escalation gate in `cr-github-review.md`. Paid review requires owner approval in chat.

## CodeAnt on the CR path

`codeant-ai[bot]`; parallel to CR — see `cr-github-review.md`.

A CodeAnt subscription or author-license refusal alone does not block the gate.

- **Applies** when CodeAnt has review/comment on current HEAD **or** a CodeAnt check-run on that commit.
- **Clean:** `APPROVED` on HEAD **or** completed CodeAnt check with `conclusion: success` — read from the deduped list, so a superseded CodeAnt success no longer counts as clean when a newer CodeAnt run failed (#675).
- **Retraction:** `CHANGES_REQUESTED` blocks only if newer than latest clean signal on that SHA. Threads: Step 1c in `cr-merge-gate.md`.
- **Pre-analysis approval stubs (issue #1365):** CodeAnt can post `APPROVED` before its own run on that commit starts. `review-substance.sh` reads CodeAnt's structured Review Status payload and disqualifies such an approval as `pre_run_approval` — mechanism, run-row selection (#1419) and the PR #676 / #1378 traces: `review-substance-evidence.md` §Structured run markers and `run_marker_head` selection.
- **Redemption by a completed clean run (issue #1432):** a `pre_run_approval` is redeemed only when the same reviewer's run on the same SHA reaches `done: true` with zero live findings from that run — the only clean-pass shape on some repos (PR #696), and re-triggering cannot help because `submitted_at` is frozen (#876). The rule, per-run scoping of inline (#1632) and review-state (#1736) findings, the optional `resolved_comment_ids` input, what never redeems, and visibility: `review-substance-evidence.md` §`redeemed_by_clean_run` — the one exception.
- **CR-path stuck state (issue #1736):** where CodeRabbit is comment-only (no `APPROVED` anywhere on the PR) and CodeAnt's only approval on HEAD is a pre-run stub its own **completed** run did not redeem (`review_evidence.pre_run_stuck`), no reviewer on this path can ever approve the SHA. With zero unresolved threads, no incomplete or blocking non-reviewer check-run, and CodeRabbit's latest HEAD review past the 720 s window, `escalate-review.sh` stops emitting `polling_cr` and falls through to the BugBot → Greptile chain. Every unreadable term reads as not stuck. A fresh `@codeant-ai review` re-run can still redeem in parallel. **Declined — a clean CodeAnt re-run check-run as the CodeAnt signal (proposal 3):** a `success` check-run says the run finished, not that it found nothing, and accepting it would let a check-run stand in for an `APPROVED` on every PR. The run-marker redemption already covers the clean-re-run case with the reviewer's own per-commit record and the same thread-resolution rule.

## BugBot path

CR failed, BugBot responded, Greptile never triggered — sticky; see `bugbot.md`.

- A clean BugBot pass on the current HEAD SHA satisfies the gate. Two accepted shapes (issue #844):
  1. A `cursor[bot]` review object on HEAD with no `CHANGES_REQUESTED` and no fresh inline findings.
  2. A completed `Cursor Bugbot` check-run with `conclusion: "success"` on HEAD **published by the Cursor app** (`app.slug == "cursor"`, app id `1210556`), no failure-phrase `cursor[bot]` comment postdating the HEAD commit, and `completed_at`/`started_at` postdating the HEAD commit — the "silent pass" shape where BugBot found nothing and posted no review object. A same-named run from any other publisher does **not** satisfy this shape.
- **Silent-pass failure-phrase filter (issue #844):** `merge-gate.sh` only counts failure-phrase cursor[bot] comments whose `created_at` is after `LAST_COMMIT_TS`. Comments predating the HEAD commit are stale and cannot block a fresh success check-run. When `LAST_COMMIT_TS` is unknown, all failure-phrase comments are conservatively counted; when a comment has no `created_at`, it is also conservatively counted (fail-closed).
- **Silent-pass timestamp fail-closed:** when `LAST_COMMIT_TS` is known but the check-run has no `completed_at` or `started_at`, `merge-gate.sh` treats it as unverifiable and blocks (mirrors the CodeAnt supplemental gate).
- **Silent-pass publisher fail-closed (issue `#962`):** a check *name* identifies a check, never a publisher — any GitHub App may publish a run called `Cursor Bugbot`. `merge-gate.sh` therefore requires `app.slug == "cursor"` on the success check-run, and blocks with its own `missing[]` reason (`was not published by the Cursor app …`) when the slug is foreign, empty, or absent — checked ahead of the freshness checks, since an unattributable run is not worth dating. This fails **closed**, the opposite of the same identity check in `escalate-review.sh` (issue `#956`): there an unverifiable publisher costs one duplicate `@cursor review`, here it would satisfy the merge gate outright. Shape 1 is unaffected — it keys on `.user.login == "cursor[bot]"`, already an identity match.
- After fixing BugBot findings, CI posts `@cursor review` on that push **only when `CURSOR_REVIEW_PAT` is set** (`bugbot.md`); without the secret that job greens while posting nothing, so the trigger must come from `/fixpr` or by hand. If BugBot still hasn't completed after polling, post `@cursor review` again — duplicates are acceptable, unless BugBot already refused this HEAD for spend, which no nudge clears (see `bugbot.md`).
- Stay on BugBot — do not switch back to CR. The sticky pointer in `session-state.json` remains `bugbot` for the life of the PR.
- **Exception (issue #865):** a fresh CodeRabbit or CodeAnt `APPROVED` on the current HEAD SHA satisfies the gate even when `reviewer == bugbot`. `merge-gate.sh` sets `CR_PATH_APPROVED_ON_HEAD=true` (in the shared pre-case block) when `CR_APPROVAL_VALID || CA_APPROVAL_VALID`, and the `bugbot)` branch checks this flag before running any BugBot-specific checks. All freshness (#836), retraction (#893), and substance (#875/#876) guards that apply to the CR path also apply here — the same code paths are reused, not a weaker copy. Rationale: the sticky rule prevents gaming (switching to a friendlier reviewer), but a genuine APPROVED on the exact HEAD SHA is an independent verifiable signal that stands on its own regardless of which reviewer the PR is currently assigned to.

## Greptile path

Greptile was triggered at any point — both CR and BugBot failed — sticky assignment, see `greptile.md`.

- **Detection channel:** Greptile posts via **issue comments** (`issues/{N}/comments`), not formal PR review objects (`pulls/{N}/reviews`). `merge-gate.sh` detects a clean pass from the latest fresh `greptile-apps[bot]` issue comment whose **`Last reviewed commit` footer names the current HEAD SHA**, plus zero `greptile-apps[bot]` inline diff comments on the PR and zero P0 badges in the round. Formal review objects are kept as a supplemental fallback signal. (Issue #723 — observed live on PR #721 where the script missed a clean pass because it only checked the formal-review endpoint.)
- **Footer SHA, not the 👍 (issue #1390):** #723 keyed the clean pass on a 👍 reaction carried by the *bot's* comment. Greptile reacts to the comment it is replying to — the `@greptileai` trigger, authored by whoever asked — so on a genuinely clean pass the bot comment sits at `+1: 0` and that detection could never fire (measured on PR #1379: trigger `+1: 1`, bot summary `+1: 0`). The footer Greptile appends — `Reviews (N): Last reviewed commit: [<title>](<repo>/commit/<40-char SHA>)` — is also better evidence than any reaction: it is *checkable against HEAD* rather than merely present, and it survives the vendor moving its reactions again. The bot-comment 👍 is retained as a supplemental OR, so a reaction that does land there still counts — but only where the footer does not contradict HEAD (below), never as a way around it. The full 40-character SHA is compared (never the short form, which any commit sharing the prefix would satisfy), and the pattern is anchored on the marker and confined to its line, so an unrelated commit link in the body cannot pose as the footer.
- **A footer that contradicts HEAD blocks (issue #1390):** a summary can be fresh by timestamp and still report on an older commit — Greptile edits its summary in place (#748), so `updated_at` moves before the new round finishes. Timestamp freshness is therefore not evidence about HEAD, the same lesson #836/#876 taught on the CR path, while the footer states outright which commit was read. When it names a commit other than HEAD, the fresh path has no verdict on HEAD to give: the gate blocks with `latest Greptile summary reviewed <sha>, not HEAD <sha>` and polling continues for the re-review. Only a footer that *disagrees* blocks — a summary with no footer makes no claim and is treated exactly as it was before this fix, so older comments and any future format change fail open, not closed.

  **The contradiction vetoes the supplemental 👍, not just the footer check.** The reaction is OR'd with the footer-on-HEAD test, so evaluating them as peers would let any 👍 mark a stale summary clean, skip the severity path entirely, and leave this guard unreachable in exactly the case it exists for. A 👍 on a Greptile comment is a routine workflow artifact — `greptile.md` makes 👍/👎 the bot's only learning channel — so that is a live path, not a hypothetical one. `merge-gate.sh` therefore computes `G_FOOTER_CONTRADICTS` once and requires it false before either signal can produce a clean pass; the same flag drives the blocking message, so the two sites cannot drift. (CodeAnt, PR #1454.)
- **Freshness and fix-only reuse (issue #1000):** fresh signals still use the post-HEAD-push comment/review/inline path. When a later fix-only push has no fresh Greptile signal, the gate may reuse the latest completed review round's zero-P0 verdict only when every Greptile inline finding retained in that round has a PR-author reply naming the current HEAD; `reply-thread.sh` preserves the finding ID in a canonical hidden marker when GitHub requires a PR-level fallback. A completed round with no inline findings has no per-finding provenance to supply and is reusable under the workflow's fix-only-push contract; an unknown PR author cannot authenticate either reuse shape. The durable round boundary is the latest exact `@greptileai` command posted by the PR author; prose mentions, bot text, and collaborator comments cannot create a boundary, and a comment edited into the exact command starts its boundary at `updated_at`. If the PR author login is unavailable, the latest exact command from any account is used only as a conservative boundary so an unanswered trigger cannot disappear; it is not authenticated as the author's trigger. Greptile evidence must follow the latest trusted or conservative trigger, including on the fresh path. All Greptile timestamp ordering strips one trailing UTC suffix (`Z`, `+00:00`, or `+0000`) before comparing, matching the gate's canonical timestamp rule. An unanswered latest trigger fails closed. Legacy history without a retained trigger is scanned conservatively in full.
- Severity-gated: merge-ready when ANY of these hold:
  1. **Clean review:** fresh `greptile-apps[bot]` issue comment whose `Last reviewed commit` footer names HEAD (or, supplementally, carries a 👍 while no footer contradicts HEAD) AND zero inline diff comments.
  2. **No P0 findings:** only P1/P2 findings present — fix all of them, push, reply to every finding with the current HEAD, and resolve the threads; no re-review required. That reply provenance lets the latest completed trigger-delimited zero-P0 round satisfy reviewer evidence even though it predates HEAD.
  3. **P0 fixed + re-review clean:** P0 findings were present, fixed, and a re-triggered `@greptileai` review came back clean.
- A latest completed round containing any formal P0 badge is never reusable after a push; it requires a later triggered clean review. Complete absence of Greptile review history never satisfies the gate. Current-head authorship, CI, unresolved-thread, merge-state, and mergeability gates remain universal.
- Stay on Greptile — do not switch back to CR or BugBot. Ignore any late CR/BugBot reviews.
- Max 3 Greptile reviews per PR (initial + up to 2 P0 re-reviews). At 3 with persistent P0, self-review and report blocker.

## All three down

Self-review for risk reduction only. A clean self-review does NOT satisfy the gate; report the blocker.

## No-review override — all review paths (issue #1899)

When no reviewer bot has a verdict on HEAD after the window (default 10 min), `merge-gate.sh` waives the reviewer-coverage reasons of whichever path owns the PR (`path: no-review-override`); every hard stop still blocks. Mechanism: `.claude/reference/no-review-override.md`.
