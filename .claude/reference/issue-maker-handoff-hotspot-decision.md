<!-- churn-hotspot: .claude/skills/issue-maker/modules/handoff.md -->
# `issue-maker` handoff module hotspot — KEEP

Reference for Issue #2583. Not auto-loaded.

| Field | Value |
|-------|-------|
| **Verdict** | KEEP. No split. One selector lock added. |
| **Decided** | 2026-12-02 |
| **Issue** | #2583 |
| **Target** | `.claude/skills/issue-maker/modules/handoff.md` |
| **Reporter** | `/wrap` churn detection after PR #2576 merged |
| **Filing snapshot** | 5 distinct merged PRs since 2026-11-05: #1931, #2093, #2335, #2553, #2576. The issue text does not record a score or a conflict count. |
| **This adjudication** | Line counts below are `git show --numstat` on each squash commit. `churn-hotspots.sh --json` was not run, so no score and no conflict-round count are recorded, and `churn-hotspot-baselines.json` is unchanged. |

## What the file is

`handoff.md` is one ordered chip-handoff contract: reserve a slot, launch, record the receipt, and replay it. `.claude/scripts/tests/issue-maker-log-scoping.test.sh` ends by running `tests/test-issue-maker-dispatch.sh`, which executes those stages from this module. The headings look separable. The tests and the five counted PRs treat them as one state transition.

## Churn attribution

Creation is PR #1879 (the module split, +320/−0, 2026-10-31), before the filing window. PR #2079 (+5/−5, 2026-11-09) is the skill-helper sweep `Keep skill helper resolution working without HOME`, not a design change in this module. Neither is one of the five counted PRs.

| PR | Commit | Δ in this file | What changed |
|----|--------|----------------|--------------|
| #1931 | `a3466dc5` | +8/−0 | Defect fix. An unset `CHIP_TOOL_AVAILABLE` is false, and both uncounted paths say `DEGRADED`. |
| #2093 | `8ac2031e` | +2/−2 | Claim contract. The chip claim survives worktree creation. |
| #2335 | `2613b633` | +1/−1 | Claim contract. Issue-branch work requires a verified claim. |
| #2553 | `f60aafc9` | +2/−2 | Same handoff. Offer a design doc before an oversized chain. |
| #2576 | `e401273f` | +25/−4 | Same handoff. Point a big capture at `/pm epic`. |

Two later squash commits touched the same file after filing. They are the same contract, not a new seam:

| PR | Commit | Δ in this file | What changed |
|----|--------|----------------|--------------|
| #2644 | `6e02dff0` | +3/−3 | Epic scope stays in the session that owns it. |
| #2659 | `d56fc4dc` | +4/−4 | The chip card names the live tool. |

No counted commit reverts another counted commit. Conflict rounds from the session-state ledger were not read.

## Options

1. **KEEP (chosen).** Leave the module intact. Lock the one real gap: a change that touches only this file must still run the behavioral wrapper.
2. Extract the prompt template. The dispatch suite and the portable export already read this file. A second copy adds a missing-source failure and no second consumer.
3. Extract replay into its own module. Replay is the last stage of the same receipt the launch writes.
4. Split reserve, launch, and cleanup. Those are the order of one transition. A split adds a loader and a lint for a boundary the tests already cross.

## The selector gap

At filing, the wrapper's header named `batch.md`, `update.md`, `coherence.md`, and `doc-gate.md` so CI would select it, and did not name `handoff.md`. The selector indexes every whole token in a suite, including comments, and a docs file selects every undeclared suite that names its basename. Without `handoff.md` in that header, a pull request that changed only this module did not select `.claude/scripts/tests/issue-maker-log-scoping.test.sh`.

PR #2586 (commit `d45a167f`, 2026-12-01) added the comment `# CI selection: epic-offer.md handoff.md` while changing epic-offer behavior. That closed the gap. This issue locks it. `.github/scripts/tests/issue-maker-handoff-selection.test.sh` runs the real selector on `.claude/skills/issue-maker/modules/handoff.md` and requires the wrapper in the selection, and requires the wrapper to keep `handoff.md` as a whole token. `handoff.md` itself is unchanged.

## Reconsider

Look again when any of these is true:

- A conflict round on this file is recorded in the detector ledger.
- A second production caller executes one stage without the dispatch suite.
- The selection test fails because the basename token was removed.

Until then, a split is cost with no measured benefit.
