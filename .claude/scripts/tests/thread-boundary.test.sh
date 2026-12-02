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
trap 'if [[ -f "$TMP/holder.pid" ]]; then kill -9 "$(cat "$TMP/holder.pid")" 2>/dev/null || true; fi; rm -rf "$TMP"' EXIT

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

# A lock whose recorded owner is gone is recovered.
sid="lock-dead"
mkdir -p "$THREAD_BOUNDARY_DIR/.lock-$sid"
printf '%s\n' 999999 >"$THREAD_BOUNDARY_DIR/.lock-$sid/pid"
run note-merge --session "$sid" --issue 3 >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "dead lock was not recovered"

# A holder that dies without removing the directory is the same recovery.
sid="lock-killed"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
python3 -c 'import os,sys,time; p=sys.argv[1]; os.makedirs(p); open(os.path.join(p,"pid"),"w").write(str(os.getpid())+"\n"); time.sleep(60)' "$lockdir" &
printf '%s\n' "$!" >"$TMP/holder.pid"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  [[ -s "$lockdir/pid" ]] && break
  sleep 0.05
done
[[ -s "$lockdir/pid" ]] || fail "holder did not write a pid"
kill -9 "$(cat "$TMP/holder.pid")" 2>/dev/null || true
wait "$(cat "$TMP/holder.pid")" 2>/dev/null || true
rm -f "$TMP/holder.pid"
run note-merge --session "$sid" --issue 4 >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "killed holder lock was not recovered"
jq -e '.last_merged_issue == 4' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "killed holder lock recorded the wrong state"

# No pid file, old enough to be abandoned: recover instead of wedging the session.
sid="lock-nopid"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
run note-merge --session "$sid" --issue 5 >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "pidless lock was not recovered"

# A pid file that is not a PID is the same abandoned lock.
sid="lock-badpid"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
printf '%s\n' 'not-a-pid' >"$lockdir/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
run note-merge --session "$sid" --issue 6 >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "unreadable pid lock was not recovered"

# A live PID with no recorded identity is not reused just because the lock
# directory is old. On Linux the wall-clock start moves with the clock.
sid="lock-reuse"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
printf '%s\n' "$$" >"$lockdir/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
if [[ -r "/proc/$$/stat" ]]; then
  "$SCRIPT" note-merge --session "$sid" --issue 7 >/dev/null 2>&1 &
  printf '%s\n' "$!" >"$TMP/holder.pid"
  sleep 0.4
  kill -0 "$(cat "$TMP/holder.pid")" 2>/dev/null || fail "legacy live lock was reclaimed"
  [[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "legacy live lock was stolen"
  kill "$(cat "$TMP/holder.pid")" 2>/dev/null || true
  wait "$(cat "$TMP/holder.pid")" 2>/dev/null || true
  rm -f "$TMP/holder.pid"
else
  run note-merge --session "$sid" --issue 7 >/dev/null
  [[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "reused pid lock was not recovered"
fi

# Recorded start time disagrees with the live process: reuse, even if the
# directory mtime is recent.
sid="lock-start"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
if [[ -r "/proc/$$/stat" ]]; then
  printf '%s\n%s\n' "$$" 't:1' >"$lockdir/pid"
else
  printf '%s\n%s\n' "$$" 'e:1' >"$lockdir/pid"
fi
run note-merge --session "$sid" --issue 8 >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "start-time mismatch was not recovered"

# An older lock stored a wall-clock epoch. A Linux tick identity is a
# different format, not a different process, so the live owner keeps it.
sid="lock-legacy-epoch"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
if [[ -r "/proc/$$/stat" ]]; then
  printf '%s\n%s\n' "$$" 1700000000 >"$lockdir/pid"
else
  epoch=$(ps -o lstart= -p "$$" | python3 -c 'import datetime,sys; text=" ".join(sys.stdin.read().split()); dt=datetime.datetime.strptime(text, "%a %b %d %H:%M:%S %Y"); sys.stdout.write(str(int(dt.timestamp())))')
  [[ "$epoch" =~ ^[0-9]+$ ]] || fail "could not read this shell's start time"
  printf '%s\n%s\n' "$$" "$epoch" >"$lockdir/pid"
fi
"$SCRIPT" note-merge --session "$sid" --issue 14 >/dev/null 2>&1 &
printf '%s\n' "$!" >"$TMP/holder.pid"
sleep 0.4
kill -0 "$(cat "$TMP/holder.pid")" 2>/dev/null || fail "legacy-epoch waiter exited early"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "legacy epoch was treated as a different process"
[[ -d "$lockdir" ]] || fail "legacy epoch lock was removed"
kill "$(cat "$TMP/holder.pid")" 2>/dev/null || true
wait "$(cat "$TMP/holder.pid")" 2>/dev/null || true
rm -f "$TMP/holder.pid"

# A fresh lock with no pid is recovered once it is five seconds old, so one
# call does not give up forever.
sid="lock-fresh"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
run note-merge --session "$sid" --issue 9 >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "fresh pidless lock was not recovered"

# A live owner keeps the lock. The waiter must not remove it or write state.
sid="lock-live"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
printf '%s\n' "$$" >"$lockdir/pid"
"$SCRIPT" note-merge --session "$sid" --issue 13 >/dev/null 2>&1 &
printf '%s\n' "$!" >"$TMP/holder.pid"
sleep 0.4
kill -0 "$(cat "$TMP/holder.pid")" 2>/dev/null || fail "live-lock waiter exited early"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "live lock was stolen"
[[ -d "$lockdir" ]] || fail "live lock was removed"
kill "$(cat "$TMP/holder.pid")" 2>/dev/null || true
wait "$(cat "$TMP/holder.pid")" 2>/dev/null || true
rm -f "$TMP/holder.pid"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "live lock was stolen after the waiter stopped"
[[ -d "$lockdir" ]] || fail "live lock was removed after the waiter stopped"

# One ready advisory, two concurrent callers: one notice and valid state.
sid="thread-race"
run note-merge --session "$sid" --issue 10 >/dev/null
"$SCRIPT" advise --session "$sid" --issue 11 >"$TMP/race1" 2>/dev/null &
race1=$!
"$SCRIPT" advise --session "$sid" --issue 11 >"$TMP/race2" 2>/dev/null &
race2=$!
wait "$race1" || fail "concurrent advise 1 failed"
wait "$race2" || fail "concurrent advise 2 failed"
want="A fresh thread would be cheaper — issue #10 already merged. Continuing here."
line1=$(cat "$TMP/race1")
line2=$(cat "$TMP/race2")
if [[ "$line1" == "$want" && -z "$line2" ]] || [[ "$line2" == "$want" && -z "$line1" ]]; then
  :
else
  fail "concurrent advisory mismatch: [$line1] [$line2]"
fi
jq -e '.advisory_emitted == true and .last_merged_issue == 10 and .close_hint_emitted == false' \
  "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "concurrent advisory left bad state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json")"

# A reclaimer paused after the final stale check keeps the gate. Another
# waiter must not rename the lock that was checked.
sid="reclaim-paused"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
printf '%s\n' 999999 >"$lockdir/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_LOCK_RENAME_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 21 >/dev/null &
holder=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.renaming" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.renaming" ]] || fail "paused reclaimer did not pause after the final stale check"
"$SCRIPT" note-merge --session "$sid" --issue 22 >/dev/null &
thief=$!
sleep 0.4
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "paused reclaimer lost the lock it had checked"
kill "$thief" 2>/dev/null || true
wait "$thief" 2>/dev/null || true
wait "$holder" || fail "paused reclaimer failed"
jq -e '.last_merged_issue == 21' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "paused reclaimer recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# A gate whose owner is already dead is not a live reclaimer. The next call
# removes it and still recovers the stale lock.
sid="reclaim-dead-gate"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.reclaim"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' 999999 >"$lockdir.reclaim/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
run note-merge --session "$sid" --issue 23 >/dev/null
jq -e '.last_merged_issue == 23' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "dead reclaim gate was not recovered"

# Two waiters see the same dead gate. The one that claims it may pause before
# removing it. The other must not delete that claim or the lock.
sid="reclaim-gate-race"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.reclaim"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' 999999 >"$lockdir.reclaim/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_GATE_DROP_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 24 >/dev/null &
dropper=$!
gate="$lockdir.reclaim"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -d "$gate.closed" ]] && break
  sleep 0.05
