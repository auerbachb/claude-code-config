#!/usr/bin/env bash
# catalog: tests — Tests the owner-process reap proof and the --reap-unowned sweep for leaked background-task entries
# Issue #2498 — registry entries whose Claude Code process died (crash,
# usage-limit death, killed session, an /end or /pause that exits first)
# never get another Stop list, so they stayed `running` forever. These tests
# cover the owner proof in --reap-proven and the owner-run
# --reap-unowned sweep for entries with no pid, marker or owner. Age is
# never an input: every retirement below needs a process that is confirmed
# gone.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
ARM="$ROOT/.claude/hooks/bgwork-ceiling-arm.sh"
REAP_HOOK="$ROOT/.claude/hooks/background-task-reap.sh"
REGISTRY="$ROOT/.claude/scripts/background-task-registry.sh"
TMP="$(mktemp -d)"
PIDS=()
cleanup() {
  local p
  for p in "${PIDS[@]:-}"; do [[ -n "$p" ]] && { kill "$p" 2>/dev/null || true; }; done
  rm -rf "$TMP"
}
trap cleanup EXIT
export HOME="$TMP/home"
export CLAUDE_SESSION_STATE_FILE="$HOME/.claude/session-state.json"
export CLAUDE_BGWORK_MARKER_DIR="$TMP/markers"
mkdir -p "$HOME/.claude" "$CLAUDE_BGWORK_MARKER_DIR"

REPO=auerbachb/claude-code-config
CWD="$ROOT"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   — $*"; }

status_of() {
  "$REGISTRY" --repo "$REPO" --list --session "$1" \
    | jq -r --arg id "$2" '.[] | select(.task_id == $id) | .status'
}
field_of() {
  "$REGISTRY" --repo "$REPO" --list --session "$1" \
    | jq -r --arg id "$2" --arg f "$3" '.[] | select(.task_id == $id) | .[$f] // empty'
}
set_field() {
  jq --arg s "$1" --arg id "$2" --arg f "$3" --arg v "$4" \
    '(.repos[]?.background_tasks[]? | select(.session_id == $s and .task_id == $id) | .[$f]) = $v' \
    "$CLAUDE_SESSION_STATE_FILE" > "$TMP/edit.json"
  mv "$TMP/edit.json" "$CLAUDE_SESSION_STATE_FILE"
}
age_entry() {
  set_field "$1" "$2" started_at 2000-01-01T00:00:00Z
  set_field "$1" "$2" updated_at 2000-01-01T00:00:00Z
}
lstart() { LC_ALL=C TZ=UTC ps -o lstart= -p "$1" | sed -e 's/^ *//' -e 's/ *$//'; }
dead_pid() {
  sleep 0 &
  local p=$!
  wait "$p" 2>/dev/null || true
  printf '%s' "$p"
}

# A stand-in Claude Code process: a copy of bash named `claude`. It runs the
# PostToolUse arm hook for one payload, signals readiness, then sleeps under
# the same pid (exec keeps the pid and its start time).
mkdir -p "$TMP/fake"
cp "$(command -v bash)" "$TMP/fake/claude"
FAKE="$TMP/fake/claude"
start_owner() {
  local payload="$1" ready="$TMP/ready.$RANDOM$RANDOM"
  "$FAKE" -c 'printf "%s" "$1" | "$2" >/dev/null 2>&1; : > "$3"; exec sleep 300' \
    _ "$payload" "$ARM" "$ready" >/dev/null 2>&1 &
  OWNER=$!
  PIDS+=("$OWNER")
  local i
  for (( i = 0; i < 100; i++ )); do
    [[ -e "$ready" ]] && return 0
    sleep 0.1
  done
  fail "stand-in Claude Code process never registered its task"
}
stop_owner() {
  kill "$1" 2>/dev/null || true
  wait "$1" 2>/dev/null || true
}
session_start() {
  jq -nc --arg sid "$1" --arg cwd "$CWD" \
    '{hook_event_name:"SessionStart", session_id:$sid, cwd:$cwd, source:"startup"}' \
    | "$REAP_HOOK"
}

