#!/usr/bin/env bash
# with-throwaway-pg.sh — tie a throwaway Postgres to one command (issue #2278).
# catalog: utilities — Start a throwaway Postgres as a child of this command, export DATABASE_URL, and stop and delete it when the command exits, fails, or is killed
#
# The server is a child of this process. It is not started with `pg_ctl start`,
# so it is not reparented to pid 1. A watchdog also stops it when the process
# that launched this wrapper disappears, including when this wrapper is killed
# before its own cleanup can run. Cleanup removes the data directory and the
# registry line on the way out.
#
# Usage:
#   with-throwaway-pg.sh [--scratchpad DIR] [--session ID] -- command [args...]
#
# DIR is the session scratchpad (or $SCRATCHPAD_DIR). The data directory is a
# fresh pgdata-* child of it. The command sees DATABASE_URL, THROWAWAY_PG_DATA,
# THROWAWAY_PG_PID, and THROWAWAY_PG_PORT.
#
# Exit: the command's status, 129/130/143 on HUP/INT/TERM, or 2 on usage.
# THROWAWAY_PG_INITDB, THROWAWAY_PG_SERVER, and THROWAWAY_PG_ISREADY override
# the Postgres binaries. THROWAWAY_PG_REGISTRY overrides the registry file.

set -uo pipefail

INITDB=${THROWAWAY_PG_INITDB:-initdb}
SERVER=${THROWAWAY_PG_SERVER:-postgres}
ISREADY=${THROWAWAY_PG_ISREADY:-pg_isready}
WATCH_INTERVAL=${THROWAWAY_PG_WATCH_INTERVAL:-0.2}
READY_TRIES=${THROWAWAY_PG_READY_TRIES:-100}
# With no locale in the environment (an agent shell), Postgres on macOS exits
# at startup: "postmaster became multithreaded during startup". Give initdb and
# the server a valid one. The wrapped command keeps its own environment.
PG_LOCALE=${LC_ALL:-${LANG:-C}}

SCRATCH=${SCRATCHPAD_DIR:-}
SESSION=${CLAUDE_SESSION_ID:-}
PGDATA=""
PG_PID=""
CMD_PID=""
WATCH_PID=""
RUNTIME=""
WATCH_SCRIPT=""
PIDFILE=""
PWFILE=""
PORT=""
CLEANED=0

usage() {
  sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'
}

die() {
  printf 'with-throwaway-pg: %s\n' "$1" >&2
  exit 2
}

registry_file() {
  if [[ -n ${THROWAWAY_PG_REGISTRY:-} ]]; then
    printf '%s\n' "$THROWAWAY_PG_REGISTRY"
    return 0
  fi
  if [[ -z ${HOME:-} ]]; then
    return 1
  fi
  printf '%s\n' "$HOME/.claude/throwaway-pg/servers.jsonl"
}

registry_add() {
  local line=$1 dir file
  file=$(registry_file) || return 0
  dir=$(dirname "$file")
  mkdir -p "$dir" || return 0
  chmod 700 "$dir" 2>/dev/null || true
  touch "$file"
  chmod 600 "$file" 2>/dev/null || true
  # fcntl is the lock macOS can take. The flock(1) binary is not shipped there.
  python3 - "$file" "$line" <<'PY'
import fcntl, os, sys
path, line = sys.argv[1], sys.argv[2]
fd = os.open(path + ".lock", os.O_RDWR | os.O_CREAT, 0o600)
try:
    fcntl.flock(fd, fcntl.LOCK_EX)
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(line + "\n")
        handle.flush()
        os.fsync(handle.fileno())
finally:
    os.close(fd)
PY
}

registry_remove() {
  local file dir
  file=$(registry_file) || return 0
  [[ -n $PGDATA && -f $file ]] || return 0
  dir=$(dirname "$file")
  python3 - "$file" "$PGDATA" <<'PY'
import fcntl, json, os, sys
path, data = sys.argv[1], sys.argv[2]
fd = os.open(path + ".lock", os.O_RDWR | os.O_CREAT, 0o600)
try:
    fcntl.flock(fd, fcntl.LOCK_EX)
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError:
        sys.exit(0)
    kept = []
    for line in lines:
        try:
            row = json.loads(line)
        except ValueError:
            kept.append(line)
            continue
        if isinstance(row, dict) and row.get("data_dir") == data:
            continue
        kept.append(line)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        for line in kept:
            handle.write(line + "\n")
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(tmp, path)
finally:
    os.close(fd)
PY
}

