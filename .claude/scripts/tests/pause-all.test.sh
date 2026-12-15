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
cleanup() {
  local rc=$?
  rm -rf "$TMP_HOME" "$OUT"
  # A death before any check (set -u, a killed command) used to exit 1 with
  # only the "ok" lines already printed. Name it.
  if [[ "$rc" -ne 0 && "${FAIL:-0}" -eq 0 ]]; then
    printf 'FAIL: pause-all.test.sh exited %s without a named check (near %s)\n' \
      "$rc" "${BASH_COMMAND:-unknown}" >&2
  fi
}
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
    FAIL=$((FAIL + 1)); echo "FAIL: $2" >&2
  fi
}
check_eq() {
  if [[ "$2" == "$3" ]]; then
    PASS=$((PASS + 1)); echo "ok   — $1"
  else
    FAIL=$((FAIL + 1)); printf 'FAIL: %s (expected %q, got %q)\n' "$1" "$2" "$3" >&2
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
check "$(grep -q -- '--this-thread does not invoke pause-all.sh' "$PAUSE_SKILL" && echo true || echo false)" \
  "a this-thread pause does not call the script (issue #2707 made the repo the default)"
check "$(grep -Fq 'if [[ "$PAUSE_SCOPE" == repo || "$PAUSE_SCOPE" == machine ]]' "$PAUSE_SKILL" && echo true || echo false)" \
  "dispatch runs only for the repo and machine scopes"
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

# --- a subagent's tool call never takes the parent's notice -----------------
echo "== subagent tool calls =="
reset_home
sub_payload() { jq -cn --arg s "$1" --arg c "$2" --arg a "$3" '{hook_event_name:"PostToolUse", session_id:$s, cwd:$c, agent_id:$a, agent_type:"general-purpose"}'; }
payload SessionStart par-a "$GITDIR" | "$HOOK"
payload SessionStart par-b "$GITDIR" | "$HOOK"
"$PA" --dispatch --live --json --session par-a >/dev/null
H_OUT="$(sub_payload par-b "$GITDIR" agent-123 | "$HOOK")"
check_eq "a subagent's PostToolUse hears nothing" "" "$H_OUT"
check "$([[ ! -e "$HOME/.claude/pause-all/notified" ]] && echo true || echo false)" \
  "a subagent's PostToolUse does not consume the once-per-order notice"
H_OUT="$(payload PostToolUse par-b "$GITDIR" | "$HOOK")"
check "$(grep -q 'pause-all.sh --apply --session par-b' <<<"$(jq -r '.hookSpecificOutput.additionalContext' <<<"$H_OUT" 2>/dev/null)" && echo true || echo false)" \
  "the parent thread's own next tool call still gets the notice"

# --- the invoking thread is told it ran the pause itself ---------------------
echo "== invoker wording =="
H_OUT="$(payload UserPromptSubmit par-a "$GITDIR" | "$HOOK")"
check "$(grep -q 'this thread ran /pause --all' <<<"$H_OUT" && echo true || echo false)" \
  "the invoker's notice says this thread ran the pause"
check "$(grep -q 'in another thread' <<<"$H_OUT" && echo false || echo true)" \
  "the invoker is not told the pause came from another thread"
check "$(grep -q 'pause-all.sh --confirm-stops --session par-a' <<<"$H_OUT" && echo true || echo false)" \
  "the invoker is asked to confirm its own stops"
check "$(grep -Fq 'pause-all.sh --confirm-stops --session "${CLAUDE_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-default}}" ${CLAUDE_CODE_HOST_SESSION_ID:+--host-session' "$PAUSE_SKILL" && echo true || echo false)" \
  "skill Step 3 has the invoking thread confirm its stops"

# --- a thread resumed by /go-on or /pause-resume is not asked again ----------
echo "== resumed through the record =="
reset_home
payload SessionStart go-a "$GITDIR" | "$HOOK"
payload SessionStart go-b "$GITDIR" | "$HOOK"
"$PA" --dispatch --live --json --session go-a >/dev/null
GEN_GO="$(jq -r .generation "$HOME/.claude/pause-all/current.json")"
check_eq "go-b is pending before it resumes" "$GEN_GO" "$("$PA" --pending --session go-b)"
# What /go-on and /pause-resume write: only the record, never the receipt.
"$STATE" --raw-path --set '.repos["owner/gamma"].pauses["go-b"].active=false' >/dev/null
check_eq "a record closed by /go-on is not pending" "" "$("$PA" --pending --session go-b)"
check_eq "pending marks that receipt resumed" "true" \
  "$(jq -r .resumed "$HOME/.claude/pause-all/receipts/$GEN_GO/go-b.json")"
