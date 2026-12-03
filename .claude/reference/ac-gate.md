# AC Gate — Mechanism and Reference

CI gate that reads a PR body and blocks merge when unchecked acceptance-criteria
boxes remain unresolved. The agent-side check (`cr-merge-gate.md` Step 2) is the
primary path; this workflow is the CI backstop that catches skipped or rushed reads.

## Settling a Test Plan edit before the merge gate

A Test Plan tick changes the PR body. GitHub recomputes mergeability after that edit, and the edit itself does not trigger the AC workflow. Use the PR number, current HEAD SHA and UTC time captured immediately after the tick command returns. If the plan was already ticked, use the PR's `updatedAt` as the conservative tick boundary. When the tick time or job start time cannot be established, treat a failure as potentially pre-tick and allow at most the same single rerun. If HEAD changes, restart verification on the new HEAD.

1. Start a ten-minute deadline. Inspect the current `ac-gate` Actions check-run on HEAD. An absent `ci_status.blocking[].id` only means the gate listed no blocking job. If its actual state cannot be read, report the missing evidence and stop.
2. If the check is queued or running, wait for its terminal conclusion. A green result counts even for a job started before the tick. A failing job started after the tick is a real AC failure. Report it to the caller. A completed failing job started at or before the tick may have read the previous body. Rerun that job once with `gh run rerun --job "$AC_GATE_JOB_ID"`. Use the Actions job ID for the `ac-gate` check on HEAD, excluding workflow summary rows. A rejected rerun blocks immediately. Report its error and job ID.
3. Restart the deadline after a successful rerun. Poll the **new** job ID on the same run, or refresh by name and HEAD. A second failure returns to AC verification. Wait until the check is completed and green **and** `gh pr view "$PR_NUM" --json mergeStateStatus` is no longer `UNKNOWN`. A temporary disappearance of `BEHIND` during the recompute has no bearing on whether a rebase is necessary.
4. At the deadline, report whichever condition remains unsettled, with the job URL and status. Stop before re-probing, rebasing or merging. Otherwise return to the caller's candidate-specific probe.

## Workflow triggers

The `ac-gate` workflow runs on PR open, head update, reopen, and body/title
edits. Checking boxes or adding a valid exemption reruns the gate without an
empty commit. The required job id remains `ac-gate`; its trusted base checkout
and read-only permissions are unchanged.

GitHub suppresses edited-triggered runs caused by a workflow's `GITHUB_TOKEN`.
For that case, rerun the existing AC Gate run with `gh run rerun RUN_ID`
(or `--failed` for a failed run) so it reads the current body. See the official
[PR event contract](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#pull_request).

## Scope

The gate recognizes `- [ ]`, `* [ ]`, `+ [ ]`, `N. [ ]` and `N) [ ]`
items; ordered markers contain one to nine digits. At least one whitespace
character separates the marker and checkbox. Both scripts share the marker
alternation in `lib/ac-checkbox-markers.sh`; `x` and `X` are checked.

The gate scans two section types:

- **In-scope** (hard failures): `## Acceptance Criteria` and `## Test plan` /
  `## Test Plan` (case-insensitive heading match, following `ac-checkboxes.sh`).
- **Exemption region**: `## Post-merge verification` (EXACT heading, spelling and
  case). A misspelled or differently-cased heading is not an exemption region.
- **Everything else**: ignored. Unrelated checklists elsewhere in the body do not
  trigger the gate.

Each recognized Acceptance Criteria/Test Plan section must contain at least
one recognized checkbox. A prose-only or empty section fails with exit 1, even
if another section has checked items. Unchecked items take precedence over this
empty-section error, and both precede exemption validation. Empty bodies and
bodies without these sections retain their current pass. The extractor still
selects only the first matching section and preserves markers and newline bytes
when ticking.

Root backtick/tilde fenced examples (up to three leading spaces) are skipped
by both parsers, including example headings, checkbox items and tracking lines.
Closing fences use the same character and at least the opening length; unclosed
fences consume the remainder. See [CommonMark 4.5](https://spec.commonmark.org/0.31.2/#fenced-code-blocks).

## Exemption Logic (`## Post-merge verification`)

Unchecked boxes inside the exemption section are allowed when **all three ordered
checks** pass. Each check has its own exit code and failure message naming the
condition and the fix.

### Check 1 — Tracking issue line present (exit 5 on failure)

A line matching `Tracking issue: #N` must exist **inside** the `## Post-merge
verification` section (between the heading and the next `## ` heading or EOF).
A tracking line outside the section grants no exemption.

### Check 2 — Tracking issue is not self-referential (exit 6 on failure)

The gate calls `pr-issue-ref.sh --all <PR>` to list every issue number that this
PR closes (via any of GitHub's nine closing keywords, in both the bare `#N` and
the `owner/repo#N` forms). If the tracking issue number appears in that list, the
exemption fails.

**Why this matters (the PR #588 pattern):** When the PR merges, GitHub closes
every issue referenced by a closing keyword. If the tracking issue is one of those
issues, the deferred work is sealed inside a closed issue and becomes invisible.
This failure was observed on 2026-08-22 when a self-referential tracking line
passed the gate because neither the agent nor CI checked for the collision.

### Check 3 — Tracking issue is OPEN (exit 7 on failure)

The gate calls `gh issue view N --json state --jq '.state'` (following the
`forgotten-pr-triage.sh` precedent) and fails if the state is `CLOSED`.

## Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Gate passed |
| 1 | Unchecked box outside exemption, or checkbox-free AC/Test Plan section |
| 2 | Usage error |
| 3 | PR not found |
| 4 | `gh` / API error, or required helper/library unavailable |
| 5 | Exemption section has no `Tracking issue: #N` line inside it |
| 6 | Tracking issue is one this PR closes (self-referential) |
| 7 | Tracking issue is CLOSED |

## Real Failures (Regression Fixtures)

Both fixtures from 2026-08-22 (`auerbachb/inventory`) are reproduced in
`.claude/scripts/tests/ac-gate.test.sh` as PRs 588 and 593.

**PR #588 — self-referential tracking line (exit 6)**
The PR body contained `Closes #588` and the `## Post-merge verification` section
had `Tracking issue: #588`. On merge, issue #588 closed automatically, sealing the
deferred iOS import-path test inside a closed issue. Gate passed; human caught it.

**PR #593 — no tracking line (exit 5)**
The PR body had five hardware-only criteria under `## Post-merge verification` with
no `Tracking issue:` line at all. Gate passed; human caught it.

## Workflow Identity

The workflow job id is `ac-gate` (see `.github/workflows/ac-gate.yml`). This id is
the branch-protection status-check name. The job has no `name:` field — adding one
would silently drop the check from branch protection, blocking every PR in the repo.
Do not rename the job.

## Related

- `.claude/scripts/ac-gate.sh` — the gate script
- `.claude/scripts/pr-issue-ref.sh` — closing-keyword extractor (`--all` mode)
- `.claude/scripts/lib/ac-checkbox-markers.sh` — shared marker definition, also shipped by `repo-bootstrap.sh`; missing/empty library fails closed (gate 4, extractor 2)
- `.claude/rules/cr-merge-gate.md` Step 2 — the agent-side AC verification this backstops