done
[[ -d "$gate.closed" ]] || fail "dead-gate claim was not taken"
"$SCRIPT" note-merge --session "$sid" --issue 25 >/dev/null &
other=$!
sleep 0.4
[[ -d "$gate.closed" ]] || fail "second waiter removed a claimed gate"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "second waiter took the lock during a claimed drop"
kill "$other" 2>/dev/null || true
wait "$other" 2>/dev/null || true
wait "$dropper" || fail "dead-gate dropper failed"
jq -e '.last_merged_issue == 24' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "claimed dead gate recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# A live pid written while the dropper is paused must keep the gate and the lock.
sid="reclaim-owner-arrives"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.reclaim"
printf '%s\n' 999999 >"$lockdir/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1)); os.utime(sys.argv[2], (1, 1))' "$lockdir" "$lockdir.reclaim"
THREAD_BOUNDARY_GATE_DROP_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 26 >/dev/null &
dropper=$!
gate="$lockdir.reclaim"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -s "$gate.closed/pid" ]] && break
  sleep 0.05
done
[[ -s "$gate.closed/pid" ]] || fail "dropper did not claim the pidless gate"
printf '%s\n' "$$" >"$gate/pid"
sleep 2.5
[[ -d "$gate" ]] || fail "dropper removed a gate whose owner had appeared"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "dropper took the lock after its owner appeared"
kill "$dropper" 2>/dev/null || true
wait "$dropper" 2>/dev/null || true
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "owner-arrives drop recorded a merge"

# A claimer that died inside gate/closed does not wedge the stale lock.
sid="reclaim-dead-closed"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.reclaim" "$lockdir.reclaim.closed"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' 999999 >"$lockdir.reclaim/pid"
printf '%s\n' 999999 >"$lockdir.reclaim.closed/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
run note-merge --session "$sid" --issue 27 >/dev/null
jq -e '.last_merged_issue == 27' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "dead closed claim was not recovered"

# The dropper has already passed its last stale check and is paused before
# the rename. A pid written in that window must be put back with the gate.
sid="reclaim-rename-hold"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.reclaim"
printf '%s\n' 999999 >"$lockdir/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1)); os.utime(sys.argv[2], (1, 1))' "$lockdir" "$lockdir.reclaim"
THREAD_BOUNDARY_GATE_DROP_RENAME_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 28 >/dev/null &
dropper=$!
gate="$lockdir.reclaim"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$gate.renaming" ]] && break
  sleep 0.05
