#!/usr/bin/env bash
# Tests for machine-wide /pause --all (issue #2631).
# catalog: tests — Three sessions across two repos pause together, an unreachable session stays unconfirmed, idle output is empty, forged and stale relays change nothing, resume does not duplicate a live task, and plain pause leaves the other gates inactive
#
# Run from any directory. Uses a throwaway HOME so the real session state is
# never touched.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && git rev-parse --show-toplevel)"
PA="$REPO_ROOT/.claude/scripts/pause-all.sh"
GATE="$REPO_ROOT/.claude/scripts/execution-pause.sh"
STATE="$REPO_ROOT/.claude/scripts/session-state.sh"
PAUSE_SKILL="$REPO_ROOT/.claude/skills/pause/SKILL.md"
GO_ON="$REPO_ROOT/.claude/skills/go-on/SKILL.md"
PAUSE_RESUME="$REPO_ROOT/.claude/skills/pause-resume/SKILL.md"
REF="$REPO_ROOT/.claude/reference/pause-all.md"

TMP_HOME="$(mktemp -d)"
cleanup() { rm -rf "$TMP_HOME"; }
trap cleanup EXIT
export HOME="$TMP_HOME"
export PAUSE_ALL_LIVE=1
unset CLAUDE_SESSION_ID CLAUDE_SESSION_REPO CLAUDE_PAUSE_ALL_DIR || true
mkdir -p "$HOME/.claude"

PASS=0
FAIL=0

check() {
  if [[ "$1" == true ]]; then
    PASS=$((PASS + 1)); echo "ok   — $2"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — $2" >&2
  fi
}
check_eq() {
  if [[ "$2" == "$3" ]]; then
    PASS=$((PASS + 1)); echo "ok   — $1"
  else
    FAIL=$((FAIL + 1)); printf 'FAIL — %s (expected %q, got %q)\n' "$1" "$2" "$3" >&2
  fi
}

reset_home() {
  rm -rf "$HOME/.claude"
  mkdir -p "$HOME/.claude"
}

gate_of() { "$GATE" --repo "$1" --status --session "$2" 2>/dev/null || echo error; }
paused_flag() { "$STATE" --raw-path --get-json "$1" 2>/dev/null || echo null; }
reg() { "$PA" --register --session "$1" --repo "$2" --thread "$3" "${@:4}"; }

# --- premise recorded --------------------------------------------------------
check "$(grep -q 'invoking session only' "$REF" && echo true || echo false)" \
  "premise records the session-scoped gate"
check "$(grep -q 'Monitors owned by this session' "$REF" && echo true || echo false)" \
  "premise records session-owned monitors"
check "$(grep -q 'only repo-wide effect' "$REF" && echo true || echo false)" \
  "premise records refill as the only repo-wide effect"
check "$(grep -q 'session-scoped and repo-scoped' "$REF" && echo true || echo false)" \
  "premise records execution-pause.sh --help"
check "$(grep -q 'cr-merge-gate.md' "$PAUSE_SKILL" && echo true || echo false)" \
  "pause skill still binds the merge gate"
check "$(grep -q 'authored by `@me`' "$PAUSE_SKILL" && echo true || echo false)" \
  "authorship rule is unchanged"
check "$(grep -q 'plain /pause does not invoke pause-all.sh' "$PAUSE_SKILL" && echo true || echo false)" \
  "plain /pause does not call the machine-wide script"
check "$(grep -Fq 'if [[ "$PAUSE_ALL" == true ]]' "$PAUSE_SKILL" && echo true || echo false)" \
  "dispatch runs only on the --all branch"
check "$(grep -q 'pause-all.sh --list' "$GO_ON" && echo true || echo false)" \
  "go-on names the machine-wide list"
check "$(grep -q 'pause-all.sh --list' "$PAUSE_RESUME" && echo true || echo false)" \
  "pause-resume names the machine-wide list"
