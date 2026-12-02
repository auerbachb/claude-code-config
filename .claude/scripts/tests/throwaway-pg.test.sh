#!/usr/bin/env bash
# catalog: tests — Throwaway Postgres is tied to its command, and the stray sweep stops only an ownerless test database (issue #2278)
# Live Postgres is not required. initdb, postgres, pg_isready, and pg_ctl are stubs.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
WRAP="$ROOT/.claude/scripts/with-throwaway-pg.sh"
SWEEP="$ROOT/.claude/scripts/dev-server-sweep.sh"
HOOK="$ROOT/.claude/hooks/dev-server-sweep-hook.sh"
FAIL=0

TMP=$(mktemp -d)
PIDFILE="$TMP/server-pids"
: >"$PIDFILE"
umask 077

finish() {
  local pid
  if [[ -f $PIDFILE ]]; then
    while read -r pid; do
      [[ $pid =~ ^[0-9]+$ ]] || continue
      kill -TERM "$pid" 2>/dev/null || true
    done <"$PIDFILE"
  fi
  if [[ -f $TMP/extra-pids ]]; then
    while read -r pid; do
      [[ $pid =~ ^[0-9]+$ ]] || continue
      kill -TERM "$pid" 2>/dev/null || true
    done <"$TMP/extra-pids"
  fi
  rm -rf "$TMP"
}
trap finish EXIT

