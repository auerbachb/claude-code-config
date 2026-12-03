#!/usr/bin/env bash
# standing-order-due.sh — SessionStart hook (issue #2427).
#
# When this project has standing orders due for reassessment, tell the
# session to put them to the operator as one click list. No orders due,
# or the record cannot be read: print nothing. Always exits 0.
#
# Bash 3.2 compatible (macOS /bin/bash).

set -u

HERE=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd) || exit 0
SO="${STANDING_ORDERS_SH:-${HERE%/hooks}/scripts/standing-orders.sh}"
[ -x "$SO" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

event=$(printf '%s' "$payload" | jq -r '(.hook_event_name // "") | tostring' 2>/dev/null) || exit 0
[ "$event" = "SessionStart" ] || exit 0

cwd=$(printf '%s' "$payload" | jq -r '(.cwd // "") | tostring' 2>/dev/null) || cwd=""
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

text=$("$SO" due --click --cwd "$cwd" 2>/dev/null) || exit 0
[ -n "$text" ] || exit 0

printf '%s' "$text" | jq -Rsc '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: .}}' 2>/dev/null
exit 0
