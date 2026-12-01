#!/usr/bin/env bash
# Issue #2498 — registry entries stay running after the writer dies, and
# compaction will not archive a running entry. These tests cover the paths
# that used to leak: expired Monitor, finished Bash/Workflow, crash,
# usage-limit StopFailure, and a killed session. Age alone never retires.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
ARM="$ROOT/.claude/hooks/bgwork-ceiling-arm.sh"
REAP_HOOK="$ROOT/.claude/hooks/background-task-reap.sh"
REGISTRY="$ROOT/.claude/scripts/background-task-registry.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
export CLAUDE_SESSION_STATE_FILE="$HOME/.claude/session-state.json"
export CLAUDE_BGWORK_MARKER_DIR="$TMP/markers"
# Most cases reap entries registered a moment earlier; the race test below
# sets the grace back to its default to prove fresh entries stay open.
export CLAUDE_BACKGROUND_TASK_REAP_GRACE_S=0
mkdir -p "$HOME/.claude" "$CLAUDE_BGWORK_MARKER_DIR"

REPO=auerbachb/claude-code-config
CWD="$ROOT"
SID=reap-session
OTHER=other-session

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   — $*"; }

status_of() {
  "$REGISTRY" --repo "$REPO" --list --session "$1" \
    | jq -r --arg id "$2" '.[] | select(.task_id == $id) | .status'
}
status_in() {
  "$REGISTRY" --repo "$1" --list --session "$2" \
    | jq -r --arg id "$3" '.[] | select(.task_id == $id) | .status'
}

age_entry() {
  local session="$1" id="$2"
  jq --arg session "$session" --arg id "$id" \
    '(.repos["auerbachb/claude-code-config"].background_tasks[]
      | select(.session_id == $session and .task_id == $id)
      | .updated_at) = "2000-01-01T00:00:00Z"' \
    "$CLAUDE_SESSION_STATE_FILE" > "$TMP/aged.json"
  mv "$TMP/aged.json" "$CLAUDE_SESSION_STATE_FILE"
}

reg() {
  "$REGISTRY" --repo "$REPO" --register "$@" >/dev/null
}

hook() {
  printf '%s' "$1" | "$REAP_HOOK"
}

stop_payload() {
  local ids_json="$1"
  jq -nc --arg sid "$SID" --arg cwd "$CWD" --argjson ids "$ids_json" \
    '{hook_event_name:"Stop", session_id:$sid, cwd:$cwd,
      background_tasks: ($ids | map({id:., type:"monitor", status:"running"}))}'
}

reg --session "$SID" --task-id mon-old --type monitor --name expired-monitor
reg --session "$SID" --task-id mon-live --type monitor --name still-watching
reg --session "$SID" --task-id bash-done --type bash --name finished-shell
reg --session "$SID" --task-id wf-done --type workflow --name finished-flow
reg --session "$SID" --task-id agent-live --type agent --name phase-a
reg --session "$OTHER" --task-id mon-other --type monitor --name other-session
age_entry "$SID" mon-live
age_entry "$OTHER" mon-other

hook "$(stop_payload '["mon-live","agent-live"]')"
[[ "$(status_of "$SID" mon-old)" == abandoned ]] || fail "expired monitor stayed running"
[[ "$(status_of "$SID" bash-done)" == abandoned ]] || fail "finished bash stayed running"
[[ "$(status_of "$SID" wf-done)" == abandoned ]] || fail "finished workflow stayed running"
[[ "$(status_of "$SID" mon-live)" == running ]] || fail "listed monitor was retired"
[[ "$(status_of "$SID" agent-live)" == running ]] || fail "listed agent was retired"
[[ "$(status_of "$OTHER" mon-other)" == running ]] || fail "another session was retired from this Stop list"
[[ "$("$REGISTRY" --repo "$REPO" --list --session "$SID" | jq -r '.[] | select(.task_id=="mon-live") | .updated_at')" == 2000-01-01T00:00:00Z ]] \
  || fail "a listed ancient entry was rewritten"
ok "Stop in-flight list retires absent Monitor, Bash, and Workflow; age does not"

