#!/usr/bin/env bash
# dev-server-sweep-hook.sh — SessionStart / SessionEnd / SubagentStop backstop.
#
# SessionStart (--report) only reports strays older than a few hours.
# SessionEnd and SubagentStop (--stop) stop the test databases that session
# started. The hook always prints {} and exits 0, so a sweep failure cannot
# block a session ending or a subagent stop.
#
# Usage (from global-settings.json):
#   dev-server-sweep-hook.sh --report
#   dev-server-sweep-hook.sh --stop

set -uo pipefail

trap 'printf "%s\n" "{}"; exit 0' EXIT

INPUT=$(cat || true)
MODE=stop
while [[ $# -gt 0 ]]; do
  case "$1" in
    --report) MODE=report ;;
    --stop) MODE=stop ;;
  esac
  shift
done

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SWEEP=${DEV_SERVER_SWEEP_SH:-$HERE/../scripts/dev-server-sweep.sh}
[[ -f $SWEEP ]] || exit 0

SESSION=$(printf '%s' "$INPUT" | python3 -c '
import json, re, sys
raw = sys.stdin.read()
try:
    doc = json.loads(raw) if raw.strip() else {}
except Exception:
    doc = {}
sid = doc.get("session_id") if isinstance(doc, dict) else ""
if not isinstance(sid, str) or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,128}", sid):
    sid = ""
print(sid)
' 2>/dev/null || true)

if [[ $MODE == report ]]; then
  /bin/bash "$SWEEP" --report --json --older-than 10800 >/dev/null 2>&1 || true
else
  if [[ -n $SESSION ]]; then
    /bin/bash "$SWEEP" --stop --json --session "$SESSION" >/dev/null 2>&1 || true
  else
    /bin/bash "$SWEEP" --stop --json >/dev/null 2>&1 || true
  fi
fi
