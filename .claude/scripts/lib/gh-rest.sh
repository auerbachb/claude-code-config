#!/usr/bin/env bash
# lib/gh-rest.sh — REST-only GitHub reads for sessions whose proxy serves `gh api`
# and refuses everything else (Issue #2816).
# catalog: pr-state-polling — Resolve repo, PR snapshot, paged lists and review threads over REST when gh convenience commands and GraphQL are refused
#
# Claude Code cloud sessions and Project threads reach GitHub through a proxy that
# serves REST calls made with `gh api` and answers `gh pr view`, `gh repo view`,
# `gh issue …` and every GraphQL query with HTTP 403. Scripts source this file and
# keep their existing convenience call first; only when that call is refused do
# they switch to the REST functions below. Local output and exit codes therefore do
# not change. After the first refusal a caller runs `gh_rest_enable`, which exports
# GH_REST_ONLY=1 so child scripts skip the refused call (and `--paginate`, which can
# stop silently after the first page behind the proxy). GH_REST_ONLY=1 may also be
# set by hand to force the REST path.
#
# Source it; do not execute it. Every function prints to stdout and returns
# non-zero on failure; errors go to stderr. No token is read, passed or stored.
#
# Functions:
#   gh_rest_only                      0 when GH_REST_ONLY=1
#   gh_rest_enable                    export GH_REST_ONLY=1
#   gh_rest_is_refusal <text>         0 when <text> is the proxy's refusal
#   gh_rest_refusal_error <what> <text>
#                                     print "ERROR: <what> was refused by the GitHub proxy …"
#   gh_rest_owner_repo [dir]          owner/repo from the git remote (no `gh repo view`)
#   gh_rest_map_merge_state <s>       REST mergeable_state -> mergeStateStatus
#   gh_rest_map_mergeable <v>         REST mergeable (true/false/null) -> MERGEABLE/CONFLICTING/UNKNOWN
#   gh_rest_pr_view <owner/repo> <n>  PR snapshot in `gh pr view --json` field names
#   gh_rest_pr_for_branch <owner/repo> <branch>
#                                     number of the open PR whose head is <branch>
#   gh_rest_paginate <endpoint>       every page of a list, one page per line, via per_page=100&page=N
#   gh_rest_review_threads <owner/repo> <n> <inline-comments.json>
#                                     review threads (ccr route) in pr-state's GraphQL node shape

# Text the proxy returns for a refused call. Match on the proxy's own wording, and
# on a 403 for the GraphQL endpoint, never on a bare 403 (a real permission error
# must stay a permission error).
_GH_REST_REFUSAL_RE='not available from Claude Code sessions|graphql.*HTTP 403|HTTP 403.*graphql'

gh_rest_only() { [[ "${GH_REST_ONLY:-}" == "1" ]]; }

gh_rest_enable() { export GH_REST_ONLY=1; }

gh_rest_is_refusal() {
  grep -qiE "$_GH_REST_REFUSAL_RE" <<<"${1:-}"
}

gh_rest_refusal_error() {
  local what="$1" text="${2:-}" first
  first="$(printf '%s\n' "$text" | head -n 1 | cut -c1-200)"
  printf 'ERROR: %s was refused by the GitHub proxy (this session serves only REST `gh api` calls): %s\n' "$what" "$first" >&2
}

# owner/repo from a GitHub remote URL. Accepts https, ssh and scp forms, with or
# without .git, and a local proxy path ending in /git/<owner>/<repo>.
gh_rest_owner_repo() {
  local dir="${1:-.}" url path
  url="$(git -C "$dir" remote get-url origin 2>/dev/null)" || return 1
  [[ -n "$url" ]] || return 1
  url="${url%/}"
  url="${url%.git}"
  case "$url" in
    *github.com[:/]*) path="${url##*github.com}"; path="${path#[:/]}" ;;
    */git/*/*)        path="${url##*/git/}" ;;
    *)                return 1 ;;
  esac
  [[ "$path" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || return 1
  printf '%s\n' "$path"
}

# REST `mergeable_state` uses lowercase names; GraphQL `mergeStateStatus`, which the
# rules read, uses the uppercase forms. null and anything unrecognised -> UNKNOWN.
gh_rest_map_merge_state() {
  case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
    clean)     echo CLEAN ;;
    behind)    echo BEHIND ;;
    dirty)     echo DIRTY ;;
    blocked)   echo BLOCKED ;;
    unstable)  echo UNSTABLE ;;
    has_hooks) echo HAS_HOOKS ;;
    draft)     echo DRAFT ;;
    *)         echo UNKNOWN ;;
  esac
}

gh_rest_map_mergeable() {
  case "${1:-}" in
    true)  echo MERGEABLE ;;
    false) echo CONFLICTING ;;
    *)     echo UNKNOWN ;;
  esac
}

