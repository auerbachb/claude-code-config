#!/usr/bin/env bash
# post-merge-pull.sh records the merged issue for the thread boundary
# (issue #2605) without changing its warning output.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
HOOK="$REPO_ROOT/.claude/hooks/post-merge-pull.sh"
BOUNDARY="$REPO_ROOT/.claude/scripts/thread-boundary.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export THREAD_BOUNDARY_DIR="$TMP/state"
export GIT_TERMINAL_PROMPT=0
mkdir -p "$HOME/.claude" "$THREAD_BOUNDARY_DIR"
unset CLAUDE_SESSION_ID || true

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

BIN="$TMP/bin"
mkdir -p "$BIN"
cat >"$BIN/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "pr" && "$2" == "view" && "$3" == "77" ]]; then
  printf '%s\n' 'MERGED'
  exit 0
fi
printf '%s\n' 'OPEN'
exit 0
EOF
chmod +x "$BIN/gh"
export PATH="$BIN:$PATH"

repo="$TMP/repo"
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" checkout -q -b issue-2605-widget
git -C "$repo" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
git -C "$repo" remote add origin "$TMP/no-such-origin.git"

payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge 77 --squash" '{
  cwd: $cwd,
  session_id: "merge-session",
  tool_input: {command: $cmd},
  tool_response: {exitCode: 0}
}')
out=$(printf '%s' "$payload" | bash "$HOOK")
status=$?
[[ "$status" -eq 0 ]] || fail "hook exit $status"
printf '%s' "$out" | jq -e '.hookSpecificOutput.additionalContext | test("POST-MERGE")' >/dev/null \
  || fail "merge warning JSON missing: $out"

state="$THREAD_BOUNDARY_DIR/merge-session.json"
[[ -f "$state" ]] || fail "merge was not recorded"
jq -e '.last_merged_issue == 2605 and .last_merged_pr == 77' "$state" >/dev/null \
  || fail "recorded state mismatch: $(cat "$state")"

# The recorded issue can produce the one close hint.
line=$("$BOUNDARY" close-hint --session merge-session --in-flight 0)
[[ "$line" == "Safe to close this thread — nothing else is in flight." ]] || fail "hint after recorded merge: $line"

# A failed merge records nothing.
rm -f "$state"
payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge 77 --squash" '{
  cwd: $cwd,
  session_id: "merge-session",
  tool_input: {command: $cmd},
  tool_response: {exitCode: 1}
}')
printf '%s' "$payload" | bash "$HOOK" >/dev/null
[[ ! -f "$state" ]] || fail "failed merge was recorded"

# The payload session_id wins over a different environment id, matching
# fresh-thread-nudge.sh. Otherwise the merge and the advisory use two files.
export CLAUDE_SESSION_ID="env-session"
payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge 77 --squash" '{
  cwd: $cwd,
  session_id: "payload-session",
  tool_input: {command: $cmd},
  tool_response: {exitCode: 0}
}')
printf '%s' "$payload" | bash "$HOOK" >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/payload-session.json" ]] || fail "payload session was not recorded"
[[ ! -f "$THREAD_BOUNDARY_DIR/env-session.json" ]] || fail "environment session was recorded instead"
unset CLAUDE_SESSION_ID

# A command that exits 0 without a merged pull request records nothing.
payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge 88 --squash || true" '{
  cwd: $cwd,
  session_id: "unmerged-session",
  tool_input: {command: $cmd},
  tool_response: {exitCode: 0}
}')
printf '%s' "$payload" | bash "$HOOK" >/dev/null
[[ ! -f "$THREAD_BOUNDARY_DIR/unmerged-session.json" ]] || fail "unmerged pull request was recorded"

printf '%s\n' "ok   — post-merge thread boundary"