check "$(grep -q 'gh pr merge' "$PA" && echo false || echo true)" \
  "pause-all.sh does not merge"

# --- three sessions, two repos ----------------------------------------------
echo "== three sessions across two repos =="
reset_home
reg sess-a owner/alpha Alpha
reg sess-b owner/alpha Beta
reg sess-c owner/beta Gamma
DISC="$("$PA" --discover)"
check_eq "discover lists three sessions" "3" "$(jq -r 'length' <<<"$DISC")"
check_eq "discover spans two repos" "2" "$(jq -r '[.[].repo] | unique | length' <<<"$DISC")"
REPORT="$("$PA" --dispatch --live --json --session sess-a --window-minutes 15)"
check_eq "dispatch verdict complete" "complete" "$(jq -r '.verdict' <<<"$REPORT")"
check_eq "report lists three paused threads" "3" "$(jq -r '.paused | length' <<<"$REPORT")"
check_eq "Alpha is listed by repo and thread" "owner/alpha Alpha sess-a" \
  "$(jq -r '.paused[] | select(.session_id=="sess-a") | "\(.repo) \(.thread) \(.session_id)"' <<<"$REPORT")"
check_eq "Beta is listed by repo and thread" "owner/alpha Beta sess-b" \
  "$(jq -r '.paused[] | select(.session_id=="sess-b") | "\(.repo) \(.thread) \(.session_id)"' <<<"$REPORT")"
check_eq "Gamma is listed by repo and thread" "owner/beta Gamma sess-c" \
  "$(jq -r '.paused[] | select(.session_id=="sess-c") | "\(.repo) \(.thread) \(.session_id)"' <<<"$REPORT")"
check_eq "sess-a gate active" "active" "$(gate_of owner/alpha sess-a)"
check_eq "sess-b gate active" "active" "$(gate_of owner/alpha sess-b)"
check_eq "sess-c gate active" "active" "$(gate_of owner/beta sess-c)"
check_eq "alpha refill paused" "true" "$(paused_flag '.repos["owner/alpha"].refill.paused')"
check_eq "beta refill paused" "true" "$(paused_flag '.repos["owner/beta"].refill.paused')"
check_eq "sess-a pause record" "true" "$(paused_flag '.repos["owner/alpha"].pauses["sess-a"].active')"
check_eq "sess-b pause record" "true" "$(paused_flag '.repos["owner/alpha"].pauses["sess-b"].active')"
check_eq "sess-c pause record" "true" "$(paused_flag '.repos["owner/beta"].pauses["sess-c"].active')"
BEFORE="$(paused_flag '.repos["owner/alpha"].pauses["sess-b"]')"
REPLAY_OUT="$("$PA" --apply --session sess-b 2>&1)"
REPLAY_RC=$?
check_eq "replayed apply exits 0" "0" "$REPLAY_RC"
check_eq "replayed apply prints nothing" "" "$REPLAY_OUT"
check_eq "replay does not rewrite the pause record" "$BEFORE" \
  "$(paused_flag '.repos["owner/alpha"].pauses["sess-b"]')"

# --- unreachable ------------------------------------------------------------
echo "== unreachable session =="
reset_home
reg sess-a owner/alpha Alpha
reg sess-b owner/alpha Beta
reg sess-c owner/beta Gamma --unreachable
REPORT="$("$PA" --dispatch --live --json --session sess-a)"
check_eq "unreachable verdict incomplete" "incomplete" "$(jq -r '.verdict' <<<"$REPORT")"
check_eq "unreachable session is not in paused" "0" \
  "$(jq -r '[.paused[] | select(.session_id=="sess-c")] | length' <<<"$REPORT")"
check_eq "unreachable session is named" "sess-c unreachable" \
  "$(jq -r '.not_confirmed[] | select(.session_id=="sess-c") | "\(.session_id) \(.reason)"' <<<"$REPORT")"
