# Quota browser observation helper hotspot decision

Issue #2507. KEEP `.claude/scripts/lib/quotas-browser.py` as one module. Two comments that no longer matched the code were corrected in place: the module docstring and catalog line, and the comment above the Cursor instructions. No code moved and no behaviour changed. Extracting the observation contract or the live collector is deferred, not rejected.

## What touched the file

PR #1896 created the file on 2026-11-05, inside the window, with 105 lines and 650 words. The detector skips the creating PR. Seven PRs have touched the file since. The detector counts six of them. The seventh, PR #2426, changed 20 files, so it reached the default `--sweep-threshold` of 20 and counts as a sweep. Each row below was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Lines / words after" is `git show <SHA>:.claude/scripts/lib/quotas-browser.py | wc -l -w`.

| PR | Merged | Sections touched | Change | Lines (+/-) | Lines / words after |
|---|---|---|---|---|---|
| #1994 | 2026-11-07 | Failure evidence (new); live collector; CLI (`main()` new) | Stage evidence from the guard hook and a fixed `error_class` on every unreadable result | +68/-9 | 164 / 888 |
| #2002 | 2026-11-08 | Failure evidence; live collector; `read_observation` result check | Attempt-bound read proof, so an `ok` live result needs a completed native read | +41/-4 | 201 / 1,058 |
| #2333 | 2026-11-13 | Schemas (Claude schema new); validator; `read_observation`; CLI | Claude observations from a private result file, provider as an optional sixth argument | +22/-6 | 217 / 1,197 |
| #2358 | 2026-11-13 | Schemas; validator; file ingestion (new); `read_observation`; CLI | Organization ID check, `--print-provider`, and one shared safe file loader | +53/-14 | 256 / 1,431 |
| #2420 | 2026-11-16 | Schemas (Spending fields); Cursor instructions (new); validators (`validate_spending` new); CLI | Spending-page fields and `--print-instructions cursor` for the encrypted IDE token | +65/-0 | 321 / 1,938 |
| #2425 | 2026-11-16 | Schemas; Cursor instructions; validator; live collector prompt | A Cursor reading may carry no email, since the dashboard does not show one | +27/-8 | 340 / 2,182 |
| #2426 (sweep, not counted) | 2026-11-16 | Schemas; validators (`validate_claude_extras` new) | Optional claude.ai figures: usage credits, limit resets, top-model allowance | +47/-0 | 387 / 2,461 |

`git log` on the path shows these seven commits and the creating one, #1896. Nothing has touched the file since 2026-11-16.

The module has seven parts. The figures are from `origin/main` at `85cf30d9`, measured with `sed -n <range>p | wc -l -w`:

| Part | Lines | Words |
|---|---|---|
| Schemas (Cursor, Spending fields, Claude, Claude extras) | 38 | 335 |
| Cursor instructions (`--print-instructions`) and window names | 25 | 301 |
| Failure evidence (`completed_read`, `guard_evidence`, `failure_class`, error classes) | 66 | 282 |
| Validators (`validate`, `validate_spending`, `validate_claude_extras`) | 131 | 790 |
| File ingestion (`load_observation`, `observation_provider`) | 17 | 89 |
| `read_observation`, including the live Chrome collector | 53 | 451 |
| CLI (`main`) | 33 | 159 |

