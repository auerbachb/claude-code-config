#!/usr/bin/env bash
# catalog: tests — Lock-free execution-pause --status: seqlock generation, four pause interleavings, fail-closed reads
#
# Issue #2587. `--status` takes no state lock. Activate and clear set a
# per-scope generation odd before their first write and even after their last.
# Status retries while that generation is odd or changes, then fails closed.
# Isolated HOME: a local run must not touch the operator's state file.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
GATE="$ROOT/.claude/scripts/execution-pause.sh"
HOOK="$ROOT/.claude/hooks/pause-launch-gate.sh"
SS="$ROOT/.claude/scripts/session-state.sh"
LOCK_LIB="$ROOT/.claude/scripts/state-lock.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/execution-pause-status-2587.XXXXXX")"
PIDFILE="$TMP/pids"
: > "$PIDFILE"
cleanup() {
  local pid
  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    kill -9 "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done < "$PIDFILE"
  rm -rf -- "$TMP"
}
trap cleanup EXIT
export HOME="$TMP/home"
export CLAUDE_EXECUTION_PAUSE_MARKER_DIR="$TMP/markers"
unset CLAUDE_EXECUTION_PAUSE_LAUNCH_CHECK CLAUDE_EXECUTION_PAUSE_SYNC_DIR \
  CLAUDE_EXECUTION_PAUSE_SEQ_DIR CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S \
  CLAUDE_EXECUTION_PAUSE_SEQ_RETRIES CLAUDE_STATE_LOCK_HELD CLAUDE_STATE_LOCK_TOKEN
mkdir -p "$HOME/.claude" "$CLAUDE_EXECUTION_PAUSE_MARKER_DIR"
STATE="$HOME/.claude/session-state.json"
SEQ_DIR="$HOME/.claude/execution-pause-sequences"
SYNC="$TMP/sync"
mkdir -p "$SYNC"
REPO=owner/repo
SID=11111111-1111-4111-8111-111111111111
LEGACY=legacy-session-2587

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "FAIL: $1" >&2; }
note_pid() { printf '%s\n' "$1" >> "$PIDFILE"; }
forget_pid() {
  local pid="$1" kept="" line
  while IFS= read -r line; do
    [[ "$line" == "$pid" ]] && continue
    kept="${kept}${line}"$'\n'
  done < "$PIDFILE"
  printf '%s' "$kept" > "$PIDFILE"
}

sha() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi
}
scope_hash() { printf '%s\0%s' "$REPO" "$1" | sha; }
marker_of() { printf '%s/claude-execution-pause-v2-%s' "$CLAUDE_EXECUTION_PAUSE_MARKER_DIR" "$(scope_hash "$1")"; }
seq_of() { printf '%s/claude-execution-pause-seq-%s' "$SEQ_DIR" "$(scope_hash "$1")"; }
now_ms() { python3 -c 'import time; print(int(time.time()*1000))'; }

reset() {
  rm -f "$STATE" 2>/dev/null || true
  rm -rf "$STATE.lock" "$CLAUDE_EXECUTION_PAUSE_MARKER_DIR" "$SEQ_DIR" "$SYNC"
  mkdir -p "$CLAUDE_EXECUTION_PAUSE_MARKER_DIR" "$HOME/.claude" "$SYNC"
}
write_state() { printf '%s\n' "$1" > "$STATE"; }
seq_value() {
  local line=""
  [[ -f "$(seq_of "$SID")" ]] || { printf 'missing\n'; return 0; }
  IFS= read -r line < "$(seq_of "$SID")" || true
  printf '%s\n' "$line"
}

run_status() { # launch(0/1) [session] -> "<rc>|<stdout>"
  local launch="$1" session="${2:-$SID}" out rc=0 envs=()
  [[ "$launch" == 1 ]] && envs+=(CLAUDE_EXECUTION_PAUSE_LAUNCH_CHECK=1)
  out="$(env -u CLAUDE_EXECUTION_PAUSE_SYNC_DIR ${envs[@]+"${envs[@]}"} \
    "$GATE" --repo "$REPO" --status --session "$session" 2>/dev/null)" || rc=$?
  printf '%s|%s' "$rc" "$out"
}
expect_status() { # name launch expected
  local got
  got="$(run_status "$2")"
  if [[ "$got" == "$3" ]]; then pass; else fail "$1: got [$got], expected [$3]"; fi
}

