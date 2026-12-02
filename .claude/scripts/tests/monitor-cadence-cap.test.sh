#!/usr/bin/env bash
# A cadence longer than the runtime's 30-minute Monitor cap must still tick.
# catalog: tests — Sleep-first PMM and /pm day loops sleep only until the next tick is due when re-armed inside the timeout_ms cap
# covers: .claude/scripts/pmm-pre-dispatch.sh .claude/skills/pm/modules/day-arm.md .claude/reference/monitor-expiry.md
#
# Issue #2508. Both loops sleep first. On a runtime that kills the Monitor at
# 30 minutes, re-arming used to restart that whole sleep, so a cadence of 31
# minutes or more never reached a tick. The first sleep of each fresh process
# is the effective wait minus the age of the last recorded tick, floored at 0.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
PMM="$ROOT/.claude/scripts/pmm-pre-dispatch.sh"
STATE="$ROOT/.claude/scripts/session-state.sh"
# shellcheck source=lib/skill-bash.sh
source "$ROOT/.claude/scripts/tests/lib/skill-bash.sh"
[[ -x "$PMM" && -x "$STATE" ]] || { echo "FAIL: pmm-pre-dispatch.sh or session-state.sh missing" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME/.claude" "$TMP/bin" "$TMP/day"
printf '{}\n' > "$HOME/.claude/session-state.json"

# Freeze `date -u +%s` so the remainder is exact. Every other date form is real.
FIXED_NOW=1700000000
cat > "$TMP/bin/date" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == -u && "${2:-}" == +%s ]]; then
  printf '%s\n' "$FIXED_NOW"
  exit 0
fi
exec /bin/date "$@"
EOF
chmod +x "$TMP/bin/date"

# Cadence sleeps are recorded. Zero is the due tick and succeeds once; any
# later cadence sleep stops the loop. A tight loop of zeroes increments
# ZERO_COUNT past 1. A 0.05s poll from bounded-run or state-lock is not a
# cadence: it succeeds and is not recorded. On a loaded runner the due path
# polls once before its child exits, and recording that poll fails the
# full-cadence assertion.
cat > "$TMP/bin/sleep" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == 0.05 ]]; then
  exit 0
fi
printf '%s\n' "$1" >> "$SLEEP_LOG"
if [[ "$1" == 0 ]]; then
  n=0
  [[ -f "$ZERO_COUNT" ]] && n=$(cat "$ZERO_COUNT")
  n=$((n + 1))
  printf '%s' "$n" > "$ZERO_COUNT"
  [[ "$n" -eq 1 ]]
  exit $?
fi
exit 1
EOF
chmod +x "$TMP/bin/sleep"
# A live `gh` would let the rate helper widen the wait and make the remainder
# depend on this machine's allowance. Fail closed unless a case installs its own.
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$TMP/bin/gh"

PASS=0
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }

iso_at() {
  /bin/date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
    || /bin/date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ
}

# --- PMM: the generated Monitor command, cadence 45m (above the 30m cap) -----
GATE="$TMP/gate.sh"
cat > "$GATE" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '/pr-monitor-and-manage --tick due'
EOF
chmod +x "$GATE"

CMD=$("$PMM" --monitor-command --repo org/repo --author alice --generation gen-cap --base-cadence-min 45)
[[ "$CMD" == *'PMM_FIRST_SLEEP'* ]] || fail "generated PMM command does not shorten its first sleep"
CMD=$(printf '%s\n' "$CMD" | sed "s|^GATE=.*|GATE=$(printf '%q' "$GATE")|")

pmm_tick_at() { # epoch, or empty to leave the field absent
  if [[ -n "${1:-}" ]]; then
    "$STATE" --set ".pmm_cadence=\"45m\"" --set ".pmm_last_tick_at=\"$(iso_at "$1")\"" >/dev/null
  else
    "$STATE" --set '.pmm_cadence="45m"' --set '.pmm_last_tick_at=null' >/dev/null
  fi
}

