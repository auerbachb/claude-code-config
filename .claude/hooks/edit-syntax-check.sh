#!/bin/bash
# PostToolUse hook (Edit|Write|MultiEdit|NotebookEdit): check the file that was
# just written, so a syntax error is caught in the same turn instead of minutes
# later in CI (issue #2807).
#
#   shell  (.sh/.bash, or a sh/bash shebang) -> bash -n, then shellcheck -x at
#          error severity when shellcheck is installed
#   python (.py/.pyw, or a python shebang)   -> compile() in memory, no .pyc
#   json   (.json/.ipynb)                    -> jq empty, else python3 json
#
# Exit 2 with the file, line and checker output on stderr when the file no
# longer parses: for PostToolUse, exit 2 is what feeds stderr back to Claude
# (exit 1 never reaches the model). Everything else exits 0 silently: a clean
# file, an unsupported type, a missing checker, a checker that timed out, or
# input this hook cannot read. The hook never blocks on its own failure.
#
# Portable to bash 3.2 and Python 3.9 (macOS system versions). Each checker is
# bounded by EDIT_SYNTAX_CHECK_TIMEOUT seconds (default 5) via perl's alarm,
# because macOS ships no timeout(1).

set -u

input=$(cat 2>/dev/null) || exit 0
command -v jq >/dev/null 2>&1 || exit 0

file=$(printf '%s' "$input" | jq -r '
  (.tool_input.file_path // .tool_input.notebook_path // empty)
  | select(type == "string")' 2>/dev/null) || exit 0
[ -n "$file" ] || exit 0

# Relative paths resolve against the session cwd when the payload carries one.
case "$file" in
  /*) ;;
  *)
    cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
    [ -n "$cwd" ] && file="$cwd/$file"
    ;;
esac
[ -f "$file" ] && [ -r "$file" ] || exit 0

TIMEOUT="${EDIT_SYNTAX_CHECK_TIMEOUT:-5}"
case "$TIMEOUT" in ''|*[!0-9]*) TIMEOUT=5 ;; esac

# Run "$@" under an alarm. Without perl, run unbounded rather than skip.
bounded() {
  if command -v perl >/dev/null 2>&1; then
    perl -e 'alarm shift; exec @ARGV or exit 127' "$TIMEOUT" "$@"
  else
    "$@"
  fi
}

base=${file##*/}
kind=""
case "$base" in
  *.sh|*.bash) kind=shell ;;
  *.py|*.pyw) kind=python ;;
  *.ipynb) kind=json ;;
  # JSON-with-comments files that are conventionally .json: not strict JSON.
  tsconfig*.json|jsconfig*.json|devcontainer.json|.devcontainer.json) exit 0 ;;
  *.json)
    case "$file" in */.vscode/*) exit 0 ;; esac
    kind=json
    ;;
  *.*) exit 0 ;;
esac

# No telling extension: decide by shebang.
if [ -z "$kind" ]; then
  IFS= read -r first < "$file" 2>/dev/null || first=""
  case "$first" in
    '#!'*python*) kind=python ;;
    '#!'*zsh*|'#!'*fish*|'#!'*ksh*) exit 0 ;;
    '#!/bin/sh'|'#!/bin/sh '*|'#!/usr/bin/env sh'|'#!/usr/bin/env sh '*|'#!'*bash*) kind=shell ;;
    *) exit 0 ;;
  esac
fi

report() {
  # $1 checker label, $2 checker output
  {
    printf 'edit-syntax-check: %s no longer passes %s.\n' "$file" "$1"
    printf '%s\n' "$2"
    printf 'Fix the file now, before moving on (never add a suppression comment).\n'
  } >&2
  exit 2
}

# Exit statuses from an alarm (142 = 128+SIGALRM) or a missing binary (126/127)
# mean the checker could not run: pass silently.
unavailable() {
  case "$1" in 126|127|142) return 0 ;; esac
  return 1
}

case "$kind" in
  shell)
    out=$(bounded bash -n "$file" 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && ! unavailable "$rc"; then
      report "bash -n" "$out"
    fi
    if command -v shellcheck >/dev/null 2>&1; then
      dir=${file%/*}
      [ "$dir" = "$file" ] && dir=.
      out=$(cd "$dir" 2>/dev/null && bounded shellcheck -x -S error -f gcc "$file" 2>&1); rc=$?
      # Exit 1 means findings; any other non-zero is the checker's own failure.
      if [ "$rc" -eq 1 ] && [ -n "$out" ]; then
        report "shellcheck -x -S error" "$out"
      fi
    fi
    ;;
  python)
    command -v python3 >/dev/null 2>&1 || exit 0
    out=$(bounded python3 -I -c '
import sys
p = sys.argv[1]
try:
    with open(p, "rb") as f:
        src = f.read()
    compile(src, p, "exec", dont_inherit=True)
except SyntaxError as e:
    line = (e.text or "").rstrip("\n")
    print("%s:%s:%s: %s: %s" % (e.filename or p, e.lineno, e.offset, type(e).__name__, e.msg))
    if line:
        print("    " + line.strip())
    sys.exit(1)
except (ValueError, UnicodeDecodeError) as e:
    print("%s: %s: %s" % (p, type(e).__name__, e))
    sys.exit(1)
except Exception:
    sys.exit(3)
' "$file" 2>&1); rc=$?
    if [ "$rc" -eq 1 ]; then
      report "a Python compile check" "$out"
    fi
    ;;
  json)
    out=$(bounded jq empty "$file" 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && ! unavailable "$rc"; then
      report "a JSON parse check (jq)" "$file: $out"
    fi
    ;;
esac

exit 0
