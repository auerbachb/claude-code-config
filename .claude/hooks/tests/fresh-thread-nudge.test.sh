#!/usr/bin/env bash
# fresh-thread-nudge.sh — one advisory, then silence; orchestration prints nothing
# (issue #2605).
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
HOOK="$REPO_ROOT/.claude/hooks/fresh-thread-nudge.sh"
BOUNDARY="$REPO_ROOT/.claude/scripts/thread-boundary.sh"
SETTINGS="$REPO_ROOT/global-settings.json"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export THREAD_BOUNDARY_DIR="$TMP/state"
mkdir -p "$HOME/.claude" "$THREAD_BOUNDARY_DIR"
unset CLAUDE_SESSION_ID || true

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

python3 - "$SETTINGS" <<'PY' || fail "fresh-thread-nudge.sh not on UserPromptSubmit"
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
found = False
for group in data.get("hooks", {}).get("UserPromptSubmit", []):
    for hook in group.get("hooks", []):
        if hook.get("command", "").endswith("fresh-thread-nudge.sh"):
            found = hook.get("timeout") == 5
sys.exit(0 if found else 1)
PY

prompt() {
  local text="$1" sid="$2"
  jq -n --arg p "$text" --arg s "$sid" '{prompt:$p, session_id:$s, hook_event_name:"UserPromptSubmit"}' | bash "$HOOK"
}

ctx() { jq -r '.hookSpecificOutput.additionalContext // empty'; }

sid="coding-1"
# Nothing merged yet: no notice.
out=$(prompt "implement issue #11" "$sid")
[[ "$out" == "{}" ]] || fail "advisory before a merge: $out"

"$BOUNDARY" note-merge --session "$sid" --issue 10 --pr 2 >/dev/null
out=$(prompt "implement issue #11" "$sid")
notice=$(printf '%s' "$out" | ctx)
[[ "$notice" == *"A fresh thread would be cheaper — issue #10 already merged. Continuing here."* ]] || fail "missing advisory: $notice"
[[ "$notice" == *"Do not ask, do not block"* ]] || fail "advisory must not block"
[[ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.hookEventName')" == "UserPromptSubmit" ]] || fail "wrong event name"

out=$(prompt "implement issue #12" "$sid")
[[ "$out" == "{}" ]] || fail "advisory repeated: $out"

# A negation is not a new start, and it must not consume the one advisory.
sid="coding-neg"
"$BOUNDARY" note-merge --session "$sid" --issue 10 >/dev/null
out=$(prompt "Do not start issue #11; continue reviewing issue #10" "$sid")
[[ "$out" == "{}" ]] || fail "negated start advised: $out"
out=$(prompt "start issue #11" "$sid")
notice=$(printf '%s' "$out" | ctx)
[[ "$notice" == *"A fresh thread would be cheaper"* ]] || fail "affirmative start missed: $notice"

# Same issue is not a new start.
sid="coding-2"
"$BOUNDARY" note-merge --session "$sid" --issue 10 >/dev/null
out=$(prompt "implement issue #10" "$sid")
[[ "$out" == "{}" ]] || fail "same issue advised: $out"

# /pm marks the thread and prints nothing, including a later plain start.
sid="pm-1"
"$BOUNDARY" note-merge --session "$sid" --issue 10 --pr 5 >/dev/null
out=$(prompt "/pm implement issue #11" "$sid")
[[ "$out" == "{}" ]] || fail "/pm prompt printed a notice: $out"
out=$(prompt "implement issue #11" "$sid")
[[ "$out" == "{}" ]] || fail "later prompt in a /pm thread printed a notice: $out"

sid="sub-1"
"$BOUNDARY" note-merge --session "$sid" --issue 10 >/dev/null
out=$(prompt $'<command-name>/subagent</command-name>\n#11' "$sid")
[[ "$out" == "{}" ]] || fail "/subagent prompt printed a notice: $out"
out=$(prompt "work on #11" "$sid")
[[ "$out" == "{}" ]] || fail "later prompt in a /subagent thread printed a notice: $out"

# /start-issue with a description is new work.
sid="coding-3"
"$BOUNDARY" note-merge --session "$sid" --issue 4 >/dev/null
out=$(prompt "/start-issue \"Add a toggle\"" "$sid")
notice=$(printf '%s' "$out" | ctx)
[[ "$notice" == *"issue #4 already merged"* ]] || fail "start-issue description did not advise: $notice"

# A mention that is not a start does not advise.
sid="coding-4"
"$BOUNDARY" note-merge --session "$sid" --issue 4 >/dev/null
out=$(prompt "the notes for issue #9 are in the doc" "$sid")
[[ "$out" == "{}" ]] || fail "casual mention advised: $out"

# Expanded /start-issue (issue #2663). The <command-args> wrapper is not a
# description. Issue 10 is the one that merged, so the wrapped number advises
# the same issue (no notice) and leaves the one advisory for a later issue.
sid="coding-expanded"
"$BOUNDARY" note-merge --session "$sid" --issue 10 >/dev/null
out=$(prompt $'<command-message>start-issue</command-message>\n<command-name>/start-issue</command-name>\n<command-args>\n10\n</command-args>' "$sid")
[[ "$out" == "{}" ]] || fail "expanded start-issue 10 must advise the same issue, not new work: $out"
out=$(prompt $'<command-name>/start-issue</command-name>\n<command-args>#11</command-args>' "$sid")
notice=$(printf '%s' "$out" | ctx)
[[ "$notice" == *"A fresh thread would be cheaper — issue #10 already merged. Continuing here."* ]] || fail "expanded start-issue #11 missed the advisory: $notice"
out=$(prompt $'<command-name>/start-issue</command-name>\n<command-args>12</command-args>' "$sid")
[[ "$out" == "{}" ]] || fail "expanded advisory repeated: $out"

# An empty wrapper is not new work, so the advisory is still available.
sid="coding-empty-wrap"
"$BOUNDARY" note-merge --session "$sid" --issue 10 >/dev/null
out=$(prompt $'<command-name>/start-issue</command-name>\n<command-args></command-args>' "$sid")
[[ "$out" == "{}" ]] || fail "empty command-args must not be new work: $out"
out=$(prompt $'<command-name>/start-issue</command-name>\n<command-args>Add a toggle</command-args>' "$sid")
notice=$(printf '%s' "$out" | ctx)
[[ "$notice" == *"issue #10 already merged"* ]] || fail "wrapped description did not advise: $notice"

# Exit 0 on empty input.
out=$(printf '%s' '{}' | bash "$HOOK")
[[ $? -eq 0 && "$out" == "{}" ]] || fail "empty payload must exit 0 with {}"

printf '%s\n' "ok   — fresh-thread-nudge.sh"
