#!/usr/bin/env bash
# pause-all-relay.sh — SessionStart / UserPromptSubmit / PostToolUse / SessionEnd hook (issues #2631, #2707).
#
# Carries a pause order to every thread it names without anyone typing in that
# thread: a repo-wide one (plain `/pause`, one order file per repo) or the
# machine-wide `/pause --all`. Carries a repo-wide `/go-on --repo` the same way.
#
#   SessionStart       register this session in the pause-all registry under the
#                      hook-native session_id (the id pause-launch-gate.sh
#                      matches on), the repo of its working directory, and the
#                      app's own id for it (CLAUDE_CODE_HOST_SESSION_ID) when
#                      the hook's environment carries one. That second id is
#                      how recorded parent/child lineage and a wake message
#                      find this session.
#   SessionEnd         remove that registry entry.
#   UserPromptSubmit   register if missing, else refresh the entry's mtime (a
#   PostToolUse        session that stops refreshing is reported stale); when
#                      the current open order targets this session and its
#                      pause is neither confirmed nor resumed, tell the thread
#                      to run its own pause (once per order on PostToolUse, on
#                      every prompt while it stays pending).
#
# A subagent's PostToolUse carries the parent's session_id plus its own
# agent_id. It is skipped: a subagent cannot stop the parent's Monitors, so it
# must never take (or confirm) the parent's notice.
#
# Cost: after the registry touch, a closed order, an order that does not name
# this session, a confirmed or resumed receipt, or an already-notified
# PostToolUse each exit on bash string tests, without jq or pause-all.sh.
# Only a session still pending runs pause-all.sh --pending.
#
# Fails open: any missing helper, unreadable payload, or failed read exits 0
# with no output. Prints nothing unless an order is pending for this session.
# A thread that takes no further turn and makes no tool call is not reached by
# this hook; the invoking thread wakes it with a message, and the launch gate
# `--dispatch` already armed for it still blocks its launches.
# Mechanism: .claude/reference/pause-all.md

set -uo pipefail
command -v jq >/dev/null 2>&1 || exit 0

