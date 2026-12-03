#!/usr/bin/env python3
"""Sweep stray throwaway Postgres servers started for agent tests.

A process is eligible to stop only when every one of these is true:

- its data directory resolves under a Claude scratchpad or an agent worktree
- that directory is one of these test databases (marker, registry, or a
  known test-directory name) and is not a system or Homebrew location
- it has no client backends
- its owning session is gone

``--session ID`` is the session-end case: stop only the test databases that
session started when their owner is already gone. A live wrapper is never
stopped, and an unknown owner is left running. Every other server is left
alone. ``--report`` and ``--classify`` never stop anything. A failure to
list processes stops nothing.
"""

import argparse
import datetime
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import time
from pathlib import Path


DENY_ROOTS = (
    "/opt",
    "/usr",
    "/Library",
    "/Applications",
    "/var/lib",
    "/System",
    "/bin",
    "/sbin",
    "/home/linuxbrew",
    "/private/opt",
    "/private/var/lib",
)
SESSION_RE = re.compile(r"[A-Za-z0-9_.:-]{1,128}")
PATH_SESSION_RE = re.compile(r"[A-Za-z0-9_-]{8,128}")
AGENT_RE = re.compile(r"agent-[0-9a-fA-F]{8,128}")
CLAUDE_TMP_RE = re.compile(r"claude-[0-9]+")
MAX_PROCESSES = 5000


def registry_path():
    override = os.environ.get("THROWAWAY_PG_REGISTRY")
    if override:
        return Path(override)
    home = os.environ.get("HOME")
    if not home:
        return None
    return Path(home) / ".claude" / "throwaway-pg" / "servers.jsonl"


def load_registry():
    path = registry_path()
    rows = []
    if path is None or not path.is_file():
        return rows
    try:
        text = path.read_text(encoding="utf-8")
    except OSError:
        return rows
    if len(text) > 1024 * 1024:
        return rows
    for line in text.splitlines():
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if isinstance(row, dict) and isinstance(row.get("data_dir"), str):
            rows.append(row)
    return rows


def canonical(path):
    if not isinstance(path, str) or not path.startswith("/") or "\x00" in path:
        return None
    candidate = Path(path)
    try:
        if candidate.exists():
            return str(candidate.resolve(strict=True))
    except OSError:
        return None
    return os.path.normpath(path)


def is_denied(path):
    for root in DENY_ROOTS:
        if path == root or path.startswith(root + "/"):
            return True
    return False


def is_allowed(path):
    """True only for a Claude scratchpad or an agent worktree."""
    if is_denied(path):
        return False
    parts = Path(path).parts
    scratch = False
    worktree = False
    for index, part in enumerate(parts):
        if part == "scratchpad" and any(CLAUDE_TMP_RE.fullmatch(older) for older in parts[:index]):
            scratch = True
        if part == ".claude" and index + 1 < len(parts) and parts[index + 1] == "scratch":
            scratch = True
        if (part == ".claude" and index + 2 < len(parts) and parts[index + 1] == "worktrees"
                and AGENT_RE.fullmatch(parts[index + 2])):
            worktree = True
    return scratch or worktree


def read_marker(data_dir):
    path = Path(data_dir) / "throwaway-pg.marker"
    try:
        info = path.lstat()
    except OSError:
        return {}
    if not path.is_file() or path.is_symlink() or info.st_size > 8192:
        return {}
    try:
        doc = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return doc if isinstance(doc, dict) else {}


def is_test_database(path, marker, registered):
    if marker or registered:
        return True
    for part in Path(path).parts:
        if part.startswith("pgdata-") or part == ".pgdata-local" or part == "pg17" or part.startswith("hqpg."):
            return True
    return False


def session_from_path(path):
    """Session id is the directory immediately before ``scratchpad``.

    On macOS that path is ``/private/tmp/claude-<uid>/<project>/<uuid>/scratchpad``.
    The project slug is the directory after ``claude-<uid>`` and is not a session.
    """
    parts = Path(path).parts
    for index, part in enumerate(parts):
        if part != "scratchpad" or index == 0:
            continue
        candidate = parts[index - 1]
        if PATH_SESSION_RE.fullmatch(candidate):
            return candidate
    return ""


