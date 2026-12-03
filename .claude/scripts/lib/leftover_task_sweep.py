#!/usr/bin/env python3
"""Find, and optionally stop, background Bash tasks an agent left running.

Evidence only. A background Bash call gets a harness reply that names its
output file::

    Command running in background with ID: <id>. Output is being written to:
    <tmp>/claude-<uid>/<project>/<session>/tasks/<id>.output

A process that still holds that file open is that task's leftover: the shell
the harness started and whatever it ran. Nothing is matched by name, age or
command text.

A reply counts only when it is the ``tool_result`` of a ``Bash`` ``tool_use``
with ``run_in_background: true`` in the same transcript, it starts with that
sentence, the id matches the file name, and the file sits in the ``tasks``
directory of the transcript's own session. Text that merely quotes such a
reply (a transcript printed by another tool call) is never evidence.

A transcript outside ``<config>/projects`` is refused. Pid 1 or lower, this
process, its ancestors and another user's processes are never signalled.
Anything that cannot be read (a transcript, ``lsof``, ``ps``) exits 3 and
signals nothing.
"""

import argparse
import json
import os
import re
import signal
import stat
import subprocess
import sys
import time
from pathlib import Path


REPLY_RE = re.compile(
    r"\ACommand running in background with ID: ([A-Za-z0-9]{4,64})\. "
    r"Output is being written to: (/[^\n]*?/tasks/([A-Za-z0-9]{4,64})\.output)\.(?:\s|\Z)"
)
AGENT_FILE_RE = re.compile(r"agent-([A-Za-z0-9]{4,64})\.jsonl")
SESSION_RE = re.compile(r"[A-Za-z0-9_.-]{4,128}")
CLAUDE_TMP_RE = re.compile(r"claude-[0-9]+")
MAX_TRANSCRIPT_BYTES = 256 * 1024 * 1024
MAX_FILES = 2000


class Unreadable(Exception):
    """An input could not be read. Nothing is signalled."""


def projects_root():
    override = os.environ.get("LEFTOVER_TASK_SWEEP_PROJECTS_ROOT")
    if override:
        return Path(override).resolve()
    config = os.environ.get("CLAUDE_CONFIG_DIR")
    if not config:
        home = os.environ.get("HOME")
        if not home:
            raise Unreadable("no_home")
        config = os.path.join(home, ".claude")
    return (Path(config) / "projects").resolve()


def under(path, root):
    try:
        Path(path).relative_to(root)
    except ValueError:
        return False
    return True


def task_file_allowed(path, session):
    """The output file must be <...>/claude-<uid>/.../<session>/tasks/<id>.output."""
    parts = Path(path).parts
    if len(parts) < 4 or parts[-2] != "tasks" or parts[-3] != session:
        return False
    # A symlinked tasks directory or session directory must still resolve
    # to this session's tasks directory.
    real = Path(os.path.realpath(path)).parts
    if len(real) < 4 or real[-2] != "tasks" or real[-3] != session or real[-1] != parts[-1]:
        return False
    override = os.environ.get("LEFTOVER_TASK_SWEEP_TASK_ROOT")
    if override:
        return under(os.path.realpath(path), Path(override).resolve())
    return any(CLAUDE_TMP_RE.fullmatch(part) for part in parts[:-3])


def session_of(transcript):
    """Session id from the transcript path.

    ``<projects>/<project>/<session>.jsonl`` for the session itself, and
    ``<projects>/<project>/<session>/subagents/agent-<id>.jsonl`` for a subagent.
    """
    path = Path(transcript)
    if path.parent.name == "subagents":
        session = path.parent.parent.name
    else:
        session = path.stem
    return session if SESSION_RE.fullmatch(session) else ""


def agent_of(transcript):
    match = AGENT_FILE_RE.fullmatch(Path(transcript).name)
    return "agent-" + match.group(1) if match else "session"


