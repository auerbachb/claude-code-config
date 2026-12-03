#!/usr/bin/env bash
# leave-relay.test.sh — Two simulated sessions share one leave declaration (issue #2349).
# catalog: tests — Proves a leave-time relay: one declaration, a per-session watch, and rejection of a stale or foreign generation
#
# Drives leave-relay.sh through the real session-state.sh. A declaration is
# armed once. A second session must arm its own watch, a late session must see
# the same token, and a forged, stale, or other-repo token must change nothing.

set -u

ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
REL="$ROOT/.claude/scripts/leave-relay.sh"
SS="$ROOT/.claude/scripts/session-state.sh"

FAILURES=0
fail() { printf 'FAIL: %s\n' "$*" >&2; FAILURES=$((FAILURES + 1)); }
ok() { printf 'ok   — %s\n' "$*"; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/leave-relay-test.XXXXXX") || {
  printf 'FAIL: mktemp\n' >&2
  exit 1
}
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

export HOME="$TMP/home"
mkdir -p "$HOME/.claude"

REPO=acme/widgets
OTHER=other/repo
GEN=leave-20261202T150000Z-1-2
GEN2=leave-20261202T160000Z-3-4
CHECKIN=2000000000

seed() {
  local gen="$1" active="$2" scheduled="$3" windgen="$4"
  "$SS" --set ".repos[\"$REPO\"].leave={\"active\":$active,\"declared_at\":\"2026-12-02T15:00:00Z\",\"deadline_epoch\":null,\"checkin_epoch\":$CHECKIN,\"lead_minutes\":30,\"source_window_str\":\"until 7:00 PM\",\"winddown_task_id\":\"decl-task\",\"winddown_generation\":$windgen,\"declaration_generation\":$gen,\"winddown_scheduled\":$scheduled}" >/dev/null 2>&1
}

run_out() {
  # $1 is the expected exit. Remaining args are the command.
  local want="$1"
  shift
  REL_RC=0
  REL_OUT=$("$@" 2>"$TMP/err") || REL_RC=$?
  if [ "$REL_RC" -ne "$want" ]; then
    fail "exit $REL_RC, wanted $want: $*"
    return 1
  fi
  return 0
}

expect_line() {
  local label="$1" want="$2"
  if [ "$REL_OUT" != "$want" ]; then
    fail "$label: got [$REL_OUT] wanted [$want]"
    return 1
  fi
  if [ -s "$TMP/err" ]; then
    fail "$label: unexpected stderr"
    return 1
  fi
  ok "$label"
}

# No state file yet: nothing is armed, and the line is the whole output.
run_out 0 "$REL" status --repo "$REPO" --session sess-b --now 100 || true
expect_line "absent state is none" "none"

seed "\"$GEN\"" true true "\"$GEN\"" || fail "seed declaration"
run_out 0 "$REL" status --repo "$REPO" --session sess-b --now 100 || true
expect_line "second session is told to arm" "arm $GEN $CHECKIN"

run_out 0 "$REL" recover --repo "$REPO" --session sess-b --now 100 || true
expect_line "first recover owns the declaration" "declarer $GEN $CHECKIN"
run_out 0 "$REL" notice --repo "$REPO" --session sess-b || true
expect_line "publication alone cannot wake the declarer as its own peer" ""

run_out 0 "$REL" prove --repo "$REPO" --generation "$GEN" || true
expect_line "live generation proves" "proved"

run_out 1 "$REL" prove --repo "$REPO" --generation "$GEN2" || true
expect_line "forged generation is rejected" "rejected"

run_out 1 "$REL" prove --repo "$OTHER" --generation "$GEN" || true
expect_line "other repo is rejected" "rejected"

run_out 0 "$REL" ack --repo "$REPO" --session sess-a --generation "$GEN" --task-id decl-task --role declarer --now 100 || true
expect_line "declarer ack" "acked"

