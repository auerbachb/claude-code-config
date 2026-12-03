#!/usr/bin/env bash
# unattended-question-guard.sh — PreToolUse hook on AskUserQuestion and
# start_session (issue #2283).
#
# While the operator has declared himself away (`unattended.sh on`), a menu
# blocks the turn until he returns. This hook records every question in the
# call to the repo's unattended questions file (unattended.sh record, source
# "hook", recommended = the first option, the ask-menu.md convention) and
# denies the call with a reason telling the agent to print the receipt, take
# the recommended option where it is reversible, park only the step that is
# not, and keep working. No menu opens. A start_session call is denied with
# a reason that says to use a sub-agent.
#
# Not unattended (the common case): prints nothing, the menu renders as usual
# (and human-queue-capture.sh decides as before).
#
# Window expiry (issue #2294): a declared at-computer window that ran out is away handling too, and
# nothing runs between turns, so this hook is one of the places expiry is noticed. Before deciding it
# runs `presence.sh expire`; the ONE caller (of all threads and hooks) that wins the claim gets the
# notice and the phone-push instruction appended to its deny reason, everyone else gets nothing extra.
#
# The deny never depends on the record succeeding: if recording fails while
# unattended, the call is still denied and the reason says to put the question
# in the final report instead.
#
# Unknown (issue #2706): when `unattended.sh is-active` exits anything but 0 or 1
# (21: the away state could not be evaluated: corrupt or unreadable state file,
# missing decision library, no jq), the call is DENIED with a reason saying the
# away state could not be checked; nothing is recorded and the operator is not
# claimed to be away. The deny is a static JSON line when jq cannot render it.
# Away with no jq in the hook is still denied (static JSON, nothing recorded).
# Only a missing unattended.sh (an incomplete install) still fails open.
# Always exits 0.
#
# Bash 3.2 compatible (macOS /bin/bash).
set -u

HERE=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd) || exit 0
UNATTENDED_SH="${UNATTENDED_SH:-${HERE%/hooks}/scripts/unattended.sh}"
[ -x "$UNATTENDED_SH" ] || exit 0

JQ=$(command -v jq 2>/dev/null) || JQ=""
if [ -z "$JQ" ]; then
  for c in /opt/homebrew/bin/jq /usr/local/bin/jq /usr/bin/jq; do
    if [ -x "$c" ]; then JQ="$c"; break; fi
  done
fi

payload=$(cat 2>/dev/null) || exit 0
[ -n "$payload" ] || exit 0

# Expiry first, cheaply: `probe` is one read and prints `lapsed` only while an unclaimed window end
# is waiting. Fails open (no notice) when presence.sh is missing or errors.
PRESENCE_SH="${PRESENCE_SH:-${HERE%/hooks}/scripts/presence.sh}"
notice=""
if [ -x "$PRESENCE_SH" ] && [ "$("$PRESENCE_SH" probe 2>/dev/null)" = lapsed ]; then
  notice=$("$PRESENCE_SH" expire 2>/dev/null) || notice=""
fi

# One read decides: 0 away, 1 attended, anything else unknown (issue #2706). Without jq is-active
# itself answers 21, so the unknown branch needs none.
active_rc=0
"$UNATTENDED_SH" is-active >/dev/null 2>&1 || active_rc=$?
case "$active_rc" in
  0|1) ;;
  *)
    unknown_reason='AWAY STATE UNKNOWN (issue 2706): unattended.sh is-active could not evaluate whether the operator is away (the state file ~/.claude/session-state.json is unreadable or corrupt, the presence decision library is missing, or jq is unavailable), so no menu opens and no session starts. Nothing was recorded, and the operator is not known to be away or present. Put the question in your final report, take the recommended option only if the step is reversible and no rule requires confirmation, else park only that step, and keep working. Run unattended.sh is-active to see the reason on stderr.'
    out=""
    if [ -n "$JQ" ]; then
      out=$({ printf '%s' "$unknown_reason"; [ -z "$notice" ] || printf '\n%s' "$notice"; } |
        "$JQ" -Rsc '{hookSpecificOutput: {hookEventName: "PreToolUse",
          permissionDecision: "deny", permissionDecisionReason: .}}' 2>/dev/null) || out=""
    fi
    # Without jq (or if it failed): the fixed text holds no quotes or backslashes, so it is valid JSON as is.
    [ -n "$out" ] || out=$(printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}' "$unknown_reason")
    printf '%s\n' "$out"
    exit 0 ;;
esac
if [ -z "$JQ" ]; then
  # Away (0) but no jq here: nothing can be recorded, yet the menu must still be denied (failing
  # open would open a blocking menu while he is away). Attended (1): nothing to do. Fixed text, no
  # quotes or backslashes, so the line is valid JSON as is.
  if [ "$active_rc" -eq 0 ]; then
    away_nojq_reason='UNATTENDED (human-queue.md, Unattended): the operator is away, so no menu opens and no session starts. jq was not found, so nothing was recorded. Put the question in your final report, take the recommended option only if the step is reversible and no rule requires confirmation, else park only that step, and keep working.'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$away_nojq_reason"
  fi
  exit 0