def worktree_agent(path):
    parts = Path(path).parts
    for index, part in enumerate(parts):
        if part == "worktrees" and index > 0 and parts[index - 1] == ".claude" and index + 1 < len(parts):
            name = parts[index + 1]
            if AGENT_RE.fullmatch(name):
                return name
    return ""


def _processes_from_fixture(raw):
    if len(raw) > 1024 * 1024:
        raise ValueError("process_list_truncated")
    data = json.loads(raw)
    if not isinstance(data, list) or len(data) > MAX_PROCESSES:
        raise ValueError("process_list_unavailable")
    rows = []
    for item in data:
        if not isinstance(item, dict):
            raise ValueError("process_list_unavailable")
        pid, ppid = item.get("pid"), item.get("ppid", 1)
        args = item.get("args", "")
        if type(pid) is not int or type(ppid) is not int or not isinstance(args, str):
            raise ValueError("process_list_unavailable")
        row = {"pid": pid, "ppid": ppid, "args": args}
        for key in ("clients", "owner", "age_s", "session_id", "started_at"):
            if key in item:
                row[key] = item[key]
        rows.append(row)
    return rows, True


def _processes_from_proc():
    """NUL-delimited /proc argv, so a data directory with spaces stays one argument."""
    rows = []
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        try:
            raw = Path("/proc", entry, "cmdline").read_bytes()
            stat = Path("/proc", entry, "stat").read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if not raw:
            continue
        end = stat.rfind(")")
        fields = stat[end + 2:].split() if end >= 0 else []
        if len(fields) < 2 or not fields[1].isdigit():
            continue
        argv = [part.decode("utf-8", "replace") for part in raw.split(b"\x00") if part]
        if not argv:
            continue
        rows.append({"pid": pid, "ppid": int(fields[1]), "args": args_from_argv(argv)})
        if len(rows) > MAX_PROCESSES:
            raise ValueError("process_list_truncated")
    return rows


def _processes_from_ps():
    proc = subprocess.run(["ps", "-ax", "-o", "pid=,ppid=,command="],
                          capture_output=True, text=True, timeout=10, check=False)
    if proc.returncode != 0:
        raise ValueError("process_list_unavailable")
    text = proc.stdout
    if len(text) > 8 * 1024 * 1024:
        raise ValueError("process_list_truncated")
    rows = []
    for line in text.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) < 3 or not parts[0].isdigit() or not parts[1].isdigit():
            continue
        rows.append({"pid": int(parts[0]), "ppid": int(parts[1]), "args": parts[2]})
        if len(rows) > MAX_PROCESSES:
            raise ValueError("process_list_truncated")
    return rows


def list_processes():
    raw = os.environ.get("DEV_SERVER_SWEEP_PROCESSES_JSON")
    if raw is not None:
        return _processes_from_fixture(raw)
    if Path("/proc").is_dir():
        return _processes_from_proc(), False
    return _processes_from_ps(), False


def args_from_argv(argv):
    """Join argv for later parsing. A one-element Postgres process title stays raw.

    Postgres rewrites a child into one string such as
    ``postgres: user db host(port) idle``. ``shlex.join`` would quote that
    string, and ``startswith("postgres:")`` would then miss every client.
    """
    if len(argv) == 1:
        return argv[0].strip()
    return shlex.join(argv)


def _server_flag(token):
    """True for a postgres option, not a path fragment that starts with ``-``."""
    if not isinstance(token, str) or len(token) < 2 or not token.startswith("-"):
        return False
    if "/" in token or token.startswith("-D"):
        return False
    if token.startswith("--"):
        return len(token) > 2
    return token[1].isalpha()


