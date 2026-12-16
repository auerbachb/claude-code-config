#!/usr/bin/env bash
# Tests for the repo-wide /pause and its sub-thread guarantee (issue #2707).
# catalog: tests — A parent, child and idle grandchild pause together with an unrelated same-repo thread while another repo is untouched, the grandchild's two Monitors are named under their owner and block confirmation until stopped, lineage comes only from the recorded listing, per-repo orders do not supersede each other, text and non-live calls write nothing, and one repo-wide resume order names every parked thread once
#
# Run from any directory. Uses a throwaway HOME so real session state is never touched.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && git rev-parse --show-toplevel)"
PA="$REPO_ROOT/.claude/scripts/pause-all.sh"
GATE="$REPO_ROOT/.claude/scripts/execution-pause.sh"
STATE="$REPO_ROOT/.claude/scripts/session-state.sh"
TASKS="$REPO_ROOT/.claude/scripts/background-task-registry.sh"
HOOK="$REPO_ROOT/.claude/hooks/pause-all-relay.sh"
PAUSE_SKILL="$REPO_ROOT/.claude/skills/pause/SKILL.md"
GO_ON="$REPO_ROOT/.claude/skills/go-on/SKILL.md"
LEAVE_BY="$REPO_ROOT/.claude/skills/leave-by/SKILL.md"
REF="$REPO_ROOT/.claude/reference/pause-all.md"

TMP_HOME="$(mktemp -d)"
OUT="$(mktemp -d)"
cleanup() {
  local rc=$?
  rm -rf "$TMP_HOME" "$OUT"
  if [[ "$rc" -ne 0 && "${FAIL:-0}" -eq 0 ]]; then
    printf 'FAIL: pause-repo-scope.test.sh exited %s without a named check (near %s)\n' \
      "$rc" "${BASH_COMMAND:-unknown}" >&2
  fi
}
trap cleanup EXIT
export HOME="$TMP_HOME"
export PAUSE_ALL_LIVE=1
unset CLAUDE_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_REPO CLAUDE_PAUSE_ALL_DIR CLAUDE_CODE_HOST_SESSION_ID || true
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
yes_if() { if "$@" >/dev/null 2>&1; then echo true; else echo false; fi; }

PD="$HOME/.claude/pause-all"
reset_home() { rm -rf "$HOME/.claude"; mkdir -p "$HOME/.claude"; }
gate_of() { "$GATE" --repo "$1" --status --session "$2" 2>/dev/null || echo error; }
get() { "$STATE" --raw-path --get-json "$1" 2>/dev/null || echo null; }
# reg SESSION REPO THREAD HOST: a session as the relay hook registers it (tasks unknown).
reg() { "$PA" --register --session "$1" --repo "$2" --thread "$3" --host-session "$4" --tasks-unknown; }
hook() { # hook EVENT SESSION
  jq -cn --arg e "$1" --arg s "$2" '{hook_event_name:$e, session_id:$s, cwd:"/nonexistent"}' | bash "$HOOK"
}

# Parent -> child -> grandchild in acme/app, an unrelated thread in acme/app,
# and a fifth thread in another repo. The grandchild owns two Monitors.
build_chain() {
  reset_home
  reg parent acme/app "Supervisor" local_p
  reg child acme/app "Epic 45" local_c
  reg grand acme/app "AWS move" local_g
  reg other acme/app "Unrelated" local_o
  reg far zed/web "Elsewhere" local_f
  "$TASKS" --repo acme/app --register --session grand --task-id mon-75 --type monitor --name "merge gate PR 75" >/dev/null
  "$TASKS" --repo acme/app --register --session grand --task-id mon-78 --type monitor --name "merge gate PR 78" >/dev/null
  cat > "$OUT/lineage.json" <<'JSON'
[
  {"sessionId":"local_c","startedBy":"local_p","title":"Epic 45"},
  {"sessionId":"local_g","startedBy":"local_c","title":"AWS move"},
  {"sessionId":"local_old","startedBy":"local_p","title":"Archived helper","isArchived":true}
]
JSON
}
dispatch_repo() {
  "$PA" --dispatch --live --scope repo --session parent --host-session local_p \
    --lineage "$OUT/lineage.json" --window-minutes 5
}

