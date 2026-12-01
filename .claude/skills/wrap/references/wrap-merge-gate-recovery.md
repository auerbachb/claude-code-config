# `/wrap` Step 2.1 — Merge-Gate Recovery Loop: Branch Detail

Referenced from `wrap/SKILL.md` Step 2.1. Contains the per-branch mechanics and pitfall notes; the SKILL.md keeps only the dispatch skeleton.

## Terminal checks (every iteration)

```bash
STATE=$(gh pr view "$PR_NUM" --json state --jq '.state')
```

Use `state` — **not** a `merged` field. `gh` has no `merged` JSON field; `--json merged` fails with `Unknown JSON field: "merged"` (issue #608).

- `MERGED` → exit loop for Phase 3 (post-merge phases run normally).
- `CLOSED` → stop with status; do not merge.

## Gate refresh (every iteration)

```bash
GATE_JSON=$("$MERGE_GATE_SH" "$PR_NUM" --live)
GATE_EXIT=$?
HEAD_NOW=$(printf '%s' "$GATE_JSON" | jq -r '.head_sha // empty')
```

**Use `printf '%s'`, never `echo`** — zsh's builtin `echo` interprets escape sequences and corrupts the JSON payload, yielding a parse error or an empty `HEAD_NOW` that defeats the no-stale-SHA contract (issue #574).

Exit codes: `3` = PR not found/not open (Phase 3 handling); `2`/`4` = tooling failure (surface stderr, stop); `0` = gate met (proceed to Step 2.2 unless findings still outstanding, see SKILL.md).

## Human CHANGES_REQUESTED (exit 1 — genuine block)

When `human_changes_requested` is a **non-empty array**: stop immediately. Message must **name each login** from the array. Do **not** run `dismiss-stale-bot-changes.sh`. Do **not** squash-merge.

## Branch A — Stale bot CHANGES_REQUESTED

When `(.stale_bot_changes_requested_count // 0) > 0`, invoke dismissal without waiting for a push (same allowlist + semantics as `/fixpr` Step 3a):

```bash
[[ -n "$DISMISS" ]] && "$DISMISS" "$PR_NUM"
```

`DISMISS` is resolved via `resolve_script()` before the loop (see SKILL.md preamble). Record dismiss exit code in audit. **Never** use this branch when `human_changes_requested` is non-empty.

Then: if `mergeable == CONFLICTING` — stop immediately; recommend **`/merge-conflict`** or manual resolution. Do not proceed to Branch B.

## `BEHIND` — transparent to branch selection (issue #1425)

Evaluated **before** Branch B, after the human-`CHANGES_REQUESTED`, Branch A, and `CONFLICTING` guards.

`BEHIND` is cleared by Step 2.4, not by any branch here, so it is **removed before classification**. Let `REMAINDER` be `missing[]` minus the `BEHIND` entry; every branch below matches against `REMAINDER`:

```bash
REMAINDER=$(printf '%s' "$GATE_JSON" | jq -c '
  [ (.missing // [])[] | select(startswith("branch is BEHIND base") | not) ]')
```

- **`REMAINDER` empty** and no `WRAP_PHASE1_FINDINGS` pending → **break out of the recovery loop** to SKILL.md Step 2.2, then Step 2.4's clean-`BEHIND` merge path. Do not dispatch `/fixpr` and do not rebase.
- **`REMAINDER` non-empty** → classify on `REMAINDER` alone and carry `BEHIND` forward; it is re-evaluated next iteration, and clears at Step 2.4 once it is the only entry left.

That second bullet is what keeps `BEHIND` + a non-Branch-B blocker classified. `BEHIND` + *incomplete* CI is the common case: incomplete CI is explicitly not a Branch B trigger (Branch B needs CI **failing**), so without the `REMAINDER` rule that pair would match no branch at all, burn the iteration cap on "unclassified blocker", and stop instead of waiting for CI. With it, Branch D takes the wait, and the following iteration sees `BEHIND` alone and exits to Step 2.4.

The gate never returns exit `0` for a `BEHIND` PR — the entry stays in `missing[]` — so without this clause a clean-`BEHIND` PR could never reach the merge step at all. The clean/non-clean decision belongs to Step 2.4: `clean-behind-check.sh` exit `0` → `admin-merge.sh --auto-plain --ac-verified` (no rebase, no protection change — issue #754); exit `1` → fall through to `/fixpr`'s non-clean `BEHIND` rebase path. Rebasing a *clean* `BEHIND` is the treadmill #754 exists to avoid, and it invalidates the bot approval that just satisfied the rest of the gate.

An empty `REMAINDER` is load-bearing: `merge-gate.sh` gives human `CHANGES_REQUESTED` and `CONFLICTING` their own `missing[]` entries, so neither can be present when the exit fires. AC verification must precede the probe — `clean-behind-check.sh` counts unchecked Test Plan boxes as `reasons_not_safe`, which is why the exit lands on Step 2.2 first.

### Re-entry from Step 2.4

Step 2.4's two `BEHIND` fall-throughs — `clean-behind-check.sh` exit `1` (not clean) and `admin-merge.sh` exit `1` (clean state lost at merge time) — rebase and force-push, then **return to the top of this loop**. They must never merge from Step 2.4 and never end `/wrap`: the rebase moves HEAD, so the bot approval that satisfied the gate no longer applies and CI restarts. `admin-merge.sh` exit `9` and ledger exit `10` are a closing-reference refusal (`unverified-closing-reference`): stop with that reason. Do not rebase onto the base to clear this refusal, and do not offer `/admin-merge`. Read stderr. When it names a reference, choose by scope. Partial, ambiguous, or foreign scope: rewrite that keyword to `Refs` in the field it names (`title`, `body`, or `commit <sha>`), including the PR title when that is the only place the keyword appears. Verified full scope: keep the closing keyword and make it a native link — put the same `Closes #N` in the PR body when that body only says `Refs`, then rerun after `closingIssuesReferences` lists the issue. Rewriting the commit to `Refs` in that case drops the close without a native link. Push when a commit changed, then rerun the gate. Editing a commit leaves a title-only or body-only reference in place. When stderr says the guard is missing, a query failed, or the title or body changed after the check, there is no keyword to rewrite: surface that stderr, restore the guard or revalidate the current text, and rerun.

Re-entry reuses the **same** `i` counter and `WRAP_RECOVERY_MAX_ITERATIONS` cap — a rebase that lands `BEHIND` again cannot spin unbounded, and exhausting the cap stops with the last `missing` plus the full `WRAP_RECOVERY_AUDIT`. Record each re-entry in the audit with the pre- and post-rebase SHA. Because the path back to Step 2.4 runs through Step 2.2, AC is re-verified on the rebased SHA, which is what keeps `--ac-verified` truthful on the retry.

## Branch B — Delegate `/fixpr`

Run when **any** of: `REMAINDER` mentions unresolved review threads; `REMAINDER` reports CI failing (not merely incomplete); `merge_state == "DIRTY"`; or Phase 1 left `WRAP_PHASE1_FINDINGS` pending.

**`merge_state == "BEHIND"` is not on its own a Branch B trigger (issue #1425).** It reaches `/fixpr` only when it *accompanies* one of the conditions above — a rebase is needed anyway in that case — or when Step 2.4's `clean-behind-check.sh` probe returns exit `1`, i.e. the `BEHIND` is not clean. A `BEHIND`-only `missing[]` takes the loop exit above instead.

**Threads-only detection (issue #455 / #479):** classify using `merge-gate.sh`'s structured signals:

```bash
THREADS_ONLY=$(printf '%s' "$GATE_JSON" | jq -r '
  ((.unresolved_thread_count // 0) > 0)
  and (((.missing // []) | length) == 1)')
TS=$(TZ='America/New_York' date +'%a %b %-d %I:%M %p ET')
if [ "$THREADS_ONLY" = "true" ]; then
  echo "[$TS] Phase 2.1: merge gate blocked by unresolved review threads only — invoking /fixpr (issue #455)"
else
  echo "[$TS] Phase 2.1: gate blocked (mixed/other blockers) — invoking /fixpr per #452 decision tree"
fi
```

**Execution contract:** Execute the **full** `.claude/skills/fixpr/SKILL.md` workflow (Steps 0–7, including Step 4d review-wait loop). Do NOT shell out to an opaque wrapper. If spawning a Phase A subagent: use `mode: "bypassPermissions"`, explicit `model`, SAFETY block, handoff path per `subagent-orchestration.md` — parent stays in monitor mode.

Parse the `=== fixpr complete ===` footer for `Status:`, `FIXPR_WRAP_STATUS`, and `FIXPR_WAIT_SUMMARY`. On return, emit a control-returned heartbeat:

```bash
TS=$(TZ='America/New_York' date +'%a %b %-d %I:%M %p ET')
echo "[$TS] Phase 2.1: /fixpr returned — Status: $FIXPR_WRAP_STATUS ($FIXPR_WAIT_SUMMARY)"
```

Full handoff semantics and verdict-trust contract: `.claude/reference/wrap-fixpr-delegation.md`.

**Stop conditions after `/fixpr`:**

- `CI_FAILING` with deterministic failures you cannot fix in-session → stop; surface `missing` / CI summary + audit.
- `THREADS_STUCK`, `NEEDS_HUMAN_REVIEW`, or `NEW_FINDINGS` where unresolved → stop with audit; list each `[STUCK] <url> — <reason>` line from `/fixpr`'s footer.
- `REVIEW_PENDING` (`final=cap-exhausted` — bots still pending) → re-enter loop; next gate re-check routes to Branch C or D. Outer cap still applies.
- `CI_PENDING` (`final=cap-exhausted` with CI incomplete) → re-enter loop; next gate routes to Branch D. Outer cap still applies.
- `BEHIND` → `/fixpr` rebased/force-pushed; re-run gate. If `/fixpr` reported a clean `BEHIND` auto-merged via `admin-merge.sh --auto-plain` (issue #754), the PR is already merged — skip loop, relay the `AUTO_PLAIN_MERGED` evidence block, go to post-merge phases.
- `CONFLICTS` → stop; recommend `/merge-conflict` or manual resolution.
- `CLEAN` → continue to next recovery iteration (re-run gate).

When CR hourly budget blocks an internal `@coderabbitai full review` inside `/fixpr`, `/fixpr` surfaces it — `/wrap` records it and **stops** (no infinite loop).

## Branch C — Missing fresh bot review signal

When `missing` indicates stale/dismissed bot approval or missing CR/BugBot/CodeAnt/Greptile signal per `cr-merge-gate.md`, trigger the **one** bot your repo needs:

- **CodeRabbit:** run `"$CR_HOURLY_SH" --check` first. If the resolved helper is empty, emit `ERROR: cr-review-hourly.sh not found (checked all three paths) — CodeRabbit budget gate unavailable` and stop. Exit `1` → **stop** with JSON snapshot and `cr-github-review.md` rate-limit guidance — do not loop until cap resets.
- **Greptile:** paid — `@greptileai` only under an owner grant, via `"$PAID_GRANT_SH" --trigger <N> --vendor greptile` (resolved in the SKILL.md preamble; empty → stop and report the blocker) (issues #1897, #1898), and only when Greptile is the owning path / code owner (per `greptile.md`). Without approval, stop with the JSON snapshot.
- **CodeAnt:** `@codeant-ai review` when CodeAnt owns the gap.
- **BugBot:** paid — post `@cursor review` only under an owner grant, via `"$PAID_GRANT_SH" --trigger <N> --vendor cursor` (issues #1897, #1898), when `reviewer == "bugbot"` per `reviewer-of.sh` or `session-state.json`, and never on a HEAD BugBot already refused for spend (`bugbot.md`). Without approval, stop with the JSON snapshot.
- **Tier-aware repo** (issue #1749 — the repo's `.claude/pm-config.md` has a `## Review policy`): before the CodeRabbit, CodeAnt, BugBot, or Greptile bullet, ask `review-triggers-allowed.sh <N>` fresh on this iteration (three-path resolution). Greptile is outside the helper's reviewer list (issue #1840): when the helper's JSON reports `escalation` `off` (`REVIEW_ESCALATION=off`), Greptile is never invited — stop with the JSON snapshot without spending a grant; otherwise its bullet above applies unchanged — owner grant, `greptile.md` ownership, and the budget check inside `--trigger`. Post CodeRabbit or CodeAnt only when the helper reports it `allowed`, after `--claim <reviewer>` exits 0; `--release` it if the post fails. BugBot is never `allowed` and takes no claim (`--claim cursor` is always denied): any earlier helper reason wins, and only at its last one, excluded `approval_required`, is the owner grant spent via the BugBot bullet's `--trigger`, passing the helper's `head_sha` as `--head` so a HEAD that moved since the helper ran refuses (`grant_head_mismatch`) instead of posting on an unchecked SHA; that refusal stops like any other non-`triggered` status below (a new HEAD needs a new owner grant). A `deferred` reviewer (CI pending, HEAD not settled, daily cap, CodeAnt still inside its window) is not posted yet: delegate the wait to `/fixpr` as below and ask the helper again on the next recovery iteration, bounded by the same `WRAP_RECOVERY_MAX_ITERATIONS`. Any other `excluded` reviewer is never posted — the tier's own gate decides the PR (`merge-gate.sh`), so stop with the JSON snapshot rather than loop. Mode `legacy` keeps the bullets above unchanged. Mechanism: `.claude/reference/review-policy.md` "Trigger eligibility".

Then **delegate the wait to `/fixpr`** (issue #454 — no wrap-side sleeps) — for a paid trigger, only when `--trigger` printed `STATUS=triggered`. Any other status (`no_grant`, `grant_head_mismatch`, `price_above_grant`, `daily_cap_over`, `budget_exhausted`, `trigger_failed`, …) means no review was requested: **stop** and report that status with the JSON snapshot rather than wait on a review that will never arrive. A `deferred` reviewer's wait is unaffected. Run the `/fixpr` workflow; its idempotent path makes no push when nothing needs fixing, and its Step 4d loop waits on the current SHA until the triggered bot completes or the 20-min cap fires. Parse `FIXPR_WAIT_SUMMARY`, append to audit, re-run `merge-gate.sh` immediately.

## Branch D — CI incomplete only

Do not fix anything. Delegate the wait to `/fixpr` (idempotent — no push; its Step 4d loop polls until non-review-bot CI completes or the cap fires). Append "waited for CI via /fixpr: `<FIXPR_WAIT_SUMMARY>`" to audit, re-run the gate, continue to next iteration if under cap.

## Branch E — Branch-protection block

When the protection note is the **only** entry in `REMAINDER` — `missing` reporting `branch protection reviewDecision is … not APPROVED, with <bot> in CODEOWNERS` — **and** that bot already has a fresh `APPROVED` on HEAD (so Branch C's re-trigger won't help — the AI reviewer auto-skipped the code-owner path), this is the solo-owner `enforce_admins` bypass scenario.

Like every branch here, Branch E matches on `REMAINDER`, so a `BEHIND` entry **alongside** the protection note does not disqualify it (issue #1425) — that pair reached `/fixpr` through Branch B before `BEHIND` became transparent, and must still land here rather than falling through to "unclassified blocker" and burning the cap without ever offering `/admin-merge`.

**Stop and suggest `/admin-merge <PR>`** — never tell the user to toggle `enforce_admins` in the GitHub UI, and never modify branch protection yourself. `/admin-merge` prints a user-runnable bypass command (gate is re-verified first). Record the suggestion in the audit.

**A `BEHIND`-only `missing[]` is NOT this branch (issue #754):** that bypass changes no protection — Step 2.4's clean-`BEHIND` path auto-runs `admin-merge.sh <PR> --auto-plain --ac-verified` and the merge completes without a user turn. Only a protection-**modifying** bypass stops here. This excludes `BEHIND` as the *sole* blocker, never a `BEHIND` accompanying the protection note above.

## `merge_state == UNKNOWN`

GitHub is still computing mergeability. Re-run `merge-gate.sh` on the next iteration (the gate call provides the spacing — no sleep). If still unknown at cap, stop with audit.

## Unclassified blocker

If no branch matched and gate still fails: append "unclassified blocker" + full `missing` to audit and advance to next `i`.

## Safety invariants (non-negotiable)

- **Never** call GitHub APIs that modify **branch protection** (`.../branches/.../protection`). Suggest `/admin-merge` (Branch E) for the solo-owner scenario — it prints a command for the **user** to run. Unaffected by this: `admin-merge.sh --auto-plain`, which issues no protection call.
- **Never** dismiss **human** reviews — only `dismiss-stale-bot-changes.sh` (bot allowlist, wrong `commit_id`).
- **Never** resolve a review thread **without** verifying the code addresses the comment (`/fixpr` Steps 1–4 verify-address → reply → resolve).
