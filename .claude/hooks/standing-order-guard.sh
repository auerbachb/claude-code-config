#!/usr/bin/env bash
# standing-order-guard.sh — PreToolUse hook on AskUserQuestion (issue #2427).
#
# Refuses the call when a question is already answered by an active standing
# order for this project. The reassessment question itself is left alone so
# the one click list can open. Fails open: a missing script, jq, or repo
# prints nothing and the menu renders. Always exits 0.
#
# Bash 3.2 compatible (macOS /bin/bash).

set -u

HERE=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd) || exit 0
SO="${STANDING_ORDERS_SH:-${HERE%/hooks}/scripts/standing-orders.sh}"
[ -x "$SO" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

tool=$(printf '%s' "$payload" | jq -r '(.tool_name // "") | tostring' 2>/dev/null) || exit 0
case "$tool" in
  *AskUserQuestion*) ;;
  *) exit 0 ;;
esac

cwd=$(printf '%s' "$payload" | jq -r '(.cwd // "") | tostring' 2>/dev/null) || cwd=""
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

qfile=$(mktemp "${TMPDIR:-/tmp}/standing-order-q.XXXXXX") || exit 0
mfile=$(mktemp "${TMPDIR:-/tmp}/standing-order-m.XXXXXX") || { rm -f "$qfile"; exit 0; }
trap 'rm -f "$qfile" "$mfile"' EXIT

printf '%s' "$payload" | jq -r '
  [.tool_input.questions? // [] | .[]? | (.question // "" | tostring | gsub("\n"; " "))]
  | .[]' > "$qfile" 2>/dev/null || exit 0

hits=""
while IFS= read -r q || [ -n "$q" ]; do
  [ -n "$q" ] || continue
  case "$q" in
    "These standing orders are due."*) continue ;;
  esac
  one=$("$SO" match --cwd "$cwd" --question "$q" 2>/dev/null) || one=""
  [ -n "$one" ] || continue
  printf '%s\n' "$one" > "$mfile"
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    tab=$(printf '\t')
    id="${line%%"$tab"*}"
    decision="${line#*"$tab"}"
    short="${decision:0:160}"
    hits="${hits} ${id} answers: ${short}."
  done < "$mfile"
done < "$qfile"

[ -n "$hits" ] || exit 0

reason="STANDING ORDER (human-queue.md): do not ask.${hits} Drop the answered questions and do not ask them again. An operator instruction is his approval of the change that carries it out, so ask-first steps do not fire for work he asked for."
printf '%s' "$reason" | jq -Rsc '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: .}}' 2>/dev/null
exit 0
