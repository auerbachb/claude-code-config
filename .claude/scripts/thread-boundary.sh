#!/usr/bin/env bash
# thread-boundary.sh — One-time close hint and fresh-thread advisory (issue #2605).
# catalog: utilities — Record a verified merge and print the one-time idle close hint or fresh-thread advisory
#
# PURPOSE
#   After a verified merge, a single-issue thread should hear once that it is
#   safe to close when nothing else is in flight. Starting an unrelated issue
#   in that same thread should hear once that a fresh thread would be cheaper,
#   then the work continues. Orchestration threads (/pm, /subagent) hear
#   neither. Nothing here blocks, and a line that already printed does not
#   print again.
#
#   No percentage threshold is involved. Compaction policy stays at task
#   boundaries; this script only marks the boundary after a merge.
#
# USAGE
#   thread-boundary.sh note-merge --session ID --issue N [--pr N]
#   thread-boundary.sh note-orchestration --session ID
#   thread-boundary.sh close-hint --session ID --in-flight N
#   thread-boundary.sh advise --session ID (--issue N | --new-work)
#   thread-boundary.sh --help | -h
#
#   --session ID     Thread id. Defaults to $CLAUDE_SESSION_ID. A missing id
#                    prints nothing and exits 0 (the caller must not stall).
#                    A malformed explicit id exits 2.
#   --issue N        Positive issue number.
#   --pr N           Positive PR number. Optional on note-merge.
#   --in-flight N    Count of other work still open. 0 is idle. Anything else
#                    suppresses the close hint and does not consume it.
#   --new-work       The next task is a new issue that has no number yet.
#
# EXIT CODES
#   0  recognized command, including a deliberate no-op
#   2  usage error
#
# OUTPUT
#   note-merge and note-orchestration print nothing.
#   close-hint prints one line, or nothing:
#     Safe to close this thread — nothing else is in flight.
#   advise prints one line, or nothing:
#     A fresh thread would be cheaper — issue #N already merged. Continuing here.
#
# STATE
#   One JSON file per session under $THREAD_BOUNDARY_DIR, or
#   ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/thread-boundary/ when that is unset.
#   Mode 0700 on the directory, 0600 on the file. jq is required to read or
#   write it; without jq the commands no-op and exit 0.
#
# Bash 3.2 compatible (macOS).

set -euo pipefail

# Best-effort usage telemetry — must never change this script's exit contract
# (issue #1430); stderr muted BEFORE the append per issue #1406's ordering.
if [[ -n "${HOME:-}" ]]; then
  printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(basename "$0")" "${*//$'\n'/ }" 2>/dev/null >> "$HOME/.claude/script-usage.log" || true
fi

CLOSE_LINE='Safe to close this thread — nothing else is in flight.'

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
}

die_usage() {
  printf 'thread-boundary.sh: %s\n' "$1" >&2
  printf 'Run with --help for usage.\n' >&2
  exit 2
}

state_root() {
  if [[ -n "${THREAD_BOUNDARY_DIR:-}" ]]; then
    printf '%s\n' "$THREAD_BOUNDARY_DIR"
    return 0
  fi
  if [[ -n "${CLAUDE_CONFIG_DIR:-}" ]]; then
    printf '%s/thread-boundary\n' "$CLAUDE_CONFIG_DIR"
    return 0
  fi
  if [[ -n "${HOME:-}" ]]; then
    printf '%s/.claude/thread-boundary\n' "$HOME"
    return 0
  fi
  return 1
}

