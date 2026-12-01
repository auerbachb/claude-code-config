#!/usr/bin/env bash
# pause-all-relay.sh — SessionStart / UserPromptSubmit / PostToolUse / SessionEnd hook (issue #2631).
#
# Carries a machine-wide `/pause --all` to every other thread on this computer
# without anyone typing in that thread.
#
#   SessionStart       register this session in the pause-all registry under the
#                      hook-native session_id (the id pause-launch-gate.sh
#                      matches on) and the repo of its working directory.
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
# A thread that takes no further turn and makes no tool call is not reached;
# the launch gate `--dispatch` already armed for it still blocks its launches.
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

register() {
  local args=(--register --session "$SID" --tasks-unknown)
  if [[ -n "${CWD:-}" && -d "$CWD" ]]; then
    args+=(--cwd "$CWD")
  else
    args+=(--cwd "${PWD:-/}")
  fi
  "$PA" "${args[@]}" >/dev/null 2>&1 || true
}

case "$EVENT" in
  SessionStart) register; exit 0 ;;
  SessionEnd) "$PA" --unregister --session "$SID" >/dev/null 2>&1 || true; exit 0 ;;
  UserPromptSubmit|PostToolUse) ;;
  *) exit 0 ;;
esac

# A session that predates this hook registers on its first prompt or tool
# call; a registered one refreshes its mtime, which discovery reads as last seen.
REG="$STATE_DIR/registry/$SAFE.json"
if [[ -f "$REG" ]]; then
  touch "$REG" 2>/dev/null || true
else
  register
fi

# Fast silent path, without jq: no order, an order that does not name this
# session, or an order that is no longer open.
CURRENT="$STATE_DIR/current.json"
[[ -f "$CURRENT" ]] || exit 0
ORDER="$(<"$CURRENT")" 2>/dev/null || exit 0
[[ "$ORDER" == *"\"$SID\""* ]] || exit 0
HEAD_RE='^\{"generation":"([A-Za-z0-9_.:-]+)","created_at":"[^"]*","status":"([a-z]+)"'
[[ "$ORDER" =~ $HEAD_RE ]] || exit 0
GEN="${BASH_REMATCH[1]}"
[[ "${BASH_REMATCH[2]}" == open ]] || exit 0

# This session already confirmed or resumed: nothing to say.
RECEIPT="$STATE_DIR/receipts/$GEN/$SAFE.json"
if [[ -f "$RECEIPT" ]]; then
  R="$(<"$RECEIPT")" 2>/dev/null || exit 0
  [[ "$R" =~ \"(confirmed|resumed)\":true ]] && exit 0
fi

NOTE_DIR="$STATE_DIR/notified/$GEN"
if [[ "$EVENT" == PostToolUse && -e "$NOTE_DIR/$SAFE" ]]; then
  exit 0
fi

PENDING="$("$PA" --pending --session "$SID" 2>/dev/null)" || exit 0
[[ "$PENDING" == "$GEN" ]] || exit 0

if [[ "$EVENT" == PostToolUse ]]; then
  # The marker is what keeps this once per order; without it, stay silent
  # rather than repeat the notice on every tool call.
  { mkdir -p "$NOTE_DIR" && : >"$NOTE_DIR/$SAFE"; } 2>/dev/null || exit 0
fi

INVOKER_RE='"invoker_session":"([A-Za-z0-9_.:-]+)"'
INVOKER=""
[[ "$ORDER" =~ $INVOKER_RE ]] && INVOKER="${BASH_REMATCH[1]}"

if [[ "$SID" == "$INVOKER" ]]; then
  MSG="PAUSE-ALL: this thread ran /pause --all (order $GEN). Finish /pause Steps 1-8 for this session's own Monitors and background tasks, then run \`pause-all.sh --confirm-stops --session $SID\` once every owned stop succeeded, so the report lists this thread as paused. Mechanism: .claude/reference/pause-all.md"
else
  MSG="PAUSE-ALL: the operator ran /pause --all in another thread, and order $GEN targets this session ($SID). Before other work, run this session's own pause: \`pause-all.sh --apply --session $SID\` (no --live, no --from-text; exit 4 means the order is no longer current — say nothing and continue), then /pause Steps 2-8 for this session's own Monitors and background tasks only, then \`pause-all.sh --confirm-stops --session $SID\` once every owned stop succeeded. If this session owns nothing to stop, print nothing. The merge gate and authorship rules bind as in a plain /pause. Mechanism: .claude/reference/pause-all.md"
fi

if [[ "$EVENT" == PostToolUse ]]; then
  jq -cn --arg m "$MSG" '{hookSpecificOutput:{hookEventName:"PostToolUse", additionalContext:$m}}' 2>/dev/null || true
else
  printf '%s\n' "$MSG"
fi
exit 0
