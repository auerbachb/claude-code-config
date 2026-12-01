#!/usr/bin/env bash
# Regression tests for pre-compact-preserve.sh (issue #2605).
# The standing list is delivered as PreCompact plain-text instructions, for
# both manual and automatic compaction, with no always-loaded rule words and
# no percentage threshold.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
HOOK="$REPO_ROOT/.claude/hooks/pre-compact-preserve.sh"
SETTINGS="$REPO_ROOT/global-settings.json"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export CLAUDE_SESSION_STATE_FILE="$TMP/absent-session-state.json"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

python3 - "$SETTINGS" <<'PY' || fail "pre-compact-preserve.sh not registered on PreCompact"
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
found = False
for group in data.get("hooks", {}).get("PreCompact", []):
    if group.get("matcher"):
        sys.exit(1)
    for hook in group.get("hooks", []):
        if hook.get("command", "").endswith("pre-compact-preserve.sh"):
            found = True
            if hook.get("timeout") != 10:
                sys.exit(1)
sys.exit(0 if found else 1)
PY

python3 - "$SETTINGS" <<'PY' || fail "pre-compact-preserve.sh registered on another event"
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
for event, groups in data.get("hooks", {}).items():
    if event == "PreCompact" or not isinstance(groups, list):
        continue
    for group in groups:
        for hook in group.get("hooks") or []:
            if hook.get("command", "").endswith("pre-compact-preserve.sh"):
                sys.exit(1)
sys.exit(0)
PY

labels=(
  "Issues:"
  "PRs:"
  "Branch:"
  "HEAD:"
  "Reviewed commit:"
  "Acceptance-check status:"
  "Gate state:"
  "Active monitors:"
  "Active sub-agents:"
  "Next command:"
)

