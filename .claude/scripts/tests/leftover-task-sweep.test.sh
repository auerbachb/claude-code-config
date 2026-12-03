#!/usr/bin/env bash
# catalog: tests — A background Bash task a subagent left running is found from its own transcript and stopped; quoted replies, other sessions, unreadable inputs and this process's ancestors are never signalled (issue #2278)
#
# Holders are real `sleep` processes this suite starts. Most cases use a stub
# lsof (runs everywhere); one case uses the real lsof and skips visibly when
# none is installed. Every process it signals is one it started.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SWEEP="$ROOT/.claude/scripts/leftover-task-sweep.sh"
HOOK="$ROOT/.claude/hooks/dev-server-sweep-hook.sh"
FAIL=0

TMP="$(mktemp -d)"
TMP="$(cd "$TMP" && pwd -P)"
PIDS="$TMP/pids"
: >"$PIDS"
finish() {
  local pid
  while read -r pid; do
    [[ $pid =~ ^[0-9]+$ ]] && kill -KILL "$pid" 2>/dev/null
  done <"$PIDS"
  rm -rf "$TMP"
}
trap finish EXIT

ok() { printf 'ok: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; FAIL=1; }
alive() { kill -0 "$1" 2>/dev/null; }

PROJECTS="$TMP/projects"
TASKROOT="$TMP/tmp"
SESS=sess-aaaa-1111
OTHER=sess-bbbb-2222
SDIR="$PROJECTS/proj/$SESS"
mkdir -p "$SDIR/subagents" "$TASKROOT/proj/$SESS/tasks" "$TASKROOT/proj/$OTHER/tasks" "$TMP/bin"
export LEFTOVER_TASK_SWEEP_PROJECTS_ROOT="$PROJECTS"
export LEFTOVER_TASK_SWEEP_TASK_ROOT="$TASKROOT"
task_file() { printf '%s/proj/%s/tasks/%s.output' "$TASKROOT" "$1" "$2"; }

# A sleep holding the task's output file open, as the harness shell does.
start_holder() { # file -> pid on stdout
  : >"$1"
  sleep 300 >>"$1" 2>&1 &
  printf '%s\n' "$!" >>"$PIDS"
  printf '%s' "$!"
}

# transcript writer: each spec is kind:task_id:output_file
#   bg     a run_in_background Bash call whose result is the harness reply
#   fg     a foreground Bash call whose output merely quotes such a reply
#   badid  a background call whose reply id differs from the file name
write_transcript() { # path spec...
  python3 - "$@" <<'PY'
import json, sys
path, specs = sys.argv[1], sys.argv[2:]
lines = []
for n, spec in enumerate(specs):
    kind, task, out = spec.split(":", 2)
    use = "toolu_%02d" % n
    lines.append({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": use, "name": "Bash",
        "input": {"command": "sleep 300", "run_in_background": kind != "fg"}}]}})
    reply_id = "zzzz9999" if kind == "badid" else task
    text = ("Command running in background with ID: %s. Output is being written to: %s. "
            "You will be notified when it completes." % (reply_id, out))
    lines.append({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": use,
        "content": text if n % 2 else [{"type": "text", "text": text}]}]}})
with open(path, "w", encoding="utf-8") as handle:
    for row in lines:
        handle.write(json.dumps(row) + "\n")
PY
}

