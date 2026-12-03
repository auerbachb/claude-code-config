#!/usr/bin/env bash
# leftover-task-sweep.sh — stop the background Bash tasks an agent left running (issue #2278).
# catalog: utilities — List or stop the processes still holding a background Bash task's output file, for tasks a transcript proves that agent or session started; evidence only, never by name or age
#
# A background Bash call's harness reply names its output file
# (<tmp>/claude-<uid>/<project>/<session>/tasks/<id>.output). A process that
# still holds that file open is the task's leftover: the wrapper shell and
# what it ran. A wait loop a subagent started keeps running after the
# subagent ends; this finds it from the subagent's own transcript.
#
# Usage:
#   leftover-task-sweep.sh --stop   --agent-transcript PATH [--json]
#   leftover-task-sweep.sh --stop   --session-dir DIR [--json]
#   leftover-task-sweep.sh --report --session-dir DIR --finished-only [--json]
#
# --agent-transcript  <projects>/<project>/<session>/subagents/agent-<id>.jsonl
#                     (repeatable). SubagentStop passes the ending agent's.
# --session-dir       <projects>/<project>/<session>: the session transcript
#                     (<session>.jsonl beside it) and every subagent transcript.
# --finished-only     with --session-dir: subagents whose meta.json says
#                     finished, and not the session's own transcript.
# --stop sends SIGTERM, waits up to 2s, then SIGKILL only to a process that
# still holds one of those files. --report signals nothing.
#
# Only a tool_result of a run_in_background Bash call in the same transcript
# counts, its id must match the file name, and the file must sit in that
# session's tasks directory. A transcript outside <config>/projects is refused.
# Pid 1 or lower, this process, its ancestors and other users' processes are
# never signalled.
#
# Exit: 0 done (JSON "tasks" lists what was found), 2 usage, 3 an input could
# not be read (transcript, lsof, ps) and nothing was signalled.
#
# Tests: LEFTOVER_TASK_SWEEP_LSOF replaces lsof; LEFTOVER_TASK_SWEEP_PROJECTS_ROOT
# replaces <config>/projects; LEFTOVER_TASK_SWEEP_TASK_ROOT replaces the
# claude-<uid> check for the output file.

set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$DIR/lib/leftover_task_sweep.py" "$@"