# Missing, null, and id-less lists are not an empty runtime.
before="$(cat "$CLAUDE_SESSION_STATE_FILE")"
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" '{hook_event_name:"Stop", session_id:$sid, cwd:$cwd}')"
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" '{hook_event_name:"Stop", session_id:$sid, cwd:$cwd, background_tasks:null}')"
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" '{hook_event_name:"Stop", session_id:$sid, cwd:$cwd, background_tasks:[{status:"running"}]}')"
[[ "$(cat "$CLAUDE_SESSION_STATE_FILE")" == "$before" ]] || fail "an unreadable Stop list changed the registry"
set +e
"$REGISTRY" --repo "$REPO" --reap --all-repos --session "$SID" --live-ids-file "$TMP/not-a-list.json" >/dev/null 2>&1
bad_rc=$?
set -e
printf '{}\n' > "$TMP/not-a-list.json"
set +e
"$REGISTRY" --repo "$REPO" --reap --all-repos --session "$SID" --live-ids-file "$TMP/not-a-list.json" >/dev/null 2>&1
obj_rc=$?
set -e
printf '[{"status":"running"}]\n' > "$TMP/idless.json"
set +e
"$REGISTRY" --repo "$REPO" --reap --all-repos --session "$SID" --live-ids-file "$TMP/idless.json" >/dev/null 2>&1
idless_rc=$?
set -e
[[ "$bad_rc" == 3 && "$obj_rc" == 4 && "$idless_rc" == 4 ]] || \
  fail "refused live lists returned $bad_rc/$obj_rc/$idless_rc"
[[ "$(cat "$CLAUDE_SESSION_STATE_FILE")" == "$before" ]] || fail "a refused reap wrote the registry"
ok "a missing or unreadable runtime list retires nothing"

# Usage-limit death fires StopFailure, not Stop, and carries no task list.
# A killed session fires SessionEnd with only a reason. Neither closes work
# that might still be running.
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{hook_event_name:"StopFailure", error:"rate_limit", session_id:$sid, cwd:$cwd}')"
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{hook_event_name:"SessionEnd", reason:"logout", session_id:$sid, cwd:$cwd}')"
[[ "$(status_of "$SID" mon-live)" == running ]] || fail "usage-limit or session-end retired a listed task"
[[ "$(status_of "$OTHER" mon-other)" == running ]] || fail "usage-limit or session-end retired an old other-session task"
ok "usage-limit StopFailure and SessionEnd do not retire on the event alone"

# The same verified rule applies to entries that are already old: an empty
# confirmed list for THAT session retires them; a different session stays.
printf '[]\n' > "$TMP/empty.json"
"$REGISTRY" --repo "$REPO" --reap --all-repos --session "$OTHER" --live-ids-file "$TMP/empty.json" >/dev/null
[[ "$(status_of "$OTHER" mon-other)" == abandoned ]] || fail "confirmed-empty list left the old entry running"
[[ "$(status_of "$SID" mon-live)" == running ]] || fail "other session's empty list retired this session"
ok "an old entry is retired only when its own confirmed runtime list omits it"

# SubagentStop owns the finishing agent id. An expired monitor on that same
# payload is still closed from the in-flight list.
reg --session "$SID" --task-id mon-expire --type monitor --name second-watch
reg --session "$SID" --task-id agent-finish --type agent --name finishing
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{hook_event_name:"SubagentStop", session_id:$sid, cwd:$cwd, agent_id:"agent-finish",
    background_tasks:[]}')"
[[ "$(status_of "$SID" agent-finish)" == running ]] || fail "SubagentStop reap took the agent completion hook's id"
[[ "$(status_of "$SID" mon-expire)" == abandoned ]] || fail "SubagentStop list did not retire the expired monitor"
ok "SubagentStop closes other absent tasks and leaves the agent id alone"

