#!/usr/bin/env bash
# ci-status.sh — Summarize CI check-run health for a commit or PR.
# catalog: merge-gate-sequencing — Summarize CI check-run health for a commit or PR
#
# Implements the CI-must-pass contract from .claude/rules/cr-merge-gate.md Step 1b:
# "all check-runs must be status=completed AND none in the blocking conclusion set".
# Blocking conclusions: failure, timed_out, action_required, startup_failure, stale.
# Non-blocking: success, neutral, skipped, cancelled.
# Fail closed (issue #1846): a completed run is non-blocking ONLY with one of the four
# conclusions above. A completed run with a missing conclusion, or one GitHub adds later,
# counts as blocking (reported as `none` when missing) instead of silently passing.
#
# `cancelled` is non-blocking HERE because this script counts every check-run, required
# or not, and a superseded or concurrency-cancelled optional run must not hold a merge
# (issues #211, #1361). That policy does NOT extend to a branch-protection REQUIRED
# context: this script has no notion of required contexts, and merge-gate.sh evaluates
# those separately, accepting only success, neutral, or skipped. So a cancelled required
# check is counted as passing here yet holds the merge there; do not read an exit 0 from
# this script as "every required check passed" — run merge-gate.sh for that.
#
# Live reads use check-runs-snapshot.sh to retain distinct Actions workflows and
# events, including queued executions without jobs. Newer executions in the
# same verified scope supersede completed older runs; unfinished runs stay. Other apps retain the
# newest-suite-per-name rule (issue #675); unknown Actions identity is not
# collapsed. Matrix siblings inside the selected execution are all kept.
#
# Used by .claude/scripts/merge-gate.sh (internally) and can be called standalone
# from any skill/agent that needs a CI-only health check without running the full
# merge gate.
#
# Usage:
#   ci-status.sh <head_sha_or_pr_number> [--format json|summary] [--check-runs-stdin] [--exclude-reviewers]
#   ci-status.sh --help
#
# Input resolution:
#   - All-digit argument -> treated as PR number; HEAD SHA is resolved via gh pr view
#   - Otherwise -> treated as a commit SHA (full or abbreviated, as accepted by the API)
#
# --check-runs-stdin:
#   Read the GitHub check-runs JSON from stdin instead of calling `gh api`. Lets
#   callers that already fetched the same endpoint (e.g. merge-gate.sh) avoid a
#   redundant API round-trip and eliminates the data-consistency gap between two
#   separate fetches. Accepts either a single `{check_runs: [...]}` object or the
#   `--paginate`-style stream of concatenated objects. Requires a full SHA input
#   (PR-number resolution still calls `gh pr view`, but the check-runs fetch is
#   skipped).
#
# --exclude-reviewers (issue #1749):
#   Opt-in. Drop the AI reviewers' own check-runs before classifying, so the
#   verdict is BUILD CI only. Matched by exact app slug, never by check name:
#   codeant-ai, codeant, cursor, cursor-com, coderabbitai, coderabbit,
#   greptile-apps, greptile. Without it a reviewer that
#   was never invited can hold CI "pending" forever, and one that failed can
#   hold it "red" — so a trigger gated on green CI would deadlock waiting for
#   itself (review-triggers-allowed.sh). Applied after the dedup. When no build
#   check is left, the result is pending, exactly as for an empty run list.
#   Both views ignore retired Graphite checks by app slug, with exact names for old data.
#
# Output (JSON, default):
#   {
#     "head_sha": "abc1234...",
#     "total": N,
#     "passing": N,
#     "failing": N,
#     "in_progress": N,
#     "blocking": [{"id": N, "name": "...", "conclusion": "..."}, ...],
#     "in_progress_runs": [{"id": N, "name": "...", "status": "..."}, ...]
#   }
#
# `id` is the GitHub check-run ID — included so callers (e.g. the /merge and
# /wrap flows that fetch `gh api repos/.../check-runs/{id}` for output.summary)
# can disambiguate matrix jobs that share a `name`. Synthesized "no check-runs
# reported yet" sentinels have id: null.
#
# Output (summary, with an extra line if checks were cancelled):
#   CI: <passing>/<total> passed, <failing> failing (names), <in_progress> in progress (names)
#
# Exit codes:
#   0 — CI clean and complete (failing=0, in_progress=0)
#   1 — incomplete runs remain (in_progress>0, no failing)  [caller: WAIT]
#   2 — usage error
#   3 — blocking failures present (failing>0)               [caller: FIX]
#   4 — SHA or PR not found
#   5 — gh / network / jq error, or check-runs-dedup.sh missing / unusable
#
# Exit-code priority when both failing and in_progress are present: 3 (fix) wins over
# 1 (wait) — a broken check is actionable immediately while the in-progress ones might
# turn red too; the caller should fix the known failures first.

