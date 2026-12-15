#!/usr/bin/env bash
# Tests for edit-syntax-check.sh (issue #2807): the PostToolUse hook that checks
# the file an Edit/Write/MultiEdit/NotebookEdit just wrote.
#
# Covers: broken shell, broken Python (and no .pyc left behind), broken JSON, a
# clean file of each kind, a Markdown file, a shebang-only script, a relative
# path, a missing shellcheck, a shellcheck error-level finding when shellcheck is
# installed, the global-settings.json registration, and a timing sample.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
HOOK="$REPO_ROOT/.claude/hooks/edit-syntax-check.sh"

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok   — $*"; }

# A PATH with the basics but no shellcheck: symlink the tools the hook needs.
NOSC_BIN="$TMP_DIR/nosc-bin"
mkdir -p "$NOSC_BIN"
for t in bash jq perl python3 cat dirname; do
  p=$(command -v "$t" 2>/dev/null) || continue
  ln -s "$p" "$NOSC_BIN/$t"
done

# run_hook <file> [tool] [path-key] [extra-json] -> sets RC, ERR, OUT
run_hook() {
  local file="$1" tool="${2:-Write}" key="${3:-file_path}" extra="${4:-{\}}"
  local payload
  payload=$(jq -cn --arg t "$tool" --arg k "$key" --arg f "$file" --argjson x "$extra" \
    '{hook_event_name:"PostToolUse", tool_name:$t, tool_input:{($k):$f}} + $x')
  set +e
  OUT=$(printf '%s' "$payload" | "${HOOK_PATH_PREFIX[@]}" bash "$HOOK" 2>"$TMP_DIR/err")
  RC=$?
  set -e
  ERR=$(cat "$TMP_DIR/err")
}
HOOK_PATH_PREFIX=(env)

expect_silent_pass() {
  [ "$RC" -eq 0 ] || fail "$1: expected exit 0, got $RC (stderr: $ERR)"
  [ -z "$OUT" ] || fail "$1: expected no stdout, got: $OUT"
  [ -z "$ERR" ] || fail "$1: expected no stderr, got: $ERR"
  ok "$1"
}

expect_block() {
  local label="$1" file="$2" needle="$3"
  [ "$RC" -eq 2 ] || fail "$label: expected exit 2, got $RC (stderr: $ERR)"
  [ -z "$OUT" ] || fail "$label: expected no stdout, got: $OUT"
  case "$ERR" in *"$file"*) ;; *) fail "$label: stderr does not name the file: $ERR" ;; esac
  case "$ERR" in *"$needle"*) ;; *) fail "$label: stderr lacks '$needle': $ERR" ;; esac
  ok "$label"
}

# --- shell -------------------------------------------------------------------
printf '#!/bin/bash\necho "hello\nexit 0\n' > "$TMP_DIR/broken.sh"
run_hook "$TMP_DIR/broken.sh"
expect_block "broken shell (unclosed quote) blocks with the line" "$TMP_DIR/broken.sh" "line"

printf '#!/bin/bash\nset -eu\necho "hello"\n' > "$TMP_DIR/clean.sh"
run_hook "$TMP_DIR/clean.sh" Edit
expect_silent_pass "clean shell passes silently"

printf '#!/usr/bin/env bash\nif true; then\n  echo hi\n' > "$TMP_DIR/no-ext-script"
run_hook "$TMP_DIR/no-ext-script" MultiEdit
expect_block "extensionless bash script is detected by shebang" "$TMP_DIR/no-ext-script" "bash -n"

printf '#!/bin/zsh\nif [[ -o interactive ]]; then; fi\n' > "$TMP_DIR/zshrc-like"
run_hook "$TMP_DIR/zshrc-like"
expect_silent_pass "zsh script is not checked with bash"

# --- python ------------------------------------------------------------------
printf 'def f(:\n    return 1\n' > "$TMP_DIR/broken.py"
run_hook "$TMP_DIR/broken.py"
expect_block "broken Python blocks with the line" "$TMP_DIR/broken.py" "broken.py:1:"
[ ! -d "$TMP_DIR/__pycache__" ] || fail "python check left a __pycache__ behind"
ok "python check leaves no .pyc behind"

printf 'def f(x):\n    return x + 1\n' > "$TMP_DIR/clean.py"
run_hook "$TMP_DIR/clean.py" Edit
expect_silent_pass "clean Python passes silently"
[ -z "$(find "$TMP_DIR" -name '*.pyc' -print -quit)" ] || fail "a .pyc was written"
ok "no .pyc anywhere after clean compile"

printf '#!/usr/bin/env python3\nprint("x"\n' > "$TMP_DIR/pytool"
run_hook "$TMP_DIR/pytool"
expect_block "extensionless Python detected by shebang" "$TMP_DIR/pytool" "SyntaxError"

# --- json --------------------------------------------------------------------
printf '{\n  "a": 1,\n  "b": [1, 2\n}\n' > "$TMP_DIR/broken.json"
run_hook "$TMP_DIR/broken.json"
expect_block "broken JSON blocks with the line" "$TMP_DIR/broken.json" "line"

