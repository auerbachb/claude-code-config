#!/bin/bash
# Shared by the background-task hooks: one registry write that survives a
# busy state lock (Issues #2858, #2859).
#
# The hooks have a 5 s budget, so their own attempt waits at most 3 s for the
# lock and never retries. Several sessions on one computer share that lock, so
# a write can lose the race (the live test on 2026-12-15 lost a Monitor's
# registration and a TaskStop's transition this way). A lock timeout (exit 6)
# therefore hands the same write to a detached retry that keeps trying for
# CLAUDE_BACKGROUND_TASK_RETRY_S seconds (default 60) and records the failure
# marker only if it never lands. Any other exit is returned to the caller.
#
# A TaskStop that lands before its task's deferred registration leaves a
# tombstone; the registration, once it lands, applies the stop, so a stopped
# task never reappears as running.
#
# Usage (caller defines REGISTRY_SH, CWD and a recorder function):
#   registry_write <recorder> <operation> <task_id> -- <registry args...>
# The recorder is called as `<recorder> <operation> <task_id> <rc>`.

registry_tombstone_path() {
  local dir="${CLAUDE_BACKGROUND_TASK_FAILURE_DIR:-${CLAUDE_BGWORK_MARKER_DIR:-/tmp}}"
  local session="${1//[^[:alnum:]_.-]/_}" task="${2//[^[:alnum:]_.-]/_}"
  printf '%s/claude-background-stopped-%s-%s' "$dir" "${session:-default}" "${task:-none}"
}

_registry_try() {
  local timeout="$1"; shift
  if [[ -n "${CWD:-}" && -d "${CWD:-}" ]]; then
    (cd "$CWD" && CLAUDE_STATE_LOCK_TIMEOUT="$timeout" CLAUDE_STATE_RMW_MAX_RETRY=0 \
      "$REGISTRY_SH" "$@") >/dev/null 2>&1
  else
    CLAUDE_STATE_LOCK_TIMEOUT="$timeout" CLAUDE_STATE_RMW_MAX_RETRY=0 \
      "$REGISTRY_SH" "$@" >/dev/null 2>&1
  fi
}

# After a deferred registration lands: apply a stop that arrived first.
_registry_apply_tombstone() {
  local op="$1" task_id="$2"; shift 3
  [[ "$op" == register ]] || return 0
  local session="" repo="" prev=""
  for arg in "$@"; do
    case "$prev" in
      --session) session="$arg" ;;
      --repo) repo="$arg" ;;
    esac
    prev="$arg"
  done
  local tomb
  tomb="$(registry_tombstone_path "$session" "$task_id")"
  [[ -f "$tomb" ]] || return 0
  _registry_try 5 --repo "$repo" --transition --session "$session" \
    --task-id "$task_id" --status stopped && rm -f "$tomb"
}

registry_write() {
  local recorder="$1" op="$2" task_id="$3" rc=0
  shift 3
  [[ "${1:-}" == "--" ]] && shift
  _registry_try 3 "$@" || rc=$?
  if (( rc == 0 )); then
    _registry_apply_tombstone "$op" "$task_id" -- "$@"
    return 0
  fi
  (( rc == 6 )) || return "$rc"
  local budget="${CLAUDE_BACKGROUND_TASK_RETRY_S:-60}" pause="${CLAUDE_BACKGROUND_TASK_RETRY_PAUSE_S:-2}"
  [[ "$budget" =~ ^[0-9]+$ ]] || budget=60
  [[ "$pause" =~ ^[0-9]+$ ]] && (( pause > 0 )) || pause=2
  (
    trap '' HUP
    end=$((SECONDS + budget)) last=6
    while (( SECONDS < end )); do
      sleep "$pause"
      last=0
      _registry_try 5 "$@" || last=$?
      if (( last == 0 )); then
        _registry_apply_tombstone "$op" "$task_id" -- "$@"
        exit 0
      fi
      (( last == 6 )) || break
    done
    "$recorder" "$op" "$task_id" "$last"
  ) </dev/null >/dev/null 2>&1 &
  disown 2>/dev/null || true
  return 0
}