ok() { printf 'ok: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; FAIL=1; }

note_pid() { printf '%s\n' "$1" >>"$TMP/extra-pids"; }

install_stubs() {
  local bin="$TMP/bin"
  mkdir -p "$bin"
  cat >"$bin/initdb" <<'EOF'
#!/bin/bash
data=""
while [[ $# -gt 0 ]]; do
  if [[ $1 == -D ]]; then data=$2; shift 2; continue; fi
  shift
done
[[ -n $data ]] || exit 1
if [[ -n ${STUB_INITDB_FAIL:-} ]]; then exit 1; fi
mkdir -p "$data"
printf 'stub\n' >"$data/PG_VERSION"
EOF
  cat >"$bin/postgres" <<'EOF'
#!/usr/bin/env python3
import os, signal, socket, sys, time
args = sys.argv[1:]
data = port = None
index = 0
while index < len(args):
    if args[index] == "-D" and index + 1 < len(args):
        data = args[index + 1]
        index += 2
        continue
    if args[index] == "-p" and index + 1 < len(args):
        port = int(args[index + 1])
        index += 2
        continue
    index += 1
if not data or port is None:
    sys.exit(1)
argv_log = os.environ.get("THROWAWAY_PG_STUB_ARGV")
if argv_log:
    with open(argv_log, "a", encoding="utf-8") as handle:
        handle.write(" ".join(args) + "\n")
pidfile = os.environ["THROWAWAY_PG_STUB_PIDFILE"]
foreign = os.environ.get("THROWAWAY_PG_STUB_FOREIGN_LISTENER") == "1"
child = 0

def stop(signum, frame):
    try:
        os.remove(os.path.join(data, "postmaster.pid"))
    except OSError:
        pass
    if child > 0:
        try:
            os.kill(child, signal.SIGTERM)
        except OSError:
            pass
    raise SystemExit(0)

signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
signal.signal(signal.SIGHUP, signal.SIG_IGN)
os.makedirs(data, exist_ok=True)
with open(os.path.join(data, "postmaster.pid"), "w", encoding="utf-8") as handle:
    handle.write(str(os.getpid()) + "\n")

def listen(bound):
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", bound))
    sock.listen(16)
    return sock

held = None
if foreign:
    read_fd, write_fd = os.pipe()
    child = os.fork()
    if child == 0:
        os.close(read_fd)
        try:
            held = listen(port)
        except OSError:
            os._exit(1)
        os.write(write_fd, b"1")
        os.close(write_fd)
        while True:
            time.sleep(3600)
    os.close(write_fd)
    with open(pidfile, "a", encoding="utf-8") as handle:
        handle.write(str(child) + "\n")
        handle.write(str(os.getpid()) + "\n")
    if os.read(read_fd, 1) != b"1":
        sys.exit(1)
    os.close(read_fd)
else:
    try:
        held = listen(port)
    except OSError:
        sys.exit(1)
    with open(pidfile, "a", encoding="utf-8") as handle:
        handle.write(str(os.getpid()) + "\n")
while True:
    time.sleep(0.2)
EOF
  cat >"$bin/pg_isready" <<'EOF'
#!/usr/bin/env python3
import socket, sys
port = None
args = sys.argv[1:]
index = 0
while index < len(args):
    if args[index] == "-p" and index + 1 < len(args):
        port = int(args[index + 1])
        index += 2
        continue
    index += 1
if port is None:
    sys.exit(2)
sock = socket.socket()
sock.settimeout(0.2)
try:
    sock.connect(("127.0.0.1", port))
except OSError:
    sys.exit(1)
sys.exit(0)
EOF
  cat >"$bin/pg_ctl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"${THROWAWAY_PG_CTL_LOG:?}"
exit 0
EOF
  chmod 700 "$bin/initdb" "$bin/postgres" "$bin/pg_isready" "$bin/pg_ctl"
}

export THROWAWAY_PG_STUB_PIDFILE="$PIDFILE"
export THROWAWAY_PG_STUB_ARGV="$TMP/server-argv"
export THROWAWAY_PG_INITDB="$TMP/bin/initdb"
export THROWAWAY_PG_SERVER="$TMP/bin/postgres"
export THROWAWAY_PG_ISREADY="$TMP/bin/pg_isready"
export THROWAWAY_PG_CTL="$TMP/bin/pg_ctl"
export THROWAWAY_PG_REGISTRY="$TMP/servers.jsonl"
export THROWAWAY_PG_WATCH_INTERVAL=0.1
export THROWAWAY_PG_CTL_LOG="$TMP/pgctl.log"
install_stubs

alive() { kill -0 "$1" 2>/dev/null; }

scratch_clear() {
  [[ -z $(find "$1" -mindepth 1 -maxdepth 1 -type d -name 'pgdata-*' -print -quit) ]]
}

wait_for() {
  local tries=$1
  shift
  local i
  for i in $(seq 1 "$tries"); do
    if "$@"; then return 0; fi
    sleep 0.1
  done
  return 1
}

# macOS realpath rewrites /tmp to /private/tmp. The sweep stops the resolved
# directory, so a log line may use either spelling.
logged_db() {
  local log=$1 dir=$2 resolved
  printf '%s\n' "$log" | grep -F -- "-D $dir" >/dev/null && return 0
  resolved=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$dir")
  [[ "$resolved" != "$dir" ]] && printf '%s\n' "$log" | grep -F -- "-D $resolved" >/dev/null
}

# --- wrapper: the server is a child, and success removes it -----------------
SCRATCH="$TMP/pad-ok"
mkdir -p "$SCRATCH"
OUT="$TMP/ok.out"
bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-ok-2278" -- \
  bash -c 'ps -o ppid= -p "$THROWAWAY_PG_PID" | tr -d " " > "$1"; ps -o ppid= -p $$ | tr -d " " > "$2"; printf "%s" "$DATABASE_URL" > "$3"; wc -l < "$THROWAWAY_PG_REGISTRY" | tr -d " " > "$4"; test -d "$THROWAWAY_PG_DATA" && test -s "$THROWAWAY_PG_DATA/throwaway-pg.marker"' \
  _ "$TMP/server-ppid" "$TMP/self-ppid" "$TMP/url" "$TMP/reg-lines" >"$OUT" 2>"$TMP/ok.err"
rc=$?
[[ $rc -eq 0 ]] || fail "success run exited $rc ($(cat "$TMP/ok.err"))"
[[ $(cat "$TMP/server-ppid") == $(cat "$TMP/self-ppid") ]] || fail "postgres parent is $(cat "$TMP/server-ppid"), command parent is $(cat "$TMP/self-ppid")"
[[ $(cat "$TMP/server-ppid") != 1 ]] || fail "postgres was reparented to pid 1"
grep -q '^postgresql://test:[^@][^@]*@127.0.0.1:[0-9][0-9]*/postgres$' "$TMP/url" || fail "DATABASE_URL did not match the expected shape"
[[ $(cat "$TMP/reg-lines") == 1 ]] || fail "registry did not record the running server"
[[ -z $(find "$SCRATCH" -mindepth 1 -maxdepth 1 -type d -name 'pgdata-*' 2>/dev/null) ]] || fail "data directory survived a successful command"
[[ ! -s $THROWAWAY_PG_REGISTRY ]] || fail "registry line survived a successful command"
last=$(tail -n 1 "$PIDFILE")
alive "$last" && fail "postgres stub survived a successful command"
grep -q 'pg_ctl' <<<"$(grep -v '^[[:space:]]*#' "$WRAP")" && fail "wrapper invokes pg_ctl"
grep -q 'unix_socket_directories=$' "$TMP/server-argv" || fail "server was not bound to TCP only ($(cat "$TMP/server-argv"))"
grep -q -- '-k ' "$TMP/server-argv" && fail "server was given a Unix socket directory"
grep -E '(^|[[:space:]])flock([[:space:]]|$)' <<<"$(grep -v '^[[:space:]]*#' "$WRAP")" && fail "wrapper shells out to flock"
ok "wrapper runs the command, keeps postgres as its child, and removes it on success"

# BSD mktemp only randomises X's at the end of the template. A suffix makes
# the name fixed, so a second wrapper in the same scratchpad must still run.
BSD="$TMP/bsd-mktemp"
mkdir -p "$BSD"
cat >"$BSD/mktemp" <<'EOF'
#!/bin/bash
mode=file
if [[ ${1:-} == -d ]]; then mode=dir; shift; fi
template=${1:?}
base=$(basename "$template")
parent=$(dirname "$template")
if [[ ! $base =~ X+$ ]]; then
  printf 'mktemp: too few X'\''s in template\n' >&2
  exit 1
fi
prefix=${base%X*}
count=${#base}
count=$((count - ${#prefix}))
suffix=$(python3 -c 'import secrets,sys; n=int(sys.argv[1]); alphabet="abcdefghijklmnopqrstuvwxyz0123456789"; print("".join(secrets.choice(alphabet) for _ in range(n)))' "$count")
path="$parent/$prefix$suffix"
if [[ $mode == dir ]]; then mkdir -m 700 "$path"; else : >"$path"; fi
printf '%s\n' "$path"
EOF
chmod 700 "$BSD/mktemp"
named_in() { find "$1" -mindepth 1 -maxdepth 1 -name "$2" 2>/dev/null; }
named_dirs() { find "$1" -mindepth 1 -maxdepth 1 -type d -name "$2" 2>/dev/null; }
SCRATCH="$TMP/pad-bsd"
mkdir -p "$SCRATCH"
mkdir -p "$SCRATCH/pgwatch-keep"
printf 'leave\n' >"$SCRATCH/pgwatch-fixed.py"
PATH="$BSD:$PATH" bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-bsd-a" -- true >"$TMP/bsd-a.out" 2>"$TMP/bsd-a.err"
rc=$?
[[ $rc -eq 0 ]] || fail "first BSD mktemp run exited $rc ($(cat "$TMP/bsd-a.err"))"
[[ -z $(named_in "$SCRATCH" 'pgdata-*') ]] || fail "data directory survived the first BSD mktemp run"
[[ $(named_dirs "$SCRATCH" 'pgwatch-*' | wc -l | tr -d ' ') == 1 ]] || fail "watchdog directory survived the first BSD mktemp run"
[[ -d $SCRATCH/pgwatch-keep && -f $SCRATCH/pgwatch-fixed.py ]] || fail "cleanup removed a watchdog path it does not own"
PATH="$BSD:$PATH" bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-bsd-b" -- true >"$TMP/bsd-b.out" 2>"$TMP/bsd-b.err"
rc=$?
[[ $rc -eq 0 ]] || fail "second wrapper in the same scratchpad exited $rc ($(cat "$TMP/bsd-b.err"))"
[[ -z $(named_in "$SCRATCH" 'pgdata-*') ]] || fail "data directory survived the second BSD mktemp run"
[[ ! -d $SCRATCH/pgwatch-keep ]] && fail "owned keep directory was removed"
[[ -f $SCRATCH/pgwatch-fixed.py ]] || fail "fixed-suffix watchdog file was removed"
# Only the keep directory should remain from the pgwatch-* names.
[[ $(named_dirs "$SCRATCH" 'pgwatch-*' | wc -l | tr -d ' ') == 1 ]] || fail "a watchdog directory survived two BSD mktemp runs"
ok "a second wrapper reuses the scratchpad when mktemp only randomises a trailing template"

SCRATCH="$TMP/pad-bsd-kill"
mkdir -p "$SCRATCH"
pids_before=$(wc -l <"$PIDFILE" | tr -d ' ')
PATH="$BSD:$PATH" bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-bsd-kill" -- sleep 30 >"$TMP/bsd-kill.out" 2>"$TMP/bsd-kill.err" &
wrap_pid=$!
note_pid "$wrap_pid"
wait_for 50 bash -c '[[ $(wc -l <"$1" | tr -d " ") -gt $2 ]]' _ "$PIDFILE" "$pids_before" \
  || fail "server did not start before the BSD mktemp SIGKILL ($(cat "$TMP/bsd-kill.err"))"
server_before=$(tail -n 1 "$PIDFILE")
kill -KILL "$wrap_pid" 2>/dev/null || true
wait "$wrap_pid" 2>/dev/null || true
wait_for 50 bash -c '[[ -z $(find "$1" -mindepth 1 -maxdepth 1 \( -name "pgdata-*" -o -name "pgwatch-*" \) -print) ]]' _ "$SCRATCH" \
  || fail "watchdog left a data or runtime directory after SIGKILL ($(named_in "$SCRATCH" 'pgwatch-*'; named_in "$SCRATCH" 'pgdata-*'))"
alive "$server_before" && fail "postgres stub survived the BSD mktemp SIGKILL"
PATH="$BSD:$PATH" bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-bsd-after" -- true >"$TMP/bsd-after.out" 2>"$TMP/bsd-after.err"
rc=$?
[[ $rc -eq 0 ]] || fail "wrapper after SIGKILL exited $rc ($(cat "$TMP/bsd-after.err"))"
[[ -z $(named_in "$SCRATCH" 'pgwatch-*') ]] || fail "watchdog directory survived the run after SIGKILL"
[[ -z $(named_in "$SCRATCH" 'pgdata-*') ]] || fail "data directory survived the run after SIGKILL"
ok "a SIGKILLed wrapper leaves no fixed watchdog files for the next run"

# --- the wrapped command keeps its stdin ------------------------------------
SCRATCH="$TMP/pad-stdin"
mkdir -p "$SCRATCH"
got=$(printf 'schema-sql\n' | bash "$WRAP" --scratchpad "$SCRATCH" -- cat)
[[ $got == 'schema-sql' ]] || fail "command stdin was dropped: $(printf '%q' "$got")"
ok "wrapped command reads the wrapper's stdin"

# --- a different process already listening must not receive DATABASE_URL ----
SCRATCH="$TMP/pad-foreign"
mkdir -p "$SCRATCH"
: >"$THROWAWAY_PG_REGISTRY"
rm -f "$TMP/stolen-url"
THROWAWAY_PG_STUB_FOREIGN_LISTENER=1 bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-foreign-2278" -- \
  bash -c 'printf "%s" "$DATABASE_URL" > "$1"' _ "$TMP/stolen-url" >"$TMP/stolen.out" 2>"$TMP/stolen.err"
rc=$?
[[ $rc -ne 0 ]] || fail "a foreign listener was treated as this server (rc $rc)"
[[ ! -e $TMP/stolen-url ]] || fail "command received DATABASE_URL for a different listener: $(cat "$TMP/stolen-url")"
grep -q 'not this server' "$TMP/stolen.err" || fail "foreign listener error was $(cat "$TMP/stolen.err")"
wait_for 30 scratch_clear "$SCRATCH" || fail "data directory survived a foreign listener"
[[ ! -s $THROWAWAY_PG_REGISTRY ]] || fail "registry kept a server the wrapper did not own"
server_before=$(tail -n 1 "$PIDFILE")
foreign_before=$(tail -n 2 "$PIDFILE" | head -n 1)
[[ $server_before != "$foreign_before" ]] || fail "foreign listener pid was not recorded"
alive "$server_before" && fail "postgres stub survived the foreign-listener failure"
alive "$foreign_before" && fail "foreign listener survived the foreign-listener failure"
ok "a port owned by another process is not handed to the command"

# --- wrapper: failure still removes the server ------------------------------
SCRATCH="$TMP/pad-fail"
mkdir -p "$SCRATCH"
bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-fail-2278" -- bash -c 'exit 9' >"$TMP/fail.out" 2>"$TMP/fail.err"
rc=$?
[[ $rc -eq 9 ]] || fail "failure run exited $rc, expected 9"
[[ -z $(find "$SCRATCH" -mindepth 1 -maxdepth 1 -type d -name 'pgdata-*' 2>/dev/null) ]] || fail "data directory survived a failed command"
last=$(tail -n 1 "$PIDFILE")
alive "$last" && fail "postgres stub survived a failed command"
ok "wrapper removes the server when the command fails"

# --- wrapper: SIGTERM mid-run ------------------------------------------------
SCRATCH="$TMP/pad-term"
mkdir -p "$SCRATCH"
: >"$THROWAWAY_PG_REGISTRY"
bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-term-2278" -- sleep 30 >"$TMP/term.out" 2>"$TMP/term.err" &
wrap_term=$!
note_pid "$wrap_term"
wait_for 50 test -s "$THROWAWAY_PG_REGISTRY" || fail "server did not register before SIGTERM"
server_before=$(tail -n 1 "$PIDFILE")
kill -TERM "$wrap_term" 2>/dev/null || true
wait "$wrap_term" 2>/dev/null || true
wait_for 30 scratch_clear "$SCRATCH" || fail "data directory survived SIGTERM"
alive "$server_before" && fail "postgres stub survived SIGTERM of the wrapper"
ok "killing the wrapper removes the postgres child and the data directory"

# --- wrapper: SIGKILL mid-run (trap does not run; the watchdog does) --------
SCRATCH="$TMP/pad-kill"
mkdir -p "$SCRATCH"
: >"$THROWAWAY_PG_REGISTRY"
bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-kill-2278" -- \
  bash -c 'echo $$ > "$1"; exec sleep 30' _ "$TMP/kill-cmd.pid" >"$TMP/kill.out" 2>"$TMP/kill.err" &
wrap_kill=$!
note_pid "$wrap_kill"
wait_for 50 test -s "$TMP/kill-cmd.pid" || fail "command did not start before SIGKILL"
note_pid "$(cat "$TMP/kill-cmd.pid")"
server_before=$(tail -n 1 "$PIDFILE")
kill -KILL "$wrap_kill" 2>/dev/null || true
wait "$wrap_kill" 2>/dev/null || true
wait_for 50 scratch_clear "$SCRATCH" || fail "data directory survived SIGKILL of the wrapper"
alive "$server_before" && fail "postgres stub survived SIGKILL of the wrapper"
kill -TERM "$(cat "$TMP/kill-cmd.pid")" 2>/dev/null || true
ok "watchdog removes the server after the wrapper is killed with SIGKILL"

# --- the same watchdog runs when the setsid binary is absent ----------------
NOSID="$TMP/nosetsid"
mkdir -p "$NOSID"
for dir in /usr/local/bin /usr/bin /bin; do
  [[ -d $dir ]] || continue
  for src in "$dir"/*; do
    base=$(basename "$src")
    [[ $base == setsid ]] && continue
    [[ -e $NOSID/$base ]] && continue
    ln -s "$src" "$NOSID/$base" 2>/dev/null || true
  done
done
PATH="$NOSID" command -v setsid >/dev/null 2>&1 && fail "setsid is still visible to the nohup fallback"
PATH="$NOSID" command -v nohup >/dev/null 2>&1 || fail "nohup is not available for the setsid fallback"
SCRATCH="$TMP/pad-nosetsid"
mkdir -p "$SCRATCH"
: >"$THROWAWAY_PG_REGISTRY"
PATH="$NOSID" bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-nosetsid-2278" -- \
  bash -c 'echo $$ > "$1"; exec sleep 30' _ "$TMP/nosetsid-cmd.pid" >"$TMP/nosetsid.out" 2>"$TMP/nosetsid.err" &
wrap_nosid=$!
note_pid "$wrap_nosid"
wait_for 50 test -s "$TMP/nosetsid-cmd.pid" || fail "command did not start before SIGKILL without setsid ($(cat "$TMP/nosetsid.err"))"
note_pid "$(cat "$TMP/nosetsid-cmd.pid")"
server_before=$(tail -n 1 "$PIDFILE")
kill -KILL "$wrap_nosid" 2>/dev/null || true
wait "$wrap_nosid" 2>/dev/null || true
wait_for 50 scratch_clear "$SCRATCH" || fail "data directory survived SIGKILL when setsid was absent ($(cat "$TMP/nosetsid.err"))"
alive "$server_before" && fail "postgres stub survived SIGKILL when setsid was absent"
kill -TERM "$(cat "$TMP/nosetsid-cmd.pid")" 2>/dev/null || true
grep -q 'exec setsid' "$WRAP" || fail "setsid path was dropped"
grep -q 'exec nohup' "$WRAP" || fail "nohup fallback is missing"
ok "watchdog removes the server after SIGKILL when setsid is unavailable"

# --- wrapper: launcher death stops the server --------------------------------
SCRATCH="$TMP/pad-parent"
mkdir -p "$SCRATCH"
: >"$THROWAWAY_PG_REGISTRY"
python3 - "$WRAP" "$SCRATCH" "$TMP/parent-note" <<'PY' &
import os, sys
wrapper, scratch, note = sys.argv[1:]
pid = os.fork()
if pid == 0:
    os.setsid()
    os.execv("/bin/bash", ["bash", wrapper, "--scratchpad", scratch, "--session", "sess-parent-2278", "--", "sleep", "30"])
with open(note, "w", encoding="utf-8") as handle:
    handle.write(f"{os.getpid()}\n{pid}\n")
import signal
signal.pause()
PY
launcher=$!
note_pid "$launcher"
wait_for 50 test -s "$TMP/parent-note" || fail "launcher did not record its pid"
parent_pid=$(sed -n '1p' "$TMP/parent-note")
child_pid=$(sed -n '2p' "$TMP/parent-note")
note_pid "$parent_pid"
note_pid "$child_pid"
wait_for 50 test -s "$THROWAWAY_PG_REGISTRY" || fail "server did not register before the launcher was killed"
server_before=$(tail -n 1 "$PIDFILE")
kill -TERM "$parent_pid" 2>/dev/null || true
wait_for 50 scratch_clear "$SCRATCH" || fail "server was not gone within 5s of the launcher dying"
alive "$server_before" && fail "postgres stub survived the launcher's death"
ok "server stops within 5s after the process that launched the wrapper dies"

# --- wrapper: initdb failure leaves nothing ---------------------------------
SCRATCH="$TMP/pad-init"
mkdir -p "$SCRATCH"
STUB_INITDB_FAIL=1 bash "$WRAP" --scratchpad "$SCRATCH" -- true >"$TMP/init.out" 2>"$TMP/init.err"
rc=$?
[[ $rc -ne 0 ]] || fail "initdb failure was treated as success"
[[ -z $(find "$SCRATCH" -mindepth 1 -maxdepth 1 -type d -name 'pgdata-*' 2>/dev/null) ]] || fail "data directory survived initdb failure"
unset STUB_INITDB_FAIL
ok "initdb failure removes the data directory"

# --- sweep fixtures ----------------------------------------------------------
: >"$THROWAWAY_PG_CTL_LOG"
SID="sessdead01"
AGENT="agent-a6fafbb414cee6d80"
SCRATCH_DB="$TMP/claude-9/$SID/scratchpad/pgdata-ownerless"
mkdir -p "$SCRATCH_DB"
CLIENT_DB="$TMP/claude-9/$SID/scratchpad/pgdata-clients"
mkdir -p "$CLIENT_DB"
LIVE_DB="$TMP/claude-9/sessalive1/scratchpad/pgdata-live"
mkdir -p "$LIVE_DB"
WT_DB="$TMP/repo/.claude/worktrees/$AGENT/.pgdata-local/db"
mkdir -p "$WT_DB"
PLAIN_DB="$TMP/claude-9/$SID/scratchpad/mydata"
mkdir -p "$PLAIN_DB"
MARKED_DB="$TMP/claude-9/$SID/scratchpad/db"
mkdir -p "$MARKED_DB"
printf '%s\n' '{"schema":1,"session_id":"sessdead01"}' >"$MARKED_DB/throwaway-pg.marker"
OTHER_DB="$TMP/claude-9/othersess/scratchpad/pgdata-other"
mkdir -p "$OTHER_DB"
MAC_DB="$TMP/private/tmp/claude-501/projslug/$SID/scratchpad/pgdata-mac"
mkdir -p "$MAC_DB"
SLUG_DB="$TMP/private/tmp/claude-501/$SID/siblinguuid/scratchpad/pgdata-slug"
mkdir -p "$SLUG_DB"
LIVEWRAP_DB="$TMP/claude-9/$SID/scratchpad/pgdata-livewrap"
mkdir -p "$LIVEWRAP_DB"
UNKNOWN_DB="$TMP/claude-9/$SID/scratchpad/pgdata-unknown"
mkdir -p "$UNKNOWN_DB"
OUTSIDE="$TMP/personal-server/pgdata-mine"
mkdir -p "$OUTSIDE"
LINK_TARGET="$TMP/not-a-scratch/pgdata-linked"
mkdir -p "$LINK_TARGET"
mkdir -p "$TMP/claude-9/$SID/scratchpad"
ln -s "$LINK_TARGET" "$TMP/claude-9/$SID/scratchpad/pgdata-link"

export DEV_SERVER_SWEEP_PROCESSES_JSON
DEV_SERVER_SWEEP_PROCESSES_JSON=$(python3 - "$SCRATCH_DB" "$CLIENT_DB" "$LIVE_DB" "$WT_DB" "$PLAIN_DB" "$MARKED_DB" "$OTHER_DB" "$OUTSIDE" "$TMP/claude-9/$SID/scratchpad/pgdata-link" "$AGENT" "$MAC_DB" "$SLUG_DB" "$LIVEWRAP_DB" "$UNKNOWN_DB" <<'PY'
import json, sys
scratch, clients, live, work, plain, marked, other, outside, link, agent, mac, slug, livewrap, unknown = sys.argv[1:]
rows = [
    {"pid": 4101, "ppid": 1, "args": f"postgres -D {scratch} -p 55001", "clients": 0, "age_s": 20000},
    {"pid": 4102, "ppid": 1, "args": f"postgres -D {clients} -p 55002", "clients": 1, "age_s": 30.5},
    {"pid": 4103, "ppid": 1, "args": f"postgres -D {live} -p 55003", "clients": 0},
    {"pid": 4104, "ppid": 1, "args": "claude --session sessalive1", "clients": 0},
    {"pid": 4105, "ppid": 1, "args": f"postgres -D {work} -p 55004", "clients": 0},
    {"pid": 4106, "ppid": 1, "args": f"postgres -D {plain} -p 55005", "clients": 0},
    {"pid": 4107, "ppid": 1, "args": f"postgres -D {marked} -p 55006", "clients": 0},
    {"pid": 4108, "ppid": 1, "args": f"postgres -D {other} -p 55007", "clients": 0, "session_id": "othersess"},
    {"pid": 4109, "ppid": 1, "args": "postgres -D /opt/homebrew/var/postgresql@17 -p 5432", "clients": 0},
    {"pid": 4110, "ppid": 1, "args": f"postgres -D {outside} -p 55008", "clients": 0},
    {"pid": 4111, "ppid": 1, "args": f"postgres -D {link} -p 55009", "clients": 0},
    {"pid": 4112, "ppid": 1, "args": f"postgres -D {mac} -p 55012", "clients": 0, "age_s": 20000},
    {"pid": 4113, "ppid": 1, "args": f"postgres -D {slug} -p 55013", "clients": 0, "age_s": 20000},
    {"pid": 4114, "ppid": 1, "args": f"postgres -D {livewrap} -p 55014", "clients": 0, "owner": "alive"},
    {"pid": 4115, "ppid": 1, "args": f"postgres -D {unknown} -p 55015", "clients": 0, "owner": "unknown"},
    {"pid": 4116, "ppid": 1, "args": f"postgres -D {scratch} -p 55016", "clients": 0, "age_s": 30.5},
]
print(json.dumps(rows))
PY
)

classify() {
  python3 -c 'import json,sys; doc=json.load(sys.stdin); rows={r["pid"]: r for r in doc["servers"]}; print(rows[int(sys.argv[1])]["action"]+" "+rows[int(sys.argv[1])]["reason"])' "$1"
}

REPORT=$(bash "$SWEEP" --classify)
: >"$THROWAWAY_PG_CTL_LOG"
bash "$SWEEP" --stop --json >/dev/null
stopped=$(cat "$THROWAWAY_PG_CTL_LOG")

[[ $(printf '%s' "$REPORT" | classify 4101) == "stop ownerless_no_clients" ]] || fail "ownerless scratchpad server: $(printf '%s' "$REPORT" | classify 4101)"
[[ $(printf '%s' "$REPORT" | classify 4102) == "report has_clients" ]] || fail "client-connected server was not left alone"
[[ $(printf '%s' "$REPORT" | classify 4103) == "report owner_alive" ]] || fail "live session was not left alone"
[[ $(printf '%s' "$REPORT" | classify 4105) == "stop ownerless_no_clients" ]] || fail "ownerless worktree server: $(printf '%s' "$REPORT" | classify 4105)"
[[ $(printf '%s' "$REPORT" | classify 4106) == "leave not_test_database" ]] || fail "scratch path that is not a test database: $(printf '%s' "$REPORT" | classify 4106)"
[[ $(printf '%s' "$REPORT" | classify 4107) == "stop ownerless_no_clients" ]] || fail "marker-identified test database: $(printf '%s' "$REPORT" | classify 4107)"
[[ $(printf '%s' "$REPORT" | classify 4109) == "leave outside_roots" ]] || fail "Homebrew data directory was not left alone"
[[ $(printf '%s' "$REPORT" | classify 4110) == "leave outside_roots" ]] || fail "user server named pgdata was not left alone"
[[ $(printf '%s' "$REPORT" | classify 4111) == "leave outside_roots" ]] || fail "symlink out of the scratchpad was not left alone"
logged_db "$stopped" "$SCRATCH_DB" || fail "ownerless scratchpad server was not stopped"
logged_db "$stopped" "$WT_DB" || fail "ownerless worktree server was not stopped"
printf '%s\n' "$stopped" | grep -F -- "-m fast" >/dev/null || fail "stop did not use pg_ctl -m fast"
printf '%s\n' "$stopped" | grep -F -- "/opt/homebrew" >/dev/null && fail "Homebrew server was stopped"
logged_db "$stopped" "$CLIENT_DB" && fail "server with a client was stopped"
logged_db "$stopped" "$LIVE_DB" && fail "server with a live session was stopped"
logged_db "$stopped" "$OUTSIDE" && fail "user server was stopped"
logged_db "$stopped" "$PLAIN_DB" && fail "non-test directory was stopped"
logged_db "$stopped" "$LIVEWRAP_DB" && fail "server with a live wrapper was stopped"
logged_db "$stopped" "$UNKNOWN_DB" && fail "server with an unknown owner was stopped"
ok "sweep stops ownerless test databases and leaves every other server alone"

# session end stops that session only, even while its session id is still visible
: >"$THROWAWAY_PG_CTL_LOG"
bash "$SWEEP" --stop --json --session "$SID" >/dev/null
session_stopped=$(cat "$THROWAWAY_PG_CTL_LOG")
logged_db "$session_stopped" "$SCRATCH_DB" || fail "ending session did not stop its own server"
logged_db "$session_stopped" "$OTHER_DB" && fail "ending session stopped another session's server"
logged_db "$session_stopped" "$CLIENT_DB" && fail "ending session stopped a server that still has a client"
logged_db "$session_stopped" "$MAC_DB" || fail "ending session did not stop the server under its macOS scratchpad uuid"
logged_db "$session_stopped" "$SLUG_DB" && fail "ending session stopped a server whose project slug matched the session id"
logged_db "$session_stopped" "$LIVEWRAP_DB" && fail "ending session stopped a server whose wrapper is still alive"
logged_db "$session_stopped" "$UNKNOWN_DB" && fail "ending session stopped a server with an unknown owner"
python3 -c 'import json,os,sys; doc=json.load(sys.stdin); rows={os.path.realpath(r["data_dir"]): r for r in doc["servers"]}; slug=rows[os.path.realpath(sys.argv[1])]; mac=rows[os.path.realpath(sys.argv[2])]; assert slug["session_id"]=="siblinguuid", slug; assert mac["session_id"]==sys.argv[3], mac' "$SLUG_DB" "$MAC_DB" "$SID" <<<"$REPORT" \
  || fail "macOS scratchpad session id was taken from the project slug"
ok "session-end stop is limited to that session's idle test databases"

# report mode never stops, and hides a young stray
: >"$THROWAWAY_PG_CTL_LOG"
young=$(bash "$SWEEP" --report --json --older-than 10800)
[[ $(cat "$THROWAWAY_PG_CTL_LOG") == "" ]] || fail "report mode stopped a server"
python3 -c 'import json,sys; doc=json.load(sys.stdin); pids={r["pid"] for r in doc["servers"]}; assert 4101 in pids and 4102 not in pids and 4116 not in pids, pids' <<<"$young" \
  || fail "report mode did not hide the young idle server"
ok "report mode stops nothing"

python3 - "$ROOT/.claude/scripts/lib/dev_server_sweep.py" <<'PY' || fail "client and path classification"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("dev_server_sweep", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
assert mod.data_dir_from_args("postgres -D /tmp/pgdata-abc -p 1") == "/tmp/pgdata-abc"
assert mod.data_dir_from_args("postgres -D /home/me/Project A/pgdata -p 1") is None
assert mod.data_dir_from_args("postgres -D /path/pgdata-old -backup/db") is None
assert mod.data_dir_from_args("postgres -D/path/pgdata-old suffix") is None
title = "postgres: test postgres 127.0.0.1(1) idle"
assert mod.args_from_argv([title]) == title
assert mod.client_count({"pid": 7}, [{"pid": 10, "ppid": 7, "args": mod.args_from_argv([title])}], False) == 1
postmaster = {"pid": 7}
workers = [
    {"pid": 8, "ppid": 7, "args": "postgres: checkpointer"},
    {"pid": 9, "ppid": 7, "args": "postgres: background writer"},
]
assert mod.client_count(postmaster, workers, False) == 0
clients = workers + [{"pid": 10, "ppid": 7, "args": "postgres: test postgres 127.0.0.1(1) idle"}]
assert mod.client_count(postmaster, clients, False) == 1
uncertain = workers + [{"pid": 11, "ppid": 7, "args": "postgres: mystery"}]
assert mod.client_count(postmaster, uncertain, False) is None
PY
ok "infrastructure workers are not clients and a split data path is not a stop target"

# --- hook: failure never blocks, and SessionEnd stops that session ----------
: >"$THROWAWAY_PG_CTL_LOG"
hook_out=$(printf '%s' 'not-json' | bash "$HOOK" --stop)
hook_rc=$?
[[ $hook_rc -eq 0 && $hook_out == "{}" ]] || fail "malformed hook payload exited $hook_rc output=$hook_out"
[[ $(cat "$THROWAWAY_PG_CTL_LOG") == "" ]] || fail "a stop hook without a session id ran the host-wide sweep"
hook_out=$(printf '%s' '{}' | DEV_SERVER_SWEEP_SH=/bin/false bash "$HOOK" --stop)
hook_rc=$?
[[ $hook_rc -eq 0 && $hook_out == "{}" ]] || fail "failing sweep blocked the hook ($hook_rc $hook_out)"
: >"$THROWAWAY_PG_CTL_LOG"
printf '%s' "{\"session_id\":\"$SID\"}" | bash "$HOOK" --stop >/dev/null
logged_db "$(cat "$THROWAWAY_PG_CTL_LOG")" "$SCRATCH_DB" || fail "SubagentStop/SessionEnd hook did not stop the session server"
logged_db "$(cat "$THROWAWAY_PG_CTL_LOG")" "$OTHER_DB" && fail "hook stopped another session"
: >"$THROWAWAY_PG_CTL_LOG"
hook_out=$(printf '%s' "{\"session_id\":\"$SID\"}" | bash "$HOOK" --report)
[[ $(cat "$THROWAWAY_PG_CTL_LOG") == "" ]] || fail "SessionStart report hook stopped a server"
python3 -c 'import json,sys; doc=json.loads(sys.argv[1]); text=doc["hookSpecificOutput"]["additionalContext"]; assert "4101" in text, text' "$hook_out" \
  || fail "SessionStart report did not name the old stray: $hook_out"
hook_out=$(printf '%s' '{}' | DEV_SERVER_SWEEP_SH=/bin/false bash "$HOOK" --report)
[[ $hook_out == '{}' ]] || fail "a failed SessionStart report was not empty: $hook_out"
ok "hooks stop only that session's servers and a sweep failure still exits 0"

python3 - "$ROOT/global-settings.json" <<'PY' || fail "dev-server sweep hook is not registered"
import json, sys
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
want = {
    "SessionStart": "--report",
    "SessionEnd": "--stop",
    "SubagentStop": "--stop",
}
for event, flag in want.items():
    commands = [hook.get("command", "") for group in hooks.get(event, []) for hook in group.get("hooks", [])]
    matches = [cmd for cmd in commands if cmd.endswith("dev-server-sweep-hook.sh " + flag)]
    if len(matches) != 1:
        raise SystemExit(f"{event} registration {matches}")
    timeouts = [hook.get("timeout") for group in hooks[event] for hook in group.get("hooks", []) if hook.get("command", "").endswith("dev-server-sweep-hook.sh " + flag)]
    if timeouts != [10]:
        raise SystemExit(f"{event} timeout {timeouts}")
PY
ok "SessionStart, SessionEnd, and SubagentStop register the sweep hook"

for file in \
  "$ROOT/.claude/agents/phase-a-fixer.md" \
  "$ROOT/.claude/agents/phase-b-reviewer.md" \
  "$ROOT/.claude/agents/phase-c-merger.md" \
  "$ROOT/.claude/reference/subagent-phase-guardrails.md" \
  "$ROOT/.claude/skills/subagent/SKILL.md"
do
  grep -q 'with-throwaway-pg.sh' "$file" || fail "$file does not name the wrapper"
  grep -q 'pg_ctl start' "$file" || fail "$file does not forbid pg_ctl start"
done
ok "phase agents and /subagent guardrails require the wrapper"

# --- scratch skip ignores an ownerless stray only after it is gone ----------
python3 - "$ROOT" "$SCRATCH_DB" "$TMP/claude-9/$SID/scratchpad" <<'PY' || fail "ownerless stray still pins the scratch directory"
import importlib.util, json, os, subprocess, sys
from pathlib import Path
root, data, scratch = sys.argv[1:]
live = subprocess.Popen(["sleep", "120"])
try:
    dead = None
    for candidate in range(1 << 22, (1 << 22) + 1000):
        try:
            os.kill(candidate, 0)
        except ProcessLookupError:
            dead = candidate
            break
        except OSError:
            continue
    if dead is None:
        raise SystemExit("no unused pid for the gone-server case")
    os.environ["DEV_SERVER_SWEEP_PROCESSES_JSON"] = json.dumps([
        {"pid": dead, "ppid": 1, "args": f"postgres -D {data} -p 55001", "clients": 0, "age_s": 20000},
        {"pid": live.pid, "ppid": 1, "args": f"postgres -D {data} -p 55011", "clients": 0, "age_s": 20000},
        {"pid": 4102, "ppid": 1, "args": f"postgres -D {data} -p 55002", "clients": 1, "age_s": 30},
        {"pid": 4109, "ppid": 1, "args": "postgres -D /opt/homebrew/var/postgresql@17 -p 5432", "clients": 0},
    ])
    path = Path(root) / ".claude/scripts/lib/workspace_artifacts.py"
    spec = importlib.util.spec_from_file_location("workspace_artifacts", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    pids = module.ownerless_server_pids(root)
    if dead not in pids or live.pid in pids or 4102 in pids or 4109 in pids:
        raise SystemExit(f"classified pids {sorted(pids)} dead={dead} live={live.pid}")
    if module.cwd_pins_directory([(dead, data)], scratch, pids):
        raise SystemExit("a gone ownerless server still pins the scratch directory")
    if not module.cwd_pins_directory([(live.pid, data)], scratch, pids):
        raise SystemExit("a still-live classify-eligible server did not pin the scratch directory")
    if not module.cwd_pins_directory([(dead, data), (4999, scratch)], scratch, pids):
        raise SystemExit("a real process inside the scratch directory was ignored")
    source = (Path(root) / ".claude/scripts/lib/workspace_artifacts.py").read_text()
    if "cwd_pins_directory" not in source or "ownerless_test_server_pids" not in source:
        raise SystemExit("scratch cleanup does not consult the sweep classification")
    if 'raise finished.Skip("live_process")' not in source:
        raise SystemExit("a still-live server does not keep the directory as live_process")
finally:
    live.kill()
    live.wait()
PY
ok "scratch skip ignores an ownerless stray only after that process is gone"

# --- a failing sweep does not fail the workspace sweep ----------------------
REPO="$TMP/repo-sweep"
mkdir -p "$REPO"
git -C "$REPO" init -q
git -C "$REPO" config user.email test@example.com
git -C "$REPO" config user.name test
printf 'a\n' >"$REPO/README"
git -C "$REPO" add README
git -C "$REPO" commit -qm init
cat >"$TMP/cleanup.sh" <<'EOF'
#!/bin/bash
printf '%s\n' '{"finished_scan":"complete","finished_worktrees":[],"skipped_finished_worktrees":[],"unknown_finished_worktrees":[],"finished_apply":[]}'
EOF
cat >"$TMP/artifacts.py" <<'EOF'
import json, os
open(os.environ["SWEEP_ORDER"], "a", encoding="utf-8").write("artifact\n")
print(json.dumps({"artifacts": [], "truncated": False, "next_cursor": 0, "removed": 0,
                  "known_removed": 0, "logical_bytes_reclaimed": 0, "known_logical_bytes_reclaimed": 0}))
EOF
cat >"$TMP/fail-sweep.sh" <<'EOF'
#!/bin/bash
printf '%s\n' fail >>"$SWEEP_ORDER"
exit 3
EOF
chmod 700 "$TMP/cleanup.sh" "$TMP/fail-sweep.sh" "$TMP/artifacts.py"
: >"$TMP/order"
HOME="$TMP/home" \
  WORKSPACE_SWEEP_CLEANUP_SH="$TMP/cleanup.sh" \
  WORKSPACE_SWEEP_ARTIFACTS_PY="$TMP/artifacts.py" \
  DEV_SERVER_SWEEP_SH="$TMP/fail-sweep.sh" \
  SWEEP_ORDER="$TMP/order" \
  bash "$ROOT/.claude/scripts/workspace-sweep.sh" --trigger post-merge --repo-dir "$REPO" >"$TMP/sweep.out" 2>"$TMP/sweep.err"
rc=$?
[[ $rc -eq 0 ]] || fail "workspace sweep exited $rc after a dev-server sweep failure ($(cat "$TMP/sweep.err"))"
[[ $(cat "$TMP/order") == $'fail\nartifact' ]] || fail "sweep order was $(cat "$TMP/order" | tr '\n' ' ')"
HOME="$TMP/home" python3 -c 'import json,os,pathlib; home=pathlib.Path(os.environ["HOME"]); text=(home/".claude/workspace-sweep/runs.jsonl").read_text().strip().splitlines()[-1]; row=json.loads(text); assert row.get("dev_server_sweep")=="failed", row; assert not row.get("action"), row' \
  || fail "a dev-server sweep failure became an actionable workspace-sweep error"
: >"$TMP/order"
HOME="$TMP/home" \
  WORKSPACE_SWEEP_CLEANUP_SH="$TMP/cleanup.sh" \
  WORKSPACE_SWEEP_ARTIFACTS_PY="$TMP/artifacts.py" \
  DEV_SERVER_SWEEP_SH="$TMP/does-not-exist-sweep.sh" \
  SWEEP_ORDER="$TMP/order" \
  bash "$ROOT/.claude/scripts/workspace-sweep.sh" --trigger post-merge --repo-dir "$REPO" >"$TMP/sweep.out" 2>"$TMP/sweep.err"
rc=$?
[[ $rc -eq 0 ]] || fail "workspace sweep exited $rc when the dev-server helper was missing ($(cat "$TMP/sweep.err"))"
[[ $(cat "$TMP/order") == "artifact" ]] || fail "a missing helper skipped artifact cleanup: $(cat "$TMP/order" | tr '\n' ' ')"
HOME="$TMP/home" python3 -c 'import json,os,pathlib; home=pathlib.Path(os.environ["HOME"]); text=(home/".claude/workspace-sweep/runs.jsonl").read_text().strip().splitlines()[-1]; row=json.loads(text); assert row.get("dev_server_sweep")=="failed", row; assert row.get("dev_server_sweep")!="ok"; assert not row.get("action"), row' \
  || fail "a missing dev-server helper was reported as a successful stop"
cat >"$TMP/partial-sweep.sh" <<'EOF'
#!/bin/bash
printf '%s\n' '{"ok":true,"servers":[{"reason":"stop_failed"}]}'
exit 0
EOF
chmod 700 "$TMP/partial-sweep.sh"
: >"$TMP/order"
HOME="$TMP/home" \
  WORKSPACE_SWEEP_CLEANUP_SH="$TMP/cleanup.sh" \
  WORKSPACE_SWEEP_ARTIFACTS_PY="$TMP/artifacts.py" \
  DEV_SERVER_SWEEP_SH="$TMP/partial-sweep.sh" \
  SWEEP_ORDER="$TMP/order" \
  bash "$ROOT/.claude/scripts/workspace-sweep.sh" --trigger post-merge --repo-dir "$REPO" >"$TMP/sweep.out" 2>"$TMP/sweep.err"
rc=$?
[[ $rc -eq 0 ]] || fail "workspace sweep exited $rc after a partial dev-server stop ($(cat "$TMP/sweep.err"))"
[[ $(cat "$TMP/order") == "artifact" ]] || fail "a partial stop skipped artifact cleanup: $(cat "$TMP/order" | tr '\n' ' ')"
HOME="$TMP/home" python3 -c 'import json,os,pathlib; home=pathlib.Path(os.environ["HOME"]); text=(home/".claude/workspace-sweep/runs.jsonl").read_text().strip().splitlines()[-1]; row=json.loads(text); assert row.get("dev_server_sweep")=="failed", row' \
  || fail "a stop_failed row was recorded as a successful stop"
ok "a dev-server sweep failure does not block the workspace sweep"

# No locale in the environment: initdb and the server still get a valid one,
# and the wrapped command's environment is left alone.
LOCBIN="$TMP/locbin"
mkdir -p "$LOCBIN"
cat >"$LOCBIN/initdb" <<EOF
#!/usr/bin/env bash
printf 'initdb=%s\n' "\${LC_ALL-unset}" >>"$TMP/locale.log"
exec "$TMP/bin/initdb" "\$@"
EOF
cat >"$LOCBIN/postgres" <<EOF
#!/usr/bin/env bash
printf 'postgres=%s\n' "\${LC_ALL-unset}" >>"$TMP/locale.log"
exec "$TMP/bin/postgres" "\$@"
EOF
chmod +x "$LOCBIN/initdb" "$LOCBIN/postgres"
SCRATCH="$TMP/pad-locale"
mkdir -p "$SCRATCH"
: >"$TMP/locale.log"
env -u LC_ALL -u LANG THROWAWAY_PG_INITDB="$LOCBIN/initdb" THROWAWAY_PG_SERVER="$LOCBIN/postgres" \
  bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-locale" -- \
  bash -c 'printf "cmd=%s\n" "${LC_ALL-unset}"' >"$TMP/locale.out" 2>"$TMP/locale.err"
rc=$?
[[ $rc -eq 0 ]] || fail "wrapper failed with no locale set ($rc: $(cat "$TMP/locale.err"))"
[[ $(grep -c '^initdb=C$' "$TMP/locale.log") -eq 1 ]] || fail "initdb did not get a locale when none was set: $(tr '\n' ' ' <"$TMP/locale.log")"
[[ $(grep -c '^postgres=C$' "$TMP/locale.log") -eq 1 ]] || fail "the server did not get a locale when none was set: $(tr '\n' ' ' <"$TMP/locale.log")"
[[ $(cat "$TMP/locale.out") == "cmd=unset" ]] || fail "the wrapped command's locale was changed: $(cat "$TMP/locale.out")"
: >"$TMP/locale.log"
env -u LANG LC_ALL=en_US.UTF-8 THROWAWAY_PG_INITDB="$LOCBIN/initdb" THROWAWAY_PG_SERVER="$LOCBIN/postgres" \
  bash "$WRAP" --scratchpad "$SCRATCH" --session "sess-locale-b" -- true >/dev/null 2>"$TMP/locale.err"
[[ $(grep -c '=en_US.UTF-8$' "$TMP/locale.log") -eq 2 ]] || fail "a locale that was set was not passed through: $(tr '\n' ' ' <"$TMP/locale.log")"
ok "initdb and the server get a valid locale when the environment has none"

if [[ $FAIL -ne 0 ]]; then
  printf 'throwaway-pg.test.sh: failed\n' >&2
  exit 1
fi
printf 'throwaway-pg.test.sh: passed\n'