# A ps shim for the process-table queries (`ps -A ...`); per-pid queries go
# to the real ps so kill -0 and start times stay real.
REAL_PS="$(command -v ps)"
SHIM="$TMP/shim"
FIX="$TMP/psfix"
mkdir -p "$SHIM" "$FIX"
cat > "$SHIM/ps" <<EOF
#!/bin/sh
case " \$* " in
  *" -A "*)
    [ -e "$FIX/fail" ] && exit 1
    case "\$*" in
      *comm=*) cat "$FIX/comm" ;;
      *args=*) cat "$FIX/args" ;;
    esac ;;
  *) exec "$REAL_PS" "\$@" ;;
esac
EOF
chmod +x "$SHIM/ps"
# A table with no Claude Code process and no runtime Bash wrapper.
quiet_table() {
  rm -f "$FIX/fail"
  printf '    1     0 /sbin/launchd\n' > "$FIX/comm"
  printf '    1     0 /sbin/launchd\n' > "$FIX/args"
}
quiet_table

# --- 1. End to end: the crash path ------------------------------------------
# A Monitor registered by the arm hook records its owning Claude Code process.
# The process dies with no Stop list (crash, usage-limit death, killed
# session). The next SessionStart reap retires the entry. Without the owner
# proof the entry stays running forever: no pid, no output file, no list.
SID=crash-session
start_owner "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{session_id:$sid, cwd:$cwd, tool_name:"Monitor",
    tool_input:{description:"pr watch", command:"sleep 30"},
    tool_response:{taskId:"mon-crash"}}')"
CRASHED="$OWNER"
[[ "$(field_of "$SID" mon-crash owner_pid)" == "$CRASHED" ]] \
  || fail "arm hook did not record the owning Claude Code process"
[[ "$(field_of "$SID" mon-crash owner_pid_start)" == "$(lstart "$CRASHED")" ]] \
  || fail "arm hook did not record the owner's start time"
session_start "$SID"
[[ "$(status_of "$SID" mon-crash)" == running ]] || fail "a monitor whose owner is alive was retired"
stop_owner "$CRASHED"
session_start new-session
[[ "$(status_of "$SID" mon-crash)" == abandoned ]] \
  || fail "a monitor whose Claude Code process died stayed running"
ok "crash path: SessionStart retires a Monitor whose owning process is gone"

# The same holds for an Agent and a Workflow (both run in that process), and
# a stopping entry becomes stopped.
start_owner "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{session_id:$sid, cwd:$cwd, tool_name:"Agent",
    tool_input:{description:"phase a", run_in_background:true},
    tool_response:{status:"async_launched", agentId:"agent-crash"}}')"
AGENT_OWNER="$OWNER"
"$REGISTRY" --repo "$REPO" --register --session "$SID" --task-id mon-stopping \
  --type monitor --owner-pid "$AGENT_OWNER" >/dev/null
"$REGISTRY" --repo "$REPO" --transition --session "$SID" --task-id mon-stopping --status stopping
stop_owner "$AGENT_OWNER"
"$REGISTRY" --repo "$REPO" --reap-proven --all-repos >/dev/null
[[ "$(status_of "$SID" agent-crash)" == abandoned ]] || fail "an agent whose owner died stayed running"
[[ "$(status_of "$SID" mon-stopping)" == stopped ]] || fail "a stopping entry with a dead owner did not become stopped"
ok "an Agent with a dead owner is abandoned; a stopping entry is stopped"

# --- 2. Owner proof limits ---------------------------------------------------
# A reused owner pid with a different start time is gone; the same pid with a
# matching start is alive. Age is never read.
sleep 300 >/dev/null 2>&1 &
REUSED=$!
PIDS+=("$REUSED")
"$REGISTRY" --repo "$REPO" --register --session "$SID" --task-id mon-alive \
  --type monitor --owner-pid "$REUSED" >/dev/null
"$REGISTRY" --repo "$REPO" --register --session "$SID" --task-id mon-reused \
  --type monitor --owner-pid "$REUSED" >/dev/null
