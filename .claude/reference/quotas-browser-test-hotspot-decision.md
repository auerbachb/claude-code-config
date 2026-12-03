# Quota browser test hotspot decision

Issue #2528. KEEP `tests/test_quotas_browser.py` as one module with one `Browser` test class. Two docstrings that no longer matched the assertions or the code were corrected in place. No test moved, no assertion changed, and the test count (22) and names are unchanged. A split is deferred, not rejected, and it is tied to the module it tests: see [`quotas-browser-hotspot-decision.md`](quotas-browser-hotspot-decision.md) (Issue #2507), the KEEP record for `.claude/scripts/lib/quotas-browser.py`.

## What touched the file

PR #1896 created the file on 2026-11-05, inside the window, with 190 lines, 663 words and 8 tests. The detector skips the creating PR. Six PRs have touched the file since, and the detector counts all six. Each row was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Lines / words / tests after" is `git show <SHA>:tests/test_quotas_browser.py | wc -l -w` and a count of `    def test_` lines.

| PR | Merged | Test areas touched | Change | Lines (+/-) | Lines / words / tests after |
|---|---|---|---|---|---|
| #1994 | 2026-11-07 | Guard hook (navigation test's `event` harness; `test_actual_guard_records_only_fixed_stage_facts_and_recovers` new); CLI entry point (`test_entrypoint_stage_boundaries_and_privacy`, `test_entrypoint_rejects_unsafe_files_and_missing_arguments_without_tracebacks` new); shell reader (`test_actual_shell_reader_accepts_only_fixed_classes` new); imports | Sanitized failure stages: the guard records fixed stage facts, and every unreadable result carries a fixed `error_class` | +147/-0 | 337 / 1,134 / 12 |
| #2002 | 2026-11-08 | Live collector (`test_supported_cli_bridge_is_read_only` now expects `ReadProvenanceError`; the #1994 entry-point harness reads the stage path by position); read proof (`test_actual_internal_cli_requires_completed_native_read`, `test_completion_proof_rejects_unsafe_or_stale_files` new) | A live `ok` result needs a completed, correlated native read | +111/-2 | 446 / 1,452 / 14 |
| #2333 | 2026-11-13 | Validation (`test_schema_version_is_an_integer_not_a_boolean` new); shell reader (the harness also extracts `browser_failure_row`) | Claude observation files; the shell reader now delegates failure rows | +16/-3 | 459 / 1,526 / 15 |
| #2358 | 2026-11-13 | Validation and file ingestion (`test_claude_organization_binding_and_provider_only_read` new, covering the organization ID check and `--print-provider`) | Organization ID check and provider-only read | +52/-0 | 511 / 1,772 / 16 |
| #2420 | 2026-11-16 | Validation (`test_spending_page_fields_and_old_files` new); instructions (`test_print_instructions_name_the_spending_page_and_the_browser_pane` new) | Spending-page fields and `--print-instructions cursor` | +40/-0 | 551 / 1,938 / 18 |
| #2425 | 2026-11-16 | Validation (three new email tests; one assertion each in `test_identity_freshness_and_null` and the #2420 Spending test now expects `identity_verified`); instructions (`test_printed_cursor_sample_is_valid_json` new) | A Cursor reading may carry no email | +72/-2 | 621 / 2,234 / 22 |

`git log` on the path shows these six commits and the creating one, #1896. Nothing has touched the file since 2026-11-16.

These are the same six PRs that touched `lib/quotas-browser.py`, in the same three feature pairs the module's record describes: failure evidence then read proof (#1994, #2002), Claude observations then the organization ID and shared loader (#2333, #2358), Cursor Spending fields then the optional email (#2420, #2425). Every one of them changed the module and this file together. The test churn is the module's churn, carried by its tests.

Most changes added new tests. Three PRs also edited earlier ones: #2002 changed one #1896 assertion and the #1994 entry-point harness, #2333 widened the #1994 shell-reader harness, and #2425 changed one #1896 and one #2420 assertion. Each of those edits followed a production change in the same PR (the read proof, the shell reader's new `browser_failure_row`, the new `identity_verified` field), so none was a competing edit to a test alone. No PR changed the shared `observation()` factory.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. None was recorded, but that does not prove none happened.

## How the file is laid out

One `Browser(unittest.TestCase)` class holds all 22 tests. A module-level `importlib` load gives every test the same `browser` module object, which the `mock.patch.object(browser.subprocess, ...)` calls target, and the `observation()` factory returns a fresh Cursor document for each of its 21 call sites. The tests fall into five areas by the production part they exercise. Figures are from `origin/main` at `c4f2a4b5`, per test function (`def` to last line), from the Python AST:

| Area | Production part | Tests | Lines | Words |
|---|---|---|---|---|
| Observation validation | `validate`, `validate_spending` (and `--print-provider` in one test) | 9 | 165 | 755 |
| Live collector, read proof and CLI entry point | `read_observation`, `completed_read`, `main` | 7 | 207 | 626 |
| Guard hook | `quotas-browser-guard.py` | 3 | 145 | 519 |
| Shell reader | `read_cursor_browser` and `browser_failure_row` in `ai-quotas.sh` | 1 | 25 | 138 |
| Printed instructions | `--print-instructions cursor` | 2 | 27 | 111 |

