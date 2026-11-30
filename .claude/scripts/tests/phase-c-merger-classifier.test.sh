#!/usr/bin/env bash
# catalog: tests — Phase C Step 1 classifier admits the ac-gate job plus its exact workflow inventory row, and still blocks a real other failure (issue #2555)
# covers: .claude/agents/phase-c-merger.md
#
# Runs the real Step 1 fence from phase-c-merger.md. Fixtures use the
# merge-gate.sh missing[] templates (branch is BEHIND base, CI has N failing
# check-run(s), CI has N incomplete check-run(s), unresolved review thread).
# Offline: no network, no gh.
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

# The two jq copies are the same boolean expression. Drift here is how the
# shell flag and the REMAINDER filter stop agreeing.
PRED_LINES="$(printf '%s\n' "$BLOCK" | awk '
  index($0, "and ($blocking | all(") {
    line = $0
    sub(/ as \$ac_gate_only$/, "", line)
    print line
  }
')"
PRED_COUNT="$(printf '%s\n' "$PRED_LINES" | grep -c . || true)"
if [[ "$PRED_COUNT" -eq 2 ]]; then
  FIRST="$(printf '%s\n' "$PRED_LINES" | sed -n '1p')"
  SECOND="$(printf '%s\n' "$PRED_LINES" | sed -n '2p')"
  if [[ "$FIRST" == "$SECOND" ]]; then
    ok "the two AC-only predicates are the same expression"
  else
    bad "AC-only predicates differ: [$FIRST] vs [$SECOND]"
  fi
else
  bad "expected 2 AC-only predicate lines, found $PRED_COUNT"
fi

AC_WF='workflow: .github/workflows/ac-gate.yml (pull_request)'
JOB_ID=135628287895

row() { # name id
  jq -nc --arg name "$1" --arg id "$2" \
    '{id:(if $id == "null" then null else ($id | tonumber) end), name:$name, conclusion:"failure"}'
}

rows() { # json objects, one per arg
  local joined="" item
  for item in "$@"; do
    if [[ -n "$joined" ]]; then joined="$joined,$item"; else joined="$item"; fi
  done
  printf '[%s]' "$joined"
}

failing_line() { # blocking json array
  jq -nr --argjson blocking "$1" \
    '"CI has \($blocking | length) failing check-run(s): \($blocking | map("\(.name) (\(.conclusion))") | join(", "))"'
}

# state_mode: value | missing | null | empty
gate_json() {
  local mode="$1" state="$2" missing="$3" blocking="$4"
  jq -nc \
    --arg mode "$mode" \
    --arg state "$state" \
    --argjson missing "$missing" \
    --argjson blocking "$blocking" \
    '({missing:$missing, ci_status:{blocking:$blocking}}
      + (if $mode == "missing" then {}
         elif $mode == "null" then {merge_state:null}
         elif $mode == "empty" then {merge_state:""}
         else {merge_state:$state} end))'
}

run_case() {
  # label json exp_behind exp_only exp_remainder exp_empty exp_known
  local label="$1" json="$2" exp_behind="$3" exp_only="$4" exp_rem="$5" exp_empty="$6" exp_known="$7"
  local out rc=0 got_behind got_only got_rem got_empty got_known
  out="$(
    GATE_JSON="$json" bash -euo pipefail -c "$BLOCK"$'\n''printf "IS_BEHIND=%s\nAC_GATE_ONLY=%s\nREMAINDER=%s\nREMAINDER_EMPTY=%s\nMERGE_STATE_KNOWN=%s\n" "$IS_BEHIND" "$AC_GATE_ONLY" "$REMAINDER" "$REMAINDER_EMPTY" "$MERGE_STATE_KNOWN"'
  )" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    bad "$label: classifier exited $rc: $out"
    return
  fi
  got_behind="$(printf '%s\n' "$out" | sed -n 's/^IS_BEHIND=//p')"
  got_only="$(printf '%s\n' "$out" | sed -n 's/^AC_GATE_ONLY=//p')"
  got_rem="$(printf '%s\n' "$out" | sed -n 's/^REMAINDER=//p')"
  got_empty="$(printf '%s\n' "$out" | sed -n 's/^REMAINDER_EMPTY=//p')"
  got_known="$(printf '%s\n' "$out" | sed -n 's/^MERGE_STATE_KNOWN=//p')"
  if [[ "$got_behind" == "$exp_behind" && "$got_only" == "$exp_only" && "$got_rem" == "$exp_rem" && "$got_empty" == "$exp_empty" && "$got_known" == "$exp_known" ]]; then
    ok "$label"
  else
    bad "$label"
    printf '  behind %s (want %s)\n  only %s (want %s)\n  remainder %s (want %s)\n  empty %s (want %s)\n  known %s (want %s)\n' \
      "$got_behind" "$exp_behind" "$got_only" "$exp_only" "$got_rem" "$exp_rem" "$got_empty" "$exp_empty" "$got_known" "$exp_known" >&2
  fi
}

json_array() { # strings via jq -R
  printf '%s\n' "$@" | jq -Rsc 'split("\n") | map(select(length > 0))'
}

WF_ROW="$(row "$AC_WF" null)"
JOB_ROW="$(row ac-gate "$JOB_ID")"
LINT_ROW="$(row rule-lint 99)"
OTHER_WF="$(row 'workflow: .github/workflows/ci.yml (pull_request)' null)"
PUSH_WF="$(row 'workflow: .github/workflows/ac-gate.yml (push)' null)"
SUFFIX_WF="$(row 'workflow: .github/workflows/ac-gate.yml-extra (pull_request)' null)"