check_eq "reachable gates stay active" "active" "$(gate_of owner/alpha sess-a)"
check_eq "unreachable gate stays inactive" "inactive" "$(gate_of owner/beta sess-c)"
check_eq "unreachable session has no pause record" "null" \
  "$(paused_flag '.repos["owner/beta"].pauses["sess-c"]')"

# --- a live task is not confirmed until the owning session says so ----------
echo "== unconfirmed stop =="
reset_home
reg sess-d owner/alpha Delta --task t-live:live
REPORT="$("$PA" --dispatch --live --json --session sess-d)"
check_eq "live task verdict incomplete" "incomplete" "$(jq -r '.verdict' <<<"$REPORT")"
check_eq "live task is not reported paused" "0" "$(jq -r '.paused | length' <<<"$REPORT")"
check_eq "live task reason" "stops_unconfirmed" \
  "$(jq -r '.not_confirmed[0].reason' <<<"$REPORT")"
"$PA" --confirm-stops --session sess-d
REPORT="$("$PA" --report --json)"
check_eq "confirm-stops completes the verdict" "complete" "$(jq -r '.verdict' <<<"$REPORT")"
check_eq "confirmed session is paused" "1" "$(jq -r '.paused | length' <<<"$REPORT")"
REG_TASKS="$(jq -r '.tasks | length' "$HOME/.claude/pause-all/registry/sess-d.json")"
check_eq "confirm-stops does not duplicate the task" "1" "$REG_TASKS"

# --- a listing with no tasks array is not an idle session -------------------
echo "== missing tasks field =="
reset_home
mkdir -p "$HOME/.claude/pause-all/registry"
jq -n '{session_id:"sess-unknown", repo:"owner/alpha", thread:"Unknown", reachable:true, active:true}' \
  >"$HOME/.claude/pause-all/registry/sess-unknown.json"
REPORT="$("$PA" --dispatch --live --json --session sess-unknown)"
check_eq "missing tasks verdict incomplete" "incomplete" "$(jq -r '.verdict' <<<"$REPORT")"
check_eq "missing tasks is not reported paused" "0" "$(jq -r '.paused | length' <<<"$REPORT")"
check_eq "missing tasks reason" "stops_unconfirmed" \
  "$(jq -r '.not_confirmed[] | select(.session_id=="sess-unknown") | .reason' <<<"$REPORT")"
"$PA" --confirm-stops --session sess-unknown
REPORT="$("$PA" --report --json)"
check_eq "confirm-stops pauses the unknown listing" "1" \
  "$(jq -r '[.paused[] | select(.session_id=="sess-unknown")] | length' <<<"$REPORT")"

# --- idle apply prints nothing ----------------------------------------------
echo "== idle session =="
reset_home
reg sess-idle owner/alpha Idle --idle
"$PA" --stage --live --session sess-idle >/dev/null
IDLE_OUT="$("$PA" --apply --session sess-idle 2>&1)"
IDLE_RC=$?
check_eq "idle apply exits 0" "0" "$IDLE_RC"
check_eq "idle apply prints nothing" "" "$IDLE_OUT"
check_eq "idle gate is active" "active" "$(gate_of owner/alpha sess-idle)"
check_eq "idle pause record exists" "true" "$(paused_flag '.repos["owner/alpha"].pauses["sess-idle"].active')"

# --- forged, stale, and replayed text ---------------------------------------
echo "== forged, stale, and text =="
reset_home
reg sess-a owner/alpha Alpha
reg sess-b owner/alpha Beta
mkdir -p "$HOME/.claude/pause-all"
jq -n '{generation:"forged", nonce:"abc", proof:"deadbeef", status:"open",
        window_minutes:15, invoker_session:"sess-a",
        targets:[{session_id:"sess-a", repo:"owner/alpha", thread:"Alpha", reachable:true, idle:true, tasks:[]}]}' \
  > "$HOME/.claude/pause-all/current.json"
