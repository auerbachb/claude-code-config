#!/usr/bin/env bash
# catalog: tests — Exercise the real quiet-wait and watch-posture evidence writes, including failed persistence
set -euo pipefail
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/../../.." && pwd)"
source "$TEST_DIR/lib/skill-bash.sh"
TMP_TEST="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST"' EXIT
export HOME="$TMP_TEST/home"
export CLAUDE_SESSION_REPO="auerbachb/claude-code-config"
mkdir -p "$HOME/.claude"
export OWNER_REPO="$CLAUDE_SESSION_REPO" PR_NUMBER=1972
export HANDOFF_STATE_SH="$REPO_ROOT/.claude/scripts/handoff-state.sh"
export SESSION_STATE_SH="$REPO_ROOT/.claude/scripts/session-state.sh"
export RECOVERY_EVIDENCE_SH="$REPO_ROOT/.claude/scripts/recovery-evidence.sh"
export WAIT_EVAL_RC=0 WAIT_FETCH_RC=0 GATE_RC=1
WAIT_BLOCK=$(extract_skill_bash "$REPO_ROOT/.claude/skills/fixpr/SKILL.md" fixpr-persist-wait-evidence)
POSTURE_BLOCK=$(extract_skill_bash "$REPO_ROOT/.claude/skills/pr-monitor-and-manage/SKILL.md" pmm-persist-watch-posture)
printf '%s\n' "$WAIT_BLOCK" > "$TMP_TEST/wait.sh"
printf '%s\n' "$POSTURE_BLOCK" > "$TMP_TEST/posture.sh"
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --init "$PR_NUMBER" '{}' >/dev/null
export WAIT_STATE='{"bots_pending":[],"ci_pending":[],"ci_failing":[{"name":"build","conclusion":"failure"}],"new_findings":1,"head_moved":false}'
export WATCH_SHA=abcdef123456 WAIT_BASELINE=2026-11-07T17:00:00Z TICK="$TMP_TEST/raw-bundle.json"
printf '%s\n' '{"diagnostic":"full raw capture retained"}' > "$TICK"
bash -c 'source "$1"; persist_fixpr_wait_evidence' _ "$TMP_TEST/wait.sh" > "$TMP_TEST/stdout"
test ! -s "$TMP_TEST/stdout"
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --get "$PR_NUMBER" | jq -e --arg bundle "$TICK" '.fixpr_wait.head_sha=="abcdef123456" and .fixpr_wait.bundle_path==$bundle and .fixpr_wait.verdict.ci_failing[0].conclusion=="failure" and .fixpr_wait.verdict.new_findings==1 and (.fixpr_wait.observed_at|length>0)' >/dev/null
jq -e '.diagnostic=="full raw capture retained"' "$TICK" >/dev/null
# Exercise the documented isolated-child boundary: no inherited helper or scope.
# The child receives explicit inputs and the real helper definition in its file.
printf '%s\n' "$WAIT_BLOCK" > "$TMP_TEST/isolated-wait.sh"
printf '%s\n' 'HANDOFF_STATE_SH=$1; OWNER_REPO=$2; persist_fixpr_wait_evidence' >> "$TMP_TEST/isolated-wait.sh"
env -u HANDOFF_STATE_SH -u OWNER_REPO bash "$TMP_TEST/isolated-wait.sh" "$HANDOFF_STATE_SH" "$OWNER_REPO"
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --get "$PR_NUMBER" | jq -e '.fixpr_wait.verdict.ci_failing[0].conclusion=="failure"' >/dev/null
# A later clean snapshot replaces the failure status; the raw evidence is not deleted.
export WAIT_STATE='{"bots_pending":[],"ci_pending":[],"ci_failing":[],"new_findings":0,"head_moved":false}'
bash -c 'source "$1"; persist_fixpr_wait_evidence' _ "$TMP_TEST/wait.sh"
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --get "$PR_NUMBER" | jq -e '.fixpr_wait.verdict.ci_failing==[]' >/dev/null
test -s "$TICK"
# Failed writes propagate a failure, never a silent clean result.
if HANDOFF_STATE_SH=/usr/bin/false bash -c 'source "$1"; persist_fixpr_wait_evidence' _ "$TMP_TEST/wait.sh"; then
  echo 'FAIL: failed wait evidence write returned success' >&2; exit 1
