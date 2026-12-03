# PM output templates hotspot decision

Issue #2534. KEEP `.claude/reference/pm-output-templates.md` as one file. No change to the templates.

## What touched the file

PR #833 created the file on 2026-07-30 by moving the Step 1B.5 formatting blocks out of `pm/SKILL.md`. It held 842 words when the window opened on 2026-11-05. Six PRs have touched it since. Checked per commit with `git show --numstat`, `git show -U0` hunk positions and `git show <SHA>:.claude/reference/pm-output-templates.md | wc -w`.

| PR | Change | Lines (+/-) | Words after |
|---|---|---|---|
| #2168 | Suggested Next Issues: initial batch filled to the pipeline limit | +4/-2 | 864 |
| #2169 | PM progress report section added (Issue #2160) | +113/-0 | 1,563 |
| #2213 | Persistent project board section added (Issue #2162) | +136/-0 | 2,444 |
| #2216 | Progress report made default-on (Issue #2214) | +20/-10 | 2,510 |
| #2384 | Forgotten-PR block renders only when non-empty | +3/-3 | 2,547 |
| #2658 | Hourly "Running now" table floor added to the report rule | +1/-1 | 2,621 |

The detector counts all six. `git log` on the path shows no other commit in the window, so none was dropped as a sweep or for a squash subject without `(#N)`. The issue named five because #2658 merged after it was filed.

The edits fall in two places. Lines 1–115, the Step 1B.5 ranking templates: #2168 and #2384. Lines 116–373, the report and board: #2169, #2213, #2216 and #2658. #2169, #2213 and #2216 are one feature chain that merged on one day, 2026-11-11. It added the report, then the board, then turned the report on by default. Those three PRs account for 1,646 of the 1,779 words gained.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. #2213 and #2216 were open at the same time, so a conflict between them was possible. None was recorded, but that does not prove none happened: one resolved before either PR closed would leave no trace here.

## Why KEEP

The growth came from a single burst. One feature chain added two sections in one day, and since then the edits have been one to three lines each. Nothing in the window points to two independent features competing for the same lines.

The file is small for a reference: 2,621 words and 373 lines. The two halves are about the same size. The ranking templates are about 900 words. The report section is about 850 words and the board section about 870.

A move costs more than it saves. Four test suites read this exact path. `pm-priority.test.sh` checks the ranking half. `pm-round-table-cadence.test.sh`, `pm-board-page.test.sh` and `tests/test_pm_report.py` check the report and board half. Two PM modules link to its section fragments: `pm/modules/flow/progress.md` (`#pm-progress-report`, `#persistent-project-board`) and `flow/launch.md` (`#persistent-project-board`). `portable-skill-resolution.md` lists it as a `pm` fallback file. The only lint that checks link fragments, `desk-docs-index-lint.sh`, covers desk docs alone, so a moved heading here would break those links silently.

Rejected alternatives:

- **Move the report and board sections into their own reference.** Deferred, not rejected. The two halves do have different readers. `rank/present.md` reads the ranking half, and `flow/progress.md` and `flow/launch.md` read the report and board. But the churn that would justify the move has already ended. A move would repoint three tests and three links to recover no conflict cost.
- **Split into three files: ranking, report, board.** Report and board share their triggers and gate evidence (`flow/progress.md` names both together), so separating them puts one decision in two files.

The opening line says the file holds Step 1B.5 templates, and the report and board sections are not Step 1B.5. This decision records that mismatch and leaves the text alone. Editing the line would be a seventh touch made only for wording.

## Contracts kept

- The `## PM progress report` and `## Persistent project board` headings, so the `#pm-progress-report` and `#persistent-project-board` fragments keep resolving.
- The file path the four suites read.
- The fenced blocks and headings those suites anchor on.
- The `portable-skill-resolution.md` inventory row.

## Baseline

On 2026-12-02 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `be2af281` scanned 401 PRs. It reported `truncated=false` and `existing_lookup_failed=false`, and 320 hotspots, all listed. This file counted 6 PRs (#2168, #2169, #2213, #2216, #2384, #2658), with score 6 and no conflict rounds. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back. A recorded conflict brings it back at any score.

Reconsider if a conflict is recorded on this file, if new feature work lands in the report or board sections, if PRs keep editing both halves at once, or if a skill outside `/pm` starts reading the file.

If that happens, extract as follows. Move `## PM progress report` and `## Persistent project board` verbatim into a new reference, such as `pm-report-board-templates.md`. Retarget the three links in `flow/progress.md` and `flow/launch.md`. Repoint the path in `pm-board-page.test.sh`, `pm-round-table-cadence.test.sh` and `tests/test_pm_report.py` at the new file. Add the new file's row to `portable-skill-resolution.md` and the catalog. Before merging, check that every moved fragment resolves under the checkout, worktree and installed-fallback layouts.
