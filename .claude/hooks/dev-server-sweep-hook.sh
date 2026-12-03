#!/usr/bin/env bash
# dev-server-sweep-hook.sh — SessionStart / SessionEnd / SubagentStop backstop.
#
# SessionStart (--report) reports strays older than a few hours.
# SessionEnd and SubagentStop (--stop) stop the test databases that session
# started, and only when a session id is present. They also run
# leftover-task-sweep.sh: SubagentStop stops the background Bash tasks the
# ending subagent left running (from its own transcript), SessionEnd those of
# the whole session. A missing id does not run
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

FIELDS=$(printf '%s' "$INPUT" | python3 -c '
import json, os, re, sys
raw = sys.stdin.read()
try:
    doc = json.loads(raw) if raw.strip() else {}
except Exception:
    doc = {}
if not isinstance(doc, dict):
    doc = {}
def text(key):
    value = doc.get(key)
    return value if isinstance(value, str) and "\n" not in value and "\x00" not in value else ""
sid = text("session_id")
if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,128}", sid):
    sid = ""
event = text("hook_event_name")
transcript = text("transcript_path")
agent = text("agent_id")
target = ""
# A path is built from the session id only when it is one plain directory name.
plain = re.fullmatch(r"[A-Za-z0-9_-]{8,128}", sid) is not None
if plain and event == "SubagentStop":
    target = text("agent_transcript_path")
    if not target and transcript.endswith(".jsonl") and re.fullmatch(r"[A-Za-z0-9]{4,64}", agent):
        target = os.path.join(os.path.dirname(transcript), sid, "subagents", "agent-" + agent + ".jsonl")
elif plain and event == "SessionEnd" and transcript.endswith(".jsonl"):
    target = os.path.join(os.path.dirname(transcript), sid)
print(sid)
print(event)
print(target)
' 2>/dev/null || true)
SESSION=$(printf '%s\n' "$FIELDS" | sed -n 1p)
EVENT=$(printf '%s\n' "$FIELDS" | sed -n 2p)
TASK_TARGET=$(printf '%s\n' "$FIELDS" | sed -n 3p)
LEFTOVER=${LEFTOVER_TASK_SWEEP_SH:-$HERE/../scripts/leftover-task-sweep.sh}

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
  # The database sweep runs first so a slow leftover sweep cannot use up the
  # hook's timeout before it.
  /bin/bash "$SWEEP" --stop --json --session "$SESSION" >/dev/null 2>&1 || true
  if [[ -n $TASK_TARGET && -f $LEFTOVER ]]; then
    case $EVENT in
      SubagentStop) /bin/bash "$LEFTOVER" --stop --json --agent-transcript "$TASK_TARGET" >/dev/null 2>&1 || true ;;
      SessionEnd) /bin/bash "$LEFTOVER" --stop --json --session-dir "$TASK_TARGET" >/dev/null 2>&1 || true ;;
    esac
  fi
fi
