# Corpus markdown audit — 2026-12-02 (Issue #2596)

> **Point-in-time record.** What `/markdown-audit` found across the corpus at
> snapshot `3ee857b27290205c1d643ecd8207eb1d06244570` (`origin/main`,
> 2026-12-02). Line numbers refer to that snapshot. This record changes no rule,
> skill or reference text; the trims are filed as their own issues below.

## How it was run

`/markdown-audit` (installed copy, `mdaudit.py` from the skills worktree), in
load-frequency order, each run with `--no-file` so filing went through one
grouped `/issue-maker` pass afterwards. Judgment came from read-only
`researcher` agents (Sonnet) briefed with the skill's level rubric; every
proposed finding was then checked against the file before it was kept.

| Group | Run target | Levels | Files | Pairs reviewed (L6 / L7) | Pairs dropped by the 40-pair limit (L6 / L7) |
|-------|-----------|--------|-------|--------------------------|----------------------------------------------|
| Always-loaded | `.claude/rules` | 1–7 | 20 | 4 / 40 | 0 / 65 |
| Always-loaded | `CLAUDE.md` | 1–7 | 1 | 0 / 10 | 0 / 0 |
| Skills | `.claude/skills` | 6–7 | 103 | 40 / 40 | 234 / 595 |
| Reference | `.claude/reference` | 6–7 | 312 | 40 / 40 | 1,034 / 1,554 |

Every briefed file-level and pair was reviewed (0 unreviewed). Each run ended
with `verify-unchanged` → `UNCHANGED`. Reports are stored outside the checkout
under `~/.claude/reports/markdown-audit/20261202T2035*` (one per run).

### Coverage split (not audited in this run)

The skills group (~330,000 words) and the reference group (~531,000 words) were
too large for one run at every level, so they were split as the issue allows:

- **Covered:** levels 6–7 (sibling and cross-repo duplication) for
  `.claude/skills/` and `.claude/reference/` (including `catalog/` and
  `diagrams/`), over the 40 highest-scoring candidate pairs per level.
- **Not covered:** levels 1–5 for any skill or reference file; `desk/skill/`
  (22 files, a separate group — its snapshot was taken but never briefed);
  the dropped candidate pairs in the table; `.claude/agents/`,
  `.claude/hooks/README.md` and other Markdown except as the other side of a
  reviewed pair. Follow-up: Issue #2703.

## Always-loaded group: words and headroom

Always-loaded corpus at the snapshot: **12,972 words** (`CLAUDE.md` 1,458 +
20 rule files) against the 13,000-word hard limit — **28 words of headroom**.

Accepted always-loaded findings touch **3,491 words** of always-loaded lines:
2,171 on lines proposed for cutting or merging away and 1,320 on lines proposed
for moving to `.claude/reference/`. Moved text also frees the budget, less the
pointer left behind.

| File | Removable | Movable |
|------|-----------|---------|
| `CLAUDE.md` | 416 | 297 |
| `safety.md` | 340 | 218 |
| `cr-merge-gate.md` | 378 | 0 |
| `cr-github-review.md` | 309 | 54 |
| `subagent-orchestration.md` | 243 | 231 |
| `scheduling-reliability.md` | 7 | 262 |
| `main-hygiene.md` | 168 | 0 |
| `issue-planning.md` | 0 | 92 |
| `cr-local-review.md` | 37 | 50 |
| `monitor-mode.md` | 35 | 46 |
| `trust-dialog-fix.md` | 77 | 0 |
| `repo-bootstrap.md` | 53 | 17 |
| `handoff-files.md` | 12 | 53 |
| `phase-protocols.md` | 58 | 0 |
| `skill-first.md` | 38 | 0 |

**These are upper bounds.** The engine counts every word on an affected line,
so a sentence cut on a line with other sentences counts the whole line, and
each move leaves a pointer. Resulting headroom if every finding landed:
**at most 28 + 3,491 = 3,519 words**. A working estimate is about half that,
**roughly 1,500–1,800 words**, once sentence-level counts and pointers are
netted. Each filed issue's PR records the measured before/after count.

Skills (levels 6–7) and reference (levels 6–7) findings cover 5,116 and 3,363
words of affected lines respectively; neither group is always-loaded, so those
are drift fixes, not headroom.

