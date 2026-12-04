#!/usr/bin/env bash
# catalog: tests — Proves window-plan.sh ends a clock-time window at second zero of the stated minute, and leaves duration windows at now + N
# Tests for issue #2339: window-plan.sh --window "until H:MM" must emit a deadline divisible by 60.
# Runs with a throwaway HOME so the live ~/.claude is never touched.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/window-plan-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME/.claude"

WP="$root/.claude/scripts/window-plan.sh"
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   — %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL — %s\n' "$1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }

# 2026-11-13T12:00:00Z is 07:00 EST (America/New_York, standard time after Nov 1).
NOW="2026-11-13T12:00:00Z"
NOW_EPOCH=1794571200
# 2026-11-13 21:15:00 EST == 2026-11-14 02:15:00 UTC.
EXPECT_CLOCK=1794622500

field() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p"; }

printf '== clock-time windows end at second zero\n'
out=$(bash "$WP" --window "until 9:15 PM" --now "$NOW" 2>/dev/null) || true
deadline=$(field "$out" deadline_epoch)
check "until 9:15 PM: deadline is 21:15:00 ET" "$deadline" "$EXPECT_CLOCK"
check "until 9:15 PM: deadline divisible by 60" "$(( deadline % 60 ))" 0
check "until 9:15 PM: window rounds up to 855 minutes" "$(field "$out" window_minutes)" 855

out=$(bash "$WP" --window "until 21:15" --now "$NOW" 2>/dev/null) || true
check "until 21:15 (24h form): same deadline" "$(field "$out" deadline_epoch)" "$EXPECT_CLOCK"

# A clock time with seconds already in the NOW value must still land on the minute.
out=$(bash "$WP" --window "until 9:15 PM" --now "2026-11-13T12:00:37Z" 2>/dev/null) || true
check "until 9:15 PM with NOW at :37 still ends at :00" "$(field "$out" deadline_epoch)" "$EXPECT_CLOCK"

printf '== duration windows keep now + N\n'
out=$(bash "$WP" --window "3 hours" --now "$NOW" 2>/dev/null) || true
check "3 hours: deadline is now + 10800" "$(field "$out" deadline_epoch)" "$(( NOW_EPOCH + 10800 ))"
out=$(bash "$WP" --window "90m" --now "2026-11-13T12:00:37Z" 2>/dev/null) || true
check "90m from :37: deadline is now + 5400 (unchanged form)" "$(field "$out" deadline_epoch)" "$(( NOW_EPOCH + 37 + 5400 ))"

printf '== a passed clock time: refused by default, tomorrow under --next-occurrence\n'
# 2026-11-13T12:00:00Z is 07:00 EST, so 6:00 AM has passed; tomorrow 06:00 EST == 11:00Z.
bash "$WP" --window "until 6:00 AM" --now "$NOW" >/dev/null 2>&1; check "passed clock time: exit 1 without the flag" "$?" 1
out=$(bash "$WP" --window "until 6:00 AM" --now "$NOW" --next-occurrence 2>/dev/null) || true
check "passed clock time + --next-occurrence: tomorrow 06:00 ET" "$(field "$out" deadline_epoch)" "$(( NOW_EPOCH + 23 * 3600 ))"
out=$(bash "$WP" --window "until 9:15 PM" --now "$NOW" --next-occurrence 2>/dev/null) || true
check "future clock time + --next-occurrence: still today" "$(field "$out" deadline_epoch)" "$EXPECT_CLOCK"
out=$(bash "$WP" --window "until tomorrow 9:15 PM" --now "$NOW" --next-occurrence 2>/dev/null) || true
check "explicit tomorrow keeps its day when the time is still ahead today" "$(field "$out" deadline_epoch)" "$(( EXPECT_CLOCK + 86400 ))"
out=$(bash "$WP" --window "until tomorrow 8:00 AM" --now "2026-03-07T12:00:00Z" 2>/dev/null) || true
check "explicit tomorrow follows the Eastern DST change" "$(field "$out" deadline_epoch)" 1772971200

# 2026-03-07T23:00:00Z is 18:00 EST; 08:00 the next day is EDT (DST starts 2026-03-08) == 12:00Z.
out=$(bash "$WP" --window "until 8:00 AM" --now "2026-03-07T23:00:00Z" --next-occurrence 2>/dev/null) || true
check "--next-occurrence across the DST change: 08:00 EDT" "$(field "$out" deadline_epoch)" 1772971200

# Issue #2504: a missing America/New_York zone must refuse a clock-time deadline
# (glibc falls back to UTC and still exits 0). Duration windows stay usable.
RC=0
OUT=""
ERR=""
skip=0
run_wp() {
  RC=0
  OUT=$("$@" 2>"$tmp/wp.err") || RC=$?
  ERR=$(cat "$tmp/wp.err")
}
has() {
  if [[ "$3" == *"$2"* ]]; then ok "$1"; else bad "$1 (missing '$2' in '$3')"; fi
}
note_skip() { skip=$((skip + 1)); printf 'SKIP — %s\n' "$1"; }
assert_clock_refused() {
  local label="$1"
  check "$label: exit 4" "$RC" 4
  check "$label: stdout empty (no UTC deadline 1794604500)" "$OUT" ""
  has "$label: stderr names America/New_York" "America/New_York" "$ERR"
  has "$label: stderr states expected -0500" "-0500" "$ERR"
  has "$label: stderr refuses the clock-time deadline" "refusing clock-time deadline" "$ERR"
}
assert_duration_ok() {
  local label="$1"
  check "$label: exit 0" "$RC" 0
  check "$label: deadline is now + 5400" "$(field "$OUT" deadline_epoch)" "1794576637"
}

