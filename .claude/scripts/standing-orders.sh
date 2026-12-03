#!/usr/bin/env bash
# standing-orders.sh — shared record of decisions that stick (issue #2427).
# catalog: scheduling-monitoring — Record a project's standing orders, match a question an order already answers, and list orders due for one reassessment menu
#
# A standing order is a decision the operator already made. Every session of
# the project reads the same file (~/.claude/standing-orders.json, overridable
# with CLAUDE_STANDING_ORDERS_FILE). The guard hook refuses a question whose
# text contains an active order's match phrase. Orders come back for
# reassessment 30 days later, together, as one click list. A due order still
# answers the question until it is kept or retired.
#
#   standing-orders.sh add --decision TEXT [--match PHRASE] [--days N]
#   standing-orders.sh list [--all]
#   standing-orders.sh due [--click]
#   standing-orders.sh match --question TEXT
#   standing-orders.sh keep ID [--days N]
#   standing-orders.sh retire ID
#
# --repo owner/name overrides detection. Otherwise CLAUDE_SESSION_REPO, else
# the origin remote of --cwd (default $PWD). A match phrase shorter than 12
# characters after normalization is stored but never matches. Normalization
# is lowercase, with every non-letter/digit run collapsed to one space.
#
# Exit 0: ok, or match found a hit. Exit 1: match found nothing. Exit 2:
# usage. Exit 3: repo unknown. Exit 4: lock, read, or write failure.
# Exit 5: id missing or not active.
#
# Bash 3.2 compatible (macOS /bin/bash).

set -uo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || exit 4
FILE="${CLAUDE_STANDING_ORDERS_FILE:-${HOME:-}/.claude/standing-orders.json}"

REASSESS_QUESTION="These standing orders are due. Tick each one that should stay."

usage() {
  cat <<'EOF'
usage: standing-orders.sh add --decision TEXT [--match PHRASE] [--days N] [--repo owner/name] [--cwd PATH]
       standing-orders.sh list [--all] [--repo owner/name] [--cwd PATH]
       standing-orders.sh due [--click] [--repo owner/name] [--cwd PATH]
       standing-orders.sh match --question TEXT [--repo owner/name] [--cwd PATH]
       standing-orders.sh keep ID [--days N] [--repo owner/name] [--cwd PATH]
       standing-orders.sh retire ID [--repo owner/name] [--cwd PATH]

Records decisions that stick for one project. The question-tool hook refuses
a question an active order already answers. Due orders are one click list
(due --click). Default reassessment is 30 days.
EOF
}

die() {
  local code="$1"
  shift
  printf 'standing-orders.sh: %s\n' "$*" >&2
  if declare -F state_lock_release >/dev/null 2>&1; then
    state_lock_release || true
  fi
  exit "$code"
}

need_jq() {
  command -v jq >/dev/null 2>&1 || die 4 "jq is required"
}

now_epoch() {
  date -u +%s 2>/dev/null || die 4 "could not read the clock"
}

resolve_repo() {
  local remote slug
  if [ -n "$REPO" ]; then
    printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]'
    return
  fi
  if [ -n "${CLAUDE_SESSION_REPO:-}" ]; then
    printf '%s' "$CLAUDE_SESSION_REPO" | tr '[:upper:]' '[:lower:]'
    return
  fi
  remote="$(git -C "$CWD" remote get-url origin 2>/dev/null)" || remote=""
  slug="$(printf '%s' "$remote" | sed -e 's|\.git$||' -e 's|.*github\.com[:/]\([^/]*/[^/]*\)$|\1|' | tr '[:upper:]' '[:lower:]')"
  printf '%s' "$slug"
}

require_repo() {
  REPO="$(resolve_repo)"
  [[ "$REPO" =~ ^[a-z0-9._-]+/[a-z0-9._-]+$ ]] || die 3 "could not resolve owner/name (pass --repo)"
}

read_doc() {
  if [ ! -f "$FILE" ]; then
    printf '%s' '{"repos":{}}'
    return 0
  fi
  cat "$FILE" || die 4 "could not read $FILE"
}

begin_write() {
  local dir
  # shellcheck source=state-lock.sh
  source "$SCRIPT_DIR/state-lock.sh"
  dir="$(dirname "$FILE")"
  mkdir -p "$dir" || die 4 "could not create $dir"
  state_lock_acquire "$FILE" 15 || die 4 "could not lock $FILE"
  DOC="$(read_doc)"
  printf '%s' "$DOC" | jq -e 'type == "object"' >/dev/null 2>&1 || die 4 "orders file is not a JSON object"
}

