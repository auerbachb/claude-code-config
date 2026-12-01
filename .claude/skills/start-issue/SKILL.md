---
name: start-issue
description: End-to-end issue-to-coding workflow. Accepts an issue number or description, handles CR plan polling, merges plans into issue body, creates worktree and branch, outputs ready-to-code summary. Use to start work on an issue without manually walking through the issue-planning flow.
triggers:
  - start issue
  - start work
  - kick off issue
  - begin coding
argument-hint: "<issue-number | 'description of new issue'>"
---

Automate the full issue-to-coding flow: create issue (if needed) → wait for CR plan → merge plans → create worktree + branch → output ready-to-code summary. Replaces 5-10 minutes of manual setup per issue.

## Step 0: Resolve shared tooling

`/start-issue` is symlinked into every repo, but its helper scripts and reference docs are not — most repos carry no `.claude/` directory. Resolve them; never invoke a bare `.claude/scripts/…` path. Full contract and the classified dependency inventory: `.claude/reference/portable-skill-resolution.md` (issue #1189).

```bash
resolve_script() {
  local name="$1" candidate
  for candidate in \
    "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/$name}" \
    "${HOME:+$HOME/.claude/scripts/$name}" \
    ".claude/scripts/$name"; do
    if [[ -x "$candidate" ]]; then echo "$candidate"; return 0; fi
  done
  return 1
}
ISSUE_CLAIM=$(resolve_script issue-claim.sh || true)
SPEND_TELEMETRY_LINK=$(resolve_script spend-telemetry-link.sh || true)
CR_PLAN=$(resolve_script cr-plan.sh || true)
ISSUE_DEDUP=$(resolve_script issue-dedup.sh || true)
REPO_ROOT_SH=$(resolve_script repo-root.sh || true)
SPLIT_THRESHOLDS=$(resolve_script split-thresholds.sh || true)
```

Read reference docs through the same order — `$HOME/.claude/skills-worktree/.claude/reference/<name>` first, then `$HOME/.claude/reference/`, then `.claude/reference/`. That covers `chip-launching.md`, `autofile-dedup.md`, and `issue-claim.md`.

**When something does not resolve, say so in one line; never skip the contract silently.**

- `chip-launching.md` unreadable → **required**. Print `ERROR: chip-launching.md not found (checked all three paths) — PM-context inline gate unavailable` and stop before offering a chip; without the gate a subagent-fit issue routes to its own thread instead of the inline pipeline (#1189).
- `ISSUE_CLAIM` empty → **required**. Print `ERROR: issue-claim.sh not found (checked all three paths) — cannot claim or verify ownership; start nothing. Reinstall the shared config (setup-skills-worktree.sh).` and stop before any repo read. Never proceed unclaimed.
- `SPEND_TELEMETRY_LINK` empty → **optional**. Record `DEGRADED: spend-telemetry-link.sh not found (checked all three paths) — issue/session correlation unavailable` and continue; telemetry must never gate starting work.
- `CR_PLAN` empty → **optional**. Print `DEGRADED: cr-plan.sh not found (checked all three paths) — CR plan detection skipped` and go straight to Step 4; Claude's own plan and the issue-body merge are still mandatory.
- `ISSUE_DEDUP` empty → **optional**. Print `DEGRADED: issue-dedup.sh not found (checked all three paths) — duplicate search skipped` and continue.
- `REPO_ROOT_SH` empty → **optional**. Fall back to `git worktree list --porcelain | awk '/^worktree /{sub(/^worktree /, ""); print; exit}'`; no warning needed, the inline form is equivalent.
- `SPLIT_THRESHOLDS` empty → **optional**. Print `DEGRADED: split-thresholds.sh not found (checked all three paths) — using default thresholds 180/120` and read Step 7's time trigger against those defaults. The thresholds are knobs, so an unresolved helper must be *said*, not silently defaulted — a lowered `SPLIT_OVER_MIN` that never loaded is a split that never fires.

  **Read both knobs, in one call, the way `/issue-maker`'s sizing block does** — `"$SPLIT_THRESHOLDS" --json`, then `SPLIT_OVER_MIN` and `INCREMENT_BOUND_MIN` out of it with `jq`, both or neither, keeping the documented `180`/`120` on a partial read. Step 7's trigger only needs the first, but its split branch runs `/subagent` Step 5.1, which bounds every child it files at or under the second; resolving one knob here and letting the decomposition fall back to a default the config overrode is how a chain gets filed against a bound nobody chose.

---

## Step 1: Parse arguments

Parse `$ARGUMENTS`:

- **Numeric** (`42` or `#42`): treat as an existing issue number. Strip any leading `#`. Set `ISSUE_NUMBER=$ARGUMENTS` and skip to Step 2.
- **Non-empty string** (e.g. `"Add dark mode toggle"`): this is a new issue to create. Go to Step 1a.
- **Empty**: stop and ask the user: "What issue should I start? Provide an issue number (e.g. `/start-issue 42`) or a description (e.g. `/start-issue \"Add dark mode toggle\"`)."

**Fresh-thread advisory (issue #2605).** This skill is not an orchestration thread. After the issue number is known, or when the argument is a new description, run `thread-boundary.sh` (resolved with `resolve_script` from Step 0). Skip silently when the script or `CLAUDE_SESSION_ID` is missing. For a numbered issue pass `--issue`; for a description pass `--new-work`. If the script prints a line, print that line exactly, then continue. Do not ask and do not stop.

```bash
THREAD_BOUNDARY=$(resolve_script thread-boundary.sh || true)
if [[ -n "$THREAD_BOUNDARY" && -n "${CLAUDE_SESSION_ID:-}" ]]; then
  if [[ -n "${ISSUE_NUMBER:-}" ]]; then
    FRESH=$("$THREAD_BOUNDARY" advise --session "$CLAUDE_SESSION_ID" --issue "$ISSUE_NUMBER" || true)
  else
    FRESH=$("$THREAD_BOUNDARY" advise --session "$CLAUDE_SESSION_ID" --new-work || true)
  fi
  [[ -n "${FRESH:-}" ]] && printf '%s\n' "$FRESH"
fi
```

### Step 1a: Draft and create new issue

Only when a description was provided.

1. **Draft locally** (do NOT post yet):
   - Title: concise version of the description (≤70 chars)
   - Body: one paragraph of context plus an `## Acceptance Criteria` section with placeholder checkbox items derived from the description
2. **Dedup surface check** (human-in-the-loop — surface only, never auto-suppress):
   Run `issue-dedup.sh` with a 2–6 keyword phrase from the draft title (`$ISSUE_DEDUP` from Step 0; the inline form below is the same candidate order):
   ```bash
   for DEDUP in \
     "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/issue-dedup.sh}" \
     "${HOME:+$HOME/.claude/scripts/issue-dedup.sh}" \
     ".claude/scripts/issue-dedup.sh"; do
     [ -x "$DEDUP" ] && break; DEDUP=""; done
   ```
   If the helper is found and returns candidates, classify the top candidate per `.claude/reference/autofile-dedup.md`:
   - **Strong match** (open issue, same primary artifact, a quotable covering criterion, `coverage ≥ 0.6`) → surface it to the user: "This may duplicate #N — `<title>`. Should I file a new issue anyway, or add context to #N instead?" Wait for confirmation before creating.
   - **Weak match** → note it once ("Similar open issue: #N — `<title>`") and continue to Step 3.
   - **No match** or helper not found → continue to Step 3.
3. **Create the issue:**
   ```bash
   ISSUE_URL=$(gh issue create --title "<title>" --body "<body>")
   ISSUE_NUMBER=$(echo "$ISSUE_URL" | grep -oE '[0-9]+$')
   ```
4. The repo's `cr-plan-on-issue.yml` workflow will auto-post `@coderabbitai plan` within ~30s. Record `ISSUE_CREATED_AT=$(date -u +%s)` so the outer **Step 3: Handle CR implementation plan** knows to use the "< 10 min" polling path.

## Step 2: Read the issue

```bash
gh issue view "$ISSUE_NUMBER" --json number,title,body,state,createdAt --comments
```

- If `state != "OPEN"`: stop and report "Issue #$ISSUE_NUMBER is $state — cannot start work on a closed issue."
- Capture `TITLE`, `BODY`, and `CREATED_AT` (from the `createdAt` JSON field) for downstream steps.
- Compute issue age in seconds from `CREATED_AT`. Use a portable approach (Python or `gdate` on macOS if available; otherwise derive from the recorded `ISSUE_CREATED_AT` when the issue was just created by this skill).

## Step 2b: Claim the issue (GATE — before planning, before the worktree)

An open-PR check cannot see a thread that picked this issue twenty minutes ago and has not pushed yet. Stake the claim here, at pick time — **before** CR-plan polling (Step 3) and **before** the worktree (Step 6) — so a sibling thread checking a minute from now sees it (issue #873).

```bash
CLAIM=$("$ISSUE_CLAIM" "$ISSUE_NUMBER" --check); CLAIM_RC=$?   # $ISSUE_CLAIM from Step 0
```

| Verdict | Exit | Do |
|---|---|---|
| `unclaimed` / `mine` | 0 | proceed to `--claim` below |
| `stale` | 0 | surface the stale warning to the user, then proceed — a dead thread must not park the issue forever |
| `claimed` | 1 | **STOP.** Report it in the same shape as the existing worktree skip: "Issue #N is already being worked — claimed by `{claimant}` at {time} — skipping." Do not plan, do not create a worktree. |
| `unknown` | 4 | **STOP**, same as `claimed`. An `unknown` verdict never reads as permission. |

When the check clears, take the claim before doing anything else — and **gate on the result**. `--check` passing is not the same as `--claim` succeeding: another thread can win the race between the two calls, and a write can fail outright. Proceeding on an unheld claim is exactly the duplicate-work window this step exists to close:

```bash
CLAIM_HOLDER="${CLAUDE_CLAIM_HOLDER:-issue-$ISSUE_NUMBER-$(hostname -s)-$$}"
if ! "$ISSUE_CLAIM" "$ISSUE_NUMBER" --claim --holder "$CLAIM_HOLDER"; then
  # exit 1 = another thread claimed it in the race; exit 4 = write failed / undetermined.
  # Either way the claim is NOT held — STOP, same as a `claimed` verdict above.
  echo "Issue #$ISSUE_NUMBER — could not take the claim; not starting." >&2
  exit 1
fi
```

**Best-effort telemetry correlation.** After the claim succeeds, record only an explicit runtime session, repository slug, and issue number; do not infer a session ID from the claim holder or branch. The helper resolves and validates the repository from `GH_REPO` or the local `origin` remote. If the runtime session ID or helper is unavailable, continue without a session correlation. The recorder is metadata-only and non-blocking:

```bash
TELEMETRY_SESSION_ID="${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-}}"
if [[ -n "$SPEND_TELEMETRY_LINK" && -n "$TELEMETRY_SESSION_ID" ]]; then
  "$SPEND_TELEMETRY_LINK" --session "$TELEMETRY_SESSION_ID" \
    --issue "$ISSUE_NUMBER" --source start_issue_claim >/dev/null 2>&1 || true
fi
```

`CLAIM_HOLDER` is captured explicitly because it must be **handed to the thread that continues this work** — see Step 7.

**Override.** If the user explicitly says to start it anyway — naming this issue, in chat — re-run with `--allow-claimed` and state in the reply that you are overriding a live claim. The override is per-issue and per-session: never inferred from context, never a default, never carried to the next issue.

**Release.** The claim is dropped by `/wrap` when the PR merges, by `admin-merge.sh`, on issue close, or by running `--release` yourself if the user abandons the work.

The Step 6 `git worktree list` guard stays as a same-machine backstop — it covers only this one entry path, on one machine, and only after the worktree stage. Contract and rationale: `.claude/reference/issue-claim.md`.

## Step 3: Handle CR implementation plan

CR's plan is identified by a comment from `coderabbitai` (no `[bot]` suffix — issue comments use the bare name). Use `cr-plan.sh` (`$CR_PLAN` from Step 0) for detection — it encapsulates the canonical substantive-plan filter (`cr-plan-filter.py`: reject the issue-enrichment/Issue-Planner boilerplate and "actions performed" ack lines, then require >200 chars of stripped content plus a heading or numbered step — issue #541) and the 60s polling loop.

Exit codes: `0` plan found (printed to stdout), `1` no plan, `3` issue not found/closed, `4` gh/env error (network, missing `python3`, or filter failure). Run `"$CR_PLAN" --help` for full usage.

### Path A: Fresh issue (age < 10 minutes)

CR may still be generating the plan. Poll for up to 10 minutes, stopping early once the issue ages past 10 minutes from `createdAt`:

```bash
if PLAN=$("$CR_PLAN" "$ISSUE_NUMBER" --poll 10 --max-age-minutes 10); then
  : # plan captured
else
  case $? in
    1) PLAN="" ;;  # timeout — no plan
    *) PLAN=""; echo "cr-plan.sh failed" >&2 ;;
  esac
fi
```

- If a plan arrives, capture it and proceed to Step 4.
- If timeout is reached with no plan, proceed to Step 4 without it.

### Path B: Older issue (age >= 10 minutes)

Do a single check for an existing CR plan comment:

```bash
PLAN=$("$CR_PLAN" "$ISSUE_NUMBER" || true)
```

- **If plan exists:** capture and proceed to Step 4.
- **If no plan:** the auto-trigger workflow (`.github/workflows/cr-plan-on-issue.yml`) should have already posted `@coderabbitai plan` when the issue was opened. Do NOT manually trigger it unless you have confirmed the workflow failed **for this specific issue**. Filter runs to the `issues` event and match by displayed title so a failure on an unrelated issue doesn't cause a false manual-trigger here:
  ```bash
  gh run list --workflow=cr-plan-on-issue.yml --event issues --limit 20 \
    --json databaseId,displayTitle,status,conclusion,createdAt,event \
    --jq ".[] | select(.displayTitle | test(\"#${ISSUE_NUMBER}\\\\b\"))"
  ```
  If that query returns nothing (no matching run), consider it a "missing" case. When evaluating a matching run, **always check `status` before `conclusion`** — a run with `status: "queued"` or `status: "in_progress"` has no final conclusion yet and must not be treated as success or failure:
  - **`status != "completed"` (queued / in_progress):** the workflow is still running. Wait up to 5 minutes, re-querying every 60s. If it completes during the wait, re-evaluate. If still not completed after 5 minutes, treat it as stalled and fall through to the manual trigger branch below.
  - **`status == "completed"` and `conclusion == "success"`:** the workflow succeeded. Skip the manual trigger and proceed to Step 4 without a plan — CR simply produced no plan comment.
  - **`status == "completed"` and `conclusion` in the blocking set (`failure`, `timed_out`, `action_required`, `startup_failure`, `stale`):** the workflow ran but failed — fall through to the manual trigger branch.
  - **`status == "completed"` and `conclusion` is non-blocking (`cancelled`, `neutral`, `skipped`):** do not assume failure. Skip the manual trigger and proceed to Step 4 without a plan. The workflow was intentionally aborted or bypassed; manually re-posting `@coderabbitai plan` would be unjustified.
  - **If the workflow run for this issue hit a blocking conclusion, is missing entirely, or stalled past the 5-minute wait**: post `@coderabbitai plan` and poll every 60s for up to 5 minutes:
    ```bash
    gh issue comment "$ISSUE_NUMBER" --body "@coderabbitai plan"
    PLAN=$("$CR_PLAN" "$ISSUE_NUMBER" --poll 5 || true)
    ```
- If still no plan after 5 minutes, proceed to Step 4 without it. Note it in the final summary.

> **Note:** Use `coderabbitai` (no `[bot]` suffix) for issue comments. PR reviews use `coderabbitai[bot]`.

## Step 4: Build Claude's implementation plan

- Read the issue body (and CR plan, if available).
- Explore the codebase enough to understand scope — list files that will be touched, identify existing patterns to follow, note edge cases.
- Draft a plan internally with:
  - **Files to create / modify** (with absolute paths)
  - **Implementation steps** (numbered, concrete)
  - **Risks / edge cases**
  - **Verification** (how to confirm each AC item)

Do NOT post this plan yet — it gets merged in Step 5.

## Step 5: Merge plans into the issue body

This creates **one canonical planning document** the coding agent can work from.

1. **Compare plans** (if CR posted one): incorporate anything CR identified that Claude missed (additional files, edge cases, architectural considerations). Goal is the most robust plan.
2. **Fetch current body and upsert the Implementation Plan section:**
   ```bash
   current_body=$(gh issue view "$ISSUE_NUMBER" --json body --jq .body)
   merged_plan="<merged plan — files, steps, risks, verification>"

   # Export CURRENT_BODY BEFORE the python heredoc so the subshell inherits it.
   export CURRENT_BODY="$current_body"

   # Strip any existing "## Implementation Plan" section (everything from the
   # header to EOF or to the next top-level heading) so re-runs of /start-issue
   # don't create duplicate plan sections.
   stripped_body=$(python3 - <<'PY'
   import os, re, sys
   body = os.environ["CURRENT_BODY"]
   # Remove "## Implementation Plan" through EOF or the next "## " heading.
   body = re.sub(r"\n*##[ \t]+Implementation Plan\b.*?(?=\n##[ \t]|\Z)", "", body, flags=re.DOTALL)
   sys.stdout.write(body.rstrip() + "\n")
   PY
   )

   new_body="${stripped_body}

   ## Implementation Plan

   ${merged_plan}"

   gh issue edit "$ISSUE_NUMBER" --body "$new_body"
   ```
   `gh issue edit --body` replaces the entire body, so the fetch-strip-rewrite pattern is required to preserve the original description AND prevent duplicate `## Implementation Plan` sections when `/start-issue` is re-run on the same issue.
3. **Post a confirmation comment:**
   ```bash
   if [ -n "$PLAN" ]; then
     gh issue comment "$ISSUE_NUMBER" --body "Implementation plan merged into issue body (Claude's analysis + CodeRabbit's recommendations). Ready for work."
   else
     gh issue comment "$ISSUE_NUMBER" --body "Implementation plan added to issue body (Claude's analysis only — CodeRabbit plan was not available). Ready for work."
   fi
   ```

## Step 6: Create worktree and branch

1. **Derive a short slug** from the issue title: lowercase, strip punctuation, replace spaces with hyphens, keep the first 3-5 meaningful words. Example: `"Add dark mode toggle"` → `add-dark-mode-toggle`.
2. **Branch name:** `issue-$ISSUE_NUMBER-$SLUG`
3. **Check for existing worktree first:**
   ```bash
   if git worktree list | grep -q "issue-$ISSUE_NUMBER-"; then
     echo "A worktree already exists for issue #$ISSUE_NUMBER:"
     git worktree list | grep "issue-$ISSUE_NUMBER-"
     exit 0
   fi
   ```
4. **Pull main and create worktree:**
   ```bash
   ROOT_REPO=$("$REPO_ROOT_SH" 2>/dev/null || true)   # $REPO_ROOT_SH from Step 0
   if [ -z "$ROOT_REPO" ] || [ ! -d "$ROOT_REPO" ]; then
     echo "ERROR: could not resolve root repo path" >&2
     exit 1
   fi
   # Defensive guard: only pull main if the root repo is actually on main.
   # Mirrors the pattern used by wrap/merge skills.
   CURRENT_BRANCH=$(git -C "$ROOT_REPO" branch --show-current)
   if [ "$CURRENT_BRANCH" != "main" ]; then
     git -C "$ROOT_REPO" checkout main
   fi
   git -C "$ROOT_REPO" pull origin main --ff-only
   WORKTREE_PATH="$ROOT_REPO/.claude/worktrees/issue-$ISSUE_NUMBER-$SLUG"
   git -C "$ROOT_REPO" worktree add "$WORKTREE_PATH" -b "issue-$ISSUE_NUMBER-$SLUG"
   cd "$WORKTREE_PATH"
   ```
   If `pull` fails (diverged history), stop and report to the user — do not force-pull. If `checkout main` fails (uncommitted changes in the root repo), stop and report — do not stash or discard changes.
5. **Verify:** confirm the worktree directory exists and the branch is checked out before proceeding.

## Step 7: Deliver the ready-to-code handoff

**PM-context inline gate (before the chip).** Apply the gate from `.claude/reference/chip-launching.md` "PM-context inline gate". **`/start-issue` is always execution-capable** — a capture thread refuses it outright (`/issue-maker` Step 2), so every thread that reaches this step can run the work. A subagent-fit issue is therefore **adopted by this thread**, never handed to a new one; the absence of a `## Active Work` table is a bootstrap instruction, not a reason to chip (#1229). Busy slots do not change this — the issue queues inline rather than becoming a chip (#776, AC4). Route on what this thread is already doing:

**Keep the Step 2b claim with either inline route that enters decomposition.** Pass the verified issue number and its captured holder from this launch as `INHERITED_PARENT_NUMBER` and `INHERITED_PARENT_HOLDER` to `/subagent` Step 5.1, whether invoking `/subagent #N` or applying that step here. These are caller context, not new slash-command arguments. If Step 2b acquired a claim but the verified pair is missing, stop before filing children. Do not rederive the holder from the new checkout or copy one from a GitHub marker.

- **This thread is already orchestrating** — a `## Active Work` table with live rows, or subagents running (monitor mode forbids substantive work in the parent) → run the issue as a pipeline: `/subagent #N`. Recommending inline is not launching it (Execution boundary). Say in one line that the worktree Step 6 prepared goes unused on this branch — the pipeline's phases provision their own — so it can be removed with `git worktree remove` rather than sitting there unexplained.
- **Any other thread** — the common front-door case → **this thread codes the issue**, in the worktree Step 6 just created. Bootstrap a one-row `## Active Work` table (`/pm` 3.2's schema, Thread `Inline`) so the work is tracked, then continue from the ready-to-code block below. No chip and no second tab: the thread that ran `/start-issue` is the thread that lands the issue.

  Direct coding rather than `/subagent #N` is deliberate *here* and only here: `/subagent`'s phases spawn with `isolation: "worktree"`, so they provision a second worktree and leave the branch Step 6 just checked out orphaned. Both branches are inline; the shape follows what the thread is already doing.
- **The picked issue's planning bound exceeds `SPLIT_OVER_MIN`** (#1680) → this is `/subagent` Step 4 criterion 3's **time** trigger, and it fires here for the same reason it fires there: the ready-to-code summary is about to hand over a monolith that one attended sitting cannot land. **Ask for a seam before starting it as one issue.** With a clean seam, take the Step 5.1 decomposition path — file the increment chain, adopt the head, and say in one line which bound tripped it (`plan on 360, above the 180-minute split line`). **Hand the claim and the worktree over to the head before coding it.** By this point Step 2b holds a claim on the *parent* and Step 6 has cut a branch and worktree named for it, and decomposition makes the parent tracking-only — never coded, never a PR — so leaving either in place claims an issue nobody will work and codes the head on a branch named for a different one, which is exactly what `stale-worktree-warn.sh` fires on. Re-run **Step 2b** and **Step 6** for the head, so it gets its own claim, branch, and worktree; then `git worktree remove` the parent's (never from inside it — the head's worktree is the new cwd) and release the parent claim with `"$ISSUE_CLAIM" <parent> --release`, since no `/wrap` will ever drop it. **That order is the failure handling.** Acquire before you release: if the head's claim or worktree fails, stop and report with the parent's claim and worktree still intact — Step 2b's own gate already refuses to proceed on an unheld claim, and nothing has been torn down to go back to. **Unwind the head's claim on the way out, though:** when Step 2b took the head's claim and Step 6 then failed, run `"$ISSUE_CLAIM" <head> --release` before reporting, or the retry a user runs a minute later hits their own fresh claim and stops until `CLAIM_STALE_HOURS` expires. Only once the head is genuinely adopted does the parent's residue get cleared, and a failure *there* is a one-line report and continue: the head is claimed on its own branch either way, and what is left behind is a stale worktree and claim to clear by hand, never a lost adoption. **With no clean seam, start the monolith** and say that too, naming the bound and that no seam was available — a chain with a broken seam costs more than one long pipeline (`/subagent` Step 5.1 sub-step 1), so this branch is the designed outcome rather than a failure to split. **It does not route the issue out**, and the difference from `/subagent` Step 5.1's no-seam decline is deliberate: that decline exists because a refill tick has no one to ask, while `/start-issue` is always execution-capable and adopts the issue in this thread. Criterion 3 alone is never a valid route-to-thread verdict on any surface (`chip-launching.md`), so there is no chip to emit here — only a long issue, started with its length stated. The comparison is **strict `>`**, so `plan on 180` starts normally and this bullet never fires. The bound is the `{estimate-line}` this step already resolves (see "Estimate" below); the threshold comes from `"$SPLIT_THRESHOLDS" --split-over` (resolved in Step 0), falling back to its documented 180 with that step's one-line `DEGRADED:` note. Either way this is a routing choice, not a chip: the decomposition and its head both run in this thread.
- **A named `/subagent` Step 4 disqualifier** → the issue is too big for a subagent, so it goes to a separate thread via the chip/fallback path below, **naming which criterion fired in one line**. Normally that is criterion 1 or 2: since #1193 criterion 3 decomposes into an inline increment chain instead, so naming it alone is not a valid verdict — it routes out only when it also names why decomposition was unavailable (`chip-launching.md` "PM-context inline gate"). This is the only structural reason a chip survives, and a chip with no nameable criterion is a bug.

**When the chip path applies, check availability** per `.claude/reference/chip-launching.md`, then branch. The handoff content is the same in both delivery modes — only how it reaches the user differs:

- **Chip mode** (the live card tool is present — `chip-launching.md` "Availability detection"): **before calling the live card tool, register via `chip-offer-registry.sh --reserve --emitter start-issue`** (see `chip-launching.md` "Offer Registry" — exit 7 defers the chip offer). Then call the live card tool once for this issue with `title` / `prompt` / `tldr` / `cwd`, plus `initiation`, `model`, and `effort` only as that shape allows (under "Chip construction" below). `cwd` is `WORKTREE_PATH`, not the shared contract's repo root. Print **only** the short summary — issue, title, `**Model:**` line, `**Effort:**` line, one-line rationale — in the reference's exact format. Do **not** also print the fallback block, or the same work is offered twice.
- **Fallback mode** (tool absent): print the summary block below, unchanged.

**A failed live card tool call is treated as unavailable** (per the reference): print the full fallback block instead. Do not retry the spawn. The handoff always ends with exactly one of: **in-thread adoption** (the default — coded here, or run as `/subagent #N`), a chip, or a printed block; never neither.

### In-thread adoption output (the default)

The block below is also the working spec when this thread adopts the issue — print it, minus the one part that only makes sense for a *spawned* session:

- **Drop the model-guard preamble.** The guard exists so a session started from a picker can check itself against a recommendation it did not set. This thread is already running on whatever model the user chose, with nothing to compare against, so the guard has no work to do here.
- **Keep the model and effort recommendation lines** — the `**Model:**` and `**Effort:**` lines — and say so in one line if they differ from what this thread is running, so the user can restart on the recommended tier if they want it. Never stop and wait on the difference; that is the guard's job in a spawned session, not a gate here.
- **Keep everything else verbatim** — plan, AC, and the whole `### Constraints` block, including the claim line and the merge-authority bullet. The constraints bind this thread exactly as they would bind a spawned one. **One substitution**, forced by the dropped preamble: the claim bullet times re-affirmation "after the model-guard check", and there is no such check on this path — read it as **"immediately before any repo read, edit, or planning"** instead. The ordering it protects is unchanged; only the landmark it names is gone. Do **not** edit the chip or fallback templates for this — a spawned session still runs the guard, so the verbatim wording is correct there.

Then start on step 1 of the plan.

### Fallback mode output

Print a compact summary to the user. Per `chip-launching.md`, the content **inside** this block (not the fence delimiters themselves) is now **byte-identical to the chip `prompt`** (model-guard preamble included) rather than byte-for-byte identical to pre-chip behavior — see `chip-model-guard-decision.md` for the trade-off. One consequence: the `**Model:**` line, previously a chip-only addition here, is now baked into the base block below, so the guard has a recommendation to compare against in fallback mode too:

```
**Model:** {MODEL} — {REASON}
**Effort:** {LEVEL} — {REASON}
{Model-guard preamble — insert verbatim from `chip-launching.md` "Model-guard preamble", immediately after these lines, no blank line between}

## Ready to code — Issue #{N}

**Title:** {TITLE}
**Branch:** issue-{N}-{slug}
**Worktree:** {WORKTREE_PATH}
**CR plan:** {included | not available}
**Estimate:** {estimate-line}

### Implementation Plan
{top-level bullets from the merged plan — files, key steps, risks}

### Acceptance Criteria
{unchecked checkbox items from the issue body}

### Constraints
- This issue is already claimed for you (holder `{CLAIM_HOLDER}`). Re-affirm it before anything else: resolve `issue-claim.sh` to the first executable of `$HOME/.claude/skills-worktree/.claude/scripts/issue-claim.sh`, `$HOME/.claude/scripts/issue-claim.sh`, `.claude/scripts/issue-claim.sh`; skip the installed candidates when `HOME` is unset or empty — this repo may carry no `.claude/` directory — then run `<N> --renew --holder "{CLAIM_HOLDER}"` on it, after the model-guard check and before any repo read, edit, or planning. It renews the claim when due and otherwise confirms it is still yours, without acquiring a new claim. Stop and report on any non-zero exit (exit 5: the claim is no longer held or the issue is closed). Before coding, separately verify native issue state with `gh issue view <N> --repo <owner/repo> --json state --jq .state`; proceed only on `OPEN`. A closed or unreadable issue stops the handoff. Keep it renewed: before each review or CI wait, and at least every 30 minutes of long coding, run `<N> --renew --holder "{CLAIM_HOLDER}"` — exit 5 → stop and report lost ownership; 4 → warn and retry once; 2 → print `DEGRADED` with its first stderr line and continue — and hand the issue number and holder to `/wrap` so it renews before its own waits. If no candidate resolves, print `DEGRADED: issue-claim.sh not found (checked all three paths) — claim not re-affirmed` and continue; never skip it silently.
- PR claim line: when you run `gh pr create` (or open the PR through the REST API, `gh api repos/<owner>/<repo>/pulls`) for this issue, put the output of `pr-claim-line.sh <N> --holder "{CLAIM_HOLDER}"` on its own line of the PR body, resolving `pr-claim-line.sh` the same three-path way as `issue-claim.sh`. If one PR closes several issues, write one claim line only.
- Do NOT work on main — use the worktree above
- Do NOT modify .env files
- Merging is automatic and yours to do: once the merge gate passes and every Test Plan / AC checkbox verifies, run the full `/wrap` yourself to squash-merge — no approval pause, no pre-merge message (`CLAUDE.md` "PR MERGE AUTHORIZATION")

---
Ready to code. Start with step 1 of the plan above. Run the dual-CLI local review per `cr-local-review.md`, fix all valid findings, and rerun until the required clean gate is reached before pushing.
```

### Chip construction (chip mode)

`.claude/reference/chip-launching.md` is authoritative for chip semantics — this table only maps the skill's existing variables onto its params:

| Param | Value |
|-------|-------|
| `title` | Verb-first, ≤60 chars, includes the issue number — built from `ISSUE_NUMBER` + `TITLE` (e.g. `Fix #42 stale worktree warning`) |
| `prompt` | The complete self-contained coding-thread prompt: the **content inside** the fallback fence above (not the fence delimiters themselves), reproduced **verbatim** — Model line and model-guard preamble included. No further additions are made for chip mode; the block content above is already the full chip payload |
| `tldr` | 1–2 plain-English sentences from `TITLE` / the merged plan: what the session will do and why. No file paths, no jargon |
| `cwd` | `WORKTREE_PATH` — the worktree created in Step 6 |
| `initiation` | `own_initiative` when the live card tool's schema has it. Never `user_asked`. |
| `model`, `effort` | Pass only when that schema lists them. The prompt lines and the guard stay either way. |

> **`cwd` deliberately differs from `/pm`,** which passes the repo root. By Step 7, `/start-issue` has already created an issue-specific worktree, so the launched thread must start *there* — repo root would land it in the wrong checkout, on the wrong branch. This is an intentional divergence, not an inconsistency with the shared contract.

**The `**Model:**` line, the `**Effort:**` line, and the guard live in the base block, not as a chip-only addition** — a card cannot reliably preset either control, so both a fallback-mode reader and a chip-mode spawned session need the recommendations and the guard in the text itself. The visible short summary in chip mode still repeats both lines (not the guard) so the user can set the picker before clicking. When the parent thread is on Fable and the chip recommends a different model, add the pre-click warning from `chip-launching.md` "Upstream requirement."

**Record the returned `task_id` immediately,** before any dependent step — an unrecorded chip cannot be withdrawn. `/start-issue` has no Active Work table, so track it **session-locally**, keyed by issue number, and say so in the summary; the chip stays dismissable for this session only. If the issue already has a live chip recorded in this session, skip the spawn rather than offering it twice. `dismiss_task` hygiene and print-on-demand replay ("print the full prompt for #N" re-emits that chip's `prompt` verbatim — Model line, guard preamble, and block — in the fenced form fallback would have printed; the chip stays offered) follow the reference — do not restate its rules here.

### Claim inheritance in the Constraints block

`/start-issue` is the one emitter that **already holds the claim** by the time it offers a chip (Step 2b), so its Constraints block carries **Form B** of `chip-launching.md`'s "Claim line" — the inheriting form. Substitute `{CLAIM_HOLDER}` with the exact value passed to `--claim` in Step 2b, in both the chip `prompt` and the fallback block.

Getting this wrong is not cosmetic: with Form A (or an unsubstituted placeholder) the launched thread would take the claim it is meant to inherit as a *foreign* one, exit 1, and refuse to start the very work the chip exists to do. A `/start-issue` run and the thread it hands off to are one pickup of the issue, handed over — not two threads racing.

### Merge authority in the Constraints block

The `### Constraints` section's merge-authority bullet is the shared contract from `chip-launching.md` "Merge-authority line" — reproduce it **verbatim**, the same way the model-guard preamble is copied unchanged. It asserts the default out loud so the launched thread never has to infer it from a rule file it may not have loaded: it merges itself via full `/wrap` once the gate passes and every AC verifies. Never soften it into an approval request; a PR that genuinely needs a hold is the user saying so in chat, never a line in a generated block.

### Model and effort recommendation

Every handoff — chip or fallback — needs a `{MODEL}`, a `{LEVEL}`, and a `{REASON}` for each. Use this lightweight, role-based rule over the canonical roster (**Fable, Opus, Sonnet, Haiku** — see `.claude/rules/subagent-orchestration.md` "Model Selection"). Model names are always bare family names, never versions:

- **Default: Sonnet, effort Low** — ordinary single-issue coding work.
- **Opus, effort High** when the issue touches **skills**.
- **Opus, effort Extra** when the issue touches **rules**, **`CLAUDE.md`**, or **orchestration** — instruction-adherence work where literal-following models misfire.

`{LEVEL}` is a picker label — **Low**, **Medium**, **High**, **Extra**, **Max** — never a bare API token. **Medium** is the middle ground: an ordinary multi-file change that is neither trivial nor rules-adjacent.

The two step-ups are separate on purpose. Collapsing them would put skill-only work on Extra while the tier mapping classifies exactly that as Standard → High, so the same issue would get a different recommendation depending on which surface handed it over — and a user comparing the two has no way to tell which is right. These levels match the tier mapping in `issue-maker/references/tier-inference.md` (`touches_skill` → Standard → High; `touches_rules` / `touches_claude_md` / orchestration → Heavy → Extra) without importing its batch or dependency logic.

Each `{REASON}` is a short phrase naming the dominant driver (e.g. `rules + skill wiring`, `single-file code change`). Do **NOT** replicate the Heavy/Standard/Light signal pipeline in `issue-maker/references/tier-inference.md` — `/start-issue` is single-issue and has no model or effort concept beyond this rule.

### Estimate

**`{estimate-line}`** in the ready-to-code block is sourced and formatted as follows:

1. **From the issue body (preferred):** if the fetched issue body (Step 2) contains an
   `## Estimate` section, extract the `Est: …` line and validate it matches the
   machine-parse pattern `^Est:\s+(\d+)–(\d+)\s+min\s+·\s+plan\s+on\s+(\d+)$` with
   Group 1 < Group 2 and Group 3 == Group 2. If valid, echo it verbatim. If the
   section is present but the line is missing or fails validation, fall through to
   the label/tier fallbacks below.
2. **Label fallback (before the tier fallback):** whenever step 1 did not produce a line —
   the `## Estimate` section absent, **or** present with a missing or invalid `Est:` line —
   and the issue carries `complexity:XL`, `tier:XL`, `size:XL`, or `size:XXL` (matched
   whole, case-insensitively — `size:xlarge` is a different label), the estimate is the
   XL row, `Est: 180–360 min · plan on 360`. **All four labels, not just the `size:*`
   pair:** this mirrors `estimate-resolve.sh`'s XL branch exactly, and it must — `/pm`
   and `/subagent` read that script, so a narrower list here gives a `complexity:XL`
   issue 360 on one surface and, via step 3's inference, 180 or 300 on this one, which
   is the difference between crossing the split line and not.
3. **Tier fallback:** if steps 1 and 2 both produced nothing, infer the Heavy/Standard/Light
   tier from the issue's signals using the same rules as `tier-inference.md` (Heavy:
   `touches_rules`, `touches_claude_md`, `has_orchestration_keywords`, or
   `file_count > 5`; Standard: not Heavy and `file_count` 2–5, `ac_count > 3`, or
   `touches_skill`; Light: positive scope keyword or `file_count ≤ 1` with clear scope;
   default to Standard when signals are sparse), then look up the estimate in
   `time-estimates.md` (candidate order:
   `$HOME/.claude/skills-worktree/.claude/reference/time-estimates.md`, then
   `$HOME/.claude/reference/`, then `.claude/reference/`): Light →
   `Est: 60–90 min · plan on 90`; Standard → `Est: 120–180 min · plan on 180`;
   Heavy → `Est: 210–300 min · plan on 300`. **The fallback never produces XL**
   (`Est: 180–360 min · plan on 360`): that row is read from a body or one of step 2's
   four XL labels, never inferred from signals (`time-estimates.md` "The XL row").
4. **Inline fallback:** if `time-estimates.md` does not resolve, use the same values
   directly. Print `DEGRADED: time-estimates.md not found (checked all three paths) —
   using inline fallback` once, then continue. Never omit the estimate line.
5. **Feed the resolved bound to the time trigger** in Step 7's routing gate — the
   `plan on {bound}` figure from whichever branch above produced the line. A bound
   above `SPLIT_OVER_MIN` routes to decomposition instead of starting the monolith
   (#1680).

### Execution boundary

**In-thread adoption is the default and needs no confirmation turn** — the plan is already merged into the issue body (Step 5), so "let the user review it first" is satisfied before this step, and the standing autonomy posture (`CLAUDE.md`) covers starting. Start and report; the user saying hold is the correction path, and a live "don't start that" in chat stops it.

The boundary that remains is about **other** threads. **Offering a chip is not launching a thread:** the live card tool only puts a chip in front of the user, and their click is the only launch path. Never click for them, and never do the *chipped* work yourself — via the Agent tool or otherwise — in place of a chip they haven't clicked. That prohibition is about work routed away from this thread; it never applies to the issue this thread adopted, which is yours to code.

## Edge cases

- **Issue already has a branch / worktree:** if `git worktree list` shows an existing worktree for `issue-$ISSUE_NUMBER-*`, stop and report the path instead of creating a duplicate (see Step 6).
- **Issue is closed:** stop in Step 2.
- **CR plan is an "Actions performed" ack only** (no actual plan content): treat as "no plan" and proceed.
- **New issue description matches an existing open issue**: Step 1a runs `issue-dedup.sh` and surfaces any strong match before creating. The user decides whether to file or defer to the existing issue.
- **Empty argument:** stop and ask the user for input.
- **`gh` not authenticated or repo lookup fails:** stop and report the underlying `gh` error to the user.
- **Launched thread's running model mismatches its `**Model:**` line:** guard rules live in `chip-launching.md`, not here — the launched thread stops on any mismatch as its first action and waits for the user, per the model-guard preamble. `/start-issue` only has to ensure the preamble is present in the block; it does not itself detect or resolve mismatches.

## Usage examples

- `/start-issue 42` — start on existing issue #42: read issue, get CR plan, merge plans, create worktree, ready to code.
- `/start-issue "Add dark mode toggle"` — draft and create a new issue, wait for CR plan, merge plans, create worktree, ready to code.
- `/start-issue` — prompts for input when no argument is supplied.
