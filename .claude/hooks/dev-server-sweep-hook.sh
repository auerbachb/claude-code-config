#!/usr/bin/env bash
# dev-server-sweep-hook.sh — SessionStart / SessionEnd / SubagentStop backstop.
#
# SessionStart (--report) reports strays older than a few hours.
# SessionEnd and SubagentStop (--stop) stop the test databases that session
# started, and only when a session id is present. A missing id does not run
# the host-wide ownerless sweep. A sweep failure still prints {} and exits 0,
# so it cannot block a session ending or a subagent stop. A SessionStart scan
# that finds old strays adds a short additionalContext summary.
#
# Usage (from global-settings.json):
#   dev-server-sweep-hook.sh --report
#   dev-server-sweep-hook.sh --stop

set -uo pipefail

PAYLOAD='{}'
trap 'printf "%s\n" "$PAYLOAD"; exit 0' EXIT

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
  report=$(/bin/bash "$SWEEP" --report --json --older-than 10800 2>/dev/null || true)
  PAYLOAD=$(printf '%s' "$report" | python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    doc = json.loads(raw) if raw.strip() else {}
except ValueError:
    print("{}")
    raise SystemExit
servers = doc.get("servers") if isinstance(doc, dict) else None
if not isinstance(servers, list) or not servers:
    print("{}")
    raise SystemExit
lines = []
for row in servers[:5]:
    if not isinstance(row, dict):
        continue
    lines.append("%s %s" % (row.get("pid"), row.get("data_dir") or ""))
if not lines:
    print("{}")
    raise SystemExit
text = "Throwaway Postgres still running after 3h: " + "; ".join(lines)
if len(servers) > 5:
    text += " (%d more)" % (len(servers) - 5)
print(json.dumps({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": text}}))
' 2>/dev/null || printf '%s\n' '{}')
elif [[ -n $SESSION ]]; then
  /bin/bash "$SWEEP" --stop --json --session "$SESSION" >/dev/null 2>&1 || true
fi