# A task notification names one id. It does not sweep the session.
reg --session "$SID" --task-id bash-note --type bash --name notified
reg --session "$SID" --task-id mon-keep --type monitor --name keep
note=$'<task-notification>\n<task-id>bash-note</task-id>\n<status>completed</status>\n<summary>done</summary>\n</task-notification>'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$note" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
[[ "$(status_of "$SID" bash-note)" == "done" ]] || fail "task notification did not close the named bash"
[[ "$(status_of "$SID" mon-keep)" == running ]] || fail "task notification closed a task it did not name"
fail_note=$'<task-notification>\n<task-id>mon-keep</task-id>\n<status>failed</status>\n</task-notification>'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$fail_note" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
[[ "$(status_of "$SID" mon-keep)" == failed ]] || fail "failed notification did not close the monitor"
before="$(cat "$CLAUDE_SESSION_STATE_FILE")"
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "please run the tests" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
quoted=$'see this example:\n<task-notification>\n<task-id>agent-live</task-id>\n<status>completed</status>\n</task-notification>'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$quoted" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
running_note=$'<task-notification>\n<task-id>agent-live</task-id>\n<status>running</status>\n</task-notification>'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$running_note" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
[[ "$(cat "$CLAUDE_SESSION_STATE_FILE")" == "$before" ]] || fail "a non-terminal prompt changed the registry"
ok "task notifications close only the named terminal id"

# A prompt that starts with the tag and then says something else is a person
# typing, not a runtime notification. Neither block is applied.
reg --session "$SID" --task-id bash-prose --type bash --name prose
reg --session "$SID" --task-id bash-between --type bash --name between
leading=$'<task-notification>\n<task-id>bash-prose</task-id>\n<status>completed</status>\n</task-notification>\nPlease keep going.'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$leading" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
between=$'<task-notification>\n<task-id>bash-between</task-id>\n<status>completed</status>\n</task-notification>\nand\n<task-notification>\n<task-id>bash-prose</task-id>\n<status>completed</status>\n</task-notification>'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$between" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
[[ "$(status_of "$SID" bash-prose)" == running ]] || fail "text after a notification block retired a live task"
[[ "$(status_of "$SID" bash-between)" == running ]] || fail "text between notification blocks retired a live task"
pair=$'<task-notification>\n<task-id>bash-prose</task-id>\n<status>completed</status>\n</task-notification>\n\n<task-notification>\n<task-id>bash-between</task-id>\n<status>failed</status>\n</task-notification>\n'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$pair" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
[[ "$(status_of "$SID" bash-prose)" == "done" ]] || fail "a whitespace-only pair did not close the first task"
[[ "$(status_of "$SID" bash-between)" == failed ]] || fail "a whitespace-only pair did not close the second task"
# Two blocks on one line. A greedy tag match would keep only the second id.
reg --session "$SID" --task-id bash-adj-a --type bash --name adj-a
reg --session "$SID" --task-id bash-adj-b --type bash --name adj-b
adjacent='<task-notification><task-id>bash-adj-a</task-id><status>completed</status></task-notification><task-notification><task-id>bash-adj-b</task-id><status>failed</status></task-notification>'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$adjacent" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
[[ "$(status_of "$SID" bash-adj-a)" == "done" ]] || fail "an adjacent first block was left running"
[[ "$(status_of "$SID" bash-adj-b)" == failed ]] || fail "an adjacent second block was not applied"
ok "a notification prompt retires tasks only when it is nothing but those blocks"

# The payload checkout is not the only bucket. The same id in another repo
# must be transitioned too; an id the notification does not name stays running.
"$REGISTRY" --repo other/repo --register --session "$SID" --task-id bash-cross --type bash --name cross >/dev/null
reg --session "$SID" --task-id bash-cross --type bash --name cross-here
"$REGISTRY" --repo other/repo --register --session "$SID" --task-id bash-cross-keep --type bash --name keep >/dev/null
cross=$'<task-notification>\n<task-id>bash-cross</task-id>\n<status>completed</status>\n</task-notification>'
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg prompt "$cross" \
  '{hook_event_name:"UserPromptSubmit", session_id:$sid, cwd:$cwd, prompt:$prompt}')"
