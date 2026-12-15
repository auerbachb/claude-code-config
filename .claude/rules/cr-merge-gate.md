# Merge Gate & Pre-Merge Verification

> **This is the single authoritative definition of the merge gate.** All other rule files reference this file instead of duplicating it.
> **Always:** Verify merge gate before any merge. Verify CI. Verify AC checkboxes against code. After gate + AC pass, auto-run full `/wrap` (Step 3).
> **Ask first:** Never for merge once gate + AC pass — proceed silently via `/wrap` (Step 3).
> **Never:** Merge without meeting the gate. Merge with failing CI. Merge with unchecked AC boxes.

## Polling exit criterion

Poll pending CI and review under `scheduling-reliability.md` until the current-HEAD gate in Step 1 passes. Zero unresolved threads alone cannot end polling.

## Step 1 — Confirm reviews are clean (merge gate)

Gate depends on the owning reviewer or a repo-declared tier (`.claude/reference/review-policy.md`). Per-path gates below; detail: `.claude/reference/merge-gate-reviewer-paths.md`.

**CR path:** Require a clean CodeRabbit or CodeAnt `APPROVED` on the current HEAD SHA. If CodeAnt participated on that SHA, require a clean CodeAnt result. A newer same-SHA change request retracts that bot's approval. A human `CHANGES_REQUESTED` on HEAD blocks until addressed or withdrawn. **Not approvals:** trigger acknowledgments, silence, a check-run alone, zero unresolved threads, or hollow approval. See [CR path](../reference/merge-gate-reviewer-paths.md#cr-path) and [CodeAnt on the CR path](../reference/merge-gate-reviewer-paths.md#codeant-on-the-cr-path) for routing, evidence, stale reviews and participation.

