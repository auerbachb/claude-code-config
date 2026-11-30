#!/usr/bin/env bash
# test-home-export-lint: a *.test.sh that names the real session-state.sh or
# execution-pause.sh must assign HOME (issue #2537).
#
# === The defect this exists to prevent ===
#
# session-state.sh and execution-pause.sh both resolve state as
# $HOME/.claude/session-state.json. Neither reads CLAUDE_SESSION_STATE_FILE.
# execution-pause-proof.test.sh exported that unused variable and left HOME
# alone, so a local run wrote owner/repo pause records into the operator's
# real session-state file and took its lock. The marker directory was
# redirected, so the live pause gate stayed clear while the state file did not.
#
# === What is checked ===
#
# Every tracked *.test.sh. A file is in scope when a line that is not a
# comment, and not inside a single-quoted literal, names
# .claude/scripts/session-state.sh or .claude/scripts/execution-pause.sh.
# Heredoc bodies count: several suites invoke those scripts from a Python
# program embedded in the test. It is covered when such a line also assigns
# HOME (`export HOME=…`, a bare `HOME=…`, or `export HOME`). HOME is already
# an exported variable, so an assignment redirects every child the same way
# `export HOME=` does, including a prefix assignment on the call itself.
# CLAUDE_SESSION_STATE_FILE does not count.
#
# === Vacuity canary ===
#
# If discovery finds no *.test.sh, or none of them name either script, the
# lint fails. A renamed path or a broken matcher must not pass green.
#
# Lint contract: exit 0 on pass / 1 on findings or a silent scan / 2 on usage.
# Optional `--root DIR` scans another git checkout (the lint's own fixtures).
# Runnable from anywhere.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [[ "${1:-}" == --root ]]; then
  [[ -n "${2:-}" && -d "${2}" ]] || {
    echo "test-home-export-lint: --root requires a directory" >&2
    exit 2
  }
  ROOT="$2"
  shift 2
fi
if [[ $# -gt 0 ]]; then
  echo "test-home-export-lint: unknown argument: $1" >&2
  exit 2
fi
cd "$ROOT" || { echo "test-home-export-lint: cannot enter $ROOT" >&2; exit 1; }

# One file per awk invocation. nawk on the macOS runners has no ENDFILE, so
# each file's result is the END block of a single-file program. The program
# is POSIX awk: no gensub, no capture arrays.
SCAN_AWK="$(mktemp "${TMPDIR:-/tmp}/test-home-export-lint.XXXXXX")"
cleanup() { rm -f "$SCAN_AWK"; }
trap cleanup EXIT
cat > "$SCAN_AWK" << 'AWK'
function strip(line,    i, n, c, out, sq, dq, sqch) {
  sqch = sprintf("%c", 39)
  n = length(line)
  out = ""
  sq = 0
  dq = 0
  for (i = 1; i <= n; i++) {
    c = substr(line, i, 1)
    if (sq) {
      if (c == sqch) sq = 0
      continue
    }
    if (dq) {
      if (c == "\\") {
        out = out c
        if (i < n) { i++; out = out substr(line, i, 1) }
        continue
      }
      if (c == "\"") dq = 0
      out = out c
      continue
    }
    if (c == sqch) { sq = 1; continue }
    if (c == "\"") { dq = 1; out = out c; continue }
    if (c == "#") break
    out = out c
  }
  return out
}
function names_script(s) {
  return index(s, ".claude/scripts/session-state.sh") || index(s, ".claude/scripts/execution-pause.sh")
}
function assigns_home(s,    i, n, c) {
  n = length(s)
  for (i = 1; i <= n - 4; i++) {
    if (substr(s, i, 5) != "HOME=") continue
    if (i == 1) return 1
    c = substr(s, i - 1, 1)
    if (c !~ /[A-Za-z0-9_]/) return 1
  }
  # `export HOME` with no "=", as its own word.
  if (match(s, /(^|[^A-Za-z0-9_])export[ \t]+HOME([^A-Za-z0-9_=]|$)/)) return 1
  return 0
}
BEGIN { file_line = 0; file_home = 0 }
{
  stripped = strip($0)
  if (names_script(stripped)) {
    if (file_line == 0) file_line = FNR
  }
  if (assigns_home(stripped)) file_home = 1
}
END { printf "%d %d\n", file_line + 0, file_home + 0 }
AWK

LIST="$(git ls-files -- '*.test.sh' 2>/dev/null)" || LIST=""
if [[ -z "$LIST" ]]; then
  echo "test-home-export-lint: no *.test.sh files to scan (not a git checkout?)" >&2
  exit 1
fi

EXAMINED=0
FINDINGS=0
FINDING_LINES=""
while IFS= read -r f; do
  [[ -n "$f" && -f "$f" ]] || continue
  result="$(LC_ALL=C awk -f "$SCAN_AWK" "$f")" || {
    echo "test-home-export-lint: scan failed for $f" >&2
    exit 1
  }
  path_line="${result%% *}"
  home_flag="${result##* }"
  [[ "$path_line" =~ ^[0-9]+$ && "$home_flag" =~ ^[0-9]+$ ]] || {
    echo "test-home-export-lint: bad scanner result for $f: $result" >&2
    exit 1
  }
  if [[ "$path_line" -eq 0 ]]; then
    continue
  fi
  EXAMINED=$((EXAMINED + 1))
  if [[ "$home_flag" -eq 0 ]]; then
    FINDINGS=$((FINDINGS + 1))
    FINDING_LINES="${FINDING_LINES}${f}:${path_line}: names session-state.sh or execution-pause.sh without assigning HOME
"
  fi
done <<< "$LIST"

if [[ "$EXAMINED" -eq 0 ]]; then
  echo "test-home-export-lint: no *.test.sh names session-state.sh or execution-pause.sh — the check did not run" >&2
  exit 1
fi
if [[ "$FINDINGS" -gt 0 ]]; then
  printf '%s' "$FINDING_LINES"
  echo "test-home-export-lint: $FINDINGS suite(s) call session-state.sh or execution-pause.sh without assigning HOME (issue #2537)" >&2
  exit 1
fi
echo "test-home-export-lint: ok ($EXAMINED suite(s) assign HOME)"
