#!/usr/bin/env bash
# catalog: tests — Tests `wrap-gate-audit.sh` — /wrap Step 2.1 gate capture and audit persistence as plain calls (issue #2714)
#
# The helper replaces two multi-line /wrap blocks a worktree-isolated agent is
# refused. It must decide nothing new: the classification, exit and state
# write are recovery-evidence.sh's and session-state.sh's, unchanged. Each case
# below runs capture and persist as two separate processes, as two fresh Bash
# tool calls would, carrying only the printed capture ID and GATE_RC.
#
# NEGATIVE CONTROLS: malformed gate output, an exit/verdict mismatch, an
# unknown exit code, a foreign capture ID, a failed state write, a missing
# sibling helper and an unreadable record each exit non-zero; none prints a
# GATE_CLASS line.
set -uo pipefail
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/../../.." && pwd)"
SUT="$REPO_ROOT/.claude/scripts/wrap-gate-audit.sh"
STATE="$REPO_ROOT/.claude/scripts/session-state.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME/.claude"
unset CLAUDE_SESSION_REPO RECOVERY_EVIDENCE_SH MERGE_GATE_SH WRAP_AUDIT_STATE_SH
cd "$TMP" || exit 1

PASS=0 FAIL=0
check() {
  if [[ "$2" == "$3" ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}

# gate_stub <exit> <stdout>: a merge-gate.sh stand-in that also records its args.
gate_stub() {
  printf '#!/usr/bin/env bash\nprintf "%%s " "$@" > "%s/gate.args"\nprintf "%%s" %q\necho "gate stderr" >&2\nexit %s\n' \
    "$TMP" "$2" "$1" > "$TMP/gate.sh"
  chmod +x "$TMP/gate.sh"
}
TARGET=(--pr-owner Fixture --pr-name Project --pr-number 17)
LOGBASE="$HOME/.claude/logs/recovery-evidence/fixture/project/pr-17"
OUT_ID="" OUT_RC=""
capture() {
  local out rc=0
  out=$(MERGE_GATE_SH="$TMP/gate.sh" "$SUT" capture "${TARGET[@]}" 2>"$TMP/capture.err") || rc=$?
  OUT_ID=$(sed -n 's/^WRAP_GATE_CAPTURE_ID=//p' <<<"$out")
  OUT_RC=$(sed -n 's/^GATE_RC=//p' <<<"$out")
  return "$rc"
}
PERSIST_OUT="" PERSIST_RC=0
persist() {
  PERSIST_RC=0
  PERSIST_OUT=$("$SUT" persist "${TARGET[@]}" "$@" 2>"$TMP/persist.err") || PERSIST_RC=$?
}
field() { sed -n "s/^$1=//p" <<<"$PERSIST_OUT"; }
state() { "$STATE" --repo fixture/project --get-json "$1"; }

# ---- help and usage ---------------------------------------------------------
HELP=$("$SUT" --help); check "--help exits 0" 0 $?
case "$HELP" in *"EXIT STATUS"*) check "--help names EXIT STATUS" yes yes ;; *) check "--help names EXIT STATUS" yes no ;; esac
"$SUT" capture >/dev/null 2>&1; check "capture without target is a usage error" 2 $?
"$SUT" "${TARGET[@]}" >/dev/null 2>&1; check "no mode is a usage error" 2 $?
"$SUT" capture --pr-owner a/b --pr-name c --pr-number 1 >/dev/null 2>&1; check "slash in owner is a usage error" 2 $?
"$SUT" capture --pr-owner .. --pr-name c --pr-number 1 >/dev/null 2>&1; check "dot-dot owner is a usage error" 2 $?
"$SUT" capture "${TARGET[@]}" --capture-id gate-x >/dev/null 2>&1; check "capture rejects persist flags" 2 $?
"$SUT" persist "${TARGET[@]}" --exit-code 0 >/dev/null 2>&1; check "persist without --capture-id is a usage error" 2 $?
"$SUT" persist "${TARGET[@]}" --capture-id ../gate-x --exit-code 0 >/dev/null 2>&1; check "persist capture id with a path is a usage error" 2 $?
"$SUT" persist "${TARGET[@]}" --capture-id gate-x --exit-code nope >/dev/null 2>&1; check "non-integer exit code is a usage error" 2 $?