H_OUT="$(payload UserPromptSubmit go-b "$GITDIR" | "$HOOK")"
check_eq "a resumed thread's next prompt hears nothing" "" "$H_OUT"
"$STATE" --raw-path --set '.repos["owner/gamma"].pauses["go-a"].active=false' >/dev/null
"$PA" --resume --session go-a
check_eq "resume of an already-closed record marks the receipt resumed" "true" \
  "$(jq -r .resumed "$HOME/.claude/pause-all/receipts/$GEN_GO/go-a.json")"
check_eq "every target resumed closes the order" "closed" \
  "$(jq -r .status "$HOME/.claude/pause-all/current.json")"
check_eq "the closed order is closed in orders/ too" "closed" \
  "$(jq -r .status "$HOME/.claude/pause-all/orders/$GEN_GO.json")"

# --- crashed sessions go stale and are pruned --------------------------------
echo "== stale registry entries =="
reset_home
reg sess-live owner/alpha Live
reg sess-dead owner/alpha Dead
reg sess-ancient owner/beta Ancient
touch -t "$(date -v-13H +%Y%m%d%H%M 2>/dev/null || date -d '13 hours ago' +%Y%m%d%H%M)" \
  "$HOME/.claude/pause-all/registry/sess-dead.json"
touch -t 200001010000 "$HOME/.claude/pause-all/registry/sess-ancient.json"
DISC="$("$PA" --discover)"
check "$([[ ! -f "$HOME/.claude/pause-all/registry/sess-ancient.json" ]] && echo true || echo false)" \
  "an entry far past the prune age is deleted"
check_eq "an entry not seen for 13 hours is stale" "false stale" \
  "$(jq -r '.[] | select(.session_id=="sess-dead") | "\(.reachable) \(.reason)"' <<<"$DISC")"
check_eq "a fresh entry is reachable" "true" \
  "$(jq -r '.[] | select(.session_id=="sess-live") | .reachable' <<<"$DISC")"
check_eq "PAUSE_ALL_STALE_HOURS widens the window" "true" \
  "$(PAUSE_ALL_STALE_HOURS=24 "$PA" --discover | jq -r '.[] | select(.session_id=="sess-dead") | .reachable')"
REPORT="$("$PA" --dispatch --live --json --session sess-live)"
check_eq "a stale session does not hold the verdict incomplete" "complete" "$(jq -r .verdict <<<"$REPORT")"
check_eq "a stale session is reported as not confirmed, reason stale" "sess-dead stale" \
  "$(jq -r '.not_confirmed[] | "\(.session_id) \(.reason)"' <<<"$REPORT")"
check_eq "a stale session is not gated" "inactive" "$(gate_of owner/alpha sess-dead)"
check_eq "a stale session gets no pause record" "null" "$(paused_flag '.repos["owner/alpha"].pauses["sess-dead"]')"
check_eq "a stale session is not listed as parked" "sess-live" "$("$PA" --list --json | jq -r '.[].session_id')"
check_eq "an order with only stale leftovers is closed" "closed" "$(jq -r .status "$HOME/.claude/pause-all/current.json")"
REPLAY_OUT="$("$PA" --apply --session sess-live 2>&1)"
check_eq "a replayed apply of a closed order still exits 0 silently" "0 " "$? $REPLAY_OUT"
"$PA" --apply --session sess-dead >/dev/null 2>&1
check_eq "a closed order applies nothing new" "4 inactive" "$? $(gate_of owner/alpha sess-dead)"
reset_home
payload SessionStart hook-old "$GITDIR" | "$HOOK"
touch -t 200101010000 "$HOME/.claude/pause-all/registry/hook-old.json"
payload PostToolUse hook-old "$GITDIR" | "$HOOK"
check_eq "a tool call refreshes the registry entry" "true" \
  "$(PAUSE_ALL_PRUNE_HOURS=99999 "$PA" --discover | jq -r '.[] | select(.session_id=="hook-old") | .reachable')"