commit_write() {
  local new="$1" dir tmp
  dir="$(dirname "$FILE")"
  tmp="$(mktemp "$dir/standing-orders.XXXXXX")" || die 4 "mktemp failed"
  printf '%s\n' "$new" > "$tmp" || { rm -f "$tmp"; die 4 "temp write failed"; }
  state_lock_commit "$tmp" "$FILE" || die 4 "could not publish orders"
  state_lock_release || true
}

one_line() {
  printf '%s' "$1" | tr '\n\t' '  '
}

require_days() {
  if [ -z "$DAYS" ]; then
    DAYS=30
  fi
  [[ "$DAYS" =~ ^[0-9]+$ ]] || die 2 "--days must be a positive integer"
  # jq --argjson needs a canonical decimal integer, including for inputs like 008.
  DAYS="$(printf '%s' "$DAYS" | sed 's/^0*//')"
  [ -n "$DAYS" ] && [ "${#DAYS}" -le 4 ] && [ "$DAYS" -le 3650 ] || die 2 "--days must be from 1 to 3650"
}

CMD=""
REPO=""
CWD="${PWD}"
DAYS=""
DECISION=""
MATCH=""
QUESTION=""
ORDER_ID=""
CLICK=0
ALL=0

while [ $# -gt 0 ]; do
  case "$1" in
    add|list|due|match|keep|retire)
      [ -z "$CMD" ] || die 2 "only one command"
      CMD="$1"
      shift
      ;;
    --repo)
      [ $# -ge 2 ] || die 2 "--repo needs a value"
      REPO="$2"
      shift 2
      ;;
    --cwd)
      [ $# -ge 2 ] || die 2 "--cwd needs a value"
      CWD="$2"
      shift 2
      ;;
    --days)
      [ $# -ge 2 ] || die 2 "--days needs a value"
      DAYS="$2"
      shift 2
      ;;
    --decision)
      [ $# -ge 2 ] || die 2 "--decision needs a value"
      DECISION="$2"
      shift 2
      ;;
    --match)
      [ $# -ge 2 ] || die 2 "--match needs a value"
      MATCH="$2"
      shift 2
      ;;
    --question)
      [ $# -ge 2 ] || die 2 "--question needs a value"
      QUESTION="$2"
      shift 2
      ;;
    --click) CLICK=1; shift ;;
    --all) ALL=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      if [ -z "$ORDER_ID" ] && [[ "$1" =~ ^SO-[1-9][0-9]*$ ]]; then
        ORDER_ID="$1"
        shift
      else
        die 2 "unknown argument: $1"
      fi
      ;;
  esac
done

[ -n "$CMD" ] || { usage >&2; die 2 "a command is required"; }
[ -n "${HOME:-}" ] || [ -n "${CLAUDE_STANDING_ORDERS_FILE:-}" ] || die 4 "HOME is unset"
require_repo
need_jq

NORM='def norm: ascii_downcase | gsub("[^a-z0-9]+"; " ") | gsub("^ +| +$"; "");
      def phrase: if ((.match // "") | length) > 0 then .match else .decision end;
      def ts: (.reassess_at | try fromdateiso8601 catch null);'

case "$CMD" in
  add)
    [ -n "$DECISION" ] || die 2 "add requires --decision"
    DECISION="$(one_line "$DECISION")"
    MATCH="$(one_line "$MATCH")"
    [ -n "$DECISION" ] || die 2 "decision is empty"
    [ "${#DECISION}" -le 500 ] || die 2 "decision is longer than 500 characters"
    [ "${#MATCH}" -le 500 ] || die 2 "match phrase is longer than 500 characters"
    require_days
    NOW="$(now_epoch)"
    begin_write
    NEW="$(printf '%s' "$DOC" | jq -c \
      --arg repo "$REPO" \
      --arg decision "$DECISION" \
      --arg match "$MATCH" \
      --argjson now "$NOW" \
      --argjson days "$DAYS" \
      '([ .repos[$repo].orders[]?.id | capture("^SO-(?<n>[0-9]+)$")? | .n | tonumber ] | max // 0) as $max
       | .repos[$repo].orders //= []
       | .repos[$repo].orders += [{
           id: ("SO-" + (($max + 1) | tostring)),
           decision: $decision,
           match: $match,
           decided_at: ($now | todateiso8601),
           reassess_at: (($now + ($days * 86400)) | todateiso8601),
           status: "active"
         }]' )" || die 4 "could not record the order"
    ORDER_ID="$(printf '%s' "$NEW" | jq -r --arg repo "$REPO" '.repos[$repo].orders[-1].id')" || die 4 "could not read the new id"
    commit_write "$NEW"
    printf '%s\n' "$ORDER_ID"
    phrase="$MATCH"
    [ -n "$phrase" ] || phrase="$DECISION"
    plen="$(printf '%s' "$phrase" | jq -Rr 'ascii_downcase | gsub("[^a-z0-9]+"; " ") | gsub("^ +| +$"; "") | length')" || plen=0
    if [ "$plen" -lt 12 ]; then
      printf 'standing-orders.sh: %s stored; the phrase is under 12 characters, so the hook will not match it\n' "$ORDER_ID" >&2
    fi
    ;;
  list|due|match)
    DOC="$(read_doc)"
    printf '%s' "$DOC" | jq -e 'type == "object"' >/dev/null 2>&1 || die 4 "orders file is not a JSON object"
    NOW="$(now_epoch)"
    ;;
