#!/usr/bin/env bash
# Standing orders (issue #2427): the shared record, the question-tool refusal,
# and the one reassessment click list.
#
# Every run uses a throwaway HOME. The live ~/.claude is never touched.
set -uo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SO="$ROOT/.claude/scripts/standing-orders.sh"
GUARD="$ROOT/.claude/hooks/standing-order-guard.sh"
DUE="$ROOT/.claude/hooks/standing-order-due.sh"
RULE="$ROOT/.claude/rules/human-queue.md"
SETTINGS="$ROOT/global-settings.json"

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: standing-orders.test.sh — jq is not installed"
  exit 0
fi

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok   — %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL — %s\n' "$*" >&2; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/standing-orders-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME/.claude"
export CLAUDE_STANDING_ORDERS_FILE="$HOME/.claude/standing-orders.json"
unset CLAUDE_SESSION_REPO

REPO="$TMP/widget"
mkdir -p "$REPO"
git -C "$REPO" init -q
git -C "$REPO" remote add origin https://github.com/example/widget.git

has() { # label haystack needle
  local label="$1" hay="$2" needle="$3"
  case "$hay" in
    *"$needle"*) ok "$label" ;;
    *) bad "$label" ;;
  esac
}

bash -n "$SO" && ok "standing-orders.sh parses" || bad "standing-orders.sh parses"
bash -n "$GUARD" && ok "guard parses" || bad "guard parses"
bash -n "$DUE" && ok "due hook parses" || bad "due hook parses"

"$SO" list --cwd "$REPO" >/dev/null
rc=$?
[ "$rc" -eq 0 ] && ok "an empty list exits 0" || bad "empty list exit $rc"
"$SO" due --cwd "$REPO" >/dev/null
rc=$?
[ "$rc" -eq 0 ] && ok "an empty due list exits 0" || bad "empty due exit $rc"

id="$("$SO" add --cwd "$REPO" --decision "Use one shared cache" --match "should we add a shared cache")"
[ "$id" = "SO-1" ] && ok "first order is SO-1" || bad "first order id was $id"

span="$(jq -r --argjson now "$(date -u +%s)" \
  '(.repos["example/widget"].orders[0].reassess_at | fromdateiso8601) - $now' \
  "$CLAUDE_STANDING_ORDERS_FILE")"
if [ "$span" -gt $((29 * 86400)) ] && [ "$span" -le $((30 * 86400 + 5)) ]; then
  ok "reassessment is 30 days out"
else
  bad "reassessment span was $span"
fi

hit="$("$SO" match --cwd "$REPO" --question "Should we add a shared cache this week?")"
rc=$?
[ "$rc" -eq 0 ] && ok "a repeated question matches" || bad "match exit $rc"
has "match names the order" "$hit" "SO-1"
has "match names the decision" "$hit" "Use one shared cache"

miss="$("$SO" match --cwd "$REPO" --question "Which font should the title use?")"
rc=$?
[ "$rc" -eq 1 ] && [ -z "$miss" ] && ok "an unrelated question does not match" || bad "unrelated match rc=$rc"

short_err="$("$SO" add --cwd "$REPO" --decision "No" --match "no" 2>&1 >/dev/null)"
rc=$?
[ "$rc" -eq 0 ] && ok "a short phrase is still stored" || bad "short add exit $rc"
has "short phrase warns" "$short_err" "under 12 characters"
short_miss="$("$SO" match --cwd "$REPO" --question "No, do not do that")"
rc=$?
[ "$rc" -eq 1 ] && [ -z "$short_miss" ] && ok "a short phrase does not match" || bad "short phrase matched"

other="$("$SO" match --repo example/other --question "Should we add a shared cache?")"
rc=$?
[ "$rc" -eq 1 ] && [ -z "$other" ] && ok "another project does not see the order" || bad "cross-repo match rc=$rc"

ask() { # question -> hook stdout
  jq -n --arg cwd "$REPO" --arg q "$1" \
    '{hook_event_name:"PreToolUse", tool_name:"AskUserQuestion", cwd:$cwd,
      tool_input:{questions:[{question:$q, options:[{label:"Yes (Recommended)"},{label:"No"}]}]}}' \
    | "$GUARD"
}

denied="$(ask "Should we add a shared cache?")"
has "guard denies" "$denied" '"permissionDecision":"deny"'
has "guard names the order" "$denied" "SO-1 answers"
has "guard states approval" "$denied" "ask-first steps do not fire"

allowed="$(ask "Which font should the title use?")"
[ -z "$allowed" ] && ok "guard allows an unanswered question" || bad "guard blocked a new question"

denied="$(ask "These standing orders are due. Should we add a shared cache?")"
has "a prefixed question still checks active orders" "$denied" "SO-1 answers"

reassess_q="$(jq -n --arg cwd "$REPO" \
  '{hook_event_name:"PreToolUse", tool_name:"AskUserQuestion", cwd:$cwd,
    tool_input:{questions:[{question:"These standing orders are due. Tick each one that should stay.",
      options:[{label:"Keep SO-1: Use one shared cache"}]}]}}' | "$GUARD")"
[ -z "$reassess_q" ] && ok "the reassessment question is not refused" || bad "reassessment question was refused"

# Force the real orders due. The short phrase stays in the future so it is not on the list.
past=$(( $(date -u +%s) - 86400 ))
jq --argjson past "$past" \
  '.repos["example/widget"].orders |= map(if .id == "SO-1" then .reassess_at = ($past | todateiso8601) else . end)' \
  "$CLAUDE_STANDING_ORDERS_FILE" > "$TMP/orders.new"