def data_dir_from_args(args):
    if not isinstance(args, str) or args.startswith("postgres:"):
        return None
    try:
        tokens = shlex.split(args)
    except ValueError:
        tokens = args.split()
    if not tokens:
        return None
    base = os.path.basename(tokens[0])
    if base != "postgres":
        return None
    for index, token in enumerate(tokens):
        if token == "-D" and index + 1 < len(tokens):
            # A space-joined ps line splits an unquoted path. The following
            # token must be a real server flag. A path piece, including one
            # that starts with "-", must not authorize a stop.
            if index + 2 < len(tokens) and not _server_flag(tokens[index + 2]):
                return None
            return tokens[index + 1]
        if token.startswith("-D") and len(token) > 2:
            if index + 1 < len(tokens) and not _server_flag(tokens[index + 1]):
                return None
            return token[2:]
    return None


def token_present(token, processes, skip_pids):
    """True when some other process's command line names this session.

    The server's own ``-D`` path often contains the session id. That is not
    evidence the session is still running.
    """
    if not isinstance(token, str) or len(token) < 8:
        return False
    pattern = re.compile(r"(?<![A-Za-z0-9_-])" + re.escape(token) + r"(?![A-Za-z0-9_-])")
    for item in processes:
        if item.get("pid") in skip_pids:
            continue
        args = item.get("args") or ""
        # Another throwaway server's -D path often contains the same session
        # id. That path is not a live owner.
        if args.startswith("postgres:") or data_dir_from_args(args) is not None:
            continue
        if pattern.search(args):
            return True
    return False


def pid_alive(pid):
    if type(pid) is not int or pid <= 1:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    return True


def as_int(value):
    return value if type(value) is int else None


def owner_status(session_id, wrapper_pid, launcher_pid, agent_name, processes, fixture_owner, fixture, skip_pids):
    if fixture and fixture_owner in ("alive", "gone", "unknown"):
        return fixture_owner
    have_identity = bool(session_id) or bool(agent_name) or (
        type(wrapper_pid) is int and wrapper_pid > 1) or (type(launcher_pid) is int and launcher_pid > 1)
    if not have_identity:
        return "unknown"
    if pid_alive(wrapper_pid) or pid_alive(launcher_pid):
        return "alive"
    if token_present(session_id, processes, skip_pids) or token_present(agent_name, processes, skip_pids):
        return "alive"
    if session_id:
        heartbeat = Path("/tmp") / ("claude-heartbeat-" + session_id)
        try:
            if heartbeat.is_file() and time.time() - heartbeat.stat().st_mtime < 1800:
                return "alive"
        except OSError:
            pass
    return "gone"


_INFRA_PREFIXES = (
    "checkpointer",
    "background writer",
    "walwriter",
    "wal writer",
    "wal receiver",
    "walsender",
    "autovacuum launcher",
    "autovacuum worker",
    "logical replication launcher",
    "logical replication worker",
    "archiver",
    "stats collector",
    "logger",
    "startup",
    "io worker",
    "slotsync worker",
)


def client_backend(args):
    """True for a client backend, False for a server worker, None if uncertain."""
    if not isinstance(args, str) or not args.startswith("postgres:"):
        return None
    rest = args[len("postgres:"):].strip()
    if not rest:
        return None
    for name in _INFRA_PREFIXES:
        if rest == name or rest.startswith(name + " "):
            return False
    if len(rest.split()) >= 3:
        return True
    return None


def client_count(postmaster, processes, fixture):
    if fixture and "clients" in postmaster:
        clients = postmaster.get("clients")
        if type(clients) is int and clients >= 0:
            return clients
        return None
    count = 0
    uncertain = False
    for item in processes:
        if item.get("ppid") != postmaster["pid"]:
            continue
        args = str(item.get("args", ""))
        if not args.startswith("postgres:"):
            continue
        kind = client_backend(args)
        if kind is None:
            uncertain = True
        elif kind:
            count += 1
    if uncertain:
        return None
    return count


def registered_row(data_dir, registry):
    for row in registry:
        recorded = canonical(row.get("data_dir"))
        if recorded == data_dir:
            return row
    return None


def real_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def age_seconds(row, now, fixture):
    if fixture and real_number(row.get("age_s")):
        return float(row["age_s"])
    started = row.get("started_at")
    if not isinstance(started, str):
        return None
    try:
        stamp = datetime.datetime.fromisoformat(started.replace("Z", "+00:00"))
    except ValueError:
        return None
    if stamp.tzinfo is None:
        stamp = stamp.replace(tzinfo=datetime.timezone.utc)
    return now - stamp.timestamp()


