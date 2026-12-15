#!/bin/bash
# Auto-mode denial logger — PermissionDenied hook (Issue #2805 trial).
#
# Registered only by the trial settings file that auto-mode-trial.sh renders,
# never by global-settings.json. Appends the raw hook payload, stamped with
# the UTC time, as one JSON line to $AUTO_MODE_TRIAL_LOG
# (default ~/.claude/auto-mode-trial/denials.jsonl).
#
# Input  (stdin) : PermissionDenied JSON ({tool_name, tool_input, reason, ...})
# Output (stdout): empty JSON object — never asks for a retry
# Exit code      : always 0 — the denial has already happened

set -uo pipefail
INPUT=$(cat)
trap 'echo "{}"; exit 0' EXIT

LOG="${AUTO_MODE_TRIAL_LOG:-$HOME/.claude/auto-mode-trial/denials.jsonl}"
mkdir -p "$(dirname "$LOG")" 2>/dev/null || exit 0

printf '%s' "$INPUT" | python3 -c '
import json, sys, datetime
raw = sys.stdin.read()
try:
    payload = json.loads(raw)
except Exception:
    payload = {"unparsed": raw[:4000]}
payload["logged_at"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
print(json.dumps(payload, separators=(",", ":")))
' >> "$LOG" 2>/dev/null