remove_datadir() {
  [[ -n $PGDATA && -n $SCRATCH ]] || return 0
  local base parent real_data real_scratch
  base=$(basename "$PGDATA")
  parent=$(dirname "$PGDATA")
  [[ $base == pgdata-* && $parent == "$SCRATCH" && -d $PGDATA && ! -L $PGDATA ]] || return 0
  real_scratch=$(cd "$SCRATCH" && pwd -P) || return 0
  real_data=$(cd "$PGDATA" && pwd -P) || return 0
  case "$real_data" in
    "$real_scratch"/*) ;;
    *) return 0 ;;
  esac
  rm -rf -- "$PGDATA"
}

cleanup() {
  [[ $CLEANED == 1 ]] && return 0
  CLEANED=1
  set +e
  if [[ -n $CMD_PID ]]; then
    kill -TERM "$CMD_PID" 2>/dev/null
  fi
  if [[ -n $PG_PID ]] && server_is_ours; then
    kill -INT "$PG_PID" 2>/dev/null
    local _try
    for _try in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$PG_PID" 2>/dev/null || break
      sleep 0.1
    done
    kill -KILL "$PG_PID" 2>/dev/null
    wait "$PG_PID" 2>/dev/null
  fi
  if [[ -n $WATCH_PID ]]; then
    kill -TERM "$WATCH_PID" 2>/dev/null
    wait "$WATCH_PID" 2>/dev/null
  fi
  registry_remove
  remove_datadir
  remove_runtime
}

# The watchdog files live in one pgwatch-* directory. BSD mktemp only
# randomises X's at the end of a template, so a suffix such as .py is a
# fixed name and the next run in this scratchpad fails.
remove_runtime() {
  [[ -n $RUNTIME && -n $SCRATCH ]] || return 0
  local base parent real_run real_scratch
  base=$(basename "$RUNTIME")
  parent=$(dirname "$RUNTIME")
  [[ $base == pgwatch-* && $parent == "$SCRATCH" && -d $RUNTIME && ! -L $RUNTIME ]] || return 0
  real_scratch=$(cd "$SCRATCH" && pwd -P) || return 0
  real_run=$(cd "$RUNTIME" && pwd -P) || return 0
  case "$real_run" in
    "$real_scratch"/*) ;;
    *) return 0 ;;
  esac
  rm -rf -- "$RUNTIME"
}

# Skip the signal when this pid no longer has our -D argument. /proc is
# absent on macOS, and then the saved pid is the only handle we have.
server_is_ours() {
  [[ -n $PG_PID && -n $PGDATA ]] || return 1
  python3 - "$PG_PID" "$PGDATA" <<'PY'
import sys
pid, data = sys.argv[1], sys.argv[2]
try:
    raw = open("/proc/%s/cmdline" % pid, "rb").read()
except OSError:
    sys.exit(0)
argv = [part.decode("utf-8", "replace") for part in raw.split(b"\x00") if part]
for index, token in enumerate(argv):
    if token == "-D" and index + 1 < len(argv) and argv[index + 1] == data:
        sys.exit(0)
    if token == "-D" + data:
        sys.exit(0)
sys.exit(1)
PY
}

trap cleanup EXIT
trap 'cleanup; exit 129' HUP
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# The watchdog has to be running before initdb. A SIGKILL in that window
# otherwise leaves the server behind, because nothing else is watching.
start_data_watchdog() {
  LAUNCHER_PID=$PPID
  REGISTRY=$(registry_file) || die "HOME is unset and THROWAWAY_PG_REGISTRY was not given"
  RUNTIME=$(mktemp -d "$SCRATCH/pgwatch-XXXXXXXX") || exit 1
  chmod 700 "$RUNTIME" || exit 1
  WATCH_SCRIPT=$RUNTIME/watch.py
  PIDFILE=$RUNTIME/server.pid
  PWFILE=$RUNTIME/password
  printf '0\n' >"$PIDFILE"
  : >"$PWFILE"
  chmod 600 "$PWFILE" || exit 1
  cat >"$WATCH_SCRIPT" <<'PY'
import fcntl, json, os, signal, sys, time
launcher, wrapper, server, datadir, registry, scratch, interval, pidfile, runtime = sys.argv[1:]
launcher, wrapper, server = int(launcher), int(wrapper), int(server)
interval = float(interval)

def current_server():
    try:
        text = open(pidfile, encoding="utf-8").read().strip()
        pid = int(text)
    except (OSError, ValueError):
        pid = server
    return pid if pid > 1 else 0

def alive(pid):
    if pid <= 1:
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

def same_server(target):
    try:
        raw = open("/proc/%d/cmdline" % target, "rb").read()
    except OSError:
        return True
    argv = [part.decode("utf-8", "replace") for part in raw.split(b"\x00") if part]
    for index, token in enumerate(argv):
        if token == "-D" and index + 1 < len(argv) and argv[index + 1] == datadir:
            return True
        if token == "-D" + datadir:
            return True
    return False

def stop_server():
    target = current_server()
    if target <= 1 or not same_server(target):
        return
    try:
        os.kill(target, signal.SIGINT)
    except OSError:
        return
    for _ in range(25):
        if not alive(target):
            return
        time.sleep(0.1)
    try:
        os.kill(target, signal.SIGKILL)
    except OSError:
        pass

def remove_tree():
    if alive(wrapper):
        return
    base = os.path.basename(datadir.rstrip("/"))
    if not base.startswith("pgdata-") or os.path.dirname(datadir) != scratch:
        return
    if os.path.islink(datadir) or not os.path.isdir(datadir):
        return
    real_scratch = os.path.realpath(scratch)
    real_data = os.path.realpath(datadir)
    if real_data != real_scratch and not real_data.startswith(real_scratch + os.sep):
        return
    import shutil
    shutil.rmtree(datadir, ignore_errors=True)

def remove_runtime():
    if alive(wrapper) or not runtime:
        return
    base = os.path.basename(runtime.rstrip("/"))
    if not base.startswith("pgwatch-") or os.path.dirname(runtime) != scratch:
        return
    if os.path.islink(runtime) or not os.path.isdir(runtime):
        return
    real_scratch = os.path.realpath(scratch)
    real_run = os.path.realpath(runtime)
    if real_run != real_scratch and not real_run.startswith(real_scratch + os.sep):
        return
    import shutil
    shutil.rmtree(runtime, ignore_errors=True)

def drop_registry():
    if not registry or not os.path.isfile(registry):
        return
    try:
        lock = os.open(registry + ".lock", os.O_RDWR | os.O_CREAT, 0o600)
    except OSError:
        return
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            lines = open(registry, encoding="utf-8").read().splitlines()
        except OSError:
            return
        kept = []
        for line in lines:
            try:
                row = json.loads(line)
            except ValueError:
                kept.append(line)
                continue
            if isinstance(row, dict) and row.get("data_dir") == datadir:
                continue
            kept.append(line)
        tmp = registry + ".tmp"
        with open(tmp, "w", encoding="utf-8") as handle:
            for line in kept:
                handle.write(line + "\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp, registry)
    except OSError:
        pass
    finally:
        os.close(lock)

while alive(wrapper):
    if launcher > 1 and not alive(launcher):
        try:
            os.kill(wrapper, signal.SIGTERM)
        except OSError:
            break
        for _ in range(30):
            if not alive(wrapper):
                break
            time.sleep(0.1)
        if alive(current_server()):
            stop_server()
        remove_tree()
        drop_registry()
        remove_runtime()
        sys.exit(0)
    time.sleep(interval)
if alive(current_server()):
    stop_server()
remove_tree()
drop_registry()
remove_runtime()
PY
  [[ -s $WATCH_SCRIPT ]] || exit 1
  # setsid detaches the watchdog into its own session. macOS often has no setsid
  # binary; nohup is the same watchdog, and it survives SIGHUP when the wrapper
  # is killed before its own cleanup can run.
  start_watchdog() {
    if command -v setsid >/dev/null 2>&1; then
      exec setsid "$@"
    fi
    exec nohup "$@"
  }
  start_watchdog python3 "$WATCH_SCRIPT" "$LAUNCHER_PID" "$$" "0" "$PGDATA" "$REGISTRY" "$SCRATCH" "$WATCH_INTERVAL" "$PIDFILE" "$RUNTIME" \
    >/dev/null 2>&1 &
  WATCH_PID=$!
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scratchpad)
      [[ $# -ge 2 ]] || die "--scratchpad needs a directory"
      SCRATCH=$2
      shift 2
      ;;
    --session)
      [[ $# -ge 2 ]] || die "--session needs an id"
      SESSION=$2
      shift 2
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    *)
      die "unknown argument: $1"
      ;;
  esac
done

[[ $# -ge 1 ]] || die "missing command (use -- before the command)"
[[ -n $SCRATCH ]] || die "pass --scratchpad or set SCRATCHPAD_DIR"
[[ $SCRATCH == /* ]] || die "scratchpad must be an absolute path"
[[ -d $SCRATCH && ! -L $SCRATCH ]] || die "scratchpad must be a real directory"
if [[ -n $SESSION && ! $SESSION =~ ^[A-Za-z0-9_.:-]{1,128}$ ]]; then
  die "session id must be a single token"
fi

PGDATA=$(mktemp -d "$SCRATCH/pgdata-XXXXXXXX") || exit 1
chmod 700 "$PGDATA" || exit 1
real_scratch=$(cd "$SCRATCH" && pwd -P) || exit 1
real_data=$(cd "$PGDATA" && pwd -P) || exit 1
case "$real_data" in
  "$real_scratch"/*) ;;
  *) die "data directory escaped the scratchpad" ;;
esac

start_data_watchdog
python3 -c 'import secrets; print(secrets.token_urlsafe(18))' >"$PWFILE" || exit 1
[[ -s $PWFILE ]] || exit 1
# TCP on loopback cannot rely on directory mode. A per-run password is the
# credential, and trust authentication is not used for host connections.
LC_ALL="$PG_LOCALE" "$INITDB" -D "$PGDATA" --username=test --pwfile="$PWFILE" \
  --auth-host=scram-sha-256 --auth-local=reject --no-sync --encoding=UTF8 >/dev/null &
INIT_PID=$!
printf '%s\n' "$INIT_PID" >"$PIDFILE"
wait "$INIT_PID" || {
  printf 'with-throwaway-pg: initdb failed\n' >&2
  exit 1
}

PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()') || exit 1
[[ $PORT =~ ^[0-9]+$ && $PORT -ge 1 && $PORT -le 65535 ]] || die "could not choose a port"

# TCP on loopback only. A scratchpad path is longer than the macOS Unix-socket
# cap, so the socket must not live in $PGDATA.
LC_ALL="$PG_LOCALE" "$SERVER" -D "$PGDATA" -p "$PORT" \
  -c listen_addresses=127.0.0.1 \
  -c unix_socket_directories= \
  >"$PGDATA/server.log" 2>&1 &
PG_PID=$!
printf '%s\n' "$PG_PID" >"$PIDFILE"

# The chosen port is released before postgres binds, so pg_isready can succeed
# against a different listener. Accept the port only when this server holds it.
port_is_ours() {
  python3 - "$PORT" "$PG_PID" <<'PY'
import os, socket, sys
port, pid = int(sys.argv[1]), int(sys.argv[2])

def listen_inodes(port):
    path = "/proc/net/tcp"
    try:
        handle = open(path, encoding="utf-8")
    except OSError:
        return None
    found = set()
    with handle:
        next(handle, None)
        for line in handle:
            parts = line.split()
            if len(parts) < 10:
                continue
            local, state, inode = parts[1], parts[3], parts[9]
            try:
                addr_hex, port_hex = local.split(":")
                if int(port_hex, 16) != port or state != "0A":
                    continue
                addr = socket.inet_ntoa(bytes.fromhex(addr_hex)[::-1])
            except (ValueError, OSError):
                continue
            if addr == "127.0.0.1":
                found.add(inode)
    return found

def pid_inodes(pid):
    found = set()
    folder = "/proc/%d/fd" % pid
    try:
        names = os.listdir(folder)
    except OSError:
        return found
    for name in names:
        try:
            target = os.readlink(os.path.join(folder, name))
        except OSError:
            continue
        if target.startswith("socket:[") and target.endswith("]"):
            found.add(target[len("socket:["):-1])
    return found

def lsof_bin():
    import shutil
    found = shutil.which("lsof")
    if found:
        return found
    # A hook PATH often omits /usr/sbin, which is where macOS keeps lsof.
    # Without it the missing /proc path reports our own listener as foreign.
    for candidate in ("/usr/sbin/lsof", "/usr/bin/lsof", "/opt/homebrew/bin/lsof", "/usr/local/bin/lsof"):
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None

def lsof_owns(port, pid):
    import subprocess
    binary = lsof_bin()
    if not binary:
        return False
    try:
        proc = subprocess.run(
            [binary, "-nP", "-iTCP:%d" % port, "-sTCP:LISTEN", "-Fp"],
            capture_output=True, text=True, timeout=5, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return False
    owners = set()
    for line in proc.stdout.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            owners.add(int(line[1:]))
    return owners == {pid}

inodes = listen_inodes(port)
if inodes is None:
    sys.exit(0 if lsof_owns(port, pid) else 1)
sys.exit(0 if inodes and inodes <= pid_inodes(pid) else 1)
PY
}

ready=0
for _try in $(seq 1 "$READY_TRIES"); do
  if ! kill -0 "$PG_PID" 2>/dev/null; then
    printf 'with-throwaway-pg: server exited during startup\n' >&2
    exit 1
  fi
  if "$ISREADY" -h 127.0.0.1 -p "$PORT" -q; then
    if port_is_ours; then
      ready=1
      break
    fi
    printf 'with-throwaway-pg: port %s is not this server\n' "$PORT" >&2
    exit 1
  fi
  sleep 0.1
done
[[ $ready == 1 ]] || { printf 'with-throwaway-pg: server did not become ready\n' >&2; exit 1; }

STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
python3 - "$PGDATA/throwaway-pg.marker" "$PG_PID" "$PORT" "$SESSION" "$$" "$LAUNCHER_PID" "$STARTED" "$PGDATA" <<'PY'
import json, os, sys
path, pid, port, session, wrapper, launcher, started, data = sys.argv[1:]
doc = {
    "schema": 1,
    "pid": int(pid),
    "port": int(port),
    "session_id": session,
    "wrapper_pid": int(wrapper),
    "launcher_pid": int(launcher),
    "started_at": started,
    "data_dir": data,
}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(doc, handle)
    handle.write("\n")
    handle.flush()
    os.fsync(handle.fileno())
os.chmod(path, 0o600)
PY
[[ -s $PGDATA/throwaway-pg.marker ]] || exit 1

LINE=$(python3 - "$PG_PID" "$PORT" "$PGDATA" "$SESSION" "$STARTED" "$$" "$LAUNCHER_PID" <<'PY'
import json, sys
pid, port, data, session, started, wrapper, launcher = sys.argv[1:]
print(json.dumps({
    "pid": int(pid),
    "port": int(port),
    "data_dir": data,
    "session_id": session,
    "started_at": started,
    "wrapper_pid": int(wrapper),
    "launcher_pid": int(launcher),
}, separators=(",", ":")))
PY
)
[[ -n $LINE ]] || exit 1
registry_add "$LINE"

PW_ENC=$(python3 -c 'import pathlib,sys,urllib.parse; print(urllib.parse.quote(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").strip(), safe=""))' "$PWFILE") || exit 1
[[ -n $PW_ENC ]] || exit 1
export DATABASE_URL="postgresql://test:${PW_ENC}@127.0.0.1:${PORT}/postgres"
export THROWAWAY_PG_DATA="$PGDATA"
export THROWAWAY_PG_PID="$PG_PID"
export THROWAWAY_PG_PORT="$PORT"

set +e
# A bare "&" in a script points the command's stdin at /dev/null.
"$@" <&0 &
CMD_PID=$!
wait "$CMD_PID"
rc=$?
CMD_PID=""
set -e
exit "$rc"