# Stub lsof: STUB_LSOF_MAP holds "<file> <pid> [mode]" lines (mode w by
# default, r for a reader); STUB_LSOF_FAIL=1 fails.
cat >"$TMP/bin/lsof" <<'EOF'
#!/usr/bin/env bash
if [[ -n ${STUB_LSOF_FAIL:-} ]]; then echo "lsof: stub failure" >&2; exit 1; fi
while [[ $# -gt 0 && $1 != -- ]]; do shift; done
shift
found=1
for f in "$@"; do
  while read -r file pid mode; do
    if [[ $file == "$f" ]] && kill -0 "$pid" 2>/dev/null; then
      printf 'p%s\nf1\na%s\nn%s\n' "$pid" "${mode:-w}" "$f"; found=0
    fi
  done <"$STUB_LSOF_MAP"
done
exit $found
EOF
chmod +x "$TMP/bin/lsof"
export STUB_LSOF_MAP="$TMP/lsof-map"
: >"$STUB_LSOF_MAP"
map() { printf '%s %s %s\n' "$1" "$2" "${3:-w}" >>"$STUB_LSOF_MAP"; }
STUB="$TMP/bin/lsof"

# ---- 1. a subagent's own background task is stopped; nothing else is --------------
F_OWN=$(task_file "$SESS" bown0001); P_OWN=$(start_holder "$F_OWN"); map "$F_OWN" "$P_OWN"
F_QUOTE=$(task_file "$SESS" bquote01); P_QUOTE=$(start_holder "$F_QUOTE"); map "$F_QUOTE" "$P_QUOTE"
F_OTHER=$(task_file "$OTHER" bother01); P_OTHER=$(start_holder "$F_OTHER"); map "$F_OTHER" "$P_OTHER"
F_BAD=$(task_file "$SESS" bbadid01); P_BAD=$(start_holder "$F_BAD"); map "$F_BAD" "$P_BAD"
AGENT="$SDIR/subagents/agent-a1111111.jsonl"
write_transcript "$AGENT" "bg:bown0001:$F_OWN" "fg:bquote01:$F_QUOTE" "bg:bother01:$F_OTHER" "badid:bbadid01:$F_BAD"

out=$(LEFTOVER_TASK_SWEEP_LSOF=$STUB /bin/bash "$SWEEP" --report --agent-transcript "$AGENT" --json); rc=$?
python3 -c 'import json,sys; d=json.loads(sys.argv[1]); ids=[t["task_id"] for t in d["tasks"]]; assert d["ok"] and ids==["bown0001"], ids' "$out" \
  || fail "report did not list exactly the subagent's own task (rc=$rc): $out"
alive "$P_OWN" || fail "--report signalled a process"
out=$(LEFTOVER_TASK_SWEEP_LSOF=$STUB /bin/bash "$SWEEP" --stop --agent-transcript "$AGENT" --json); rc=$?
sleep 0.3
[[ $rc -eq 0 ]] || fail "--stop exited $rc: $out"
alive "$P_OWN" && fail "the subagent's background task is still running"
alive "$P_QUOTE" || fail "a quoted reply in a foreground result was treated as evidence"
alive "$P_OTHER" || fail "an output file in another session's tasks directory was stopped"
alive "$P_BAD" || fail "a reply whose id does not match its file was stopped"
python3 -c 'import json,sys; d=json.loads(sys.argv[1]); h=d["tasks"][0]["holders"][0]; assert h["stopped"] is True, d' "$out" \
  || fail "--stop did not record the stop: $out"
ok "a subagent's own background task is stopped; quoted, foreign and mismatched replies are left"

# ---- 2. unreadable inputs signal nothing and exit 3 -------------------------------
F_U=$(task_file "$SESS" bunread1); P_U=$(start_holder "$F_U"); map "$F_U" "$P_U"
AGENT_U="$SDIR/subagents/agent-a2222222.jsonl"
write_transcript "$AGENT_U" "bg:bunread1:$F_U"
LEFTOVER_TASK_SWEEP_LSOF=$STUB STUB_LSOF_FAIL=1 /bin/bash "$SWEEP" --stop --agent-transcript "$AGENT_U" --json >/dev/null; rc=$?
[[ $rc -eq 3 ]] || fail "a failed lsof exited $rc, not 3"
alive "$P_U" || fail "a failed lsof still signalled a process"
LEFTOVER_TASK_SWEEP_LSOF="$TMP/no-such-lsof" /bin/bash "$SWEEP" --stop --agent-transcript "$AGENT_U" --json >/dev/null; rc=$?
[[ $rc -eq 3 ]] && alive "$P_U" || fail "a missing lsof did not exit 3 without signalling (rc=$rc)"
OUTSIDE="$TMP/elsewhere/agent-a3333333.jsonl"; mkdir -p "$TMP/elsewhere"
write_transcript "$OUTSIDE" "bg:bunread1:$F_U"
LEFTOVER_TASK_SWEEP_LSOF=$STUB /bin/bash "$SWEEP" --stop --agent-transcript "$OUTSIDE" --json >/dev/null; rc=$?
[[ $rc -eq 3 ]] && alive "$P_U" || fail "a transcript outside the projects root was acted on (rc=$rc)"
LEFTOVER_TASK_SWEEP_LSOF=$STUB /bin/bash "$SWEEP" --stop --agent-transcript "$SDIR/subagents/agent-missing1.jsonl" --json >/dev/null; rc=$?
[[ $rc -eq 3 ]] || fail "a missing transcript exited $rc, not 3"
/bin/bash "$SWEEP" --stop >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] || fail "no transcript is a usage error, got $rc"
ok "unreadable lsof or transcript exits 3 and signals nothing; no target is a usage error"

# ---- 3. this process and its ancestors are never signalled ------------------------
F_SELF=$(task_file "$SESS" bself001); : >"$F_SELF"; map "$F_SELF" "$$"
AGENT_S="$SDIR/subagents/agent-a4444444.jsonl"
write_transcript "$AGENT_S" "bg:bself001:$F_SELF"
out=$(LEFTOVER_TASK_SWEEP_LSOF=$STUB /bin/bash "$SWEEP" --stop --agent-transcript "$AGENT_S" --json); rc=$?
python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["ok"] and d["tasks"]==[], d' "$out" \
  || fail "an ancestor holding the file was listed or stopped: $out"
ok "an ancestor holding the output file is never signalled"

# ---- 3b. a reader of the file, a symlinked or hard-linked file are never signalled --
F_RD=$(task_file "$SESS" breader1); : >"$F_RD"
sleep 300 <"$F_RD" & P_RD=$!; printf '%s\n' "$P_RD" >>"$PIDS"; map "$F_RD" "$P_RD" r
SHARED="$TMP/shared.log"; P_SH=$(start_holder "$SHARED")
F_LN=$(task_file "$SESS" blink001); ln -s "$SHARED" "$F_LN"; map "$F_LN" "$P_SH"
F_HL=$(task_file "$SESS" bhard001); ln "$SHARED" "$F_HL"; map "$F_HL" "$P_SH"
AGENT_RD="$SDIR/subagents/agent-a4545454.jsonl"
write_transcript "$AGENT_RD" "bg:breader1:$F_RD" "bg:blink001:$F_LN" "bg:bhard001:$F_HL"
out=$(LEFTOVER_TASK_SWEEP_LSOF=$STUB /bin/bash "$SWEEP" --stop --agent-transcript "$AGENT_RD" --json); rc=$?
sleep 0.3
[[ $rc -eq 0 ]] || fail "reader/link case exited $rc: $out"
alive "$P_RD" || fail "a process only reading the output file was stopped"
alive "$P_SH" || fail "a holder of a symlinked or hard-linked output file was stopped"
ok "a reader of the output file and a linked output file are never signalled"

# ---- 4. --session-dir: the session's own transcript; --finished-only -------------
F_MAIN=$(task_file "$SESS" bmain001); P_MAIN=$(start_holder "$F_MAIN"); map "$F_MAIN" "$P_MAIN"
write_transcript "$PROJECTS/proj/$SESS.jsonl" "bg:bmain001:$F_MAIN"
F_FIN=$(task_file "$SESS" bfin0001); P_FIN=$(start_holder "$F_FIN"); map "$F_FIN" "$P_FIN"
F_RUN=$(task_file "$SESS" brun0001); P_RUN=$(start_holder "$F_RUN"); map "$F_RUN" "$P_RUN"
write_transcript "$SDIR/subagents/agent-a5555555.jsonl" "bg:bfin0001:$F_FIN"
printf '%s\n' '{"finished":true}' >"$SDIR/subagents/agent-a5555555.meta.json"
write_transcript "$SDIR/subagents/agent-a6666666.jsonl" "bg:brun0001:$F_RUN"
printf '%s\n' '{"finished":false}' >"$SDIR/subagents/agent-a6666666.meta.json"
out=$(LEFTOVER_TASK_SWEEP_LSOF=$STUB /bin/bash "$SWEEP" --report --finished-only --session-dir "$SDIR" --json)
python3 -c 'import json,sys; d=json.loads(sys.argv[1]); ids=sorted(t["task_id"] for t in d["tasks"]); assert ids==["bfin0001"], ids' "$out" \
  || fail "--finished-only listed a running subagent or the session itself: $out"
out=$(LEFTOVER_TASK_SWEEP_LSOF=$STUB /bin/bash "$SWEEP" --report --session-dir "$SDIR" --json)
python3 -c 'import json,sys; d=json.loads(sys.argv[1]); ids={t["task_id"] for t in d["tasks"]}; assert {"bmain001","bfin0001","brun0001"} <= ids, ids' "$out" \
  || fail "--session-dir missed the session or a subagent: $out"
alive "$P_MAIN" && alive "$P_FIN" && alive "$P_RUN" || fail "--report signalled a process"
ok "--session-dir covers the session and its subagents; --finished-only only finished ones"

# ---- 5. hook: SubagentStop and SessionEnd run the sweep; failure never blocks ----
NOOP="$TMP/noop-sweep.sh"; printf '#!/bin/bash\nexit 0\n' >"$NOOP"
F_H=$(task_file "$SESS" bhook001); P_H=$(start_holder "$F_H"); map "$F_H" "$P_H"
write_transcript "$SDIR/subagents/agent-a7777777.jsonl" "bg:bhook001:$F_H"
payload=$(printf '{"session_id":"%s","hook_event_name":"SubagentStop","agent_id":"a7777777","transcript_path":"%s"}' "$SESS" "$PROJECTS/proj/$SESS.jsonl")
hook_out=$(printf '%s' "$payload" | DEV_SERVER_SWEEP_SH=$NOOP LEFTOVER_TASK_SWEEP_LSOF=$STUB bash "$HOOK" --stop); rc=$?
sleep 0.3
[[ $rc -eq 0 && $hook_out == '{}' ]] || fail "SubagentStop hook exited $rc output=$hook_out"
alive "$P_H" && fail "SubagentStop hook did not stop the ending subagent's background task"
alive "$P_MAIN" || fail "SubagentStop hook stopped the session's own task"
alive "$P_RUN" || fail "SubagentStop hook stopped another subagent's task"
payload=$(printf '{"session_id":"%s","hook_event_name":"SessionEnd","transcript_path":"%s"}' "$SESS" "$PROJECTS/proj/$SESS.jsonl")
hook_out=$(printf '%s' "$payload" | DEV_SERVER_SWEEP_SH=$NOOP LEFTOVER_TASK_SWEEP_LSOF=$STUB bash "$HOOK" --stop); rc=$?
sleep 0.3
[[ $rc -eq 0 && $hook_out == '{}' ]] || fail "SessionEnd hook exited $rc output=$hook_out"
alive "$P_MAIN" && fail "SessionEnd hook did not stop the session's own task"
alive "$P_RUN" && fail "SessionEnd hook did not stop a subagent's task"
alive "$P_QUOTE" || fail "SessionEnd hook stopped a process named only by a quoted reply"
alive "$P_OTHER" || fail "SessionEnd hook stopped another session's task"
payload=$(printf '{"session_id":"..","hook_event_name":"SessionEnd","transcript_path":"%s"}' "$PROJECTS/proj/$SESS.jsonl")
F_DOT=$(task_file "$SESS" bdot0001); P_DOT=$(start_holder "$F_DOT"); map "$F_DOT" "$P_DOT"
write_transcript "$SDIR/subagents/agent-a8888888.jsonl" "bg:bdot0001:$F_DOT"
printf '%s' "$payload" | DEV_SERVER_SWEEP_SH=$NOOP LEFTOVER_TASK_SWEEP_LSOF=$STUB bash "$HOOK" --stop >/dev/null
alive "$P_DOT" || fail "a session id of .. built a path and stopped a task"
FAILING="$TMP/failing-sweep.sh"; printf '#!/bin/bash\nexit 9\n' >"$FAILING"
payload=$(printf '{"session_id":"%s","hook_event_name":"SubagentStop","agent_id":"a8888888","transcript_path":"%s"}' "$SESS" "$PROJECTS/proj/$SESS.jsonl")
hook_out=$(printf '%s' "$payload" | DEV_SERVER_SWEEP_SH=$NOOP LEFTOVER_TASK_SWEEP_SH=$FAILING bash "$HOOK" --stop); rc=$?
[[ $rc -eq 0 && $hook_out == '{}' ]] || fail "a failing leftover sweep blocked the hook ($rc $hook_out)"
hook_out=$(printf '%s' "$payload" | DEV_SERVER_SWEEP_SH=$NOOP LEFTOVER_TASK_SWEEP_LSOF=$STUB STUB_LSOF_FAIL=1 bash "$HOOK" --stop); rc=$?
[[ $rc -eq 0 && $hook_out == '{}' ]] && alive "$P_DOT" || fail "an lsof failure in the hook blocked it or signalled ($rc $hook_out)"
ok "SubagentStop stops that subagent's tasks, SessionEnd the session's; failures print {} and exit 0"

# ---- 6. real lsof: the holder a real background shell leaves is found -----------
REAL_LSOF=""
for c in /usr/sbin/lsof /usr/bin/lsof /bin/lsof; do [[ -x $c ]] && { REAL_LSOF=$c; break; }; done
if [[ -z $REAL_LSOF ]]; then
  printf 'SKIP: no lsof installed; the real-lsof case did not run\n'
else
  F_R=$(task_file "$SESS" breal001)
  : >"$F_R"
  /bin/bash -c 'sleep 300; echo done' >>"$F_R" 2>&1 &
  P_R=$!; printf '%s\n' "$P_R" >>"$PIDS"
  sleep 0.3
  C_R=$(pgrep -P "$P_R" 2>/dev/null | head -n 1)
  [[ -n $C_R ]] && printf '%s\n' "$C_R" >>"$PIDS"
  tail -f "$F_R" >/dev/null 2>&1 & P_T=$!; printf '%s\n' "$P_T" >>"$PIDS"
  sleep 0.2
  AGENT_R="$SDIR/subagents/agent-a9999999.jsonl"
  write_transcript "$AGENT_R" "bg:breal001:$F_R"
  out=$(/bin/bash "$SWEEP" --stop --agent-transcript "$AGENT_R" --json); rc=$?
  sleep 0.3
  [[ $rc -eq 0 ]] || fail "real lsof sweep exited $rc: $out"
  alive "$P_R" && fail "real lsof: the background shell is still running"
  [[ -n $C_R ]] && alive "$C_R" && fail "real lsof: the shell's child is still running"
  alive "$P_T" || fail "real lsof: a tail reading the output file was stopped"
  ok "real lsof: the background shell and its child are stopped; a tail reading it is not"
fi

if [[ $FAIL -ne 0 ]]; then
  echo "leftover-task-sweep tests FAILED" >&2
  exit 1
fi
echo "all leftover-task-sweep tests passed"
