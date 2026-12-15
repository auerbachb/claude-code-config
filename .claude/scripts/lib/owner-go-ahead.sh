#!/usr/bin/env bash
# owner-go-ahead.sh — the owner's go-ahead for a guardrail-tier PR (issue #2812).
# *(library — sourced by merge-gate.sh, do not execute)*
#
# Sourced by merge-gate.sh. A PR whose review tier reports owner_go_ahead: true
# (review-tier.sh; the `Go-ahead: owner` row of `## Review policy`) merges only
# after the owner applies the `owner-go-ahead` label to its current HEAD.
#
# Why a label: agents open PRs as the owner, and GitHub refuses self-approval,
# so a required approving review can never be given. A label event records who
# applied it and when. Agents never apply or re-apply this label themselves
# (.claude/reference/review-policy.md §This repo's tiers); the owner does, in
# the GitHub UI, after looking at the change.
#
#   oga_check <owner/repo> <pr_number> <head_sha> <pr_author>
#
# Prints one JSON object and returns 0:
#   {"met": true|false, "label": "owner-go-ahead", "reason": "<why not>"|null,
#    "labeled_at": "<ts>"|null, "labeled_by": "<login>"|null,
#    "head_committed_at": "<ts>"|null}
#
# met is true only when ALL hold:
#   - the newest `labeled`/`unlabeled` event for the label is `labeled`
#     (so the label is on the PR now);
#   - that event's actor is a User (not a Bot) whose login is the PR author;
#   - it was applied at or after HEAD's anchor — the latest of its committer
#     date, the earliest check-run start on HEAD and the newest force-push
#     event — so a push after the go-ahead needs a fresh one (remove and
#     re-apply the label). head_committed_at reports that anchor.
# Any read failure is met: false with reason "unreadable: …" — fail closed.
#
# OGA_LABEL overrides the label name for tests only.

OGA_LABEL="${OGA_LABEL:-owner-go-ahead}"

oga_emit() {
  # oga_emit <met> <reason> <labeled_at> <labeled_by> <head_ts>
  jq -cn --argjson met "$1" --arg reason "$2" --arg at "$3" --arg by "$4" \
    --arg head "$5" --arg label "$OGA_LABEL" \
    '{met: $met, label: $label,
      reason: (if $reason == "" then null else $reason end),
      labeled_at: (if $at == "" then null else $at end),
      labeled_by: (if $by == "" then null else $by end),
      head_committed_at: (if $head == "" then null else $head end)}'
}

oga_check() {
  local repo="$1" pr="$2" sha="$3" author="$4"
  if [[ -z "$repo" || -z "$pr" || -z "$sha" || -z "$author" ]]; then
    oga_emit false "unreadable: missing repo, PR, HEAD or author" "" "" ""
    return 0
  fi

  local head_ts
  if ! head_ts=$(gh api "repos/$repo/commits/$sha" --jq '.commit.committer.date // ""' 2>/dev/null) \
      || [[ ! "$head_ts" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]]; then
    oga_emit false "unreadable: HEAD commit date" "" "" ""
    return 0
  fi

  # Issue events, oldest first. Page by hand (per_page=100&page=N): --paginate
  # can stop after the first page. Up to 3000 events; page 31 must be empty.
  local page=1 chunk events='[]' n
  while :; do
    if ! chunk=$(gh api "repos/$repo/issues/$pr/events?per_page=100&page=$page" 2>/dev/null) \
        || ! n=$(printf '%s' "$chunk" | jq -e 'if type == "array" then length else error end' 2>/dev/null); then
      oga_emit false "unreadable: issue events" "" "" "$head_ts"
      return 0
    fi
    if (( page > 30 )); then
      (( n == 0 )) && break
      oga_emit false "unreadable: more than 3000 issue events" "" "" "$head_ts"
      return 0
    fi
    events=$(jq -cn --argjson a "$events" --argjson b "$chunk" '$a + $b')
    (( n < 100 )) && break
    page=$((page + 1))
  done

  # A committer date can predate the push (an old commit pushed later), so the
  # anchor is the LATEST of: the committer date, the earliest check-run start on
  # HEAD (GitHub's clock, about push time for a new SHA), and the newest
  # head_ref_force_pushed event (a reset to an older, already-built SHA needs a
  # force-push). The go-ahead must be at or after it.
  local runs_ts fp_ts
  if ! runs_ts=$(gh api "repos/$repo/commits/$sha/check-runs?per_page=100" \
        --jq '[.check_runs[]?.started_at // empty] | sort | first // ""' 2>/dev/null); then
    oga_emit false "unreadable: HEAD check-runs" "" "" "$head_ts"
    return 0
  fi
  fp_ts=$(printf '%s' "$events" | jq -r '[.[] | select(.event == "head_ref_force_pushed") | .created_at // empty] | sort | last // ""') || fp_ts=""
  [[ -n "$runs_ts" && "$runs_ts" > "$head_ts" ]] && head_ts="$runs_ts"
  [[ -n "$fp_ts" && "$fp_ts" > "$head_ts" ]] && head_ts="$fp_ts"

  local last
  last=$(printf '%s' "$events" | jq -c --arg label "$OGA_LABEL" '
    [ .[] | select((.event == "labeled" or .event == "unlabeled")
                   and ((.label.name // "") | ascii_downcase) == ($label | ascii_downcase)) ]
    | sort_by(.created_at) | last // null') || last="null"
  if [[ "$last" == "null" || -z "$last" ]]; then
    oga_emit false "no $OGA_LABEL label from the owner" "" "" "$head_ts"
    return 0
  fi

  local ev at by typ
  ev=$(printf '%s' "$last" | jq -r '.event')
  at=$(printf '%s' "$last" | jq -r '.created_at // ""')
  by=$(printf '%s' "$last" | jq -r '.actor.login // ""')
  typ=$(printf '%s' "$last" | jq -r '.actor.type // ""')
  if [[ "$ev" != "labeled" ]]; then
    oga_emit false "the $OGA_LABEL label was removed" "" "" "$head_ts"
  elif [[ "$typ" != "User" || "$(printf '%s' "$by" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$author" | tr '[:upper:]' '[:lower:]')" ]]; then
    oga_emit false "the $OGA_LABEL label was applied by $by, not the owner" "$at" "$by" "$head_ts"
  elif [[ "$at" < "$head_ts" ]]; then
    oga_emit false "the $OGA_LABEL label predates HEAD — re-apply it after reviewing the new commits" "$at" "$by" "$head_ts"
  else
    oga_emit true "" "$at" "$by" "$head_ts"
  fi
  return 0
}
