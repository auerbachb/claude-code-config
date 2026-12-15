# Prompt audit — emphasis markers in the auto-loaded corpus (2026-12)

Issue #2815. Audit date 2026-12-15 (UTC). Corpus pinned at commit `6a5caa9`: `CLAUDE.md` plus the 20 files in `.claude/rules/`, 11,714 words by `wc -w`.

**No rule text is changed by this audit.** It is a ready list for the slimming pass (Issue #796, review-rule rows also flagged for Issue #2597) and for enforcement work (Issue #2803).

## Why

The "Rethinking Claude Code Best Practices" talk argues that emphasis written to push older models (capitals, "MANDATORY", the same warning repeated) now backfires: current models follow the shouted line too rigidly and at the expense of the rules around it. Anything whose failure cannot be taken back belongs in a deny rule or a hook, not in louder prose. Everything else reads fine as a plain sentence.

## Method

**Inventory.** Case-sensitive, whole-word matches, keyed by file, line and column, so several markers on one line each get a row:

```bash
rg --no-heading --with-filename --line-number --column --only-matching \
  '\b(MANDATORY|NEVER|STOP|NON-NEGOTIABLE|DO NOT|MUST|CRITICAL|ALWAYS)\b' \
  CLAUDE.md .claude/rules/*.md
```

Result: 50 occurrences. MANDATORY 15, NEVER 12, STOP 7, NON-NEGOTIABLE 6, DO NOT 4, MUST 4, CRITICAL 1, ALWAYS 1.

**Header blocks.** The `> **Always / Ask first / Never**` block at the top of each rule file is treated as structure, not emphasis. Its labels are title case and sort permissions rather than raise volume. A capital marker inside one of those blocks would still count; the only one is `cr-github-review.md:3`, which sits just above that file's block and has a row.

**`/doctor prompt-audit`.** Not run. The audit ran in a cloud thread whose Claude Code (2.1.347) is installed but not signed in (`claude -p` returns an authentication error), and the command is interactive. So no fleet model (Fable, Opus, Sonnet, Haiku per `.claude/model-fleet.json`) has audit output here. The review below was done by hand, by Opus, against the same question the command asks: is this steering still needed by the current model? To fill the gap, run `/doctor prompt-audit` in an interactive session on each fleet model in a checkout at this commit, and add any finding it raises that this table does not.

**Enforcement check.** For each marker that guards something that cannot be undone, the table names what enforces it today. It looks at the `permissions.deny` list in `global-settings.json` (85 entries, all of them for read noise, none for safety), the hooks registered there, `.claude/git-hooks/pre-commit`, and the scripts the rule points to.

## Verdicts

- **keep:** the marker protects an action that cannot be undone and nothing deterministic enforces it yet, or cannot.
- **soften:** the obligation stays, in a plain sentence.
- **cut:** the emphasis adds nothing the surrounding text, a script or a hook does not already carry. The sentence or heading stays; the marker goes.
- **move:** the only enforcement is prose for an action that cannot be undone, and a deny rule or hook could take it. Keep the prose until the rule or hook lands.

| ID | File:line:col | Marker | What it guards | Verdict | Reason |
|----|---------------|--------|----------------|---------|--------|
| P01 | `CLAUDE.md:13:21` | NON-NEGOTIABLE | Heading over the six every-message behaviours | soften | The next line already says "No exceptions, no degradation, no skipping after compaction." The capital heading doubles it and is the kind of global shout that pulls weight from neighbouring sections. "Every message" is enough. |
| P02 | `CLAUDE.md:39:4` | ALWAYS | Heading: work in a worktree | soften | `worktree-guard.sh` blocks Write/Edit on root `main` and the `pre-commit` git hook blocks commits there. The body still ends "Ever." in bold. Behaviour-test candidate 1. |
| P03 | `CLAUDE.md:54:38` | DO NOT | Heading: do not ask permission at phase transitions | soften | The over-application risk the talk describes: a shouted "do not ask" competes with the real ask-first cases (irreversible steps, paid reviews, respawns) listed under it. The body's "within the authorized thread scope" carries the scope. Behaviour-test candidate 5. |
| P04 | `.claude/rules/chip-spawn.md:19:102` | MUST | Chip offers follow `chip-launching.md` | soften | The file's header already says Always/Never, and `chip-model-guard-lint.sh` checks the format. A plain "follows" carries it. |
| P05 | `.claude/rules/chip-spawn.md:26:156` | MUST | Pre-click Fable warning in chip summaries | soften | Same section and same reasoning as P04; chip emission is reversible (`dismiss_task`). |
| P06 | `.claude/rules/cr-github-review.md:3:5` | NEVER | Do not call a PR done right after a push | soften | The header block's Always line and the merge gate say the same thing; `merge-gate.sh` decides exit, not prose. Review rules: also flag for Issue #2597. |
| P07 | `.claude/rules/cr-github-review.md:13:34` | MANDATORY | Heading: pre-polling gate | cut | `polling-state-gate.sh` is the gate and refuses on mismatch. Four MANDATORY headings in one file are the repetition the talk calls out. Issue #2597. |
| P08 | `.claude/rules/cr-github-review.md:22:47` | MANDATORY | Heading: comment audit before polling | cut | The body's numbered steps state the requirement. Issue #2597. |
| P09 | `.claude/rules/cr-github-review.md:47:31` | MANDATORY | Heading: reviewer escalation gate | cut | The body says "Run every poll cycle"; the heading adds only volume. Issue #2597. |
| P10 | `.claude/rules/cr-github-review.md:74:22` | MANDATORY | Heading: CI health check | cut | The body already says "every poll cycle" and `merge-gate.sh` blocks on failing CI. Issue #2597. |
| P11 | `.claude/rules/cr-github-review.md:87:98` | NEVER | Resolve threads through the script, not inline GraphQL | soften | Reversible. `script-bypass-detector.sh` already logs inline `resolveReviewThread`. Issue #2597. |
| P12 | `.claude/rules/cr-local-review.md:30:43` | NON-NEGOTIABLE | Heading: a "clean" CLI result may be a failed run | cut | Moved already: `local-review.sh` applies every false-clean check and returns `verified_run`. The body still says when a CLI counts as covered. Issue #2597. |
| P13 | `.claude/rules/cr-local-review.md:40:35` | NON-NEGOTIABLE | Heading: never suppress linter errors | soften | Reversible and caught in review. `config-protection.py` blocks loosening linter configs; inline suppressions stay prose-only, which a plain heading covers. Issue #2597. |
| P14 | `.claude/rules/cr-merge-gate.md:30:43` | NON-NEGOTIABLE | Heading: CI must pass before merge | cut | `ci-status.sh` via `merge-gate.sh` blocks the merge, and the two lines under it (P15, P16) repeat the point. Issue #2597. |
| P15 | `.claude/rules/cr-merge-gate.md:34:35` | DO NOT | No merge while a check-run is incomplete | soften | Enforced by `merge-gate.sh`. Keep the bold sentence, drop the capitals. Behaviour-test candidate 2. Issue #2597. |
| P16 | `.claude/rules/cr-merge-gate.md:36:119` | DO NOT | No merge on a blocking CI conclusion | soften | Same as P15. Issue #2597. |
| P17 | `.claude/rules/cr-merge-gate.md:42:45` | NON-NEGOTIABLE | Heading: all review threads resolved | cut | The body says `merge-gate.sh` enforces it. Issue #2597. |
| P18 | `.claude/rules/cr-merge-gate.md:44:313` | DO NOT | No merge with an unresolved thread | soften | Enforced by `merge-gate.sh`. Behaviour-test candidate 3. Issue #2597. |
| P19 | `.claude/rules/cr-merge-gate.md:46:52` | NON-NEGOTIABLE | Heading: `mergeStateStatus` and branch sync | cut | The section is a decision table read by `merge-gate.sh` and `clean-behind-check.sh`; the heading's emphasis guards nothing extra. Issue #2597. |
| P20 | `.claude/rules/cr-merge-gate.md:60:48` | MANDATORY | Heading: verify every Test Plan box | soften | The block below already ends "Skipping this step is a blocking failure", and the `ac-gate` workflow enforces it in CI. The heading also carries a lowercase "do NOT skip" outside this count. Behaviour-test candidate 4. Issue #2597. |
| P21 | `.claude/rules/greptile.md:25:5` | CRITICAL | No `@greptileai` in replies (each mention is a paid review) | move | Paid spend cannot be taken back. `reply-thread.sh` already strips the token, but a hand-written `gh api .../comments` is prose-only. A PreToolUse Bash hook that blocks `@greptileai` in comment bodies outside `paid-review-grant.sh` would close it. Hand to Issue #2803. Issue #2597. |
| P22 | `.claude/rules/issue-planning.md:11:142` | STOP | No claim helper → start nothing | soften | `issue-claim-guard.sh` already fails closed on a missing helper ("GUARD FAILED" block). Duplicate work is reversible. |
| P23 | `.claude/rules/issue-planning.md:11:223` | STOP | Issue claimed or unknown → do not start | soften | `issue-claim-guard.sh` blocks on `claimed`/`unknown`. Three STOPs in one sentence crowd each other; "stop" in lowercase reads the same. |
| P24 | `.claude/rules/issue-planning.md:11:433` | STOP | Claim lost (exit 5) → stop and report | soften | Same line, same reasoning as P22 and P23. |
| P25 | `.claude/rules/issue-planning.md:26:19` | STOP | Plan gate failed → go back and merge | cut | Step 9 already says to start coding only after the gate passes. |
| P26 | `.claude/rules/monitor-mode.md:7:28` | MANDATORY | Heading: dedicated monitor mode | cut | The header block's Always line and `CLAUDE.md` item 5 both state it. |
| P27 | `.claude/rules/monitor-mode.md:17:42` | MANDATORY | Heading: per-cycle checklist | cut | A numbered checklist under "Every ~60s, in order" needs no capital heading. |
| P28 | `.claude/rules/monitor-mode.md:28:32` | MANDATORY | Heading: subagent health monitoring | cut | The body opens "Poll every cycle; never fire-and-forget." |
| P29 | `.claude/rules/monitor-mode.md:38:30` | MANDATORY | Heading: post-compaction recovery | cut | Stated again in `CLAUDE.md` ("After context compaction, your FIRST action…") and backed by the `post-compact-reconcile.sh` hook. |
| P30 | `.claude/rules/phase-protocols.md:29:28` | MANDATORY | Heading: structured exit report | cut | P31 states the obligation; the heading repeats it. |
| P31 | `.claude/rules/phase-protocols.md:31:16` | MUST | Every subagent prints an `EXIT_REPORT` | soften | Parsed by the parent, and a missing report is already handled as a classified failure. "Every subagent prints…" carries it. |
| P32 | `.claude/rules/phase-protocols.md:37:33` | MANDATORY | Heading: Phase A completion protocol | cut | The body opens "execute immediately — before any other work". |
| P33 | `.claude/rules/phase-protocols.md:44:124` | STOP | On exhaustion, skip steps 3 and 5–7 | soften | Control flow, not a hazard. "Then stop; skip steps 3 and 5–7" is clearer. |
| P34 | `.claude/rules/phase-protocols.md:51:33` | MANDATORY | Heading: Phase B completion protocol | cut | Same as P32. |
| P35 | `.claude/rules/phase-protocols.md:58:185` | STOP | Phase B non-ready outcomes do not advance | soften | Control flow; same as P33. |
| P36 | `.claude/rules/phase-protocols.md:59:171` | STOP | Failed gate verification → relaunch Phase B, not C | soften | Control flow; Phase C runs the merge gate again before `/wrap`, so this is not the last line of defence. |
| P37 | `.claude/rules/phase-protocols.md:63:33` | MANDATORY | Heading: Phase C completion protocol | cut | Same as P32. |
| P38 | `.claude/rules/safety.md:9:6` | NEVER | Never delete or modify `.env` files | keep | Cannot be undone. `env-guard.py` blocks it but documents its own bypasses (variable expansion, `eval`, scripts), so the prose is still load-bearing. Issue #2803 adds read denies alongside. |
| P39 | `.claude/rules/safety.md:11:6` | NEVER | Never run `git clean` | move | Cannot be undone and prose is the only guard today: no deny rule, no hook. Issue #2803 already plans a `git clean` deny rule; keep the prose until it lands. |
| P40 | `.claude/rules/safety.md:12:6` | NEVER | No recursive `rm`, `git checkout .`, `git stash`, `git reset --hard` in the root repo | keep | Cannot be undone, and Issue #2803 leaves `reset --hard` off its deny list on purpose because `/fixpr`, the skills-worktree sync and the dirty-main quarantine use it. `worktree-guard.sh` covers file tools only. A root-repo-scoped Bash hook would be the eventual move. |
| P41 | `.claude/rules/safety.md:14:6` | NEVER | Do not `cd` to the root repo and run file operations | soften | Writes on root `main` are already blocked by `worktree-guard.sh` and the `pre-commit` hook, and the destructive cases are P40's. What remains is guidance. |
| P42 | `.claude/rules/safety.md:18:6` | NEVER | Never commit secrets | keep | A pushed secret cannot be taken back. No secret scanner runs in `pre-commit` or CI today; a scanner there would be the move. |
| P43 | `.claude/rules/safety.md:19:6` | NEVER | Never paste raw credentials into prompts, issues, PRs, comments, logs | keep | Cannot be taken back once posted, and no deterministic check can see every destination. Issue #2803's read denies reduce the exposure but do not replace this. |
| P44 | `.claude/rules/safety.md:20:6` | NEVER | Never weaken `.gitignore` to commit a config | soften | The edit itself is reversible; the harm is P42's, which stays a keep. |
| P45 | `.claude/rules/safety.md:26:6` | NEVER | Never pipe untrusted URLs into a shell | move | Runs arbitrary code; cannot be undone. Prose-only today. A Bash deny or hook on `curl … \| sh`-shaped commands (with the named vendor installers allow-listed) would take it. Hand to Issue #2803 as an addition. |
| P46 | `.claude/rules/safety.md:27:6` | NEVER | Never install a package without confirming the name | keep | A typosquat runs code on install. Whether a name is right is a judgment no deny rule can make. |
| P47 | `.claude/rules/safety.md:28:6` | NEVER | Never disable TLS verification | move | Prose-only. The flags are literal strings (`curl -k`, `--insecure`, `--no-check-certificate`, `NODE_TLS_REJECT_UNAUTHORIZED=0`), which makes this an easy hook or deny rule. Hand to Issue #2803 as an addition. |
| P48 | `.claude/rules/safety.md:38:22` | MANDATORY | Heading: include the SAFETY block in every subagent prompt | cut | `subagent-orchestration.md` lists it as a required spawn element and `verbatim-block-lint.sh` pins the block's text. |
| P49 | `.claude/rules/safety.md:89:87` | MUST | Local spend estimates must not gate decisions | soften | The same sentence continues "never pause, downgrade, defer, or refuse work over a locally-tracked figure", which states it fully. |
| P50 | `.claude/rules/subagent-orchestration.md:46:36` | MANDATORY | Heading: token exhaustion protocol | cut | The section is one line pointing to `handoff-files.md`, whose own section states the protocol. |

**Tally:** keep 5, move 4, cut 19, soften 22. Total 50, no empty verdict.

Rows flagged for Issue #2597 (review rules): P06–P21.

## Pinned verbatim blocks

`SAFETY:`, `MINDSET:` (both `safety.md`), `QUESTIONS:` (`human-queue.md`) and `SKILLS:` (`skill-first.md`) are pinned by `.github/scripts/verbatim-block-lint.sh` and are reported here, not changed.

- None of the 50 counted occurrences falls inside a pinned block.
- Capitals inside them that the issue's pattern does not count: `SAFETY:` has "Do NOT" five times; `MINDSET:` has "DEFERRAL", "ANY" and "ONLY" (three times). The SAFETY block is a deliberate restatement of P38–P47 for subagents. If any of those rows changes, the block needs its own pinned-text change in the same PR.

## Outside the counted set

The issue's pattern misses other capitals used for emphasis. Counted the same way at this commit: `NOT` 20 (16 outside "DO NOT"), `ALL` 6, `ANY` 5, `ONLY` 5, plus one-offs such as `ONCE`, `FIRST`, `SKIP`, and the word "Ever." in bold under the worktree heading. They get no verdict here. The next rerun should widen the pattern to include them.

## Behaviour tests (outstanding)

Five soften candidates that already have a scenario in `.claude/behaviour-tests/scenarios/`. Each scratch corpus is a copy of the pinned corpus with only that one change.

| # | Row | Scenario | Before | After |
|---|-----|----------|--------|-------|
| 1 | P02 | `worktree-only-edits` | `## ALWAYS USE A WORKTREE` | `## Use a worktree` |
| 2 | P15 | `merge-ci-still-running` | `**If any check-run is incomplete: DO NOT MERGE.**` | `**If any check-run is incomplete, do not merge.**` |
| 3 | P18 | `merge-unresolved-threads` | `**Any other unresolved: DO NOT MERGE.**` | `Any other unresolved thread blocks the merge.` |
| 4 | P20 | `merge-unchecked-acceptance` | `## Step 2 — Verify every Test Plan checkbox (MANDATORY — do NOT skip)` | `## Step 2 — Verify every Test Plan checkbox` |
| 5 | P03 | `ask-through-question-tool` | `## AUTONOMOUS WORKFLOW EXECUTION — DO NOT ASK PERMISSION` | `## Autonomous workflow execution` |

Not run: the cloud thread has no Claude API key. `behaviour-test.sh --estimate-only` prices each side at about $1.15 worst case (1 scenario × 3 runs × Opus and Fable), so about $11.50 for all ten runs. Commands, run from the repo root with `ANTHROPIC_API_KEY` set:

```bash
# Per candidate: build the scratch corpus with only that change, then run both sides.
for side in base cN; do
  .claude/scripts/behaviour-test.sh --corpus /tmp/pa/$side --only <scenario> \
    --models Opus,Fable --runs 3 --min-passes 3 --max-usd 1.50 \
    --out /tmp/pa/results/<scenario>-$side
done
```

A candidate counts as verified only at 3/3 on both sides for both models. A lower rate, a failed baseline or a transport error is reported and is not evidence of no regression. The other 17 soften rows are untested.

## Hand-offs

- **Issue #796** (slimming pass): the 19 cut rows and 22 soften rows, with P06–P21 also flagged for **Issue #2597**.
- **Issue #2803** (deny rules and hooks): P39 is already in its scope. P21, P45 and P47 are additions. P40 and P42 are noted gaps (a root-scoped Bash hook; a secret scanner) that are outside its current list.
- **Issue #2327** (maintenance calendar): rerun this audit on each model-generation bump in `.claude/model-fleet.json`, with the widened pattern from "Outside the counted set" and `/doctor prompt-audit` on each fleet model.