fi

if [ "$active_rc" -eq 1 ]; then
  # A return can clear the window between the claim above and this read. The claimed notice, with
  # the questions it listed, must still reach the thread: never drop it here.
  if [ -n "$notice" ]; then
    printf '%s' "$notice" | "$JQ" -Rsc '{hookSpecificOutput: {hookEventName: "PreToolUse",
      additionalContext: .}}' 2>/dev/null
  fi
  exit 0
fi

deny() { # REASON
  # On stdin, not --arg: an expiry notice can carry a long saved-question list.
  { printf '%s' "$1"; [ -z "$notice" ] || printf '\n%s' "$notice"; } |
    "$JQ" -Rsc '{hookSpecificOutput: {hookEventName: "PreToolUse",
      permissionDecision: "deny", permissionDecisionReason: .}}' 2>/dev/null
  exit 0
}

# start_session can be refused or sit on an approval prompt under Remote
# Control; that refusal is what stalled the manager thread. Sub-agents do not.
tool=$(printf '%s' "$payload" | "$JQ" -r '(.tool_name // "") | tostring' 2>/dev/null) || tool=""
case "$tool" in
  *start_session)
    deny "UNATTENDED (human-queue.md, Unattended): the operator is away, and starting a session can wait on him. Do the work in a sub-agent (Agent tool) instead, with the whole queue in its first brief, and keep working. Do not retry this call." ;;
esac

cwd=$(printf '%s' "$payload" | "$JQ" -r '(.cwd // "") | tostring' 2>/dev/null) || cwd=""
sid=$(printf '%s' "$payload" | "$JQ" -r '(.session_id // "") | tostring' 2>/dev/null) || sid=""
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

# One line per question: question<US>recommended<US>options joined by |. US
# (0x1f) is not IFS whitespace, so an empty field does not collapse.
lines=$(printf '%s' "$payload" | "$JQ" -r '
  [.tool_input.questions? // [] | .[]? | select(type == "object")]
  | .[] | [ (.question // "" | tostring | gsub("[\n\u001f]"; " ")),
            ((.options // [])[0].label // "" | tostring | gsub("[\n\u001f]"; " ")),
            ([(.options // [])[] | .label? // empty | tostring | gsub("[\n\u001f|]"; " ")] | join("|")) ]
  | join("\u001f")' 2>/dev/null) || lines=""

ids=""
recs=""
failed=0
if [ -n "$lines" ]; then
  US=$(printf '\037')
  while IFS="$US" read -r q rec opts; do
    [ -n "$q" ] || continue
    id=$("$UNATTENDED_SH" record --cwd "$cwd" --source hook --session "$sid" \
      --question "$q" --recommended "$rec" --options "$opts" 2>/dev/null) || id=""
    if [ -n "$id" ]; then
      ids="${ids:+$ids, }$id"
      [ -n "$rec" ] && recs="${recs:+$recs; }$id: $rec"
    else
      failed=1
    fi
  done <<EOF
$lines
EOF
else
  failed=1
fi

if [ -n "$ids" ] && [ "$failed" -eq 0 ]; then
  case "$ids" in *,*) noun="questions" ;; *) noun="question" ;; esac
  reason="UNATTENDED (human-queue.md, Unattended): the operator is away, so no menu opens. Recorded for his return: $ids. Print exactly: $noun $ids recorded for the operator's return. Right now, add what a person who has forgotten this thread needs to answer, one plain sentence each, no ticket numbers or code names outside --links: '$UNATTENDED_SH' update <id> --now '<what happens today>' --change '<what would change>' --why '<why>' --risk '<the real risk>' --links '<PR/issue numbers>' (.claude/reference/unattended-mode.md, Writing a question). Then take the recommended option${recs:+ ($recs)} only if the step is reversible and no rule requires confirmation, else park only that step and go on with independent work; record what you did with '$UNATTENDED_SH' update <id> --did '...'; and keep working. Do not ask again."
else
  saved=""
  [ -n "$ids" ] && saved=" Already saved: $ids; do not record those again, add their fields with '$UNATTENDED_SH' update <id> --now '<what happens today>' --change '<what would change>' --why '<why>' --risk '<the real risk>' --links '<PR/issue numbers>'."
  reason="UNATTENDED (human-queue.md, Unattended): the operator is away, so no menu opens.${saved} The questions not listed could not be recorded: record each with '$UNATTENDED_SH' record --question '<the question in plain words, PR/issue numbers moved to --links>' --now '<what happens today>' --change '<what would change>' --why '<why>' --risk '<the real risk>' --links '<PR/issue numbers>' --recommended '...' --did '...', or put it in your final report. Take the recommended option only if the step is reversible and no rule requires confirmation, else park only that step, and keep working. Do not ask again."
fi

deny "$reason"
