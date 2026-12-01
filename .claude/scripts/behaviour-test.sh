#!/usr/bin/env bash
# behaviour-test.sh — Run scenario tests against the always-loaded rule corpus (issue #2595).
# catalog: utilities — Run behaviour scenarios against the always-loaded rule corpus and write a pass-rate report
#
# PURPOSE
#   Loads CLAUDE.md and .claude/rules/*.md as the system context, sends each
#   scenario to Opus and Fable through the Claude API, grades the decision,
#   and writes a results file plus a summary report. Manual only: nothing in
#   CI or the hooks calls this script. It does not reproduce the Claude Code
#   harness (hooks, tool results, the skill catalog).
#
# USAGE
#   behaviour-test.sh --max-usd <dollars> [options]
#   behaviour-test.sh --estimate-only [options]
#   behaviour-test.sh --help
#
#   --max-usd <dollars>      Required for a run. Stop before the next call's
#                            worst-case estimate would exceed this amount.
#                            Equal to the cap is allowed; over it is not.
#   --estimate-only          Print the worst-case cost and exit 0. No key, no call.
#   --json                   With --estimate-only, print the estimate as JSON.
#   --models <list>          Comma-separated family names or fleet ids.
#                            Default: Opus,Fable (resolved through model-fleet.json).
#   --runs <n>               Trials per scenario per model. Default 3. Minimum 3.
#   --min-passes <n>         A model fails a scenario with fewer passes than this.
#                            Default: every trial (--runs). This is the proposed
#                            failing threshold: under 3 of 3.
#   --scenarios <dir>        Scenario JSON files. Default: the seed directory.
#                            Adding a file there needs no code change.
#   --corpus <dir>           Checkout whose CLAUDE.md and .claude/rules are loaded.
#                            Default: this repo. Point it at a scratch copy to
#                            test a rule edit.
#   --out <dir>              Results directory. Default:
#                            .claude/behaviour-tests/results/<utc>/
#   --only <id>              Run one scenario id.
#   --max-output-tokens <n>  Worst-case output billed per call. Default 512.
#   --transport <cmd>        Offline stand-in. It reads the request JSON on
#                            stdin and writes a Messages response on stdout.
#                            The default transport is the Claude API.
#   --help                   Print this help and the estimated seed-run cost.
#
# API KEY
#   ANTHROPIC_API_KEY — the operator's Claude API key. Required only when a
#   call would be made on the default transport. If it is unset, the script
#   exits 4 and names this variable. The value is never printed, logged, or
#   written to the results file. A run that stops at the cap does not read it.
#
# EXIT STATUS
#   0  Finished, and every model meets --min-passes on every scenario
#   1  Finished with a failing scenario or an error trial
#   2  Usage error, or a scenario or price is invalid
#   3  Stopped at --max-usd before the next call
#   4  ANTHROPIC_API_KEY is unset
#   5  The API rejected the key, or the transport failed the run
#
# OUTPUT
#   <out>/results.jsonl  one JSON object per trial (status, decision text, graded_by)
#   <out>/report.md      failures grouped by rule file; a split model is marked
#   <out>/run.json       estimate, charged spend, and the stop reason
#
# Grading, the judge prompt, and how to add a scenario:
# .claude/reference/behaviour-tests.md
#
# The estimated cost of one full seed run is printed below this help.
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

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  print_help
  printf '\n'
  python3 "$PY" help-estimate || printf 'Estimated cost of one full seed run: unavailable\n'
  exit 0
fi

if [[ ! -f "$PY" ]]; then
  printf 'behaviour-test: grader library not found: %s\n' "$PY" >&2
  exit 2
fi

exec python3 "$PY" run "$@"