[[ "$(status_of "$SID" bash-cross)" == "done" ]] || fail "notification missed the payload repo"
[[ "$(status_in other/repo "$SID" bash-cross)" == "done" ]] || fail "notification left the other repo running"
[[ "$(status_in other/repo "$SID" bash-cross-keep)" == running ]] || fail "notification closed an id it did not name in the other repo"
ok "a notification transitions every repo that holds the named id"

# stopping -> stopped, stop_failed -> abandoned, and only from a real list.
reg --session "$SID" --task-id bash-stopping --type bash --name stopping
reg --session "$SID" --task-id bash-failed-stop --type bash --name stop-failed
"$REGISTRY" --repo "$REPO" --transition --session "$SID" --task-id bash-stopping --status stopping >/dev/null
"$REGISTRY" --repo "$REPO" --transition --session "$SID" --task-id bash-failed-stop --status stop_failed >/dev/null
hook "$(stop_payload '[]')"
[[ "$(status_of "$SID" bash-stopping)" == stopped ]] || fail "stopping entry was not stopped once the runtime dropped it"
[[ "$(status_of "$SID" bash-failed-stop)" == abandoned ]] || fail "stop_failed entry was not abandoned once the runtime dropped it"
ok "Stop list maps stopping and stop_failed without using age"

# Proven reap: a dead pid, a reused pid, an exit marker. A live pid and an
# ancient entry with no proof stay running. The exit marker loses to a live pid.
SLEEP_PID=""
sleep 120 &
SLEEP_PID=$!
reg --session "$SID" --task-id bash-live-pid --type bash --name live-pid --task-pid "$SLEEP_PID"
reg --session "$SID" --task-id bash-reused --type bash --name reused-pid --task-pid "$SLEEP_PID"
age_entry "$SID" bash-live-pid
start="$("$REGISTRY" --repo "$REPO" --list --session "$SID" | jq -r '.[] | select(.task_id=="bash-live-pid") | .task_pid_start')"
[[ -n "$start" && "$start" != null ]] || fail "registration did not record the pid start time"
jq --arg start "not-the-original-start" \
  '(.repos["auerbachb/claude-code-config"].background_tasks[]
    | select(.task_id=="bash-reused") | .task_pid_start) = $start' \
  "$CLAUDE_SESSION_STATE_FILE" > "$TMP/reused.json"
mv "$TMP/reused.json" "$CLAUDE_SESSION_STATE_FILE"

OUT="$TMP/exited.txt"
printf 'running\n[exited with code 0]\n' > "$OUT"
reg --session "$SID" --task-id bash-exited --type bash --name exited --output-file "$OUT"
FAIL_OUT="$TMP/failed.txt"
printf 'nope\n[exited with code 3]\n' > "$FAIL_OUT"
reg --session "$SID" --task-id bash-exit-fail --type bash --name exit-fail --output-file "$FAIL_OUT"
LINK="$TMP/exit-link"
ln -s "$OUT" "$LINK"
reg --session "$SID" --task-id bash-link --type bash --name linked --output-file "$LINK"
PLAIN="$TMP/still-open.txt"
printf 'still writing\n' > "$PLAIN"
reg --session "$SID" --task-id bash-open --type bash --name open-file --output-file "$PLAIN"
reg --session "$SID" --task-id ancient-no-proof --type monitor --name leaked
age_entry "$SID" ancient-no-proof
# A live pid plus an exit marker is still the original process.
MARKED="$TMP/marked-but-live.txt"
printf '[exited with code 0]\n' > "$MARKED"
reg --session "$SID" --task-id bash-pid-and-marker --type bash --name both --task-pid "$SLEEP_PID" --output-file "$MARKED"

hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" '{hook_event_name:"SessionStart", session_id:$sid, cwd:$cwd, source:"startup"}')"
[[ "$(status_of "$SID" bash-live-pid)" == running ]] || fail "proven reap retired a live pid"
[[ "$(status_of "$SID" bash-pid-and-marker)" == running ]] || fail "an exit marker overrode a live pid"
[[ "$(status_of "$SID" bash-reused)" == abandoned ]] || fail "a reused pid was treated as the original process"
[[ "$(status_of "$SID" bash-exited)" == "done" ]] || fail "exit code 0 was not done"
[[ "$(status_of "$SID" bash-exit-fail)" == failed ]] || fail "exit code 3 was not failed"
[[ "$(status_of "$SID" bash-link)" == running ]] || fail "a symlink exit file was trusted"
[[ "$(status_of "$SID" bash-open)" == running ]] || fail "an output file without an exit marker was treated as done"
[[ "$(status_of "$SID" ancient-no-proof)" == running ]] || fail "age retired an entry with no pid and no exit marker"
ok "SessionStart retires only a confirmed-dead pid or a real exit marker"

kill "$SLEEP_PID" 2>/dev/null || true
wait "$SLEEP_PID" 2>/dev/null || true
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" '{hook_event_name:"SessionStart", session_id:$sid, cwd:$cwd, source:"startup"}')"
[[ "$(status_of "$SID" bash-live-pid)" == abandoned ]] || fail "a dead pid stayed running"
[[ "$(status_of "$SID" bash-pid-and-marker)" == abandoned ]] || fail "a dead pid with a marker stayed running"
[[ "$(status_of "$SID" ancient-no-proof)" == running ]] || fail "killing an unrelated pid retired an unproven entry"
ok "a pid that is gone is retired; an entry with no proof is not"

# The runtime list is proof the task is gone even when the OS process is
# still alive (background shells are reparented). The reverse is not proof:
# a listed id stays while its process lives.
sleep 120 &
LIVE2=$!
reg --session "$SID" --task-id bash-orphan --type bash --name orphan --task-pid "$LIVE2"
hook "$(stop_payload '[]')"
[[ "$(status_of "$SID" bash-orphan)" == abandoned ]] || fail "an empty runtime list left a reparented shell registered"
kill "$LIVE2" 2>/dev/null || true
wait "$LIVE2" 2>/dev/null || true
ok "Stop absence retires the task the runtime dropped"

# Registration captures the pid and the persisted output path the runtime returns.
sleep 30 &
LIVE3=$!
PERSIST="$TMP/persist.out"
printf 'hello\n' > "$PERSIST"
jq -nc --arg sid "$SID" --arg cwd "$CWD" --arg pid "$LIVE3" --arg out "$PERSIST" \
  '{session_id:$sid, cwd:$cwd, tool_name:"Bash",
    tool_input:{run_in_background:true, description:"captured"},
    tool_response:{backgroundTaskId:"bash-captured", pid:($pid|tonumber), persistedOutputPath:$out}}' \
  | "$ARM" >/dev/null
captured="$("$REGISTRY" --repo "$REPO" --list --session "$SID" | jq -c '.[] | select(.task_id=="bash-captured") | {status, task_pid, output_file}')"
[[ "$captured" == "{\"status\":\"running\",\"task_pid\":$LIVE3,\"output_file\":\"$PERSIST\"}" ]] \
  || fail "arm hook did not store pid and persisted output: $captured"
kill "$LIVE3" 2>/dev/null || true
wait "$LIVE3" 2>/dev/null || true
ok "PostToolUse stores the task pid and persisted output path"

# End to end: arm a monitor, then the expiry turn's Stop omits it.
jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{session_id:$sid, cwd:$cwd, tool_name:"Monitor",
    tool_input:{description:"ceiling", command:"sleep 30"},
    tool_response:{taskId:"mon-expired-e2e"}}' | "$ARM" >/dev/null
hook "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{hook_event_name:"Stop", session_id:$sid, cwd:$cwd, background_tasks:[]}')"
[[ "$(status_of "$SID" mon-expired-e2e)" == abandoned ]] || fail "expired monitor registration survived the Stop that followed it"
ok "expired Monitor registration closes on the following Stop"