set -uo pipefail
# Best-effort usage telemetry — must never change this script's exit contract
# (issue #1430): under `set -u` an unset HOME aborted the script here, before
# argument parsing, and returned 1 ("incomplete — wait") to merge-gate.sh in
# place of the documented codes. Skipped when HOME is unset rather than
# expanded — a `${HOME:-}` fallback would drop /.claude/script-usage.log at the
# filesystem root. Stderr is muted BEFORE the append (issue #1406's ordering)
# so a missing ~/.claude leaks no shell diagnostic into captured output.
if [[ -n "${HOME:-}" ]]; then
  printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(basename "$0")" "${*//$'\n'/ }" 2>/dev/null >> "$HOME/.claude/script-usage.log" || true
fi

FORMAT="json"
INPUT=""
CHECK_RUNS_STDIN=0
EXCLUDE_REVIEWERS=0

print_usage() {
  awk '
    NR == 1 { next }
    /^# Usage:/ { in_block = 1 }
    in_block && !/^#/ { exit }
    in_block {
      sub(/^# ?/, "")
      print
    }
  ' "$0"
}

# --------------------------------------------------------------------------
# Arg parsing
# --------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      print_usage
      exit 0
      ;;
    --format)
      FORMAT="${2:-}"
      if [[ -z "$FORMAT" ]]; then
        echo "ERROR: --format requires a value (json|summary)" >&2
        exit 2
      fi
      case "$FORMAT" in
        json|summary) ;;
        *)
          echo "ERROR: --format must be 'json' or 'summary' (got: $FORMAT)" >&2
          exit 2
          ;;
      esac
      shift 2
      ;;
    --check-runs-stdin)
      CHECK_RUNS_STDIN=1
      shift
      ;;
    --exclude-reviewers)
      EXCLUDE_REVIEWERS=1
      shift
      ;;
    -*)
      echo "ERROR: unknown flag: $1" >&2
      exit 2
      ;;
    *)
      if [[ -n "$INPUT" ]]; then
        echo "ERROR: unexpected argument: $1 (input already set to $INPUT)" >&2
        exit 2
      fi
      INPUT="$1"
      shift
      ;;
  esac
done

if [[ -z "$INPUT" ]]; then
  echo "ERROR: <head_sha_or_pr_number> is required" >&2
  print_usage >&2
  exit 2
fi

# --------------------------------------------------------------------------
# Resolve HEAD SHA (+ owner/repo only if we need to fetch check-runs ourselves)
# --------------------------------------------------------------------------
# REST-only reads for sessions whose GitHub proxy refuses `gh pr view` and
# `gh repo view` (Issue #2816). The convenience call still runs first; REST is
# used only after a refusal (or with GH_REST_ONLY=1), so local output and exit
# codes are unchanged. A missing library keeps the old behaviour.
CI_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
# shellcheck source=./lib/gh-rest.sh
if ! . "$CI_LIB_DIR/gh-rest.sh" 2>/dev/null; then
  gh_rest_only() { return 1; }
  gh_rest_is_refusal() { return 1; }