esac

case "$CMD" in
  list)
    active_only=1
    [ "$ALL" -eq 1 ] && active_only=0
    rows="$(printf '%s' "$DOC" | jq -r \
      --arg repo "$REPO" \
      --argjson now "$NOW" \
      --argjson active_only "$active_only" \
      "$NORM"'
      .repos[$repo].orders[]?
      | if $active_only == 1 then select(.status == "active") else . end
      | (if .status == "active" and (ts != null) and (ts <= $now) then "due" else .status end) as $st
      | [.id, (.reassess_at // ""), $st, .decision] | @tsv')" || die 4 "could not list orders"
    if [ -n "$rows" ]; then
      printf '%s\n' "$rows"
    fi
    ;;
  due)
    rows="$(printf '%s' "$DOC" | jq -r \
      --arg repo "$REPO" \
      --argjson now "$NOW" \
      "$NORM"'
      .repos[$repo].orders[]?
      | select(.status == "active")
      | select((ts != null) and (ts <= $now))
      | [.id, (.reassess_at // ""), .decision] | @tsv')" || die 4 "could not list due orders"
    if [ "$CLICK" -eq 1 ]; then
      [ -n "$rows" ] || exit 0
      printf '%s\n' 'STANDING ORDERS DUE (human-queue.md): ask exactly one AskUserQuestion, multiSelect true.'
      printf 'Question: "%s"\n' "$REASSESS_QUESTION"
      printf '%s\n' 'Options: one per order below, label "Keep <id>: <decision>". Put no decision text in the question itself.'
      printf '%s\n' 'Ticked: standing-orders.sh keep <id>. Unticked: standing-orders.sh retire <id>.'
      printf '%s\n' 'Do not ask these as separate questions.'
      printf '%s\n' "$rows"
    elif [ -n "$rows" ]; then
      printf '%s\n' "$rows"
    fi
    ;;
  match)
    [ -n "$QUESTION" ] || die 2 "match requires --question"
    [ "$QUESTION" != "$REASSESS_QUESTION" ] || exit 1
    hits="$(printf '%s' "$DOC" | jq -r \
      --arg repo "$REPO" \
      --arg q "$QUESTION" \
      "$NORM"'
      .repos[$repo].orders[]?
      | select(.status == "active")
      | (phrase | norm) as $p
      | select(($p | length) >= 12)
      | select(($q | norm) | contains($p))
      | [.id, .decision] | @tsv')" || die 4 "could not match orders"
    if [ -z "$hits" ]; then
      exit 1
    fi
    printf '%s\n' "$hits"
    ;;
  keep|retire)
    [ -n "$ORDER_ID" ] || die 2 "$CMD requires an id such as SO-1"
    require_days
    NOW="$(now_epoch)"
    begin_write
    status="$(printf '%s' "$DOC" | jq -r --arg repo "$REPO" --arg id "$ORDER_ID" \
      '.repos[$repo].orders[]? | select(.id == $id) | .status')" || die 4 "could not read the order"
    [ "$status" = "active" ] || die 5 "no active order $ORDER_ID"
    if [ "$CMD" = "keep" ]; then
      NEW="$(printf '%s' "$DOC" | jq -c \
        --arg repo "$REPO" --arg id "$ORDER_ID" --argjson now "$NOW" --argjson days "$DAYS" \
        '.repos[$repo].orders |= map(if .id == $id then .reassess_at = (($now + ($days * 86400)) | todateiso8601) else . end)')" \
        || die 4 "could not keep the order"
    else
      NEW="$(printf '%s' "$DOC" | jq -c \
        --arg repo "$REPO" --arg id "$ORDER_ID" \
        '.repos[$repo].orders |= map(if .id == $id then .status = "retired" else . end)')" \
        || die 4 "could not retire the order"
    fi
    commit_write "$NEW"
    printf '%s\n' "$ORDER_ID"
    ;;
esac
