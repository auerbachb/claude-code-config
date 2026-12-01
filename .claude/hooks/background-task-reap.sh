#!/usr/bin/env bash
# Close background-task registrations only when the runtime or the process
# confirms the task is gone (issue #2498).
#
#   Stop / SubagentStop — when `background_tasks` is a JSON array, that array
#     is the runtime's in-flight list. Live registry entries for this session
#     whose ids are absent become terminal. A missing field, null, or a
#     non-empty list with no string ids changes nothing: an unreadable list
#     is not an empty one. SubagentStop leaves the payload agent_id to
#     background-task-complete.sh.
#   UserPromptSubmit — a `<task-notification>` that names a task id and a
#     terminal status closes that one id. Any other prompt changes nothing.
#   SessionStart — reap entries whose recorded task pid is confirmed gone, or
#     whose output file ends in the runtime exit marker. No such proof, and
#     no age, leaves the entry running. This is the crash, usage-limit, and
#     killed-session path: those events do not carry an in-flight list
#     (StopFailure replaces Stop; SessionEnd has only a reason).
#
# StopFailure is intentionally not a closer. The turn died, and the tasks
# may still be running. The next Stop list, a task notification, or a later
# proven reap closes them once one of those proofs exists.

set -uo pipefail
INPUT="$(cat 2>/dev/null || true)"
field() { printf '%s' "$INPUT" | jq -r "$1 // empty" 2>/dev/null; }

EVENT="$(field '.hook_event_name')"
SESSION_ID="$(field '.session_id')"
CWD="$(field '.cwd')"
AGENT_ID="$(field '.agent_id')"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGISTRY_SH="${SCRIPT_DIR%/hooks}/scripts/background-task-registry.sh"
SESSION_STATE_SH="${SCRIPT_DIR%/hooks}/scripts/session-state.sh"
FAILURE_DIR="${CLAUDE_BACKGROUND_TASK_FAILURE_DIR:-${CLAUDE_BGWORK_MARKER_DIR:-/tmp}}"
SAFE_SESSION="${SESSION_ID//[^[:alnum:]_.-]/_}"
FAILURE_MARKER="$FAILURE_DIR/claude-background-registry-failed-${SAFE_SESSION:-default}"
FAILURE_FALLBACK="${HOME:-/tmp}/.claude/claude-background-registry-failed-${SAFE_SESSION:-default}"

resolve_payload_repo() {
  local key="" payload_examined=0
  if [[ -n "$CWD" && -d "$CWD" && -x "$SESSION_STATE_SH" ]]; then
    payload_examined=1
    if key="$(cd "$CWD" && unset CLAUDE_SESSION_REPO && \
      "$SESSION_STATE_SH" --repo-key 2>/dev/null)"; then
      :
    else
      key=_unknown
    fi
  fi
  if [[ -z "$key" && "$payload_examined" == 0 ]]; then
    key="${CLAUDE_SESSION_REPO:-_unknown}"
  fi
  [[ -n "$key" ]] || key=_unknown
  if [[ "$key" != _unknown && ! "$key" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    key=_unknown
  fi
  printf '%s' "$key" | tr '[:upper:]' '[:lower:]'
}

record_failure() {
  local operation="$1" task_id="$2" rc="$3" line
  line="$(date -u +%FT%TZ)\t${operation}\t${task_id}\t${rc}"
  if mkdir -p "$FAILURE_DIR" 2>/dev/null && printf '%b\n' "$line" >> "$FAILURE_MARKER" 2>/dev/null; then
    return 0
  fi
  if mkdir -p "$(dirname "$FAILURE_FALLBACK")" 2>/dev/null && printf '%b\n' "$line" >> "$FAILURE_FALLBACK" 2>/dev/null; then
    return 0
  fi
  echo "background-task-reap.sh: CRITICAL: could not record failed reap ($operation $task_id rc=$rc)" >&2
  return 1
}

run_registry() {
  local rc=0
  if [[ ! -x "$REGISTRY_SH" ]]; then
    record_failure missing_helper "${1:-reap}" 127 || exit 1
    return 0
  fi
  if [[ -n "$CWD" && -d "$CWD" ]]; then
    (cd "$CWD" && CLAUDE_STATE_LOCK_TIMEOUT=3 CLAUDE_STATE_RMW_MAX_RETRY=0 \
      "$REGISTRY_SH" "$@") >/dev/null 2>&1 || rc=$?
  else
    CLAUDE_STATE_LOCK_TIMEOUT=3 CLAUDE_STATE_RMW_MAX_RETRY=0 \
      "$REGISTRY_SH" "$@" >/dev/null 2>&1 || rc=$?
  fi
  # A notification for an id this session never registered is not a failure.
  if (( rc != 0 && rc != 3 )); then
    record_failure "$EVENT" "${SESSION_ID:-reap}" "$rc" || exit 1
  fi
  return 0
}

notification_status() {
  case "$1" in
    completed|complete|done) printf 'done' ;;
    failed|error) printf 'failed' ;;
    killed|stopped|expired|cancelled|canceled) printf 'stopped' ;;
    *) return 1 ;;
  esac
}