The edits spread across the parts rather than piling into one. The schemas and the validators took a change in four of the six counted PRs (#2333, #2358, #2420, #2425), because every new field or provider rule needs both a schema property and a check. The CLI also took four (#1994, #2333, #2358, #2420). The live collector took three (#1994, #2002, #2425), and the failure evidence two (#1994, #2002). The edits came in pairs merged three to four hours apart: #1994 and #2002 late on 2026-11-07 and just after midnight (failure evidence, then read proof), #2333 and #2358 on 2026-11-13 (Claude observations, then the organization ID and shared loader), and #2420 and #2425 on 2026-11-16 (Spending fields, then the optional email). Each pair is one feature and its follow-up. The second PR of each pair builds on the first.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. A conflict within each pair was possible. None was recorded, but that does not prove none happened.

## Why KEEP

The module has one production caller, `ai-quotas.sh`, which calls it as a command at three places: Claude result files, Cursor result files or the live read, and `--print-provider`. `tests/test_quotas_browser.py` loads it as a module. No other script imports any part of it, so no seam has a second consumer.

The parts depend on each other in one direction. Every path ends in `validate`, so the schemas, the validators and the provider window names form one contract. The live collector passes the same Cursor `SCHEMA` to the CLI as `--json-schema`, then runs the result through the same `validate`, then checks the read proof. A file observation runs through `load_observation` and the same `validate`. Splitting the contract from its input paths would separate the live collector from the schema it hands the model. #2425 changed the schema, the validator and the live prompt together, and after such a split it would have edited two files.

The churn is three features, each followed within hours by a follow-up that built on it, not competing edits. Each feature crossed several parts because a new field needs a schema property, a validation rule and sometimes a CLI flag. Every one of the six PRs touched at least two parts, and four of them touched four or more, so a split along those parts would have spread most of them over two or more files instead of one.

The file is 388 lines and 2,489 words after this change. It is the size of one helper. The largest part, the validators, is one third of it.

Rejected alternatives:

- **Extract the observation contract (schemas and validators) into its own module.** This is the strongest candidate, because the contract took four of the six PRs, every one since 2026-11-13. It is deferred, not rejected. Today the only way into the contract is this module's own `read_observation`, and the live collector depends on the Cursor `SCHEMA` to constrain the model's output. An extraction would make sense once a second reader (another provider's collector, or `ai-quotas.sh` reading files without this CLI) needs the contract.
- **Extract the live Chrome collector.** It owns the temporary directory, the guard hook settings, the read-proof file and the subprocess call (about 40 lines inside `read_observation`). The proof check has to run while the temporary directory still exists, and `failure_class` reads the same `facts` the collector fills. Moving it alone would split one failure-classification contract across two files. It took three PRs, two of them the failure-evidence pair.
- **Split by provider.** The Claude schema is derived from the Cursor schema with a deep copy and per-key edits, and `validate` holds the rules for both providers in one pass. A per-provider split would duplicate the shared envelope checks (shape, label, staleness, rows) or move them to a third file.

## The corrections made here

The comments were compared with the code on `origin/main` at `85cf30d9`:

- **What the module does.** The docstring said the module reads Cursor usage through a Chrome bridge, and the catalog line said it validates Cursor observations. Since PR #2333 it also validates Claude observation files, which `ai-quotas.sh` passes to it with provider `claude`. The live Chrome read is Cursor only (`read_observation` raises `live_unsupported` for any other provider without a file). Both lines now name Claude observations and limit the bridge to Cursor.
- **When the observation route is the way to a Cursor figure.** The comment above `CURSOR_INSTRUCTIONS` said that because the IDE token is encrypted, the observation route is the supported way to a figure. Since PR #2647 (Issue #2629), the signed-in Cursor Agent CLI is the default first Cursor source (`ai-quotas-cursor.md`, "Cursor Agent CLI"). The comment now says the observation route is the way to a figure when that CLI gives none either.

These are comment edits. They change what the module says, not how it behaves.

One difference was checked and left alone. The instructions printed by `--print-instructions cursor` point at `https://cursor.com/dashboard/spending`, while the live Chrome collector reads `https://cursor.com/dashboard?tab=usage`. The live URL is pinned by `quotas-browser-guard.py` and asserted by the `ai-quotas` browser test cases, and the Spending page carries fields (plan, on-demand dollars, cycle reset) that the live prompt does not ask for. `ai-quotas-cursor.md` and the `/quotas` skill document both routes, so this is two documented sources, not a stale comment.

## Contracts kept

- The command line: five positional arguments (result file or empty, label, expected email, now, CLI path), then optional provider and expected organization ID; `--print-provider <file>`; `--print-instructions cursor`. `ai-quotas.sh` calls the first two, and `lib/ai-quotas-cursor.sh` names the third in its encrypted-token detail for an agent to run.
- The output: one JSON object on stdout, and on any failure `status: unreadable` with empty rows and a fixed `error_class` from `ERROR_CLASSES`. No traceback or exception text is ever printed.
- The read-proof and stage-evidence files shared with `quotas-browser-guard.py`: names, the attempt token, the field sets and the size limits.
- The observation schemas, including the rule that a Claude observation needs an email and a Cursor one may leave it empty.
- The file path and the module's import by path in `tests/test_quotas_browser.py`.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `85cf30d9` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 6 PRs (#1994, #2002, #2333, #2358, #2420, #2425), with score 6 and no conflict rounds. #1896 was skipped as the creating PR and #2426 as a sweep. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back, and so does a recorded conflict at any score. This PR is another touch, and it is not part of the baseline.

The tests that drive the module passed on this branch: `python3 -m unittest tests.test_quotas_browser` (22 tests) and `.claude/scripts/tests/ai-quotas.test.sh` (897 checks, 34 groups) under bash 5.

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 12, if a second script starts reading observation files or needs the schemas, if Claude gains a live collector (the collector would then serve two providers), or if a new provider's observations arrive.

If the second-reader trigger fires, extract as follows. Move the schemas, `WINDOWS`, `number`, `_text` and the three validators verbatim into a sibling such as `lib/quotas-observation.py`. Have `quotas-browser.py` load it by path the way the tests load this module, keep its command line unchanged, and leave `tests/test_quotas_browser.py` passing without edits before adding tests for the new module.