assert_labels() {
  local text="$1" label
  for label in "${labels[@]}"; do
    [[ "$text" == *"$label"* ]] || fail "missing $label"
  done
  [[ "$text" == *"Standing preservation contract"* ]] || fail "missing contract heading"
  [[ "$text" == *"PRESERVE"* ]] || fail "missing PRESERVE block"
  [[ "$text" != \{* ]] || fail "stdout must be plain text, not a JSON object"
  [[ "$text" != *%* ]] || fail "instructions contain a percentage"
  [[ "$text" == *"Do not add a percentage threshold"* ]] || fail "threshold ban not stated"
  [[ "$text" == *"task boundary"* ]] || fail "task-boundary contract missing"
}

for trigger in manual auto; do
  out=$(printf '%s' "{\"trigger\":\"$trigger\",\"custom_instructions\":null}" | bash "$HOOK")
  status=${PIPESTATUS[0]}
  [[ "$status" -eq 0 ]] || fail "hook exit $status on $trigger"
  assert_labels "$out"
  [[ "$out" == *"Trigger: $trigger"* ]] || fail "trigger $trigger not echoed"
done

out=$(printf '%s' '{"trigger":"manual","custom_instructions":"keep the rejected pooler"}' | bash "$HOOK")
[[ "$out" == *"Operator instructions:"* && "$out" == *"keep the rejected pooler"* ]] || fail "operator instructions dropped"
assert_labels "$out"

# Malformed and empty payloads still exit 0 with every slot.
out=$(printf '%s' 'not-json' | bash "$HOOK")
[[ $? -eq 0 ]] || fail "malformed stdin must exit 0"
assert_labels "$out"
out=$(printf '%s' '' | bash "$HOOK")
assert_labels "$out"

# Concrete facts from a fixture worktree and session-state.
# Point the hook at this fixture even when the caller exported another path.
export HOME="$TMP/home"
mkdir -p "$HOME/.claude"
export CLAUDE_SESSION_STATE_FILE="$HOME/.claude/session-state.json"
repo="$TMP/repo"
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" checkout -q -b issue-42-widget
git -C "$repo" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
want_head=$(git -C "$repo" rev-parse --short=12 HEAD)
cat >"$HOME/.claude/session-state.json" <<'EOF'
{
  "prs": {
    "7": {
      "issue": 42,
      "reviewed_sha": "abc123def456",
      "ac_status": "3 of 4 checked",
      "gate_state": "missing CI",
      "next_command": "/wrap",
      "babysit": {"active": true, "monitor_task_id": "mon-1"}
    },
    "8": {
      "issue": 42,
      "babysit": {"active": false, "monitor_task_id": "mon-dead"}
    }
  },
  "active_agents": {
    "phase-a-1": {"issue": 42, "phase": "A", "status": "running"},
    "phase-b-9": {"issue": 42, "phase": "B", "status": "complete"}
  }
}
EOF
payload=$(jq -n --arg cwd "$repo" '{cwd:$cwd, trigger:"auto", hook_event_name:"PreCompact", custom_instructions:null}')
out=$(printf '%s' "$payload" | bash "$HOOK")
assert_labels "$out"
[[ "$out" == *"Issues: 42"* ]] || fail "issue not collected: $out"
[[ "$out" == *"PRs: 7"* ]] || fail "PR not collected"
[[ "$out" == *"Branch: issue-42-widget"* ]] || fail "branch not collected"
[[ "$out" == *"HEAD: $want_head"* ]] || fail "HEAD not collected"
[[ "$out" == *"Reviewed commit: abc123def456"* ]] || fail "reviewed commit not collected"
[[ "$out" == *"Acceptance-check status: 3 of 4 checked"* ]] || fail "AC status not collected"
[[ "$out" == *"Gate state: missing CI"* ]] || fail "gate not collected"
[[ "$out" == *"Active monitors: PR 7"* ]] || fail "monitor not collected"
[[ "$out" != *"PR 8"* ]] || fail "inactive monitor was listed: $out"
[[ "$out" == *"phase-a-1 issue 42 phase A running"* ]] || fail "sub-agent not collected"
[[ "$out" != *"phase-b-9"* ]] || fail "completed sub-agent must not be listed"
[[ "$out" == *"Next command: /wrap"* ]] || fail "next command not collected"

# A branch issue already listed after another issue is not appended again.
# join_uniq emits "42, 99"; a space-sensitive match would produce "42, 99, 99".
cat >"$HOME/.claude/session-state.json" <<'EOF'
{
  "prs": {
    "7": {"issue": 42},
    "8": {"issue": 99}
  }
}
EOF
git -C "$repo" checkout -q -b issue-99-widget
out=$(printf '%s' "$payload" | bash "$HOOK")
[[ "$out" == *"Issues: 42, 99"* ]] || fail "second issue not listed once: $out"
[[ "$out" != *"99, 99"* ]] || fail "branch issue duplicated: $out"

# The list itself is not an always-loaded rule.
if grep -q 'Standing preservation contract' "$REPO_ROOT/CLAUDE.md"; then
  fail "preservation contract was added to CLAUDE.md"
fi
if grep -R -q 'Standing preservation contract' "$REPO_ROOT/.claude/rules"; then
  fail "preservation contract was added to always-loaded rules"
fi
words=$(
  { cat "$REPO_ROOT/CLAUDE.md"; find "$REPO_ROOT/.claude/rules" -name '*.md' -exec cat {} +; } | wc -w | tr -d ' '
)
cap=$(tr -d '[:space:]' <"$REPO_ROOT/.claude/rules/.budget-soft-cap")
[[ "$words" -le "$cap" ]] || fail "rule corpus $words exceeds cap $cap"

# Large stdin is drained.
python3 -c 'import sys; sys.stdout.write("{\"trigger\":\"manual\",\"pad\":\"" + ("A"*70000) + "\"}")' \
  | bash "$HOOK" >/dev/null || fail "hook failed on large stdin"

printf '%s\n' "ok   — pre-compact-preserve.sh"