run_pmm() {
  : > "$TMP/sleeps"
  rm -f "$TMP/zeros"
  PATH="$TMP/bin:$PATH" FIXED_NOW="$FIXED_NOW" SLEEP_LOG="$TMP/sleeps" ZERO_COUNT="$TMP/zeros" \
    bash -c "$CMD" > "$TMP/pmm.out" 2>"$TMP/pmm.err" || true
}

pmm_tick_at $((FIXED_NOW - 40 * 60))
run_pmm
[[ "$(cat "$TMP/sleeps")" == "300" ]] || fail "PMM 45m cadence with a tick 40m ago slept $(cat "$TMP/sleeps"), want 300 (not the full 2700)"
pass "PMM cadence above 30m sleeps only the remainder"

pmm_tick_at $((FIXED_NOW - 50 * 60))
run_pmm
[[ "$(head -n 1 "$TMP/sleeps")" == "0" ]] || fail "PMM due tick slept $(head -n 1 "$TMP/sleeps"), want 0"
[[ "$(sed -n 2p "$TMP/sleeps")" == "2700" ]] || fail "PMM sleep after a due tick was $(sed -n 2p "$TMP/sleeps"), want one full 45m cadence (no tight loop)"
[[ "$(grep -c . "$TMP/sleeps")" == 2 ]] || fail "PMM due tick produced extra sleeps: $(cat "$TMP/sleeps")"
[[ "$(cat "$TMP/zeros")" == 1 ]] || fail "PMM due path slept zero more than once"
grep -qx '/pr-monitor-and-manage --tick due' "$TMP/pmm.out" || fail "PMM due tick did not emit: $(cat "$TMP/pmm.out")"
pass "PMM cadence above 30m ticks immediately once the remainder hits 0, then sleeps a full cadence"

pmm_tick_at ""
run_pmm
[[ "$(cat "$TMP/sleeps")" == "2700" ]] || fail "PMM with no recorded tick slept $(cat "$TMP/sleeps"), want the full 45m"
pass "PMM with no recorded tick keeps the full cadence above 30m"

"$STATE" --set '.pmm_cadence="45m"' --set '.pmm_last_tick_at="not-a-timestamp"' >/dev/null
run_pmm
[[ "$(cat "$TMP/sleeps")" == "2700" ]] || fail "PMM with an unreadable tick slept $(cat "$TMP/sleeps"), want the full 45m"
pass "PMM with an unreadable tick keeps the full cadence"

# Widening stacks on top of the 45m cadence, then the remainder comes off that.
# Low allowance doubles 2700 to 5400 when the helper's cap allows it; 10m already
# elapsed leaves 4800, still above the 30m runtime cap and not the raw 2700.
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$1 $2" == "api rate_limit" ]]; then
  printf '100\t5000\t1700003600\n'
  exit 0
fi
exit 1
EOF
pmm_tick_at $((FIXED_NOW - 10 * 60))
rm -rf "$HOME/.claude/gh-rate-budget"
: > "$TMP/sleeps"
PATH="$TMP/bin:$PATH" FIXED_NOW="$FIXED_NOW" GH_RATE_NOW="$FIXED_NOW" GH_RATE_MAX_INTERVAL=10000 \
  SLEEP_LOG="$TMP/sleeps" ZERO_COUNT="$TMP/zeros" \
  bash -c "$CMD" > "$TMP/pmm-wide.out" 2>"$TMP/pmm-wide.err" || true
[[ "$(cat "$TMP/sleeps")" == "4800" ]] || fail "widened PMM wait slept $(cat "$TMP/sleeps"), want 4800 (5400 minus 10m), stderr=$(cat "$TMP/pmm-wide.err")"
pass "PMM rate-budget widening above 30m still subtracts the elapsed time"