age_entry "$SID" mon-alive
set_field "$SID" mon-reused owner_pid_start "Mon Jan  1 00:00:00 2001"
"$REGISTRY" --repo "$REPO" --reap-proven >/dev/null
[[ "$(status_of "$SID" mon-alive)" == running ]] || fail "an ancient entry with a live owner was retired"
[[ "$(status_of "$SID" mon-reused)" == abandoned ]] || fail "a reused owner pid kept an entry running"
ok "a live owner keeps even an ancient entry; a reused owner pid does not"

# An entry with no owner, no pid and no marker stays running however old.
"$REGISTRY" --repo "$REPO" --register --session "$SID" --task-id legacy --type monitor >/dev/null
age_entry "$SID" legacy
[[ -z "$(field_of "$SID" legacy owner_pid)" ]] || fail "an explicit registration without --owner-pid recorded an owner"
"$REGISTRY" --repo "$REPO" --reap-proven >/dev/null
[[ "$(status_of "$SID" legacy)" == running ]] || fail "an entry with no proof was retired on age"
ok "no owner, no pid, no marker: the entry stays running"

# A recorded task pid outranks the owner: a live shell outlives a dead owner.
sleep 300 >/dev/null 2>&1 &
SHELL_PID=$!
PIDS+=("$SHELL_PID")
"$REGISTRY" --repo "$REPO" --register --session "$SID" --task-id bash-pid \
  --type bash --task-pid "$SHELL_PID" --owner-pid "$SHELL_PID" >/dev/null
set_field "$SID" bash-pid owner_pid_start "Mon Jan  1 00:00:00 2001"
PATH="$SHIM:$PATH" "$REGISTRY" --repo "$REPO" --reap-proven >/dev/null
[[ "$(status_of "$SID" bash-pid)" == running ]] || fail "owner death retired a Bash entry whose own pid is alive"
ok "a live task pid keeps the entry, whatever the owner"

# Bash entries need the no-orphan check: a runtime Bash wrapper whose parent
# is not a Claude Code process may be the task, still running.
start_owner "$(jq -nc --arg sid "$SID" --arg cwd "$CWD" \
  '{session_id:$sid, cwd:$cwd, tool_name:"Bash",
    tool_input:{run_in_background:true, description:"long build"},
    tool_response:{backgroundTaskId:"bash-orphan"}}')"
BASH_OWNER="$OWNER"
stop_owner "$BASH_OWNER"
printf '    1     0 /sbin/launchd\n  4242     1 /bin/zsh -c source /h/.claude/shell-snapshots/snapshot-zsh-1-x.sh && eval make\n' > "$FIX/args"
PATH="$SHIM:$PATH" "$REGISTRY" --repo "$REPO" --reap-proven --all-repos >/dev/null
[[ "$(status_of "$SID" bash-orphan)" == running ]] || fail "a Bash entry was retired while an orphaned wrapper lives"
touch "$FIX/fail"
PATH="$SHIM:$PATH" "$REGISTRY" --repo "$REPO" --reap-proven --all-repos >/dev/null
[[ "$(status_of "$SID" bash-orphan)" == running ]] || fail "an unreadable process table retired a Bash entry"
quiet_table
# A live Claude process but no process with the wrapper shape: a changed
# shape cannot be told from an idle machine, so the Bash entry stays open.
printf '    9     1 /x/claude\n' > "$FIX/comm"
printf '    9     1 /x/claude\n' > "$FIX/args"
PATH="$SHIM:$PATH" "$REGISTRY" --repo "$REPO" --reap-proven --all-repos >/dev/null
[[ "$(status_of "$SID" bash-orphan)" == running ]] || fail "a Bash entry was retired while no wrapper shape was visible"
# A wrapper's own subshell (parent: the wrapper) under a live Claude process
# is not an orphan.
printf '    9     1 /x/claude\n' > "$FIX/comm"
printf '    9     1 /x/claude\n   50     9 /bin/zsh -c source /h/.claude/shell-snapshots/snapshot-zsh-1-x.sh\n   51    50 /bin/zsh -c source /h/.claude/shell-snapshots/snapshot-zsh-1-x.sh\n' > "$FIX/args"
PATH="$SHIM:$PATH" "$REGISTRY" --repo "$REPO" --reap-proven --all-repos >/dev/null
[[ "$(status_of "$SID" bash-orphan)" == abandoned ]] || fail "a Bash entry with a dead owner and no orphan stayed running"
quiet_table
ok "Bash on owner death: kept while an orphan wrapper lives, no wrapper is visible, or ps fails, else retired"

