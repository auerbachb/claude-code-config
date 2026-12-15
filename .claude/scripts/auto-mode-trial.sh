#!/bin/bash
# catalog: utilities — Render the Issue #2805 auto-mode trial settings and summarize logged denials
# auto-mode-trial.sh — run and score the Issue #2805 auto-mode trial.
#
# Usage:
#   auto-mode-trial.sh render   Write ~/.claude/auto-mode-trial/settings.json from
#                               the template (repo path filled in) and print the
#                               launch command. Changes nothing in ~/.claude/settings.json.
#   auto-mode-trial.sh summary  Count logged denials by tool and by reason.
#   auto-mode-trial.sh --help
#
# The trial runs in a session launched with `claude --settings <file>`, so the
# owner's bypassPermissions default stays in place for every other session.
# Exit: 0 ok, 1 usage error, 2 template or log missing.

set -euo pipefail

TRIAL_DIR="${AUTO_MODE_TRIAL_DIR:-$HOME/.claude/auto-mode-trial}"
LOG="${AUTO_MODE_TRIAL_LOG:-$TRIAL_DIR/denials.jsonl}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEMPLATE="$REPO/.claude/reference/auto-mode-trial/trial-settings.template.json"

usage() { sed -n '3,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

case "${1:-}" in
  render)
    [ -r "$TEMPLATE" ] || { echo "template missing: $TEMPLATE" >&2; exit 2; }
    mkdir -p "$TRIAL_DIR"
    OUT="$TRIAL_DIR/settings.json"
    REPO="$REPO" python3 - "$TEMPLATE" "$OUT" <<'PY'
import json, os, sys
src, dst = sys.argv[1], sys.argv[2]
text = open(src).read().replace("__REPO__", os.environ["REPO"])
json.loads(text)  # fail before writing anything invalid
tmp = dst + ".tmp"
open(tmp, "w").write(text)
os.replace(tmp, dst)
PY
    echo "settings: $OUT"
    echo "log:      $LOG"
    echo "launch:   claude --settings '$OUT' --permission-mode auto"
    echo "check:    claude --settings '$OUT' auto-mode config && claude --settings '$OUT' auto-mode critique"
    ;;
  summary)
    [ -r "$LOG" ] || { echo "no denials logged yet: $LOG" >&2; exit 2; }
    python3 - "$LOG" <<'PY'
import collections, json, sys
rows = []
for line in open(sys.argv[1]):
    line = line.strip()
    if not line:
        continue
    try:
        rows.append(json.loads(line))
    except Exception:
        rows.append({"tool_name": "?", "reason": "unparsed line"})
print(f"denials: {len(rows)}")
by_tool = collections.Counter(r.get("tool_name", "?") for r in rows)
by_reason = collections.Counter((r.get("reason") or "?")[:100] for r in rows)
print("by tool:")
for k, v in by_tool.most_common():
    print(f"  {v:4d}  {k}")
print("by reason:")
for k, v in by_reason.most_common():
    print(f"  {v:4d}  {k}")
PY
    ;;
  -h|--help) usage ;;
  *) usage >&2; exit 1 ;;
esac
