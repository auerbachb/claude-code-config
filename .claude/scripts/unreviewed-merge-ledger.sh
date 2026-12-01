#!/usr/bin/env bash
# unreviewed-merge-ledger.sh — durable cross-session, cross-repo ledger of PRs merged
# through the no-review override (issue #1899); read by the overnight backfill (#1900).
# catalog: merge-gate-sequencing — Record, list, and mark backfill status of merges made without an AI review
#
# USAGE
#   unreviewed-merge-ledger.sh merge --pr N [--repo owner/name] (--gate-json <file|-> | --sha <reviewed_head>)
#   unreviewed-merge-ledger.sh snapshot --pr N [--repo owner/name] --discard
#   unreviewed-merge-ledger.sh record --pr N [--repo owner/name] (--gate-json <file|-> | --from-snapshot)
#   unreviewed-merge-ledger.sh list [--repo owner/name] [--pending]
#   unreviewed-merge-ledger.sh backfill --pr N --sha <head_sha> --status <s> [--repo owner/name]
#                                       [--detail-json <file|->]
#   unreviewed-merge-ledger.sh --help
#
# FILE
#   $HOME/.claude/unreviewed-merges.json — {schema_version: 1, entries: [...]}.
#   Every write holds the state-lock.sh lock across the whole read-modify-write
#   and commits with temp + rename. One entry per (repo, pr, head_sha); a
#   repeated `record` is a no-op (exit 0). Repo keys are lowercase owner/name.
#
# merge
#   After the workflow verifies the gate and acceptance criteria, merge at the
#   supplied HEAD. For an override, publish the complete final gate first.
#   Reviewed merges clear unused override snapshots before merging. Both paths
#   hold the same repository/PR snapshot lock through the GitHub merge request.
#   Before either merge, merge-closing-refs.sh must accept that HEAD. A refusal
#   or an unreadable commit list exits 10 and leaves the snapshot untouched.
#   Routing: a met gate with `no_review_override.applied == true` goes to
#   --gate-json; a met normal (approved) gate on CLEAN goes to --sha
#   <head_sha>. A complete normal met gate passed to --gate-json exits 9 and
#   merges nothing. The ledger never checks review, CI, or acceptance
#   criteria itself. Decision
#   table: docs/merge-gate-sequencing.md#which-merge-helper-for-which-gate
# snapshot --discard
#   Remove unused evidence only after GitHub confirms the PR is not merged.
#
# record
#   Run AFTER the merge, with the merge-gate.sh JSON that authorized it. Refuses
#   (exit 4, nothing written) unless the gate JSON shows
#   `met == true` and `no_review_override.applied == true`, AND GitHub confirms
#   the PR is MERGED with headRefOid == the gate's head_sha (3 tries, 2s apart).
#   Then applies the `merged-unreviewed` label (creating it if absent). A label
#   failure is NOT fatal: the row is written with label_applied:false and one
#   stderr warning. Row fields: repo, pr, title, url, head_sha,
#   merge_commit_sha, merged_at, recorded_at, window_seconds, head_anchor_ts,
#   anchor_source, elapsed_seconds, missing_reviewers[{reviewer,reason}],
#   waived_reasons[], excluded_reviewer_checks[], label_applied,
#   backfill_status ("pending").
#   Prints `recorded` or `already-recorded` on stdout. Snapshot recording
#   removes the snapshot after success and retains it on failure. Exit 7
#   means no snapshot is present.
#
# list
#   Prints the entries as one JSON array (oldest first). --repo filters to one
#   repo; --pending keeps backfill_status == "pending". A missing ledger is [].
#
# backfill
#   Sets backfill_status (backfill-review.sh writes pending, reviewed-clean,
#   issues-filed, or skipped) and backfill_updated_at on one entry — the hook
#   Issue #1900's backfill uses. --detail-json stores a JSON object as the
#   entry's `backfill` field (replacing any earlier one): channel, main_sha,
#   reviewed_at, findings[], issues[], skip_reason, label_synced. Exit 4 when
#   no such entry exists or the detail is not a JSON object.
#
# EXIT CODES (session-state.sh convention)
#   0 ok · 2 usage · 4 refused / invalid input / no such entry · 5 write failure
#   6 lock timeout · 7 no snapshot · 8 HOME unset
#   9 (merge --gate-json only) the gate is a met normal gate, not an override;
#     nothing merged, no snapshot written — rerun as merge --sha <head_sha>
#   10 (merge) the closing-reference guard refused, or could not read the commit
#     messages, title, and body. Nothing merged. The snapshot is left as it was.
#     Stderr names unverified-closing-reference, or the indeterminate read.
#     Rewrite the keyword to Refs, push, and rerun the gate. Do not rebase.
#   merge --gate-json: 1 when the GitHub merge request fails (snapshot retained;
#     check the PR state first, GitHub may have merged it).
#   merge --sha: returns the `gh pr merge` status unchanged when the guard passes.
#     Exit 10 is the guard and is returned before `gh pr merge`.
#
# Mechanism: .claude/reference/no-review-override.md

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL="merged-unreviewed"
CONFIRM_TRIES=3
CONFIRM_SLEEP=2