The validation area took a change in four of the six PRs (#2333, #2358, #2420, #2425), the same four that changed the module's schemas and validators. The live-collector area took two (#1994, #2002), the shell reader two (#1994, #2333), the instructions two (#2420, #2425) and the guard hook one (#1994).

## Why KEEP

The file tests one module, and its parts follow that module's parts. The module stays one file (Issue #2507), so a test split now would give one module several test files without a matching seam in the code. The six PRs changed the module and its tests together, so after a split each feature would still have edited the module once and the tests in two or three places: #1994 touched three test areas and #2425 and #2358 crossed validation with the instructions or the CLI.

Several tests cross areas on purpose. `test_actual_internal_cli_requires_completed_native_read` runs the real guard hook inside a fake CLI and checks the result through `main`. `test_claude_organization_binding_and_provider_only_read` covers both validation and the `--print-provider` command. `test_entrypoint_stage_boundaries_and_privacy` writes guard stage facts at the path the collector hands the guard hook in its settings. A split by area would have to cut these or duplicate their fixtures.

The file is 621 lines and 2,247 words after this change, with 22 tests. That makes it the second-largest suite under `tests/`, one line behind `test_quota_resume_roster.py`, but its size comes from the production module it covers, and its largest area is a third of it.

Alternatives considered:

- **Split by area** (validation, guard and provenance, integration), with `observation()` and the `importlib` load moved to a shared helper not named `test_*.py`. This is the obvious candidate, and it is deferred, not rejected. It adds a helper module and new `Path(__file__)` import mechanics, and every `mock.patch.object(browser.subprocess, ...)` must keep patching the one module object the helper loads. No conflict evidence shows it would save anything. It becomes worth doing when the module itself splits (see below).
- **Extract only the shared helpers.** No helper here is duplicated in another suite. `observation()` is four lines and the `importlib` load is three, so extracting them alone would add a file without removing repetition.
- **Move the guard-hook tests next to the guard.** `quotas-browser-guard.py` has no other Python test file, but the guard tests already drive it as a subprocess (two of three) or load it by path (one), and `test_actual_internal_cli_requires_completed_native_read` needs both the guard and the module. Moving three tests would split the read-proof contract across two files, the same objection the module's record makes to extracting the live collector.

## The corrections made here

The docstrings were compared with the assertions and with `validate` in `lib/quotas-browser.py` on `origin/main` at `c4f2a4b5`:

- **`test_verified_only_when_a_supplied_email_matched_a_known_expected_one`.** The docstring said `identity_verified` is never claimed for a non-`ok` status. The test asserts `True` for a `logged_out` or `unreadable` Cursor observation whose email matches the expected one, and `validate` sets the flag from the email match alone, whatever the status (`verified = bool(email and expected_email and ...)`). The docstring now says the flag is True only when a supplied email matched a known expected one, whatever the status.
- **`test_claude_organization_binding_and_provider_only_read`.** The docstring said a Claude observation may verify identity by organization ID. The test rejects an organization ID with no email, and the module's own comment says the ID "is an extra check only". The docstring now says the organization ID is an extra check on the required email, never a substitute.

These are docstring edits. They change what the tests say, not what they assert.

One weaker assertion was found and left for a follow-up, Issue #2723, rather than changed here, because changing an assertion is outside a docstring fix. The last check in `test_identity_freshness_and_null` sets `used_pct` to `None` and expects a `ValueError`, but it passes an empty expected email, so `validate` rejects it for `identity` before it reaches `missing_usage`. The check would still pass if a missing percentage were accepted. Passing the expected email makes it raise `missing_usage`, which is what the docstring describes.

## Contracts a future split must keep

- The `importlib` load of `.claude/scripts/lib/quotas-browser.py` by path, and one shared module object, so `mock.patch.object(browser.subprocess, ...)` patches what `read_observation` and `main` call.
- A fresh `observation()` document for every use; several tests mutate it in place.
- The private-file controls: `0600` accepted, `0644` and symlinks rejected, the 65,537-byte oversize case.
- The fixture `.claude/scripts/tests/fixtures/quotas-browser-native-post-2.1.312.json`, read by `test_actual_internal_cli_requires_completed_native_read`.
- The shell-reader harness extracts both `browser_failure_row` and `read_cursor_browser` from `ai-quotas.sh`.
- No imported `TestCase` subclass at module level in a discovered `test_*.py` file, or `unittest` discovery runs it twice.
- The test names, and the count of 22, unless a test is deliberately added.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `c4f2a4b5` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 6 PRs (#1994, #2002, #2333, #2358, #2420, #2425), with score 6, no conflict rounds, `creation_pr` 1896 and `existing_hotspot_issue` 2528. The baseline is score 6 and count 6, the same as the module's. A zero-conflict score of 12 brings the decision back, and so does a recorded conflict at any score. This PR is another touch, and it is not part of the baseline.

The suite passed on this branch: `python3 -m unittest tests.test_quotas_browser` (22 tests).

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 12, or if `lib/quotas-browser.py` is split (its record's second-reader trigger). When the module's observation contract moves to its own file, move the validation tests with it into their own `test_*.py` file, keep the 13 remaining tests here, keep the names unchanged, and confirm with a before-and-after list of test names that the total is still 22. Reconsider too if the guard hook gains a second caller, or if the validation tests and the guard or collector tests start changing in separate PRs with no shared production change more than once.