fi
REST_OWNER_REPO=""
# rest_owner_repo -> sets REST_OWNER_REPO from the git remote, or exits 5.
rest_owner_repo() {
  [[ -n "$REST_OWNER_REPO" ]] && return 0
  if ! REST_OWNER_REPO=$(gh_rest_owner_repo); then
    REST_OWNER_REPO=""
    echo "ERROR: gh repo view was refused by the GitHub proxy and owner/repo could not be read from the git remote" >&2
    exit 5
  fi
}
# pr_view_rest N -> PR_VIEW_OUT / PR_VIEW_RC in the shape the gh path produces:
# {"headRefOid": …} on success; on a 404 the text carries "HTTP 404".
pr_view_rest() {
  rest_owner_repo
  PR_VIEW_RC=0
  PR_VIEW_OUT=$(gh_rest_pr_view "$REST_OWNER_REPO" "$1" 2>&1) || PR_VIEW_RC=$?
}

HEAD_SHA=""
# The PR number when the input named one: lets check-runs-snapshot.sh share its
# result with the other scripts of this poll cycle (issue #2444). Empty for a SHA.
SNAP_PR=""
# All-digits AND length < 10 -> PR number. Longer all-digit strings (e.g. a
# 40-char all-zero SHA, or any numeric-only abbreviated SHA) fall through to
# the SHA path so we don't mis-resolve them as astronomically large PR numbers.
if [[ "$INPUT" =~ ^[0-9]+$ ]] && [[ "${#INPUT}" -lt 10 ]]; then
  # Numeric-only short input — try resolving as a PR number first. If GitHub
  # returns 404, fall back to treating the input as an abbreviated commit SHA
  # (short numeric-only SHAs like "1234567" are otherwise misclassified and
  # rejected). Auth / network errors still exit 5. Capture stderr from
  # `gh pr view` so we can distinguish 404 ("no pull requests found" /
  # "GraphQL: Could not resolve to a PullRequest") from other gh failures
  # (e.g. "HTTP 401", "connection refused", DNS resolver failures).
  PR_VIEW_RC=0
  if gh_rest_only; then
    pr_view_rest "$INPUT"
  else
    PR_VIEW_OUT=$(gh pr view "$INPUT" --json headRefOid 2>&1) || PR_VIEW_RC=$?
    if [[ "$PR_VIEW_RC" -ne 0 ]] && gh_rest_is_refusal "$PR_VIEW_OUT"; then
      gh_rest_enable
      pr_view_rest "$INPUT"
    fi
  fi
  if [[ "$PR_VIEW_RC" -ne 0 ]] || [[ -z "$PR_VIEW_OUT" ]]; then
    if grep -qiE 'no pull requests found|could not resolve to a pullrequest|HTTP 404' <<<"$PR_VIEW_OUT"; then
      # Not a PR — treat as an abbreviated commit SHA. The check-runs API
      # accepts abbreviated forms; if the SHA is also invalid, that request
      # will return 404 below and we exit 4 there.
      HEAD_SHA="$INPUT"
    else
      echo "ERROR: gh pr view failed: $PR_VIEW_OUT" >&2
      exit 5
    fi
  else
    # Guard jq exit status separately — a jq failure (missing binary, parse
    # error) must exit 5 (gh/network/jq error), not 4 (SHA/PR not found).
    # Without this guard, jq stderr is swallowed by `2>/dev/null` and the
    # empty HEAD_SHA falls through to the exit-4 branch, breaking the
    # documented error contract that callers (merge-gate.sh etc.) rely on.
    if ! HEAD_SHA=$(echo "$PR_VIEW_OUT" | jq -r '.headRefOid // ""' 2>/dev/null); then
      echo "ERROR: failed to parse gh pr view output for PR #$INPUT" >&2
      exit 5
    fi
    if [[ -z "$HEAD_SHA" ]]; then
      echo "ERROR: could not resolve HEAD SHA for PR #$INPUT" >&2
      exit 4
    fi
    SNAP_PR="$INPUT"
  fi
else
  # Treat as SHA — API accepts full or abbreviated forms.
  HEAD_SHA="$INPUT"
fi

# --------------------------------------------------------------------------
# Obtain check-runs — from stdin (caller-provided) or via gh api (paginated).
# --------------------------------------------------------------------------
if [[ "$CHECK_RUNS_STDIN" -eq 1 ]]; then
  CHECK_RUNS_RAW=$(cat)
  if [[ -z "$CHECK_RUNS_RAW" ]]; then
    echo "ERROR: --check-runs-stdin set but stdin was empty" >&2
    exit 2
  fi