mv "$TMP/orders.new" "$CLAUDE_STANDING_ORDERS_FILE"
id2="$("$SO" add --cwd "$REPO" --decision "Keep the public API stable" --match "may I change the public API" --days 1)"
[ "$id2" = "SO-3" ] && ok "ids are not reused" || bad "third id was $id2"
jq --argjson past "$past" \
  '.repos["example/widget"].orders |= map(if .id == "SO-3" then .reassess_at = ($past | todateiso8601) else . end)' \
  "$CLAUDE_STANDING_ORDERS_FILE" > "$TMP/orders.new"
mv "$TMP/orders.new" "$CLAUDE_STANDING_ORDERS_FILE"

click="$("$SO" due --click --cwd "$REPO")"
has "click list is one question" "$click" "exactly one AskUserQuestion"
has "click list includes SO-1" "$click" "SO-1"
has "click list includes SO-3" "$click" "SO-3"
has "click list states the question stem" "$click" "These standing orders are due. Tick each one that should stay."

start="$(jq -n --arg cwd "$REPO" '{hook_event_name:"SessionStart", cwd:$cwd, source:"startup"}' | "$DUE")"
ctx="$(printf '%s' "$start" | jq -r '.hookSpecificOutput.additionalContext // empty')"
has "session start carries the click list" "$ctx" "SO-1"
has "session start carries the other due order" "$ctx" "SO-3"
has "session start names the event" "$start" '"hookEventName":"SessionStart"'

quiet="$(jq -n --arg cwd "$REPO" '{hook_event_name:"UserPromptSubmit", cwd:$cwd}' | "$DUE")"
[ -z "$quiet" ] && ok "a non-start event does not nag" || bad "due hook spoke on UserPromptSubmit"

"$SO" keep --cwd "$REPO" SO-1 >/dev/null
"$SO" retire --cwd "$REPO" SO-3 >/dev/null
after="$("$SO" due --click --cwd "$REPO")"
[ -z "$after" ] && ok "kept and retired orders are not due" || bad "due list remained: $after"
gone="$("$SO" match --cwd "$REPO" --question "May I change the public API?")"
rc=$?
[ "$rc" -eq 1 ] && [ -z "$gone" ] && ok "a retired order no longer matches" || bad "retired order still matched"

still="$("$SO" match --cwd "$REPO" --question "Should we add a shared cache?")"
rc=$?
[ "$rc" -eq 0 ] && has "a kept order still answers" "$still" "SO-1" || bad "kept order stopped answering rc=$rc"

# Isolate independent validation and stale-write cases from the fixture above.
"$SO" add --repo example/menu --decision "Review all standing orders" --match "these standing orders are due" >/dev/null
"$SO" match --repo example/menu --question "These standing orders are due. Tick each one that should stay." >/dev/null
[ "$?" -eq 1 ] && ok "canonical menu bypasses a matching order in both hooks" || bad "canonical menu matched an order"
duration_repo=example/duration
"$SO" add --repo "$duration_repo" --decision "Review delivery schedule" --days 0008 >/dev/null
if jq -e --arg repo "$duration_repo" '.repos[$repo].orders[0] |
    ((.reassess_at | fromdateiso8601) - (.decided_at | fromdateiso8601)) == 8 * 86400' "$CLAUDE_STANDING_ORDERS_FILE" >/dev/null; then
  ok "zero-padded days record the requested duration"
else
  bad "could not add an eight-day order"
fi
"$SO" keep --repo "$duration_repo" SO-1 --days 09 >/dev/null && ok "keep accepts zero-padded days" || bad "keep rejected nine days"
for invalid in 0000 3651 9999999999999999999999; do
  "$SO" keep --repo "$duration_repo" SO-1 --days "$invalid" >/dev/null 2>&1
  [ "$?" -eq 2 ] && ok "rejects out-of-range duration $invalid" || bad "accepted duration $invalid"
done

# A nested writer inherited an old token, but a successor already owns the lock.
lock="$CLAUDE_STANDING_ORDERS_FILE.lock"
mkdir "$lock" || exit 1
printf 'token=successor\n' > "$lock/owner"
cp "$CLAUDE_STANDING_ORDERS_FILE" "$TMP/before-stale"
CLAUDE_STATE_LOCK_HELD="$lock" CLAUDE_STATE_LOCK_TOKEN=former \
  "$SO" retire --repo "$duration_repo" SO-1 >/dev/null 2>"$TMP/lost-lock"
rc=$?
if [ "$rc" -eq 4 ] && cmp -s "$TMP/before-stale" "$CLAUDE_STANDING_ORDERS_FILE" && [ -f "$lock/owner" ]; then
  ok "losing the lock preserves the successor's contents and lock"
else
  bad "stale writer committed or disturbed its successor rc=$rc"
fi
rm -f "$lock/owner"
rmdir "$lock"

python3 - "$SETTINGS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
guard = [
    h for g in data["hooks"]["PreToolUse"]
    if g.get("matcher") == "AskUserQuestion"
    for h in g["hooks"]
    if h["command"].endswith("/standing-order-guard.sh")
]
due = [
    h for g in data["hooks"]["SessionStart"]
    for h in g["hooks"]
    if h["command"].endswith("/standing-order-due.sh")
]
capture = [
    h for groups in data["hooks"].values() for g in groups for h in g["hooks"]
    if h["command"].endswith("/human-queue-capture.sh")
]
assert len(guard) == 1 and guard[0]["timeout"] == 10, guard
assert len(due) == 1 and due[0]["timeout"] == 10, due
assert len(capture) == 1, capture
print("ok   — hooks are registered once")
PY
[ $? -eq 0 ] && ok "registration check ran" || bad "registration check failed"

if grep -F 'ask-first steps do not fire for work he asked for' "$RULE" >/dev/null; then
  ok "the rule states an instruction is approval"
else
  bad "human-queue.md is missing the approval sentence"
fi

printf 'standing-orders.test.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