# --- 3. --reap-unowned (legacy entries with no pid, marker or owner) -------
# An entry last written before every live Claude Code process started was
# written by a process that has exited. The margin is 0 here so the
# boundary is exact.
export CLAUDE_BACKGROUND_TASK_CLOCK_MARGIN_S=0
SDIR="$TMP/sessions"
mkdir -p "$SDIR"
sleep 300 >/dev/null 2>&1 &
LIVE_COMM=$!
PIDS+=("$LIVE_COMM")
sleep 300 >/dev/null 2>&1 &
LIVE_REG=$!
PIDS+=("$LIVE_REG")
DEAD_REG="$(dead_pid)"
DEAD_COMM="$(dead_pid)"
# The session registry names one live process the table does not call
# `claude`, and one that is gone.
jq -nc --argjson pid "$LIVE_REG" '{pid:$pid, sessionId:"reg-s"}' > "$SDIR/$LIVE_REG.json"
jq -nc --argjson pid "$DEAD_REG" '{pid:$pid, sessionId:"dead-s"}' > "$SDIR/$DEAD_REG.json"
printf 'not json\n' > "$SDIR/$LIVE_REG.abc.key"
claude_table() {
  rm -f "$FIX/fail" "$FIX/nolstart"
  printf '    1     0 /sbin/launchd\n%6s     1 /Applications/Claude/MacOS/claude\n%6s     1 /usr/local/bin/claude\n' \
    "$LIVE_COMM" "$DEAD_COMM" > "$FIX/comm"
  printf '    1     0 /sbin/launchd\n%6s     1 /Applications/Claude/MacOS/claude --resume\n  4100 %6s /bin/zsh -c source /h/.claude/shell-snapshots/snapshot-zsh-1-x.sh && eval ls\n' \
    "$LIVE_COMM" "$LIVE_COMM" > "$FIX/args"
}
claude_table
# Unreadable start times for the pids listed in $FIX/nolstart.
cat > "$SHIM/ps" <<EOF
#!/bin/sh
case " \$* " in
  *" -A "*)
    [ -e "$FIX/fail" ] && exit 1
    case "\$*" in
      *comm=*) cat "$FIX/comm" ;;
      *args=*) cat "$FIX/args" ;;
    esac ;;
  *lstart=*)
    for a in "\$@"; do last="\$a"; done
    [ -e "$FIX/nolstart" ] && grep -qx "\$last" "$FIX/nolstart" && exit 1
    exec "$REAL_PS" "\$@" ;;
  *) exec "$REAL_PS" "\$@" ;;
esac
EOF
E=( "$REGISTRY" --repo "$REPO" --register )
"${E[@]}" --session old-s --task-id o-mon --type monitor >/dev/null
"${E[@]}" --session old-s --task-id o-bash --type bash >/dev/null
"${E[@]}" --session old-s --task-id o-stop --type monitor >/dev/null
"$REGISTRY" --repo "$REPO" --transition --session old-s --task-id o-stop --status stopping
"${E[@]}" --session old-s --task-id o-agent --type agent >/dev/null
"${E[@]}" --session old-s --task-id o-wf --type workflow >/dev/null
"${E[@]}" --session old-s --task-id o-done --type monitor >/dev/null
"$REGISTRY" --repo "$REPO" --transition --session old-s --task-id o-done --status "done"
"$REGISTRY" --repo other/repo --register --session old-s --task-id x-mon --type monitor >/dev/null
for id in o-mon o-bash o-stop o-agent o-wf o-done; do age_entry old-s "$id"; done
jq '(.repos["other/repo"].background_tasks[] | .started_at, .updated_at) = "2000-01-01T00:00:00Z"' \
  "$CLAUDE_SESSION_STATE_FILE" > "$TMP/edit.json"