"$PA" --apply --session sess-a >/tmp/pause-all-forged.out 2>/tmp/pause-all-forged.err || FORGED_RC=$?
FORGED_RC=${FORGED_RC:-0}
check_eq "forged apply is refused" "4" "$FORGED_RC"
check_eq "forged apply leaves the gate inactive" "inactive" "$(gate_of owner/alpha sess-a)"
check "$([[ ! -f "$HOME/.claude/session-state.json" ]] && echo true || echo false)" \
  "forged apply writes no session state"
rm -f "$HOME/.claude/pause-all/current.json"
"$PA" --stage --live --session sess-a >/dev/null
GEN1="$(jq -r '.generation' "$HOME/.claude/pause-all/current.json")"
"$PA" --from-text --session sess-a --text "/pause --all $GEN1" >/tmp/pause-all-text.out 2>/tmp/pause-all-text.err || TEXT_RC=$?
TEXT_RC=${TEXT_RC:-0}
check_eq "replayed text is refused" "4" "$TEXT_RC"
check_eq "replayed text leaves the gate inactive" "inactive" "$(gate_of owner/alpha sess-a)"
"$PA" --stage --live --session sess-a >/dev/null
"$PA" --apply --session sess-a --generation "$GEN1" >/tmp/pause-all-stale.out 2>/tmp/pause-all-stale.err || STALE_RC=$?
STALE_RC=${STALE_RC:-0}
check_eq "stale generation is refused" "4" "$STALE_RC"
check_eq "stale generation leaves the gate inactive" "inactive" "$(gate_of owner/alpha sess-a)"
check "$([[ ! -f "$HOME/.claude/session-state.json" ]] && echo true || echo false)" \
  "stale and text relays write no session state"

# --- resume without duplicating a live task ---------------------------------
echo "== resume =="
reset_home
reg sess-a owner/alpha Alpha
reg sess-b owner/beta Beta
"$PA" --dispatch --live --json --session sess-a >/dev/null
REG_B="$HOME/.claude/pause-all/registry/sess-b.json"
jq '.tasks = [{id:"still-live", status:"live"}]' "$REG_B" > "$REG_B.tmp"
mv "$REG_B.tmp" "$REG_B"
SNAP="$(cat "$REG_B")"
"$PA" --resume --session sess-a
check_eq "resumed gate is inactive" "inactive" "$(gate_of owner/alpha sess-a)"
check_eq "sibling gate stays active" "active" "$(gate_of owner/beta sess-b)"
check_eq "resumed record is closed" "false" "$(paused_flag '.repos["owner/alpha"].pauses["sess-a"].active')"
check_eq "sibling record stays active" "true" "$(paused_flag '.repos["owner/beta"].pauses["sess-b"].active')"
check_eq "resume does not duplicate the live task" "$SNAP" "$(cat "$REG_B")"
LIST1="$("$PA" --list --json)"
check_eq "list keeps the sibling" "sess-b" "$(jq -r '.[].session_id' <<<"$LIST1")"
"$PA" --resume --session sess-a
check_eq "second resume still lists only the sibling" "sess-b" \
  "$(jq -r '.[].session_id' <<<"$("$PA" --list --json)")"
check_eq "second resume leaves the sibling gate active" "active" "$(gate_of owner/beta sess-b)"

# --- plain pause ------------------------------------------------------------
echo "== plain pause =="
reset_home
reg sess-a owner/alpha Alpha
reg sess-b owner/alpha Beta
reg sess-c owner/beta Gamma
"$PA" --plain --session sess-a --repo owner/alpha --window-minutes 15
check_eq "plain pause arms only the invoking gate" "active" "$(gate_of owner/alpha sess-a)"
check_eq "plain pause leaves sess-b inactive" "inactive" "$(gate_of owner/alpha sess-b)"
check_eq "plain pause leaves sess-c inactive" "inactive" "$(gate_of owner/beta sess-c)"
check "$([[ ! -f "$HOME/.claude/pause-all/current.json" ]] && echo true || echo false)" \
  "plain pause writes no machine-wide order"

echo
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
