#!/usr/bin/env bash
# Tests for machine-wide /pause --all (issue #2631).
# catalog: tests — Three sessions across two repos pause together, an unreachable session stays unconfirmed, idle output is empty, forged and stale relays change nothing, resume writes nothing a second time and launches nothing, the relay hook registers sessions and tells only a targeted thread, unconfirmed pauses are listed and resumable, and plain pause parsing and gates are unchanged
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
HOOK="$REPO_ROOT/.claude/hooks/pause-all-relay.sh"

TMP_HOME="$(mktemp -d)"
OUT="$(mktemp -d)"
cleanup() { rm -rf "$TMP_HOME" "$OUT"; }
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
"$PA" --apply --session sess-a >"$OUT/forged.out" 2>"$OUT/forged.err" || FORGED_RC=$?
FORGED_RC=${FORGED_RC:-0}
check_eq "forged apply is refused" "4" "$FORGED_RC"
check_eq "forged apply leaves the gate inactive" "inactive" "$(gate_of owner/alpha sess-a)"
check "$([[ ! -f "$HOME/.claude/session-state.json" ]] && echo true || echo false)" \
  "forged apply writes no session state"
rm -f "$HOME/.claude/pause-all/current.json"
"$PA" --stage --live --session sess-a >/dev/null
GEN1="$(jq -r '.generation' "$HOME/.claude/pause-all/current.json")"
"$PA" --from-text --session sess-a --text "/pause --all $GEN1" >"$OUT/text.out" 2>"$OUT/text.err" || TEXT_RC=$?
TEXT_RC=${TEXT_RC:-0}
check_eq "replayed text is refused" "4" "$TEXT_RC"
check_eq "replayed text leaves the gate inactive" "inactive" "$(gate_of owner/alpha sess-a)"
"$PA" --stage --live --session sess-a >/dev/null
"$PA" --apply --session sess-a --generation "$GEN1" >"$OUT/stale.out" 2>"$OUT/stale.err" || STALE_RC=$?
STALE_RC=${STALE_RC:-0}
check_eq "stale generation is refused" "4" "$STALE_RC"
check_eq "stale generation leaves the gate inactive" "inactive" "$(gate_of owner/alpha sess-a)"
check "$([[ ! -f "$HOME/.claude/session-state.json" ]] && echo true || echo false)" \
  "stale and text relays write no session state"

# --- resume launches nothing and a second resume writes nothing -------------
echo "== resume =="
reset_home
reg sess-a owner/alpha Alpha
reg sess-b owner/beta Beta
"$PA" --dispatch --live --json --session sess-a >/dev/null
SS="$HOME/.claude/session-state.json"
# Every scalar path outside the pause records and gate state, before and after.
other_paths() { jq -c '[paths(scalars) | map(tostring) | join(".")] | map(select(test("pauses|execution|refill") | not)) | sort' "$SS"; }
OTHER_BEFORE="$(other_paths)"
REG_BEFORE="$(cat "$HOME/.claude/pause-all/registry/"*.json | shasum -a 256)"
"$PA" --resume --session sess-a
check_eq "resumed gate is inactive" "inactive" "$(gate_of owner/alpha sess-a)"
check_eq "sibling gate stays active" "active" "$(gate_of owner/beta sess-b)"
check_eq "resumed record is closed" "false" "$(paused_flag '.repos["owner/alpha"].pauses["sess-a"].active')"
check_eq "sibling record stays active" "true" "$(paused_flag '.repos["owner/beta"].pauses["sess-b"].active')"
check_eq "resume writes no state outside pauses, gate and refill (no task launched)" "$OTHER_BEFORE" "$(other_paths)"
check_eq "resume leaves the registry untouched" "$REG_BEFORE" "$(cat "$HOME/.claude/pause-all/registry/"*.json | shasum -a 256)"
LIST1="$("$PA" --list --json)"
check_eq "list keeps the sibling" "sess-b" "$(jq -r '.[].session_id' <<<"$LIST1")"
SS_BEFORE="$(shasum -a 256 <"$SS")"
"$PA" --resume --session sess-a
check_eq "second resume writes nothing" "$SS_BEFORE" "$(shasum -a 256 <"$SS")"
check_eq "second resume still lists only the sibling" "sess-b" \
  "$(jq -r '.[].session_id' <<<"$("$PA" --list --json)")"