def result_text(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        for block in content:
            if isinstance(block, dict) and block.get("type") == "text" and isinstance(block.get("text"), str):
                return block["text"]
    return ""


def tasks_from_transcript(transcript):
    """Background Bash tasks this transcript started, as (task_id, output_file)."""
    path = Path(transcript)
    try:
        resolved = path.resolve(strict=True)
    except OSError as exc:
        raise Unreadable("transcript_unreadable") from exc
    if not under(resolved, projects_root()) or resolved.suffix != ".jsonl":
        raise Unreadable("transcript_outside_projects")
    session = session_of(resolved)
    if not session:
        raise Unreadable("transcript_session_unknown")
    try:
        if resolved.stat().st_size > MAX_TRANSCRIPT_BYTES:
            raise Unreadable("transcript_too_large")
        handle = resolved.open("r", encoding="utf-8", errors="replace")
    except OSError as exc:
        raise Unreadable("transcript_unreadable") from exc
    background_uses = set()
    found = []
    seen = set()
    with handle:
        for line in handle:
            try:
                doc = json.loads(line)
            except ValueError:
                continue
            message = doc.get("message") if isinstance(doc, dict) else None
            content = message.get("content") if isinstance(message, dict) else None
            if not isinstance(content, list):
                continue
            for block in content:
                if not isinstance(block, dict):
                    continue
                if block.get("type") == "tool_use" and block.get("name") == "Bash":
                    tool_input = block.get("input")
                    if isinstance(tool_input, dict) and tool_input.get("run_in_background") is True:
                        if isinstance(block.get("id"), str):
                            background_uses.add(block["id"])
                    continue
                if block.get("type") != "tool_result" or block.get("tool_use_id") not in background_uses:
                    continue
                match = REPLY_RE.match(result_text(block.get("content")))
                if not match or match.group(1) != match.group(3):
                    continue
                output = os.path.normpath(match.group(2))
                if not task_file_allowed(output, session) or output in seen:
                    continue
                seen.add(output)
                found.append((match.group(1), output))
    return session, found


def transcripts_for(args):
    """Transcript paths named on the command line."""
    pairs = list(args.agent_transcript)
    if args.session_dir:
        base = Path(args.session_dir)
        if not args.finished_only:
            main = base.with_name(base.name + ".jsonl")
            if main.exists():
                pairs.append(str(main))
        subdir = base / "subagents"
        if subdir.is_dir():
            try:
                names = sorted(os.listdir(subdir))
            except OSError as exc:
                raise Unreadable("session_dir_unreadable") from exc
            for name in names:
                if not AGENT_FILE_RE.fullmatch(name):
                    continue
                if args.finished_only and not finished(subdir / (name[:-len(".jsonl")] + ".meta.json")):
                    continue
                pairs.append(str(subdir / name))
        elif not base.is_dir():
            raise Unreadable("session_dir_unreadable")
    return pairs


def finished(meta_path):
    try:
        doc = json.loads(Path(meta_path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    return isinstance(doc, dict) and doc.get("finished") is True


def plain_file(path):
    """A regular file that is not a symlink and has one link.

    A symlinked or hard-linked output file could name a file other processes
    share (a log), and every holder of that file would look like the task.
    """
    try:
        info = os.lstat(path)
    except OSError:
        return False
    return stat.S_ISREG(info.st_mode) and info.st_nlink == 1


def lsof_holders(files):
    """{output_file: set(pid)} for the files some process holds open for writing.

    The task's shell and what it ran write the file. A reader (a tail, a
    Monitor, an editor) holds it read-only and is never a holder here.
    """
    holders = {}
    existing = [path for path in files if plain_file(path)]
    if not existing:
        return holders
    lsof = os.environ.get("LEFTOVER_TASK_SWEEP_LSOF")
    if not lsof:
        for candidate in ("/usr/sbin/lsof", "/usr/bin/lsof", "/bin/lsof"):
            if os.access(candidate, os.X_OK):
                lsof = candidate
                break
    if not lsof:
        raise Unreadable("lsof_missing")
    try:
        proc = subprocess.run([lsof, "-w", "-F", "pan", "--"] + existing,
                              capture_output=True, text=True, timeout=6, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Unreadable("lsof_failed") from exc
    # lsof exits 1 when some named file is not open anywhere. That is normal
    # here; with anything on stderr (a missing file, a usage error), or any
    # other status, the read failed.
    if proc.returncode not in (0, 1) or (proc.returncode == 1 and proc.stderr.strip()):
        raise Unreadable("lsof_failed")
    # lsof may print a file under its resolved name (/private/tmp for /tmp).
    wanted = {}
    for path in existing:
        wanted[path] = path
        wanted.setdefault(os.path.realpath(path), path)
    pid = None
    access = ""
    for line in proc.stdout.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            pid = int(line[1:])
            access = ""
        elif line.startswith("f"):
            access = ""
        elif line.startswith("a"):
            access = line[1:].strip()
        elif line.startswith("n") and pid is not None:
            if access not in ("w", "u"):
                continue
            name = wanted.get(os.path.normpath(line[1:]))
            if name is not None:
                holders.setdefault(name, set()).add(pid)
    return holders


def process_table():
    """{pid: {ppid, uid, command}} from ps. Raises Unreadable on failure."""
    try:
        proc = subprocess.run(["ps", "-ax", "-o", "pid=,ppid=,uid=,command="],
                              capture_output=True, text=True, timeout=6, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Unreadable("process_list_unavailable") from exc
    if proc.returncode != 0:
        raise Unreadable("process_list_unavailable")
    table = {}
    for line in proc.stdout.splitlines():
        parts = line.strip().split(None, 3)
        if len(parts) < 3 or not all(part.isdigit() for part in parts[:3]):
            continue
        table[int(parts[0])] = {"ppid": int(parts[1]), "uid": int(parts[2]),
                                "command": parts[3] if len(parts) > 3 else ""}
    if not table:
        raise Unreadable("process_list_unavailable")
    return table


def protected_pids(table):
    """This process and every ancestor of it."""
    protected = set()
    pid = os.getpid()
    while pid > 1 and pid not in protected:
        protected.add(pid)
        row = table.get(pid)
        if row is None:
            break
        pid = row["ppid"]
    return protected


def signal_pids(pids, signum):
    for pid in pids:
        try:
            os.kill(pid, signum)
        except OSError:
            pass


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--stop", action="store_true", help="stop the processes still holding a task's output file")
    mode.add_argument("--report", action="store_true", help="list them and stop nothing")
    parser.add_argument("--agent-transcript", action="append", default=[], metavar="PATH",
                        help="a subagent transcript (repeatable)")
    parser.add_argument("--session-dir", default="", metavar="DIR",
                        help="<projects>/<project>/<session>: the session transcript and its subagents")
    parser.add_argument("--finished-only", action="store_true",
                        help="with --session-dir: only subagents whose meta.json says finished")
    parser.add_argument("--json", action="store_true", help="print JSON on stdout")
    args = parser.parse_args()
    if not args.agent_transcript and not args.session_dir:
        parser.error("give --agent-transcript or --session-dir")

    def emit(payload, code):
        if args.json:
            print(json.dumps(payload))
        elif not payload.get("ok"):
            print("leftover-task-sweep: " + payload.get("error", "failed"), file=sys.stderr)
        else:
            for row in payload["tasks"]:
                for holder in row["holders"]:
                    print("\t".join([row["action"], str(holder["pid"]), row["agent"], row["output_file"],
                                     holder["command"][:200]]))
        return code

    try:
        rows = []
        for transcript in transcripts_for(args):
            _, tasks = tasks_from_transcript(transcript)
            for task_id, output in tasks:
                rows.append({"task_id": task_id, "output_file": output, "agent": agent_of(transcript),
                             "transcript": transcript})
        rows = rows[:MAX_FILES]
        holders = lsof_holders([row["output_file"] for row in rows])
        table = process_table() if holders else {}
    except Unreadable as exc:
        return emit({"ok": False, "error": str(exc), "tasks": []}, 3)

    uid = os.getuid()
    protected = protected_pids(table) if table else set()
    out = []
    targets = set()
    for row in rows:
        pids = sorted(holders.get(row["output_file"], ()))
        listed = []
        for pid in pids:
            info = table.get(pid)
            if pid <= 1 or pid in protected or info is None or info["uid"] != uid:
                continue
            listed.append({"pid": pid, "command": info["command"]})
        if not listed:
            continue
        row = dict(row, holders=listed, action="stop" if args.stop else "report")
        out.append(row)
        targets.update(item["pid"] for item in listed)

    if args.stop and targets:
        signal_pids(sorted(targets), signal.SIGTERM)
        files = [row["output_file"] for row in out]
        deadline = time.time() + 2.0
        remaining = targets
        still = {}
        while time.time() < deadline:
            time.sleep(0.2)
            try:
                still = lsof_holders(files)
            except Unreadable:
                still = None
                break
            remaining = targets & set().union(*still.values()) if still else set()
            if not remaining:
                break
        if still is not None and remaining:
            # Only a process that still holds one of these files gets SIGKILL.
            signal_pids(sorted(remaining), signal.SIGKILL)
            time.sleep(0.2)
        try:
            after = lsof_holders(files)
            survivors = targets & set().union(*after.values()) if after else set()
        except Unreadable:
            survivors = None
        for row in out:
            for holder in row["holders"]:
                holder["stopped"] = survivors is not None and holder["pid"] not in survivors

    return emit({"ok": True, "tasks": out}, 0)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(130)