echo "== chain: one plain pause reaches the repo, sub-threads first =="
build_chain
REPORT="$(dispatch_repo)"; RC=$?
check_eq "repo dispatch exits 0" 0 "$RC"
ORDER_FILE="$PD/current.d/4-acme-3-app.json"
check "$(yes_if test -f "$ORDER_FILE")" "the order is written per repo"
check "$(yes_if test ! -e "$PD/current.json")" "no machine-wide order is written"
GEN="$(jq -r '.generation' "$ORDER_FILE")"
check_eq "report names the order" "order: $GEN" "$(grep '^order: ' <<<"$REPORT")"
check_eq "targets are sub-threads deepest first, then the repo, then this thread" \
  "grand child other parent" "$(jq -r '[.targets[].session_id] | join(" ")' "$ORDER_FILE")"
check_eq "lineage is recorded" "recorded" "$(jq -r '.lineage' "$ORDER_FILE")"
check_eq "grandchild is a depth-2 sub-thread of the child" "child 2 child" \
  "$(jq -r '.targets[] | select(.session_id == "grand") | "\(.relation) \(.depth) \(.parent)"' "$ORDER_FILE")"
check_eq "child is a depth-1 sub-thread of the parent" "child 1 parent" \
  "$(jq -r '.targets[] | select(.session_id == "child") | "\(.relation) \(.depth) \(.parent)"' "$ORDER_FILE")"
check_eq "the unrelated thread is not called a sub-thread" "repo" \
  "$(jq -r '.targets[] | select(.session_id == "other") | .relation' "$ORDER_FILE")"
for s in parent child grand other; do
  check_eq "launch gate armed for $s" active "$(gate_of acme/app "$s")"
done
check_eq "another repo's thread is not gated" inactive "$(gate_of zed/web far)"
check_eq "another repo's refill is not paused" null "$(get '.repos["zed/web"].refill.paused')"
check_eq "another repo's thread has no pause record" null "$(get '.repos["zed/web"].pauses["far"]')"
check "$(yes_if test ! -e "$PD/receipts/$GEN/far.json")" "another repo's thread has no receipt"
check_eq "an archived sub-thread is not listed as skipped" 0 "$(jq -r '.skipped | length' "$ORDER_FILE")"

echo "== idle grandchild: named, with its watchers, never paused =="
J="$("$PA" --report --json --generation "$GEN")"
check_eq "verdict is incomplete while a thread is unconfirmed" incomplete "$(jq -r '.verdict' <<<"$J")"
check_eq "nothing is reported paused before it confirms" 0 "$(jq -r '.paused | length' <<<"$J")"
check_eq "the grandchild's two Monitors are listed under it as still running" "mon-75 mon-78" \
  "$(jq -r '.not_confirmed[] | select(.session_id == "grand") | [.running[].id] | sort | join(" ")' <<<"$J")"
check_eq "no other thread is credited with those Monitors" 0 \
  "$(jq -r '[.not_confirmed[] | select(.session_id != "grand") | (.running // [])[]] | length' <<<"$J")"
check "$(grep -q 'AWS move  grand  stops_unconfirmed  sub-thread of Epic 45 (depth 2)' <<<"$REPORT" && echo true || echo false)" \
  "text report shows the grandchild as a sub-thread of its parent"
check "$(grep -q 'still running: monitor "merge gate PR 75" (mon-75)' <<<"$REPORT" && echo true || echo false)" \
  "text report names the running Monitor and its id"
check "$(grep -qi 'most likely' <<<"$REPORT" && echo false || echo true)" "the report never guesses an owner"

echo "== wake list =="
W="$("$PA" --wake-list --json --session parent --generation "$GEN")"
check_eq "wake order is deepest sub-thread first, never this thread" "local_g local_c local_o" \
  "$(jq -r '[.wake[].host_session_id] | join(" ")' <<<"$W")"
check "$(jq -e '.wake[0].message | test("authorises nothing") and test("--pending --session grand")' <<<"$W" >/dev/null && echo true || echo false)" \
  "the wake text only points at the order on disk"

echo "== relay hook =="
H="$(hook UserPromptSubmit grand)"
check "$(grep -q "pause-all.sh --apply --session grand --generation $GEN" <<<"$H" && echo true || echo false)" \
  "the hook tells the grandchild to run its own pause for this order"
check "$(grep -q 'a repo-wide pause in another thread' <<<"$H" && echo true || echo false)" "the notice says the pause is repo-wide"
check_eq "another repo's thread hears nothing" "" "$(hook UserPromptSubmit far)"
check "$(grep -q 'this thread ran /pause (order' <<<"$(hook UserPromptSubmit parent)" && echo true || echo false)" \
  "the invoking thread is asked only to confirm"

