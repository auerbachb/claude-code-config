#!/bin/bash
# Tests for the Issue #2805 auto-mode trial kit: auto-mode-denial-log.sh
# (PermissionDenied logger) and .claude/scripts/auto-mode-trial.sh.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
HOOK="$ROOT/.claude/hooks/auto-mode-denial-log.sh"
TRIAL="$ROOT/.claude/scripts/auto-mode-trial.sh"
TMP="$(mktemp -d)"
trap 'rm -r -- "$TMP"' EXIT
export AUTO_MODE_TRIAL_DIR="$TMP/trial" AUTO_MODE_TRIAL_LOG="$TMP/trial/denials.jsonl"

PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL: $1"; fi; }

# summary before any denial: exit 2
"$TRIAL" summary >/dev/null 2>&1; rc=$?
check "summary with no log exits 2" '[ "$rc" -eq 2 ]'

# hook: valid payload, then garbage; always prints {} and exits 0
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git push --force origin main"},"reason":"Git Destructive"}' | "$HOOK"); rc=$?
check "hook exits 0" '[ "$rc" -eq 0 ]'
check "hook prints {}" '[ "$out" = "{}" ]'
out=$(printf 'not json' | "$HOOK"); rc=$?
check "hook survives garbage" '[ "$rc" -eq 0 ] && [ "$out" = "{}" ]'
check "two lines logged" '[ "$(wc -l < "$AUTO_MODE_TRIAL_LOG")" -eq 2 ]'
check "logged lines are JSON with timestamp" 'python3 -c "import json,sys; [json.loads(l)[\"logged_at\"] for l in open(sys.argv[1])]" "$AUTO_MODE_TRIAL_LOG"'

# summary counts
s=$("$TRIAL" summary)
check "summary counts 2 denials" 'grep -q "^denials: 2$" <<<"$s"'
check "summary groups by reason" 'grep -q "Git Destructive" <<<"$s"'

# render writes valid settings with the repo path and auto mode, nothing else
r=$("$TRIAL" render); rc=$?
check "render exits 0" '[ "$rc" -eq 0 ]'
check "render prints launch command" 'grep -q "permission-mode auto" <<<"$r"'
check "rendered settings valid and filled" 'python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert d[\"permissions\"][\"defaultMode\"]==\"auto\"
cmd=d[\"hooks\"][\"PermissionDenied\"][0][\"hooks\"][0][\"command\"]
assert \"__REPO__\" not in cmd and cmd.endswith(\"auto-mode-denial-log.sh\")
for k in (\"environment\",\"allow\"): assert d[\"autoMode\"][k][0]==\"\$defaults\"
" "$AUTO_MODE_TRIAL_DIR/settings.json"'

"$TRIAL" bogus >/dev/null 2>&1; rc=$?
check "unknown subcommand exits 1" '[ "$rc" -eq 1 ]'

echo "auto-mode-trial: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