fi
if PR_NUMBER=999999 bash -c 'source "$1"; persist_fixpr_wait_evidence' _ "$TMP_TEST/wait.sh" 2>/dev/null; then
  echo 'FAIL: missing handoff returned success' >&2; exit 1
fi
for horizon in approaching unknown; do
  HORIZON_STATUS="$horizon" WATCH_IDLE_REASON="held: $horizon" WATCH_LAUNCH_OK=false WATCH_FINISH_OK=true \
    bash "$TMP_TEST/posture.sh" > "$TMP_TEST/stdout"
  test ! -s "$TMP_TEST/stdout"
  "$SESSION_STATE_SH" --get-json '.pmm.watch_posture' | jq -e --arg status "$horizon" '.status==$status and .reason==("held: "+$status) and .launch_allowed==false and .finish_allowed==true and (.observed_at|length>0)' >/dev/null
done
HORIZON_STATUS=clear WATCH_IDLE_REASON='' WATCH_LAUNCH_OK=true WATCH_FINISH_OK=true bash "$TMP_TEST/posture.sh"
"$SESSION_STATE_SH" --get-json '.pmm.watch_posture' | jq -e '.status=="clear" and .reason=="" and .launch_allowed==true' >/dev/null
if HORIZON_STATUS=unknown WATCH_IDLE_REASON=unreadable WATCH_LAUNCH_OK=false WATCH_FINISH_OK=true SESSION_STATE_SH=/usr/bin/false \
  bash "$TMP_TEST/posture.sh" 2>/dev/null; then
  echo 'FAIL: failed watch posture write returned success' >&2; exit 1
fi
"$SESSION_STATE_SH" --get-json '.repos["auerbachb/claude-code-config"].day' | jq -e '.==null' >/dev/null
# /wrap Step 2.1: the capture and persist blocks are single typed commands
# (issue #2714). Each Bash tool call is a fresh shell, so fill() types the
# values and run_wrap() runs the command with none of the /wrap variables set.
WRAP_DOC="$REPO_ROOT/.claude/skills/wrap/SKILL.md"
CAPTURE_BLOCK=$(extract_skill_bash "$WRAP_DOC" wrap-capture-gate)
WRAP_BLOCK=$(extract_skill_bash "$WRAP_DOC" wrap-persist-recovery-audit)
for block in "$CAPTURE_BLOCK" "$WRAP_BLOCK"; do
  case "$block" in
    *'$('*|*$'\n'*|*'"$'*|*'${'*|*'<<'*) echo "FAIL: wrap gate block is not one plain typed command: $block" >&2; exit 1 ;;
  esac