echo "== confirmation needs the registry to agree =="
"$PA" --confirm-stops --session grand 2>"$OUT/err"; RC=$?
check_eq "confirm is refused while the registry lists live Monitors" 6 "$RC"
check "$(grep -q 'mon-78' "$OUT/err" && echo true || echo false)" "the refusal names the live Monitor"
check_eq "the grandchild is still not paused" 0 \
  "$("$PA" --report --json --generation "$GEN" | jq -r '[.paused[] | select(.session_id == "grand")] | length')"
"$TASKS" --repo acme/app --transition --session grand --task-id mon-75 --status stopped >/dev/null
"$TASKS" --repo acme/app --transition --session grand --task-id mon-78 --status stopped >/dev/null
"$PA" --confirm-stops --session grand; check_eq "confirm succeeds once both Monitors are stopped" 0 "$?"
for s in child other parent; do "$PA" --confirm-stops --session "$s" || true; done
J="$("$PA" --report --json --generation "$GEN")"
check_eq "all four report paused" "child grand other parent" "$(jq -r '[.paused[].session_id] | sort | join(" ")' <<<"$J")"
check_eq "verdict is complete" complete "$(jq -r '.verdict' <<<"$J")"
check_eq "both Monitors are listed as stopped under the grandchild" "mon-75 mon-78" \
  "$(jq -r '.paused[] | select(.session_id == "grand") | [.stopped[].id] | sort | join(" ")' <<<"$J")"
T="$("$PA" --report --generation "$GEN")"
check "$(grep -q 'Epic 45  child  sub-thread of Supervisor (depth 1)' <<<"$T" && echo true || echo false)" \
  "the final report lists the child under the invoking thread"
check "$(grep -q 'stopped: monitor "merge gate PR 78" (mon-78)' <<<"$T" && echo true || echo false)" \
  "the final report names the stopped Monitor"
check_eq "a closed order asks nothing more" "" "$(hook UserPromptSubmit grand)"

echo "== a second repo's pause does not supersede the first =="
build_chain
dispatch_repo >/dev/null
GEN_A="$(jq -r '.generation' "$PD/current.d/4-acme-3-app.json")"
"$PA" --dispatch --live --scope repo --session far --window-minutes 5 >/dev/null
GEN_B="$(jq -r '.generation' "$PD/current.d/3-zed-3-web.json")"
check_eq "the first repo's order is still open" open "$(jq -r '.status' "$PD/orders/$GEN_A.json")"
check_eq "the first repo's thread is still told about its own order" "$GEN_A" "$("$PA" --pending --session grand)"
check_eq "the second repo's thread reads its own order" "$GEN_B" "$("$PA" --pending --session far --generation "$GEN_B")"
check_eq "the second repo's order names only its own thread" far "$(jq -r '[.targets[].session_id] | join(" ")' "$PD/current.d/3-zed-3-web.json")"

echo "== machine scope still reaches every repo =="
build_chain
"$PA" --dispatch --live --session parent --host-session local_p --lineage "$OUT/lineage.json" >/dev/null
check_eq "--all gates another repo's thread" active "$(gate_of zed/web far)"
check "$(yes_if test -f "$PD/current.json")" "--all writes the machine-wide order"
check_eq "--all still marks recorded sub-threads" child \
  "$(jq -r '.targets[] | select(.session_id == "grand") | .relation' "$PD/current.json")"

echo "== this thread only =="
build_chain
"$PA" --plain --session parent --repo acme/app --window-minutes 5
check_eq "this thread's gate is armed" active "$(gate_of acme/app parent)"
for s in child grand other; do
  check_eq "--this-thread leaves $s inactive" inactive "$(gate_of acme/app "$s")"
done
check "$(yes_if test ! -d "$PD/current.d")" "--this-thread writes no order"

