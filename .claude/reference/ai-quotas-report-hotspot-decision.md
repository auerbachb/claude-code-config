# Quota report library hotspot decision

Issue #2558. KEEP `.claude/scripts/lib/ai-quotas-report.sh` as one library. Four comments that the code disproves, and one duplicated comment line, were corrected in place. No code moved and no behaviour changed. Moving the generated character-width tables out of the table renderer is deferred, not rejected.

## What touched the file

PR #2209 created the file on 2026-11-11, when it split the quota readers into sourced libraries, with 362 lines and 3,283 words. The detector skips the creating PR. Eight PRs have touched it since. The detector counts six of them. The other two changed 20 files or more, so they reached the default `--sweep-threshold` of 20 and count as sweeps: PR #2426 (20 files, the same sweep `ai-quotas-antigravity-hotspot-decision.md` and the quota-browser records skip) and PR #2529 (26 files, which only repointed the header to the split reference files). Each row below was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Lines / words after" is `git show <SHA>:.claude/scripts/lib/ai-quotas-report.sh | wc -l -w`.

| PR | Merged | Files in PR | Parts touched | Change | Lines (+/-) | Lines / words after |
|---|---|---|---|---|---|---|
| #2312 | 2026-11-13 | 16 | `render_quota_table` (note cell) | A failed read shows the account's last good reading, labelled last known | +11/-1 | 372 / 3,396 |
| #2419 | 2026-11-16 | 16 | `stamp_snapshot_field` (default source order) | Antigravity's default source order (`observation`) for the source-failure recommendation | +1/-1 | 372 / 3,402 |
| #2423 | 2026-11-16 | 14 | `stamp_fetched_field` (new); `render_quota_table` (FETCHED column, LEFT `resets`) | The FETCHED column | +54/-2 | 424 / 3,887 |
| #2426 (sweep, not counted) | 2026-11-16 | 20 | `stamp_snapshot_field`; `stamp_fetched_field`; `derive_account_fields` and `stamp_account_primary` (both new); `render_quota_table` (own layout in place of `column`, footnotes, paid-usage, resets and top-tier columns) | Paid usage, resets left and top-tier allowance per account | +198/-118 | 504 / 4,749 |
| #2473 | 2026-11-18 | 9 | `append_history` (scheduled-run filter) | "quotas 3/3": the daily snapshot records Antigravity only from a live backend row | +6/-1 | 509 / 4,816 |
| #2475 | 2026-11-18 | 15 | `derive_plan_fields` (new); `stamp_account_primary` (plan group); `render_quota_table` (TIER and $/MO columns, cell cutting, 140-column budget, width tables) | Each account's plan tier and monthly price | +87/-20 | 576 / 5,662 |
| #2529 (sweep, not counted) | 2026-11-19 | 26 | Header | Contract pointer to the split `ai-quotas-reader.md` and `ai-quotas-history.md` | +2/-1 | 577 / 5,665 |
| #2647 | 2026-12-01 | 17 | `stamp_snapshot_field` (Cursor default order, rotated suggestion); `stamp_fetched_field` (`cli` is a live source); `render_quota_table` (sign-in hint in the note) | Read Cursor usage from the signed-in Agent CLI | +6/-5 | 578 / 5,681 |

`git log` on the path shows these eight commits and the creating one, #2209. The last touch was #2647 on 2026-12-01.

The library has twelve parts, each a function except the header. The figures are from `origin/main` at `671e081b`, before this change, measured with `sed -n <range>p | wc -l -w`:

