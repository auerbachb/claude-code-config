#!/usr/bin/env bash
# behaviour-cost.sh — Spending cap for behaviour-test runs (issue #2595).
# catalog: utilities — Estimate behaviour-test spend and stop when the next call would exceed --max-usd
#
# PURPOSE
#   Prices a behaviour-test run from the corpus size and the checked-in list
#   prices, worst case, with no API call. `allow` is the cap check the runner
#   uses before each call: exit 3 when spent + next would exceed --max-usd,
#   exit 0 when the next call still fits. Equal to the cap is allowed.
#
# USAGE
#   behaviour-cost.sh estimate [corpus and model flags, as behaviour-test.sh]
#   behaviour-cost.sh estimate --json
#   behaviour-cost.sh allow --spent-micro N --next-micro N --max-usd DOLLARS
#   behaviour-cost.sh --help
#
#   estimate reads no API key and makes no API call.
#   allow compares integer micro-dollars (1 dollar = 1000000) with --max-usd.
#
# EXIT STATUS
#   0  estimate printed, or the next call fits under the cap
#   2  usage error, or a price or scenario file is invalid
#   3  the next call would exceed --max-usd
#
# The seed-run figure and the price-table date are printed by
# behaviour-test.sh --help. List prices live in
# .claude/behaviour-tests/prices.json.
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

cmd="$1"
shift

case "$cmd" in
  estimate|allow)
    exec python3 "$PY" "$cmd" "$@"
    ;;
  *)
    printf 'behaviour-cost: unknown command: %s\n' "$cmd" >&2
    print_help >&2
    exit 2
    ;;
esac