# --- the per-tool-call cost stays off pause-all.sh ---------------------------
echo "== hook cost =="
reset_home
FAKE="$OUT/fake"
mkdir -p "$FAKE/hooks" "$FAKE/scripts"
cp "$HOOK" "$FAKE/hooks/pause-all-relay.sh"
cat >"$FAKE/scripts/pause-all.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$OUT/pa-calls.log"
exec "$PA" "\$@"
EOF
chmod +x "$FAKE/hooks/pause-all-relay.sh" "$FAKE/scripts/pause-all.sh"
FHOOK="$FAKE/hooks/pause-all-relay.sh"
payload SessionStart cost-a "$GITDIR" | "$FHOOK"
payload SessionStart cost-b "$GITDIR" | "$FHOOK"
"$PA" --dispatch --live --json --session cost-a >/dev/null
GEN_C="$(jq -r .generation "$HOME/.claude/pause-all/current.json")"
pending_calls() { grep -c -- '--pending' "$OUT/pa-calls.log" 2>/dev/null || true; }
: >"$OUT/pa-calls.log"
payload PostToolUse cost-b "$GITDIR" | "$FHOOK" >/dev/null
check_eq "a pending thread's first tool call runs --pending once" "1" "$(pending_calls)"
payload PostToolUse cost-b "$GITDIR" | "$FHOOK" >/dev/null
payload PostToolUse cost-b "$GITDIR" | "$FHOOK" >/dev/null
check_eq "later tool calls of a notified thread skip --pending" "1" "$(pending_calls)"
"$PA" --apply --session cost-b
"$PA" --confirm-stops --session cost-b
: >"$OUT/pa-calls.log"
payload UserPromptSubmit cost-b "$GITDIR" | "$FHOOK" >/dev/null
check_eq "a confirmed thread's prompt skips --pending" "0" "$(pending_calls)"
"$PA" --confirm-stops --session cost-a
check_eq "every target confirmed closes the order" "closed" "$(jq -r .status "$HOME/.claude/pause-all/current.json")"
: >"$OUT/pa-calls.log"
rm -f "$HOME/.claude/pause-all/receipts/$GEN_C/cost-a.json"
payload UserPromptSubmit cost-a "$GITDIR" | "$FHOOK" >/dev/null
check_eq "a closed order skips --pending even without a receipt" "0" "$(pending_calls)"

# --- an unwritable notice marker means silence, not a repeat ------------------
echo "== notice marker unwritable =="
reset_home
payload SessionStart mk-a "$GITDIR" | "$HOOK"
payload SessionStart mk-b "$GITDIR" | "$HOOK"
"$PA" --dispatch --live --json --session mk-a >/dev/null
# A file where the notified directory belongs makes mkdir fail.
: >"$HOME/.claude/pause-all/notified"
H1="$(payload PostToolUse mk-b "$GITDIR" | "$HOOK")"
H2="$(payload PostToolUse mk-b "$GITDIR" | "$HOOK")"
check_eq "a PostToolUse that cannot record its notice stays silent" "|" "$H1|$H2"

# --- two dispatches do not leave two open orders ----------------------------
echo "== concurrent orders =="
reset_home
reg sess-a owner/alpha Alpha
PA_DIR="$HOME/.claude/pause-all"
# Hold the order lock in another process, so both stages must wait on it: a
# stage that ignored the lock would publish while it is held.
(
  # This subshell inherits the parent's EXIT trap, which deletes HOME. Under
  # CI load the trap ran when the holder exited and removed pause-all while
  # the two stages were still writing the order (issue #2678, runs
  # 46745461886 and 46745610611: "both stages wrote an order once the lock
  # was free" got 1 or 0, and the orders directory was already gone). Drop
  # the inherited trap. state_lock_acquire installs its own release trap.
  trap - EXIT
  # shellcheck source=/dev/null
  source "$REPO_ROOT/.claude/scripts/state-lock.sh"
  state_lock_acquire "$PA_DIR/current.json" || exit 1
  : >"$OUT/lock-held"
  for _ in $(seq 1 300); do [[ -f "$OUT/lock-release" ]] && break; sleep 0.1; done
  state_lock_release
) &
HOLDER=$!
for _ in $(seq 1 100); do [[ -f "$OUT/lock-held" ]] && break; sleep 0.1; done
check "$([[ -f "$OUT/lock-held" ]] && echo true || echo false)" "the test holds the order lock"
"$PA" --stage --live --session sess-a >/dev/null &
S1=$!
"$PA" --stage --live --session sess-a >/dev/null &
S2=$!
sleep 2
PUBLISHED="$(find "$PA_DIR" -maxdepth 2 -name '*.json' \( -path '*/orders/*' -o -name current.json \) | wc -l | tr -d ' ')"
check_eq "no stage publishes while another process holds the lock" "0" "$PUBLISHED"
: >"$OUT/lock-release"
wait "$HOLDER" "$S1" "$S2"
check_eq "both stages wrote an order once the lock was free" "2" \
  "$(find "$PA_DIR/orders" -name '*.json' | wc -l | tr -d ' ')"
OPEN_ORDERS="$(jq -s '[.[] | select(.status == "open")] | length' "$PA_DIR/orders/"*.json)"
check_eq "exactly one order stays open" "1" "$OPEN_ORDERS"
check_eq "the open order is the current one" "$(jq -r .generation "$PA_DIR/current.json")" \
  "$(jq -rs '.[] | select(.status == "open") | .generation' "$PA_DIR/orders/"*.json)"

echo
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
