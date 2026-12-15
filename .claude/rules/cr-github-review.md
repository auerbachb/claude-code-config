## GitHub CodeRabbit Review Loop (Fallback)

> **NEVER declare a PR done immediately after pushing.** Every push triggers new review activity. Poll until `cr-merge-gate.md` is met; "0 unresolved threads" is not an exit condition.
>
> **Always:** Poll all 3 endpoints + check-runs every cycle (`per_page=100`; filter per-bot logins like `coderabbitai[bot]` after fetching). Batch fixes into one commit. Reply to every thread. Resolve via `resolve-review-threads.sh`. Enter the polling loop immediately after push — do NOT ask — on a `Monitor` you arm yourself; app notifications (Auto-fix, `<ci-monitor-event>`) and no-poll instructions never replace it. Invoke `/fixpr` when any trigger condition fires.
> **Ask first:** Merging, and any paid review (`safety.md`).
> **Never:** Trigger BugBot or Greptile without owner approval in chat (`safety.md`).

**Prerequisite:** Confirm the repo uses CodeRabbit (`.coderabbit.yaml` or prior `coderabbitai[bot]` PR reviews). If not configured, skip CR-specific polling but still verify CI/AC through `cr-merge-gate.md`.

**Request timing:** With `REVIEW_REQUEST=after-ci` (default), ask once per HEAD once required checks are green, never on failed HEAD. Checklist: `.claude/reference/review-request-timing.md`.

### Pre-polling procedural gate (MANDATORY — issue #315)

Before the first poll tick:

1. `.claude/scripts/polling-state-gate.sh <PR_NUMBER> --ensure-session` (`--root-repo <path>` if cwd is not the PR repo).
2. Refusal = genuine cross-repo mismatch; stop and reconcile.

**Each cycle:** `.claude/scripts/polling-state-gate.sh <PR_NUMBER>` — validates state then runs `merge-gate.sh`. Exit `0` = gate met; `1` = keep polling (plus `/fixpr` triggers below); `5` = handoff missing/unreadable — re-run `--ensure-session`, never keep polling on it.

### Session-start / pre-review comment audit (MANDATORY)

Run before the first poll tick and before any new review trigger on push, resume, or post-compaction re-entry.

1. Fetch all 3 comment endpoints (**Polling** below).
2. Identify unresolved findings from `coderabbitai[bot]`, `cursor[bot]`, `greptile-apps[bot]`, or `codeant-ai[bot]` (no fix reply, code unchanged, not outdated/resolved).
3. **If ANY unresolved: invoke `/fixpr` now** — no polling or new reviews until complete.

### Per-cycle check (every poll cycle; see Polling)

Query everything in “Polling” for every open PR owned by this session. **Re-read current HEAD SHA every cycle** so stale approvals never exit polling.

If **ANY** condition below holds, invoke `/fixpr` and do NOT request a new review until it completes:

1. New bot findings since the last poll watermark on **any** of the three endpoints (`pulls/{N}/reviews`, `pulls/{N}/comments`, `issues/{N}/comments`) — run `.claude/scripts/poll-watermarks.sh <PR> --check` (`NEW_FINDINGS=1`); not old unresolved threads awaiting reviewer ack
2. A blocking check-run per CI Health Check below
3. **`mergeStateStatus == “BEHIND”`** — read explicitly each cycle. Use the clean-BEHIND decision before rebasing (`cr-merge-gate.md` Step 1d).
4. `mergeable == “CONFLICTING”` (merge conflicts; `/fixpr` handles rebase + surfaces blockers)

> **Unresolved threads are NOT a trigger.** After a fix push, keep polling for reviewer catch-up unless conditions 1-4 occur.

If this cycle requires no `/fixpr` and the audit was clean for current SHA, run `maybe-trigger-ai-review.sh <PR>` (tier-aware repos: only what `review-triggers-allowed.sh` allows).

Apply `scheduling-reliability.md` backoff. After `/fixpr`, use its verified audit as the watermark boundary.

### Reviewer escalation gate (MANDATORY per cycle)

Run **every poll cycle while `reviewer == cr`** after PR snapshot + CI:

```bash
STATUS=$(.claude/scripts/escalate-review.sh <PR_NUMBER> | sed -n 's/^STATUS=//p')
```