INPUT="$(cat 2>/dev/null || true)"
[[ -n "$INPUT" ]] || exit 0
# Tab is IFS whitespace, so an empty field would shift the ones after it: the
# agent flag is never empty, and the possibly-empty cwd comes last.
FIELDS="$(printf '%s' "$INPUT" | jq -r '[.hook_event_name // "", (if ((.agent_id // "") | tostring) != "" then "subagent" else "thread" end), .session_id // "", .cwd // ""] | @tsv' 2>/dev/null)" || exit 0
IFS=$'\t' read -r EVENT CALLER SID CWD <<<"$FIELDS"
# A subagent's tool call carries the parent's session_id: the notice belongs
# to the parent thread alone, so a subagent neither takes nor consumes it.
[[ "$EVENT" == PostToolUse && "${CALLER:-}" != thread ]] && exit 0
# Length apart from the pattern: macOS bash 3.2 caps a bounded repeat at 255.
[[ -n "${SID:-}" && ${#SID} -le 256 && "$SID" =~ ^[A-Za-z0-9_.:-]+$ ]] || exit 0

HERE="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || exit 0
PA="${HERE%/hooks}/scripts/pause-all.sh"
[[ -x "$PA" ]] || exit 0

STATE_DIR="${CLAUDE_PAUSE_ALL_DIR:-${HOME:-}/.claude/pause-all}"
[[ "$STATE_DIR" != /.claude/pause-all ]] || exit 0
SAFE="${SID//[^[:alnum:]_.-]/_}"

HOST="${CLAUDE_CODE_HOST_SESSION_ID:-}"
[[ ${#HOST} -le 256 && "$HOST" =~ ^[A-Za-z0-9_.:-]+$ ]] || HOST=""

register() {
  local args=(--register --session "$SID" --tasks-unknown)
  if [[ -n "${CWD:-}" && -d "$CWD" ]]; then
    args+=(--cwd "$CWD")
  else
    args+=(--cwd "${PWD:-/}")
  fi
  [[ -n "$HOST" ]] && args+=(--host-session "$HOST")
  "$PA" "${args[@]}" >/dev/null 2>&1 || true
}

case "$EVENT" in
  SessionStart)
    register
    # A session started after a leave declaration has no ceiling tick yet.
    # Read the actual payload checkout. Ignore inherited or unresolved scope.
    scripts="${HERE%/hooks}/scripts"
    if [[ -s "$HOME/.claude/session-state.json" && -d "${CWD:-}" && -x "$scripts/leave-relay.sh" ]]; then
      repo=$(cd "$CWD" && unset CLAUDE_SESSION_REPO && CLAUDE_SCRIPT_USAGE_LOG=0 "$scripts/session-state.sh" --repo-key 2>/dev/null) || repo=""
      owned=$("$scripts/background-task-registry.sh" --repo "$repo" --count --session "$SID" --live 2>/dev/null) || owned=""
      if [[ "$owned" =~ ^[1-9][0-9]*$ ]]; then
        notice=$(CLAUDE_SCRIPT_USAGE_LOG=0 "$scripts/leave-relay.sh" notice --repo "$repo" --session "$SID" 2>/dev/null) || notice=""
        if [[ -n "$notice" ]]; then
          printf '%s\n' "$notice"
        elif ! "$scripts/bgwork-ceiling.sh" --status --session "$SID" 2>/dev/null |
             jq -e '.armed == true and .tick_stale == false' >/dev/null; then
          # Another session may still be publishing, or declare later. A
          # restored live job needs its normal ticking ceiling in either case.
          printf 'Restore the background-work ceiling for this session’s existing jobs. Arm the native Monitor from bgwork-ceiling.sh --arm-command --session %s. Its ticks check for a published repo leave time; never start a pause just from this reminder.\n' "$SID"
        fi
      fi
    fi
    exit 0 ;;
  SessionEnd) "$PA" --unregister --session "$SID" >/dev/null 2>&1 || true; exit 0 ;;
  UserPromptSubmit|PostToolUse) ;;
  *) exit 0 ;;
esac

# A session that predates this hook registers on its first prompt or tool
# call; a registered one refreshes its mtime, which discovery reads as last seen.
# An entry written before the host id was recorded is rewritten once.
REG="$STATE_DIR/registry/$SAFE.json"
if [[ -f "$REG" ]]; then
  if [[ -n "$HOST" ]] && { ENTRY="$(<"$REG")"; } 2>/dev/null && [[ "$ENTRY" != *'"host_session_id"'* ]]; then
    register
  else
    touch "$REG" 2>/dev/null || true
  fi
else
  register
fi

HEAD_RE='^\{"generation":"([A-Za-z0-9_.:-]+)","created_at":"[^"]*","status":"([a-z]+)"'
INVOKER_RE='"invoker_session":"([A-Za-z0-9_.:-]+)"'

emit() {
  if [[ "$EVENT" == PostToolUse ]]; then
    jq -cn --arg m "$1" '{hookSpecificOutput:{hookEventName:"PostToolUse", additionalContext:$m}}' 2>/dev/null || true
  else
    printf '%s\n' "$1"
  fi
  exit 0
}

# Once per order on PostToolUse: without the marker, stay silent rather than
# repeat the notice on every tool call. Returns 1 when the notice must not print.
mark_notified() {
  [[ "$EVENT" == PostToolUse ]] || return 0
  { mkdir -p "$STATE_DIR/notified/$1" && : >"$STATE_DIR/notified/$1/$SAFE"; } 2>/dev/null
}

# A live /go-on --repo that names this session outranks any pause still
# pending for it: a thread told to resume is never told to pause again.
# resume_pending [quiet]: prints the generation of a resume order still in
# force for this session. Without "quiet" it skips an order this PostToolUse
# was already told about, so the check costs nothing on later tool calls.
resume_pending() {
  local file order gen pending
  for file in "$STATE_DIR/resume.d"/*.json; do
    [[ -f "$file" ]] || continue
    order="$(<"$file")" 2>/dev/null || continue
    [[ "$order" == *"\"$SID\""* ]] || continue
    [[ "$order" =~ $HEAD_RE ]] || continue
    gen="${BASH_REMATCH[1]}"
    [[ "${BASH_REMATCH[2]}" == open ]] || continue
    [[ -e "$STATE_DIR/resume-done/$gen/$SAFE" ]] && continue
    [[ "${1:-}" != quiet && "$EVENT" == PostToolUse && -e "$STATE_DIR/notified/$gen/$SAFE" ]] && continue
    pending="$("$PA" --resume-pending --session "$SID" --generation "$gen" 2>/dev/null)" || continue
    [[ "$pending" == "$gen" ]] || continue
    printf '%s' "$gen"
    return 0
  done
  return 1
}

if GEN="$(resume_pending)"; then
  mark_notified "$GEN" || exit 0
  emit "RESUME: the operator ran /go-on --repo in another thread, and resume order $GEN names this session ($SID). Run /go-on for this session only: it restores this thread's own parked work from its own pause record, and re-arms nothing that is still live. The merge gate and authorship rules bind unchanged. If this session has nothing parked, print nothing. Mechanism: .claude/reference/pause-all.md"
fi

# Fast silent path, without jq, for each order on disk: an order that does not
# name this session, one that is no longer open, a confirmed or resumed
# receipt, or an already-notified PostToolUse.
for FILE in "$STATE_DIR/current.json" "$STATE_DIR/current.d"/*.json; do
  [[ -f "$FILE" ]] || continue
  ORDER="$(<"$FILE")" 2>/dev/null || continue
  [[ "$ORDER" == *"\"$SID\""* ]] || continue
  [[ "$ORDER" =~ $HEAD_RE ]] || continue
  GEN="${BASH_REMATCH[1]}"
  [[ "${BASH_REMATCH[2]}" == open ]] || continue

  RECEIPT="$STATE_DIR/receipts/$GEN/$SAFE.json"
  if [[ -f "$RECEIPT" ]]; then
    R="$(<"$RECEIPT")" 2>/dev/null || continue
    [[ "$R" =~ \"(confirmed|resumed)\":true ]] && continue
  fi
  [[ "$EVENT" == PostToolUse && -e "$STATE_DIR/notified/$GEN/$SAFE" ]] && continue

  PENDING="$("$PA" --pending --session "$SID" --generation "$GEN" 2>/dev/null)" || continue
  [[ "$PENDING" == "$GEN" ]] || continue
  # About to speak: stay silent while a resume order is still in force for
  # this session, whether or not this tool call was the one told about it.
  resume_pending quiet >/dev/null && exit 0
  mark_notified "$GEN" || continue

  INVOKER=""
  [[ "$ORDER" =~ $INVOKER_RE ]] && INVOKER="${BASH_REMATCH[1]}"
  if [[ "$ORDER" == *'"scope":"repo"'* ]]; then
    RAN="/pause"; WHAT="a repo-wide pause"
  else
    RAN="/pause --all"; WHAT="/pause --all"
  fi
  if [[ "$SID" == "$INVOKER" ]]; then
    emit "PAUSE-ALL: this thread ran $RAN (order $GEN). Finish /pause Steps 1-8 for this session's own Monitors and background tasks, then run \`pause-all.sh --confirm-stops --session $SID\` once every owned stop succeeded, so the report lists this thread as paused. Mechanism: .claude/reference/pause-all.md"
  fi
  emit "PAUSE-ALL: the operator ran $WHAT in another thread, and order $GEN targets this session ($SID). Before other work, run this session's own pause: \`pause-all.sh --apply --session $SID --generation $GEN\` (no --live, no --from-text; exit 4 means the order is no longer current — say nothing and continue), then /pause Steps 2-8 for this session's own Monitors and background tasks only, then \`pause-all.sh --confirm-stops --session $SID\` once every owned stop succeeded (exit 6 names a task the registry still lists as live: stop it, then confirm again). If this session owns nothing to stop, print nothing else. The merge gate and authorship rules bind as in a plain /pause. Mechanism: .claude/reference/pause-all.md"
done
exit 0
