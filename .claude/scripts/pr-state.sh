#!/usr/bin/env bash
# pr-state.sh — Gather all PR state into a single JSON file.
# catalog: pr-state-polling — Gather full PR state (threads, CI, comments, merge state) into a JSON snapshot
#
# Shared helper used by /fixpr, /merge, /wrap, /go-on, /pr-status, phase-b-reviewer,
# and phase-c-merger. Collapses the 3-endpoint comment scan + GraphQL review threads
# + check-runs + commit statuses into one JSON bundle. Call sites read the bundle
# via jq instead of re-issuing overlapping gh api calls inline.
#
# Usage:
#   pr-state.sh                                  # Auto-detect PR from current branch
#   pr-state.sh --pr 123                         # Use explicit PR number (skips branch detect)
#   pr-state.sh --pr 123 --stdout                # JSON on stdout, no retained temp bundle
#   pr-state.sh --since <iso-8601>               # Pre-classify bot comments posted since baseline
#   pr-state.sh --pr 123 --since <iso>           # Combined
#   pr-state.sh --infer-candidates               # List session-tracked PR candidates (no GitHub state)
#   pr-state.sh --wait-state-eval <sha> <bundle> # Evaluate wait-state predicate on fetched bundle
#   pr-state.sh --help                           # Print usage
#
# Output: writes JSON to /tmp/pr-state-<PR>-<epoch>.json and prints the path on stdout.
#         (--infer-candidates prints a JSON array to stdout instead — see below.)
#
# Field projection (issue #782): the three REST comment arrays are projected before
#   they enter the bundle — raw GitHub objects carry ~30 fields each and consumers read
#   nine. Kept: id, node_id, body (FULL — never truncated), state, commit_id,
#   original_commit_id, created_at, updated_at, submitted_at, url, html_url,
#   author_association, in_reply_to_id, pull_request_review_id, the inline location
#   fields (path, line, original_line, start_line, original_start_line, side,
#   start_side, position, original_position, subject_type), and user reduced to
#   {login, type, id}. Dropped: diff_hunk, _links, reactions, pull_request_url,
#   issue_url, performed_via_github_app, body_html, body_text, and the rest of the
#   user object. Measured 66% smaller on a live payload (294KB -> 99KB). Interface is
#   unchanged: still "write the bundle to a tempfile, print only the path".
#   Rationale and the full measurement: .claude/reference/compact-result-contract.md
#
# unmarked_replies (issue #1842): top-level integer - User-account inline
#   replies to a review-bot thread that carry no `review-verdict` marker line.
#   ADVISORY ONLY: never a merge blocker, never a finding. It is a proxy (a human
#   on the agent's account counts; PR-level fallback replies are not counted).
#   Contract: lib/pr-state-unmarked-replies.jq; .claude/reference/review-stack-audit.md.
#
# Check-run projection (issue #956): entries in check_runs.all, .failing_runs and
#   .in_progress_runs each carry `app: {slug, id}` — the GitHub App that published
#   the run. A check NAME identifies nothing on its own (any app may publish a
#   check-run under any name), so a consumer asking "did THIS reviewer run here?"
#   has to match the publisher too. Additive: every field these three arrays
#   already carried is unchanged. Absent app data projects as {slug: null, id: null}.
#
# --infer-candidates (shared by /fixpr issue #447 and /wrap issue #448):
#   Reads ~/.claude/session-state.json and prints a JSON array of the PRs this
#   session is actively tracking (those with a non-null .phase), newest activity
#   first (by .last_cron_action.at). No git branch, gh, or network calls are made
#   for the candidate set itself — this is the fast no-argument inference path for
#   /fixpr and /wrap. Each element:
#       { "number": <int>, "phase": <str|null>, "reviewer": <str|null>,
#         "needs": <str|null>, "blocker_kind": <str|null>,
#         "owner_repo": <str|null>, "root_repo": <str|null>,
#         "last_action_at": <iso-8601|"">, "same_repo": <true|false|null> }
#   `same_repo` is true/false when both the current repo (via git remote URL) and
#   the candidate's stored owner_repo are known, else null ("unknown — don't filter
#   it out"). Always exits 0 with `[]` when the state file is missing or tracks no
#   active PRs. Cannot be combined with --pr or --since.
#
# --wait-state-eval <sha> <bundle_file> (extracted from /fixpr Step 4d, Issue #788):
#   Evaluates the wait-state predicate on an already-fetched bundle file (written by a
#   prior pr-state.sh --pr call), scoped to the given SHA. Outputs a JSON object:
#     { "head_moved": bool, "bots_pending": [str], "ci_pending": [str],
#       "ci_failing": [str], "new_findings": int }
#   head_moved is true when pr.head_sha != <sha> (external push while waiting).
#   bots_pending lists bot logins still running (participating bots not yet done).
#   ci_pending lists non-review-bot CI check names not yet completed.
#   ci_failing lists non-review-bot CI checks with a blocking conclusion.
#   new_findings is the finding count from new_since_baseline.
#   Cannot be combined with --pr, --since, or --infer-candidates.
#   Exit code 0 on success; 2 on usage error.
#
# Platform notes:
#   Windows Git Bash quirk (issue #1161): process substitution (`< <(...)`) reads
#   through a FIFO/temp path that appears to append a trailing `\r` to each line
#   of jq output, so a plain `read` populates variables with the CR still attached
#   (e.g. `PR_STATE="OPEN\r"` instead of `"OPEN"`). String comparisons like
#   `[[ "$PR_STATE" != "OPEN" ]]` then fail spuriously, and any variable spliced
#   into a URL or API path carries a stray CR. Every variable populated by the
#   post-`gh pr view` read block below is stripped with `"${var%$'\r'}"` — a
#   no-op on macOS/Linux, safe cross-platform. A blanket `tr -d '\r'` at the
#   pipeline source was rejected because it would strip legitimate CRs from
#   comment bodies flowing through the REST endpoints downstream.
#
# Exit codes:
#   0  OK
#   2  usage error (unknown flag, --since missing value, incompatible flag combo)
#   3  no git branch AND no --pr given
#   4  PR closed, merged, or not found
#   5  gh/network error

