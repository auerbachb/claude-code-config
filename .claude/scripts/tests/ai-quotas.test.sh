#!/usr/bin/env bash
# catalog: tests — Runs all quota-reader assertions in isolated fixture groups under a whole-suite deadline; missing fakes fail before reader launch
set -uo pipefail
unset BASH_ENV ENV
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TEST_FILE="$ROOT/.claude/scripts/tests/ai-quotas.test.sh"
CASE_DIR="$ROOT/.claude/scripts/tests/lib/ai-quotas-cases"
GROUPS_LIST="core acceptance failure-isolation renewal renewal-files cursor cursor-cli cursor-identity codex codex-duration row-shape codex-cleanup overage credential-output history snapshot-footer nicknames table forecast forecast-failures forecast-types history-errors reset-credits outcomes outcomes-protocol outcomes-preflight layout fallback browser-resume claude-browser recommendations notifications last-known last-known-placement"
case "${1:-}" in
  --fixture-worker)
    FIXTURE_GROUP="${2:-}"
    case "$FIXTURE_GROUP" in core|acceptance|failure-isolation|renewal|renewal-files|cursor|cursor-cli|cursor-identity|codex|codex-duration|row-shape|codex-cleanup|overage|credential-output|history|snapshot-footer|nicknames|table|forecast|forecast-failures|forecast-types|history-errors|reset-credits|outcomes|outcomes-protocol|outcomes-preflight|layout|fallback|browser-resume|claude-browser|recommendations|notifications|last-known|last-known-placement) ;; *) echo 'FAIL — unknown quota fixture group' >&2; exit 2 ;; esac
    echo "== quota fixture group: $FIXTURE_GROUP =="
    # Every group sources the same fixture module before its original cases.
    load_fixture_group() {
      case "$FIXTURE_GROUP" in
        core)
          # shellcheck source=lib/ai-quotas-cases/core.bash
          source "$CASE_DIR/core.bash" ;;
        acceptance)
          # shellcheck source=lib/ai-quotas-cases/acceptance.bash
          source "$CASE_DIR/acceptance.bash" ;;
        failure-isolation)
          # shellcheck source=lib/ai-quotas-cases/failure-isolation.bash
          source "$CASE_DIR/failure-isolation.bash" ;;
        renewal)
          # shellcheck source=lib/ai-quotas-cases/renewal.bash
          source "$CASE_DIR/renewal.bash" ;;
        renewal-files)
          # shellcheck source=lib/ai-quotas-cases/renewal-files.bash
          source "$CASE_DIR/renewal-files.bash" ;;
        cursor)
          # shellcheck source=lib/ai-quotas-cases/cursor.bash
          source "$CASE_DIR/cursor.bash" ;;
        cursor-cli)
          # shellcheck source=lib/ai-quotas-cases/cursor-cli.bash
          source "$CASE_DIR/cursor-cli.bash" ;;
        cursor-identity)
          # shellcheck source=lib/ai-quotas-cases/cursor-identity.bash
          source "$CASE_DIR/cursor-identity.bash" ;;
        codex)
          # shellcheck source=lib/ai-quotas-cases/codex.bash
          source "$CASE_DIR/codex.bash" ;;
        codex-duration)
          # shellcheck source=lib/ai-quotas-cases/codex-duration.bash
          source "$CASE_DIR/codex-duration.bash" ;;
        row-shape)
          # shellcheck source=lib/ai-quotas-cases/row-shape.bash
          source "$CASE_DIR/row-shape.bash" ;;
        codex-cleanup)
          # shellcheck source=lib/ai-quotas-cases/codex-cleanup.bash
          source "$CASE_DIR/codex-cleanup.bash" ;;
        overage)
          # shellcheck source=lib/ai-quotas-cases/overage.bash
          source "$CASE_DIR/overage.bash" ;;
        credential-output)
          # shellcheck source=lib/ai-quotas-cases/credential-output.bash
          source "$CASE_DIR/credential-output.bash" ;;
        history)
          # shellcheck source=lib/ai-quotas-cases/history.bash
          source "$CASE_DIR/history.bash" ;;
        snapshot-footer)
          # shellcheck source=lib/ai-quotas-cases/snapshot-footer.bash
          source "$CASE_DIR/snapshot-footer.bash" ;;
        nicknames)
          # shellcheck source=lib/ai-quotas-cases/nicknames.bash
          source "$CASE_DIR/nicknames.bash" ;;
        table)
          # shellcheck source=lib/ai-quotas-cases/table.bash
          source "$CASE_DIR/table.bash" ;;
        forecast)
          # shellcheck source=lib/ai-quotas-cases/forecast.bash
          source "$CASE_DIR/forecast.bash" ;;
        forecast-failures)
          # shellcheck source=lib/ai-quotas-cases/forecast-failures.bash
          source "$CASE_DIR/forecast-failures.bash" ;;
        forecast-types)
          # shellcheck source=lib/ai-quotas-cases/forecast-types.bash
          source "$CASE_DIR/forecast-types.bash" ;;
        history-errors)
          # shellcheck source=lib/ai-quotas-cases/history-errors.bash
          source "$CASE_DIR/history-errors.bash" ;;
        reset-credits)
          # shellcheck source=lib/ai-quotas-cases/reset-credits.bash
          source "$CASE_DIR/reset-credits.bash" ;;
        outcomes)
          # shellcheck source=lib/ai-quotas-cases/outcomes.bash
          source "$CASE_DIR/outcomes.bash" ;;
        outcomes-protocol)
          # shellcheck source=lib/ai-quotas-cases/outcomes-protocol.bash
          source "$CASE_DIR/outcomes-protocol.bash" ;;
        outcomes-preflight)
          # shellcheck source=lib/ai-quotas-cases/outcomes-preflight.bash
          source "$CASE_DIR/outcomes-preflight.bash" ;;
        layout)
          # shellcheck source=lib/ai-quotas-cases/layout.bash
          source "$CASE_DIR/layout.bash" ;;
        fallback)
          # shellcheck source=lib/ai-quotas-cases/fallback.bash
          source "$CASE_DIR/fallback.bash" ;;
        browser-resume)
          # shellcheck source=lib/ai-quotas-cases/browser-resume.bash
          source "$CASE_DIR/browser-resume.bash" ;;
        claude-browser)
          # shellcheck source=lib/ai-quotas-cases/claude-browser.bash
          source "$CASE_DIR/claude-browser.bash" ;;
        recommendations)
          # shellcheck source=lib/ai-quotas-cases/recommendations.bash
          source "$CASE_DIR/recommendations.bash" ;;
        notifications)
          # shellcheck source=lib/ai-quotas-cases/notifications.bash
          source "$CASE_DIR/notifications.bash" ;;
        last-known)
          # shellcheck source=lib/ai-quotas-cases/last-known.bash
          source "$CASE_DIR/last-known.bash" ;;
        last-known-placement)
          # shellcheck source=lib/ai-quotas-cases/last-known-placement.bash
          source "$CASE_DIR/last-known-placement.bash" ;;
        *) return 2 ;;
      esac
    }
    if ! load_fixture_group; then
      echo "FAIL — quota fixture group could not run: $FIXTURE_GROUP" >&2; exit 1
    fi
    if (( PASS + FAILED == 0 )); then echo "FAIL — no assertions in $FIXTURE_GROUP" >&2; exit 1; fi
    printf 'AI_QUOTAS_RESULT:%s:%s\n' "$PASS" "$FAILED"
    [[ "$FAILED" -eq 0 ]]
    exit "$?" ;;
  --fixture-batch)
    BATCH_TMP=$(mktemp -d) || exit 1
    trap 'rm -rf -- "$BATCH_TMP"' EXIT
    PIDS=(); BATCH_RC=0; BATCH_PASS=0; BATCH_FAILED=0; COMPLETED=0
    dump_groups() {
      local group
      for group in $GROUPS_LIST; do
        [[ ! -f "$BATCH_TMP/$group.log" ]] || cat "$BATCH_TMP/$group.log"
      done
    }
    trap 'dump_groups; echo "FAIL — quota fixture groups interrupted" >&2; exit 143' TERM INT
    # One process per group oversubscribes a 3-core GitHub macOS runner that is
    # already sharing the hook-test pool. Runs 45125343185 and 46367756479
    # killed the suite at its 240s budget with zero assertion failures: the
    # slowest groups were still passing checks (browser-resume 13/54,
    # claude-browser 25/76). Capping at the CPU count keeps that budget honest
    # instead of stretching it. A 4-wide cap on Linux was slower than launching
    # every group at once (71s versus 62s, idle, 4 cores), so the cap stays off
    # there. bash 4.3+ has `wait -n`; older bash keeps the uncapped launch
    # (the Bash 3.2 budget is a separate, shorter ceiling).
    GROUP_JOBS=0
    if [[ "${RUNNER_OS:-}" == macOS ]] && (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 3) )); then
      GROUP_JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
      [[ "$GROUP_JOBS" =~ ^[1-9][0-9]*$ ]] || GROUP_JOBS=1
    fi
    running=0
    for FIXTURE_GROUP in $GROUPS_LIST; do
      echo "START quota fixture group: $FIXTURE_GROUP"
      "$BASH" "$TEST_FILE" --fixture-worker "$FIXTURE_GROUP" >"$BATCH_TMP/$FIXTURE_GROUP.log" 2>&1 &
      PIDS+=("$!")
      running=$((running + 1))
      if (( GROUP_JOBS > 0 && running >= GROUP_JOBS )); then
        wait -n || BATCH_RC=1
        live=()
        for FIXTURE_PID in ${PIDS[@]+"${PIDS[@]}"}; do
          if kill -0 "$FIXTURE_PID" 2>/dev/null; then live+=("$FIXTURE_PID"); fi
        done
        PIDS=(${live[@]+"${live[@]}"})
        running=${#PIDS[@]}
      fi
    done
    for FIXTURE_PID in ${PIDS[@]+"${PIDS[@]}"}; do wait "$FIXTURE_PID" || BATCH_RC=1; done
    dump_groups
    for FIXTURE_GROUP in $GROUPS_LIST; do
      RESULT=$(tail -n 1 "$BATCH_TMP/$FIXTURE_GROUP.log")
      if [[ "$RESULT" =~ ^AI_QUOTAS_RESULT:([0-9]+):([0-9]+)$ ]]; then
        BATCH_PASS=$((BATCH_PASS + BASH_REMATCH[1])); BATCH_FAILED=$((BATCH_FAILED + BASH_REMATCH[2])); COMPLETED=$((COMPLETED + 1))
      else
        echo "FAIL — quota fixture group did not complete: $FIXTURE_GROUP" >&2
        BATCH_RC=1
      fi
    done
    # Derived from GROUPS_LIST, so adding or removing a group keeps the check honest.
    EXPECTED_GROUPS="$(printf '%s\n' $GROUPS_LIST | wc -l | tr -d ' ')"
    echo "passed: $BATCH_PASS   failed: $BATCH_FAILED   completed groups: $COMPLETED/$EXPECTED_GROUPS"
    [[ "$BATCH_FAILED" -eq 0 && "$COMPLETED" -eq "$EXPECTED_GROUPS" ]] || BATCH_RC=1
    exit "$BATCH_RC" ;;
esac
SUITE_BOUND_LIB="$ROOT/.claude/scripts/lib/bounded-run.sh"
[[ -r "$SUITE_BOUND_LIB" ]] || { echo 'FAIL — quota suite bound helper missing' >&2; exit 1; }
# shellcheck source=../lib/bounded-run.sh
source "$SUITE_BOUND_LIB" || exit 1
SUITE_TMP=$(mktemp -d) || exit 1
CAPTURE="$SUITE_TMP/stdout"; CAPTURE_ERR="$SUITE_TMP/stderr"
trap 'rm -rf -- "$SUITE_TMP"' EXIT
# Bash 3 (macOS /bin/bash 3.2, local only: CI installs Bash 5) had a 52s ceiling from
# issue #1697's "under 60 s". The suite has since grown to 34 groups and 897 checks.
# On a 16-core Mac, 2026-12-03 (issue #2524), two bounded runs were killed at 52s with
# zero assertion failures; unbounded runs passed in 81s (load 17-30) and 86s with
# 16 CPU burners (load 27-113). That is CPU work, not waiting: claude-browser alone
# took 36s wall for 32s user+sys, and the batch used 521s user+sys. Bash 3 launches
# every group at once like Linux, so a host with fewer cores needs the same room as
# the 1-core Linux pass below (239s): it takes the 300s default, which still stops a hang.
# GitHub-hosted macOS exhausted 180s with
# groups still active (issue #2137) and got 240. The Linux default is 300
# (issue #2524). Run 46767883536 attempt 1 killed a passing batch at 180s:
# zero assertion failures, with last-known, browser-resume, and claude-browser
# still in their last checks. The same commit's rerun finished in 120s. A
# 1-core run on a 4-core Linux host passed in 239s, so 180 sits inside a real
# completion. 300 is that pass plus headroom. Every group exits; the slowest
# idle group was 63s, and the batch has no unbounded wait.
# GitHub-hosted macOS then kept failing at 240s with zero assertion failures on
# every weekly run from 2026-11-23 (issue #2799): the 3-core runner shares the
# hook-test pool, so the batch is CPU-starved, not hung. 600s also ran out on a
# slow runner (PR #2851, shard wall 2526s against 1664s for the same suites a
# run earlier). This job runs weekly, off the PR path, so it gets 1200s; every
# group still exits on its own, so the bound only catches a real hang.
SUITE_BUDGET=300
if [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${RUNNER_OS:-}" == macOS ]]; then
  SUITE_BUDGET=1200
fi
SUITE_RC=0
run_bounded "$SUITE_BUDGET" "$BASH" "$TEST_FILE" --fixture-batch || SUITE_RC=$?
cat "$CAPTURE"
cat "$CAPTURE_ERR" >&2
if [[ "${BOUNDED_CLOCK_UNREADABLE:-0}" == 1 ]]; then
  echo 'FAIL — quota fixture suite aborted: deadline clock unavailable' >&2; exit 1
elif [[ "${BOUNDED_TIMED_OUT:-0}" == 1 ]]; then
  echo "FAIL — quota fixture suite exceeded its ${SUITE_BUDGET}s budget" >&2; exit 1
fi
exit "$SUITE_RC"
