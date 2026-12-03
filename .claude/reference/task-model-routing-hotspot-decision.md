# Task model routing reference hotspot decision

Issue #2549. KEEP `.claude/reference/task-model-routing.md` as one reference. One sentence that the router disproves was corrected in place. Routing policy, the four executable blocks, the mode-by-tier table, the escalation thresholds and the run-mode behaviour are unchanged, and `model-route.sh` and `lib/model-route.py` are not touched.

This is the first record for this file. The reference is live policy: every sub-agent launch runs its `task-model-route-dispatch` block, and its tables describe what `lib/model-route.py` (behind `model-route.sh`) decides. Agreement between the text and the router matters more than layout.

## What touched the file

PR #1978 created the file on 2026-11-07. Since 2026-11-05, `git log origin/main` on the path shows eight commits; the detector counts six. Two were skipped by design:

- **#1978** (`634574fe`) created the file inside the window (`created_in_window` true, `creation_pr` 1978), and creation is not counted.
- **#2079** (`8ff48b10`) touched 62 files, over the 20-file `--sweep-threshold`. Its change here guarded the two `$HOME` candidate paths in the `model-route-submission` block with `${HOME:+...}`.

Every counted squash subject ends in its `(#N)` PR marker. Three carry an issue number before it (`(#2301)` on #2314, `(#2471)` on #2490, `(#2488)` on #2615); the last marker is the PR. The issue was filed after PR #2535 merged and lists five PRs; #2615 merged on 2026-11-30, after the issue was filed, and is the sixth.

Each row was checked against that commit's `git show --numstat` and `git show -U0` hunks, with each hunk mapped to its enclosing heading in that commit's version of the file. "Lines / words after" is `git show "${SHA}:.claude/reference/task-model-routing.md" | wc -l -w`. Before #2314 the file was 278 lines and 2,087 words.

| PR | Merged | Files in PR | Sections touched | Change | Lines (+/-) | Lines / words after |
|---|---|---|---|---|---|---|
| #2314 | 2026-11-13 | 3 | Before each launch (two hunks); Capability gap (new) | A `capable: false` tier needs a recorded `capability_gap`, else it is disregarded (Issue #2301) | +43/-2 | 319 / 2,406 |
| #2355 | 2026-11-13 | 3 | Capability gap | `reason` names every disregarded tier, including one routing moved past | +2/-1 | 320 / 2,418 |
| #2447 | 2026-11-17 | 8 | Before each launch (three hunks); Run mode and issue tier (new); Capability gap; Creating or updating a Phase A handoff (retry paragraph) | Each PM run mode sets the starting tier per issue tier, and speed mode escalates after one failure | +39/-8 | 351 / 2,787 |
| #2490 | 2026-11-19 | 8 | Creating or updating a Phase A handoff (prose and `routed-handoff-write`) | Seed the lowercased `owner_repo` on a routed Phase A handoff write (Issue #2471) | +5/-3 | 353 / 2,853 |
| #2520 | 2026-11-19 | 9 | Title; Before each launch (five hunks); Run mode and issue tier; Parent choice (new); Capability gap (four hunks); State and dispatch integration; Attempt evidence and diagnosis | The router recommends and the launching thread decides: `parent_choice`, and `capable: false` honoured as the caller's judgment (Issue #2449) | +82/-30 | 405 / 3,382 |
| #2615 | 2026-11-30 | 4 | State and dispatch integration; Creating or updating a Phase A handoff (`model-route-request-file`, new); Before push, review and CI; Later pushes in the same phase (new, with `model-route-submission`) | `MODEL_ROUTE_REQUEST` is always a request file path, and later pushes rebuild it (Issue #2488) | +59/-9 | 455 / 3,705 |

The figures below are from `origin/main` at `84af7ec1`, before this change, measured with `sed -n <range>p | wc -l -w`. The twelve ranges cover all 455 lines; no line falls outside them.

| Section | Lines | Lines / words | Counted PRs that touched it |
|---|---|---|---|
| Title and scope paragraph | 1-6 | 6 / 39 | #2520 |
| Before each launch (request shape, result and exit codes) | 7-74 | 68 / 545 | #2314, #2447, #2520 |
| Run mode and issue tier (the mode-by-tier table) | 75-108 | 34 / 367 | #2447 (created), #2520 |
| Parent choice | 109-138 | 30 / 265 | #2520 (created) |
| Runtime precedence preflight | 139-153 | 15 / 119 | none |
| Capability gap | 154-196 | 43 / 368 | #2314 (created), #2355, #2447, #2520 |
| State and dispatch integration (`task-model-route-dispatch`) | 197-254 | 58 / 460 | #2520, #2615 |
| Creating or updating a Phase A handoff (`model-route-request-file`, `routed-handoff-write`) | 255-318 | 64 / 511 | #2447, #2490, #2615 |
| Attempt evidence and diagnosis | 319-378 | 60 / 460 | #2520 |
| Before push, review and CI | 379-396 | 18 / 173 | #2615 |
| Later pushes in the same phase (`model-route-submission`) | 397-444 | 48 / 300 | #2615 (created) |
| Measurement | 445-455 | 11 / 98 | none |

The six PRs come from three concerns:

- **What `capable: false` means** (#2314, #2355, #2520). #2314 required a recorded gap, #2355 sharpened the `reason` for disregarded tiers, and #2520 replaced the proof requirement with the caller's judgment and added the parent choice. Each moved the same rule, and #2520 reversed #2314.
- **Run modes** (#2447): one feature, the mode-by-tier table and speed-mode escalation.
- **Handoff and request-file mechanics** (#2490, #2615): the executable blocks Phase A and Phase B copy. #2490 seeded `owner_repo`; #2615 fixed a push-guard example that passed JSON text where a file path was needed.

Every counted PR changed the router or a state helper in the same commit (`lib/model-route.py` in #2314, #2355, #2447 and #2520; `handoff-state.sh` in #2490; the agent copies of the blocks in #2490 and #2615) and updated the reference to match. The churn is the policy changing, not the document being reorganised.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. #2490 and #2520 both merged on 2026-11-19; no conflict was recorded, but that does not prove none happened.

## Why KEEP

- **One contract, one reader path.** The request shape, the mode table, the parent choice, the capability rules, the dispatch block, the handoff write and the submission guard are read together by every launching thread. `/subagent`, `/pm`, `pmm-act.md` and the rules point at this one file rather than restating it.
- **The blocks are tested in place.** `model-route.test.sh` extracts `task-model-route-dispatch`, `routed-handoff-write`, `model-route-submission` and `model-route-request-file` from this file by their first-line markers and runs them against the real state helpers. It also asserts that `routed-handoff-write` appears, line for line after trimming whitespace, in `phase-a-fixer.md` and `/subagent`'s `SKILL.md`, that `model-route-submission` appears in both Phase A and Phase B agents, and that the "Later pushes in the same phase" heading and wording exist here. A split would move those paths and markers in the test and in every copy.
- **The churn tracks behaviour.** Each counted PR paired a router or helper change with the text that describes it. A file boundary would not have kept those PRs apart: #2520 alone touched seven sections, and #2447 touched four.
- **The rate has fallen.** Five of the six PRs merged between 2026-11-13 and 2026-11-19. The sixth, #2615, fixed a defect in an example.

Rejected alternatives:

- **Extract the handoff and request-file blocks into their own reference.** #2490 and #2615 are the only PRs that touched mainly that part. Moving it would change the extraction paths in `model-route.test.sh`, the copies and references in `phase-a-fixer.md`, `phase-b-reviewer.md` and `/subagent`, and the anchors callers cite, for two PRs in a month. Deferred, not rejected: see "When to reconsider".
- **Split the file by section** (mode table, capability, state, attempts, submission). Each is a part of one launch decision; the parent would read several files to make one launch, and #2520-style policy changes would edit several files at once.
- **New tests in this PR.** The one correction below aligns text with existing behaviour that `model-route.test.sh` already pins. There is nothing new for a test to protect.

## The correction made here

The prose was compared with `lib/model-route.py` and `model-route.test.sh` on `origin/main` at `84af7ec1`.

- **Owner-pinned Fable on retries.** "Run mode and issue tier" said a Fable worker started by an owner pin keeps its model on retries in speed mode and is blocked in default or cheap mode. The router blocks a Fable worker in default or cheap mode only when no owner model is pinned (`current == "fable" and owner is None and mode != "speed"`), and an eligible parent choice may move that unpinned worker off Fable. A pinned Fable worker takes the owner-pin path and keeps Fable on retries in every mode, which matches the same paragraph's "an explicit owner pin wins in every mode". The tests pin the unpinned case ("default mode does not keep an unpinned fable worker", "parent choice moves an unpinned fable worker off fable outside speed"). Running `model-route.sh` on a one-failure Fable retry gave `retry fable` with `owner_model: "fable"` in default, cheap and speed modes, and exit 3 `blocked` with no owner in default and cheap. The sentence was wrong from #2447, which introduced it; the router had the `owner is None` condition in that same commit. The text now says what the router does. Policy is unchanged.

The comment above `START_LADDER` in `lib/model-route.py` says Fable is reached "only by an explicit owner pin", which leaves out the speed-mode parent choice; it is a code comment, not behaviour, and is out of this PR's scope.

## Contracts kept

- The four executable blocks and their first-line markers and HTML anchors: `task-model-route-dispatch`, `model-route-request-file`, `routed-handoff-write`, `model-route-submission`.
- The request and result shapes, exit codes 0, 2 and 3, and the actions each permits.
- The mode-by-tier table, the escalation thresholds, the Fable rules, the parent-choice rules and the capability rules.
- Persistence of `{request, decision}` before any launch, task-and-phase keyed records, `phase_completed` written last, and the push refusal on a missing or invalid request file.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `84af7ec1` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 6 PRs (#2314, #2355, #2447, #2490, #2520, #2615), with score 6, no conflict rounds, `created_in_window` true (`creation_pr` 1978) and `existing_hotspot_issue` 2549. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back, and so does a recorded conflict at any score. This PR is another touch, and it is not part of the baseline.

`model-route.test.sh` passed on this branch under bash 5.

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 12, if a caller needs the handoff and request-file procedure without the routing policy, or if two more counted PRs in a row change only the handoff and request-file blocks.

If the handoff blocks are extracted, keep their first-line markers and HTML anchors, update the extraction paths in `model-route.test.sh` and the copies and references in `phase-a-fixer.md`, `phase-b-reviewer.md` and `/subagent`'s `SKILL.md` in the same PR, leave a pointer heading here, and keep the order: persist the decision before launch, write `phase_completed` last.