DUP="$(rows "$WF_ROW" "$JOB_ROW")"
DUP_LINE="$(failing_line "$DUP")"
case "$DUP_LINE" in
  "CI has 2 failing check-run(s): ${AC_WF} (failure), ac-gate (failure)")
    ok "failing line uses the merge-gate template" ;;
  *) bad "failing line template: $DUP_LINE" ;;
esac
SOLE="$(rows "$JOB_ROW")"
SOLE_LINE="$(failing_line "$SOLE")"
MIXED="$(rows "$WF_ROW" "$JOB_ROW" "$LINT_ROW")"
MIXED_LINE="$(failing_line "$MIXED")"
ONLY_WF="$(rows "$WF_ROW")"
ONLY_WF_LINE="$(failing_line "$ONLY_WF")"
OTHER="$(rows "$JOB_ROW" "$OTHER_WF")"
OTHER_LINE="$(failing_line "$OTHER")"
# near-miss replaces the exact workflow row rather than adding a third accepted name
PUSH_ONLY="$(rows "$PUSH_WF" "$JOB_ROW")"
PUSH_LINE="$(failing_line "$PUSH_ONLY")"
SUFFIX="$(rows "$SUFFIX_WF" "$JOB_ROW")"
SUFFIX_LINE="$(failing_line "$SUFFIX")"
BEHIND_LINE='branch is BEHIND base — rebase + force-push before merging'
INCOMPLETE_LINE='CI has 1 incomplete check-run(s): ac-gate'
THREAD_LINE='1 unresolved review thread(s) — resolve via GraphQL before merge'

# Reported PR #2548 shape: workflow row first, job second, known non-BEHIND state.
run_case "duplicate workflow+job on UNSTABLE is ac-gate-only" \
  "$(gate_json value UNSTABLE "$(json_array "$DUP_LINE")" "$DUP")" \
  0 true '[]' 1 1

run_case "duplicate workflow+job on BEHIND strips both lines" \
  "$(gate_json value BEHIND "$(json_array "$BEHIND_LINE" "$DUP_LINE")" "$DUP")" \
  1 true '[]' 1 1

run_case "sole ac-gate job is still ac-gate-only" \
  "$(gate_json value UNSTABLE "$(json_array "$SOLE_LINE")" "$SOLE")" \
  0 true '[]' 1 1

MIXED_REM="$(json_array "$MIXED_LINE")"
run_case "mixed failure keeps the failing-CI line" \
  "$(gate_json value UNSTABLE "$MIXED_REM" "$MIXED")" \
  0 false "$MIXED_REM" 0 1

ONLY_WF_REM="$(json_array "$ONLY_WF_LINE")"
run_case "workflow row without the ac-gate job does not admit" \
  "$(gate_json value UNSTABLE "$ONLY_WF_REM" "$ONLY_WF")" \
  0 false "$ONLY_WF_REM" 0 1

OTHER_REM="$(json_array "$OTHER_LINE")"
run_case "a different workflow beside ac-gate still blocks" \
  "$(gate_json value UNSTABLE "$OTHER_REM" "$OTHER")" \
  0 false "$OTHER_REM" 0 1

PUSH_REM="$(json_array "$PUSH_LINE")"
run_case "ac-gate.yml on push is not the pull_request inventory row" \
  "$(gate_json value UNSTABLE "$PUSH_REM" "$PUSH_ONLY")" \
  0 false "$PUSH_REM" 0 1

SUFFIX_REM="$(json_array "$SUFFIX_LINE")"
run_case "a suffixed ac-gate.yml path is not the inventory row" \
  "$(gate_json value UNSTABLE "$SUFFIX_REM" "$SUFFIX")" \
  0 false "$SUFFIX_REM" 0 1

EMPTY_REM="$(json_array "$SOLE_LINE")"
run_case "empty blocking keeps the failing-CI line" \
  "$(gate_json value UNSTABLE "$EMPTY_REM" '[]')" \
  0 false "$EMPTY_REM" 0 1

run_case "missing blocking keeps the failing-CI line" \
  "$(jq -nc --arg line "$SOLE_LINE" '{merge_state:"UNSTABLE", missing:[$line], ci_status:{}}')" \
  0 false "$EMPTY_REM" 0 1

INCOMPLETE_REM="$(json_array "$INCOMPLETE_LINE")"
run_case "accepted shape keeps an incomplete-CI line" \
  "$(gate_json value UNSTABLE "$(json_array "$DUP_LINE" "$INCOMPLETE_LINE")" "$DUP")" \
  0 true "$INCOMPLETE_REM" 0 1

THREAD_REM="$(json_array "$THREAD_LINE")"
run_case "accepted shape keeps an unresolved-thread line" \
  "$(gate_json value UNSTABLE "$(json_array "$DUP_LINE" "$THREAD_LINE")" "$DUP")" \
  0 true "$THREAD_REM" 0 1

run_case "missing merge_state is unreadable" \
  "$(gate_json missing '' "$(json_array "$DUP_LINE")" "$DUP")" \
  0 true '[]' 1 0

run_case "null merge_state is unreadable" \
  "$(gate_json null '' "$(json_array "$DUP_LINE")" "$DUP")" \
  0 true '[]' 1 0

run_case "empty merge_state is unreadable" \
  "$(gate_json empty '' "$(json_array "$DUP_LINE")" "$DUP")" \
  0 true '[]' 1 0

# Job-first order is the same candidate. The reported snapshot listed the
# workflow row first; this guards a reorder from looking like a new check.
JOB_FIRST="$(rows "$JOB_ROW" "$WF_ROW")"
JOB_FIRST_LINE="$(failing_line "$JOB_FIRST")"
run_case "job then workflow row is still ac-gate-only" \
  "$(gate_json value BLOCKED "$(json_array "$JOB_FIRST_LINE")" "$JOB_FIRST")" \
  0 true '[]' 1 1

printf 'phase-c-merger-classifier.test.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
