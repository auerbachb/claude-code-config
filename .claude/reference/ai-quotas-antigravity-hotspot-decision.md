# Antigravity quota reader hotspot decision

Issue #2556. KEEP `.claude/scripts/lib/ai-quotas-antigravity.sh` as one library. Three comments that the code disproves were corrected in place: the header line on who writes the observation file, the refresh-window boundary above `read_antigravity_backend`, and the meaning of `live_read` in `read_antigravity_account`. No code moved and no behaviour changed. Extracting the repeated failure handling is deferred, not rejected.

## What touched the file

PR #2419 created the file on 2026-11-16 with 88 lines and 655 words. The detector skips the creating PR. Six PRs have touched it since. The detector counts five of them. The sixth, PR #2426, changed exactly 20 files, so it reached the default `--sweep-threshold` of 20 and counts as a sweep, the same PR the sibling records skip (`quotas-browser-hotspot-decision.md`). Each row below was checked against that commit's own `git show --numstat` and `git show -U0` hunks. "Lines / words after" is `git show <SHA>:.claude/scripts/lib/ai-quotas-antigravity.sh | wc -l -w`.

| PR | Merged | Files in PR | Parts touched | Change | Lines (+/-) | Lines / words after |
|---|---|---|---|---|---|---|
| #2423 | 2026-11-16 | 14 | Renderer row loop | `fetched_at_epoch` on each ok row, for the report's new FETCHED column | +2/-1 | 89 / 661 |
| #2426 (sweep, not counted) | 2026-11-16 | 20 | Renderer top tier (new); row loop | Top-tier allowance (`top_label`, `top_used_pct`, `top_resets_at_epoch`) on each ok row | +19/-3 | 105 / 875 |
| #2470 | 2026-11-18 | 15 | Header; hint and `ANTIGRAVITY_BACKEND_WHY`; `read_antigravity_backend` (new); renderer status, provenance and messages | "quotas 1/3": read Google's quota service first, render through the existing renderer | +86/-21 | 170 / 1,433 |
| #2472 | 2026-11-18 | 16 | Header; `read_antigravity_terminal` (new); renderer provenance | "quotas 2/3": visible-terminal fallback, labelled `terminal` | +63/-3 | 230 / 1,929 |
| #2473 | 2026-11-18 | 9 | Renderer status (`live_read`); row loop (window length, `with_window_start`) | "quotas 3/3": daily snapshot records only live backend rows, and the forecast can place each window | +9/-4 | 235 / 2,007 |
| #2475 | 2026-11-18 | 15 | Renderer provenance | `ROW_PLAN_DEFAULT` from the plan Google names, for the report's new plan column | +2/-0 | 237 / 2,046 |

`git log` on the path shows these six commits and the creating one, #2419. Nothing has touched the file since 2026-11-18.

The library has five parts. The figures are from `origin/main` at `4736918f`, before this change, measured with `sed -n <range>p | wc -l -w`:

| Part | Lines | Words |
|---|---|---|
| Header comment | 17 | 180 |
| Shared: `ANTIGRAVITY_HINT`, `ANTIGRAVITY_BACKEND_WHY`, `antigravity_observation_file`, `antigravity_age` | 19 | 107 |
| `read_antigravity_backend` | 50 | 409 |
| `read_antigravity_terminal` | 51 | 429 |
| `read_antigravity_account` (the renderer) | 96 | 921 |

The renderer itself has four parts: setup and status (27 lines, 187 words), provenance (14, 161), the top tier (21, 232) and the row loop (33, 341).

Every counted PR touched the renderer. The two readers were each written once, by the PR that added them, and no later PR edited them. The renderer took the edits because every reader ends in it: the backend reader hands it a fresh or reused reading, the terminal reader hands it what it just read, and the observation source calls it directly. So any new per-row field lands there once, whichever source produced the reading.

The five PRs are two kinds of change. #2470, #2472 and #2473 are one planned series, titled "quotas 1/3" to "3/3" and merged within four hours on 2026-11-18. Each one built on the one before. #2423 and #2475 were report-wide features, the FETCHED column and the plan column, whose main change was in `lib/ai-quotas-report.sh` (and, for #2475, the Claude library too). Here each added two lines to hand over Antigravity's own fetch time or plan. No split of this file would have kept those two lines out of the renderer.

No conflict rounds are recorded for this file. That signal can under-report, because it reads session state that may not have been kept for older PRs. The series merged within hours, so a conflict between its parts was possible. None was recorded, but that does not prove none happened.

## Why KEEP

The library already is the per-provider extraction. `ai-quotas.sh` sources it in one loop with the Claude, Codex, Cursor, forecast and report libraries, and calls its three readers from `read_source_chain`, one per source name. No other script sources it.

The three readers and the renderer share one hand-off. `ANTIGRAVITY_BACKEND_WHY` carries a failed reader's reason to the rows the next source prints, and `ai-quotas.sh` appends to it when it skips the terminal source. `ANTIGRAVITY_SNAPSHOT` passes a reading a reader has already checked into the renderer. Splitting the readers from the renderer would spread that hand-off over two or more files. #2470 and #2472 each changed a reader and the renderer's provenance together, and after such a split each would have edited two files.