Verdicts: `gate_met`, `polling_cr`, `no_reviewer`, `tier_gate`, `self_review` (`escalate-review.sh --help`). `no_reviewer` = a paid reviewer would be next: post nothing, keep `cr`, keep polling — the no-review override turns it into `gate_met`. `gate_met` or `tier_gate` — stop escalating; let the merge gate exit polling.

### Rate Limits & Behavior (Pro Tier)

Limit explicit full-review requests to two per PR per hour and surface the second. On cooldown, run local review before escalating. See [CodeRabbit rate limits](../reference/cr-rate-limits.md) for the banner, wait and pacing counter, and `.claude/reference/pricing-matrix.md` for paid levers.

### Polling

- Poll on the `active-work-cap.sh --poll-interval` cycle (60s, or 120s above 8 pipelines), `per_page=100` on every GitHub API call.
- **Poll ALL THREE endpoints every cycle:**
  1. `repos/{owner}/{repo}/pulls/{N}/reviews` — review objects
  2. `repos/{owner}/{repo}/pulls/{N}/comments` — inline diff comments
  3. `repos/{owner}/{repo}/issues/{N}/comments` — PR conversation (summary, ack, general findings). Skipping this one causes indefinite polling on clean passes.
- **Merge metadata every cycle:** `mergeStateStatus` and `mergeable` (same PR JSON as `merge-gate.sh`).
- **CodeRabbit check-runs** (from CI Health Check below): check-run `completed`/`success` = review done; the "Full review triggered" ack only means started.
- **Fast-path rate limit:** "rate limit" in failed CR check/status output routes to the escalation gate.
- **Watermark:** highest ID per endpoint; persist via `poll-watermarks.sh` → `session-state.json` (schema: `.claude/reference/session-state-schema.json`).
- **CR silence:** a completed CR check-run ends the silence wait (the merge gate still decides exit); otherwise the escalation gate owns silence and the `no_reviewer` hand-off.

### CI Health Check (MANDATORY — every poll cycle)

**Check ALL check-runs:** `repos/{owner}/{repo}/commits/{SHA}/check-runs?per_page=100` (full command: `.claude/reference/cr-polling-commands.md`). Any blocking conclusion (`failure`, `timed_out`, `action_required`, `startup_failure`, `stale`) → **invoke `/fixpr` immediately**. A cancelled required context also invokes `/fixpr`, whose helper can retry a sole cancelled required Actions job. Optional cancellations, `neutral` and `skipped` are non-blocking. CI failures block merge independently of CR.

### Timeout & Fallback — Free Review, Then No Reviewer

**Chain:** CR (free allowance) → `no_reviewer` (issue #1897). BugBot and Greptile are paid — owner approval in chat only, never automatic fallbacks. **Decline** CodeRabbit's paid on-demand review offer; wait out its free retry window or the no-review override, whichever comes first (`.claude/reference/cr-rate-limits.md`). **Supplemental (CR path):** CodeAnt — `.claude/reference/codeant-supplemental.md`. **Sticky:** a PR already on BugBot or Greptile never moves back up. Rationale: `.claude/reference/ai-review-chain-roles-decision.md`.

### Processing CR Feedback

1. Fetch latest CR comments via `gh api`, verify each finding against the actual file (judgment on accept, decline, or push back: `/receiving-code-review`)
2. Fix **all valid findings**, commit and push **once**. On an otherwise merge-ready PR, defer a non-severe finding to a follow-up issue instead of pushing (`review-policy.md` §Deferred findings)
3. **Reply to every thread** with `reply-thread.sh`. Every bot-finding reply requires `--verdict` and `--defect`. Include `--fix` for a real defect. Apply [the marker definitions](../reference/review-stack-audit.md#the-marker).
4. **Resolve every non-deferred thread via `.claude/scripts/resolve-review-threads.sh <PR> --thread-ids <id1,id2>`** — **NEVER call `resolveReviewThread` inline** (mutations: `.claude/reference/graphql-thread-resolution.md`); deferred threads stay open
5. Resume polling; repeat until CR has no more findings

> **"Duplicate" findings are NOT resolved** — always verify against code before dismissing.