done
[[ -f "$gate.renaming" ]] || fail "dropper did not pause after the final gate check"
printf '%s\n' "$$" >"$gate/pid"
sleep 2.5
[[ -d "$gate" ]] || fail "dropper removed a gate that became live after the final check"
[[ "$(sed -n '1p' "$gate/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "dropper left a gate whose pid was not restored"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "dropper took the lock after the gate owner appeared"
kill "$dropper" 2>/dev/null || true
wait "$dropper" 2>/dev/null || true
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "rename-hold drop recorded a merge"

# The first waiter publishes a replacement claim while the second is still
# paused. The second resume must leave that claim in place.
sid="reclaim-claim-race"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.reclaim" "$lockdir.reclaim.closed"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' 999999 >"$lockdir.reclaim/pid"
printf '%s\n' 999999 >"$lockdir.reclaim.closed/pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
claim="$lockdir.reclaim.closed"
THREAD_BOUNDARY_CLAIM_RENAME_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 30 >/dev/null &
second=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$claim.renaming.$second" ]] && break
  sleep 0.05
done
[[ -f "$claim.renaming.$second" ]] || fail "second dead-claim waiter did not pause"
THREAD_BOUNDARY_CLAIM_HELD_HOLD_SEC=8 "$SCRIPT" note-merge --session "$sid" --issue 29 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$claim.published-holding" ]] && break
  sleep 0.05
done
[[ -f "$claim.published-holding" ]] || fail "first waiter did not publish a replacement claim while the second was paused"
[[ ! -f "$claim.rename-done.$second" ]] || fail "second waiter retired the claim before it was released"
published=$(sed -n '1p' "$claim/pid" 2>/dev/null || true)
: >"$claim.renaming.$second.release"
[[ -n "$published" && "$published" != "999999" ]] || fail "published claim pid was not replaced"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$claim.rename-done.$second" ]] && break
  sleep 0.05
done
[[ -f "$claim.rename-done.$second" ]] || fail "second waiter did not finish its retirement attempt"
kill -0 "$first" 2>/dev/null || fail "first waiter released the claim before the second finished"
[[ "$(sed -n '1p' "$claim/pid" 2>/dev/null || true)" == "$published" ]] \
  || fail "second waiter discarded the published claim"
wait "$first" || fail "first dead-claim waiter failed"
wait "$second" || fail "second dead-claim waiter failed"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" != "999999" ]] \
  || fail "competing dead-claim recovery left the stale lock"

# The identity check exchanges the lock with a placeholder, so the path is
# never empty. A contender that would pause after mkdir cannot create that
# directory, and must not record a merge before or after the restore.
sid="reclaim-aside-hold"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_LOCK_ASIDE_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 31 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.aside-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.aside-holding" ]] || fail "reclaimer did not pause after exchanging the lock"
[[ -d "$lockdir" ]] || fail "lock path was vacant during the identity check"
held=$(printf '%s\n' "$lockdir".hold.* | head -n 1)
[[ -d "$held" ]] || fail "original lock was not held aside"
printf '%s\n' "$$" >"$held/pid"
THREAD_BOUNDARY_ACQUIRE_AFTER_MKDIR_HOLD_SEC=5 "$SCRIPT" note-merge --session "$sid" --issue 32 >/dev/null &
second=$!
sleep 0.4
[[ ! -f "$lockdir.mkdir-holding" ]] || fail "contender created the lock while it was being checked"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "a second acquire recorded a merge while the lock was aside"
sleep 2.2
[[ -d "$lockdir" ]] || fail "live lock was not restored"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "restored lock pid was not the owner that resumed"
sleep 3
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "contender recorded a merge after the restore window"
kill "$first" "$second" 2>/dev/null || true
wait "$first" 2>/dev/null || true
wait "$second" 2>/dev/null || true

# The owner passed the gate check and is paused before publishing its pid.
# A reclaimer swaps that pidless directory and holds the new lock. The owner
# must not record a merge when its write would land in the placeholder.
sid="reclaim-publish-hold"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_AFTER_GATE_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 33 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.gate-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.gate-holding" ]] || fail "owner did not pause after the gate check"
[[ ! -s "$lockdir/pid" ]] || fail "owner published a pid before the post-gate pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=10 "$SCRIPT" note-merge --session "$sid" --issue 34 >/dev/null &
reclaimer=$!
wait "$owner" || fail "paused owner failed"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "paused owner recorded a merge after its lock was reclaimed: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
wait "$reclaimer" || fail "reclaimer failed"
jq -e '.last_merged_issue == 34' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "reclaim during pid publication recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# The owner has passed its last path check and is paused before the write.
# The reclaimer installs a replacement during that pause. A pathname write
# would replace the live pid; the directory fd must not.
sid="reclaim-publish-write"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_WRITE_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 35 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.publish-write-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.publish-write-holding" ]] || fail "owner did not pause after its last path check"
[[ ! -s "$lockdir/pid" ]] || fail "owner published a pid before the write pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=10 "$SCRIPT" note-merge --session "$sid" --issue 36 >/dev/null &
reclaimer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.held-holding" ]] || fail "reclaimer did not hold the replacement lock"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "replacement pid was overwritten before the owner resumed"
wait "$owner" || fail "paused writer failed"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "resumed owner overwrote the replacement pid"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "paused writer recorded a merge: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
"$SCRIPT" note-merge --session "$sid" --issue 37 >/dev/null &
thief=$!
sleep 0.4
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "a third caller reclaimed the live replacement"
kill "$thief" 2>/dev/null || true
wait "$thief" 2>/dev/null || true
wait "$reclaimer" || fail "replacement holder failed"
jq -e '.last_merged_issue == 36' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "replacement holder recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# Publication failed. While this caller is paused before deleting its
# pidless directory, a reclaimer takes that path. The failed caller must
# not remove the replacement.
sid="reclaim-drop-hold"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_HOLD_SEC=2 \
  "$SCRIPT" note-merge --session "$sid" --issue 38 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-holding" ]] || fail "failed acquire did not pause before dropping its lock"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=10 "$SCRIPT" note-merge --session "$sid" --issue 39 >/dev/null &
reclaimer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.held-holding" ]] || fail "reclaimer did not hold the lock the failed acquire was dropping"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "replacement pid changed while the failed acquire was paused"
wait "$owner" || fail "failed acquire did not exit"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "failed acquire removed the replacement lock"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "failed acquire recorded a merge: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
wait "$reclaimer" || fail "replacement holder after a failed acquire failed"
jq -e '.last_merged_issue == 39' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "replacement after a failed acquire recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# The owner has created its private directory and is paused before opening
# it. The lock path is not published yet. A second caller may take that path.
# The paused owner must open its own directory, fail the rename, and leave
# the published pid alone.
sid="reclaim-before-open"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_BEFORE_OPEN_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 42 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.before-open-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.before-open-holding" ]] || fail "owner did not pause before opening its directory"
[[ ! -e "$lockdir" ]] || fail "lock path was published before the directory was opened"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=10 "$SCRIPT" note-merge --session "$sid" --issue 43 >/dev/null &
reclaimer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.held-holding" ]] || fail "second caller did not hold the lock path"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "paused owner opened the published lock"
wait "$owner" || fail "paused owner failed"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "paused owner replaced the published pid after opening its directory"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "paused owner recorded a merge: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
wait "$reclaimer" || fail "published lock holder failed"
jq -e '.last_merged_issue == 43' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "published lock recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# No python3. Linux still exchanges a dead lock through perl's renameat2.
# Darwin rejects that syscall, so this recovery is not required there.
if [[ "$(uname -s 2>/dev/null || true)" == Linux ]]; then
  sid="exchange-perl"
  lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
  mkdir -p "$lockdir"
  printf '%s\n' 999999 >"$lockdir/pid"
  THREAD_BOUNDARY_NO_PYTHON=1 run note-merge --session "$sid" --issue 44 >/dev/null
  jq -e '.last_merged_issue == 44' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
    || fail "perl exchange did not recover the dead lock: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
fi

# macOS without python3 must not issue the Linux renameat2 syscall. perl is
# present, and uname -m is x86_64, but uname -s is Darwin.
sid="exchange-darwin"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
printf '%s\n' 999999 >"$lockdir/pid"
bindir="$TMP/darwin-bin"
mkdir -p "$bindir"
cat >"$bindir/uname" <<'EOF'
#!/bin/sh
printf '%s\n' "$1" >>"${UNAME_LOG:?}"
case "$1" in
  -s) printf '%s\n' Darwin ;;
  -m) printf '%s\n' x86_64 ;;
esac
EOF
cat >"$bindir/perl" <<'EOF'
#!/bin/sh
printf '%s\n' perl >>"${PERL_LOG:?}"
exit 1
EOF
chmod +x "$bindir/uname" "$bindir/perl"
: >"$TMP/uname.log"
: >"$TMP/perl.log"
PATH="$bindir:$PATH" UNAME_LOG="$TMP/uname.log" PERL_LOG="$TMP/perl.log" \
  THREAD_BOUNDARY_NO_PYTHON=1 "$SCRIPT" note-merge --session "$sid" --issue 45 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -s "$TMP/uname.log" ]] && break
  sleep 0.05
done
[[ -s "$TMP/uname.log" ]] || fail "exchange did not ask for the operating system"
sleep 0.3
[[ ! -s "$TMP/perl.log" ]] || fail "Darwin exchange invoked perl: $(cat "$TMP/perl.log" 2>/dev/null || true)"
kill "$owner" 2>/dev/null || true
wait "$owner" 2>/dev/null || true
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == 999999 ]] \
  || fail "Darwin exchange changed the dead lock: $(cat "$lockdir/pid" 2>/dev/null || true)"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "Darwin exchange recorded a merge"

# A python3 whose body only asks for the Command Line Tools installer must
# not be executed. The real interpreter is used instead.
sid="python-stub"
bindir="$TMP/stub-bin"
mkdir -p "$bindir"
cat >"$bindir/uname" <<'EOF'
#!/bin/sh
case "$1" in
  -s) printf '%s\n' Darwin ;;
  *) command /usr/bin/uname "$@" ;;