# Exercise both real delivery entry points. The hook registration scopes the
# existing Monitor to the payload checkout, even if the shell names another.
export CLAUDE_BGWORK_MARKER_DIR="$TMP/markers" CLAUDE_BGWORK_LOG_DIR="$TMP/logs"
mkdir -p "$CLAUDE_BGWORK_MARKER_DIR" "$TMP/checkout"
git -C "$TMP/checkout" init -q
git -C "$TMP/checkout" remote add origin "https://github.invalid/$REPO.git"
CEIL="$ROOT/.claude/scripts/bgwork-ceiling.sh"
HOOKS="$ROOT/.claude/hooks"
watch_cmd=$("$CEIL" --arm-command --session sess-b)
jq -nc --arg cmd "$watch_cmd" --arg cwd "$TMP/checkout" \
  '{tool_name:"Monitor",session_id:"sess-b",cwd:$cwd,tool_input:{command:$cmd}}' |
  CLAUDE_SESSION_REPO="$OTHER" "$HOOKS/bgwork-ceiling-arm.sh" >/dev/null || fail "ceiling hook"
tick_note=$(CLAUDE_SESSION_REPO="$OTHER" "$CEIL" --tick --session sess-b)
idle_note=$(jq -nc --arg cwd "$TMP/checkout" \
  '{hook_event_name:"SessionStart",session_id:"sess-c",cwd:$cwd}' | "$HOOKS/pause-all-relay.sh")
[[ -z "$idle_note" ]] || fail "idle newcomer was told to wind down"
"$ROOT/.claude/scripts/background-task-registry.sh" --repo "$REPO" --register \
  --session sess-c --task-id existing-job --type bash || fail "seed restored session task"
start_note=$(jq -nc --arg cwd "$TMP/checkout" \
  '{hook_event_name:"SessionStart",session_id:"sess-c",cwd:$cwd}' |
  CLAUDE_SESSION_REPO="$OTHER" "$HOOKS/pause-all-relay.sh")