arm_point() {
  rm -f "$SYNC/$1.reached" "$SYNC/$1.go"
  mkfifo "$SYNC/$1.reached" "$SYNC/$1.go"
}
wait_point() {
  local line="" pid i=0 out="$SYNC/$1.line"
  # Opening a FIFO blocks before `read -t` starts, so bound the open itself.
  # No `timeout`: GitHub's macOS runners do not ship it (issue #2799). A
  # background reader polled for 15s works on both Linux and macOS.
  cat -- "$SYNC/$1.reached" > "$out" 2>/dev/null &
  pid=$!
  note_pid "$pid"
  while kill -0 "$pid" 2>/dev/null && (( i < 300 )); do
    i=$((i + 1))
    sleep 0.05
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    forget_pid "$pid"
    fail "timed out waiting for $1"
    return 1
  fi
  wait "$pid" 2>/dev/null || true
  forget_pid "$pid"
  IFS= read -r line < "$out" || true
  [[ "$line" == reached ]] || fail "$1 announced [$line]"
}
go_point() {
  local pid i=0
  printf 'go\n' > "$SYNC/$1.go" &
  pid=$!
  note_pid "$pid"
  while (( i < 50 )); do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" || fail "could not release $1"
      forget_pid "$pid"
      return 0
    fi
    i=$((i + 1))
    sleep 0.05
  done
  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  forget_pid "$pid"
  fail "timed out releasing $1"
  return 1
}

# Drop the inherited EXIT trap: bash shows the parent's trap in a subshell,
# and a holder that ran it would delete $TMP.
# Starts in this shell, not a command substitution: a substitution subshell
# would exit and SIGHUP the holder before the test could observe the lock.
hold_lock() { # seconds
  (
    trap - EXIT
    # shellcheck source=../state-lock.sh
    source "$LOCK_LIB"
    state_lock_acquire "$STATE" 10 || exit 1
    sleep "$1"
    state_lock_release
  ) &
  HOLDER=$!
  note_pid "$HOLDER"
}

# --- steady state ----------------------------------------------------------
reset
expect_status "missing state file" 0 "0|inactive"
expect_status "missing state file (launch check)" 1 "0|inactive"
reset
write_state '{}'
expect_status "empty object" 0 "0|inactive"
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" '{repos:{($r):{execution_pauses:{($s):{active:true}}}}}')"
expect_status "active record" 0 "0|active"
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" '{repos:{($r):{execution_pauses:{($s):{active:false}}}}}')"
expect_status "inactive record" 0 "0|inactive"
printf '{}\n' > "$(marker_of "$SID")"
expect_status "marker wins over inactive state" 0 "0|active"
reset
write_state 'not json{'
expect_status "invalid JSON fails closed" 0 "0|active"
reset
write_state ''
expect_status "empty file fails closed" 0 "0|active"
reset
write_state '{}{}'
expect_status "two documents fail closed" 0 "0|active"
reset
write_state '{}'
mkdir -p "$SEQ_DIR"
printf '1\n' > "$(seq_of "$SID")"
expect_status "torn generation fails closed" 0 "0|active"
reset
write_state '{}'
mkdir -p "$SEQ_DIR"
printf '1\nabc\n' > "$(seq_of "$SID")"
expect_status "invalid generation fails closed" 0 "0|active"
reset
write_state '{}'
mkdir -p "$SEQ_DIR"
printf '2\n%s\njunk' "$(date +%s)" > "$(seq_of "$SID")"
expect_status "generation with trailing junk fails closed" 0 "0|active"
printf '2\n%s\n' "$(date +%s)" > "$(seq_of "$SID")"
expect_status "two-line generation stays inactive" 0 "0|inactive"
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" '{repos:{($r):{execution_pauses:{($s):{active:"false"}}}}}')"
expect_status "string false fails closed" 0 "0|active"

# Consistent absence stays inactive. A read that loses the file during a
# transition is covered with the generation hook below.
reset
if [[ ! -e "$STATE.lock" ]]; then pass; else fail "uncontended status created a state lock"; fi

