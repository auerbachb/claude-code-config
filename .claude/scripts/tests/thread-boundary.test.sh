#!/usr/bin/env bash
# thread-boundary.test.sh — Idle close hint and fresh-thread advisory (issue #2605).
# catalog: tests — Tests for `thread-boundary.sh`: one close hint, one advisory, orchestration silence
#
# Offline. A temp HOME and THREAD_BOUNDARY_DIR keep state out of the real
# session. No network.
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
SCRIPT="$ROOT/.claude/scripts/thread-boundary.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export THREAD_BOUNDARY_DIR="$TMP/state"
mkdir -p "$HOME/.claude" "$THREAD_BOUNDARY_DIR"
unset CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR || true

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

run() { "$SCRIPT" "$@" 2>"$TMP/err"; }

# --- usage ---
out=$(run --help)
[[ "$out" == *"note-merge"* && "$out" == *"close-hint"* ]] || fail "help missing commands"
set +e
run note-merge --session s1 >/dev/null
status=$?
set -e
[[ "$status" -eq 2 ]] || fail "note-merge without --issue must exit 2, got $status"
set +e
run note-merge --session 'bad session' --issue 1 >/dev/null
status=$?
set -e
[[ "$status" -eq 2 ]] || fail "malformed session must exit 2, got $status"

# --- close hint once, only when idle, only after a merge ---
sid="thread-a"
[[ -z "$(run close-hint --session "$sid" --in-flight 0)" ]] || fail "no hint before a merge"
run note-merge --session "$sid" --issue 2605 --pr 12 >/dev/null
[[ -z "$(run close-hint --session "$sid" --in-flight 3)" ]] || fail "in-flight work must suppress the hint"
hint=$(run close-hint --session "$sid" --in-flight 0)
[[ "$hint" == "Safe to close this thread — nothing else is in flight." ]] || fail "idle hint mismatch: $hint"
[[ -z "$(run close-hint --session "$sid" --in-flight 0)" ]] || fail "close hint repeated"

# A suppressed hint is not consumed: a later idle check still prints once.
sid="thread-b"
run note-merge --session "$sid" --issue 10 >/dev/null
[[ -z "$(run close-hint --session "$sid" --in-flight 1)" ]] || fail "busy thread printed a hint"
hint=$(run close-hint --session "$sid" --in-flight 0)
[[ "$hint" == "Safe to close this thread — nothing else is in flight." ]] || fail "later idle hint missing"

# --- advisory once, not for the same issue, not before a merge ---
sid="thread-c"
[[ -z "$(run advise --session "$sid" --issue 2)" ]] || fail "advisory before a merge"
run note-merge --session "$sid" --issue 10 --pr 3 >/dev/null
[[ -z "$(run advise --session "$sid" --issue 10)" ]] || fail "same issue must not advise"
line=$(run advise --session "$sid" --issue 11)
[[ "$line" == "A fresh thread would be cheaper — issue #10 already merged. Continuing here." ]] || fail "advisory mismatch: $line"
[[ -z "$(run advise --session "$sid" --new-work)" ]] || fail "advisory repeated"
# The close hint is independent and still available once.
hint=$(run close-hint --session "$sid" --in-flight 0)
[[ "$hint" == "Safe to close this thread — nothing else is in flight." ]] || fail "advisory must not consume the close hint"

# --- orchestration prints nothing for either line ---
sid="thread-pm"
run note-merge --session "$sid" --issue 10 --pr 4 >/dev/null
run note-orchestration --session "$sid" >/dev/null
[[ -z "$(run close-hint --session "$sid" --in-flight 0)" ]] || fail "orchestration thread printed a close hint"
[[ -z "$(run advise --session "$sid" --issue 99)" ]] || fail "orchestration thread printed an advisory"

# --- new work with no number yet ---
sid="thread-d"
run note-merge --session "$sid" --issue 8 >/dev/null
line=$(run advise --session "$sid" --new-work)
[[ "$line" == "A fresh thread would be cheaper — issue #8 already merged. Continuing here." ]] || fail "new-work advisory mismatch: $line"