set -euo pipefail
printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(basename "$0")" "${*//$'\n'/ }" 2>/dev/null >> "$HOME/.claude/script-usage.log" || true

# Wrap every `gh` invocation so any auth/network/API failure maps to exit code 5
# (the documented "gh/network error" code in the CLI contract). Under `set -e`,
# a bare `gh ...` would exit with whatever code gh returned — typically 1 — and
# callers relying on this script's exit contract would see the wrong code.
#
# Uses `|| status=$?` to capture the exit status without triggering `set -e`
# on failure (the `||` branch makes the whole expression succeed).
run_gh() {
  local output status=0
  output=$(gh "$@" 2>&1) || status=$?
  if [[ $status -ne 0 ]]; then
    if declare -F gh_rest_is_refusal >/dev/null && gh_rest_is_refusal "$output"; then
      gh_rest_refusal_error "gh $1" "$output"
      exit 5
    fi
    echo "ERROR: gh command failed (exit $status): $output" >&2
    exit 5
  fi
  printf '%s' "$output"
}

STDOUT_JSON=false
PR_ARG=""
SINCE=""
INFER_CANDIDATES=0
WAIT_STATE_EVAL=0
WAIT_STATE_SHA=""
WAIT_STATE_BUNDLE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --stdout) STDOUT_JSON=true; shift ;;
    --infer-candidates)
      INFER_CANDIDATES=1
      shift
      ;;
    --wait-state-eval)
      WAIT_STATE_EVAL=1
      WAIT_STATE_SHA="${2:-}"
      if [[ -z "$WAIT_STATE_SHA" ]]; then
        echo "ERROR: --wait-state-eval requires a SHA argument" >&2
        exit 2
      fi
      WAIT_STATE_BUNDLE="${3:-}"
      if [[ -z "$WAIT_STATE_BUNDLE" ]]; then
        echo "ERROR: --wait-state-eval requires a bundle file argument" >&2
        exit 2
      fi
      shift 3
      ;;
    --pr)
      PR_ARG="${2:-}"
      if [[ -z "$PR_ARG" ]]; then
        echo "ERROR: --pr requires a PR number" >&2
        exit 2
      fi
      # Catch the case where the next arg is another flag (user forgot the value).
      # The integer check below would also catch this, but this error is clearer.
      if [[ "$PR_ARG" == -* ]]; then
        echo "ERROR: --pr requires a PR number; got flag '$PR_ARG'" >&2
        exit 2
      fi
      shift 2
      ;;
    --since)
      SINCE="${2:-}"
      if [[ -z "$SINCE" ]]; then
        echo "ERROR: --since requires an ISO-8601 timestamp" >&2
        exit 2
      fi
      # Catch the case where the next arg is another flag (user forgot the value).
      if [[ "$SINCE" == -* ]]; then
        echo "ERROR: --since requires an ISO-8601 timestamp; got flag '$SINCE'" >&2
        exit 2
      fi
      shift 2
      ;;
    -h|--help)
      # Print the leading `#` comment block (everything after the shebang, up to the first blank line).
      # Delimiter-based extraction survives header edits without needing fixed line numbers.
      awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
        { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

# ----------------------------------------------------------------------
# 0. --infer-candidates: list session-tracked PR candidates and exit.
#    Shared by /fixpr (#447) and /wrap (#448) for no-argument PR inference.
#    Pure read of ~/.claude/session-state.json — no GitHub state is gathered.
# ----------------------------------------------------------------------
if [[ "$INFER_CANDIDATES" -eq 1 ]]; then
  if [[ -n "$PR_ARG" || -n "$SINCE" || "$WAIT_STATE_EVAL" -eq 1 ]]; then
    echo "ERROR: --infer-candidates cannot be combined with --pr, --since, or --wait-state-eval" >&2
    exit 2
  fi
  STATE_FILE="$HOME/.claude/session-state.json"
  if [[ ! -f "$STATE_FILE" ]]; then
    echo "[]"
    exit 0
  fi
  # Best-effort current repo detection so candidates can be flagged same_repo.
  # Derived offline from the git remote URL to avoid any network/auth dependency.
  # Falls back to "" so same_repo is reported as null ("unknown — don't filter").
  _remote_url=$(git remote get-url origin 2>/dev/null || echo "")
  if [[ -n "$_remote_url" ]]; then
    # Handle both HTTPS (https://github.com/owner/repo.git) and SSH (git@github.com:owner/repo.git)
    _remote_url="${_remote_url%.git}"
    CUR_OWNER_REPO="${_remote_url##*github.com[:/]}"
  else
    CUR_OWNER_REPO=""
  fi
  # `(.prs // {})` tolerates a state file with no `prs` key. tonumber? keeps
  # non-numeric keys from aborting the whole pass (defensive — keys are always
  # numeric PR strings in practice).
  # Only the missing-file / empty-prs cases return []; parse/runtime errors are
  # surfaced on stderr so state corruption is visible rather than silently masked.
  # Read the PR map through session-state.sh so it comes back scoped to this
  # repo (issue #638) and a legacy flat file is migrated in memory. Reading
  # the raw top-level `.prs` here used to mix in other repos' PRs, which is
  # exactly what `same_repo` below was invented to paper over.
  #
  # Two buckets are read, not one:
  #   - this repo's scope — PRs known to belong here
  #   - the reserved "_unknown" scope — legacy entries that carried no
  #     owner_repo and whose recorded checkout path no longer resolves, so
  #     their repo genuinely cannot be determined
  # Including the second preserves this helper's original promise (entries
  # with an unknown repo are kept, because dropping them would hide
  # legitimately-tracked PRs) while still excluding every PR known to belong
  # to a DIFFERENT repo — which is the collision the scoping exists to end.
  # On key conflict the scoped entry wins: it is attributed, the other is not.
  # A failed read is reported, never silently downgraded to "no candidates":
  # defaulting quietly to {} would hide a corrupt session-state.json behind an
  # empty candidate list and make PR-tracking bugs undiagnosable.
  _state_sh="$(cd "$(dirname "$0")" && pwd)/session-state.sh"
  if ! _prs_scoped=$("$_state_sh" --get '.prs // {}' 2>/dev/null); then
    echo "WARNING: pr-state.sh --infer-candidates: could not read this repo's PR scope from $STATE_FILE (session-state.sh failed); treating as empty — state may be corrupt" >&2
    _prs_scoped="{}"
  fi
  [[ -z "$_prs_scoped" || "$_prs_scoped" == "null" ]] && _prs_scoped="{}"
  if ! _prs_unknown=$("$_state_sh" --raw-path --get '.repos["_unknown"].prs // {}' 2>/dev/null); then
    echo "WARNING: pr-state.sh --infer-candidates: could not read the _unknown PR scope from $STATE_FILE; treating as empty — state may be corrupt" >&2
    _prs_unknown="{}"
  fi
  [[ -z "$_prs_unknown" || "$_prs_unknown" == "null" ]] && _prs_unknown="{}"
  _jq_out=$(jq -c --arg cur "$CUR_OWNER_REPO" \
      --argjson scoped "$_prs_scoped" --argjson unknown "$_prs_unknown" '
    [ ( ($unknown | map_values(. + {_scope: "unknown"}))
        + ($scoped  | map_values(. + {_scope: "repo"})) )
      | to_entries[]
      | select(.value.phase != null)
      | {
          number: (.key | tonumber? // .key),
          phase: (.value.phase // null),
          reviewer: (.value.reviewer // null),
          needs: (.value.needs // null),
          blocker_kind: (.value.blocker_kind // null),
          owner_repo: (.value.owner_repo // null),
          root_repo: (.value.root_repo // null),
          # `?` (issue #640, CodeAnt finding on PR #654) suppresses the
          # "Cannot index string with \"at\"" error a pre-existing malformed
          # (non-object) last_cron_action would otherwise raise — without it,
          # ONE corrupted entry aborts this whole array comprehension and the
          # caller falls back to printing "[]" for every candidate, not just
          # the bad one.
          last_action_at: (.value.last_cron_action.at? // ""),
          same_repo: (
            # Tri-state, in strict order: unattributed entry -> null;
            # current repo not resolvable -> null (never claim certainty we do
            # not have, even for a scoped entry, since an unresolvable context
            # is exactly when the scope itself may be the "_unknown" bucket);
            # otherwise structural membership. Entries from the "_unknown" bucket
            # keep the original "unknown - do not filter" meaning of null.
            # owner_repo is still consulted when present so a mismatch left
            # behind by pre-#638 state stays visible rather than asserted away.
            if .value._scope == "unknown" then null
            elif $cur == "" then null
            elif (.value.owner_repo // "") == "" then true
            else (.value.owner_repo == $cur) end
          )
        }
    ]
    | sort_by(.last_action_at) | reverse
  ' <<<'{}' 2>&1)
  _jq_rc=$?
  if [[ $_jq_rc -ne 0 ]]; then
    echo "WARNING: pr-state.sh --infer-candidates: failed to parse $STATE_FILE (jq exit $_jq_rc): $_jq_out" >&2
    echo "[]"
  else
    echo "$_jq_out"
  fi
  exit 0
fi

# ----------------------------------------------------------------------
# 0b. --wait-state-eval: evaluate the per-tick wait-state predicate on an
#     already-fetched bundle file and exit.
#     Extracted from /fixpr Step 4d (Issue #788 hotspot extraction).
#     The surrounding in-turn loop, sleep/cap, and heartbeat control flow
#     stay in fixpr/SKILL.md — only the shared predicate lives here.
# ----------------------------------------------------------------------
if [[ "$WAIT_STATE_EVAL" -eq 1 ]]; then
  if [[ -n "$PR_ARG" || -n "$SINCE" || "$INFER_CANDIDATES" -eq 1 ]]; then
    echo "ERROR: --wait-state-eval cannot be combined with --pr, --since, or --infer-candidates" >&2
    exit 2
  fi
  if [[ ! -f "$WAIT_STATE_BUNDLE" ]]; then
    echo "ERROR: --wait-state-eval bundle file not found: $WAIT_STATE_BUNDLE" >&2
    exit 2
  fi
  jq -c --arg sha "$WAIT_STATE_SHA" '
    . as $root
    # Match reviewer checks by publisher when present, and by name only for
    # older bundles without a slug (issue #1953).
    | ["coderabbitai[bot]","cursor[bot]","codeant-ai[bot]","greptile-apps[bot]"] as $botlist
    | def check_reviewer:
        (.app.slug // "" | ascii_downcase) as $slug
        | if $slug != "" then
            {"coderabbit":"coderabbitai[bot]","coderabbitai":"coderabbitai[bot]",
             "codeant":"codeant-ai[bot]","codeant-ai":"codeant-ai[bot]",
             "cursor":"cursor[bot]","cursor-com":"cursor[bot]",
             "greptile":"greptile-apps[bot]","greptile-apps":"greptile-apps[bot]"}[$slug] // ""
          else
            (.name // "" | ascii_downcase)
            | if contains("coderabbit") then "coderabbitai[bot]"
              elif contains("codeant") then "codeant-ai[bot]"
              elif contains("cursor") or contains("bugbot") then "cursor[bot]"
              elif contains("greptile") then "greptile-apps[bot]"
              else "" end
          end;
    ([$root.comments.reviews[]?.user.login,
      $root.comments.inline[]?.user.login,
      $root.comments.conversation[]?.user.login]
     | map(select(. as $l | $botlist | index($l) != null)) | unique) as $participants
    | (($root.check_runs.all // [])
       | map(select(
           ((.app.slug // "") as $slug
            | if $slug == "" then (.name // "") | IN("Graphite / AI Reviews", "Graphite / mergeability_check")
              else $slug | IN("graphite-app", "graphite") end) | not))) as $checks
    | ($root.bot_statuses // {}) as $bstat
    | ($participants | map(. as $bot
        | {bot: $bot,
           done: (
             # Review object pinned to the watched SHA. EXCLUDED for BugBot:
             # cursor[bot] commit_id is stale/unreliable — gate BugBot by its
             # check-run only (memory feedback_bugbot_commit_id_stale).
             ( $bot != "cursor[bot]"
               and any($root.comments.reviews[]?;
                       .user.login == $bot and (.commit_id // "") == $sha) )
             # Completed check-run on the watched SHA (check_runs are fetched per
             # HEAD SHA, so SHA scoping is implicit). conclusion neutral still
             # counts as complete — BugBot uses neutral for "findings posted".
             or any($checks[]?;
                    check_reviewer == $bot
                    and .status == "completed")
             # CR/Greptile also report via commit statuses on the watched SHA.
             or ( $bot == "coderabbitai[bot]" and (($bstat.CodeRabbit.state // "pending") != "pending") )
             or ( $bot == "greptile-apps[bot]" and (($bstat.Greptile.state // "pending") != "pending") )
           )})) as $bots
    | {head_moved: ($root.pr.head_sha != $sha),
       bots_pending: ($bots | map(select(.done | not) | .bot)),
       ci_pending: [ $checks[] | select(check_reviewer == "" and .status != "completed") | .name ],
       ci_failing: [ $checks[] | select(check_reviewer == ""
                     and (.conclusion == "failure" or .conclusion == "timed_out"
                          or .conclusion == "action_required" or .conclusion == "startup_failure"
                          or .conclusion == "stale")) | .name ],
       new_findings: ($root.new_since_baseline // {} | . as $delta
         | if has("reviews") and has("inline") and has("conversation") then
             [ $delta.reviews[]?, $delta.inline[]?, $delta.conversation[]?
               | select(.user as $login | $botlist | index($login) != null)
               | select(.classification.class == "finding") ] | length
           else .finding_count // 0 end)}
  ' "$WAIT_STATE_BUNDLE"
  exit 0
fi

# The full PR snapshot uses canonical jq programs stored beside this script.
# Resolve them only after the standalone modes above have exited: --help,
# --infer-candidates, and --wait-state-eval deliberately do not depend on these
# full-snapshot filters. A partial deployment is an operational/runtime error,
# which stays on the existing exit-5 contract.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PR_STATE_CR_SPLIT_JQ="$SCRIPT_DIR/lib/pr-state-cr-split.jq"
PR_STATE_CLASSIFY_JQ="$SCRIPT_DIR/lib/pr-state-classify.jq"
PR_STATE_UNMARKED_JQ="$SCRIPT_DIR/lib/pr-state-unmarked-replies.jq"
for required_filter in "$PR_STATE_CR_SPLIT_JQ" "$PR_STATE_CLASSIFY_JQ" "$PR_STATE_UNMARKED_JQ" "$SCRIPT_DIR/lib/check-run-conclusions.jq"; do
  if [[ ! -f "$required_filter" || ! -r "$required_filter" ]]; then
    echo "ERROR: required pr-state jq filter not readable: $required_filter" >&2
    exit 5
  fi
done

# REST-only reads for sessions whose GitHub proxy refuses `gh pr view`,
# `gh repo view` and GraphQL (Issue #2816). The convenience call still runs
# first; the REST path is taken only after a refusal (or with GH_REST_ONLY=1),
# so local output and exit codes are unchanged. A missing library keeps the old
# behaviour (no REST fallback).
if [[ ! -r "$SCRIPT_DIR/lib/gh-rest.sh" ]] || ! . "$SCRIPT_DIR/lib/gh-rest.sh" 2>/dev/null; then
  gh_rest_only() { return 1; }
  gh_rest_is_refusal() { return 1; }
fi
REST_OWNER_REPO=""
rest_owner_repo() {
  [[ -n "$REST_OWNER_REPO" ]] && return 0
  if ! REST_OWNER_REPO=$(gh_rest_owner_repo); then
    REST_OWNER_REPO=""
    echo "ERROR: gh repo view was refused by the GitHub proxy and owner/repo could not be read from the git remote" >&2
    exit 5
  fi
}
# pr_view_rest [N] -> sets PR_JSON in `gh pr view --json` field names. No N:
# the open PR for $BRANCH. Same exit contract as the gh path (4 not found, 5 other).
pr_view_rest() {
  local n="${1:-}" out
  rest_owner_repo
  if [[ -z "$n" ]]; then
    if ! out=$(gh_rest_pr_for_branch "$REST_OWNER_REPO" "$BRANCH" 2>&1); then
      if grep -qi 'no pull requests found' <<<"$out"; then
        echo "ERROR: no PR found for branch $BRANCH" >&2
        exit 4
      fi
      echo "ERROR: REST PR lookup failed: $out" >&2
      exit 5
    fi
    n="$out"
  fi
  if ! PR_JSON=$(gh_rest_pr_view "$REST_OWNER_REPO" "$n" 2>&1); then
    if grep -qiE 'HTTP 404|Not Found' <<<"$PR_JSON"; then
      echo "ERROR: PR #$n not found" >&2
      exit 4
    fi
    echo "ERROR: REST PR read failed: $PR_JSON" >&2
    exit 5
  fi
}

# ----------------------------------------------------------------------
# 1. PR context
# ----------------------------------------------------------------------
# Resolve PR context. Two paths:
#   (a) --pr N: use explicit PR number, branch is informational (read from PR metadata)
#   (b) default: auto-detect from current branch (today's fixpr/audit.sh behavior)
if [[ -n "$PR_ARG" ]]; then
  # Validate --pr is a positive integer
  if ! [[ "$PR_ARG" =~ ^[0-9]+$ ]]; then
    echo "ERROR: --pr value must be a positive integer (got: $PR_ARG)" >&2
    exit 2
  fi
  if gh_rest_only; then
    pr_view_rest "$PR_ARG"
  elif ! PR_JSON=$(gh pr view "$PR_ARG" --json number,headRefName,headRefOid,state,url,mergeStateStatus,mergeable,reviewDecision 2>&1); then
    if gh_rest_is_refusal "$PR_JSON"; then
      gh_rest_enable
      pr_view_rest "$PR_ARG"
    else
      # Distinguish "not found" (404) from other gh errors
      if grep -qiE 'not found|could not resolve|no pull request' <<<"$PR_JSON"; then
        echo "ERROR: PR #$PR_ARG not found" >&2
        exit 4
      fi
      echo "ERROR: gh pr view failed: $PR_JSON" >&2
      exit 5
    fi
  fi
  BRANCH=$(echo "$PR_JSON" | jq -r '.headRefName // ""')
else
  BRANCH=$(git branch --show-current 2>/dev/null || echo "")
  if [[ -z "$BRANCH" ]]; then
    echo "ERROR: not on a git branch and no --pr given (detached HEAD?)" >&2
    exit 3
  fi
  if gh_rest_only; then
    pr_view_rest
  elif ! PR_JSON=$(gh pr view --json number,headRefName,headRefOid,state,url,mergeStateStatus,mergeable,reviewDecision 2>&1); then
    if gh_rest_is_refusal "$PR_JSON"; then
      gh_rest_enable
      pr_view_rest
    else
      if grep -qiE 'no pull requests|not found|could not resolve' <<<"$PR_JSON"; then
        echo "ERROR: no PR found for branch $BRANCH" >&2
        exit 4
      fi
      echo "ERROR: gh pr view failed: $PR_JSON" >&2
      exit 5
    fi
  fi
fi

# One jq pass extracts every field we need from PR_JSON.
# Uses a `read` block rather than `mapfile` — macOS ships bash 3.2, which has no mapfile/readarray.
# headRefOid is the authoritative current HEAD SHA — do NOT use .commits[-1].oid (depends on array order).
{ IFS= read -r PR_NUMBER
  IFS= read -r PR_STATE
  IFS= read -r HEAD_SHA
  IFS= read -r PR_URL
  IFS= read -r MERGE_STATE
  IFS= read -r MERGEABLE
  IFS= read -r REVIEW_DECISION
} < <(echo "$PR_JSON" | jq -r '
  .number,
  .state,
  (.headRefOid // ""),
  (.url // ""),
  (.mergeStateStatus // ""),
  (.mergeable // ""),
  (.reviewDecision // "")')

# Strip trailing CR that Windows Git Bash process substitution injects on each
# line of jq output. Without this, comparisons like `[[ "$PR_STATE" != "OPEN" ]]`
# fire spuriously and API path fragments (HEAD_SHA, etc.) carry a stray \r.
# No-op on macOS/Linux. See "Platform notes" in the file header.
PR_NUMBER="${PR_NUMBER%$'\r'}"
PR_STATE="${PR_STATE%$'\r'}"
HEAD_SHA="${HEAD_SHA%$'\r'}"
PR_URL="${PR_URL%$'\r'}"
MERGE_STATE="${MERGE_STATE%$'\r'}"
MERGEABLE="${MERGEABLE%$'\r'}"
REVIEW_DECISION="${REVIEW_DECISION%$'\r'}"

if [[ "$PR_STATE" != "OPEN" ]]; then
  echo "ERROR: PR #$PR_NUMBER is $PR_STATE — nothing to audit" >&2
  exit 4
fi

if gh_rest_only; then
  rest_owner_repo
  OWNER_REPO="$REST_OWNER_REPO"
elif ! OWNER_REPO=$(gh repo view --json nameWithOwner --jq '.nameWithOwner' 2>&1); then
  if gh_rest_is_refusal "$OWNER_REPO"; then
    gh_rest_enable
    rest_owner_repo
    OWNER_REPO="$REST_OWNER_REPO"
  else
    echo "ERROR: gh repo view failed: $OWNER_REPO" >&2
    exit 5
  fi
fi
OWNER="${OWNER_REPO%/*}"
REPO="${OWNER_REPO#*/}"

# Per-PR snapshot (issue #2444): reviews, both comment lists, statuses and the
# check-run list are shared with merge-gate.sh and the other scripts of this poll
# cycle for at most 60s; any doubt is a live read (lib/pr-snapshot.sh). Missing
# library: plain live reads, exactly as before.
if [[ -r "$SCRIPT_DIR/lib/pr-snapshot.sh" ]] && . "$SCRIPT_DIR/lib/pr-snapshot.sh" 2>/dev/null; then
  pr_snap_init "$OWNER/$REPO" "$PR_NUMBER" "$HEAD_SHA" || true
  pr_snap_prefetch || true   # one GraphQL read instead of 4-5 REST (Issue #2868)
else
  pr_snap_list() { if gh_rest_only; then gh_rest_paginate "$2"; else gh api --paginate "$2"; fi; }
fi
# run_gh for a snapshot-backed list read (same failure contract: exit 5).
run_snap() {
  local output status=0
  output=$(pr_snap_list "$@" 2>&1) || status=$?
  if [[ $status -ne 0 ]]; then
    if declare -F gh_rest_is_refusal >/dev/null && gh_rest_is_refusal "$output"; then
      gh_rest_refusal_error "gh $1" "$output"
      exit 5
    fi
    echo "ERROR: gh command failed (exit $status): $output" >&2
    exit 5
  fi
  printf '%s' "$output"
}

RUN_STARTED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
# Use mktemp so concurrent invocations for the same PR in the same second
# (realistic now that multiple skills share this helper) don't collide.
# macOS mktemp only expands XXXXXX at the END of the template, so create the
# temp file without the .json suffix, then rename. Both the base tempfile and
# the renamed target are unique per-invocation, so the rename cannot clobber
# another concurrent run's output.
if [[ "$STDOUT_JSON" == true ]]; then
  OUT=/dev/stdout
else
  OUT_BASE=$(mktemp "/tmp/pr-state-${PR_NUMBER}-$(date -u +%s)-XXXXXX")
  OUT="${OUT_BASE}.json"
  mv "$OUT_BASE" "$OUT"
fi

# Endpoint bodies must never travel through argv (Issue #1565; downstream
# poll-watermarks has the same requirement in Issues #1557/#1562). Keep each
# value inside one private scratch directory; the published OUT survives it.
WORKDIR=$(mktemp -d "${TMPDIR:-/tmp}/pr-state-work-${PR_NUMBER}-XXXXXX")
trap 'rm -rf "$WORKDIR"' EXIT

# ----------------------------------------------------------------------
# 2. Review threads (GraphQL, paginated — authoritative for resolution)
# Use -F cursor (not -f) so "null" is typed as GraphQL null on the first page.
# REST-only sessions read them from the proxy's ccr route after section 5
# instead (they need the inline comments for bodies) — see section 5a.
# ----------------------------------------------------------------------
THREAD_PAGES="$WORKDIR/thread-pages.jsonl"
: > "$THREAD_PAGES"
CURSOR="null"
while ! gh_rest_only; do
  run_gh api graphql -f query='query($owner: String!, $repo: String!, $pr: Int!, $cursor: String) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $pr) {
        reviewThreads(first: 100, after: $cursor) {
          pageInfo { hasNextPage endCursor }
          nodes {
            id
            isResolved
            isOutdated
            comments(first: 10) {
              nodes {
                id
                databaseId
                body
                author { login }
                path
                line
                originalLine
                url
                createdAt
              }
            }
          }
        }
      }
    }
  }' -f owner="$OWNER" -f repo="$REPO" -F pr="$PR_NUMBER" -F cursor="$CURSOR" > "$WORKDIR/thread-page.json"
  jq -c '.data.repository.pullRequest.reviewThreads.nodes' "$WORKDIR/thread-page.json" >> "$THREAD_PAGES"
  HAS_NEXT=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage' "$WORKDIR/thread-page.json")
  [[ "$HAS_NEXT" == "true" ]] || break
  CURSOR=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor' "$WORKDIR/thread-page.json")
done

# Retain one history representation. Final assembly combines pages and derives
# unresolved threads in memory; scratch must not hold two more full copies.
rm -f "$WORKDIR/thread-page.json"

# ----------------------------------------------------------------------
# 3. CI check-runs (paginated)
# ----------------------------------------------------------------------
# Deduped before classification (issue #675): per (app, check name) only the newest
# check suite's runs are kept, so a superseded failure from an earlier re-trigger on
# this SHA is not reported as currently failing. `--jq` runs once per page, so the
# fetch emits a stream of bare run objects — one of the shapes the helper accepts.
CHECK_RUNS_DEDUP="$SCRIPT_DIR/check-runs-dedup.sh"
if [[ ! -x "$CHECK_RUNS_DEDUP" ]]; then
  echo "ERROR: check-runs-dedup.sh not found or not executable at $CHECK_RUNS_DEDUP" >&2
  exit 5
fi
"$SCRIPT_DIR/check-runs-snapshot.sh" --repo "$OWNER/$REPO" --head "$HEAD_SHA" --pr "$PR_NUMBER" > "$WORKDIR/check-runs.json" || exit 5

jq -L "$SCRIPT_DIR/lib" -f "$PR_STATE_CR_SPLIT_JQ" "$WORKDIR/check-runs.json" > "$WORKDIR/cr-split.json"

# ----------------------------------------------------------------------
# 4. Commit statuses — latest per context, plus CR/Greptile bot rollup
# ----------------------------------------------------------------------
run_snap statuses "repos/$OWNER/$REPO/commits/$HEAD_SHA/statuses?per_page=100" | jq -s 'add // []' > "$WORKDIR/statuses.json"

jq '
  [.[] | select(.context == "CodeRabbit" or .context == "Greptile")]
  | group_by(.context)
  | map({
      key: .[0].context,
      value: (sort_by(.updated_at) | last | {state, description, updated_at, target_url})
    })
  | from_entries
' "$WORKDIR/statuses.json" > "$WORKDIR/bot-statuses.json"

# ----------------------------------------------------------------------
# 5. REST comment endpoints (paginated), field-projected
#
# Field projection (issue #782, FU-7 of token-efficiency-audit-2026-07.md).
# These three arrays were the bundle's bulk: raw GitHub objects carry ~30 fields
# each, of which consumers read nine — .id, .body, .state, .user.login,
# .commit_id, .original_commit_id, .created_at, .updated_at, .submitted_at.
# Projecting away the rest, measured on PR #931's live payload:
#   inline   215,723 B -> 67,014 B (69%)   reviews 61,443 B -> 25,700 B (58%)
#   convo     17,009 B ->  6,164 B (64%)   total  294,175 B -> 98,878 B (66%)
# `diff_hunk` + `reactions` + `_links` alone were 121,893 B of the inline array.
#
# BODIES ARE KEPT IN FULL — never truncated. Every downstream classifier
# (pr-state's canonical classifier, review-substance.sh's substance check,
# merge-gate.sh's evidence scan) reads body text, and a truncated body is a
# silent false verdict. This is a payload reduction, not a lossy summary.
#
# Dropped, all verified unreferenced across .claude/{scripts,skills,agents}:
#   reviews: _links, pull_request_url, body_html, body_text
#   inline:  diff_hunk, _links, reactions, pull_request_url, body_html, body_text
#   convo:   reactions, performed_via_github_app, issue_url, body_html, body_text
#   all:     the 18-field `user` object, reduced to {login, type, id}
# `path` + `line` still locate every inline finding, which is what `diff_hunk`
# was being carried for. Add a field back here if a consumer ever needs one.
#
# The GraphQL thread comments in section 2 are already projected at the query.
# ----------------------------------------------------------------------
PROJECT_USER='(if .user == null then null else {login: .user.login, type: .user.type, id: .user.id} end)'

run_snap reviews "repos/$OWNER/$REPO/pulls/$PR_NUMBER/reviews?per_page=100" \
  | jq -s "add // [] | [.[] | {id, node_id, user: $PROJECT_USER, body, state, commit_id,
                               submitted_at, html_url, author_association}]" > "$WORKDIR/reviews.json"
run_snap comments "repos/$OWNER/$REPO/pulls/$PR_NUMBER/comments?per_page=100" \
  | jq -s "add // [] | [.[] | {id, node_id, pull_request_review_id, user: $PROJECT_USER, body,
                               path, line, original_line, start_line, original_start_line,
                               side, start_side, position, original_position, subject_type,
                               commit_id, original_commit_id, in_reply_to_id,
                               created_at, updated_at, url, html_url, author_association}]" > "$WORKDIR/inline.json"
run_snap issue-comments "repos/$OWNER/$REPO/issues/$PR_NUMBER/comments?per_page=100" \
  | jq -s "add // [] | [.[] | {id, node_id, user: $PROJECT_USER, body,
                               created_at, updated_at, url, html_url, author_association}]" > "$WORKDIR/convo.json"

# ----------------------------------------------------------------------
# 5a. Review threads for REST-only sessions (Issue #2816): the proxy's
#     pulls/{n}/ccr/review_threads route, joined to the inline comments above
#     and shaped like the GraphQL nodes (lib/gh-rest.sh gh_rest_review_threads).
# ----------------------------------------------------------------------
if gh_rest_only; then
  if ! gh_rest_review_threads "$OWNER/$REPO" "$PR_NUMBER" "$WORKDIR/inline.json" > "$THREAD_PAGES" 2> "$WORKDIR/threads.err"; then
    echo "ERROR: review threads unavailable over REST: $(head -n 1 "$WORKDIR/threads.err")" >&2
    exit 5
  fi
fi

# ----------------------------------------------------------------------
# 5b. Advisory unmarked-reply count (issue #1842)
#    User-account inline replies to a review-bot thread whose body carries no
#    `<!-- review-verdict: ... -->` marker line. ADVISORY ONLY - nothing gates on
#    it (merge-gate.sh never reads it; /wrap Step 1.2 only prints it). A proxy:
#    a human typing on the agent's account counts, and PR-level fallback replies
#    are not inline, so they are never counted (issue #1829). Computed from the
#    full inline inventory, independent of --since and of thread resolution.
#    Contract: lib/pr-state-unmarked-replies.jq.
# ----------------------------------------------------------------------
UNMARKED_REPLIES=$(jq -f "$PR_STATE_UNMARKED_JQ" "$WORKDIR/inline.json")
if ! [[ "$UNMARKED_REPLIES" =~ ^[0-9]+$ ]]; then
  echo "ERROR: unmarked-replies filter produced a non-integer: '$UNMARKED_REPLIES'" >&2
  exit 5
fi

# ----------------------------------------------------------------------
# 6. New-since-baseline classification (only when --since given)
#    The canonical jq program and its load-bearing branch-order rationale live
#    in lib/pr-state-classify.jq. fixpr/SKILL.md Step 5b documents the contract.
# ----------------------------------------------------------------------
printf '%s\n' 'null' > "$WORKDIR/new-since.json"
if [[ -n "$SINCE" ]]; then
  # Preserve the canonical filter's named-binding interface. Only this
  # file-loading prelude is new; classification rules are not copied.
  cat > "$WORKDIR/classify.jq" <<'CLASSIFY_FILES'
$reviews_file[0] as $reviews | $inline_file[0] as $inline | $conversation_file[0] as $conversation |
CLASSIFY_FILES
  cat "$PR_STATE_CLASSIFY_JQ" >> "$WORKDIR/classify.jq"
  jq -n \
    --slurpfile reviews_file "$WORKDIR/reviews.json" \
    --slurpfile inline_file "$WORKDIR/inline.json" \
    --slurpfile conversation_file "$WORKDIR/convo.json" \
    --arg since "$SINCE" \
    -f "$WORKDIR/classify.jq" > "$WORKDIR/new-since.json"
fi

# ----------------------------------------------------------------------
# 7. Assemble final JSON
# ----------------------------------------------------------------------
jq -n \
  --arg schema "1.0" \
  --argjson pr_number "$PR_NUMBER" \
  --arg branch "$BRANCH" \
  --arg owner "$OWNER" \
  --arg repo "$REPO" \
  --arg head_sha "$HEAD_SHA" \
  --arg pr_state "$PR_STATE" \
  --arg pr_url "$PR_URL" \
  --arg merge_state "$MERGE_STATE" \
  --arg mergeable "$MERGEABLE" \
  --arg review_decision "$REVIEW_DECISION" \
  --arg run_started_at "$RUN_STARTED_AT" \
  --arg since "$SINCE" \
  --slurpfile thread_pages_file "$THREAD_PAGES" \
  --slurpfile cr_split_file "$WORKDIR/cr-split.json" \
  --slurpfile statuses_file "$WORKDIR/statuses.json" \
  --slurpfile bot_statuses_file "$WORKDIR/bot-statuses.json" \
  --slurpfile reviews_file "$WORKDIR/reviews.json" \
  --slurpfile inline_file "$WORKDIR/inline.json" \
  --slurpfile conversation_file "$WORKDIR/convo.json" \
  --slurpfile new_since_file "$WORKDIR/new-since.json" \
  --argjson unmarked_replies "$UNMARKED_REPLIES" \
  '($thread_pages_file | add // []) as $threads_all |
    ($threads_all | map(select(.isResolved == false))) as $threads_unresolved |
    $cr_split_file[0] as $cr_split |
    $statuses_file[0] as $statuses |
    $bot_statuses_file[0] as $bot_statuses |
    $reviews_file[0] as $reviews |
    $inline_file[0] as $inline |
    $conversation_file[0] as $conversation |
    $new_since_file[0] as $new_since |
    {
    schema_version: $schema,
    pr: {
      number: $pr_number,
      branch: $branch,
      owner: $owner,
      repo: $repo,
      state: $pr_state,
      url: $pr_url,
      head_sha: $head_sha
    },
    run_started_at: $run_started_at,
    since: (if $since == "" then null else $since end),
    threads: {
      total: ($threads_all | length),
      resolved_count: ([$threads_all[] | select(.isResolved)] | length),
      unresolved_count: ($threads_unresolved | length),
      unresolved: $threads_unresolved,
      all: $threads_all
    },
    check_runs: $cr_split,
    commit_statuses: $statuses,
    bot_statuses: $bot_statuses,
    comments: {
      reviews: $reviews,
      inline: $inline,
      conversation: $conversation
    },
    new_since_baseline: $new_since,
    unmarked_replies: $unmarked_replies,
    merge_state: {
      mergeable: $mergeable,
      mergeStateStatus: $merge_state,
      reviewDecision: $review_decision
    }
  }' > "$OUT"

if [[ "$STDOUT_JSON" != true ]]; then echo "$OUT"; fi