# ---- valid_pass: no failure index, exit 0 -----------------------------------
gate_stub 0 '{"met":true,"missing":[],"head_sha":"aaaa","merge_state":"CLEAN"}'
capture; check "pass: capture exits 0" 0 $?
check "pass: GATE_RC is the gate's exit" 0 "$OUT_RC"
check "pass: merge-gate.sh ran --live for the PR" "17 --live " "$(cat "$TMP/gate.args")"
check "pass: capture holds raw stdout" '{"met":true,"missing":[],"head_sha":"aaaa","merge_state":"CLEAN"}' "$(cat "$LOGBASE/$OUT_ID/stdout")"
check "pass: capture holds raw stderr" "gate stderr" "$(cat "$LOGBASE/$OUT_ID/stderr")"
PASS_ID=$OUT_ID
persist --capture-id "$OUT_ID" --exit-code "$OUT_RC"
check "pass: persist exits 0" 0 "$PERSIST_RC"
check "pass: GATE_CLASS" valid_pass "$(field GATE_CLASS)"
check "pass: GATE_JSON is the parsed last_gate" '{"met":true,"missing":[],"head_sha":"aaaa","merge_state":"CLEAN"}' "$(field GATE_JSON)"
check "pass: WRAP_GATE_CAPTURE names the capture" "$LOGBASE/$OUT_ID" "$(field WRAP_GATE_CAPTURE)"
check "pass: audit saved, empty" '""' "$(state '.prs["17"].wrap_sweep.recovery_audit' | jq -c .cycles)"
check "pass: no failure index" null "$(state '.prs["17"].wrap_sweep.recovery_failures' | jq -c .)"

# ---- valid_blocked: failure index keyed by capture id, audit lines joined ---
gate_stub 1 '{"met":false,"missing":["CI failing"],"head_sha":"bbbb"}'
capture
BLOCK_ID=$OUT_ID
persist --capture-id "$OUT_ID" --exit-code "$OUT_RC" --audit-line "cycle 1: CI failed; retry \"build\"" --audit-line "cycle 2: owner's call"
check "blocked: persist exits 0" 0 "$PERSIST_RC"
check "blocked: GATE_CLASS" valid_blocked "$(field GATE_CLASS)"
check "blocked: cycles keep every line in order" "$(printf 'cycle 1: CI failed; retry "build"\ncycle 2: owner'"'"'s call')" \
  "$(state '.prs["17"].wrap_sweep.recovery_audit' | jq -r .cycles)"
check "blocked: failure indexed by capture id" valid_blocked \
  "$(state ".prs[\"17\"].wrap_sweep.recovery_failures[\"$BLOCK_ID\"]" | jq -r .classification)"
check "blocked: raw audit file written" "$(printf 'cycle 1: CI failed; retry "build"\ncycle 2: owner'"'"'s call')" "$(cat "$LOGBASE/$BLOCK_ID/audit")"
# The persisted record is exactly recovery-evidence.sh's own record.
check "blocked: saved record equals recovery-evidence record.json" \
  "$(jq -cS . "$LOGBASE/$BLOCK_ID/record.json")" "$(state '.prs["17"].wrap_sweep.recovery_audit' | jq -cS .)"
# A later persist of the same capture (an action without a new gate run)
# updates the audit and keeps the earlier capture's raw files.
persist --capture-id "$BLOCK_ID" --exit-code 1 --audit-line "cycle 3: dispatched fixpr"
check "re-persist: exits 0" 0 "$PERSIST_RC"
check "re-persist: audit replaced" "cycle 3: dispatched fixpr" "$(state '.prs["17"].wrap_sweep.recovery_audit' | jq -r .cycles)"
check "re-persist: earlier pass capture still on disk" yes "$([[ -s "$LOGBASE/$PASS_ID/stdout" ]] && echo yes || echo no)"

# ---- not_open (exit 3) ------------------------------------------------------
gate_stub 3 ''
capture
persist --capture-id "$OUT_ID" --exit-code "$OUT_RC"
check "not_open: persist exits 0" 0 "$PERSIST_RC"
check "not_open: GATE_CLASS" not_open "$(field GATE_CLASS)"