done
WRAP_GATE_AUDIT_SH="$REPO_ROOT/.claude/scripts/wrap-gate-audit.sh"
AUDIT_LINE_1='cycle 1: CI failed; retry "build"'
AUDIT_LINE_2="cycle 2: owner's blocker remains"
export WRAP_RECOVERY_AUDIT="$AUDIT_LINE_1"$'\n'"$AUDIT_LINE_2"
fill() {
  local s="$1" q1 q2
  q1="'${AUDIT_LINE_1//\'/\'\\\'\'}'"
  q2="'${AUDIT_LINE_2//\'/\'\\\'\'}'"
  s=${s//<WRAP_GATE_AUDIT_SH>/$WRAP_GATE_AUDIT_SH}
  s=${s//<PR_OWNER>/auerbachb}
  s=${s//<PR_NAME>/claude-code-config}
  s=${s//<PR_NUMBER>/1972}
  s=${s//<WRAP_GATE_CAPTURE_ID>/${CAPTURE_ID-}}
  s=${s//<GATE_RC>/${CAPTURE_RC-}}
  s=${s//\'<audit line 1>\'/$q1}
  s=${s//\'<audit line 2>\'/$q2}
  printf '%s' "$s"
}
run_wrap() {
  env -u WRAP_RECOVERY_AUDIT -u GATE_JSON -u GATE_RC -u PR_NUM -u CURRENT_REPO -u WRAP_GATE_CAPTURE \
    -u RECOVERY_EVIDENCE_SH -u WRAP_AUDIT_STATE_SH CLAUDE_SESSION_REPO=example/other bash -c "$(fill "$1")"
}
# The in-repo isolation model accepts both typed commands for a worktree.
for block in "$CAPTURE_BLOCK" "$WRAP_BLOCK"; do
  CAPTURE_ID=gate-abc123 CAPTURE_RC=1
  "$REPO_ROOT/.claude/scripts/worktree-isolation-guard.sh" --worktree "$TMP_TEST" --command "$(fill "$block")" >/dev/null
done
GATE_STUB="$TMP_TEST/merge-gate-stub.sh"
printf '%s\n' '#!/usr/bin/env bash' \
  'printf "%s\n" "{\"met\":false,\"missing\":[\"human CHANGES_REQUESTED\"],\"head_sha\":\"abcdef123456\"}"' \
  'echo "gate diagnostics" >&2' 'exit 1' > "$GATE_STUB"
chmod +x "$GATE_STUB"
export MERGE_GATE_SH="$GATE_STUB"
run_wrap "$CAPTURE_BLOCK" > "$TMP_TEST/capture.out"
CAPTURE_ID=$(sed -n 's/^WRAP_GATE_CAPTURE_ID=//p' "$TMP_TEST/capture.out")
CAPTURE_RC=$(sed -n 's/^GATE_RC=//p' "$TMP_TEST/capture.out")
test "$CAPTURE_RC" = 1
CAPTURE_DIR="$HOME/.claude/logs/recovery-evidence/auerbachb/claude-code-config/pr-1972/$CAPTURE_ID"
grep -q 'gate diagnostics' "$CAPTURE_DIR/stderr"
run_wrap "$WRAP_BLOCK" > "$TMP_TEST/stdout"
test "$(sed -n 's/^GATE_CLASS=//p' "$TMP_TEST/stdout")" = valid_blocked
sed -n 's/^GATE_JSON=//p' "$TMP_TEST/stdout" | jq -e '.met==false and .head_sha=="abcdef123456"' >/dev/null
test "$(sed -n 's/^WRAP_GATE_CAPTURE=//p' "$TMP_TEST/stdout")" = "$CAPTURE_DIR"
test "$(wc -l < "$TMP_TEST/stdout" | tr -d ' ')" = 3
"$SESSION_STATE_SH" --get-json '.prs["1972"].wrap_sweep.recovery_audit' | jq -e --arg cycles "$WRAP_RECOVERY_AUDIT" '.cycles==$cycles and .last_gate.met==false and .last_gate.missing==["human CHANGES_REQUESTED"] and (.observed_at|length>0)' >/dev/null
"$SESSION_STATE_SH" --get-json ".prs[\"1972\"].wrap_sweep.recovery_failures[\"$CAPTURE_ID\"]" | jq -e '.classification=="valid_blocked"' >/dev/null
"$SESSION_STATE_SH" --repo example/other --get-json '.prs["1972"].wrap_sweep.recovery_audit' | jq -e '.==null' >/dev/null
if WRAP_GATE_AUDIT_SH="$WRAP_GATE_AUDIT_SH" bash -c "$(fill "$WRAP_BLOCK" | sed 's/--pr-owner "auerbachb"/--pr-owner ""/')" >/dev/null 2>&1; then
  echo 'FAIL: missing verified repo returned success' >&2; exit 1
fi
# Later sweep bookkeeping cannot replace the recovery evidence.
"$SESSION_STATE_SH" --set '.prs["1972"].wrap_sweep.filed_issues=[]'
"$SESSION_STATE_SH" --get-json '.prs["1972"].wrap_sweep.recovery_audit' | jq -e '.last_gate.head_sha=="abcdef123456"' >/dev/null
if WRAP_AUDIT_STATE_SH=/usr/bin/false bash -c "$(fill "$WRAP_BLOCK")" > "$TMP_TEST/stdout" 2>/dev/null; then
  echo 'FAIL: failed recovery-audit write returned success' >&2; exit 1
fi
test ! -s "$TMP_TEST/stdout"
printf '%s\n' 'PASS: quiet snapshots, hold reasons and recovery audit survive; failed writes stop; raw evidence and shared park preserved'