# --- legacy rearming hold (launch check only) ------------------------------
native_token() { printf '%s\0%s' "$(scope_hash "$SID")" "$(jq -cS . <<< "$1")" | sha; }
NULL_TOKEN="$(native_token null)"
REARMING="$(jq -nc --arg l "$LEGACY" '[{session_id:$l,status:"rearming"}]')"
BINDING="$(jq -nc --arg l "$LEGACY" --arg t "$NULL_TOKEN" '{legacy:$l,native_token:$t}')"
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" --arg l "$LEGACY" --argjson b "$BINDING" --argjson t "$REARMING" \
  '{repos:{($r):{legacy_end_resume_scopes:{($s):$b}, background_tasks:$t, execution_pauses:{($l):{active:true}}}}}')"
expect_status "legacy hold is not a normal status" 0 "0|inactive"
expect_status "legacy hold blocks a launch check" 1 "0|active"
reset
write_state '{}'
expect_status "no legacy binding" 1 "0|inactive"

# --- uncontended inactive stays fast, and a held lock does not refuse ------
reset
write_state '{}'
T0="$(now_ms)"
FAST="$(run_status 1)"
T1="$(now_ms)"
if [[ "$FAST" == "0|inactive" ]]; then pass; else fail "fast inactive path: got [$FAST]"; fi
# Wall-clock bounds share the runner with CPU-heavy suites (ai-quotas runs
# every fixture group at once), so they sit below the real limits, not near
# an idle timing: the 5s lock hold below and the 3500ms hook budget.
if (( T1 - T0 < 3000 )); then pass; else fail "uncontended inactive took $((T1 - T0))ms"; fi
if [[ ! -d "$STATE.lock" ]]; then pass; else fail "fast status took the state lock"; fi

reset
write_state '{}'
hold_lock 5
for _ in $(seq 1 50); do [[ -d "$STATE.lock" ]] && break; sleep 0.05; done
if [[ -d "$STATE.lock" ]]; then
  T0="$(now_ms)"
  HELD="$(run_status 1)"
  T1="$(now_ms)"
  if [[ "$HELD" == "0|inactive" ]]; then pass; else fail "status under a held lock: got [$HELD]"; fi
  if (( T1 - T0 < 3000 )); then pass; else fail "status under a held lock took $((T1 - T0))ms"; fi
  if [[ -d "$STATE.lock" ]]; then pass; else fail "status released a lock it does not own"; fi
else
  fail "lock holder never acquired"
fi
kill -9 "$HOLDER" 2>/dev/null || true
wait "$HOLDER" 2>/dev/null || true
forget_pid "$HOLDER"
rm -rf "$STATE.lock"

# --- smoke: a finished transition is even and agrees with the marker -------
reset
"$GATE" --repo "$REPO" --activate --session "$SID" --command pause --window-minutes 5 >/dev/null
expect_status "after activate" 0 "0|active"
ODD="$(seq_value)"
if [[ "$ODD" =~ ^[0-9]*[02468]$ ]]; then pass; else fail "finished activate left generation [$ODD]"; fi
"$GATE" --repo "$REPO" --clear --session "$SID" >/dev/null
expect_status "after clear" 0 "0|inactive"
if [[ ! -e "$(marker_of "$SID")" ]]; then pass; else fail "clear left the marker"; fi

# --- 1. Activation holds the lock and has not published the marker ----------
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" '{repos:{($r):{execution_pauses:{($s):{active:false}}}}}')"
arm_point activate:after-odd
CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" "$GATE" --repo "$REPO" --activate \
  --session "$SID" --command pause --window-minutes 5 >"$TMP/act1.out" 2>"$TMP/act1.err" &
