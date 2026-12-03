# PM shared config module hotspot decision

Issue #2574. KEEP `.claude/skills/pm/modules/shared/config.md` as one module. No change to the module.

## What touched the file

PR #2389 created the file on 2026-11-14 by moving the PM config bootstrap and refresh out of the retired `/pm-handoff` skill. It held 3,757 words and 354 lines. That commit touched 30 files, above the detector's 20-file sweep threshold, so it is not counted. Six PRs have touched the file since. Checked per commit with `git show --numstat`, `git show -U0` hunk positions and `git show "${SHA}:.claude/skills/pm/modules/shared/config.md" | wc -w`.

| PR | Change | Where | Lines (+/-) | Words after |
|---|---|---|---|---|
| #2414 | Refresh runs automatically at every cold or resumed start (Issue #2405) | Intro, Step 1, one sentence after the Step 2d template, Step 3 intro, a scan-health note for 3c and 3d, Steps 3e–3g | +52/-18 | 4,488 |
| #2451 | Run modes set the pipeline width | One line of the Step 2d template (`## Active work` notes) | +1/-1 | 4,500 |
| #2480 | `refresh config` matches only as the whole argument (Issue #2417) | Intro line | +1/-1 | 4,527 |
| #2505 | Bootstrap publishes through a stage file without replacing a concurrent winner (Issue #2401) | Step 1 probe, Step 2d, new Step 2e | +60/-4 | 4,955 |
| #2511 | PR claim line on every PR path (Issue #2356) | One line of the Step 2d template (`## Workflow Rules`) | +1/-1 | 5,003 |
| #2619 | Rank reads config sections from one snapshot (Issue #2452) | Last line of Step 2e | +1/-1 | 5,020 |

The issue named five PRs because #2619 merged after it was filed. `git log` on the path shows no other commit in the window.

Two PRs carry real bodies, and they sit in different steps. #2414 added automatic mode to the refresh (Step 3). #2505 closed a race in the bootstrap (the Step 1 probe, Step 2d and the new 2e). Each fixed its own problem. They overlap on one line: Step 1's `MODE == BOOTSTRAP` bullet, which #2414 reworded to say a resumed start never bootstraps and #2505 extended to say a dangling symlink is not absent. Step 1 is the dispatch both paths pass through, so a one-line note there is the expected cost of either feature, not a sign that the two paths are tangled.

The other four are one-line edits made by features whose owners live elsewhere. #2451 (run modes) and #2511 (PR claim line) each changed the default text the bootstrap template writes. #2480 changed how `/pm` parses its arguments and updated the intro line that restates it. #2619 changed `rank:load` and named its re-read at the end of Step 2e. The intro line was edited twice (#2414, #2480), each time to restate a trigger that `/pm` `SKILL.md` owns.

No conflict rounds are recorded for this file. That signal reads session state and can under-report. #2480, #2505 and #2511 merged on the same day, 2026-11-19, so a conflict between them was possible. None was recorded, but that does not prove none happened.

## Why KEEP

Only one line churned twice for the same reason: the intro line, which restates the refresh trigger, changed with the trigger in #2414 and #2480. That costs one line per trigger change, and a split would not remove it. Replacing the restatement with a pointer to the trigger in `/pm` `SKILL.md` would; that is the fix to make the next time the line has to change. Each of the two features rewrote its own step once. The template edits are the cost of the template being the default text of a live config file: when a workflow rule changes, the default that new repos receive has to change with it. Moving the template to another file would move those one-line edits with it, not remove them.

The module is one route. `dispatch-module.sh` maps `shared:config` to this file alone, and every caller enters it at Step 1, which picks bootstrap, refresh or return. Steps 2b and 2c hold the infrastructure and architecture scans; Steps 3c and 3d reuse them by reference (3c names Step 2b's signal table as "the single copy of those rules"). Splitting bootstrap from refresh would make that reuse a cross-file link.

The file is 5,020 words and 444 lines. By measured span: intro 169 words, Step 1 340, Step 2 through 2c 288, Step 2d 932 (840 of them the template), Step 2e 555, and Step 3 2,736. Step 3 is the largest, and it grew once, in #2414.

Rejected alternatives:

- **Split bootstrap (Step 2) and refresh (Step 3) into two routes.** The churn does not ask for it: each step was edited by one feature. A split adds a route to `dispatch-module.sh`, `/pm` `SKILL.md`'s routing table, `pm-dispatch-module.test.sh` and the route model in `pm-split-verbatim-check.test.sh`, and turns the shared scan into a cross-file reference.
- **Move the Step 2d template into its own file.** The two template edits were one line each, and they would land in the new file instead. Two suites pin template text in this path (`issue-area.test.sh`, `claim-renewal-wiring.test.sh`).
- **Extract the shared scans (Steps 2b and 2c) to a reference.** No PR in the window edited them.

CodeRabbit's plan also proposed three wording fixes in this file. One is wrong: the Step 3f gate cites "Step 3e item 8", and Step 3e has eight items. The other two are real leftovers from the move out of `/pm-handoff`: Step 3a's duplicate-section paragraph still says "continue to Step 4" and "the handoff", and Step 3a's non-canonical note says "neither" and "both" about three sections. They are filed as Issue #2752 rather than fixed here, so this decision adds no touch to the file.

## Contracts kept

- The `shared:config` route in `.claude/skills/pm/scripts/dispatch-module.sh`, the config-refresh row in `/pm` `SKILL.md`'s routing table, and `pm-dispatch-module.test.sh`'s route trace.
- The `pm-config-bootstrap-publish` test anchor that `pm-config-bootstrap.test.sh` extracts, and its Step 1 `-L` probe check.
- The `pm-rank-load-config` mention `pm-rank-config.test.sh` greps for.
- The template text pinned by `issue-area.test.sh` and `claim-renewal-wiring.test.sh`, and the routes `pm-split-verbatim-check.test.sh` asserts.
- The callers' entry points: `rank/load.md` (bootstrap on `missing`) and `resume/load.md` (no bootstrap on resume).

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `b98ce402` scanned 410 PRs. It reported `truncated=false` and `existing_lookup_failed=false`, and 327 hotspots, all listed. This file counted 6 PRs (#2414, #2451, #2480, #2505, #2511, #2619), with score 6 and no conflict rounds. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back. A recorded conflict brings it back at any score.

Reconsider if a conflict is recorded on this file, if a second feature lands in Step 3 or in the bootstrap publish, if PRs start editing bootstrap and refresh together, or if a caller other than `/pm` starts routing here.

If that happens, split as follows. Move Step 3 into `shared/config-refresh.md` under a new `shared:config-refresh` route, leaving Step 1's dispatch here. Add the route to `dispatch-module.sh`, `/pm` `SKILL.md`'s routing table and `pm-dispatch-module.test.sh`. Keep one copy of the Step 2b and 2c scans and link to it. Repoint `pm-split-verbatim-check.test.sh` and any suite that reads the refresh text. Before merging, run every suite listed under Contracts kept under `/opt/homebrew/bin/bash`.