esac
EOF
cat >"$bindir/python3" <<'EOF'
#!/bin/sh
printf '%s\n' ran >>"${STUB_LOG:?}"
exit 1
EOF
# The trampoline is identified by this text. The test must not run it.
printf '\n%s\n' 'xcode-select: note: no developer tools were found' >>"$bindir/python3"
chmod +x "$bindir/uname" "$bindir/python3"
: >"$TMP/stub.log"
PATH="$bindir:$PATH" STUB_LOG="$TMP/stub.log" \
  "$SCRIPT" note-merge --session "$sid" --issue 46 >/dev/null
[[ ! -s "$TMP/stub.log" ]] || fail "installer trampoline was executed"
jq -e '.last_merged_issue == 46' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "note-merge did not fall through to a real python3: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# The reclaimer dies while the original directory is aside. The next caller
# puts a live owner back and does not take the session.
sid="reclaim-died"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
printf '%s\n' 999999 >"$lockdir/pid"
THREAD_BOUNDARY_LOCK_ASIDE_HOLD_SEC=3 "$SCRIPT" note-merge --session "$sid" --issue 47 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.aside-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.aside-holding" ]] || fail "reclaimer did not pause with the lock aside"
hold=""
for hold in "$lockdir".hold.*; do
  [[ -d "$hold" ]] && break
  hold=""
done
[[ -n "$hold" && -d "$hold" ]] || fail "reclaimer did not leave the original directory aside"
printf '%s\n' "$$" >"$hold/pid"
kill -9 "$owner" 2>/dev/null || true
wait "$owner" 2>/dev/null || true
"$SCRIPT" note-merge --session "$sid" --issue 48 >/dev/null 2>&1 &
waiter=$!
sleep 0.4
kill -0 "$waiter" 2>/dev/null || fail "restored lock was taken after the reclaimer died"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "live owner was not restored: $(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "a waiter recorded a merge over the restored owner"
kill "$waiter" 2>/dev/null || true
wait "$waiter" 2>/dev/null || true

# Two waiters see the same dead placeholder and the same live aside. The
# second must not exchange the restored lock away while the first is paused.
sid="reclaim-restore-race"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
THREAD_BOUNDARY_RESTORE_GATE_HOLD_SEC=2 "$SCRIPT" note-merge --session "$sid" --issue 55 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore-gate-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-gate-holding" ]] || fail "first restorer did not take the restore gate"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "restore exchanged before the second waiter could arrive"
"$SCRIPT" note-merge --session "$sid" --issue 56 >/dev/null &
second=$!
sleep 1
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "second restorer changed the lock while the gate was held"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "a restorer recorded a merge over the live owner"
wait "$first" || fail "first restorer failed"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "cleanup deleted the restored owner"
kill "$second" 2>/dev/null || true
wait "$second" 2>/dev/null || true
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "second restorer recorded a merge"

# The restorer died after creating the gate and before the exchange. The
# next waiter must take that gate and put the live owner back.
sid="reclaim-restore-died"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1" "$lockdir.restore"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
printf '%s\n' 999998 >"$lockdir.restore/pid"
"$SCRIPT" note-merge --session "$sid" --issue 62 >/dev/null &
waiter=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] && break
  sleep 0.05
done
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "a dead restorer's gate left the live owner aside"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "a waiter recorded a merge over the restored owner"
kill "$waiter" 2>/dev/null || true
wait "$waiter" 2>/dev/null || true

# Two waiters both see the dead gate before either exchanges it. Neither
# deletes the other's gate by path, and the live aside is restored.
sid="reclaim-restore-stale-race"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1" "$lockdir.restore"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
printf '%s\n' 999998 >"$lockdir.restore/pid"
THREAD_BOUNDARY_RESTORE_STALE_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 74 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore-stale-holding.$first" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-stale-holding.$first" ]] || fail "first restorer did not pause on the stale gate"
THREAD_BOUNDARY_RESTORE_STALE_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 75 >/dev/null &
second=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore-stale-holding.$second" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-stale-holding.$second" ]] || fail "second restorer did not pause on the stale gate"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "a restorer exchanged the lock while both still saw the stale gate"
: >"$lockdir.restore-stale-holding.$first.release"
: >"$lockdir.restore-stale-holding.$second.release"
wait "$first" || fail "first stale-gate restorer failed"
wait "$second" || fail "second stale-gate restorer failed"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "two stale-gate restorers deleted the live owner"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "a stale-gate restorer recorded a merge"

# Publish failed, and the fd and nonce checks have passed. A replacement
# installed before the exchange must keep its pid.
sid="reclaim-drop-after"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 49 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "failed acquire did not pause after its checks"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=20 "$SCRIPT" note-merge --session "$sid" --issue 50 >/dev/null &
reclaimer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.held-holding" ]] || fail "reclaimer did not hold the lock during cleanup"
: >"$lockdir.drop-after-holding.release"
wait "$owner" || fail "cleanup owner did not finish"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "cleanup removed the replacement lock"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "cleanup owner recorded a merge"
wait "$reclaimer" || fail "replacement holder after cleanup failed"
jq -e '.last_merged_issue == 50' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "cleanup replacement recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# No python and no directory fd. Publishing must not write a pid by path.
sid="publish-closed"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
pdir="$TMP/nopy-publish"
mkdir -p "$pdir"
while IFS= read -r bin; do
  base="${bin##*/}"
  case "$base" in
    python|python[0-9]|python[0-9].*) continue ;;
  esac
  ln -s "$bin" "$pdir/$base" 2>/dev/null || true
done < <(find /usr/bin /bin -maxdepth 1 \( -type f -o -type l \) 2>/dev/null)
jq_bin=$(command -v jq || true)
if [[ -n "$jq_bin" ]]; then
  ln -sfn "$jq_bin" "$pdir/jq"
fi
PATH="$pdir" THREAD_BOUNDARY_NO_PROC_FD=1 "$SCRIPT" note-merge --session "$sid" --issue 51 >/dev/null
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "path publish recorded a merge: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
pid=$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)
if [[ "$pid" =~ ^[0-9]+$ ]]; then
  fail "path publish wrote an owner pid: $pid"
fi

# After the exchange the public path is the placeholder. A replacement
# acquired during that pause must not be deleted when cleanup resumes.
sid="reclaim-drop-exchanged"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_EXCHANGED_HOLD_SEC=3 \
  "$SCRIPT" note-merge --session "$sid" --issue 52 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-exchanged-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-exchanged-holding" ]] || fail "cleanup did not pause after the exchange"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=20 "$SCRIPT" note-merge --session "$sid" --issue 53 >/dev/null &