The file is 243 lines and 2,102 words after this change. It is the smallest of the provider libraries (Claude 1,047 lines, Cursor 736, Codex 584). Its largest part, the renderer, is two fifths of it.

Rejected alternatives:

- **Split by source** (backend, terminal and observation in their own files). Each reader was edited once, when it was written. The later edits all went into the renderer, which every source shares, so a split would have moved no later edit out of the shared file.
- **Extract the repeated failure handling into a helper.** The parser check (`python3` and `lib/quotas-antigravity.py` readable) appears three times, and the `error_class` and `reason` clean-up twice, about 15 lines in all. This is deferred, not rejected. No PR has edited those copies since they were written, and they differ: only the backend's parser check sets `ANTIGRAVITY_BACKEND_WHY`, each parser check passes a different row source, and the two reason clean-ups fall back to different default reasons. A helper is worth it once a change has to edit the copies together, or a fourth source arrives.
- **Move the top-tier selection into `lib/quotas-antigravity.py`.** The jq that picks the top-tier group (21 lines) came in with the #2426 sweep and has not changed since. It reads the parsed groups the Python parser already returns, so it could live there. Moving it would add fields to the parser's `show` and `backend` output, a contract change with no churn behind it.

## The corrections made here

The comments were compared with the code on `origin/main` at `4736918f`:

- **Who writes the observation file.** The header said the panel text in the observation file comes from `quotas-antigravity-capture.sh`. Since PR #2472 the terminal source writes it too: `run_terminal` in `lib/quotas-antigravity.py` saves the panel it read, with `via` set to `terminal`. The header now names both.
- **The refresh window.** The comment above `read_antigravity_backend` said a saved reading "younger than" `AI_QUOTAS_ANTIGRAVITY_REFRESH_SECONDS` is reused. The check is `.age_seconds <= $m`, so a reading exactly that old is reused too. It now says "no older than". The line, which ran past 170 characters, was also wrapped.
- **What `live_read` means.** The comment said `live_read=true` means the reading was "read from the backend during this very run, not a saved copy". The flag is set for every reading a caller hands over in `ANTIGRAVITY_SNAPSHOT`. That includes a saved backend reading that `read_antigravity_backend` reuses inside the refresh window, and a terminal read. The comment now lists all three, and says where the flag is used: the history step in `lib/ai-quotas-report.sh` keeps a scheduled run's Antigravity row only when it is a backend row with this flag. The behaviour was left alone. A reused backend reading is at most five minutes old by default and came from Google, so recording it in the history is consistent with "backend rows only".

These are comment edits. They change what the library says, not how it behaves.

## Contracts kept

- The three readers and their arguments: `read_antigravity_backend <label>`, `read_antigravity_terminal <label>` (stdin is the attended terminal, passed by `ai-quotas.sh` as `<&9`), and `read_antigravity_account <label> [<source-name>]`.
- The shared names: `ANTIGRAVITY_HINT`, `ANTIGRAVITY_BACKEND_WHY` (also written by `ai-quotas.sh`), the `ANTIGRAVITY_SNAPSHOT` hand-off, and `ROW_PLAN_DEFAULT`.
- The settings: `AI_QUOTAS_ANTIGRAVITY_OBSERVATION`, `AI_QUOTAS_ANTIGRAVITY_REFRESH_SECONDS` (default 300), `AI_QUOTAS_ANTIGRAVITY_STALE_SECONDS` (default 10800), `AI_QUOTAS_AGY_BIN`, and `AI_QUOTAS_NOW` as the test clock.
- The rows: one per group and window, labelled `backend`, `terminal` or `observation` by what the saved reading really is; the outcome classes each failure maps to; and the per-row fields `group`, `group_models`, `observed_age_seconds`, `fetched_at_epoch`, `live_read`, the `top_*` fields, the `last_known_*` fields on stale rows, and the window start.
- The file path, which `ai-quotas.sh` builds in its library loop.

## Baseline

On 2026-12-03 an untruncated `churn-hotspots.sh --since 2026-11-05 --threshold 1 --top 0 --ref origin/main --json` on `origin/main` at `4736918f` scanned 410 PRs. It reported `truncated=false`, `existing_lookup_failed=false` and 327 hotspots, all listed. This file counted 5 PRs (#2423, #2470, #2472, #2473, #2475), with score 5 and no conflict rounds. #2419 was skipped as the creating PR and #2426 as a sweep. The baseline is score 5 and count 5. A zero-conflict score of 10 brings the decision back, and so does a recorded conflict at any score. This PR is another touch, and it is not part of the baseline.

The suites that drive the library passed on this branch under bash 5: `.claude/scripts/tests/ai-quotas-antigravity.test.sh` (30 checks) and `.claude/scripts/tests/ai-quotas.test.sh` (897 checks, 34 groups).

## When to reconsider

Reconsider if a conflict is recorded on this file, if the score reaches 10, if a fourth Antigravity source is added, if a change has to edit the repeated failure-handling copies together, or if a second script starts sourcing this library.

If the failure-handling trigger fires, extract as follows. Add one function, such as `antigravity_reader_failed <row-source> <result> <default-reason>`, that prints the cleaned `error_class` and `reason`. Have each reader keep its own `case` that maps classes to next steps and outcomes. Leave the reader names, the hand-off names and the row text unchanged, and keep both suites passing without edits before adding tests for the helper.