print_usage() { sed -n '2,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }
die() { local rc="$1"; shift; echo "unreviewed-merge-ledger.sh: $*" >&2; exit "$rc"; }

CMD="${1:-}"
case "$CMD" in
  -h|--help) print_usage; exit 0 ;;
  record|merge|snapshot|list|backfill) shift ;;
  "") print_usage >&2; exit 2 ;;
  *) die 2 "unknown subcommand: $CMD" ;;
esac

[[ -n "${HOME:-}" ]] || die 8 "HOME is unset"
LEDGER="$HOME/.claude/unreviewed-merges.json"

PR="" REPO="" GATE_SRC="" FROM_SNAPSHOT=0 DISCARD=0 PENDING=0 SHA="" STATUS="" DETAIL_SRC=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --pr) PR="${2:-}"; shift 2 || die 2 "--pr needs a value" ;;
    --repo) REPO="${2:-}"; shift 2 || die 2 "--repo needs a value" ;;
    --gate-json) GATE_SRC="${2:-}"; shift 2 || die 2 "--gate-json needs a value" ;;
    --from-snapshot) FROM_SNAPSHOT=1; shift ;;
    --discard) DISCARD=1; shift ;;
    --sha) SHA="${2:-}"; shift 2 || die 2 "--sha needs a value" ;;
    --status) STATUS="${2:-}"; shift 2 || die 2 "--status needs a value" ;;
    --detail-json) DETAIL_SRC="${2:-}"; shift 2 || die 2 "--detail-json needs a value" ;;
    --pending) PENDING=1; shift ;;
    *) die 2 "unknown flag: $1" ;;
  esac
done

if [[ "$FROM_SNAPSHOT" == 1 && ( "$CMD" != record || -n "$GATE_SRC" ) ]]; then
  die 2 "--from-snapshot is exclusive to record and cannot be combined with --gate-json"
fi
if [[ "$DISCARD" == 1 && ( "$CMD" != snapshot || -n "$GATE_SRC" ) ]]; then
  die 2 "--discard is exclusive to snapshot and cannot be combined with --gate-json"
fi

normalize_repo() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's#^https://github.com/##' -e 's#\.git$##'; }

read_ledger() { # prints the ledger document, or a fresh one
  if [[ -s "$LEDGER" ]]; then
    jq -ce 'select(type == "object" and (.entries | type == "array"))' "$LEDGER" 2>/dev/null \
      || die 4 "ledger at $LEDGER is not a {schema_version, entries[]} document — refusing to overwrite it"
  else
    printf '%s\n' '{"schema_version":1,"entries":[]}'
  fi
}

# write_ledger <new-document-json> — caller holds the lock.
write_ledger() {
  local tmp
  tmp="$(mktemp "$LEDGER.tmp.XXXXXX")" || die 5 "cannot create a temp file next to $LEDGER"
  printf '%s\n' "$1" > "$tmp" || { rm -f "$tmp"; die 5 "cannot write $tmp"; }
  state_lock_commit "$tmp" "$LEDGER"
}

with_lock() {
  mkdir -p "$HOME/.claude" || die 5 "cannot create $HOME/.claude"
  # shellcheck source=state-lock.sh
  source "$SCRIPT_DIR/state-lock.sh" || die 5 "state-lock.sh unavailable"
  local target="${1:-$LEDGER}"
  state_lock_acquire "$target" || die 6 "lock timeout on $target"
  trap 'state_lock_release' EXIT
}