reclaimer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.held-holding" ]] || fail "reclaimer did not take the placeholder"
wait "$owner" || fail "exchange-pause owner did not finish"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "cleanup deleted the lock published during the exchange pause"
wait "$reclaimer" || fail "replacement holder after the exchange pause failed"
jq -e '.last_merged_issue == 53' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "exchange-pause replacement recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# Without renameat2 or renamex_np, publication must not fall through to a
# replacing rename.
sid="rename-closed"
THREAD_BOUNDARY_RENAME_NO_SYSCALL=1 "$SCRIPT" note-merge --session "$sid" --issue 54 >/dev/null
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "syscall-less rename recorded a merge"

# The pid was already read. A replacement published before removal must stay.
# The public path is left in place, so this does not depend on deleting it.
sid="reclaim-drop-decide"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_DECIDE_HOLD_SEC=3 \
  "$SCRIPT" note-merge --session "$sid" --issue 58 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-decide-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-decide-holding" ]] || fail "cleanup did not pause after reading the placeholder pid"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=20 "$SCRIPT" note-merge --session "$sid" --issue 59 >/dev/null &
reclaimer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.held-holding" ]] || fail "reclaimer did not take the lock after the pid read"
wait "$owner" || fail "pid-read owner did not finish"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$reclaimer" ]] \
  || fail "cleanup deleted the lock published after the pid read"
wait "$reclaimer" || fail "replacement holder after the pid read failed"
jq -e '.last_merged_issue == 59' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "pid-read replacement recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# No python. An existing directory must not be replaced, and a missing one
# is published with renameat2 RENAME_NOREPLACE rather than mv.
sid="rename-mv"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
printf '%s\n' "$$" >"$lockdir/pid"
THREAD_BOUNDARY_NO_PYTHON=1 "$SCRIPT" note-merge --session "$sid" --issue 60 >/dev/null
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "publish replaced a live lock without python"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "no-python publish recorded a merge over a live lock"
sid="rename-perl"
THREAD_BOUNDARY_NO_PYTHON=1 "$SCRIPT" note-merge --session "$sid" --issue 61 >/dev/null
jq -e '.last_merged_issue == 61' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "perl no-replace publish did not record the merge: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# Python is present, but libc has no renameat2 wrapper. Publication and a
# stale-lock exchange still go through the Linux syscall.
sid="rename-syscall"
THREAD_BOUNDARY_RENAME_NO_WRAPPER=1 "$SCRIPT" note-merge --session "$sid" --issue 91 >/dev/null
jq -e '.last_merged_issue == 91' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "syscall publish did not record the merge: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
sid="exchange-syscall"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir"
printf '%s\n' "999999" >"$lockdir/pid"
THREAD_BOUNDARY_RENAME_NO_WRAPPER=1 "$SCRIPT" note-merge --session "$sid" --issue 92 >/dev/null
jq -e '.last_merged_issue == 92' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "syscall exchange did not record the merge: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# The lock is created while the publisher is paused immediately before the
# rename. Publication must leave that directory in place.
sid="rename-before"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_BEFORE_RENAME_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 73 >/dev/null &
publisher=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.before-rename-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.before-rename-holding" ]] || fail "publisher did not pause before the rename"
[[ ! -e "$lockdir" ]] || fail "lock path existed before the pause"
mkdir -p "$lockdir"
printf '%s\n' "$$" >"$lockdir/pid"
: >"$lockdir.before-rename-holding.release"
sleep 0.4
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "publication replaced a directory created before the rename"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "publication recorded a merge over a directory created before the rename"
kill "$publisher" 2>/dev/null || true
wait "$publisher" 2>/dev/null || true

# The exchange moves a live replacement aside. A second caller takes the
# placeholder before rollback. The first replacement must come back, and the
# second caller must not record the merge.
sid="reclaim-rollback-live"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 THREAD_BOUNDARY_ROLLBACK_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 70 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "cleanup did not pause before the exchange"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=25 "$SCRIPT" note-merge --session "$sid" --issue 71 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.held-holding" ]] || fail "first replacement did not take the lock"
: >"$lockdir.drop-after-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-holding" ]] || fail "rollback did not pause before exchanging back"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=20 "$SCRIPT" note-merge --session "$sid" --issue 72 >/dev/null &
second=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && [[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$second" ]] && break
  sleep 0.05
done
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$second" ]] \
  || fail "second caller did not take the placeholder"
: >"$lockdir.rollback-holding.release"
wait "$owner" || fail "rollback owner did not finish"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] \
  || fail "rollback left the first replacement aside"
wait "$second" || fail "second caller failed"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" || "$(jq -r '.last_merged_issue' "$THREAD_BOUNDARY_DIR/$sid.json")" != "72" ]] \
  || fail "second caller recorded the merge: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
wait "$first" || fail "first replacement failed"
jq -e '.last_merged_issue == 71' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "first replacement recorded the wrong state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# Both callers are past the pid check. Cleanup moves the first aside and the
# second takes the public path. After the swap, only the restored owner writes.
sid="reclaim-commit-race"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 THREAD_BOUNDARY_ROLLBACK_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 78 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "commit-race cleanup did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_COMMIT_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 76 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.commit-holding.$first" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.commit-holding.$first" ]] || fail "first caller did not pause after the pid check"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] \
  || fail "first caller paused before it owned the lock"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "first caller wrote state before it was released"
: >"$lockdir.drop-after-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-holding" ]] || fail "commit-race rollback did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_COMMIT_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 77 >/dev/null &
second=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.commit-holding.$second" ]] && [[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$second" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.commit-holding.$second" ]] || fail "second caller did not pause after the pid check"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$second" ]] \
  || fail "second caller did not own the public path while the first was aside"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "a caller wrote state while both were past the check"
: >"$lockdir.rollback-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] && break
  sleep 0.05
done
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] \
  || fail "rollback did not put the first caller back before either wrote"
: >"$lockdir.commit-holding.$first.release"
: >"$lockdir.commit-holding.$second.release"
wait "$first" || fail "first caller past the pid check failed"
wait "$second" || fail "second caller past the pid check failed"
wait "$owner" || fail "commit-race cleanup owner failed"
jq -e '.last_merged_issue == 76' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "the caller left aside recorded state: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"

# The first restorer is past its gate check and has not exchanged the lock.
# The second restorer, which also passed the stale check, must not delete
# the live aside.
sid="reclaim-restore-exchange"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1" "$lockdir.restore"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
printf '%s\n' 999998 >"$lockdir.restore/pid"
THREAD_BOUNDARY_RESTORE_STALE_WAIT=1 THREAD_BOUNDARY_RESTORE_EXCHANGE_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 83 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore-stale-holding.$first" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-stale-holding.$first" ]] || fail "first restorer did not pause on the stale gate"
THREAD_BOUNDARY_RESTORE_STALE_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 84 >/dev/null &
second=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore-stale-holding.$second" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-stale-holding.$second" ]] || fail "second restorer did not pause on the stale gate"
: >"$lockdir.restore-stale-holding.$first.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.restore-exchange-holding.$first" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-exchange-holding.$first" ]] || fail "first restorer did not pause after the gate check"
: >"$lockdir.restore-stale-holding.$second.release"
live=0
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] && live=1
for d in "$lockdir".hold.*; do
  [[ -d "$d" && "$(sed -n '1p' "$d/pid" 2>/dev/null || true)" == "$$" ]] && live=1