# Race: the runtime takes the Stop list before Stop hooks run. A background
# subagent's registration that lands after that snapshot is absent from the
# list while the task runs. The default grace keeps it open; the next Stop
# whose list still omits it, once the grace has passed, closes it.
unset CLAUDE_BACKGROUND_TASK_REAP_GRACE_S
reg --session "$SID" --task-id mon-raced --type monitor --name raced-registration
hook "$(stop_payload '[]')"
[[ "$(status_of "$SID" mon-raced)" == running ]] || fail "a task registered after the Stop list snapshot was closed while running"
# An old start with a fresh update (re-registration) is still inside the grace.
jq '(.repos["auerbachb/claude-code-config"].background_tasks[]
    | select(.task_id=="mon-raced") | .started_at) = "2000-01-01T00:00:00Z"' \
  "$CLAUDE_SESSION_STATE_FILE" > "$TMP/raced.json"
mv "$TMP/raced.json" "$CLAUDE_SESSION_STATE_FILE"
hook "$(stop_payload '[]')"
[[ "$(status_of "$SID" mon-raced)" == running ]] || fail "a freshly updated entry was closed inside the grace"
age_entry "$SID" mon-raced
hook "$(stop_payload '[]')"
[[ "$(status_of "$SID" mon-raced)" == abandoned ]] || fail "an entry past the grace stayed running after its list omitted it"
set +e
CLAUDE_BACKGROUND_TASK_REAP_GRACE_S=abc "$REGISTRY" --repo "$REPO" --reap --session "$SID" \
  --live-ids-file "$TMP/empty.json" >/dev/null 2>&1
grace_rc=$?
set -e
[[ "$grace_rc" != 0 ]] || fail "a non-integer grace was accepted"
export CLAUDE_BACKGROUND_TASK_REAP_GRACE_S=0
ok "a registration newer than the reap grace is not closed by a list taken before it"

# The pid start time is read under one locale and zone. A reap run with a
# different TZ or LANG than the registration must not mistake a live process
# for a reused pid.
sleep 120 &
LIVE4=$!
TZ=America/New_York LANG=en_US.UTF-8 \
  "$REGISTRY" --repo "$REPO" --register --session "$SID" --task-id bash-tz --type bash \
  --name tz --task-pid "$LIVE4" >/dev/null
TZ=Asia/Tokyo LANG=fr_FR.UTF-8 \
  "$REGISTRY" --repo "$REPO" --reap-proven >/dev/null
[[ "$(status_of "$SID" bash-tz)" == running ]] || fail "a TZ change between register and reap closed a live pid"
ok "pid start comparison survives a TZ or locale change"

# A failing ps is unreadable evidence, not proof the process is gone.
mkdir -p "$TMP/badps"
printf '#!/bin/sh\nexit 1\n' > "$TMP/badps/ps"
chmod +x "$TMP/badps/ps"
PATH="$TMP/badps:$PATH" "$REGISTRY" --repo "$REPO" --reap-proven >/dev/null
[[ "$(status_of "$SID" bash-tz)" == running ]] || fail "a failed ps closed a live pid"
kill "$LIVE4" 2>/dev/null || true
wait "$LIVE4" 2>/dev/null || true
PATH="$TMP/badps:$PATH" "$REGISTRY" --repo "$REPO" --reap-proven >/dev/null
[[ "$(status_of "$SID" bash-tz)" == abandoned ]] || fail "kill -0 ESRCH did not close a dead pid"
ok "a failed ps leaves the entry open; only ESRCH closes it"

# A foreground Agent finished before its PostToolUse registration; it is done.
jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{session_id:$sid, cwd:$cwd, tool_name:"Agent",
    tool_input:{description:"foreground"},
    tool_response:{status:"completed", agentId:"agent-foreground"}}' | "$ARM" >/dev/null
jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{session_id:$sid, cwd:$cwd, tool_name:"Agent",
    tool_input:{description:"background", run_in_background:true},
    tool_response:{status:"async_launched", agentId:"agent-background"}}' | "$ARM" >/dev/null
[[ "$(status_of "$SID" agent-foreground)" == "done" ]] || fail "a finished foreground Agent was left running"
[[ "$(status_of "$SID" agent-background)" == running ]] || fail "a background Agent launch was marked done"
ok "a finished foreground Agent registers as done; a background launch stays running"

echo "OK: background task reap tests passed"