| Part | Called by `ai-quotas.sh` | Lines | Words | Counted PRs that touched it |
|---|---|---|---|---|
| Header | (sourced) | 6 | 21 | none |
| `epoch_to_utc_iso` | through the history, outcome and fetched stamps | 5 | 20 | none |
| `append_history` | once, after the rows are annotated | 121 | 1,102 | #2473 |
| `last_scheduled_snapshot_at` | through `stamp_snapshot_field` and the footer | 23 | 230 | none |
| `snapshot_footer` | through `render_quota_table` | 23 | 126 | none |
| `record_outcomes` | once, after every reader ran | 19 | 104 | none |
| `stamp_snapshot_field` | on all three exits that print a document | 24 | 245 | #2419, #2647 |
| `stamp_fetched_field` | once, before rendering | 56 | 536 | #2423 (created), #2647 |
| `derive_account_fields` | once, over the rows | 35 | 292 | none (created by the #2426 sweep) |
| `derive_plan_fields` | once, over the rows | 44 | 441 | #2475 (created) |
| `stamp_account_primary` | once, before rendering | 35 | 333 | #2475 |
| `render_quota_table` | once, for the table | 187 | 2,231 | #2312, #2423, #2475, #2647 |

The whole file is 578 lines and 5,681 words. Inside `render_quota_table`, the single jq program that lays out the table is 130 lines and 1,696 words. Two of its lines are the generated Unicode width tables (`wr` and `zr`), which hold 6,661 of the file's 44,446 bytes.

The renderer took the most edits: four of the six counted PRs. Each of those four was a report-wide feature that added or changed a column, and three of them also edited the stage here that fills that column: #2423 wrote `stamp_fetched_field` for FETCHED, #2475 wrote `derive_plan_fields` for TIER and $/MO, and #2647 added `cli` as a live source to `stamp_fetched_field` along with the sign-in hint in the note. The fourth, #2312, showed in the note the last-known reading that `ai-quotas.sh` attaches to the row. Every other function was touched by at most two counted PRs, and `append_history`, the largest function after the renderer, by one.

These PRs are the same features `ai-quotas-antigravity-hotspot-decision.md` records from the other side. That record counts #2423 and #2475 as "report-wide features ... whose main change was in `lib/ai-quotas-report.sh`". The figures here confirm it: #2423 changed 56 lines here against 3 there, and #2475 changed 107 here against 2 there. Its "quotas 3/3" PR, #2473, is the one counted PR here that touched the history writer.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs.

## Why KEEP

The library already is an extraction: #2209 moved it out of `ai-quotas.sh`, and `ai-quotas.sh` sources it in one loop with the provider, forecast and Antigravity libraries. Outside the test suites, nothing else sources it. Its functions are the report's last stages, and `ai-quotas.sh` calls each one once, in a fixed order, over one rows file and one document (`$ROWS_JSON`, `$DOC`).

A new column is the change that keeps coming back, and it cuts across the file rather than along it. A column needs a stage that writes its fields and a cell in the table, and three of the six counted PRs edited both here. Splitting the stages from the renderer would turn each of those PRs into an edit to two files with no change in what they edit. The renderer's own parts (cell formatting, footnotes, the 140-column budget and the trailing prose) share the jq program's helper definitions, so splitting the renderer would copy those helpers.

Rejected alternatives:

- **Split the history functions** (`epoch_to_utc_iso`, `append_history`, `last_scheduled_snapshot_at`, `snapshot_footer`) into their own library. They are 172 lines and 1,478 words, a quarter of the file, and have a contract of their own in `ai-quotas-history.md`. But only one counted PR touched them, #2473, and it touched nothing else here. A split would have moved one edit and taken no edit out of the renderer. `snapshot_footer` and `last_scheduled_snapshot_at` are also called by the renderer and by `stamp_snapshot_field`, so the split would add a cross-file call to both.
- **Split the row stages** (`derive_account_fields`, `derive_plan_fields`, `stamp_account_primary`, `stamp_fetched_field`) from the renderer. This is the cut each column PR crosses, as above.
- **Move the generated width tables out of the jq program.** The two lines are data produced from Python's `unicodedata` (Unicode 17.0.0) and pasted into the program. A data file read with `--slurpfile` would make the renderer easier to read and the tables easier to regenerate. This is deferred, not rejected. Only #2475 has edited them, and nothing regenerates them yet. Do it when a Unicode update or a width bug needs the tables changed, as one PR that moves the tables, adds the generator, and changes no width.

## The corrections made here

The comments were compared with the code on `origin/main` at `671e081b`:

- **USED on a row with a saved reading.** The comment above the note cell ended "USED stays a dash on every such row". Since #2426 the `used` cell shows the last-known percent unless it has expired, and the comment above that cell says so. The note comment now says USED shows the saved percent unless it has expired.
- **What the note cell lists.** The same comment listed the status word, the mislabelled-account warning, the detail and the saved figure. The note also carries the sign-in hint (#2647) and the line saying paid amounts are in another currency (#2426). Both are now listed, in the order the note prints them.
- **Account-level values on the other rows.** The comment above `fnum` said these values "are blank on the rest". Every account-level cell on a row that is not the account's primary row prints `-`. It now says `-`.
- **The groups `stamp_account_primary` fills.** Its inner comment named three groups (paid usage, resets, top tier). #2475 added a fourth, the plan group, to the `groups` list. The comment now names all four.
- **A duplicated comment.** #2475 added a full comment above the width tables and left the older one-line comment above it. The older line was removed.

These are comment edits inside the jq program and the shell around it. They change what the library says, not how it behaves. The jq program is a single-quoted shell string, and none of the new text holds an apostrophe.

## Contracts kept

- The functions and their arguments: `epoch_to_utc_iso <epoch>`, `append_history <doc-json-file>`, `last_scheduled_snapshot_at`, `snapshot_footer <iso|"">`, `record_outcomes`, `stamp_snapshot_field`, `stamp_fetched_field <doc-json-file>`, `derive_account_fields <rows-json-file>`, `derive_plan_fields <rows-json-file>`, `stamp_account_primary <doc-json-file>` and `render_quota_table`.
- The globals they read or set: `NOW`, `TMP`, `DOC`, `CONFIG`, `HISTORY_FILE`, `SNAPSHOT_SOURCE`, `OUTCOMES_RUN`, `OUTCOMES_FILE`, `RELIABILITY`, `SELF_DIR`, `QUIET`, `QUOTA_DATE_DIALECT`, `TABLE` and `HINT`, and the setting `AI_QUOTAS_PRICE_LIST`.
- The history line shape and its file rules (mode 600, no symbolic link, one append per run), as `ai-quotas-history.md` documents them.
- The document fields: `last_scheduled_snapshot_at`, `account_reliability`, `recommendations`, and on each row `fetched_at`, `fetched`, `fetched_display`, the `paid_*` fields, `limit_resets_available`, the `plan_*` fields and `account_primary`, as `ai-quotas-reader.md` documents them.
- The table: its columns and their order, the 140-column budget, the footnotes, and the trailing SOURCE, LAST SNAPSHOT, RELIABILITY and recommendation lines.
- The file path, which `ai-quotas.sh` builds in its library loop and `tests/lib/fetched-stamp-harness.sh` sources.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `671e081b` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 6 PRs (#2312, #2419, #2423, #2473, #2475, #2647), with score 6, no conflict rounds, `creation_pr` 2209 and `existing_hotspot_issue` 2558. #2426 and #2529 were skipped as sweeps. The issue was filed with five of these PRs; #2647 merged after it was filed. The baseline is score 6 and count 6. A zero-conflict score of 12 brings the decision back, and so does a recorded conflict at any score. This PR is another touch, and it is not part of the baseline.

The suite that drives the library, including the fetched-stamp cases that source it directly through `tests/lib/fetched-stamp-harness.sh`, passed on this branch under bash 5: `.claude/scripts/tests/ai-quotas.test.sh` (897 checks, 34 groups).

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 12, if a second script starts sourcing this library, if two counted PRs in a row touch only the history functions, or if the width tables need changing.

If the history trigger fires, move the four history functions into `lib/ai-quotas-history.sh`, add it to the library loop in `ai-quotas.sh` ahead of this file, keep the function names and the globals unchanged, and keep `ai-quotas.test.sh` passing without edits before adding tests for the new file.
