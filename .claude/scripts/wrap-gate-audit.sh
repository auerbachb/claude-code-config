#!/usr/bin/env bash
# catalog: session-state-locking — Capture a live /wrap merge-gate run and persist its recovery audit, each in one plain command
# One call a worktree-isolated agent can run for /wrap Step 2.1 (issue #2714).
# The harness isolation guard refuses a multi-line block with $(...) or an
# array, and a heredoc that writes one to a file; this helper holds the same
# steps one level down, the treatment issue #2496 gave Step 2.5. Pass every
# value on the command line: each Bash tool call starts a fresh shell, so a
# variable set by an earlier call is gone. No capture path is typed; the
# capture is named by its ID, which holds no slash.
#
# It runs the same helpers, in the same order, with the same arguments as the
# /wrap blocks it replaces. It never decides the gate: merge-gate.sh does, and
# recovery-evidence.sh classifies the raw capture.
#
# USAGE
#   Capture (the wrap-capture-gate step):
#   wrap-gate-audit.sh capture --pr-owner OWNER --pr-name NAME --pr-number N
#
#   Persist (the wrap-persist-recovery-audit step):
#   wrap-gate-audit.sh persist --pr-owner OWNER --pr-name NAME --pr-number N
#       --capture-id ID --exit-code RC [--audit-line TEXT ...]
#
#   capture runs "recovery-evidence.sh new --kind gate", then
#   "merge-gate.sh N --live" from the current directory with its stdout and
#   stderr written into that capture.
#
#   persist runs "recovery-evidence.sh check", writes the audit into the
#   capture, runs "recovery-evidence.sh record --exit-code RC", then makes one
#   "session-state.sh --repo OWNER/NAME" call that sets
#   .prs["N"].wrap_sweep.recovery_audit and, when the record is a failure,
#   .prs["N"].wrap_sweep.recovery_failures["ID"]. --exit-code is the GATE_RC
#   capture printed; omitted, it is -1, which records execution_status_unknown.
#   Each --audit-line is one line of the recovery audit, joined with newlines
#   in order; with none the audit is empty. A line is taken literally.
#
#   RECOVERY_EVIDENCE_SH, MERGE_GATE_SH and WRAP_AUDIT_STATE_SH override the
#   sibling recovery-evidence.sh, merge-gate.sh and session-state.sh. An unset
#   variable uses the sibling; an empty one is "not found".
#
# OUTPUT
#   capture (stdout, exit 0):
#     WRAP_GATE_CAPTURE_ID=<capture id>
#     GATE_RC=<merge-gate.sh exit code>
#   persist (stdout, only after the state write succeeded):
#     GATE_CLASS=<recovery-evidence classification>
#     GATE_JSON=<last_gate, compact JSON, or empty>
#     WRAP_GATE_CAPTURE=<capture directory>
#   Errors go to stderr; a failed persist names the raw capture there.
#
# EXIT STATUS
#   0  capture: captured (whatever merge-gate.sh returned; read GATE_RC).
#      persist: saved, and GATE_CLASS is valid_pass, valid_blocked or not_open.
#   1  capture: no capture was made, or merge-gate.sh could not be run.
#      persist: a check, record or state-write fault, or a saved
#      classification outside those three; recovery stops.
#      Any other internal fault also exits 1.
#   2  Usage error. Nothing was run.
set -uo pipefail

PROG=wrap-gate-audit.sh

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
if [[ -z "${RECOVERY_EVIDENCE_SH+x}" ]]; then RECOVERY_EVIDENCE_SH="$script_dir/recovery-evidence.sh"; fi
if [[ -z "${MERGE_GATE_SH+x}" ]]; then MERGE_GATE_SH="$script_dir/merge-gate.sh"; fi
if [[ -z "${WRAP_AUDIT_STATE_SH+x}" ]]; then WRAP_AUDIT_STATE_SH="$script_dir/session-state.sh"; fi

usage_error() {
  printf '%s: %s\nRun with --help for usage.\n' "$PROG" "$1" >&2
  exit 2
}

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

print_help() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "$PROG" >&2; exit 70; }
}

mode=""
pr_owner=""
pr_name=""
pr_number=""
capture_id=""
saw_capture_id=0
exit_code="-1"
audit=""
audit_lines=0

need_value() {
  [[ $2 -ge 2 ]] || usage_error "$1 requires a value"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) print_help; exit 0 ;;
    capture|persist)
      [[ -z "$mode" ]] || usage_error "only one mode may be given"
      mode="$1"; shift ;;
    --pr-owner) need_value "$1" $#; pr_owner="$2"; shift 2 ;;
    --pr-owner=*) pr_owner="${1#--pr-owner=}"; shift ;;
    --pr-name) need_value "$1" $#; pr_name="$2"; shift 2 ;;
    --pr-name=*) pr_name="${1#--pr-name=}"; shift ;;
    --pr-number) need_value "$1" $#; pr_number="$2"; shift 2 ;;
    --pr-number=*) pr_number="${1#--pr-number=}"; shift ;;
    --capture-id) need_value "$1" $#; capture_id="$2"; saw_capture_id=1; shift 2 ;;
    --capture-id=*) capture_id="${1#--capture-id=}"; saw_capture_id=1; shift ;;
    --exit-code) need_value "$1" $#; exit_code="$2"; shift 2 ;;
    --exit-code=*) exit_code="${1#--exit-code=}"; shift ;;
    --audit-line)
      need_value "$1" $#
      if [[ $audit_lines -eq 0 ]]; then audit="$2"; else audit="$audit"$'\n'"$2"; fi
      audit_lines=$((audit_lines + 1))
      shift 2 ;;
    --audit-line=*)
      if [[ $audit_lines -eq 0 ]]; then audit="${1#--audit-line=}"; else audit="$audit"$'\n'"${1#--audit-line=}"; fi
      audit_lines=$((audit_lines + 1))
      shift ;;
    *) usage_error "unknown argument: $1" ;;
  esac