echo "== text and non-live calls change nothing =="
build_chain
unset PAUSE_ALL_LIVE
"$PA" --dispatch --live --scope repo --session parent >/dev/null 2>&1; check_eq "no PAUSE_ALL_LIVE: refused" 4 "$?"
export PAUSE_ALL_LIVE=1
"$PA" --dispatch --scope repo --session parent >/dev/null 2>&1; check_eq "no --live: refused" 4 "$?"
"$PA" --from-text --session parent --text "/pause" >/dev/null 2>&1; check_eq "text is never a pause" 4 "$?"
unset PAUSE_ALL_LIVE
"$PA" --stage-resume --live --session parent --repo acme/app >/dev/null 2>&1; check_eq "a resume order needs a live call too" 4 "$?"
export PAUSE_ALL_LIVE=1
check "$(yes_if test ! -d "$PD/current.d")" "no order was written"
check "$(yes_if test ! -d "$PD/resume.d")" "no resume order was written"
check_eq "no gate was armed" inactive "$(gate_of acme/app grand)"

echo "== lineage is never inferred =="
build_chain
"$PA" --dispatch --live --scope repo --session parent --window-minutes 5 > "$OUT/nolineage.txt"
F="$PD/current.d/4-acme-3-app.json"
check_eq "without a listing no thread is called a sub-thread" 0 "$(jq -r '[.targets[] | select(.relation == "child")] | length' "$F")"
check_eq "the order says lineage is unavailable" unavailable "$(jq -r '.lineage' "$F")"
check "$(grep -q 'lineage not recorded' "$OUT/nolineage.txt" && echo true || echo false)" "the report says sub-threads could not be marked"
check_eq "every same-repo thread is still paused" 4 "$(jq -r '.targets | length' "$F")"
# A title that matches is not lineage.
build_chain
printf '%s\n' '[{"sessionId":"local_zzz","startedBy":"local_p","title":"AWS move"}]' > "$OUT/lineage.json"
dispatch_repo >/dev/null
check_eq "a matching title does not make a sub-thread" repo \
  "$(jq -r '.targets[] | select(.session_id == "grand") | .relation' "$PD/current.d/4-acme-3-app.json")"
check_eq "the listed thread with no registry entry is named, not dropped" "local_zzz not_registered" \
  "$(jq -r '.skipped[] | "\(.host_session_id) \(.reason)"' "$PD/current.d/4-acme-3-app.json")"

echo "== host id from a unique working directory =="
reset_home
mkdir -p "$OUT/wt-a" "$OUT/wt-b"
"$PA" --register --session parent --repo acme/app --thread Supervisor --host-session local_p --tasks-unknown
"$PA" --register --session kid --repo acme/app --thread Kid --cwd "$OUT/wt-a" --tasks-unknown
"$PA" --register --session twin1 --repo acme/app --thread Twin1 --cwd "$OUT/wt-b" --tasks-unknown
"$PA" --register --session twin2 --repo acme/app --thread Twin2 --cwd "$OUT/wt-b" --tasks-unknown
jq -n --arg a "$OUT/wt-a" --arg b "$OUT/wt-b" \
  '[{sessionId:"local_k", startedBy:"local_p", cwd:$a}, {sessionId:"local_t", startedBy:"local_p", cwd:$b}]' > "$OUT/lineage.json"
dispatch_repo >/dev/null
F="$PD/current.d/4-acme-3-app.json"
check_eq "a unique working directory links the listing to the registry" "child local_k" \
  "$(jq -r '.targets[] | select(.session_id == "kid") | "\(.relation) \(.host_session_id)"' "$F")"
check_eq "a shared working directory links nothing" "repo repo" \
  "$(jq -r '[.targets[] | select(.session_id | startswith("twin")) | .relation] | join(" ")' "$F")"

echo "== a sub-thread in another repo is named, not paused =="
build_chain
printf '%s\n' '[{"sessionId":"local_f","startedBy":"local_p","title":"Elsewhere"}]' > "$OUT/lineage.json"
R="$(dispatch_repo)"
check_eq "it is not gated" inactive "$(gate_of zed/web far)"
check_eq "it is recorded as skipped for its repo" "zed/web other_repo" \
  "$(jq -r '.skipped[] | "\(.repo) \(.reason)"' "$PD/current.d/4-acme-3-app.json")"
check "$(grep -q 'sub-thread in another repo' <<<"$R" && echo true || echo false)" "the report names it under not paused"

echo "== an unknown repo writes no repo-wide order =="
reset_home
"$PA" --register --session lost --cwd "$OUT" --tasks-unknown
(cd "$OUT" && "$PA" --dispatch --live --scope repo --session lost >/dev/null 2>&1); check_eq "exit 3" 3 "$?"
check "$(yes_if test ! -d "$PD/current.d")" "nothing was written"