done
[[ "$live" == 1 ]] || fail "live owner disappeared while the first restorer was past the gate check"
: >"$lockdir.restore-exchange-holding.$first.release"
wait "$first" || fail "first restorer past the gate check failed"
wait "$second" || fail "second restorer past the stale gate failed"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "restorers past the gate check deleted the live owner"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "a restorer recorded a merge"

# A new directory appears before the failed swap is restored. It must stay
# itself: the live lock is not moved inside it.
sid="reclaim-rollback-nest"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 \
  THREAD_BOUNDARY_ROLLBACK_WAIT=1 THREAD_BOUNDARY_ROLLBACK_TAKE_WAIT=1 \
  THREAD_BOUNDARY_ROLLBACK_SWAP_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 80 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "nest cleanup did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC=25 "$SCRIPT" note-merge --session "$sid" --issue 81 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.held-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.held-holding" ]] || fail "nest first caller did not take the lock"
: >"$lockdir.drop-after-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-holding" ]] || fail "nest rollback did not pause"
: >"$lockdir.rollback-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-take-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-take-holding" ]] || fail "nest rollback did not pause before the exchange"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_COMMIT_WRITE_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 82 >/dev/null &
second=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.commit-write-holding" && "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$second" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.commit-write-holding" ]] || fail "second caller did not pause after the pre-write check"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$second" ]] \
  || fail "second caller did not acquire before restoration"
: >"$lockdir.rollback-take-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-swap-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-swap-holding" ]] || fail "rollback did not pause before restoring the swapped lock"
rm -rf "$lockdir"
mkdir -p "$lockdir"
printf '%s\n' sentinel >"$lockdir/pid"
: >"$lockdir.rollback-swap-holding.release"
sleep 0.3
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "sentinel" ]] \
  || fail "restoration replaced the new lock: $(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)"
kill "$owner" 2>/dev/null || true
wait "$owner" 2>/dev/null || true
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
"$SCRIPT" note-merge --session "$sid" --issue 90 >/dev/null &
third=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] && break
  sleep 0.05
done
jq -e '.last_merged_issue == 90' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "new owner did not commit while the displaced lock was aside: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
: >"$lockdir.commit-write-holding.release"
wait "$second" || fail "displaced caller failed"
jq -e '.last_merged_issue == 90' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "displaced caller erased the new owner's update: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
wait "$third" || fail "new owner failed"
kept=0
for d in "$lockdir".hold.*; do
  [[ -d "$d" && "$(sed -n '1p' "$d/pid" 2>/dev/null || true)" == "$second" ]] || continue
  kept=1
  base=$(basename "$d")
  [[ ! -d "$lockdir/$base" ]] || fail "restoration moved the live lock inside the new directory"
done
[[ "$kept" == 1 ]] || fail "the acquired lock disappeared during restoration"
kill "$first" 2>/dev/null || true
wait "$first" 2>/dev/null || true

# A is past the pre-write check. B commits after the swap. A's resume must
# leave B's update in place.
sid="reclaim-commit-write"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 THREAD_BOUNDARY_ROLLBACK_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 85 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "write-race cleanup did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_COMMIT_WRITE_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 86 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.commit-write-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.commit-write-holding" ]] || fail "first caller did not pause after the pre-write check"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "first caller wrote before the pause ended"
: >"$lockdir.drop-after-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-holding" ]] || fail "write-race rollback did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
"$SCRIPT" note-merge --session "$sid" --issue 87 >/dev/null &
second=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] && break
  sleep 0.05
done
jq -e '.last_merged_issue == 87' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "second caller did not commit after the swap: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
: >"$lockdir.commit-write-holding.release"
wait "$first" || fail "first caller resumed from the pre-write pause failed"
wait "$second" || fail "second caller failed"
jq -e '.last_merged_issue == 87' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "first caller erased the restored owner's update: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
: >"$lockdir.rollback-holding.release"
wait "$owner" || fail "write-race cleanup owner failed"

# A is past the release ownership check, before the shared-file copy.
# B commits during that pause. A's resume must leave B's update in place.
sid="reclaim-release-copy"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 THREAD_BOUNDARY_ROLLBACK_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 94 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "release-copy cleanup did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_RELEASE_COPY_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 95 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.release-copy-holding" && "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.release-copy-holding" ]] || fail "first caller did not pause after the release check"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] \
  || fail "first caller did not own the lock at the release check"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "first caller published before the release pause ended"
: >"$lockdir.drop-after-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-holding" ]] || fail "release-copy rollback did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
"$SCRIPT" note-merge --session "$sid" --issue 96 >/dev/null &
second=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] && break
  sleep 0.05
done
jq -e '.last_merged_issue == 96' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "second caller did not commit during the release pause: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
: >"$lockdir.release-copy-holding.release"
wait "$first" || fail "first caller resumed from the release pause failed"
wait "$second" || fail "second caller failed"
jq -e '.last_merged_issue == 96' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "first caller erased the state committed during the release pause: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
: >"$lockdir.rollback-holding.release"
wait "$owner" || fail "release-copy cleanup owner failed"

# A is past the second ownership check. B commits and releases before A
# copies. There is no public state file left to restore, so A's copy must
# not run.
sid="reclaim-release-publish"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 THREAD_BOUNDARY_ROLLBACK_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 98 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "release-publish cleanup did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_RELEASE_PUBLISH_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 99 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.release-publish-holding" && "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.release-publish-holding" ]] || fail "first caller did not pause after the second ownership check"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] \
  || fail "first caller did not own the lock at the second check"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "first caller published before the second check's pause ended"
: >"$lockdir.drop-after-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-holding" ]] || fail "release-publish rollback did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
"$SCRIPT" note-merge --session "$sid" --issue 100 >/dev/null &
second=$!
wait "$second" || fail "second caller did not release during the publish pause"
jq -e '.last_merged_issue == 100' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "second caller did not commit before release: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
[[ ! -d "$lockdir" || "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" != "$second" ]] \
  || fail "second caller was still the public lock after release"
: >"$lockdir.release-publish-holding.release"
wait "$first" || fail "first caller resumed from the publish pause failed"
jq -e '.last_merged_issue == 100' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "first caller erased the released owner's update: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
: >"$lockdir.rollback-holding.release"
wait "$owner" || fail "release-publish cleanup owner failed"

# Publication has checked ownership. The pause is inside that function,
# before the copy. B commits and releases before A resumes. The copy
# must not write.
sid="reclaim-release-after"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 THREAD_BOUNDARY_ROLLBACK_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 102 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "release-after cleanup did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
THREAD_BOUNDARY_RELEASE_AFTER_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 103 >/dev/null &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.release-after-holding" && "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.release-after-holding" ]] || fail "first caller did not pause between the final check and publication"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$first" ]] \
  || fail "first caller did not own the lock after the final check"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "first caller published before the pause ended"
