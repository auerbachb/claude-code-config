# Board skill hotspot decision

Issue #2497. KEEP `.claude/skills/board/SKILL.md` as one file. No change to the skill.

## What touched the file

PR #1599 created the skill on 2026-09-03 at 734 lines. Every counted PR since 2026-11-05 adds or adjusts one board feature. Checked per commit with `git show --numstat`, `git show -U0` hunk positions and `git show <SHA>:.claude/skills/board/SKILL.md | wc -w`.

| PR | Change | Board lines (+/-) | Words after |
|---|---|---|---|
| #2046 | Round membership kept per session | +46/-22 | 8,475 |
| #2197 | Refill slot census under the table | +29/-0 | 8,638 |
| #2210 | Queued rows from the standing queue | +22/-9 | 8,711 |
| #2382 | `/status` renamed to `/pr-status` | +1/-1 | 8,711 |
| #2397 | Model column | +59/-6 | 9,197 |
| #2399 | Actual against plan, with a round roll-up | +104/-6 | 9,975 |
| #2436 | `Mode:` label | +10/-3 | 10,062 |
| #2617 | Other repos' pre-PR agents no longer counted | +8/-7 | 10,061 |

Two more commits touched the file in the window but are not counted. #2079 changed 62 paths, so the detector drops it as a sweep. #2687 (+77/-8, 10,505 words after) merged on 2026-12-02 with no `(#N)` in its squash subject, so the git source cannot attribute it.

The edits fall in three places. Steps 2 and 3, membership: #2046, #2210, #2617. Step 4, the render: #2197, #2397, #2399, #2436, #2687. Step 0, helper resolution: one line each from #2397, #2436 and #2687 for the helper each one added. #2382 is a one-line rename.

No conflict rounds are recorded for this file. That signal can under-report. The review findings on #2397 and #2399 were correctness findings, not merge conflicts. The clash behind #2382 was a command name, not a Git conflict.

## Why KEEP

The skill is one linear procedure: resolve tooling, resolve repo and session, gather state, choose rows, render, record freshness. Every `/board` run needs every step, so splitting it into modules loads the same text from more files. `/pm`, `/issue-maker` and `/go-on` split because a run needs only one mode or phase. A board run needs all of them.

The size is real but not unusual. The file has 10,505 words and 1,146 lines. Six skills are larger: `babysit-pr`, `pr-monitor-and-manage`, `pause-resume`, `wrap`, `leave-by` and `subagent` (31,948 words). The November audit (`large-file-audit-2026-11.md`, row 45) measured 8,475 words and chose "leave". Growth since then is about 2,000 words from four features (#2397, #2399, #2436, #2687).

Rejected alternatives:

- **Split into `board/modules/` behind a dispatcher.** Every run would read most modules. `skill-portability-lint.sh` guards module trees only for `issue-maker`, `pm` and `go-on`, so a split would also need lint changes.
- **Move the Model-cell and actual-vs-plan blocks into `.claude/scripts/` helpers.** Deferred, not rejected. These blocks read the row's repo, its membership record and its timing, which Steps 2 and 3 set. Six suites extract fenced blocks from the skill and test them in place: `board-model-cell`, `board-actual-vs-plan`, `board-round-render`, `board-round-membership`, `board-meta-cache` and `pm-standing-queue`. A move would rewrite those suites with no conflict cost to recover.

## Contracts kept

- The "Running now" table columns `/subagent` and `/pm` also render.
- Each row stays bound to its own repo under `--all-repos`.
- Membership (the recorded round) stays separate from liveness (agents, `prs` phase, merge reads).
- Recording freshness in Step 5 is the skill's only write.
- The fenced blocks the six suites extract keep their anchors.

## Baseline

On 2026-12-02 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `3a70ad30` scanned 402 PRs. It reported `truncated=false` and `existing_lookup_failed=false`, and 321 hotspots, all listed. The board counted 8 PRs (#2046, #2197, #2210, #2382, #2397, #2399, #2436, #2617), with score 8 and no conflict rounds. The issue named 7 because #2617 merged after it was filed. The baseline is score 8 and count 8. A zero-conflict score of 16 brings the decision back. A recorded conflict brings it back at any score.

Reconsider if a conflict is recorded on this file, if later PRs keep editing the same Model or actual-vs-plan block (then move that block into a helper and point its suite at the helper), or if a board run stops needing every step.