## Findings filed

| Issue | Group | Scope |
|-------|-------|-------|
| Issue #2696 | Always-loaded + hooks README | Four stale or contradictory instructions (timestamps, post-compact heartbeat, local-review timeout, dead "§Three-Tier" pointer). Fixes, not trims; need not wait for behaviour tests. |
| Issue #2697 | Always-loaded | `CLAUDE.md` repeats and orchestration-only text (≤713 words). |
| Issue #2698 | Always-loaded | Review rules (`cr-merge-gate`, `cr-github-review`, `cr-local-review`), ≤828 words; feeds the Issue #2597 pilot. |
| Issue #2699 | Always-loaded | `safety.md` and orchestration rules, ≤2,050 words. |
| Issue #2700 | Skills | Closing-reference refusal recipe pasted in seven places; re-entry and code-owner re-trigger restatements. |
| Issue #2701 | Skills + agents | Other copied passages (verdict-flag gloss, "Human output" banner, table-freshness, per-mode width, merge-authority line, `/pr-monitor-and-manage` and `/pm` day modules vs their references, and more). |
| Issue #2702 | Reference | Live reference files restating each other. |
| Issue #2703 | Coverage | Levels 1–5 for skills and reference, `desk/skill/`, and the dropped pairs. |

Overlap: Issue #796 (weekly slimming) stays the recurring pass; Issues #2697–#2699
feed its checklist rather than duplicate it. Issue #2597 (test-gated rewrite of
the review rules) asks to start after this audit; Issue #2698 is that cleanup.

## "Past decisions" placement (PR #2566)

PR #2566 moved the "Past decisions" paragraph from `.claude/rules/human-queue.md`
to `.claude/reference/unattended-mode.md` §Past decisions (line 110), leaving the
one-liner at `human-queue.md:32`.

**Recommendation: keep it in `unattended-mode.md`.** The one-liner keeps the
core duty (read the memory note, brief and issue before asking; the task beats
memory). What only the reference carries — read the full note rather than the
index line, flag doubt, rewrite `MEMORY.md` when a decision is superseded — is
not safety-relevant and is reversible, and restoring it would cost words the
always-loaded corpus does not have. If agents are seen skipping it, the fallback
is one more clause in the rule, not the full paragraph.

## Rejected or withdrawn proposals

| Proposal | Reason |
|----------|--------|
| Cut the `CLAUDE.md` Rule Files table (lines 98–109) | Caller contract: `rule-lint.sh` checks the table against `.claude/rules/`. |
| Cut `CLAUDE.md:62` (run mode changes only from live chat) | Caller contract: `pm-run-mode-contract.test.sh` reads the line; the move in Issue #2697 stops at line 61. |
| Cut a phrase in `safety.md:85` | Inside the paid-review section kept as a non-negotiable rule; saving is a few words. |
| Move all of `safety.md:55–95` / split the whole file (levels 4–5) | Subsumed by the narrower quota-section move (lines 87–95) in Issue #2699; the capability-ladder MINDSET block is a verbatim contract. |
| Shorten `trust-dialog-fix.md:4` Ask-first line to "Never." | Header shape is shared by every rule file; saving is trivial. |
| `wave/SKILL.md:303` "contradicts" `/subagent` width | On reading, "default 4" is cheap mode in an unconfigured repo; kept only as a duplicate in Issue #2701. |
| Whole-file or whole-page `keep` rows (`CLAUDE.md:1–50`, `phase-protocols.md`, `repo-bootstrap.md`, `scheduling-reliability.md:19–42`, `pm/SKILL.md:570–575`) | Not findings; they only masked narrower proposals inside the same range. |

## What not to change

Kept on review (caller contracts or deliberate restatements): the SAFETY, MINDSET,
QUESTIONS and SKILLS fenced blocks; `CLAUDE.md` merge authorization (lines 1–9)
and the AWS toolkit block; `AGENTS.md` (managed copy of
`agent-issue-claims-block.md`); the `/merge` and `/wrap` physical-clone binding
blocks (test anchors); `/pause` and `/pm` restatements of `CLAUDE.md` stop rules
at their enforcement points; the `local-review-cli-failure-modes.md` 403
no-credentials carve-out; and all dated hotspot-decision and audit records whose
overlap is template headings.