: >"$lockdir.drop-after-holding.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.rollback-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.rollback-holding" ]] || fail "release-after rollback did not pause"
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$lockdir"
"$SCRIPT" note-merge --session "$sid" --issue 104 >/dev/null &
second=$!
wait "$second" || fail "second caller did not release after the final check"
jq -e '.last_merged_issue == 104' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "second caller did not commit after the final check: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
: >"$lockdir.release-after-holding.release"
wait "$first" || fail "first caller resumed from the final-check pause failed"
jq -e '.last_merged_issue == 104' "$THREAD_BOUNDARY_DIR/$sid.json" >/dev/null \
  || fail "first caller published over the released owner: $(cat "$THREAD_BOUNDARY_DIR/$sid.json" 2>/dev/null || true)"
: >"$lockdir.rollback-holding.release"
wait "$owner" || fail "release-after cleanup owner failed"

# After the exchange, a second restorer swaps the live lock back aside.
# Cleanup must re-read before it deletes or exchanges, and put the live
# owner back.
sid="reclaim-restore-cleanup"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
THREAD_BOUNDARY_RESTORE_CLEANUP_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 88 >/dev/null &
restorer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.restore-cleanup-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-cleanup-holding.$restorer" ]] || fail "restorer did not pause before cleanup"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "restorer did not put the live owner back before cleanup"
python3 -c 'import ctypes, os, sys
src, dest = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
fn = libc.renameat2
fn.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
raise SystemExit(0 if fn(-100, os.fsencode(src), -100, os.fsencode(dest), 2) == 0 else 1)' \
  "$lockdir" "$lockdir.hold.999999-1"
[[ "$(sed -n '1p' "$lockdir.hold.999999-1/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "cleanup test did not move the live owner aside"
: >"$lockdir.restore-cleanup-holding.$restorer.release"
wait "$restorer" || fail "restorer failed after the directories were swapped"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "cleanup deleted or left the live owner aside: $(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)"
[[ ! -f "$THREAD_BOUNDARY_DIR/$sid.json" ]] || fail "cleanup restorer recorded a merge"

# The restorer has passed the gate check and is about to drop the gate.
# A successor published during that pause must still be there afterwards,
# and the live aside must not be deleted.
sid="reclaim-release-ours"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
printf '%s\n' keep >"$lockdir.hold.999999-1/owner-mark"
THREAD_BOUNDARY_RESTORE_EXCHANGE_WAIT=1 THREAD_BOUNDARY_RELEASE_OURS_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 93 >/dev/null &
restorer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.restore-exchange-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-exchange-holding.$restorer" ]] || fail "restorer did not pause before the lock exchange"
printf '%s\n' "$$" >"$lockdir/pid"
: >"$lockdir.restore-exchange-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-ours-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-ours-holding.$restorer" ]] || fail "restorer did not pause after the gate check"
mkdir -p "$lockdir.sentinel"
printf '%s\n' sentinel >"$lockdir.sentinel/pid"
printf '%s\n' keep >"$lockdir.sentinel/keep"
python3 -c 'import ctypes, os, sys
src, dest = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
fn = libc.renameat2
fn.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
raise SystemExit(0 if fn(-100, os.fsencode(src), -100, os.fsencode(dest), 2) == 0 else 1)' \
  "$lockdir.sentinel" "$lockdir.restore"
: >"$lockdir.restore.release-ours-holding.$restorer.release"
sleep 0.3
kept=0
[[ -f "$lockdir.restore/keep" ]] && kept=1
for d in "$lockdir.restore".rel.*; do
  [[ -f "$d/keep" ]] && kept=1
done
[[ "$kept" == 1 ]] || fail "gate release deleted the successor"
[[ -f "$lockdir.hold.999999-1/owner-mark" ]] || fail "gate release deleted the live aside"
kill "$restorer" 2>/dev/null || true
wait "$restorer" 2>/dev/null || true

# The placeholder nonce matched. A successor published before the path is
# moved aside must stay, and the live aside must not be deleted.
sid="reclaim-release-trash"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
printf '%s\n' keep >"$lockdir.hold.999999-1/owner-mark"
THREAD_BOUNDARY_RESTORE_EXCHANGE_WAIT=1 THREAD_BOUNDARY_RELEASE_OURS_WAIT=1 \
  THREAD_BOUNDARY_RELEASE_TRASH_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 97 >/dev/null &
restorer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.restore-exchange-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-exchange-holding.$restorer" ]] || fail "trash restorer did not pause before the lock exchange"
printf '%s\n' "$$" >"$lockdir/pid"
: >"$lockdir.restore-exchange-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-ours-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-ours-holding.$restorer" ]] || fail "trash restorer did not pause after the gate check"
: >"$lockdir.restore.release-ours-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-trash-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-trash-holding.$restorer" ]] || fail "restorer did not pause before removing the placeholder"
mkdir -p "$lockdir.sentinel"
printf '%s\n' sentinel >"$lockdir.sentinel/pid"
printf '%s\n' keep >"$lockdir.sentinel/keep"
python3 -c 'import ctypes, os, sys
src, dest = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
fn = libc.renameat2
fn.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
raise SystemExit(0 if fn(-100, os.fsencode(src), -100, os.fsencode(dest), 2) == 0 else 1)' \
  "$lockdir.sentinel" "$lockdir.restore"
: >"$lockdir.restore.release-trash-holding.$restorer.release"
sleep 0.3
[[ -f "$lockdir.restore/keep" ]] || fail "placeholder removal deleted the successor"
[[ -f "$lockdir.hold.999999-1/owner-mark" ]] || fail "placeholder removal deleted the live aside"
kill "$restorer" 2>/dev/null || true
wait "$restorer" 2>/dev/null || true

# The nonce check has passed. mv carries a successor away, and a new gate
# appears on the public path before that successor is put back. The
# successor must end on the public path, not left in trash.
sid="reclaim-release-restore"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
printf '%s\n' keep >"$lockdir.hold.999999-1/owner-mark"
THREAD_BOUNDARY_RESTORE_EXCHANGE_WAIT=1 THREAD_BOUNDARY_RELEASE_OURS_WAIT=1 \
  THREAD_BOUNDARY_RELEASE_MV_WAIT=1 THREAD_BOUNDARY_RELEASE_RESTORE_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 101 >/dev/null &
restorer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.restore-exchange-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-exchange-holding.$restorer" ]] || fail "restore restorer did not pause before the lock exchange"
printf '%s\n' "$$" >"$lockdir/pid"
: >"$lockdir.restore-exchange-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-ours-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-ours-holding.$restorer" ]] || fail "restore restorer did not pause after the gate check"
: >"$lockdir.restore.release-ours-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-mv-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-mv-holding.$restorer" ]] || fail "restorer did not pause after the nonce check"
mkdir -p "$lockdir.sentinel"
printf '%s\n' sentinel >"$lockdir.sentinel/pid"
printf '%s\n' keep >"$lockdir.sentinel/keep"
python3 -c 'import ctypes, os, sys
src, dest = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
fn = libc.renameat2
fn.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
raise SystemExit(0 if fn(-100, os.fsencode(src), -100, os.fsencode(dest), 2) == 0 else 1)' \
  "$lockdir.sentinel" "$lockdir.restore"