# --- no percentage threshold in the script or its lines ---
[[ "$line" != *%* ]] || fail "advisory introduced a percentage"
! grep -E '[0-9]+%' "$SCRIPT" >/dev/null || fail "script contains a percentage threshold"

# --- missing session id is a silent success ---
unset CLAUDE_SESSION_ID || true
set +e
quiet=$(run note-merge --issue 1)
status=$?
set -e
[[ "$status" -eq 0 && -z "$quiet" ]] || fail "missing session must exit 0 with no output"

# --- wiring: skills name the script and the exact lines ---
wrap="$ROOT/.claude/skills/wrap/SKILL.md"
start="$ROOT/.claude/skills/start-issue/SKILL.md"
pm="$ROOT/.claude/skills/pm/SKILL.md"
sub="$ROOT/.claude/skills/subagent/SKILL.md"
grep -q 'thread-boundary.sh' "$wrap" || fail "wrap does not call thread-boundary.sh"
grep -q 'Safe to close this thread' "$wrap" || fail "wrap does not name the close hint"
grep -q 'thread-boundary.sh' "$start" || fail "start-issue does not call thread-boundary.sh"
grep -q 'note-orchestration' "$pm" || fail "pm does not mark orchestration"
grep -q 'note-orchestration' "$sub" || fail "subagent does not mark orchestration"

# --- wrap's close-hint block: needs_agent_checks false/true/missing ---
# Run the real block from SKILL.md against stubs. jq's `//` treats false as
# missing, so only a literal false may count as idle; missing stays in flight.
block="$TMP/close-hint-block.sh"
awk '/^\*\*Close hint \(issue #2605\)\.\*\*/{f=1} f&&/^```bash$/{b=1;next} b&&/^```$/{exit} b' "$wrap" >"$block"
grep -q 'IN_FLIGHT=0' "$block" || fail "could not extract wrap close-hint block"
stubs="$TMP/stubs"
mkdir -p "$stubs"
cat >"$stubs/thread-boundary.sh" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == close-hint ]] || exit 0
while [[ $# -gt 0 ]]; do
  [[ "$1" == --in-flight ]] && { printf 'in-flight=%s\n' "$2"; exit 0; }
  shift
done
STUB
cat >"$stubs/safe-close-inventory.sh" <<'STUB'
#!/usr/bin/env bash
cat "$INV_FIXTURE"
STUB
chmod +x "$stubs/thread-boundary.sh" "$stubs/safe-close-inventory.sh"
close_hint_for() {
  printf '%s' "$1" >"$TMP/inv.json"
  INV_FIXTURE="$TMP/inv.json" STUBS="$stubs" CLAUDE_CODE_SESSION_ID=s-wrap \
    ISSUE_N=7 PR_NUM=8 BLOCK="$block" bash -c '
      resolve_script() { [[ -x "$STUBS/$1" ]] && printf "%s\n" "$STUBS/$1"; }
      source "$BLOCK"
      printf "%s\n" "$CLOSE_HINT"'
}
[[ "$(close_hint_for '{"verdict":"safe","needs_agent_checks":false}')" == "in-flight=0" ]] \
  || fail "idle inventory (needs_agent_checks false) must give --in-flight 0"
[[ "$(close_hint_for '{"verdict":"safe","needs_agent_checks":true}')" == "in-flight=1" ]] \
  || fail "needs_agent_checks true must stay in flight"
[[ "$(close_hint_for '{"verdict":"safe"}')" == "in-flight=1" ]] \
  || fail "missing needs_agent_checks must stay in flight"
[[ "$(close_hint_for '{"verdict":"unsafe","needs_agent_checks":false}')" == "in-flight=1" ]] \
  || fail "non-safe verdict must stay in flight"
[[ "$(close_hint_for 'not-json')" == "in-flight=1" ]] \
  || fail "unparseable inventory must stay in flight"

# A lock whose recorded owner is gone is recovered. A missing pid is not.
sid="lock-dead"
mkdir -p "$THREAD_BOUNDARY_DIR/.lock-$sid"
printf '%s\n' 999999 >"$THREAD_BOUNDARY_DIR/.lock-$sid/pid"
run note-merge --session "$sid" --issue 3 >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "dead lock was not recovered"

printf '%s\n' "ok   — thread-boundary.sh"
