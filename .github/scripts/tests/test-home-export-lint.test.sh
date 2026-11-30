#!/usr/bin/env bash
# Unit tests for test-home-export-lint.sh (issue #2537).
# covers: .github/scripts/test-home-export-lint.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
LINT="$REPO_ROOT/.github/scripts/test-home-export-lint.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# This file embeds the real script path inside fixtures. Assign HOME so the
# lint, reading this suite, does not treat the fixture text as a live call
# against the operator's state file.
export HOME="$TMP/home"
mkdir -p "$HOME/.claude"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   — $*"; }

# fixture <name> <body...> — a git checkout whose only tracked file is sample.test.sh
fixture() {
  local name="$1"
  shift
  local d="$TMP/$name"
  mkdir -p "$d"
  printf '%s\n' "$@" > "$d/sample.test.sh"
  git -C "$d" init -q
  git -C "$d" add -A
  printf '%s' "$d"
}

bash "$LINT" >/dev/null || fail "the repository's own suites do not pass"
ok "the repository's suites that name the scripts assign HOME"

d="$(fixture bare \
  'GATE="$ROOT/.claude/scripts/execution-pause.sh"' \
  'export CLAUDE_SESSION_STATE_FILE="$TMP/state.json"' \
  '"$GATE" --status')"
bash "$LINT" --root "$d" >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "a suite that only sets CLAUDE_SESSION_STATE_FILE passed"
ok "CLAUDE_SESSION_STATE_FILE does not count as a HOME redirect"

d="$(fixture covered \
  'export HOME="$TMP/home"' \
  'GATE="$ROOT/.claude/scripts/execution-pause.sh"' \
  '"$GATE" --status')"
bash "$LINT" --root "$d" >/dev/null || fail "export HOME was reported"
ok "export HOME covers a suite"

d="$(fixture assigned \
  'HOME="$TMP/home"' \
  'STATE="$ROOT/.claude/scripts/session-state.sh"' \
  '"$STATE" --get .repos')"
bash "$LINT" --root "$d" >/dev/null || fail "a HOME= prefix assignment was reported"
ok "a HOME= assignment covers a suite"

d="$(fixture comment \
  '# .claude/scripts/session-state.sh is mentioned only here')"
bash "$LINT" --root "$d" >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "a comment-only mention counted as a call"
ok "a comment is not a call, and an empty scan fails"

d="$(fixture quoted \
  "echo 'see .claude/scripts/session-state.sh'")"
out="$(bash "$LINT" --root "$d" 2>&1)" || rc=$?
rc=${rc:-0}
[[ "$rc" -eq 1 ]] || fail "a single-quoted mention counted as a call (rc=$rc)"
grep -q 'the check did not run' <<<"$out" || fail "a single-quoted mention was not treated as an empty scan"
ok "a single-quoted mention is not a call"

d="$(fixture echoed \
  'echo "HOME=/tmp/not-a-home"' \
  'GATE="$ROOT/.claude/scripts/execution-pause.sh"')"
bash "$LINT" --root "$d" >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "echo HOME= was treated as an assignment"
ok "echo HOME= does not assign HOME"

d="$(fixture bareexport \
  'export HOME' \
  'GATE="$ROOT/.claude/scripts/execution-pause.sh"')"
bash "$LINT" --root "$d" >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "export HOME with no value was treated as an assignment"
ok "export HOME with no value does not assign HOME"

d="$(fixture heredoc \
  "python3 - <<'PY'" \
  'STATE = ROOT / ".claude/scripts/session-state.sh"' \
  'PY')"
bash "$LINT" --root "$d" >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "a heredoc body that names the script without HOME passed"
ok "a heredoc body is scanned"

echo "all test-home-export-lint tests passed"