for entry in "sess-b:$tick_note" "sess-c:$start_note"; do
  sid=${entry%%:*}; notice=${entry#*:}
  if [[ "$notice" == *"status --repo $REPO --session $sid "* && "$notice" != *"$GEN"* ]]; then
    ok "$sid receives a scoped, token-free notice"
  else
    fail "$sid expected read-only scoped notice, got: $notice"
  fi
done
run_out 0 "$REL" notice --repo "$REPO" --session sess-a || true
expect_line "the declaring session stays quiet on its ceiling" ""
run_out 0 "$REL" notice --repo "$OTHER" --session sess-b || true
expect_line "another repo sees no notice" ""
run_out 2 "$REL" notice --repo "$REPO" --session $'sess-b\nnot-a-session' || true
[ -z "$REL_OUT" ] || fail "multiline session id entered a notice"

run_out 1 "$REL" ack --repo "$REPO" --session sess-b --generation "$GEN" --task-id relay-task --role declarer --now 100 || true
expect_line "second declarer is rejected" "rejected"

run_out 0 "$REL" recover --repo "$REPO" --session sess-b --now 100 || true
expect_line "follower recover does not steal the declaration" "arm $GEN $CHECKIN"

run_out 0 "$REL" ack --repo "$REPO" --session sess-b --generation "$GEN" --task-id relay-task --role relay --now 100 || true
expect_line "relay ack" "acked"

run_out 0 "$REL" status --repo "$REPO" --session sess-b --now 100 || true
expect_line "acked relay is watching" "watching $GEN"

run_out 0 "$REL" notice --repo "$REPO" --session sess-b || true
expect_line "acknowledged peer stays quiet on its ceiling" ""

# The ack must not rewrite the declaration the declarer owns.
LEAVE_AFTER=$("$SS" --get-json ".repos[\"$REPO\"].leave" 2>/dev/null) || LEAVE_AFTER=""
printf '%s\n' "$LEAVE_AFTER" > "$TMP/leave-after.json"
GOT_GEN=$(jq -r '.declaration_generation' "$TMP/leave-after.json")
GOT_ACTIVE=$(jq -r '.active' "$TMP/leave-after.json")
if [ "$GOT_GEN" != "$GEN" ] || [ "$GOT_ACTIVE" != "true" ]; then
  fail "ack rewrote the declaration (generation=$GOT_GEN active=$GOT_ACTIVE)"
else
  ok "ack leaves the declaration unchanged"
fi

# A third session, started after the declaration, sees the same token.
run_out 0 "$REL" status --repo "$REPO" --session sess-c --now 100 || true
expect_line "late session is told to arm" "arm $GEN $CHECKIN"

# A newly active session may discover the record at check-in. It has no
# Monitor to ack. It must not complete early, nor invent an ID on completion.
run_out 1 "$REL" complete --repo "$REPO" --session inline --generation "$GEN" --now 100 || true
expect_line "an unarmed session cannot finish early" "rejected"
run_out 1 "$REL" begin --repo "$REPO" --session inline --generation "$GEN" --now 100 || true
expect_line "an inline session cannot begin early" "rejected"
run_out 0 "$REL" begin --repo "$REPO" --session inline --generation "$GEN" --now "$CHECKIN" || true
expect_line "an inline due session proves and records its start" "proved"
# The declarer naturally retires while the peer is inside its own /pause.
"$SS" --set ".repos[\"$REPO\"].leave.active=false" --set ".repos[\"$REPO\"].leave.winddown_generation=null" || fail "retire declaration"
run_out 1 "$REL" begin --repo "$REPO" --session stranger --generation "$GEN" --now "$CHECKIN" || true
expect_line "retirement cannot authorize a new pause" "rejected"
run_out 1 "$REL" complete --repo "$REPO" --session stranger --generation "$GEN" --now "$CHECKIN" || true
expect_line "retirement cannot create a new receipt" "rejected"
run_out 0 "$REL" complete --repo "$REPO" --session inline --generation "$GEN" --now "$CHECKIN" || true
expect_line "a due session records its inline pause" "completed"
inline=$("$SS" --get-json ".repos[\"$REPO\"].leave_watches.inline")
jq -e '.completed == true and .task_id == null' <<<"$inline" >/dev/null || fail "inline pause invented a task"
run_out 0 "$REL" notice --repo "$REPO" --session inline || true
expect_line "completed inline session stays quiet" ""
"$SS" --set ".repos[\"$REPO\"].leave.declaration_generation=null" || fail "invalidate token"
run_out 1 "$REL" complete --repo "$REPO" --session inline --generation "$GEN" --now "$CHECKIN" || true
expect_line "a cleared generation cannot complete an old receipt" "rejected"
seed "\"$GEN\"" true true "\"$GEN\"" || fail "restore live declaration"


# A restore can land between generation publication and the declarer ack.
# Its existing job gets a real retry path; an idle session got none above.
"$SS" --set ".repos[\"$REPO\"].leave_watches[\"sess-a\"].generation=\"pending\"" || fail "model publication gap"
gap_note=$(jq -nc --arg cwd "$TMP/checkout" \
  '{hook_event_name:"SessionStart",session_id:"sess-c",cwd:$cwd}' | "$HOOKS/pause-all-relay.sh")
[[ "$gap_note" == *"--arm-command --session sess-c."* && "$gap_note" != *"$GEN"* ]] ||
  fail "a restored live job in the ack gap lost its retry path"
"$REL" ack --repo "$REPO" --session sess-a --generation "$GEN" --task-id decl-task --role declarer >/dev/null ||
  fail "restore declarer acknowledgement"
# Check-in time reached: wind down, once.
run_out 0 "$REL" status --repo "$REPO" --session sess-b --now "$CHECKIN" || true
expect_line "check-in is due" "due $GEN"

run_out 0 "$REL" complete --repo "$REPO" --session sess-b --generation "$GEN" || true
expect_line "relay completion" "completed"

run_out 0 "$REL" status --repo "$REPO" --session sess-b --now "$((CHECKIN + 10))" || true
expect_line "completed relay stays done" "done"

# Cancel: the declaration goes inactive. The old watch must be stopped, quietly.
"$SS" --set ".repos[\"$REPO\"].leave.active=false" >/dev/null 2>&1 || fail "cancel write"
run_out 0 "$REL" status --repo "$REPO" --session sess-b --now 100 || true
expect_line "cancel stops the old watch and says nothing else" "none stop relay-task"
run_out 1 "$REL" prove --repo "$REPO" --generation "$GEN" || true
expect_line "cancelled declaration does not prove" "rejected"
run_out 0 "$REL" notice --repo "$REPO" --session sess-b || true
expect_line "cancel is never a fresh wind-down notice" ""
run_out 1 "$REL" ack --repo "$REPO" --session sess-d --generation "$GEN" --task-id x --role relay --now 100 || true
expect_line "ack after cancel writes nothing" "rejected"

# Re-declare. The follower's old task is named so it can be stopped, and the new token is the one that proves.
"$SS" --set ".repos[\"$REPO\"].leave.active=true" >/dev/null 2>&1 || fail "reactivate"
"$SS" --set ".repos[\"$REPO\"].leave.declaration_generation=\"$GEN2\"" >/dev/null 2>&1 || fail "redeclare"
"$SS" --set ".repos[\"$REPO\"].leave.winddown_generation=\"$GEN2\"" >/dev/null 2>&1 || fail "redeclare wind"
run_out 0 "$REL" status --repo "$REPO" --session sess-b --now 100 || true
expect_line "re-declare swaps the token and names the old task" "arm $GEN2 $CHECKIN stop relay-task"
run_out 0 "$REL" prove --repo "$REPO" --generation "$GEN2" || true
expect_line "new generation proves" "proved"
run_out 0 "$REL" ack --repo "$REPO" --session sess-a --generation "$GEN2" --task-id new-decl --role declarer || true
expect_line "re-declared generation has an owner" "acked"
run_out 0 "$REL" notice --repo "$REPO" --session sess-b || true
[[ "$REL_OUT" == *"status --repo $REPO --session sess-b "* && "$REL_OUT" != *"$GEN2"* ]] ||
  fail "the moved declaration did not notify the old watcher"
run_out 1 "$REL" prove --repo "$REPO" --generation "$GEN" || true
expect_line "stale generation is rejected" "rejected"

# 8.5 nulls winddown_generation and leaves declaration_generation. Relays still prove.
"$SS" --set ".repos[\"$REPO\"].leave.winddown_generation=null" >/dev/null 2>&1 || fail "null wind generation"
run_out 0 "$REL" prove --repo "$REPO" --generation "$GEN2" || true
expect_line "declaration copy still proves after the declarer disarms" "proved"

# An elicited deadline (winddown_scheduled false) is not a wind-down.
"$SS" --set ".repos[\"$REPO\"].leave.winddown_scheduled=false" >/dev/null 2>&1 || fail "elicit flag"
run_out 0 "$REL" status --repo "$REPO" --session sess-c --now 100 || true
expect_line "elicited deadline is not relayed" "none"
run_out 1 "$REL" prove --repo "$REPO" --generation "$GEN2" || true
expect_line "elicited deadline does not prove" "rejected"

# Idle output is one machine line and no chatter. Restore a live declaration
# the session has already finished, and confirm stderr stays empty.
"$SS" --set ".repos[\"$REPO\"].leave.winddown_scheduled=true" >/dev/null 2>&1 || fail "restore scheduled"
"$SS" --set ".repos[\"$REPO\"].leave.declaration_generation=\"$GEN\"" >/dev/null 2>&1 || fail "restore gen"
"$SS" --set ".repos[\"$REPO\"].leave.winddown_generation=\"$GEN\"" >/dev/null 2>&1 || fail "restore wind"
# sess-b's watch was completed against GEN, then the declaration moved to GEN2
# and back. Re-complete it against GEN so the idle line is `done`.
run_out 0 "$REL" ack --repo "$REPO" --session sess-b --generation "$GEN" --task-id relay-task --role relay --now 100 || true
expect_line "re-ack after the declaration returns" "acked"
run_out 0 "$REL" complete --repo "$REPO" --session sess-b --generation "$GEN" || true
expect_line "re-complete" "completed"
run_out 0 "$REL" status --repo "$REPO" --session sess-b --now 100 || true
expect_line "idle completed session is one quiet line" "done"

run_out 0 "$REL" drop --repo "$REPO" --session sess-b || true
expect_line "drop" "dropped"
run_out 0 "$REL" status --repo "$REPO" --session sess-b --now 100 || true
expect_line "dropped watch arms again" "arm $GEN $CHECKIN"

# Usage stays a usage error and does not touch state.
BEFORE=$("$SS" --get-json ".repos[\"$REPO\"].leave.declaration_generation" 2>/dev/null) || BEFORE=""
run_out 2 "$REL" status --repo 'not a repo' --session sess-b --now 100 || true
if [ "$BEFORE" != "\"$GEN\"" ] && [ "$BEFORE" != "$GEN" ]; then
  fail "usage error disturbed state or the read moved: [$BEFORE]"
else
  ok "usage error leaves state alone"
fi

if [ "$FAILURES" -ne 0 ]; then
  printf 'leave-relay tests: %d failed\n' "$FAILURES" >&2
  exit 1
fi
printf 'leave-relay tests: passed\n'
exit 0