# The jq form of the two maps above, shared by gh_rest_pr_view.
_GH_REST_PR_JQ='
  def merge_state: (. // "" | ascii_downcase) as $s
    | {clean:"CLEAN",behind:"BEHIND",dirty:"DIRTY",blocked:"BLOCKED",unstable:"UNSTABLE",
       has_hooks:"HAS_HOOKS",draft:"DRAFT"}[$s] // "UNKNOWN";
  {
    number,
    headRefName: (.head.ref // ""),
    headRefOid: (.head.sha // ""),
    state: (if .merged_at != null or .merged == true then "MERGED"
            elif .state == "open" then "OPEN" else "CLOSED" end),
    url: (.html_url // ""),
    mergeStateStatus: (.mergeable_state | merge_state),
    mergeable: (if .mergeable == true then "MERGEABLE"
                elif .mergeable == false then "CONFLICTING" else "UNKNOWN" end),
    reviewDecision: "",
    isDraft: (.draft // false)
  }'

# reviewDecision has no REST field (GitHub derives it from branch protection);
# it is returned empty, which every caller already treats as "not decided".
gh_rest_pr_view() {
  local repo="$1" n="$2" raw
  raw="$(gh api "repos/$repo/pulls/$n" 2>&1)" || { printf '%s\n' "$raw" >&2; return 1; }
  printf '%s' "$raw" | jq -c "$_GH_REST_PR_JQ"
}

gh_rest_pr_for_branch() {
  local repo="$1" branch="$2" raw n
  raw="$(gh api -X GET "repos/$repo/pulls" -f state=open -f head="${repo%%/*}:$branch" -f per_page=100 2>&1)" \
    || { printf '%s\n' "$raw" >&2; return 1; }
  n="$(printf '%s' "$raw" | jq -r 'if type == "array" and length > 0 then .[0].number else empty end' 2>/dev/null)"
  [[ "$n" =~ ^[0-9]+$ ]] || { echo "no pull requests found for branch $branch" >&2; return 1; }
  printf '%s\n' "$n"
}

# Pages a list endpoint explicitly. Each page is printed as one line, the same
# stream `gh api --paginate` prints, so `jq -s 'add'` and check-runs-dedup.sh read
# it unchanged. A page is an array, or an object whose first array field is the
# list (check_runs, workflow_runs, items, …). Stops at the first short page.
# GH_REST_MAX_PAGES (default 100) bounds a runaway; hitting it is an error, never
# a silent truncation.
gh_rest_paginate() {
  local endpoint="$1" base sep page=1 raw count max="${GH_REST_MAX_PAGES:-100}"
  base="$(printf '%s' "$endpoint" | sed -E 's/([?&])(per_page|page)=[0-9]*&?/\1/g; s/[?&]$//')"
  if [[ "$base" == *\?* ]]; then sep='&'; else sep='?'; fi
  while :; do
    raw="$(gh api "${base}${sep}per_page=100&page=${page}" 2>&1)" || { printf '%s\n' "$raw" >&2; return 1; }
    count="$(printf '%s' "$raw" | jq -r '
      if type == "array" then length
      elif type == "object" then ([.[] | select(type == "array")] | if length > 0 then (.[0] | length) else 0 end)
      else error("not a list page") end' 2>/dev/null)" \
      || { echo "gh_rest_paginate: unreadable page $page of $base" >&2; return 1; }
    printf '%s\n' "$(printf '%s' "$raw" | jq -c .)"
    (( count < 100 )) && return 0
    page=$((page + 1))
    if (( page > max )); then
      echo "gh_rest_paginate: more than $max pages at $base" >&2
      return 1
    fi
  done
}

# Review threads from the proxy's ccr route, shaped like the GraphQL
# reviewThreads nodes pr-state.sh assembles: {id, isResolved, isOutdated,
# comments.nodes[]}. Comment bodies come from the REST inline-comment list the
# caller already fetched (a file holding one array). The ccr route carries no
# thread node id, so `id` is "ccr:<first comment id>" and the first comment id is
# kept in `ccr_comment_id`, which is what the ccr resolve route takes.
gh_rest_review_threads() {
  local repo="$1" n="$2" inline_file="$3" raw
  raw="$(gh api "repos/$repo/pulls/$n/ccr/review_threads" 2>&1)" || { printf '%s\n' "$raw" >&2; return 1; }
  printf '%s' "$raw" | jq -c --slurpfile inline "$inline_file" '
    ($inline[0] // [] | map({key: (.id | tostring), value: .}) | from_entries) as $by_id
    | if type != "array" then error("review_threads is not an array") else . end
    | map(
        (.comment_ids // []) as $ids
        | {
            id: ("ccr:" + (($ids[0] // "") | tostring)),
            ccr_comment_id: ($ids[0] // null),
            isResolved: (.resolved == true),
            isOutdated: (.outdated == true),
            comments: {nodes: [
              $ids[:10][] | tostring | $by_id[.] // {id: .} |
              {
                id: (.node_id // null),
                databaseId: ((.id | tonumber?) // null),
                body: (.body // null),
                author: (if .user then {login: .user.login} else null end),
                path: (.path // null),
                line: (.line // null),
                originalLine: (.original_line // null),
                url: (.html_url // null),
                createdAt: (.created_at // null)
              }
            ]}
          })'
}
