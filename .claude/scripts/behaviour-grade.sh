#!/usr/bin/env bash
# behaviour-grade.sh — Grade one saved model decision against a behaviour scenario (issue #2595).
# catalog: utilities — Grade one saved model decision against a behaviour scenario, with no API call
#
# PURPOSE
#   Applies a scenario's grade to a saved Messages API response. Deterministic
#   grades check the decide tool's action and, where the scenario says so,
#   regular expressions over the decision text. A judge scenario does not call
#   a model: pass the judge's reply with --judge-output. The result records
#   graded_by as deterministic or judge.
#
# USAGE
#   behaviour-grade.sh --scenario FILE --response FILE [--judge-output FILE]
#   behaviour-grade.sh --help
#
#   --scenario FILE       One scenario JSON file (its id must match the name).
#   --response FILE       A Messages API response JSON (content blocks).
#   --judge-output FILE   The judge's reply, required when grade.method is judge.
#                         The judge prompt is .claude/behaviour-tests/judge-prompt.md.
#
# OUTPUT
#   One JSON object on stdout: status, graded_by, decision_text, action, detail, reason.
#
# EXIT STATUS
#   0  pass
#   1  fail
#   2  usage error, or the scenario is invalid
#   5  the judge reply could not be read as PASS or FAIL
#
# This script never reads ANTHROPIC_API_KEY and never makes an API call.
# The runner (behaviour-test.sh) is what calls the API. How a grade is decided:
# .claude/reference/behaviour-tests.md
#
set -euo pipefail

printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(basename "$0")" "${*//$'\n'/ }" \
  2>/dev/null >> "${HOME:-/tmp}/.claude/script-usage.log" || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$SCRIPT_DIR/lib/behaviour_test.py"

print_help() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" || $# -eq 0 ]]; then
  print_help
  exit 0
fi

exec python3 "$PY" grade "$@"
