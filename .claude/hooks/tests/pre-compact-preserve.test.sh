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

# Value of one PRESERVE line. Assertions on state facts read these slots, never
# the whole output: HEAD, branch and any echoed path vary per run and can hold
# any digit run by chance (issue #2670).
slot() { printf '%s\n' "$out" | sed -n "s/^$1: //p" | head -n 1; }
# Every state-derived slot, one per line (excludes Branch, HEAD, Trigger).
state_slots() {
  local l
  for l in "Issues" "PRs" "Reviewed commit" "Acceptance-check status" "Gate state" \
           "Active monitors" "Active sub-agents" "Next command"; do
    printf '%s: %s\n' "$l" "$(slot "$l")"
  done
}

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
out=$(printf '%s' 'not-json' | bash "$HOOK") || fail "malformed stdin must exit 0"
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
git -C "$repo" remote add origin git@github.com:Acme/Widget.git
# Two repos in one state file: only the cwd origin's repo may be read
# (handoff-files.md "Read scope"). Mixed-case origin still maps to the
# lowercase key session-state.sh uses.
cat >"$HOME/.claude/session-state.json" <<'EOF'
{
  "repos": {
    "acme/widget": {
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
      }
    },
    "other/thing": {
      "prs": {
        "55": {
          "issue": 900,
          "reviewed_sha": "fff000fff000",
          "ac_status": "other-ac",
          "gate_state": "other-gate",
          "next_command": "/other-next",
          "babysit": {"active": true, "monitor_task_id": "mon-other"}
        }
      }
    }
  },
  "prs": {
    "66": {"issue": 901, "owner_repo": "other/thing"},
    "67": {"issue": 902}
  },
  "active_agents": {
    "phase-a-1": {"issue": 42, "pr": 7, "phase": "A", "status": "running"},
    "phase-b-9": {"issue": 42, "phase": "B", "status": "complete", "owner_repo": "acme/widget"},
    "phase-a-stamped": {"issue": 43, "phase": "A", "owner_repo": "Acme/Widget"},
    "phase-a-other": {"issue": 900, "phase": "A", "owner_repo": "other/thing"},
    "phase-a-otherpr": {"issue": 900, "pr": 55, "phase": "B"},
    "phase-a-nopr": {"issue": 777, "phase": "A"}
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
[[ "$(slot 'Active monitors')" == "PR 7" ]] || fail "inactive monitor was listed: $out"
[[ "$out" == *"phase-a-1 issue 42 phase A running"* ]] || fail "sub-agent not collected"
[[ "$(slot 'Active sub-agents')" != *"phase-b-9"* ]] || fail "completed sub-agent must not be listed"
[[ "$out" == *"Next command: /wrap"* ]] || fail "next command not collected"
[[ "$out" == *"phase-a-stamped issue 43 phase A"* ]] || fail "repo-stamped sub-agent not collected: $out"
state=$(state_slots)
[[ "$(slot 'Issues')" == "42" ]] || fail "issue slot is not exactly this repo's issues: $out"
[[ "$(slot 'PRs')" == "7, 8" ]] || fail "PR slot is not exactly this repo's PRs: $out"
for leak in 900 901 902 55 66 67 fff000fff000 other-ac other-gate /other-next phase-a-other phase-a-otherpr phase-a-nopr 777; do
  [[ "$state" != *"$leak"* ]] || fail "other repo's or unattributable state leaked ($leak): $out"
done

# Legacy agents carry .repo instead of .owner_repo (issue #2663). The tag is
# trimmed and compared lowercase. .owner_repo wins when both are set. A foreign
# .repo is dropped even when its PR number is tracked only here. A blank tag
# falls through to that PR rule. A terminal .repo agent stays out.
cat >"$HOME/.claude/session-state.json" <<'EOF'
{
  "repos": {
    "acme/widget": {
      "prs": {
        "7": {"issue": 42}
      }
    },
    "other/thing": {
      "prs": {}
    }
  },
  "active_agents": {
    "legacy-repo": {"issue": 42, "phase": "A", "status": "running", "repo": "  Acme/Widget  "},
    "legacy-done": {"issue": 42, "phase": "A", "status": "complete", "repo": "acme/widget"},
    "legacy-other": {"issue": 42, "pr": 7, "phase": "B", "status": "running", "repo": "Other/Thing"},
    "owner-wins": {"issue": 42, "pr": 7, "phase": "A", "status": "running", "owner_repo": "other/thing", "repo": "acme/widget"},
    "owner-ours": {"issue": 44, "phase": "C", "status": "running", "owner_repo": "acme/widget", "repo": "Other/Thing"},
    "blank-repo": {"issue": 42, "pr": 7, "phase": "A", "status": "running", "repo": "   "}
  }
}
EOF
out=$(printf '%s' "$payload" | bash "$HOOK")
agents=$(slot "Active sub-agents")
[[ "$agents" == *"legacy-repo issue 42 phase A running"* ]] || fail "legacy .repo agent missing: $agents"
[[ "$agents" == *"owner-ours issue 44 phase C running"* ]] || fail "owner_repo lost to a conflicting .repo: $agents"
[[ "$agents" == *"blank-repo issue 42 phase A running"* ]] || fail "blank .repo did not fall through to the PR: $agents"
[[ "$agents" != *"legacy-done"* ]] || fail "completed .repo agent was listed: $agents"
[[ "$agents" != *"legacy-other"* ]] || fail "foreign .repo was kept because its PR is local: $agents"
[[ "$agents" != *"owner-wins"* ]] || fail ".repo was preferred over .owner_repo: $agents"

# No resolvable origin: no state is read, every state slot is unknown.
norepo="$TMP/norepo"
mkdir -p "$norepo"
git -C "$norepo" init -q
git -C "$norepo" checkout -q -b issue-5-x
git -C "$norepo" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
nopayload=$(jq -n --arg cwd "$norepo" '{cwd:$cwd, trigger:"manual"}')
out=$(printf '%s' "$nopayload" | bash "$HOOK")
assert_labels "$out"
[[ "$out" == *"PRs: unknown"* ]] || fail "unresolvable repo must print PRs unknown: $out"
[[ "$out" == *"Active sub-agents: unknown"* ]] || fail "unresolvable repo must print agents unknown: $out"
[[ "$out" == *"Issues: 5"* ]] || fail "branch issue still collected without origin: $out"
[[ "$(slot 'Issues')" == "5" ]] || fail "state read without a resolvable repo: $out"
for name in "Reviewed commit" "Acceptance-check status" "Gate state" "Active monitors" "Next command"; do
  [[ "$(slot "$name")" == "unknown" ]] || fail "state read without a resolvable repo ($name): $out"
done

# Readable state with no record: monitors and sub-agents are unknown, not none.
printf '%s' '{"repos":{"acme/widget":{"prs":{}}}}' >"$HOME/.claude/session-state.json"
out=$(printf '%s' "$payload" | bash "$HOOK")
[[ "$out" == *"Active monitors: unknown"* ]] || fail "empty monitors must print unknown: $out"
[[ "$out" == *"Active sub-agents: unknown"* ]] || fail "empty sub-agents must print unknown: $out"
[[ "$out" != *": none"* ]] || fail "hook asserted none without knowing: $out"

# A branch issue already listed after another issue is not appended again.
# join_uniq emits "42, 99"; a space-sensitive match would produce "42, 99, 99".
cat >"$HOME/.claude/session-state.json" <<'EOF'
{
  "repos": {
    "acme/widget": {
      "prs": {
        "7": {"issue": 42},
        "8": {"issue": 99}
      }
    }
  }
}
EOF
git -C "$repo" checkout -q -b issue-99-widget
out=$(printf '%s' "$payload" | bash "$HOOK")
[[ "$(slot 'Issues')" == "42, 99" ]] || fail "second issue not listed once: $out"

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