# --- /pm day: the real fenced loop, cadence 45m ------------------------------
LOOP=$(extract_skill_bash "$ROOT/.claude/skills/pm/modules/day-arm.md" pm-day-monitor-loop)
[[ "$LOOP" == *'DAY_FIRST_SLEEP'* ]] || fail "pm day loop does not shorten its first sleep"
REPO_KEY="acme/widgets"

day_tick_at() {
  if [[ -n "${1:-}" ]]; then
    "$STATE" --raw-path --set ".repos[\"$REPO_KEY\"].day.last_tick_at=\"$(iso_at "$1")\"" >/dev/null
  else
    "$STATE" --raw-path --set ".repos[\"$REPO_KEY\"].day.last_tick_at=null" >/dev/null
  fi
}

run_day() {
  : > "$TMP/sleeps"
  rm -f "$TMP/zeros"
  # cwd is off the repo so the loop cannot pick up the real quiet-tick helper.
  (
    cd "$TMP"
    PATH="$TMP/bin:$PATH" FIXED_NOW="$FIXED_NOW" SLEEP_LOG="$TMP/sleeps" ZERO_COUNT="$TMP/zeros" \
      SESSION_STATE_SH="$STATE" DAY_CADENCE_MIN=45 DAY_GENERATION=day-cap REPO_KEY="$REPO_KEY" \
      bash -c "$LOOP" > "$TMP/day.out" 2>"$TMP/day.err"
  ) || true
}

day_tick_at $((FIXED_NOW - 40 * 60))
run_day
[[ "$(cat "$TMP/sleeps")" == "300" ]] || fail "pm day 45m cadence with a tick 40m ago slept $(cat "$TMP/sleeps"), want 300"
pass "pm day cadence above 30m sleeps only the remainder"

day_tick_at $((FIXED_NOW - 50 * 60))
run_day
[[ "$(head -n 1 "$TMP/sleeps")" == "0" ]] || fail "pm day due tick slept $(head -n 1 "$TMP/sleeps"), want 0"
[[ "$(sed -n 2p "$TMP/sleeps")" == "2700" ]] || fail "pm day sleep after a due tick was $(sed -n 2p "$TMP/sleeps"), want one full 45m cadence (no tight loop)"
[[ "$(grep -c . "$TMP/sleeps")" == 2 ]] || fail "pm day due tick produced extra sleeps: $(cat "$TMP/sleeps")"
[[ "$(grep -c '^/pm day --tick ' "$TMP/day.out")" == 1 ]] || fail "pm day due tick emitted $(grep -c '^/pm day --tick ' "$TMP/day.out") lines: $(cat "$TMP/day.out")"
grep -q -- '--day-generation day-cap --cadence 45m' "$TMP/day.out" || fail "pm day tick line lost its cadence: $(cat "$TMP/day.out")"
pass "pm day cadence above 30m ticks immediately once the remainder hits 0, then sleeps a full cadence"

day_tick_at ""
run_day
[[ "$(cat "$TMP/sleeps")" == "2700" ]] || fail "pm day with no recorded tick slept $(cat "$TMP/sleeps"), want the full 45m"
pass "pm day with no recorded tick keeps the full cadence above 30m"

grep -q '30-minute cap' "$ROOT/.claude/reference/monitor-expiry.md" \
  || fail "monitor-expiry.md does not note the timeout_ms cap"
grep -q 'issue #2508' "$ROOT/.claude/reference/monitor-expiry.md" \
  || fail "monitor-expiry.md does not cite issue #2508"
grep -q 'pmm-pre-dispatch.sh' "$ROOT/.claude/reference/monitor-expiry.md" \
  || fail "monitor-expiry.md does not name the PMM loop"
grep -q 'day-arm.md' "$ROOT/.claude/reference/monitor-expiry.md" \
  || fail "monitor-expiry.md does not name the pm day loop"
pass "monitor-expiry.md notes the cap for both sleep-first loops"

echo "OK ($PASS checks)"