reap_stop_list() {
  [[ -n "$SESSION_ID" ]] || return 0
  local kind ids_file rc=0
  kind="$(printf '%s' "$INPUT" | jq -r '.background_tasks | type' 2>/dev/null)" || return 0
  [[ "$kind" == array ]] || return 0
  # A non-empty list that yields no string ids is unreadable, not empty.
  if ! printf '%s' "$INPUT" | jq -e '
      (.background_tasks | length) == 0
      or (([.background_tasks[] | .id | select(type == "string" and length > 0)] | length) > 0)
    ' >/dev/null 2>&1; then
    return 0
  fi
  ids_file="$(mktemp)" || {
    record_failure reap-list "$SESSION_ID" 5 || exit 1
    return 0
  }
  if ! printf '%s' "$INPUT" | jq -c --arg extra "$AGENT_ID" --arg event "$EVENT" '
      [.background_tasks[] | .id | select(type == "string" and length > 0)]
      + (if $event == "SubagentStop" and ($extra | length) > 0 then [$extra] else [] end)
      | unique
    ' > "$ids_file" 2>/dev/null; then
    rm -f "$ids_file"
    record_failure reap-list "$SESSION_ID" 4 || exit 1
    return 0
  fi
  REPO_KEY="$(resolve_payload_repo)"
  run_registry --repo "$REPO_KEY" --reap --all-repos --session "$SESSION_ID" --live-ids-file "$ids_file" || rc=$?
  rm -f "$ids_file"
  return "$rc"
}

reap_notification() {
  [[ -n "$SESSION_ID" ]] || return 0
  local prompt block tid status target
  prompt="$(field '.prompt')"
  # Runtime notifications are the whole prompt. A later mention inside a
  # person-typed message is not confirmation that a task ended.
  local trimmed="${prompt#"${prompt%%[![:space:]]*}"}"
  [[ "$trimmed" == "<task-notification>"* ]] || return 0
  # One notification per block. A prompt that merely mentions the tag with no
  # id and terminal status closes nothing.
  while IFS=$'\t' read -r tid status; do
    [[ -n "$tid" && -n "$status" ]] || continue
    target="$(notification_status "$status")" || continue
    REPO_KEY="$(resolve_payload_repo)"
    run_registry --repo "$REPO_KEY" --transition --session "$SESSION_ID" \
      --task-id "$tid" --status "$target" || return $?
  done < <(printf '%s\n' "$prompt" | awk '
    function flush() {
      if (in_block && id != "" && status != "") print id "\t" status
      id = ""; status = ""
    }
    /<task-notification>/ { flush(); in_block = 1 }
    in_block && /<task-id>/ {
      line = $0
      sub(/.*<task-id>[[:space:]]*/, "", line)
      sub(/[[:space:]]*<\/task-id>.*/, "", line)
      if (line !~ /[<\t]/ && length(line) > 0) id = line
    }
    in_block && /<status>/ {
      line = $0
      sub(/.*<status>[[:space:]]*/, "", line)
      sub(/[[:space:]]*<\/status>.*/, "", line)
      if (line !~ /[<\t]/ && length(line) > 0) status = line
    }
    /<\/task-notification>/ { if (in_block) { flush(); in_block = 0 } }
    END { if (in_block) flush() }
  ')
}

case "$EVENT" in
  Stop|SubagentStop) reap_stop_list ;;
  UserPromptSubmit) reap_notification ;;
  SessionStart)
    REPO_KEY="$(resolve_payload_repo)"
    run_registry --repo "$REPO_KEY" --reap-proven --all-repos
    ;;
esac
exit 0