check_eq "second resume leaves the sibling gate active" "active" "$(gate_of owner/beta sess-b)"

# --- an unconfirmed pause is listed and resumable ---------------------------
echo "== unconfirmed list and resume =="
reset_home
reg sess-u owner/alpha Unconf --task t-live:live
"$PA" --dispatch --live --json --session sess-u >/dev/null
check_eq "unconfirmed gate is armed" "active" "$(gate_of owner/alpha sess-u)"
check_eq "unconfirmed session is listed with its state" "sess-u stops_unconfirmed" \
  "$("$PA" --list --json | jq -r '.[] | "\(.session_id) \(.state)"')"
check_eq "unconfirmed session is pending" "$(jq -r .generation "$HOME/.claude/pause-all/current.json")" \
  "$("$PA" --pending --session sess-u)"
"$PA" --resume --session sess-u
RESUME_RC=$?
check_eq "unconfirmed session resumes" "0" "$RESUME_RC"
check_eq "unconfirmed resume clears the gate" "inactive" "$(gate_of owner/alpha sess-u)"
check_eq "resumed session is no longer pending" "" "$("$PA" --pending --session sess-u)"

# --- a session unreachable at dispatch pauses itself on its own apply ---------
echo "== self-apply after unreachable =="
reset_home
reg sess-a owner/alpha Alpha
reg sess-c owner/beta Gamma --unreachable
"$PA" --dispatch --live --json --session sess-a >/dev/null
check_eq "unreachable gate inactive after dispatch" "inactive" "$(gate_of owner/beta sess-c)"
"$PA" --apply --session sess-c
check_eq "self-apply arms the gate" "active" "$(gate_of owner/beta sess-c)"
check_eq "self-apply writes the pause record" "true" "$(paused_flag '.repos["owner/beta"].pauses["sess-c"].active')"
check_eq "self-apply moves the session from not confirmed to paused" "0 1" \
  "$("$PA" --report --json | jq -r '"\([.not_confirmed[] | select(.session_id=="sess-c")] | length) \([.paused[] | select(.session_id=="sess-c")] | length)"')"

# --- cwd-only listings map to the directory's repo --------------------------
echo "== cwd mapping =="
reset_home
GITDIR="$OUT/gamma-repo"
mkdir -p "$GITDIR"
git -C "$GITDIR" init -q
git -C "$GITDIR" remote add origin https://github.com/Owner/Gamma.git
jq -n --arg d "$GITDIR" --arg nd "$OUT" '{sessions:[
  {id:"local_cwd-1", title:"From cwd", cwd:$d},
  {id:"local_cwd-2", title:"No repo", cwd:$nd}]}' >"$OUT/listing.json"
DISC="$("$PA" --discover --sessions "$OUT/listing.json")"
check_eq "cwd row maps to its origin repo" "owner/gamma" \
  "$(jq -r '.[] | select(.session_id=="cwd-1") | .repo' <<<"$DISC")"
check_eq "a non-repo cwd stays repo-less" "" \
  "$(jq -r '.[] | select(.session_id=="cwd-2") | .repo' <<<"$DISC")"
"$PA" --register --session sess-cwd --cwd "$GITDIR" --tasks-unknown
check_eq "register --cwd records the repo" "owner/gamma" \
  "$(jq -r .repo "$HOME/.claude/pause-all/registry/sess-cwd.json")"
check_eq "register --cwd names the thread by directory" "gamma-repo" \
  "$(jq -r .thread "$HOME/.claude/pause-all/registry/sess-cwd.json")"

# --- the relay hook ----------------------------------------------------------
echo "== relay hook =="
reset_home
payload() { jq -cn --arg e "$1" --arg s "$2" --arg c "$3" '{hook_event_name:$e, session_id:$s, cwd:$c}'; }
H_OUT="$(payload SessionStart hook-a "$GITDIR" | "$HOOK")"
check_eq "SessionStart prints nothing" "" "$H_OUT"
check_eq "SessionStart registers the hook-native id" "hook-a owner/gamma" \
  "$(jq -r '"\(.session_id) \(.repo)"' "$HOME/.claude/pause-all/registry/hook-a.json")"
check_eq "hook registration leaves tasks unknown" "null" \
  "$(jq -c .tasks "$HOME/.claude/pause-all/registry/hook-a.json")"