echo "== one resume order for the repo =="
build_chain
dispatch_repo >/dev/null
GEN="$(jq -r '.generation' "$PD/current.d/4-acme-3-app.json")"
"$PA" --dispatch --live --scope repo --session far --window-minutes 5 >/dev/null
check_eq "--list --repo names only that repo's parked threads" "child grand other parent" \
  "$("$PA" --list --json --repo acme/app | jq -r '[.[].session_id] | sort | join(" ")')"
RJ="$("$PA" --stage-resume --live --json --session parent --repo acme/app)"
RGEN="$(jq -r '.generation' <<<"$RJ")"
check_eq "the resume order names every other parked thread in the repo" "child grand other" \
  "$(jq -r '[.resume[].session_id] | sort | join(" ")' <<<"$RJ")"
check_eq "each row carries the id to wake" local_g "$(jq -r '.resume[] | select(.session_id == "grand") | .host_session_id' <<<"$RJ")"
check_eq "the grandchild is told to resume" "$RGEN" "$("$PA" --resume-pending --session grand)"
H="$(hook UserPromptSubmit grand)"
check "$(grep -q "RESUME: .*resume order $RGEN names this session (grand)" <<<"$H" && echo true || echo false)" \
  "the hook relays the resume, not the pause"
check "$(grep -q 'PAUSE-ALL' <<<"$H" && echo false || echo true)" "a thread told to resume is not told to pause"
check_eq "another repo's thread is not told to resume" "" "$("$PA" --resume-pending --session far)"
check_eq "the invoking thread is not in its own resume order" "" "$("$PA" --resume-pending --session parent)"
check_eq "staging the resume cleared no gate" active "$(gate_of acme/app grand)"
# The grandchild's own /go-on closes its record; --resume is that write.
"$PA" --resume --session grand
check_eq "its gate is clear after its own resume" inactive "$(gate_of acme/app grand)"
check_eq "a resumed thread is not told again" "" "$("$PA" --resume-pending --session grand)"
check_eq "the hook is silent for a resumed thread" "" "$(hook UserPromptSubmit grand)"
check_eq "a sibling is still parked" active "$(gate_of acme/app child)"
check_eq "a sibling is still told" "$RGEN" "$("$PA" --resume-pending --session child)"
check_eq "the sibling's pause is not yet confirmed" false \
  "$(jq -r '.confirmed' "$PD/receipts/$GEN/child.json")"
check_eq "--pending is silent while a resume order is in force" "" "$("$PA" --pending --session child --generation "$GEN")"
"$PA" --stage-resume --live --json --session parent --repo acme/app > "$OUT/second.json"
check_eq "a second resume order names only what is still parked" "child other" \
  "$(jq -r '[.resume[].session_id] | sort | join(" ")' "$OUT/second.json")"
echo "== resume and pause never talk over each other =="
# The child was told to resume on a tool call and has not acted; it was never
# told about the pause. Its next tool call must not tell it to pause.
H1="$(hook PostToolUse child)"
check "$(grep -q 'RESUME:' <<<"$H1" && echo true || echo false)" "a tool call relays the resume once"
check_eq "the next tool call is silent, not a pause notice" "" "$(hook PostToolUse child)"
# The operator pauses the repo again: the old resume order no longer applies,
# and the new pause must reach the child on a tool call.
dispatch_repo >/dev/null
H2="$(hook PostToolUse child)"
check "$(grep -q 'PAUSE-ALL' <<<"$H2" && echo true || echo false)" "a new pause is relayed although an old resume order was already announced"
check_eq "the old resume order is no longer pending" "" "$("$PA" --resume-pending --session child)"
NGEN="$(jq -r '.generation' "$PD/current.d/4-acme-3-app.json")"
check_eq "--pending names the new order once the resume no longer applies" "$NGEN" \
  "$("$PA" --pending --session child --generation "$NGEN")"
# A thread whose apply failed can still run its own: it stays on the wake list.
cp "$PD/receipts/$NGEN/other.json" "$OUT/other.receipt"
jq -c '.applied = false | .confirmed = false | .reason = "apply_failed"' "$OUT/other.receipt" > "$PD/receipts/$NGEN/other.json"
check "$("$PA" --wake-list --json --session parent --generation "$NGEN" | jq -r 'any(.wake[]; .session_id == "other")')" \
  "a failed apply stays on the wake list"
cp "$OUT/other.receipt" "$PD/receipts/$NGEN/other.json"
"$PA" --stage-resume --live --json --session parent --repo acme/app > "$OUT/third.json"