done

[[ -n "$mode" ]] || usage_error "a mode is required: capture or persist"
[[ "$pr_owner" =~ ^[A-Za-z0-9_.-]+$ && "$pr_name" =~ ^[A-Za-z0-9_.-]+$ && "$pr_number" =~ ^[1-9][0-9]*$ ]] ||
  usage_error "--pr-owner, --pr-name and --pr-number must all be set and valid"
[[ "$pr_owner" != "." && "$pr_owner" != ".." && "$pr_name" != "." && "$pr_name" != ".." ]] ||
  usage_error "--pr-owner and --pr-name must name a repository"
repo="$pr_owner/$pr_name"

if [[ "$mode" == capture ]]; then
  [[ "$saw_capture_id" -eq 0 && $audit_lines -eq 0 && "$exit_code" == "-1" ]] ||
    usage_error "capture takes only --pr-owner, --pr-name and --pr-number"
  [[ -n "$RECOVERY_EVIDENCE_SH" && -x "$RECOVERY_EVIDENCE_SH" ]] ||
    fail "raw recovery capture unavailable; no gate accepted"
  [[ -n "$MERGE_GATE_SH" && -x "$MERGE_GATE_SH" ]] ||
    fail "merge-gate.sh not found — wrap merge gate unavailable"
  capture_dir=$("$RECOVERY_EVIDENCE_SH" new --kind gate --repo "$repo" --pr "$pr_number") ||
    fail "verified recovery capture unavailable"
  [[ -n "$capture_dir" && -d "$capture_dir" ]] || fail "verified recovery capture unavailable"
  gate_rc=0
  "$MERGE_GATE_SH" "$pr_number" --live > "$capture_dir/stdout" 2> "$capture_dir/stderr" || gate_rc=$?
  printf 'WRAP_GATE_CAPTURE_ID=%s\nGATE_RC=%s\n' "${capture_dir##*/}" "$gate_rc"
  exit 0
fi

# persist
[[ "$saw_capture_id" -eq 1 && "$capture_id" =~ ^gate-[A-Za-z0-9_]+$ ]] ||
  usage_error "persist requires --capture-id gate-<id> as capture printed it"
[[ "$exit_code" =~ ^-?[0-9]+$ ]] || usage_error "--exit-code must be an integer"
[[ -n "$WRAP_AUDIT_STATE_SH" && -x "$WRAP_AUDIT_STATE_SH" ]] || fail "recovery audit storage unavailable"
[[ -n "$RECOVERY_EVIDENCE_SH" && -x "$RECOVERY_EVIDENCE_SH" ]] || fail "raw recovery capture unavailable; no gate accepted"
[[ -n "${HOME:-}" ]] || fail "raw recovery capture unavailable; HOME is unset"
repo_lower=$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]') || fail "verified PR repository unavailable"
capture_dir="$HOME/.claude/logs/recovery-evidence/$repo_lower/pr-$pr_number/$capture_id"

"$RECOVERY_EVIDENCE_SH" check --kind gate --repo "$repo" --pr "$pr_number" --directory "$capture_dir" ||
  fail "recovery capture $capture_id is not this PR's gate capture; raw capture: $capture_dir"
printf '%s' "$audit" > "$capture_dir/audit" || fail "recovery audit not written; raw capture: $capture_dir"
audit_json=$("$RECOVERY_EVIDENCE_SH" record --kind gate --repo "$repo" --pr "$pr_number" \
  --directory "$capture_dir" --exit-code "$exit_code") ||
  fail "gate not recorded; raw capture: $capture_dir"
gate_class=$(jq -r '.classification' <<<"$audit_json") || fail "gate record unreadable; raw capture: $capture_dir"
gate_json=$(jq -c '.last_gate // empty' <<<"$audit_json") || fail "gate record unreadable; raw capture: $capture_dir"
failure=$(jq -r '.failure' <<<"$audit_json") || fail "gate record unreadable; raw capture: $capture_dir"
[[ -n "$gate_class" && "$gate_class" != null ]] || fail "gate record unreadable; raw capture: $capture_dir"

save_args=(--repo "$repo" --set ".prs[\"$pr_number\"].wrap_sweep.recovery_audit=$audit_json")
if [[ "$failure" == true ]]; then
  record_id=$(jq -r '.capture_id' <<<"$audit_json") || fail "gate record unreadable; raw capture: $capture_dir"
  [[ "$record_id" == "$capture_id" ]] || fail "gate record names another capture; raw capture: $capture_dir"
  save_args+=(--set ".prs[\"$pr_number\"].wrap_sweep.recovery_failures[\"$record_id\"]=$audit_json")
fi
"$WRAP_AUDIT_STATE_SH" "${save_args[@]}" ||
  fail "recovery audit not saved; stopping; raw capture: $capture_dir"

printf 'GATE_CLASS=%s\nGATE_JSON=%s\nWRAP_GATE_CAPTURE=%s\n' "$gate_class" "$gate_json" "$capture_dir"
case "$gate_class" in
  valid_pass|valid_blocked|not_open) exit 0 ;;
  *) fail "gate $gate_class; recovery stopped; evidence: $capture_dir" ;;
esac
