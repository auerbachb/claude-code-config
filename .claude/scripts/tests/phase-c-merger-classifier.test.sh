#!/usr/bin/env bash
# catalog: tests — Phase C Step 1 classifier strips only the BEHIND line and keeps every other blocker (issues #1563, #1333)
# covers: .claude/agents/phase-c-merger.md
#
# Runs the real Step 1 fence from phase-c-merger.md. Fixtures use the
# merge-gate.sh missing[] templates (branch is BEHIND base, CI has N failing
# check-run(s), unresolved review thread). Offline: no network, no gh.
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel)" || exit 1
# shellcheck source=lib/skill-bash.sh
source "$ROOT/.claude/scripts/tests/lib/skill-bash.sh"

AGENT="$ROOT/.claude/agents/phase-c-merger.md"
BLOCK="$(extract_skill_bash "$AGENT" phase-c-step1-classifier)" || exit 1

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'ok: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1" >&2; }

json_array() { # strings via jq -R
  printf '%s\n' "$@" | jq -Rsc 'split("\n") | map(select(length > 0))'
}

run_case() {
  # label json exp_behind exp_remainder exp_empty
  local label="$1" json="$2" exp_behind="$3" exp_rem="$4" exp_empty="$5"
  local out rc=0 got_behind got_rem got_empty
  out="$(
    GATE_JSON="$json" bash -euo pipefail -c "$BLOCK"$'\n''printf "IS_BEHIND=%s\nREMAINDER=%s\nREMAINDER_EMPTY=%s\n" "$IS_BEHIND" "$REMAINDER" "$REMAINDER_EMPTY"'
  )" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    bad "$label: classifier exited $rc: $out"
    return
  fi
  got_behind="$(printf '%s\n' "$out" | sed -n 's/^IS_BEHIND=//p')"
  got_rem="$(printf '%s\n' "$out" | sed -n 's/^REMAINDER=//p')"
  got_empty="$(printf '%s\n' "$out" | sed -n 's/^REMAINDER_EMPTY=//p')"
  if [[ "$got_behind" == "$exp_behind" && "$got_rem" == "$exp_rem" && "$got_empty" == "$exp_empty" ]]; then
    ok "$label"
  else
    bad "$label"
    printf '  behind %s (want %s)\n  remainder %s (want %s)\n  empty %s (want %s)\n' \
      "$got_behind" "$exp_behind" "$got_rem" "$exp_rem" "$got_empty" "$exp_empty" >&2
  fi
}

BEHIND_LINE='branch is BEHIND base — rebase + force-push before merging'
FAIL_LINE='CI has 1 failing check-run(s): ac-gate (failure)'
THREAD_LINE='1 unresolved review thread(s) — resolve via GraphQL before merge'

run_case "BEHIND only is a clean-BEHIND candidate" \
  "$(jq -nc --argjson m "$(json_array "$BEHIND_LINE")" '{merge_state:"BEHIND", missing:$m}')" \
  1 '[]' 1

FAIL_REM="$(json_array "$FAIL_LINE")"
run_case "a failing ac-gate check is no longer stripped" \
  "$(jq -nc --argjson m "$(json_array "$BEHIND_LINE" "$FAIL_LINE")" '{merge_state:"BEHIND", missing:$m}')" \
  1 "$FAIL_REM" 0

THREAD_REM="$(json_array "$THREAD_LINE")"
run_case "BEHIND plus an unresolved thread keeps the thread" \
  "$(jq -nc --argjson m "$(json_array "$BEHIND_LINE" "$THREAD_LINE")" '{merge_state:"BEHIND", missing:$m}')" \
  1 "$THREAD_REM" 0

run_case "not BEHIND keeps every blocker" \
  "$(jq -nc --argjson m "$FAIL_REM" '{merge_state:"UNSTABLE", missing:$m}')" \
  0 "$FAIL_REM" 0

run_case "missing merge_state is not BEHIND" \
  "$(jq -nc --argjson m "$FAIL_REM" '{missing:$m}')" \
  0 "$FAIL_REM" 0

printf 'phase-c-merger-classifier.test.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