def classify(processes, fixture, now):
    registry = load_registry()
    servers = []
    for item in processes:
        data_arg = data_dir_from_args(item.get("args", ""))
        if data_arg is None:
            continue
        data_dir = canonical(data_arg)
        if data_dir is None:
            servers.append({"pid": item["pid"], "data_dir": data_arg, "action": "leave",
                            "reason": "datadir_unresolved", "test_database": False})
            continue
        allowed = is_allowed(data_dir)
        marker = read_marker(data_dir) if allowed else {}
        recorded = registered_row(data_dir, registry) if allowed else None
        test_database = is_test_database(data_dir, marker, recorded is not None) if allowed else False
        session_id = ""
        wrapper_pid = launcher_pid = None
        started_at = None
        if isinstance(marker.get("session_id"), str) and SESSION_RE.fullmatch(marker["session_id"]):
            session_id = marker["session_id"]
        elif recorded and isinstance(recorded.get("session_id"), str) and SESSION_RE.fullmatch(recorded["session_id"]):
            session_id = recorded["session_id"]
        elif fixture and isinstance(item.get("session_id"), str) and SESSION_RE.fullmatch(item["session_id"]):
            session_id = item["session_id"]
        else:
            session_id = session_from_path(data_dir)
        for source in (marker, recorded or {}):
            if wrapper_pid is None:
                wrapper_pid = as_int(source.get("wrapper_pid"))
            if launcher_pid is None:
                launcher_pid = as_int(source.get("launcher_pid"))
            if started_at is None and isinstance(source.get("started_at"), str):
                started_at = source["started_at"]
        if started_at is None and fixture and isinstance(item.get("started_at"), str):
            started_at = item["started_at"]
        agent = worktree_agent(data_dir)
        skip = {item["pid"]}
        for other in processes:
            if other.get("ppid") == item["pid"]:
                skip.add(other["pid"])
        owner = owner_status(session_id, wrapper_pid, launcher_pid, agent, processes,
                             item.get("owner"), fixture, skip)
        clients = client_count(item, processes, fixture)
        servers.append({
            "pid": item["pid"],
            "ppid": item.get("ppid"),
            "data_dir": data_dir,
            "allowed": allowed,
            "test_database": test_database,
            "session_id": session_id,
            "owner": owner,
            "clients": clients,
            "started_at": started_at,
            "age_s": age_seconds({"started_at": started_at, "age_s": item.get("age_s")}, now, fixture),
            "agent": agent,
        })
    return servers


def decide(server, session_filter):
    if not server.get("allowed"):
        return "leave", "outside_roots"
    if not server.get("test_database"):
        return "leave", "not_test_database"
    clients = server.get("clients")
    if type(clients) is not int:
        return "report", "clients_unknown"
    if clients > 0:
        return "report", "has_clients"
    if session_filter:
        if server.get("session_id") != session_filter:
            return "report", "other_session"
        # A live wrapper still owns the database, including a sibling whose
        # path was misread as this session. Unknown ownership is not evidence
        # the server was abandoned.
        if server.get("owner") == "alive":
            return "report", "owner_alive"
        if server.get("owner") != "gone":
            return "report", "owner_unknown"
        return "stop", "session_ending"
    if server.get("owner") == "alive":
        return "report", "owner_alive"
    if server.get("owner") != "gone":
        return "report", "owner_unknown"
    return "stop", "ownerless_no_clients"


def still_this_server(pid, data_dir):
    cmdline = Path("/proc") / str(pid) / "cmdline"
    try:
        raw = cmdline.read_bytes()
    except OSError:
        return False
    argv = [part.decode("utf-8", "replace") for part in raw.split(b"\x00") if part]
    for index, token in enumerate(argv):
        if token == "-D" and index + 1 < len(argv) and argv[index + 1] == data_dir:
            return True
        if token == "-D" + data_dir:
            return True
    return False