if [[ "$CMD" == list ]]; then
  [[ -n "$REPO" ]] && REPO="$(normalize_repo "$REPO")"
  DOC="$(read_ledger)" || exit $?
  jq -c --arg repo "$REPO" --argjson pending "$PENDING" '
    [.entries[] | select($repo == "" or .repo == $repo)
                | select($pending == 0 or .backfill_status == "pending")]' <<<"$DOC"
  exit 0
fi

[[ "$PR" =~ ^[0-9]+$ ]] || die 2 "--pr N is required"
if [[ -z "$REPO" ]]; then
  REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null)" || REPO=""
  [[ -n "$REPO" ]] || die 2 "--repo owner/name is required outside a GitHub checkout"
fi
REPO_RAW="$REPO"
REPO="$(normalize_repo "$REPO")"

if [[ "$CMD" == snapshot || "$CMD" == merge || "$FROM_SNAPSHOT" == 1 ]]; then
  [[ "$REPO" =~ ^[a-z0-9][a-z0-9-]*/[a-z0-9_.-]+$ && "${REPO#*/}" != . && "${REPO#*/}" != .. && "$PR" =~ ^[1-9][0-9]*$ ]] \
    || die 2 "snapshot requires an exact repository and positive PR number"
  if [[ "$CMD" == snapshot && "$DISCARD" == 0 ]]; then
    die 2 "snapshot requires --discard"
  fi
  if [[ "$CMD" == merge ]]; then
    if [[ -n "$GATE_SRC" && -n "$SHA" ]] || [[ -z "$GATE_SRC" && ! "$SHA" =~ ^[0-9a-f]{40}$ ]]; then
      die 2 "merge requires exactly one of --gate-json or --sha <reviewed_head>"
    fi
  fi
  SNAPSHOT_DIR="$HOME/.claude/unreviewed-merge-snapshots/$REPO"
  SNAPSHOT="$SNAPSHOT_DIR/pr-$PR.json"
  if [[ "$FROM_SNAPSHOT" == 1 || "$DISCARD" == 1 ]]; then
    if [[ ! -e "$SNAPSHOT" ]]; then
      if [[ "$DISCARD" == 1 ]]; then exit 0; fi
      exit 7
    fi
  else
    (umask 077; mkdir -p "$SNAPSHOT_DIR") || die 5 "cannot create $SNAPSHOT_DIR"
  fi
  with_lock "$SNAPSHOT"

  remove_snapshot() {
    state_lock_assert_held || die 6 "snapshot lock was lost; evidence retained at $SNAPSHOT"
    rm -f "$SNAPSHOT" || die 5 "cannot remove $SNAPSHOT"
  }

  verify_snapshot_identity() {
    jq -se --arg repo "$REPO" --argjson pr "$PR" '
      length == 1 and (.[0] | .pr_number == $pr and (.owner_repo | ascii_downcase) == $repo)
    ' "$1" >/dev/null 2>&1 || die 4 "gate JSON does not match $REPO PR #$PR"
  }

  if [[ "$DISCARD" == 1 ]]; then
    [[ -e "$SNAPSHOT" ]] || exit 0
    PR_STATE="$(gh pr view "$PR" --repo "$REPO_RAW" --json state --jq .state)" \
      || die 4 "cannot verify PR state; snapshot retained at $SNAPSHOT"
    case "$PR_STATE" in
      OPEN|CLOSED) remove_snapshot ;;
      *) die 4 "PR state $PR_STATE does not allow discarding $SNAPSHOT" ;;
    esac
    exit 0
  fi

  if [[ "$FROM_SNAPSHOT" == 1 ]]; then
    [[ -e "$SNAPSHOT" ]] || exit 7
    verify_snapshot_identity "$SNAPSHOT"
    # A child acquires the independent ledger lock while we hold this snapshot lock.
    "$SCRIPT_DIR/unreviewed-merge-ledger.sh" record --pr "$PR" --repo "$REPO_RAW" --gate-json "$SNAPSHOT" || {
      record_rc=$?
      echo "unreviewed-merge-ledger.sh: snapshot retained at $SNAPSHOT" >&2
      exit "$record_rc"
    }
    remove_snapshot
    exit 0
  fi

  verify_merge_target() {
    local pr_view allow_unstable="${2:-false}"
    pr_view="$(gh pr view "$PR" --repo "$REPO_RAW" --json state,headRefOid,mergeStateStatus)"       || die 4 "cannot verify the open PR"
    jq -e --arg head "$1" '.state == "OPEN" and .headRefOid == $head' <<<"$pr_view" >/dev/null       || die 4 "PR is not open at the authorizing HEAD"
    jq -e --argjson unstable "$allow_unstable" '
      .mergeStateStatus == "CLEAN" or ($unstable and .mergeStateStatus == "UNSTABLE")
    ' <<<"$pr_view" >/dev/null || die 4 "PR merge state changed; refresh the gate before merging"
  }

  # Issue #2482: a Refs body does not stop a Closes trailer in a commit message
  # from closing the issue when the squash message reuses commit text. Run this
  # under the snapshot lock, after the live HEAD check and before any snapshot
  # change, so a refusal leaves the snapshot as it was and never calls gh pr merge.
  refuse_unverified_closing_refs() {
    local head="$1" guard="" candidate rc=0 errfile outfile title body live
    for candidate in \
      "$SCRIPT_DIR/merge-closing-refs.sh" \
      "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/merge-closing-refs.sh}" \
      "${HOME:+$HOME/.claude/scripts/merge-closing-refs.sh}"; do
      if [[ -n "$candidate" && -x "$candidate" ]]; then guard="$candidate"; break; fi
    done
    if [[ -z "$guard" ]]; then
      die 10 "merge-closing-refs.sh not found — refusing to merge while commit-message closing keywords are unverified"
    fi
    errfile="$(mktemp)" || die 10 "cannot capture the closing-reference guard"
    outfile="$(mktemp)" || die 10 "cannot capture the closing-reference report"
    "$guard" --repo "$REPO_RAW" --pr "$PR" --head "$head" >"$outfile" 2>"$errfile" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      cat "$errfile" >&2
      rm -f "$errfile" "$outfile"
      die 10 "closing-reference guard refused $REPO PR #$PR at $head (exit $rc); nothing merged"
    fi
    rm -f "$errfile"
    # --match-head-commit pins the commits, not the title or body. Re-read the
    # text the guard accepted and refuse if either one changed before merge.
    title="$(jq -er 'if (.title | type) == "string" then .title else empty end' "$outfile")" \
      || die 10 "closing-reference guard did not report the title it checked; nothing merged"
    body="$(jq -er 'if (.body | type) == "string" then .body else empty end' "$outfile")" \
      || die 10 "closing-reference guard did not report the body it checked; nothing merged"
    rm -f "$outfile"
    live="$(gh pr view "$PR" --repo "$REPO_RAW" --json title,body,headRefOid)" \
      || die 10 "cannot re-read the PR title and body; nothing merged"
    # Command substitution already dropped trailing newlines from the accepted
    # text. Strip the same newlines from the live text.
    jq -e --arg head "$head" --arg title "$title" --arg body "$body" \
      'def _nl: if type == "string" then sub("\\n+\\z"; "") else "" end;
       (.headRefOid == $head)
       and (((.title // "") | _nl) == $title)
       and (((.body // "") | _nl) == $body)' \
      <<<"$live" >/dev/null \
      || die 10 "PR title or body changed after the closing-reference check; nothing merged"
    # The squash commit message is this text. A later edit cannot enter it.
    CHECKED_TITLE="$title"
    CHECKED_BODY="$body"
  }

  if [[ -n "$SHA" ]]; then
    verify_merge_target "$SHA"
    refuse_unverified_closing_refs "$SHA"
    remove_snapshot
    gh pr merge "$PR" --repo "$REPO_RAW" --squash --match-head-commit "$SHA" \
      --subject "$CHECKED_TITLE" --body "$CHECKED_BODY"
    exit $?
  fi

  SNAPSHOT_TMP="$(mktemp "$SNAPSHOT.tmp.XXXXXX")" || die 5 "cannot create a snapshot temp file"
  trap 'rm -f "$SNAPSHOT_TMP"; state_lock_release' EXIT
  if [[ "$GATE_SRC" == - ]]; then
    cat >"$SNAPSHOT_TMP" || die 5 "cannot write $SNAPSHOT_TMP"
  else
    cat "$GATE_SRC" >"$SNAPSHOT_TMP" || die 4 "cannot copy $GATE_SRC"
  fi
  if ! jq -se 'length == 1 and (.[0] |
    type == "object" and .met == true and .no_review_override.applied == true
    and (.head_sha | type == "string" and test("^[0-9a-f]{40}$"))
    and (.missing | type == "array" and length == 0)
    and has("required_contexts")
    and (.merge_state == "CLEAN" or (.merge_state == "UNSTABLE"
        and (.no_review_override.excluded_reviewer_checks | type == "array" and length > 0))))' \
    "$SNAPSHOT_TMP" >/dev/null 2>&1; then
    # A complete, normal (reviewed) met gate is not override evidence: refuse it
    # with a distinct exit so a caller routes it to `merge --sha` (issue #2432).
    # Anything less certain keeps the generic fail-closed exit 4.
    if jq -se 'length == 1 and (.[0] |
      type == "object" and .met == true
      and (.missing | type == "array" and length == 0)
      and (.head_sha | type == "string" and test("^[0-9a-f]{40}$"))
      and has("no_review_override")
      and (.no_review_override == null
           or (.no_review_override | type == "object" and .applied == false))
      and (.path | type == "string") and .path != "no-review-override")' "$SNAPSHOT_TMP" >/dev/null 2>&1; then
      verify_snapshot_identity "$SNAPSHOT_TMP"
      NORMAL_HEAD="$(jq -er '.head_sha' "$SNAPSHOT_TMP")" || die 4 "cannot read gate HEAD"
      die 9 "gate JSON for $REPO PR #$PR is a normal (non-override) met gate; nothing merged. --gate-json accepts only no-review override evidence. Use the reviewed path: unreviewed-merge-ledger.sh merge --pr $PR --repo $REPO --sha $NORMAL_HEAD"
    fi
    die 4 "snapshot requires the full authorizing override gate JSON"
  fi
  verify_snapshot_identity "$SNAPSHOT_TMP"
  SNAPSHOT_HEAD="$(jq -er .head_sha "$SNAPSHOT_TMP")" || die 4 "cannot read snapshot HEAD"
  ALLOW_UNSTABLE="$(jq -r '.merge_state == "UNSTABLE"' "$SNAPSHOT_TMP")" || die 4 "cannot read snapshot merge state"
  verify_merge_target "$SNAPSHOT_HEAD" "$ALLOW_UNSTABLE"
  refuse_unverified_closing_refs "$SNAPSHOT_HEAD"
  state_lock_commit "$SNAPSHOT_TMP" "$SNAPSHOT" || die 5 "cannot publish $SNAPSHOT"
  if ! gh pr merge "$PR" --repo "$REPO_RAW" --squash --match-head-commit "$SNAPSHOT_HEAD" \
      --subject "$CHECKED_TITLE" --body "$CHECKED_BODY"; then
    echo "unreviewed-merge-ledger.sh: verify merge state; snapshot retained at $SNAPSHOT" >&2
    exit 1
  fi
  exit 0
fi

if [[ "$CMD" == backfill ]]; then
  [[ -n "$SHA" && -n "$STATUS" ]] || die 2 "backfill needs --sha and --status"
  # A typo'd status would drop the row out of `list --pending` for good.
  case "$STATUS" in
    pending|reviewed-clean|issues-filed|skipped) ;;
    *) die 2 "--status must be pending, reviewed-clean, issues-filed, or skipped (got '$STATUS')" ;;
  esac
  DETAIL='null'
  if [[ -n "$DETAIL_SRC" ]]; then
    if [[ "$DETAIL_SRC" == "-" ]]; then DETAIL="$(cat)"; else DETAIL="$(cat "$DETAIL_SRC" 2>/dev/null)" || die 4 "cannot read $DETAIL_SRC"; fi
    # Exactly one value, and it an object: `{} {}` passes a per-value check.
    printf '%s' "$DETAIL" | jq -se 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 \
      || die 4 "--detail-json is not a single JSON object"
    DETAIL="$(printf '%s' "$DETAIL" | jq -c .)"
  fi
  with_lock
  DOC="$(read_ledger)" || exit $?
  [[ "$(jq -r --arg r "$REPO" --argjson p "$PR" --arg s "$SHA" \
      '[.entries[] | select(.repo == $r and .pr == $p and .head_sha == $s)] | length' <<<"$DOC")" -gt 0 ]] \
    || die 4 "no ledger entry for $REPO PR #$PR at $SHA"
  NEW="$(jq -c --arg r "$REPO" --argjson p "$PR" --arg s "$SHA" --arg st "$STATUS" \
      --argjson detail "$DETAIL" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    .entries |= map(if .repo == $r and .pr == $p and .head_sha == $s
                    then .backfill_status = $st | .backfill_updated_at = $now
                         | (if $detail == null then . else .backfill = $detail end)
                    else . end)' <<<"$DOC")" || die 5 "could not build the updated ledger"
  write_ledger "$NEW" || exit $?
  echo "updated"
  exit 0
fi

# ---- record ----------------------------------------------------------------
[[ -n "$GATE_SRC" ]] || die 2 "--gate-json <file|-> is required"
if [[ "$GATE_SRC" == "-" ]]; then GATE="$(cat)"; else GATE="$(cat "$GATE_SRC" 2>/dev/null)" || die 4 "cannot read $GATE_SRC"; fi
printf '%s' "$GATE" | jq -se 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 || die 4 "gate JSON is not an object"
printf '%s' "$GATE" | jq -e '.met == true and .no_review_override.applied == true' >/dev/null 2>&1 \
  || die 4 "refused: the gate JSON does not show a met no-review override (normal-path merges are never logged here)"
GATE_SHA="$(printf '%s' "$GATE" | jq -r '.head_sha // ""')"
[[ -n "$GATE_SHA" ]] || die 4 "gate JSON has no head_sha"

PRV=""
for (( try = 1; try <= CONFIRM_TRIES; try++ )); do
  PRV="$(gh pr view "$PR" --repo "$REPO_RAW" --json state,headRefOid,mergeCommit,mergedAt,title,url 2>/dev/null)" || PRV=""
  if [[ -n "$PRV" && "$(printf '%s' "$PRV" | jq -r '.state // ""')" == MERGED ]]; then break; fi
  (( try < CONFIRM_TRIES )) && sleep "$CONFIRM_SLEEP"
done
[[ -n "$PRV" && "$(printf '%s' "$PRV" | jq -r '.state // ""')" == MERGED ]] \
  || die 4 "refused: GitHub does not report $REPO PR #$PR as MERGED — nothing recorded"
[[ "$(printf '%s' "$PRV" | jq -r '.headRefOid // ""')" == "$GATE_SHA" ]] \
  || die 4 "refused: merged head $(printf '%s' "$PRV" | jq -r '.headRefOid // "?"') is not the gate's head_sha $GATE_SHA"

LABEL_APPLIED=true
gh label create "$LABEL" --repo "$REPO_RAW" --color "d93f0b" \
  --description "Merged by the no-review override (issue #1899) — awaiting backfill review" >/dev/null 2>&1 || true
if ! gh pr edit "$PR" --repo "$REPO_RAW" --add-label "$LABEL" >/dev/null 2>&1; then
  LABEL_APPLIED=false
  echo "unreviewed-merge-ledger.sh: WARNING — could not apply the $LABEL label to $REPO PR #$PR; recording the row with label_applied:false" >&2
fi

ROW="$(jq -cn --argjson g "$GATE" --argjson v "$PRV" --arg repo "$REPO" --argjson pr "$PR" \
    --argjson label "$LABEL_APPLIED" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
  ($g.no_review_override) as $o
  | {repo: $repo, pr: $pr, title: ($v.title // ""), url: ($v.url // ""),
     head_sha: $g.head_sha, merge_commit_sha: ($v.mergeCommit.oid // null),
     merged_at: ($v.mergedAt // null), recorded_at: $now,
     window_seconds: $o.window_seconds, head_anchor_ts: $o.head_anchor_ts,
     anchor_source: $o.anchor_source, elapsed_seconds: $o.elapsed_seconds,
     missing_reviewers: ($o.missing_reviewers // []), waived_reasons: ($o.waived_reasons // []),
     excluded_reviewer_checks: ($o.excluded_reviewer_checks // []),
     skip_reason: ($o.skip_reason // null),
     label_applied: $label, backfill_status: "pending"}')" || die 4 "could not build the ledger row"

with_lock
DOC="$(read_ledger)" || exit $?
if [[ "$(jq -r --arg r "$REPO" --argjson p "$PR" --arg s "$GATE_SHA" \
    '[.entries[] | select(.repo == $r and .pr == $p and .head_sha == $s)] | length' <<<"$DOC")" -gt 0 ]]; then
  echo "already-recorded"
  exit 0
fi
NEW="$(jq -c --argjson row "$ROW" '.schema_version = 1 | .entries += [$row]' <<<"$DOC")" || die 5 "could not append the row"
write_ledger "$NEW" || exit $?
echo "recorded"