else
  if gh_rest_only; then
    rest_owner_repo
    OWNER_REPO="$REST_OWNER_REPO"
  else
    # stderr goes to a file, not into OWNER_REPO: gh can warn on stderr on success.
    REPO_VIEW_RC=0
    REPO_VIEW_ERR=$(mktemp "${TMPDIR:-/tmp}/ci-status-repo-view-XXXXXX")
    OWNER_REPO=$(gh repo view --json nameWithOwner --jq '.nameWithOwner' 2>"$REPO_VIEW_ERR") || REPO_VIEW_RC=$?
    REPO_VIEW_ERR_TEXT=$(cat "$REPO_VIEW_ERR" 2>/dev/null || true)
    rm -f "$REPO_VIEW_ERR"
    if [[ "$REPO_VIEW_RC" -ne 0 ]] && gh_rest_is_refusal "$REPO_VIEW_ERR_TEXT"; then
      gh_rest_enable
      rest_owner_repo
      OWNER_REPO="$REST_OWNER_REPO"
    elif [[ "$REPO_VIEW_RC" -ne 0 ]]; then
      OWNER_REPO=""
    fi
  fi
  if [[ -z "$OWNER_REPO" ]]; then
    echo "ERROR: gh repo view failed — not in a git repo or no remote" >&2
    exit 5
  fi
  OWNER="${OWNER_REPO%/*}"
  REPO="${OWNER_REPO#*/}"

  if ! CHECK_RUNS_RAW=$("$(dirname "$0")/check-runs-snapshot.sh" --repo "$OWNER/$REPO" --head "$HEAD_SHA" ${SNAP_PR:+--pr "$SNAP_PR"} 2>&1); then
    # Distinguish 404 (SHA not found) from other gh errors by pattern-matching
    # the stderr message text. `gh api` exits non-zero and writes "HTTP 404" /
    # "Not Found" / "No commit found for SHA" to stderr; it does not expose the
    # HTTP status code as a structured field on the error path, so a text grep
    # is the available signal. Narrow to explicit 404 indicators only — DNS
    # "could not resolve host" failures, auth errors, etc. must fall through
    # to exit 5, not be mis-classified as commit-not-found (exit 4).
    # Pre-existing behavior — not affected by the --check-runs-stdin path
    # (stdin callers are responsible for their own HTTP error handling).
    if grep -qiE 'HTTP 404|Not Found|No commit found for SHA' <<<"$CHECK_RUNS_RAW"; then
      echo "ERROR: commit $HEAD_SHA not found" >&2
      exit 4
    fi
    echo "ERROR: gh api check-runs failed: $CHECK_RUNS_RAW" >&2
    exit 5
  fi
fi

# Flatten the per-page objects `gh --paginate` concatenates AND collapse the result
# to one verdict per check (newest check suite wins) — both done by
# check-runs-dedup.sh, so every consumer of check-runs classifies the same set.
# Without the dedup, a superseded failed run from an earlier re-trigger of the same
# check counts as currently blocking, and this script reports a commit as failing
# that GitHub's own merge box shows as green (issue #675). Applies to both input
# paths: the stdin caller hands us its raw fetch, same as the live fetch above.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_RUNS_DEDUP="$SCRIPT_DIR/check-runs-dedup.sh"
if [[ ! -x "$CHECK_RUNS_DEDUP" ]]; then
  echo "ERROR: check-runs-dedup.sh not found or not executable at $CHECK_RUNS_DEDUP" >&2
  exit 5
fi
RUNS_JSON=$(printf '%s\n' "$CHECK_RUNS_RAW" | "$CHECK_RUNS_DEDUP" 2>/dev/null || true)
if [[ -z "$RUNS_JSON" ]]; then
  echo "ERROR: could not parse check-runs JSON" >&2
  exit 5
fi