printf '{"a": 1, "b": [1, 2]}\n' > "$TMP_DIR/clean.json"
run_hook "$TMP_DIR/clean.json" Edit
expect_silent_pass "clean JSON passes silently"

printf '{"cells": [}\n' > "$TMP_DIR/nb.ipynb"
run_hook "$TMP_DIR/nb.ipynb" NotebookEdit notebook_path
expect_block "NotebookEdit notebook_path is checked as JSON" "$TMP_DIR/nb.ipynb" "jq"

printf '{\n  // comments are allowed here\n  "compilerOptions": {}\n}\n' > "$TMP_DIR/tsconfig.json"
run_hook "$TMP_DIR/tsconfig.json"
expect_silent_pass "JSON-with-comments tsconfig.json is skipped"

# --- unsupported / degenerate input -------------------------------------------
printf '# Title\n\n```bash\necho "unclosed\n```\n' > "$TMP_DIR/notes.md"
run_hook "$TMP_DIR/notes.md"
expect_silent_pass "Markdown file passes silently"

run_hook "$TMP_DIR/does-not-exist.sh"
expect_silent_pass "missing file passes silently"

set +e
OUT=$(printf 'not json' | bash "$HOOK" 2>"$TMP_DIR/err"); RC=$?
set -e
ERR=$(cat "$TMP_DIR/err")
expect_silent_pass "unreadable hook input passes silently"

mkdir -p "$TMP_DIR/proj"
cp "$TMP_DIR/broken.sh" "$TMP_DIR/proj/rel.sh"
run_hook "rel.sh" Write file_path "{\"cwd\":\"$TMP_DIR/proj\"}"
expect_block "relative path resolves against cwd" "$TMP_DIR/proj/rel.sh" "bash -n"

# --- shellcheck --------------------------------------------------------------
# Syntax-valid under bash -n, but shellcheck flags it at error severity
# (SC2105: `break` outside a loop). The second file has only warning/info findings.
printf '#!/bin/bash\nbreak\n' > "$TMP_DIR/sc-error.sh"
printf '#!/bin/bash\nfoo=$1\necho $foo\n' > "$TMP_DIR/sc-warning-only.sh"

HOOK_PATH_PREFIX=(env "PATH=$NOSC_BIN")
run_hook "$TMP_DIR/sc-error.sh"
expect_silent_pass "machine without shellcheck: bash -n alone, silent on a valid file"
run_hook "$TMP_DIR/broken.sh"
expect_block "machine without shellcheck: bash -n still blocks" "$TMP_DIR/broken.sh" "bash -n"
HOOK_PATH_PREFIX=(env)

if command -v shellcheck >/dev/null 2>&1; then
  run_hook "$TMP_DIR/sc-error.sh"
  expect_block "shellcheck error-severity finding blocks" "$TMP_DIR/sc-error.sh" "shellcheck"
  run_hook "$TMP_DIR/sc-warning-only.sh"
  expect_silent_pass "shellcheck warning/info findings stay silent"
else
  echo "skip — shellcheck not installed; error-severity leg not exercised"
fi

# --- registration ------------------------------------------------------------
reg=$(jq -r '
  .hooks.PostToolUse[]
  | select(.matcher == "Edit|Write|MultiEdit|NotebookEdit")
  | .hooks[] | select(.command | endswith("/.claude/hooks/edit-syntax-check.sh"))
  | .timeout' "$REPO_ROOT/global-settings.json")
[ -n "$reg" ] || fail "edit-syntax-check.sh is not registered under PostToolUse Edit|Write|MultiEdit|NotebookEdit"
ok "registered in global-settings.json (timeout ${reg}s)"
[ -x "$HOOK" ] || fail "hook is not executable"
ok "hook is executable"

# --- timing ------------------------------------------------------------------
# 50 ten-line functions plus a dispatcher: shaped like the repo's helpers.
{
  echo '#!/bin/bash'
  echo 'set -euo pipefail'
  i=0
  while [ "$i" -lt 50 ]; do
    cat <<FN
helper_$i() {
  local name="\$1" count=0
  if [ -z "\$name" ]; then
    echo "helper_$i: missing name" >&2
    return 1
  fi
  for item in "\$@"; do count=\$((count + 1)); done
  printf '%s %s\\n' "\$name" "\$count"
  return 0
}
FN
    i=$((i + 1))
  done
  echo 'case "${1:-}" in'
  echo '  *) helper_0 "${1:-x}" ;;'
  echo 'esac'
} > "$TMP_DIR/big.sh"
lines=$(wc -l < "$TMP_DIR/big.sh" | tr -d ' ')
start=$(python3 -c 'import time; print(int(time.time()*1000))')
run_hook "$TMP_DIR/big.sh"
end=$(python3 -c 'import time; print(int(time.time()*1000))')
[ "$RC" -eq 0 ] || fail "500-line clean script did not pass: $ERR"
echo "info — ${lines}-line script checked in $((end - start)) ms (shellcheck: $(command -v shellcheck >/dev/null 2>&1 && echo yes || echo no))"
ok "500-line script passes"

echo "All edit-syntax-check tests passed."