# ---- failures: recorded, then exit 1 ----------------------------------------
gate_stub 1 'not json'
capture
persist --capture-id "$OUT_ID" --exit-code "$OUT_RC"
check "malformed: persist exits 1" 1 "$PERSIST_RC"
check "malformed: recorded before stopping" malformed_output "$(state '.prs["17"].wrap_sweep.recovery_audit' | jq -r .classification)"
check "malformed: failure indexed" malformed_output "$(state ".prs[\"17\"].wrap_sweep.recovery_failures[\"$OUT_ID\"]" | jq -r .classification)"
grep -q "recovery stopped; evidence: $LOGBASE/$OUT_ID" "$TMP/persist.err"; check "malformed: stderr names the raw capture" 0 $?

gate_stub 0 '{"met":false,"missing":["x"],"head_sha":"cccc"}'
capture
persist --capture-id "$OUT_ID" --exit-code "$OUT_RC"
check "mismatch: persist exits 1" 1 "$PERSIST_RC"
check "mismatch: classification" exit_verdict_mismatch "$(field GATE_CLASS)"

gate_stub 0 '{"met":true,"missing":[],"head_sha":"dddd"}'
capture
persist --capture-id "$OUT_ID"
check "omitted exit code: persist exits 1" 1 "$PERSIST_RC"
check "omitted exit code: execution_status_unknown" execution_status_unknown "$(field GATE_CLASS)"

# ---- scope: a capture of another PR is refused, nothing saved ----------------
BEFORE=$(state '.prs["17"].wrap_sweep.recovery_audit' | jq -cS .)
OTHER_DIR=$("$REPO_ROOT/.claude/scripts/recovery-evidence.sh" new --kind gate --repo fixture/project --pr 18)
persist --capture-id "${OTHER_DIR##*/}" --exit-code 0
check "foreign capture: persist exits 1" 1 "$PERSIST_RC"
check "foreign capture: no GATE_CLASS printed" "" "$(field GATE_CLASS)"
check "foreign capture: state unchanged" "$BEFORE" "$(state '.prs["17"].wrap_sweep.recovery_audit' | jq -cS .)"
persist --capture-id gate-doesnotexist --exit-code 0
check "missing capture: persist exits 1" 1 "$PERSIST_RC"

# ---- storage and sibling faults fail closed ----------------------------------
gate_stub 0 '{"met":true,"missing":[],"head_sha":"eeee"}'
capture
PERSIST_RC=0
PERSIST_OUT=$(WRAP_AUDIT_STATE_SH=/usr/bin/false "$SUT" persist "${TARGET[@]}" --capture-id "$OUT_ID" --exit-code 0 2>"$TMP/persist.err") || PERSIST_RC=$?
check "failed state write: exits 1" 1 "$PERSIST_RC"
check "failed state write: prints nothing on stdout" "" "$PERSIST_OUT"
grep -q "raw capture: $LOGBASE/$OUT_ID" "$TMP/persist.err"; check "failed state write: stderr names the raw capture" 0 $?

printf '#!/usr/bin/env bash\n[[ "$1" == record ]] && { echo "not json"; exit 0; }\nexec %q "$@"\n' \
  "$REPO_ROOT/.claude/scripts/recovery-evidence.sh" > "$TMP/bad-evidence.sh"
chmod +x "$TMP/bad-evidence.sh"
PERSIST_RC=0
PERSIST_OUT=$(RECOVERY_EVIDENCE_SH="$TMP/bad-evidence.sh" "$SUT" persist "${TARGET[@]}" --capture-id "$OUT_ID" --exit-code 0 2>/dev/null) || PERSIST_RC=$?
check "unreadable record: exits 1" 1 "$PERSIST_RC"
check "unreadable record: prints nothing on stdout" "" "$PERSIST_OUT"

RC=0; MERGE_GATE_SH="" "$SUT" capture "${TARGET[@]}" >/dev/null 2>&1 || RC=$?
check "missing merge-gate.sh: capture exits 1" 1 "$RC"
RC=0; RECOVERY_EVIDENCE_SH="" MERGE_GATE_SH="$TMP/gate.sh" "$SUT" capture "${TARGET[@]}" >/dev/null 2>&1 || RC=$?
check "missing recovery-evidence.sh: capture exits 1" 1 "$RC"
RC=0; WRAP_AUDIT_STATE_SH="" "$SUT" persist "${TARGET[@]}" --capture-id "$OUT_ID" --exit-code 0 >/dev/null 2>&1 || RC=$?
check "missing session-state.sh: persist exits 1" 1 "$RC"

printf 'wrap-gate-audit.test.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