# Ignore the retired app in both views. Use exact check names only when the
# publisher is absent (issues #1749, #2192).
RUNS_JSON=$(printf '%s' "$RUNS_JSON" | jq -c --argjson exclude "$EXCLUDE_REVIEWERS" '
  [ .[] | (.app.slug // "") as $slug
    | select((if $slug == "" then (.name // "") | IN("Graphite / AI Reviews", "Graphite / mergeability_check")
              else $slug | IN("graphite-app", "graphite") end) | not)
    | select($exclude == 0 or (($slug | IN("codeant-ai", "codeant", "cursor", "cursor-com",
        "coderabbitai", "coderabbit", "greptile-apps", "greptile")) | not)) ]
' 2>/dev/null || true)
if [[ -z "$RUNS_JSON" ]]; then
  echo "ERROR: could not filter reviewer check-runs" >&2
  exit 5
fi

# --------------------------------------------------------------------------
# Classify runs
# --------------------------------------------------------------------------
# An empty check_runs array (right after a push, before GitHub has wired up
# any workflows) must NOT be reported as clean — otherwise merge-gate.sh and
# downstream `/merge` / `/wrap` callers will proceed as if CI passed when no
# checks have even started. Surface total==0 as in_progress in the JSON AND
# via exit 1, not just implicitly via exit 0.
SPLIT=$(printf '%s\n' "$RUNS_JSON" | jq -c -L "$SCRIPT_DIR/lib" --arg head_sha "$HEAD_SHA" '
  include "check-run-conclusions";
  . as $runs
  | ([$runs[] | select(completed_check | not)]) as $incomplete
  | ([$runs[] | select(completed_check and (.conclusion | optional_check_passes))]) as $passing
  | ([$runs[] | select(completed_check and (.conclusion | optional_check_passes | not))]) as $failing
  | {
    head_sha: $head_sha,
    total: ($runs | length),
    passing: ($passing | length),
    failing: ($failing | length),
    in_progress: (($incomplete | length) + (if ($runs | length) == 0 then 1 else 0 end)),
    blocking: [$failing[] | {id, name, conclusion: (.conclusion // "none")}],
    in_progress_runs: (($incomplete | map({id, name, status})) + (if ($runs | length) == 0 then [{id: null, name: "(no check-runs reported yet)", status: "queued"}] else [] end)),
    cancelled_runs: [$passing[] | select(.conclusion == "cancelled") | {id, name}]
  }
' 2>/dev/null)

if [[ -z "$SPLIT" ]] || ! echo "$SPLIT" | jq -e . >/dev/null 2>&1; then
  echo "ERROR: could not classify check-runs JSON" >&2
  exit 5
fi

FAILING=$(echo "$SPLIT" | jq -r '.failing // 0')
IN_PROGRESS=$(echo "$SPLIT" | jq -r '.in_progress // 0')

# --------------------------------------------------------------------------
# Emit output
# --------------------------------------------------------------------------
if [[ "$FORMAT" == "summary" ]]; then
  TOTAL=$(echo "$SPLIT" | jq -r '.total')
  PASSING=$(echo "$SPLIT" | jq -r '.passing')
  BLOCKING_NAMES=$(echo "$SPLIT" | jq -r '.blocking | map(.name) | join(", ")')
  IN_PROG_NAMES=$(echo "$SPLIT" | jq -r '.in_progress_runs | map(.name) | join(", ")')
  LINE="CI: $PASSING/$TOTAL passed"
  if [[ "$FAILING" -gt 0 ]]; then
    LINE="$LINE, $FAILING failing ($BLOCKING_NAMES)"
  fi
  if [[ "$IN_PROGRESS" -gt 0 ]]; then
    LINE="$LINE, $IN_PROGRESS in progress ($IN_PROG_NAMES)"
  fi
  echo "$LINE"
  CANCELLED_NAMES=$(printf '%s\n' "$SPLIT" | jq -r '.cancelled_runs | map(.name) | join(", ")')
  if [[ -n "$CANCELLED_NAMES" ]]; then
    printf 'Cancelled checks: %s. Use merge-gate.sh to verify whether any are required.\n' "$CANCELLED_NAMES"
  fi
else
  echo "$SPLIT"
fi

# --------------------------------------------------------------------------
# Exit code — fix (3) beats wait (1).
# --------------------------------------------------------------------------
if [[ "$FAILING" -gt 0 ]]; then
  exit 3
fi
if [[ "$IN_PROGRESS" -gt 0 ]]; then
  exit 1
fi
exit 0