valid_session() {
  local sid="$1"
  [[ "$sid" =~ ^[A-Za-z0-9._:-]+$ ]] || return 1
  [[ ${#sid} -ge 1 && ${#sid} -le 200 ]] || return 1
  return 0
}

valid_num() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

require_jq() {
  command -v jq >/dev/null 2>&1
}

# Read-modify-write under a mkdir lock. Prints the file path on stdout.
# Returns 1 when the directory or the lock cannot be taken.
acquire() {
  local root="$1" sid="$2" lock i
  mkdir -p "$root" 2>/dev/null || return 1
  chmod 700 "$root" 2>/dev/null || true
  lock="$root/.lock-$sid"
  i=0
  while ! mkdir "$lock" 2>/dev/null; do
    owner=$(cat "$lock/pid" 2>/dev/null || true)
    if [[ "$owner" =~ ^[0-9]+$ ]] && ! kill -0 "$owner" 2>/dev/null; then
      rm -rf "$lock" 2>/dev/null || true
      continue
    fi
    i=$((i + 1))
    [[ "$i" -gt 40 ]] && return 1
    sleep 0.05
  done
  printf '%s\n' "$$" >"$lock/pid" 2>/dev/null || true
  printf '%s\n' "$root/$sid.json"
}

release_lock() {
  local root="$1" sid="$2"
  rm -rf "$root/.lock-$sid" 2>/dev/null || true
}

read_state() {
  local path="$1"
  if [[ -f "$path" ]]; then
    jq -c '.' "$path" 2>/dev/null && return 0
  fi
  printf '%s\n' '{"orchestration":false,"last_merged_issue":null,"last_merged_pr":null,"close_hint_emitted":false,"advisory_emitted":false}'
}

write_state() {
  local path="$1" json="$2" tmp
  tmp="$path.tmp.$$"
  printf '%s\n' "$json" >"$tmp" || return 1
  chmod 600 "$tmp" 2>/dev/null || true
  mv "$tmp" "$path"
}

SESSION=""
ISSUE=""
PR=""
IN_FLIGHT=""
NEW_WORK=0
COMMAND=""

if [[ $# -eq 0 ]]; then
  die_usage "a command is required"
fi

case "$1" in
  -h|--help) usage; exit 0 ;;
  note-merge|note-orchestration|close-hint|advise) COMMAND="$1"; shift ;;
  *) die_usage "unknown command: $1" ;;
esac

while [[ $# -gt 0 ]]; do
  case "$1" in
    --session)
      [[ $# -ge 2 ]] || die_usage "--session requires a value"
      SESSION="$2"
      shift 2
      ;;
    --issue)
      [[ $# -ge 2 ]] || die_usage "--issue requires a value"
      ISSUE="$2"
      shift 2
      ;;
    --pr)
      [[ $# -ge 2 ]] || die_usage "--pr requires a value"
      PR="$2"
      shift 2
      ;;
    --in-flight)
      [[ $# -ge 2 ]] || die_usage "--in-flight requires a value"
      IN_FLIGHT="$2"
      shift 2
      ;;
    --new-work)
      NEW_WORK=1
      shift
      ;;
    *) die_usage "unknown argument: $1" ;;
  esac
done

if [[ -z "$SESSION" ]]; then
  SESSION="${CLAUDE_SESSION_ID:-}"
fi
if [[ -z "$SESSION" ]]; then
  exit 0
fi
valid_session "$SESSION" || die_usage "malformed session id"

case "$COMMAND" in
  note-merge)
    [[ -n "$ISSUE" ]] || die_usage "note-merge requires --issue"
    valid_num "$ISSUE" || die_usage "--issue must be a positive integer"
    if [[ -n "$PR" ]]; then
      valid_num "$PR" || die_usage "--pr must be a positive integer"
    fi
    [[ "$NEW_WORK" -eq 0 && -z "$IN_FLIGHT" ]] || die_usage "note-merge does not take --new-work or --in-flight"
    ;;
  note-orchestration)
    [[ -z "$ISSUE" && -z "$PR" && -z "$IN_FLIGHT" && "$NEW_WORK" -eq 0 ]] || die_usage "note-orchestration takes only --session"
    ;;
  close-hint)
    [[ -n "$IN_FLIGHT" ]] || die_usage "close-hint requires --in-flight"
    [[ "$IN_FLIGHT" =~ ^[0-9]+$ ]] || die_usage "--in-flight must be a non-negative integer"
    [[ -z "$ISSUE" && -z "$PR" && "$NEW_WORK" -eq 0 ]] || die_usage "close-hint takes only --session and --in-flight"
    ;;
  advise)
    if [[ "$NEW_WORK" -eq 1 && -n "$ISSUE" ]]; then
      die_usage "advise takes --issue or --new-work, not both"
    fi
    if [[ "$NEW_WORK" -eq 0 && -z "$ISSUE" ]]; then
      die_usage "advise requires --issue or --new-work"
    fi
    if [[ -n "$ISSUE" ]]; then
      valid_num "$ISSUE" || die_usage "--issue must be a positive integer"
    fi
    [[ -z "$PR" && -z "$IN_FLIGHT" ]] || die_usage "advise does not take --pr or --in-flight"
    ;;
esac

require_jq || exit 0

ROOT="$(state_root)" || exit 0
PATH_OUT="$(acquire "$ROOT" "$SESSION")" || exit 0
trap 'release_lock "$ROOT" "$SESSION"' EXIT

CURRENT="$(read_state "$PATH_OUT")"

case "$COMMAND" in
  note-merge)
    UPDATED="$(jq -c --argjson issue "$ISSUE" --arg pr "$PR" '
      .last_merged_issue = $issue
      | .last_merged_pr = (if $pr == "" then .last_merged_pr else ($pr | tonumber) end)
    ' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$UPDATED"
    ;;
  note-orchestration)
    UPDATED="$(jq -c '.orchestration = true' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$UPDATED"
    ;;
  close-hint)
    DECISION="$(jq -c --argjson inflight "$IN_FLIGHT" --arg line "$CLOSE_LINE" '
      if (.orchestration == true) or (.close_hint_emitted == true) or (.last_merged_issue == null) or ($inflight != 0)
      then {emit: false, state: .}
      else {emit: true, state: (.close_hint_emitted = true), line: $line}
      end
    ' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$(jq -c '.state' <<<"$DECISION")"
    if [[ "$(jq -r '.emit' <<<"$DECISION")" == "true" ]]; then
      printf '%s\n' "$(jq -r '.line' <<<"$DECISION")"
    fi
    ;;
  advise)
    DECISION="$(jq -c --argjson new_work "$NEW_WORK" --arg issue "$ISSUE" '
      def same: ($issue != "" and (.last_merged_issue | tostring) == $issue);
      if (.orchestration == true) or (.advisory_emitted == true) or (.last_merged_issue == null) or same
      then {emit: false, state: .}
      else {emit: true, state: (.advisory_emitted = true), issue: .last_merged_issue}
      end
    ' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$(jq -c '.state' <<<"$DECISION")"
    if [[ "$(jq -r '.emit' <<<"$DECISION")" == "true" ]]; then
      printf 'A fresh thread would be cheaper — issue #%s already merged. Continuing here.\n' \
        "$(jq -r '.issue' <<<"$DECISION")"
    fi
    ;;
esac

exit 0