mv "$TMP/edit.json" "$CLAUDE_SESSION_STATE_FILE"
# Registered after both live processes started: one of them may own it.
"${E[@]}" --session new-s --task-id n-mon --type monitor >/dev/null
# An old start with a recent update (a later transition) is not old.
"${E[@]}" --session old-s --task-id o-touched --type monitor >/dev/null
set_field old-s o-touched started_at 2000-01-01T00:00:00Z
# Sections 1-2 left entries whose owners were alive when written; age every
# one of them so only this section's expectations count.
for id in mon-alive legacy bash-pid; do age_entry crash-session "$id"; done

sweep() { PATH="$SHIM:$PATH" "$REGISTRY" --reap-unowned --sessions-dir "$SDIR" "$@"; }
expect_refusal() {
  local want="$1" label="$2" rc=0
  shift 2
  cp "$CLAUDE_SESSION_STATE_FILE" "$TMP/before.json"
  sweep --apply "$@" >/dev/null 2>&1 || rc=$?
  [[ "$rc" == "$want" ]] || fail "$label: expected exit $want, got $rc"
  cmp -s "$TMP/before.json" "$CLAUDE_SESSION_STATE_FILE" || fail "$label: the state file changed"
}

cp "$CLAUDE_SESSION_STATE_FILE" "$TMP/before.json"
dry="$(sweep)"
cmp -s "$TMP/before.json" "$CLAUDE_SESSION_STATE_FILE" || fail "the dry run wrote the state file"
# o-mon o-bash o-stop o-agent o-wf x-mon, and crash-session's legacy. Its
# mon-alive (owner record) and bash-pid (task pid) belong to --reap-proven.
[[ "$(jq -c '{mode, would_retire, by_type, live_claude_processes, bash_blocked}' <<<"$dry")" == \
  '{"mode":"dry-run","would_retire":7,"by_type":{"agent":1,"bash":1,"monitor":4,"workflow":1},"live_claude_processes":2,"bash_blocked":false}' ]] \
  || fail "dry run reported the wrong set: $dry"
ok "--reap-unowned is a dry run by default and writes nothing"

touch "$FIX/fail"
expect_refusal 8 "an unreadable process table"
claude_table
: > "$FIX/comm"
expect_refusal 8 "an empty process table"
claude_table
printf '%s\n' "$LIVE_REG" > "$FIX/nolstart"
expect_refusal 8 "a live Claude Code process whose start time cannot be read"
claude_table
printf '{"sessionId":"x"}\n' > "$SDIR/99999.json"
expect_refusal 4 "a session registry file with no pid"
rm -f "$SDIR/99999.json"
expect_refusal 3 "a missing session registry" --sessions-dir "$TMP/nowhere"
ok "unreadable table or start time, bad or missing registry: exit, nothing written"

out="$(sweep --apply)"
[[ "$(jq -r '.retired' <<<"$out")" == 7 ]] || fail "apply retired the wrong count: $out"
[[ "$(status_of crash-session mon-alive)" == running ]] || fail "the sweep retired an entry with a live owner record"
[[ "$(status_of crash-session bash-pid)" == running ]] || fail "the sweep retired an entry with a live task pid"
[[ "$(status_of crash-session legacy)" == abandoned ]] || fail "an unowned legacy entry stayed running"
[[ "$(status_of old-s o-mon)" == abandoned ]] || fail "an unowned monitor stayed running"
[[ "$(status_of old-s o-bash)" == abandoned ]] || fail "an unowned bash stayed running with no orphan"
[[ "$(status_of old-s o-stop)" == stopped ]] || fail "an unowned stopping entry did not become stopped"
[[ "$(status_of old-s o-agent)" == abandoned ]] || fail "an unowned agent stayed running"
[[ "$(status_of old-s o-wf)" == abandoned ]] || fail "an unowned workflow stayed running"
[[ "$(status_of old-s o-done)" == "done" ]] || fail "a terminal entry was rewritten"
[[ "$(status_of new-s n-mon)" == running ]] || fail "an entry written after a live process started was retired"
[[ "$(status_of old-s o-touched)" == running ]] || fail "a recently updated entry was retired"
[[ "$("$REGISTRY" --repo other/repo --list --session old-s | jq -r '.[0].status')" == abandoned ]] \
  || fail "the sweep skipped another repo bucket"
