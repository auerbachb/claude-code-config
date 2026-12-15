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
# because macOS ships no timeout(1); timeout/gtimeout are the fallbacks, and with
# no bounded runner at all the hook passes silently rather than run unbounded.
# The payload is read with jq, or with python3 when jq is missing.
#
# Skipped on purpose: zsh/fish/ksh scripts (bash -n would misread them) and
# JSON-with-comments files named .json (tsconfig*.json, jsconfig*.json,
# devcontainer.json, anything under .vscode/).

set -u

input=$(cat 2>/dev/null) || exit 0

HAVE_JQ=0; command -v jq >/dev/null 2>&1 && HAVE_JQ=1
HAVE_PY=0; command -v python3 >/dev/null 2>&1 && HAVE_PY=1

# Print "<path>\n<cwd>" from the hook payload; empty on any parse failure.
read_payload() {
  if [ "$HAVE_JQ" -eq 1 ]; then
    printf '%s' "$input" | jq -r '
      ((.tool_input.file_path // .tool_input.notebook_path // "")
        | if type == "string" then . else "" end),
      ((.cwd // "") | if type == "string" then . else "" end)' 2>/dev/null
  elif [ "$HAVE_PY" -eq 1 ]; then
    printf '%s' "$input" | python3 -I -c '
import json, sys
try:
    d = json.load(sys.stdin)
    ti = d.get("tool_input") or {}
    f = ti.get("file_path") or ti.get("notebook_path") or ""
    c = d.get("cwd") or ""
    print(f if isinstance(f, str) else "")
    print(c if isinstance(c, str) else "")
except Exception:
    pass
' 2>/dev/null
  fi
}

payload=$(read_payload) || exit 0
file=$(printf '%s\n' "$payload" | sed -n 1p)
cwd=$(printf '%s\n' "$payload" | sed -n 2p)
[ -n "$file" ] || exit 0

# Make the path absolute: against the payload cwd, else this process's cwd.
case "$file" in
  /*) ;;
  *)
    if [ -n "$cwd" ]; then file="$cwd/$file"; else file="$PWD/$file"; fi
    ;;
esac
[ -f "$file" ] && [ -r "$file" ] || exit 0

TIMEOUT="${EDIT_SYNTAX_CHECK_TIMEOUT:-5}"
case "$TIMEOUT" in ''|*[!0-9]*) TIMEOUT=5 ;; esac

# Run "$@" bounded by $TIMEOUT. With no bounded runner, report "unavailable" (127).
bounded() {
  if command -v perl >/dev/null 2>&1; then
    perl -e 'alarm shift; exec @ARGV or exit 127' "$TIMEOUT" "$@"
  elif command -v timeout >/dev/null 2>&1; then
    timeout "$TIMEOUT" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout "$TIMEOUT" "$@"
  else
    return 127
  fi
}

base=${file##*/}
stem=${base#.}   # a leading dot marks a dotfile, not an extension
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
  *)
    case "$stem" in *.*) exit 0 ;; esac
    ;;
esac

# The shebang overrides or decides the kind for shell-like files.
if [ "$kind" != "json" ] && [ "$kind" != "python" ]; then
  IFS= read -r first < "$file" 2>/dev/null || first=""
  case "$first" in
    '#!'*python*) [ -z "$kind" ] && kind=python ;;
    '#!'*zsh*|'#!'*fish*|'#!'*ksh*) exit 0 ;;
    '#!/bin/sh'|'#!/bin/sh '*|'#!/usr/bin/env sh'|'#!/usr/bin/env sh '*|'#!'*bash*) kind=shell ;;
    *) [ -z "$kind" ] && exit 0 ;;
  esac
fi
[ -n "$kind" ] || exit 0

report() {
  # $1 checker label, $2 checker output
  {
    printf 'edit-syntax-check: %s no longer passes %s.\n' "$file" "$1"
    printf '%s\n' "$2"
    printf 'Fix the file now, before moving on (never add a suppression comment).\n'
  } >&2
  exit 2
}

# Exit statuses from a timeout (142 = 128+SIGALRM from perl, 124 from timeout(1))
# or a missing binary or runner (126/127) mean the checker could not run: pass
# silently.
unavailable() {
  case "$1" in 124|126|127|142) return 0 ;; esac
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
    [ "$HAVE_PY" -eq 1 ] || exit 0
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
    # Exactly one JSON value: jq accepts streams and empty files, so count.
    if [ "$HAVE_JQ" -eq 1 ]; then
      out=$(bounded jq -n 'reduce inputs as $v (0; . + 1)' "$file" 2>&1); rc=$?
      if [ "$rc" -ne 0 ] && ! unavailable "$rc"; then
        report "a JSON parse check (jq)" "$file: $out"
      elif [ "$rc" -eq 0 ] && [ "$out" != "1" ]; then
        report "a JSON parse check (jq)" "$file: expected exactly one JSON value, found $out"
      fi
    elif [ "$HAVE_PY" -eq 1 ]; then
      out=$(bounded python3 -I -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        json.load(f)
except ValueError as e:
    print("%s: %s" % (sys.argv[1], e))
    sys.exit(1)
except Exception:
    sys.exit(3)
' "$file" 2>&1); rc=$?
      if [ "$rc" -eq 1 ]; then
        report "a JSON parse check (python3)" "$out"
      fi
    fi
    ;;
esac

exit 0