: >"$lockdir.restore.release-mv-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-restore-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-restore-holding.$restorer" ]] || fail "restorer did not pause before putting the moved gate back"
mkdir -p "$lockdir.restore"
printf '%s\n' third >"$lockdir.restore/third"
: >"$lockdir.restore.release-restore-holding.$restorer.release"
sleep 0.3
[[ -f "$lockdir.restore/keep" ]] || fail "moved successor was left off the public gate"
third_kept=0
[[ -f "$lockdir.restore/third" ]] && third_kept=1
for d in "$lockdir.restore".trash.*; do
  [[ -f "$d/third" ]] && third_kept=1
done
[[ "$third_kept" == 1 ]] || fail "placeholder restoration deleted the new gate"
[[ -f "$lockdir.hold.999999-1/owner-mark" ]] || fail "placeholder restoration deleted the live aside"
kill "$restorer" 2>/dev/null || true
wait "$restorer" 2>/dev/null || true

# A third restorer creates the public gate and passes its lock checks.
# The first restorer then exchanges that gate aside. The third restorer
# must not exchange the lock, and the live aside must stay.
sid="reclaim-restore-displace"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
printf '%s\n' keep >"$lockdir.hold.999999-1/owner-mark"
THREAD_BOUNDARY_RESTORE_EXCHANGE_WAIT=1 THREAD_BOUNDARY_RELEASE_OURS_WAIT=1 \
  THREAD_BOUNDARY_RELEASE_MV_WAIT=1 THREAD_BOUNDARY_RELEASE_RESTORE_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 105 >/dev/null &
restorer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.restore-exchange-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-exchange-holding.$restorer" ]] || fail "displace restorer did not pause before the lock exchange"
printf '%s\n' "$$" >"$lockdir/pid"
: >"$lockdir.restore-exchange-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-ours-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-ours-holding.$restorer" ]] || fail "displace restorer did not reach gate release"
: >"$lockdir.restore.release-ours-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-mv-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-mv-holding.$restorer" ]] || fail "displace restorer did not pause before the move"
mkdir -p "$lockdir.sentinel"
printf '%s\n' sentinel >"$lockdir.sentinel/pid"
printf '%s\n' keep >"$lockdir.sentinel/keep"
python3 -c 'import ctypes, os, sys
src, dest = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
fn = libc.renameat2
fn.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
raise SystemExit(0 if fn(-100, os.fsencode(src), -100, os.fsencode(dest), 2) == 0 else 1)' \
  "$lockdir.sentinel" "$lockdir.restore"
: >"$lockdir.restore.release-mv-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore.release-restore-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore.release-restore-holding.$restorer" ]] || fail "displace restorer did not pause before restoration"
printf '%s\n' 999999 >"$lockdir/pid"
THREAD_BOUNDARY_RESTORE_COMMIT_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 106 >/dev/null &
third=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.restore-commit-holding.$third" && "$(sed -n '1p' "$lockdir.restore/pid" 2>/dev/null || true)" == "$third" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-commit-holding.$third" ]] || fail "third restorer did not pause after its lock checks"
[[ "$(sed -n '1p' "$lockdir.restore/pid" 2>/dev/null || true)" == "$third" ]] \
  || fail "third restorer did not own the gate after its lock checks"
: >"$lockdir.restore.release-restore-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.restore/keep" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore/keep" ]] || fail "displaced gate was not put back on the public path"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "third restorer exchanged the lock while its gate was still public"
: >"$lockdir.restore-commit-holding.$third.release"
sleep 0.3
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "999999" ]] \
  || fail "displaced restorer exchanged the lock: $(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)"
[[ -f "$lockdir.hold.999999-1/owner-mark" ]] || fail "displaced restorer deleted the live aside"
kill "$restorer" "$third" 2>/dev/null || true
wait "$restorer" 2>/dev/null || true
wait "$third" 2>/dev/null || true

# After the delete decision, another restorer can swap the live owner onto
# the aside path. Cleanup must put that owner back and must not delete it.
sid="reclaim-restore-delete"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
mkdir -p "$lockdir" "$lockdir.hold.999999-1"
printf '%s\n' 999999 >"$lockdir/pid"
printf '%s\n' "$$" >"$lockdir.hold.999999-1/pid"
printf '%s\n' keep >"$lockdir.hold.999999-1/owner-mark"
THREAD_BOUNDARY_RESTORE_DELETE_WAIT=1 "$SCRIPT" note-merge --session "$sid" --issue 107 >/dev/null &
restorer=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; do
  [[ -f "$lockdir.restore-delete-holding.$restorer" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.restore-delete-holding.$restorer" ]] || fail "restorer did not pause before deleting the aside"
[[ -f "$lockdir/owner-mark" ]] || fail "restorer did not put the live owner on the public path before the delete"
python3 -c 'import ctypes, os, sys
src, dest = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
fn = libc.renameat2
fn.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
raise SystemExit(0 if fn(-100, os.fsencode(src), -100, os.fsencode(dest), 2) == 0 else 1)' \
  "$lockdir" "$lockdir.hold.999999-1"
: >"$lockdir.restore-delete-holding.$restorer.release"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir/owner-mark" ]] && break
  sleep 0.05
done
[[ -f "$lockdir/owner-mark" ]] || fail "cleanup deleted the live owner after it was swapped onto the aside"
[[ "$(sed -n '1p' "$lockdir/pid" 2>/dev/null || true)" == "$$" ]] \
  || fail "cleanup left the live owner off the public path"
kill "$restorer" 2>/dev/null || true
wait "$restorer" 2>/dev/null || true

# A test wait that nobody releases must fail the process. acquire's command
# substitution would otherwise turn that exit into success.
sid="wait-timeout"
lockdir="$THREAD_BOUNDARY_DIR/.lock-$sid"
THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL=1 THREAD_BOUNDARY_DROP_AFTER_WAIT=1 \
  "$SCRIPT" note-merge --session "$sid" --issue 79 >/dev/null &
owner=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  [[ -f "$lockdir.drop-after-holding" ]] && break
  sleep 0.05
done
[[ -f "$lockdir.drop-after-holding" ]] || fail "timeout waiter did not pause"
rc=0
wait "$owner" || rc=$?
[[ "$rc" -ne 0 ]] || fail "timed-out test wait exited 0"
[[ -f "$THREAD_BOUNDARY_DIR/$sid.wait-timed-out" ]] || fail "timeout did not record a marker"

printf '%s\n' "ok   — thread-boundary.sh"