ok "--apply retires only entries written before every live Claude Code process, across repos"

# While a Claude Code process older than an entry lives, the entry stays.
OLD_PID=1
OLD_START="$(lstart "$OLD_PID")"
[[ -n "$OLD_START" ]] || fail "could not read the start time of pid 1"
OLD_EPOCH="$(jq -rn --arg s "$OLD_START" '$s | gsub("[[:space:]]+"; " ") | strptime("%a %b %d %H:%M:%S %Y") | mktime')"
"${E[@]}" --session boot-s --task-id b-after --type monitor >/dev/null
"${E[@]}" --session boot-s --task-id b-before --type monitor >/dev/null
for f in started_at updated_at; do
  set_field boot-s b-after "$f" "$(jq -rn --argjson t "$(( OLD_EPOCH + 1 ))" '$t | todate')"
  set_field boot-s b-before "$f" "$(jq -rn --argjson t "$(( OLD_EPOCH - 1 ))" '$t | todate')"
done
printf '    1     0 /sbin/claude\n' > "$FIX/comm"
sweep --apply >/dev/null
[[ "$(status_of boot-s b-after)" == running ]] || fail "an entry written after a live Claude Code process started was retired"
[[ "$(status_of boot-s b-before)" == abandoned ]] || fail "an entry written before every live process stayed running"
"$REGISTRY" --repo "$REPO" --transition --session boot-s --task-id b-after --status "done"
claude_table
ok "a live process older than the entry keeps it; age alone never retires"

# An old ownerless Bash entry with an output file is --reap-proven's: its
# exit marker sets done/failed, which the sweep must not turn into abandoned.
printf 'built\n[exited with code 0]\n' > "$TMP/o-out.log"
"${E[@]}" --session old-s --task-id o-out --type bash --output-file "$TMP/o-out.log" >/dev/null
age_entry old-s o-out
sweep --apply >/dev/null
[[ "$(status_of old-s o-out)" == running ]] || fail "the sweep rewrote an entry that has an output file"
"$REGISTRY" --repo "$REPO" --reap-proven >/dev/null
[[ "$(status_of old-s o-out)" == "done" ]] || fail "the exit marker did not close the entry the sweep left"
ok "an entry with an output file is left to --reap-proven and its exit marker"

# No visible wrapper shape blocks Bash entries but not in-process types.
"${E[@]}" --session old-s --task-id o-bash3 --type bash >/dev/null
age_entry old-s o-bash3
printf '    1     0 /sbin/launchd\n%6s     1 /Applications/Claude/MacOS/claude\n' "$LIVE_COMM" > "$FIX/args"
out="$(sweep)"
[[ "$(jq -c '{would_retire, bash_blocked}' <<<"$out")" == '{"would_retire":0,"bash_blocked":true}' ]] \
  || fail "no visible wrapper shape did not block Bash entries: $out"
claude_table
sweep --apply >/dev/null
[[ "$(status_of old-s o-bash3)" == abandoned ]] || fail "a Bash entry stayed running with a wrapper visible and no orphan"
ok "no visible runtime Bash wrapper keeps Bash entries open"

# An orphaned wrapper blocks Bash entries but not in-process types.
"${E[@]}" --session old-s --task-id o-bash2 --type bash >/dev/null
"${E[@]}" --session old-s --task-id o-mon2 --type monitor >/dev/null
age_entry old-s o-bash2
age_entry old-s o-mon2
printf '  4242     1 /bin/zsh -c x && pwd -P >| /tmp/claude-ab12-cwd\n' >> "$FIX/args"
out="$(sweep --apply)"
[[ "$(jq -c '{retired, bash_blocked}' <<<"$out")" == '{"retired":1,"bash_blocked":true}' ]] \
  || fail "orphan wrapper handling is wrong: $out"
[[ "$(status_of old-s o-bash2)" == running ]] || fail "a Bash entry was retired while an orphaned wrapper lives"
[[ "$(status_of old-s o-mon2)" == abandoned ]] || fail "an orphaned wrapper blocked a monitor"
ok "an orphaned runtime Bash wrapper keeps Bash entries open"

echo "OK: background task owner reap tests passed"