jq '.targets += [{"session_id":"far","repo":"zed/web","thread":"x","pause_generation":"x","host_session_id":""}]' \
  "$PD/resume.d/4-acme-3-app.json" > "$OUT/forged.json" && cp "$OUT/forged.json" "$PD/resume.d/4-acme-3-app.json"
check_eq "a hand-edited resume order is refused" "" "$("$PA" --resume-pending --session child)"

echo "== the contract in the skills =="
check "$(grep -q -- '--this-thread does not invoke pause-all.sh' "$PAUSE_SKILL" && echo true || echo false)" "pause: one thread is the opt-in form"
check "$(grep -Fq -- '--dispatch --live --scope "$PAUSE_SCOPE"' "$PAUSE_SKILL" && echo true || echo false)" "pause: dispatch carries the scope"
check "$(grep -q 'never live' "$PAUSE_SKILL" && echo true || echo false)" "pause: relayed text is never live"
check "$(grep -q 'This repo (Recommended)' "$PAUSE_SKILL" && echo true || echo false)" "pause: the menu recommends the repo scope"
check "$(grep -q 'Never write "most likely"' "$PAUSE_SKILL" && echo true || echo false)" "pause: the report never guesses"
check "$(grep -q 'cr-merge-gate.md' "$PAUSE_SKILL" && grep -q 'authored by `@me`' "$PAUSE_SKILL" && echo true || echo false)" "pause: merge gate and authorship bind unchanged"
check "$(grep -Fq -- '/pause --window ${REMAINING_MIN}m --this-thread' "$LEAVE_BY" && echo true || echo false)" "leave-by: the check-in pauses its own thread only"
check "$(grep -q -- '--stage-resume --live' "$GO_ON" && echo true || echo false)" "go-on: --repo writes the resume order"
check "$(grep -q 'never restores another thread' "$GO_ON" && echo true || echo false)" "go-on: one thread never restores another's work"
check "$(grep -q 'Checked again for Issue #2707' "$REF" && echo true || echo false)" "the premise check is recorded"
check "$(grep -q 'gh pr merge' "$PA" && echo false || echo true)" "the script never merges"
PR_SKILL="$REPO_ROOT/.claude/skills/pause-resume/SKILL.md"
check "$(grep -q 'RECORDS_SKIPPED_LIVE=true' "$PR_SKILL" && echo true || echo false)" \
  "/pause-resume leaves a live sibling's pause record to that thread"
check "$(grep -q 'the task registry could not be read' "$PA" && echo true || echo false)" \
  "--confirm-stops refuses while an installed registry cannot be read"

echo "== invoker with no session id (issue #2857, live run 2026-12-15) =="
build_chain
"$PA" --dispatch --live --scope repo --session default --host-session local_p \
  --lineage "$OUT/lineage.json" --window-minutes 5 >/dev/null 2>"$OUT/adopt.err"
check_eq "a 'default' invoker with a registered host id dispatches" 0 "$?"
check_eq "the invoker is its registered id, listed once" "grand child other parent" \
  "$(jq -r '[.targets[].session_id] | join(" ")' "$PD/current.d/4-acme-3-app.json")"
check_eq "the child's parent is the invoker's registered id, not default" "parent" \
  "$(jq -r '.targets[] | select(.session_id == "child") | .parent' "$PD/current.d/4-acme-3-app.json")"
check_eq "the order names the registered invoker" "parent" \
  "$(jq -r '.invoker_session' "$PD/current.d/4-acme-3-app.json")"
check "$(grep -q 'invoking session is parent' "$OUT/adopt.err" && echo true || echo false)" \
  "the adoption is stated, not silent"
check_eq "no gate is armed for the placeholder id" inactive "$(gate_of acme/app default)"
"$PA" --apply --session parent --generation "$(jq -r .generation "$PD/current.d/4-acme-3-app.json")" >/dev/null 2>&1 || true
"$PA" --confirm-stops --session default --host-session local_p >/dev/null 2>&1
check_eq "confirm-stops with the placeholder id confirms the registered invoker" 0 "$?"
check_eq "the wake list for the placeholder id never wakes the invoker" "local_g local_c local_o" \
  "$("$PA" --wake-list --json --session default --host-session local_p 2>/dev/null | jq -r '[.wake[].host_session_id] | join(" ")')"

echo
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
