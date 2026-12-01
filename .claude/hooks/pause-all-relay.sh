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
#   UserPromptSubmit   register if missing; when the current pause-all order
#   PostToolUse        targets this session and its pause is not confirmed,
#                      tell the thread to run its own pause (once per order on
#                      PostToolUse, on every prompt while it stays pending).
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
FIELDS="$(printf '%s' "$INPUT" | jq -r '[.hook_event_name // "", .session_id // "", .cwd // ""] | @tsv' 2>/dev/null)" || exit 0
IFS=$'\t' read -r EVENT SID CWD <<<"$FIELDS"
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

# A session that predates this hook registers on its first prompt or tool call.
[[ -f "$STATE_DIR/registry/$SAFE.json" ]] || register

# Fast silent path: no order, or an order that does not name this session.
CURRENT="$STATE_DIR/current.json"
[[ -f "$CURRENT" ]] || exit 0
grep -Fq "\"$SID\"" "$CURRENT" 2>/dev/null || exit 0

GEN="$("$PA" --pending --session "$SID" 2>/dev/null)" || exit 0
[[ -n "$GEN" && "$GEN" =~ ^[A-Za-z0-9_.:-]+$ ]] || exit 0

if [[ "$EVENT" == PostToolUse ]]; then
  NOTE_DIR="$STATE_DIR/notified/$GEN"
  [[ -e "$NOTE_DIR/$SAFE" ]] && exit 0
  mkdir -p "$NOTE_DIR" 2>/dev/null && : >"$NOTE_DIR/$SAFE" 2>/dev/null || true
fi

MSG="PAUSE-ALL: the operator ran /pause --all in another thread, and order $GEN targets this session ($SID). Before other work, run this session's own pause: \`pause-all.sh --apply --session $SID\` (no --live, no --from-text; exit 4 means the order is no longer current — say nothing and continue), then /pause Steps 2-8 for this session's own Monitors and background tasks only, then \`pause-all.sh --confirm-stops --session $SID\` once every owned stop succeeded. If this session owns nothing to stop, print nothing. The merge gate and authorship rules bind as in a plain /pause. Mechanism: .claude/reference/pause-all.md"

if [[ "$EVENT" == PostToolUse ]]; then
  jq -cn --arg m "$MSG" '{hookSpecificOutput:{hookEventName:"PostToolUse", additionalContext:$m}}' 2>/dev/null || true
else
  printf '%s\n' "$MSG"
fi
exit 0