H_OUT="$(payload UserPromptSubmit hook-b "$GITDIR" | "$HOOK")"
check_eq "a prompt with no order prints nothing" "" "$H_OUT"
check "$([[ -f "$HOME/.claude/pause-all/registry/hook-b.json" ]] && echo true || echo false)" \
  "a session predating the hook registers on its first prompt"
"$PA" --dispatch --live --json --session hook-a >/dev/null
check_eq "dispatch arms the hook-registered gate" "active" "$(gate_of owner/gamma hook-b)"
H_OUT="$(payload UserPromptSubmit hook-b "$GITDIR" | "$HOOK")"
check "$(grep -q 'pause-all.sh --apply --session hook-b' <<<"$H_OUT" && echo true || echo false)" \
  "a targeted thread is told to run its own pause on its next prompt"
H_OUT="$(payload PostToolUse hook-b "$GITDIR" | "$HOOK")"
check_eq "PostToolUse carries the notice as additionalContext" "PostToolUse" \
  "$(jq -r '.hookSpecificOutput.hookEventName' <<<"$H_OUT" 2>/dev/null)"
H_OUT="$(payload PostToolUse hook-b "$GITDIR" | "$HOOK")"
check_eq "PostToolUse tells a thread once per order" "" "$H_OUT"
H_OUT="$(payload UserPromptSubmit hook-z "$GITDIR" | "$HOOK")"
check_eq "a session the order does not name hears nothing" "" "$H_OUT"
"$PA" --apply --session hook-b
"$PA" --confirm-stops --session hook-b
H_OUT="$(payload UserPromptSubmit hook-b "$GITDIR" | "$HOOK")"
check_eq "a confirmed thread hears nothing more" "" "$H_OUT"
H_OUT="$(printf 'not json' | "$HOOK")"
H_RC=$?
check_eq "a bad payload fails open" "0 " "$H_RC $H_OUT"
payload SessionEnd hook-b "$GITDIR" | "$HOOK"
check "$([[ ! -f "$HOME/.claude/pause-all/registry/hook-b.json" ]] && echo true || echo false)" \
  "SessionEnd removes the registry entry"
check "$(jq -e --arg c "$(basename "$HOOK")" '[.hooks[] | .[] | .hooks[] | select(.command | endswith($c))] | length == 4' "$REPO_ROOT/global-settings.json" >/dev/null && echo true || echo false)" \
  "the hook is registered on four events in global-settings.json"

# --- two dispatches do not leave two open orders ----------------------------
echo "== concurrent orders =="
reset_home
reg sess-a owner/alpha Alpha
"$PA" --stage --live --session sess-a >/dev/null &
"$PA" --stage --live --session sess-a >/dev/null &
wait
OPEN_ORDERS="$(jq -s '[.[] | select(.status == "open")] | length' "$HOME/.claude/pause-all/orders/"*.json)"
check_eq "exactly one order stays open" "1" "$OPEN_ORDERS"
check_eq "the open order is the current one" "$(jq -r .generation "$HOME/.claude/pause-all/current.json")" \
  "$(jq -rs '.[] | select(.status == "open") | .generation' "$HOME/.claude/pause-all/orders/"*.json)"

# --- plain /pause window parsing is unchanged --------------------------------
echo "== plain /pause parsing =="
PARSE_BLOCK="$(awk '/^WINDOW_MINUTES=15$/{on=1} on{print} /^WINDOW_EXPIRED=false$/{if(on) exit}' "$PAUSE_SKILL")"
parse() {
  ARGUMENTS="$1" T_START=0 bash -c "$PARSE_BLOCK"'
printf "%s %s" "$WINDOW_MINUTES" "$PAUSE_ALL"' 2>/dev/null
  printf ' rc=%s' "$?"
}
check_eq "/pause 5 --window 10: the first value wins" "5 false rc=0" "$(parse '5 --window 10')"
check_eq "/pause 5 --window: a trailing --window is ignored" "5 false rc=0" "$(parse '5 --window')"
check_eq "/pause --window 7 3" "7 false rc=0" "$(parse '--window 7 3')"
check_eq "/pause with no arguments" "15 false rc=0" "$(parse '')"
check_eq "/pause x is rejected" " rc=2" "$(parse 'x')"
check_eq "/pause 5 --all" "5 true rc=0" "$(parse '5 --all')"
check_eq "/pause --all --window 3" "3 true rc=0" "$(parse '--all --window 3')"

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