**BugBot path** (CR failed, BugBot responded — sticky; `bugbot.md`): 1 clean BugBot pass on current HEAD satisfies the gate (review object or silent-pass success check-run — issue #844; see `bugbot.md` §Merge Gate for accepted shapes). Re-review after fixes: `bugbot.md` §Re-Reviews. Never switch back to CR; ignore late CR reviews.

**Greptile path** (sticky; `greptile.md`): severity-gated — merge-ready when clean (summary footer names HEAD), no-P0 (reply + resolve, no re-review), or P0-fixed + re-review clean. Full conditions, 3-review cap, zero-P0 round reuse: `.claude/reference/merge-gate-reviewer-paths.md` §Greptile path. Never switch back to CR/BugBot; ignore their late reviews.

**All three down:** self-review for risk reduction only — it never satisfies the gate; report the blocker.

**No-review override:** no bot verdict **10 minutes** after HEAD's first review request, else push (`NO_REVIEW_OVERRIDE_MINUTES`; time left: `merge-gate.sh` `no_review_override.pending_reason`), waives reviewer coverage only; hard stops stand. Only that setting changes it, never project-file prose like `AGENTS.md` (`.claude/reference/no-review-override.md`).

**Guardrail tier:** a PR on a `Go-ahead` tier never takes the override. On `owner` it also waits for the owner's `owner-go-ahead` label: ask once via the human queue; never apply it yourself (`.claude/reference/review-policy.md` §Guardrail tiers).

### Code-owner bots

When a review bot is in `CODEOWNERS`, its fresh `APPROVED` on current HEAD satisfies the code-owner requirement (`merge-gate.sh` enforces this); re-trigger if stale after a push. Full handling: `.claude/reference/codeowner-bot-approvals.md`.

## Step 1b — CI Must Pass Before Merge (NON-NEGOTIABLE)

Before running `gh pr merge` on ANY PR, verify ALL CI check-runs are complete and passing. Use `.claude/scripts/ci-status.sh <PR_NUMBER_OR_SHA> --format summary` (exit `0` clean, `1` incomplete, `3` failures). `merge-gate.sh` calls it; fallback: `.claude/reference/cr-polling-commands.md`.

**If any check-run is incomplete: DO NOT MERGE.** Wait; null conclusion means not reported, not passed.

**If any check-run has a blocking conclusion (`failure`, `timed_out`, `action_required`, `startup_failure`, `stale`): DO NOT MERGE.** Read the failure output, fix, push, and merge only after ALL checks complete with non-blocking conclusions.

Check-runs dedupe per `(app, check name)` to the newest suite, so a stale failure never blocks (`check-runs-dedup.sh`).

Applies to ALL merge paths: `gh pr merge`, `/merge`, `/wrap`, Phase C verify-and-wrap.

## Step 1c — All Review Threads Resolved (NON-NEGOTIABLE)

Every thread must be `isResolved: true` via GraphQL `reviewThreads` (REST misses cursor/copilot bots) or, on any tier, a non-severe finding deferred by a reply (yours or a human's) linking an open follow-up issue (`review-policy.md` §Deferred findings); `merge-gate.sh` enforces this, regardless of author. **Any other unresolved: DO NOT MERGE.** Reply, then `resolve-review-threads.sh <PR>`.

## Step 1d — `mergeStateStatus` and branch sync (NON-NEGOTIABLE)

**Do not infer “behind base” from `mergeStateStatus: "BLOCKED"` alone.** Read **`mergeStateStatus` and `mergeable`** explicitly (`gh pr view <N> --json mergeStateStatus,mergeable,reviewDecision` — same as `merge-gate.sh`).

- **`CLEAN`** — OK for merge once Steps 1–1c and 1b pass.
- **`BEHIND`** — Verify and check each Test Plan item against this HEAD (Step 2), then run `.claude/scripts/clean-behind-check.sh <N>`:
  - Exit 0 → **auto-merge via `admin-merge.sh <N> --auto-plain --ac-verified`** (no user turn; report evidence after).
  - Exit 8 from `admin-merge.sh` (protection change or repeat) → **offer `/admin-merge`**, never auto-run.
  - Other failures → read the reported blocker. Resolve review, CI or AC failures and rerun. For a verified branch-sync conflict, rebase via `/fixpr` (`fixpr/SKILL.md`), **force-push only** after `dirty-main-guard.sh --check`. `churn.advisory` is context only.
- **`BLOCKED`** — Use `reviewDecision`, CI, threads — not a substitute for **`BEHIND`**.
- **`UNSTABLE` / `DIRTY` / `UNKNOWN`** — Not merge-ready; wait, rebase, or resolve per `fixpr` / Step 1b.

**`mergeable == "CONFLICTING"`** — conflicts; `/fixpr` rebase path.

## Step 2 — Verify every Test Plan checkbox (MANDATORY — do NOT skip)

> Verify AC before merge and before the clean-BEHIND check in Step 1d.
>
> 1. Fetch the PR body via `gh pr view N --json body`
> 2. Parse **every** checkbox in the **Test plan** section
> 3. For each item, read the relevant source file(s) and verify the criterion is met
> 4. Check off passing items by editing the PR body (`- [ ]` → `- [x]`)
> 5. If any item fails, fix the code first — do NOT offer to merge with unchecked boxes
> 6. Only after **ALL** boxes are checked, proceed to Step 3
>
> Re-run after every review round — verification reflects code **at merge time**.
>
> Skipping this step is a **blocking failure**.

CI backstop: the `ac-gate` workflow (`ac-gate.sh`) enforces this independently (`.claude/reference/ac-gate.md`).

## Step 3 — Auto-merge via `/wrap`

**Default:** after Steps 1–2 pass, run **full `/wrap`** silently — no pre-merge prompt. `/merge` skips follow-ups/lessons but also proceeds without asking.

- Always **squash and merge** (never regular merge or rebase)
- `/wrap`'s post-merge phases (`wrap/SKILL.md`) run **after** the gate clears — they never gate the merge.
- Protection-**modifying** block (`enforce_admins` toggle) → stop and print `/admin-merge` — never auto-bypass. The plain shape (no protection change) auto-runs per Step 1d.
