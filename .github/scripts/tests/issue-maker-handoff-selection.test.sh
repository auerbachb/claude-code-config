#!/usr/bin/env bash
# issue-maker-handoff-selection.test.sh — a handoff.md-only change must select
# the behavioral wrapper (issue #2583).
#
# The wrapper names handoff.md in its CI-selection comment. The selector
# indexes that token. This test runs the real selector on the real tree.
# Written for macOS bash 3.2 and bash 5: no associative arrays, no mapfile,
# no here-strings, no mktemp suffix after the X's.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)" || {
  echo "FAIL: cannot resolve repo root"
  exit 1
}
SEL="$ROOT/.github/scripts/select-hook-tests.sh"
SUITE="$ROOT/.claude/scripts/tests/issue-maker-log-scoping.test.sh"
CHANGED='.claude/skills/issue-maker/modules/handoff.md'

passes=0
failures=0
ok()  { passes=$((passes + 1)); printf 'PASS: %s\n' "$1"; }
bad() { failures=$((failures + 1)); printf 'FAIL: %s\n' "$1"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/handoff-selection-XXXXXX")" || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

if [ ! -f "$SUITE" ]; then
  bad "behavioral wrapper missing: $SUITE"
else
  ok "behavioral wrapper exists"
fi
if [ ! -x "$SEL" ]; then
  bad "selector missing or not executable: $SEL"
else
  ok "selector is executable"
fi

# Whole token: name characters on neither side. A longer name that merely
# contains handoff.md must not count.
if grep -E '(^|[^[:alnum:]_.-])handoff\.md([^[:alnum:]_.-]|$)' "$SUITE" > "$TMP/token"; then
  ok "wrapper names handoff.md as a whole token"
else
  bad "wrapper does not name handoff.md as a whole token"
fi

printf '%s\n' "$CHANGED" > "$TMP/changed"
if bash "$SEL" --event pull_request < "$TMP/changed" > "$TMP/out" 2>"$TMP/err"; then
  ok "selector exited 0 for a handoff.md-only change"
else
  bad "selector exited $? for a handoff.md-only change: $(head -n 2 "$TMP/err")"
fi

if grep -x '.claude/scripts/tests/issue-maker-log-scoping.test.sh' "$TMP/out" > /dev/null; then
  ok "handoff.md selects the behavioral wrapper"
else
  bad "handoff.md did not select the behavioral wrapper"
fi

if grep -x 'ALL' "$TMP/out" > /dev/null; then
  bad "handoff.md forced a full run"
else
  ok "handoff.md did not force a full run"
fi

printf '\n%s passed, %s failed\n' "$passes" "$failures"
[ "$failures" -eq 0 ]