printf '== missing America/New_York zone refuses a clock time\n'
WINTER_EPOCH=946782245
SUMMER_EPOCH=1788278450   # 2026-09-01T16:00:50Z, EDT when the zone resolves
empty_tz="$tmp/empty-tzdir"
mkdir -p "$empty_tz"

# Real GNU date: an empty TZDIR makes glibc miss America/New_York and report UTC.
pre_rc=0
pre_off=$(TZDIR="$empty_tz" TZ=America/New_York date -d "@$WINTER_EPOCH" +%z 2>"$tmp/tzdir-pre.err") || pre_rc=$?
if [[ "$pre_rc" -eq 0 && "$pre_off" == "+0000" ]]; then
  ok "TZDIR precondition: empty zone dir reports +0000 for the winter instant"
  run_wp env TZDIR="$empty_tz" bash "$WP" --window "until 9:15 PM" --now "$NOW" --stall-margin 0
  assert_clock_refused "TZDIR missing zone"
  run_wp env TZDIR="$empty_tz" bash "$WP" --window "90m" --now "2026-11-13T12:00:37Z" --stall-margin 0
  assert_duration_ok "TZDIR missing zone, duration"
else
  note_skip "empty TZDIR did not yield +0000 from date -d @$WINTER_EPOCH (rc=$pre_rc offset '${pre_off:-none}'); Linux glibc precondition not met"
fi

# Portable simulation for hosts that ignore TZDIR (BSD libc). The shim resolves
# the real date binary before its own directory joins PATH.
REAL_DATE=$(command -v date || true)
case "$REAL_DATE" in
  /*) shim_ok=1 ;;
  *) shim_ok=0; bad "date resolved to a non-absolute path: '${REAL_DATE:-none}'" ;;
esac
if [[ "$shim_ok" -eq 1 ]]; then
  mkdir -p "$tmp/bin"
  cat > "$tmp/bin/date" <<SHIM_EOF
#!/usr/bin/env bash
# Missing America/New_York: libc falls back to UTC and date still exits 0.
if [ "\${TZ:-}" = "America/New_York" ]; then
  export TZ=UTC
fi
exec "$REAL_DATE" "\$@"
SHIM_EOF
  chmod +x "$tmp/bin/date"
  shim_off=$(TZ=America/New_York PATH="$tmp/bin:$PATH" date -j -f '%s' "$WINTER_EPOCH" '+%z' 2>/dev/null \
    || TZ=America/New_York PATH="$tmp/bin:$PATH" date -d "@$WINTER_EPOCH" '+%z' 2>/dev/null) || shim_off=""
  if [[ "$shim_off" != "+0000" ]]; then
    bad "shim does not simulate missing America/New_York (got '${shim_off:-none}', want +0000)"
  else
    ok "shim: winter instant under America/New_York reads +0000"
  fi
  run_wp env PATH="$tmp/bin:$PATH" bash "$WP" --window "until 9:15 PM" --now "$NOW" --stall-margin 0
  assert_clock_refused "shim missing zone"
  run_wp env PATH="$tmp/bin:$PATH" bash "$WP" --window "90m" --now "2026-11-13T12:00:37Z" --stall-margin 0
  assert_duration_ok "shim missing zone, duration"
fi

printf '== healthy zone still accepts winter and summer clock times\n'
host_winter=$(TZ=America/New_York date -j -f '%s' "$WINTER_EPOCH" '+%z' 2>/dev/null \
  || TZ=America/New_York date -d "@$WINTER_EPOCH" '+%z' 2>/dev/null) || host_winter=""
host_summer=$(TZ=America/New_York date -j -f '%s' "$SUMMER_EPOCH" '+%z' 2>/dev/null \
  || TZ=America/New_York date -d "@$SUMMER_EPOCH" '+%z' 2>/dev/null) || host_summer=""
if [[ "$host_winter" == "-0500" && "$host_summer" == "-0400" ]]; then
  ok "host resolves winter -0500 and summer -0400"
  run_wp bash "$WP" --window "until 9:15 PM" --now "$NOW" --stall-margin 0
  check "healthy winter: exit 0" "$RC" 0
  check "healthy winter: deadline is 21:15:00 ET" "$(field "$OUT" deadline_epoch)" "$EXPECT_CLOCK"
  check "healthy winter: window rounds up to 855 minutes" "$(field "$OUT" window_minutes)" 855
  run_wp bash "$WP" --window "until 9:15 PM" --now "2026-09-01T16:00:50Z" --stall-margin 0
  check "healthy summer: exit 0" "$RC" 0
  check "healthy summer: deadline is 21:15:00 EDT" "$(field "$OUT" deadline_epoch)" 1788311700
  check "healthy summer: window rounds up to 555 minutes" "$(field "$OUT" window_minutes)" 555
else
  note_skip "host zone probe was winter '${host_winter:-none}' summer '${host_summer:-none}' (want -0500 and -0400); healthy-zone controls not run"
fi

printf '\n%s passed, %s failed, %s skipped\n' "$pass" "$fail" "$skip"
[ "$fail" -eq 0 ]