def stop_server(server):
    data_dir = canonical(server.get("data_dir"))
    if not data_dir or not is_allowed(data_dir):
        return False
    marker = read_marker(data_dir)
    recorded = registered_row(data_dir, load_registry())
    if not is_test_database(data_dir, marker, recorded is not None):
        return False
    pg_ctl = os.environ.get("THROWAWAY_PG_CTL", "pg_ctl")
    try:
        proc = subprocess.run([pg_ctl, "stop", "-m", "fast", "-D", data_dir, "-w", "-t", "3"],
                              capture_output=True, text=True, timeout=4, check=False)
        if proc.returncode == 0:
            return True
    except (OSError, subprocess.TimeoutExpired):
        pass
    pid = server.get("pid")
    if type(pid) is not int or pid <= 1 or not still_this_server(pid, data_dir):
        return False
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        return False
    for _ in range(20):
        if not pid_alive(pid):
            return True
        time.sleep(0.1)
    if still_this_server(pid, data_dir):
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            return False
        return not pid_alive(pid)
    return False


def public_row(server, action, reason, stopped=False):
    row = {
        "pid": server.get("pid"),
        "data_dir": server.get("data_dir"),
        "session_id": server.get("session_id") or "",
        "clients": server.get("clients"),
        "owner": server.get("owner"),
        "test_database": bool(server.get("test_database")),
        "action": action,
        "reason": reason,
    }
    if server.get("age_s") is not None:
        row["age_s"] = server["age_s"]
    if stopped:
        row["stopped"] = True
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--stop", action="store_true", help="stop eligible ownerless test databases")
    mode.add_argument("--report", action="store_true", help="list strays and stop nothing")
    mode.add_argument("--classify", action="store_true", help="JSON decisions, stop nothing")
    parser.add_argument("--json", action="store_true", help="print JSON on stdout")
    parser.add_argument("--session", default="", help="session that is ending; only its test databases are eligible")
    parser.add_argument("--older-than", type=int, default=None, help="report mode: omit servers younger than this many seconds")
    args = parser.parse_args()
    if args.older_than is not None and args.older_than < 0:
        parser.error("--older-than must be nonnegative")
    if args.session and not SESSION_RE.fullmatch(args.session):
        parser.error("--session must be a single token")
    if not (args.stop or args.report or args.classify):
        parser.error("choose one of --stop, --report, or --classify")
    stopping = bool(args.stop)
    classify_only = bool(args.classify)
    as_json = bool(args.json or args.classify)
    now = time.time()
    try:
        processes, fixture = list_processes()
        servers = classify(processes, fixture, now)
        error = None
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        message = str(exc)
        if message not in ("process_list_unavailable", "process_list_truncated"):
            message = "process_list_unavailable"
        payload = {"ok": False, "error": message, "servers": []}
        if as_json:
            print(json.dumps(payload))
        else:
            print("dev-server-sweep: " + message, file=sys.stderr)
        return 0

    session_filter = args.session if stopping and not classify_only else ""
    # Stay inside the 10s hook budget. A server not attempted this pass stays
    # up; the next session end or workspace sweep retries it.
    deadline = time.time() + 8 if stopping and not classify_only else None
    output = []
    for server in servers:
        action, reason = decide(server, session_filter)
        # report/classify keep action "stop" so a caller can see the pids an
        # ownerless stray sweep would stop, and they never signal a process.
        performed = False
        if stopping and not classify_only and action == "stop":
            if deadline is not None and time.time() >= deadline:
                action, reason = "report", "deferred"
            else:
                performed = stop_server(server)
                if not performed:
                    action, reason = "report", "stop_failed"
        if args.report and args.older_than is not None:
            age = server.get("age_s")
            stray = action == "stop" and real_number(age) and age > args.older_than
            if not stray:
                continue
        output.append(public_row(server, action, reason, stopped=performed))

    if as_json:
        print(json.dumps({"ok": True, "servers": output}))
    else:
        for row in output:
            print("\t".join([row["action"], str(row["pid"]), row["reason"], row["data_dir"] or ""]))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(130)