ACT=$!
note_pid "$ACT"
if wait_point activate:after-odd; then
  if [[ ! -e "$(marker_of "$SID")" && -d "$STATE.lock" ]]; then pass; else fail "case 1 did not pause before the marker"; fi
  ODD="$(seq_value)"
  if (( 10#$ODD % 2 == 1 )); then pass; else fail "case 1 generation was [$ODD], expected odd"; fi
  expect_status "case 1 status while marker is unpublished" 0 "0|active"
  expect_status "case 1 launch check while marker is unpublished" 1 "0|active"
  go_point activate:after-odd
  if wait "$ACT"; then pass; else fail "case 1 activation failed: $(cat "$TMP/act1.err")"; fi
  forget_pid "$ACT"
  expect_status "case 1 after activation" 0 "0|active"
else
  fail "case 1 activation never reached after-odd"
  kill -9 "$ACT" 2>/dev/null || true
  wait "$ACT" 2>/dev/null || true
  forget_pid "$ACT"
fi

# --- 2. Clear removes the marker; activation has not republished it ---------
reset
"$GATE" --repo "$REPO" --activate --session "$SID" --command pause --window-minutes 5 >/dev/null
arm_point clear:after-odd
arm_point clear:after-marker-remove
arm_point activate:after-odd
CLAUDE_STATE_LOCK_TIMEOUT=20 CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" \
  "$GATE" --repo "$REPO" --clear --session "$SID" >"$TMP/clr2.out" 2>"$TMP/clr2.err" &
CLR=$!
note_pid "$CLR"
if wait_point clear:after-odd; then
  CLAUDE_STATE_LOCK_TIMEOUT=20 CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" \
    "$GATE" --repo "$REPO" --activate --session "$SID" \
    --command pause --window-minutes 5 >"$TMP/act2.out" 2>"$TMP/act2.err" &
  ACT=$!
  note_pid "$ACT"
  go_point clear:after-odd
  if wait_point clear:after-marker-remove; then
    ACTIVE_FLAG="$(jq -r --arg s "$SID" '.repos["owner/repo"].execution_pauses[$s].active' "$STATE" 2>/dev/null || echo missing)"
    if [[ ! -e "$(marker_of "$SID")" && "$ACTIVE_FLAG" == false ]]; then
      pass
    else
      fail "case 2 window was not inactive-without-marker (flag=$ACTIVE_FLAG)"
    fi
    expect_status "case 2 status after clear removed the marker" 0 "0|active"
    expect_status "case 2 launch check after clear removed the marker" 1 "0|active"
    go_point clear:after-marker-remove
    if wait "$CLR"; then pass; else fail "case 2 clear failed: $(cat "$TMP/clr2.err")"; fi
    forget_pid "$CLR"
    if wait_point activate:after-odd; then
      expect_status "case 2 status while the next activation holds the lock" 0 "0|active"
      expect_status "case 2 launch check while the next activation holds the lock" 1 "0|active"
      go_point activate:after-odd
    else
      fail "case 2 activation never reached after-odd: $(cat "$TMP/act2.err")"
    fi
    if wait "$ACT"; then pass; else fail "case 2 activation failed: $(cat "$TMP/act2.err")"; fi
    forget_pid "$ACT"
    expect_status "case 2 after the waiting activation" 0 "0|active"
  else
    fail "case 2 clear never reached marker removal"
  fi
else
  fail "case 2 clear never reached after-odd: $(cat "$TMP/clr2.err")"
fi

# --- 3. A live activation older than the old freshness window still holds ---
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" '{repos:{($r):{execution_pauses:{($s):{active:false}}}}}')"
arm_point activate:before-even
CLAUDE_STATE_LOCK_TIMEOUT=20 CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" \
  "$GATE" --repo "$REPO" --activate --session "$SID" --command pause --window-minutes 5 \
  >"$TMP/act3.out" 2>"$TMP/act3.err" &
ACT=$!
note_pid "$ACT"
if wait_point activate:before-even; then
  ODD="$(seq_value)"
  printf '%s\n0\n' "$ODD" > "$(seq_of "$SID")"
  jq --arg s "$SID" '.repos["owner/repo"].execution_pauses[$s].active = false' "$STATE" > "$TMP/case3.json"
  mv "$TMP/case3.json" "$STATE"
  rm -f "$(marker_of "$SID")"
  expect_status "case 3 aged live activation with marker removed" 0 "0|active"
  expect_status "case 3 launch check" 1 "0|active"
  go_point activate:before-even
  if wait "$ACT"; then pass; else fail "case 3 activation failed: $(cat "$TMP/act3.err")"; fi
  forget_pid "$ACT"
else
  fail "case 3 activation never reached before-even: $(cat "$TMP/act3.err")"
  kill -9 "$ACT" 2>/dev/null || true
  wait "$ACT" 2>/dev/null || true
  forget_pid "$ACT"
fi

# --- 4. A snapshot must not outlive the generation it was read under --------
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" '{repos:{($r):{execution_pauses:{($s):{active:false}}}}}')"
arm_point status:after-snapshot
arm_point clear:after-marker-remove
CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" "$GATE" --repo "$REPO" --status --session "$SID" \
  >"$TMP/st4.out" 2>"$TMP/st4.err" &
ST=$!
note_pid "$ST"
if wait_point status:after-snapshot; then
  "$GATE" --repo "$REPO" --activate --session "$SID" --command pause --window-minutes 5 \
    >"$TMP/act4a.out" 2>"$TMP/act4a.err" || fail "case 4 activation A failed: $(cat "$TMP/act4a.err")"
  CLAUDE_STATE_LOCK_TIMEOUT=20 CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" \
    "$GATE" --repo "$REPO" --clear --session "$SID" >"$TMP/clr4.out" 2>"$TMP/clr4.err" &
  CLR=$!
  note_pid "$CLR"
  if wait_point clear:after-marker-remove; then
    CLAUDE_STATE_LOCK_TIMEOUT=20 "$GATE" --repo "$REPO" --activate --session "$SID" \
      --command pause --window-minutes 5 >"$TMP/act4b.out" 2>"$TMP/act4b.err" &
    ACT=$!
    note_pid "$ACT"
    sleep 0.2
    expect_status "case 4 fresh status while clear holds the odd generation" 0 "0|active"
    go_point status:after-snapshot
    if wait "$ST"; then
      if [[ "$(tr -d '\n' < "$TMP/st4.out")" == active ]]; then pass
      else fail "case 4 paused status returned [$(cat "$TMP/st4.out")]"; fi
    else
      fail "case 4 status failed: $(cat "$TMP/st4.err")"
    fi
    forget_pid "$ST"
    go_point clear:after-marker-remove
    if wait "$CLR"; then pass; else fail "case 4 clear failed: $(cat "$TMP/clr4.err")"; fi
    forget_pid "$CLR"
    if wait "$ACT"; then pass; else fail "case 4 activation B failed: $(cat "$TMP/act4b.err")"; fi
    forget_pid "$ACT"
    expect_status "case 4 after B commits" 0 "0|active"
  else
    fail "case 4 clear never reached marker removal: $(cat "$TMP/clr4.err")"
  fi
else
  fail "case 4 status never reached its snapshot point"
fi

# Torn and missing observations during the snapshot fail closed.
reset
write_state '{}'
arm_point status:after-snapshot
CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" "$GATE" --repo "$REPO" --status --session "$SID" \
  >"$TMP/torn.out" 2>"$TMP/torn.err" &
ST=$!
note_pid "$ST"
if wait_point status:after-snapshot; then
  printf '{"repos":\n' > "$STATE"
  mkdir -p "$SEQ_DIR"
  printf '2\n%s\n' "$(date +%s)" > "$(seq_of "$SID")"
  go_point status:after-snapshot
  wait "$ST" || true
  forget_pid "$ST"
  if [[ "$(tr -d '\n' < "$TMP/torn.out")" == active ]]; then pass
  else fail "torn state during the snapshot returned [$(cat "$TMP/torn.out")]"; fi
else
  fail "torn-read status never paused"
fi
reset
write_state '{}'
arm_point status:after-snapshot
CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" "$GATE" --repo "$REPO" --status --session "$SID" \
  >"$TMP/miss.out" 2>"$TMP/miss.err" &
ST=$!
note_pid "$ST"
if wait_point status:after-snapshot; then
  rm -f "$STATE"
  mkdir -p "$SEQ_DIR"
  printf '3\n%s\n' "$(date +%s)" > "$(seq_of "$SID")"
  go_point status:after-snapshot
  wait "$ST" || true
  forget_pid "$ST"
  if [[ "$(tr -d '\n' < "$TMP/miss.out")" == active ]]; then pass
  else fail "state deleted during an odd transition returned [$(cat "$TMP/miss.out")]"; fi
else
  fail "missing-read status never paused"
fi

# --- a crash that leaves the generation odd cannot block launches forever ---
reset
write_state '{}'
arm_point activate:after-odd
CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" "$GATE" --repo "$REPO" --activate \
  --session "$SID" --command pause --window-minutes 5 >"$TMP/crash.out" 2>"$TMP/crash.err" &
ACT=$!
note_pid "$ACT"
if wait_point activate:after-odd; then
  kill -9 "$ACT" 2>/dev/null || true
  wait "$ACT" 2>/dev/null || true
  forget_pid "$ACT"
  ODD="$(seq_value)"
  if (( 10#$ODD % 2 == 1 )); then pass; else fail "crashed activation left generation [$ODD]"; fi
  export CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S=0
  CRASH="$(run_status 1)"
  unset CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S
  if [[ "$CRASH" == "0|inactive" ]]; then pass; else fail "stale crashed generation still blocks: got [$CRASH]"; fi
  if [[ ! -d "$STATE.lock" ]]; then pass; else fail "crash recovery left the state lock"; fi
  EVEN="$(seq_value)"
  if [[ "$EVEN" =~ ^[0-9]*[02468]$ ]]; then pass; else fail "recovery left generation [$EVEN]"; fi
else
  fail "crash activation never reached after-odd"
  kill -9 "$ACT" 2>/dev/null || true
  wait "$ACT" 2>/dev/null || true
  forget_pid "$ACT"
fi
reset
write_state '{}'
mkdir -p "$SEQ_DIR"
printf '7\n%s\n' "$(date +%s)" > "$(seq_of "$SID")"
expect_status "fresh odd with no writer fails closed" 0 "0|active"
export CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S=0
RECOVERED="$(run_status 0)"
unset CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S
if [[ "$RECOVERED" == "0|inactive" ]]; then pass; else fail "stale odd with no pause did not recover: got [$RECOVERED]"; fi

# --- six writers contending, plus a held lock, must not refuse a launch ----
reset
write_state '{}'
hold_lock 8
for _ in $(seq 1 50); do [[ -d "$STATE.lock" ]] && break; sleep 0.05; done
W=0
WRITER_PIDS=""
while (( W < 6 )); do
  W=$((W + 1))
  (
    trap - EXIT
    n=0
    while (( n < 8 )); do
      n=$((n + 1))
      "$SS" --raw-path --set ".writer$W=$n" >/dev/null 2>&1 || true
    done
  ) &
  note_pid "$!"
  WRITER_PIDS="$WRITER_PIDS $!"
done
if [[ -d "$STATE.lock" ]]; then
  T0="$(now_ms)"
  set +e
  LAUNCH_MSG="$(jq -nc --arg sid "$SID" --arg cwd "$ROOT" \
    '{session_id:$sid,cwd:$cwd,tool_name:"Agent",tool_input:{}}' | "$HOOK" 2>&1)"
  LAUNCH_RC=$?
  set +e
  T1="$(now_ms)"
  if [[ "$LAUNCH_RC" == 0 ]]; then pass; else fail "Agent launch refused under contention (rc=$LAUNCH_RC): $LAUNCH_MSG"; fi
  if (( T1 - T0 < 2000 )); then pass; else fail "Agent launch under contention took $((T1 - T0))ms"; fi
  if grep -Fq 'lock-busy' <<<"$LAUNCH_MSG"; then fail "contention was reported as lock-busy: $LAUNCH_MSG"; else pass; fi
else
  fail "contention holder never acquired the lock"
fi
kill -9 "$HOLDER" 2>/dev/null || true
wait "$HOLDER" 2>/dev/null || true
forget_pid "$HOLDER"
for pid in $WRITER_PIDS; do
  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  forget_pid "$pid"
done
rm -rf "$STATE.lock"

# --- activation holds the lock before the generation turns odd -------------
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" '{repos:{($r):{execution_pauses:{($s):{active:false}}}}}')"
arm_point activate:after-lock
CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" "$GATE" --repo "$REPO" --activate \
  --session "$SID" --command pause --window-minutes 5 >"$TMP/pre.out" 2>"$TMP/pre.err" &
ACT=$!
note_pid "$ACT"
if wait_point activate:after-lock; then
  ODD="$(seq_value)"
  if [[ "$ODD" == missing || "$ODD" =~ ^[0-9]*[02468]$ ]]; then pass
  else fail "pre-odd window generation was [$ODD]"; fi
  if [[ ! -e "$(marker_of "$SID")" && -d "$STATE.lock" ]]; then pass
  else fail "pre-odd window did not hold the lock without a marker"; fi
  expect_status "status before the odd generation" 0 "0|active"
  expect_status "launch check before the odd generation" 1 "0|active"
  go_point activate:after-lock
  if wait "$ACT"; then pass; else fail "pre-odd activation failed: $(cat "$TMP/pre.err")"; fi
  forget_pid "$ACT"
else
  fail "activation never reached after-lock: $(cat "$TMP/pre.err")"
  kill -9 "$ACT" 2>/dev/null || true
  wait "$ACT" 2>/dev/null || true
  forget_pid "$ACT"
fi

# --- 4b. Marker read happens after a later activation's marker is removed ---
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" '{repos:{($r):{execution_pauses:{($s):{active:false}}}}}')"
arm_point status:after-state
CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" "$GATE" --repo "$REPO" --status --session "$SID" \
  >"$TMP/st4b.out" 2>"$TMP/st4b.err" &
ST=$!
note_pid "$ST"
if wait_point status:after-state; then
  "$GATE" --repo "$REPO" --activate --session "$SID" --command pause --window-minutes 5 \
    >"$TMP/act4ba.out" 2>"$TMP/act4ba.err" || fail "case 4b activation A failed: $(cat "$TMP/act4ba.err")"
  arm_point activate:before-even
  arm_point clear:after-marker-remove
  CLAUDE_STATE_LOCK_TIMEOUT=20 CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" \
    "$GATE" --repo "$REPO" --activate --session "$SID" --command pause --window-minutes 5 \
    >"$TMP/act4bb.out" 2>"$TMP/act4bb.err" &
  ACT=$!
  note_pid "$ACT"
  if wait_point activate:before-even; then
    if [[ -e "$(marker_of "$SID")" ]]; then pass; else fail "case 4b B had not published its marker"; fi
    CLAUDE_STATE_LOCK_TIMEOUT=20 CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" \
      "$GATE" --repo "$REPO" --clear --session "$SID" >"$TMP/clr4b.out" 2>"$TMP/clr4b.err" &
    CLR=$!
    note_pid "$CLR"
    go_point activate:before-even
    if wait "$ACT"; then pass; else fail "case 4b activation B failed: $(cat "$TMP/act4bb.err")"; fi
    forget_pid "$ACT"
    if wait_point clear:after-marker-remove; then
      if [[ ! -e "$(marker_of "$SID")" ]]; then pass; else fail "case 4b clear had not removed the marker"; fi
      go_point status:after-state
      if wait "$ST"; then
        if [[ "$(tr -d '\n' < "$TMP/st4b.out")" == active ]]; then pass
        else fail "case 4b status returned [$(cat "$TMP/st4b.out")]"; fi
      else
        fail "case 4b status failed: $(cat "$TMP/st4b.err")"
      fi
      forget_pid "$ST"
      go_point clear:after-marker-remove
      if wait "$CLR"; then pass; else fail "case 4b clear failed: $(cat "$TMP/clr4b.err")"; fi
      forget_pid "$CLR"
    else
      fail "case 4b clear never reached marker removal: $(cat "$TMP/clr4b.err")"
    fi
  else
    fail "case 4b activation B never published: $(cat "$TMP/act4bb.err")"
  fi
else
  fail "case 4b status never paused between the state and marker reads"
fi

# --- legacy activation after the odd generation, before its marker ---------
reset
write_state "$(jq -nc --arg r "$REPO" --arg s "$SID" --arg l "$LEGACY" --argjson b "$BINDING" --argjson t "$REARMING" \
  '{repos:{($r):{legacy_end_resume_scopes:{($s):$b}, background_tasks:$t, execution_pauses:{($l):{active:false}}}}}')"
arm_point activate:after-odd
CLAUDE_EXECUTION_PAUSE_SYNC_DIR="$SYNC" "$GATE" --repo "$REPO" --activate \
  --session "$LEGACY" --command pause --window-minutes 5 >"$TMP/leg.out" 2>"$TMP/leg.err" &
ACT=$!
note_pid "$ACT"
if wait_point activate:after-odd; then
  if [[ ! -e "$(marker_of "$LEGACY")" ]]; then pass; else fail "legacy window already had a marker"; fi
  expect_status "legacy pre-marker launch check" 1 "0|active"
  go_point activate:after-odd
  if wait "$ACT"; then pass; else fail "legacy activation failed: $(cat "$TMP/leg.err")"; fi
  forget_pid "$ACT"
else
  fail "legacy activation never reached after-odd: $(cat "$TMP/leg.err")"
  kill -9 "$ACT" 2>/dev/null || true
  wait "$ACT" 2>/dev/null || true
  forget_pid "$ACT"
fi

# --- realistic state file: well under the 3500ms hook budget ---------------
reset
SID="$SID" REPO="$REPO" STATE="$STATE" python3 - <<'PY'
import json, os
sid, repo, path = os.environ["SID"], os.environ["REPO"], os.environ["STATE"]
doc = {"repos": {repo: {"execution_pauses": {sid: {"active": False}}, "pad": "x" * 9_000_000}}}
with open(path, "w", encoding="utf-8") as fh:
    json.dump(doc, fh)
PY
BYTES="$(wc -c < "$STATE" | tr -d ' ')"
if (( BYTES >= 9000000 )); then pass; else fail "realistic state file is ${BYTES} bytes"; fi
T0="$(now_ms)"
BIG="$(run_status 1)"
T1="$(now_ms)"
if [[ "$BIG" == "0|inactive" ]]; then pass; else fail "status on a realistic file: got [$BIG]"; fi
if (( T1 - T0 < 3500 )); then pass; else fail "status on a ${BYTES}-byte file took $((T1 - T0))ms"; fi

# --- broken millisecond clock fails closed (BSD `date +%s%3N`) -------------
reset
write_state '{}'
expect_status "working clock on an empty state" 0 "0|inactive"
for CLOCK in '17961517363N' 'garbage' '99999999999999999999'; do
  GOT="$(CLAUDE_EXECUTION_PAUSE_TEST_CLOCK="$CLOCK" run_status 1)"
  if [[ "$GOT" == "0|active" ]]; then pass; else fail "clock [$CLOCK]: got [$GOT], expected [0|active]"; fi
done

# --- overlapping activations keep separate intent files ---------------------
reset
mkdir -p "$SEQ_DIR"
printf '%s\n%s\n' "$SID" "$(date +%s)" > "$SEQ_DIR/claude-execution-pause-intent-$(scope_hash "$SID").424242"
write_state '{}'
expect_status "another activation's fresh intent is pending" 0 "0|active"
printf '%s\n%s\n' "$SID" "1" > "$SEQ_DIR/claude-execution-pause-intent-$(scope_hash "$SID").424242"
expect_status "a stale per-activation intent is ignored" 0 "0|inactive"

# --- launch gate: a helper that crashes or prints no verdict ---------------
FAKE="$TMP/fake-root"
mkdir -p "$FAKE/.claude/hooks" "$FAKE/.claude/scripts"
cp "$HOOK" "$FAKE/.claude/hooks/pause-launch-gate.sh"
gate_with_stub() { # stub-body marker(0/1) -> hook exit code
  local body="$1" with_marker="$2" rc=0
  printf '#!/usr/bin/env bash\n%s\n' "$body" > "$FAKE/.claude/scripts/execution-pause.sh"
  chmod +x "$FAKE/.claude/scripts/execution-pause.sh"
  reset
  [[ "$with_marker" == 1 ]] && : > "$(marker_of "$SID")"
  jq -nc --arg sid "$SID" '{session_id:$sid,tool_name:"Agent",tool_input:{}}' |
    CLAUDE_SESSION_REPO="$REPO" "$FAKE/.claude/hooks/pause-launch-gate.sh" >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}
expect_gate() { # name stub marker expected
  local got
  got="$(gate_with_stub "$2" "$3")"
  if [[ "$got" == "$4" ]]; then pass; else fail "$1: hook exit [$got], expected [$4]"; fi
}
expect_gate "crashing status with a marker blocks" 'exit 1' 1 2
expect_gate "crashing status without a marker stays open" 'exit 1' 0 0
expect_gate "silent status with a marker blocks" 'exit 0' 1 2
expect_gate "inactive status with a marker is trusted" 'echo inactive' 1 0
expect_gate "active status blocks" 'echo active' 0 2

echo "execution-pause-status: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
