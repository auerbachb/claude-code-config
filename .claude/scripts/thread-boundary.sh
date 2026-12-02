#!/usr/bin/env bash
# thread-boundary.sh — One-time close hint and fresh-thread advisory (issue #2605).
# catalog: utilities — Record a verified merge and print the one-time idle close hint or fresh-thread advisory
#
# PURPOSE
#   After a verified merge, a single-issue thread should hear once that it is
#   safe to close when nothing else is in flight. Starting an unrelated issue
#   in that same thread should hear once that a fresh thread would be cheaper,
#   then the work continues. Orchestration threads (/pm, /subagent) hear
#   neither. Nothing here blocks, and a line that already printed does not
#   print again.
#
#   No percentage threshold is involved. Compaction policy stays at task
#   boundaries; this script only marks the boundary after a merge.
#
# USAGE
#   thread-boundary.sh note-merge --session ID --issue N [--pr N]
#   thread-boundary.sh note-orchestration --session ID
#   thread-boundary.sh close-hint --session ID --in-flight N
#   thread-boundary.sh advise --session ID (--issue N | --new-work)
#   thread-boundary.sh --help | -h
#
#   --session ID     Thread id. Defaults to $CLAUDE_SESSION_ID. A missing id
#                    prints nothing and exits 0 (the caller must not stall).
#                    A malformed explicit id exits 2.
#   --issue N        Positive issue number.
#   --pr N           Positive PR number. Optional on note-merge.
#   --in-flight N    Count of other work still open. 0 is idle. Anything else
#                    suppresses the close hint and does not consume it.
#   --new-work       The next task is a new issue that has no number yet.
#
# EXIT CODES
#   0  recognized command, including a deliberate no-op
#   2  usage error
#
# OUTPUT
#   note-merge and note-orchestration print nothing.
#   close-hint prints one line, or nothing:
#     Safe to close this thread — nothing else is in flight.
#   advise prints one line, or nothing:
#     A fresh thread would be cheaper — issue #N already merged. Continuing here.
#
# STATE
#   One JSON file per session under $THREAD_BOUNDARY_DIR, or
#   ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/thread-boundary/ when that is unset.
#   Mode 0700 on the directory, 0600 on the file. jq is required to read or
#   write it; without jq the commands no-op and exit 0.
#
# Bash 3.2 compatible (macOS). Exchanging a dead lock uses python3 when it
# is installed, and perl's renameat2 syscall on Linux when python3 is not.
# Without either, a dead lock stays for a later caller that has one of them.
# The macOS /usr/bin/python3 that only opens the Command Line Tools installer
# is not executed.

set -euo pipefail

# Best-effort usage telemetry — must never change this script's exit contract
# (issue #1430); stderr muted BEFORE the append per issue #1406's ordering.
if [[ -n "${HOME:-}" ]]; then
  printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(basename "$0")" "${*//$'\n'/ }" 2>/dev/null >> "$HOME/.claude/script-usage.log" || true
fi

CLOSE_LINE='Safe to close this thread — nothing else is in flight.'

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
}

die_usage() {
  printf 'thread-boundary.sh: %s\n' "$1" >&2
  printf 'Run with --help for usage.\n' >&2
  exit 2
}

state_root() {
  if [[ -n "${THREAD_BOUNDARY_DIR:-}" ]]; then
    printf '%s\n' "$THREAD_BOUNDARY_DIR"
    return 0
  fi
  if [[ -n "${CLAUDE_CONFIG_DIR:-}" ]]; then
    printf '%s/thread-boundary\n' "$CLAUDE_CONFIG_DIR"
    return 0
  fi
  if [[ -n "${HOME:-}" ]]; then
    printf '%s/.claude/thread-boundary\n' "$HOME"
    return 0
  fi
  return 1
}

valid_session() {
  local sid="$1"
  [[ "$sid" =~ ^[A-Za-z0-9._:-]+$ ]] || return 1
  [[ ${#sid} -ge 1 && ${#sid} -le 200 ]] || return 1
  return 0
}

valid_num() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

require_jq() {
  command -v jq >/dev/null 2>&1
}

# 0 when this Darwin file is Apple's installer trampoline. Running it opens
# the Command Line Tools prompt. A real interpreter does not contain that text.
_python3_installer_stub() {
  local c="$1" os="$2"
  [[ "$os" == Darwin ]] || return 1
  grep -a -q 'xcode-select' "$c" 2>/dev/null
}

# 0 when c is an interpreter we can run. The Darwin installer trampoline is not.
_python3_ok() {
  local c="$1" os="$2"
  [[ -n "$c" && -x "$c" ]] || return 1
  _python3_installer_stub "$c" "$os" && return 1
  return 0
}

# python3 on PATH, or a standard install when PATH was narrowed.
# THREAD_BOUNDARY_NO_PYTHON=1 is test-only. Production leaves it unset.
_python3() {
  local c os
  [[ "${THREAD_BOUNDARY_NO_PYTHON:-}" == 1 ]] && return 1
  os=$(uname -s 2>/dev/null || true)
  c=$(command -v python3 2>/dev/null || true)
  if _python3_ok "$c" "$os"; then
    printf '%s\n' "$c"
    return 0
  fi
  for c in /usr/bin/python3 /usr/local/bin/python3 /opt/homebrew/bin/python3; do
    if _python3_ok "$c" "$os"; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  return 1
}

# 0 when both identities are comparable and different. A Linux tick value
# (t:) is not comparable with a wall-clock epoch (e: or a bare number left
# by an older lock). A format change must not mark a live owner stale.
_is_identity() {
  [[ "$1" =~ ^[0-9]+$ || "$1" =~ ^[te]:[0-9]+$ ]]
}

_identity_mismatch() {
  local recorded="$1" live="$2"
  if [[ "$recorded" == t:* && "$live" == t:* ]]; then
    [[ "${recorded#t:}" != "${live#t:}" ]]
    return
  fi
  if [[ "$recorded" == e:* && "$live" == e:* ]]; then
    [[ "${recorded#e:}" != "${live#e:}" ]]
    return
  fi
  if [[ "$recorded" =~ ^[0-9]+$ && "$live" =~ ^[0-9]+$ ]]; then
    [[ "$recorded" != "$live" ]]
    return
  fi
  if [[ "$recorded" =~ ^[0-9]+$ && "$live" == e:* ]]; then
    [[ "$recorded" != "${live#e:}" ]]
    return
  fi
  if [[ "$recorded" == e:* && "$live" =~ ^[0-9]+$ ]]; then
    [[ "${recorded#e:}" != "$live" ]]
    return
  fi
  return 1
}

# Process identity, or empty when it cannot be proven.
# Linux stores start ticks from /proc/pid/stat field 22 (t:). Those ticks are
# counted from boot, so a wall-clock step does not change them. Elsewhere ps
# lstart is an epoch (e:). A missing answer never steals a lock.
proc_start_epoch() {
  local pid="$1" rest ticks epoch py
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 0
  if [[ -r "/proc/$pid/stat" ]]; then
    rest=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null || true)
    ticks=$(printf '%s\n' "$rest" | awk '{print $20}' 2>/dev/null || true)
    if [[ "$ticks" =~ ^[0-9]+$ ]]; then
      printf 't:%s\n' "$ticks"
    fi
    return 0
  fi
  py=$(_python3 2>/dev/null || true)
  if [[ -n "$py" ]]; then
    epoch=$("$py" -c '
import datetime, subprocess, sys
pid = sys.argv[1]
try:
    raw = subprocess.check_output(["ps", "-o", "lstart=", "-p", pid], stderr=subprocess.DEVNULL)
except Exception:
    raise SystemExit(0)
text = " ".join(raw.decode("utf-8", "replace").split())
try:
    dt = datetime.datetime.strptime(text, "%a %b %d %H:%M:%S %Y")
except ValueError:
    raise SystemExit(0)
sys.stdout.write(str(int(dt.timestamp())))
' "$pid" 2>/dev/null || true)
    if [[ "$epoch" =~ ^[0-9]+$ ]]; then
      printf 'e:%s\n' "$epoch"
    fi
  fi
  return 0
}

# Wall-clock seconds, only for a pid file that has no identity line. Linux
# still derives this from btime. It is not stored and is not compared with t:.
_proc_start_seconds() {
  local pid="$1" id rest ticks btime clk
  id=$(proc_start_epoch "$pid" || true)
  if [[ "$id" == e:* ]]; then
    printf '%s\n' "${id#e:}"
    return 0
  fi
  if [[ "$id" != t:* || ! -r "/proc/$pid/stat" || ! -r /proc/stat ]]; then
    return 0
  fi
  rest=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null || true)
  ticks=$(printf '%s\n' "$rest" | awk '{print $20}' 2>/dev/null || true)
  btime=$(awk '/^btime /{print $2; exit}' /proc/stat 2>/dev/null || true)
  clk=$(getconf CLK_TCK 2>/dev/null || true)
  if [[ "$ticks" =~ ^[0-9]+$ && "$btime" =~ ^[0-9]+$ ]]; then
    [[ "$clk" =~ ^[1-9][0-9]*$ ]] || clk=100
    printf '%s\n' $((btime + ticks / clk))
  fi
  return 0
}

_write_owner_pid() {
  local dest="$1" start
  start=$(proc_start_epoch "$$" || true)
  if _is_identity "$start"; then
    printf '%s\n%s\n' "$$" "$start" >"$dest/pid" 2>/dev/null || true
  else
    printf '%s\n' "$$" >"$dest/pid" 2>/dev/null || true
  fi
}

lock_mtime() {
  local dir="$1" mtime
  mtime=$(stat -c %Y "$dir" 2>/dev/null || stat -f %m "$dir" 2>/dev/null || true)
  [[ "$mtime" =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$mtime"
}

lock_pid() {
  local lock="$1" pid
  pid=$(sed -n '1p' "$lock/pid" 2>/dev/null || true)
  pid=${pid//$'\r'/}
  printf '%s\n' "$pid"
}

dir_inode() {
  local ino
  ino=$(stat -c %i "$1" 2>/dev/null || stat -f %i "$1" 2>/dev/null || true)
  [[ "$ino" =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$ino"
}

# Publish this process into directory fd 8, opened on the mkdir inode. The
# pause happens after that check. A replacement at the same path is not the
# write target, and a recycled inode number is not this fd. Python writes
# with dir_fd. Without Python, /proc/self/fd/8/pid is the same openat. A
# path write is only the last resort, where neither of those exists.
_publish_pid() {
  local path="$1" born="$2" start_line="$3" hold fd_ino path_ino write_hold py os
  if [[ "${THREAD_BOUNDARY_ACQUIRE_PUBLISH_FAIL:-}" == 1 ]]; then
    return 1
  fi
  hold="${THREAD_BOUNDARY_ACQUIRE_PUBLISH_HOLD_SEC:-0}"
  [[ "$hold" =~ ^[0-9]+$ ]] || hold=0
  [[ "$hold" -le 30 ]] || hold=0
  write_hold="${THREAD_BOUNDARY_ACQUIRE_PUBLISH_WRITE_HOLD_SEC:-0}"
  [[ "$write_hold" =~ ^[0-9]+$ ]] || write_hold=0
  [[ "$write_hold" -le 30 ]] || write_hold=0
  os=$(uname -s 2>/dev/null || true)
  py=$(command -v python3 2>/dev/null || true)
  if _python3_ok "$py" "$os"; then
    "$py" -c 'import os, sys, time
path, born, hold, marker, pid, start, write_hold, write_marker = sys.argv[1:]
fd = 8
flags = os.O_RDONLY
if hasattr(os, "O_DIRECTORY"):
    flags |= os.O_DIRECTORY
try:
    ours = os.fstat(fd)
except OSError:
    raise SystemExit(1)
if str(ours.st_ino) != born:
    raise SystemExit(1)
def same_path():
    try:
        live = os.open(path, flags)
    except OSError:
        return False
    try:
        return os.path.samestat(ours, os.fstat(live))
    finally:
        os.close(live)
if not same_path():
    raise SystemExit(1)
seconds = int(hold)
if seconds > 0:
    open(marker, "w").close()
    time.sleep(seconds)
if not same_path():
    raise SystemExit(1)
try:
    wsec = int(write_hold)
except ValueError:
    wsec = 0
if 0 < wsec <= 30:
    open(write_marker, "w").close()
    time.sleep(wsec)
try:
    out = os.open("pid", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600, dir_fd=fd)
except OSError:
    raise SystemExit(1)
try:
    tagged = len(start) > 2 and start[0] in "te" and start[1] == ":" and start[2:].isdigit()
    if start.isdigit() or tagged:
        data = ("%s\n%s\n" % (pid, start)).encode()
    else:
        data = ("%s\n" % pid).encode()
    os.write(out, data)
finally:
    os.close(out)
' "$path" "$born" "$hold" "${path}.publish-holding" "$$" "$start_line" "$write_hold" "${path}.publish-write-holding" || return 1
    return 0
  fi
  path_ino=$(dir_inode "$path" || true)
  [[ "$path_ino" == "$born" ]] || return 1
  if [[ -e /proc/self/fd/8 ]]; then
    fd_ino=$(stat -L -c %i /proc/self/fd/8 2>/dev/null || true)
    [[ "$fd_ino" == "$born" ]] || return 1
  fi
  if [[ "$hold" -gt 0 ]]; then
    : >"${path}.publish-holding"
    sleep "$hold"
  fi
  path_ino=$(dir_inode "$path" || true)
  [[ "$path_ino" == "$born" ]] || return 1
  if [[ "$write_hold" -gt 0 ]]; then
    : >"${path}.publish-write-holding"
    sleep "$write_hold"
  fi
  if [[ "${THREAD_BOUNDARY_NO_PROC_FD:-}" != 1 && -e /proc/self/fd/8 ]]; then
    fd_ino=$(stat -L -c %i /proc/self/fd/8 2>/dev/null || true)
    [[ "$fd_ino" == "$born" ]] || return 1
    if [[ "$start_line" =~ ^[0-9]+$ || "$start_line" =~ ^[te]:[0-9]+$ ]]; then
      printf '%s\n%s\n' "$$" "$start_line" > /proc/self/fd/8/pid || return 1
    else
      printf '%s\n' "$$" > /proc/self/fd/8/pid || return 1
    fi
    return 0
  fi
  # No directory fd is left. A path write can land in a replacement.
  return 1
}

# 0 when the directory should be removed. A dead PID is removed immediately.
# No readable PID is stale once the directory is five seconds old, so a crash
# between mkdir and the pid write cannot wedge the session. One second is not
# enough: directory mtimes are whole seconds, so a lock a millisecond old can
# already look a second old and be stolen while its owner is still writing
# the pid (issue #2663). A live PID whose start time is not the one recorded,
# or that started after the directory, has been reused.
lock_is_stale() {
  local lock="$1" pid start live now mtime age
  pid=$(lock_pid "$lock")
  start=$(sed -n '2p' "$lock/pid" 2>/dev/null || true)
  start=${start//$'\r'/}
  if [[ "$pid" =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$pid" 2>/dev/null; then
    return 0
  fi
  if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]]; then
    mtime=$(lock_mtime "$lock" || true)
    now=$(date +%s 2>/dev/null || true)
    if [[ "$mtime" =~ ^[0-9]+$ && "$now" =~ ^[0-9]+$ ]]; then
      age=$((now - mtime))
      [[ "$age" -ge 5 ]] && return 0
    fi
    return 1
  fi
  live=$(proc_start_epoch "$pid" || true)
  if _is_identity "$live"; then
    if _is_identity "$start"; then
      _identity_mismatch "$start" "$live" && return 0
    else
      # Linux start ticks are not a wall clock. btime moves when the clock
      # steps, so a start time derived from ticks can look newer than the
      # lock mtime while this pid is still the owner. A live legacy lock
      # with no comparable identity stays. A dead pid was returned above.
      if [[ "$live" == t:* ]]; then
        return 1
      fi
      live=$(_proc_start_seconds "$pid" || true)
      if [[ "$live" =~ ^[0-9]+$ ]]; then
        mtime=$(lock_mtime "$lock" || true)
        if [[ "$mtime" =~ ^[0-9]+$ && "$live" -gt "$mtime" ]]; then
          return 0
        fi
      fi
    fi
  fi
  return 1
}

# Read-modify-write under a mkdir lock. Prints the file path on stdout.
# Returns 1 when the directory or the lock cannot be taken.
# Remove a lock only if it is still stale while this process holds the
# reclaim directory. Two waiters used to both pass lock_is_stale and then
# rm -rf, so the later rm deleted the lock the earlier waiter had just taken.
# 0 when this process still owns the gate it created.
_gate_is_ours() {
  local gate="$1" pid start live
  [[ -d "$gate" ]] || return 1
  pid=$(lock_pid "$gate")
  [[ "$pid" == "$$" ]] || return 1
  start=$(sed -n '2p' "$gate/pid" 2>/dev/null || true)
  start=${start//$'\r'/}
  if _is_identity "$start"; then
    live=$(proc_start_epoch "$$" || true)
    _identity_mismatch "$start" "$live" && return 1
  fi
  return 0
}

# Rename src onto a path that does not exist. An existing directory, including
# an empty one, stays put: replacing it would steal a pidless gate, and plain
# mv would move src inside it and refresh its mtime.
_rename_onto() {
  local src="$1" dest="$2" py os
  os=$(uname -s 2>/dev/null || true)
  py=$(_python3 2>/dev/null || true)
  if [[ -n "$py" ]]; then
    "$py" -c 'import os, sys
src, dest = sys.argv[1], sys.argv[2]
if os.environ.get("THREAD_BOUNDARY_RENAME_NO_SYSCALL") == "1":
    raise SystemExit(1)
try:
    import ctypes
    libc = ctypes.CDLL(None, use_errno=True)
    renameat2 = getattr(libc, "renameat2", None)
    if os.environ.get("THREAD_BOUNDARY_RENAME_NO_WRAPPER") == "1":
        renameat2 = None
    if renameat2 is not None:
        renameat2.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        if renameat2(-100, os.fsencode(src), -100, os.fsencode(dest), 1) == 0:
            raise SystemExit(0)
        raise SystemExit(1)
    if sys.platform.startswith("linux"):
        import platform
        nrs = {"x86_64": 316, "amd64": 316, "aarch64": 276, "arm64": 276, "riscv64": 276,
               "i386": 353, "i686": 353, "ppc64": 357, "ppc64le": 357, "s390x": 347}
        arm = platform.machine()
        nr = nrs.get(arm)
        if nr is None and arm.startswith("arm"):
            nr = 382
        if nr is not None:
            sc = libc.syscall
            sc.restype = ctypes.c_long
            sc.argtypes = [ctypes.c_long, ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
            if sc(nr, -100, os.fsencode(src), -100, os.fsencode(dest), 1) == 0:
                raise SystemExit(0)
            raise SystemExit(1)
    renamex_np = getattr(libc, "renamex_np", None)
    if renamex_np is not None:
        # RENAME_EXCL: do not replace a directory another caller published.
        renamex_np.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        if renamex_np(os.fsencode(src), os.fsencode(dest), 4) == 0:
            raise SystemExit(0)
        raise SystemExit(1)
except SystemExit:
    raise
except Exception:
    pass
# Neither renameat2 nor renamex_np could publish without replacing a
# directory another caller created. Do not use os.rename.
raise SystemExit(1)
' "$src" "$dest" 2>/dev/null && return 0
    return 1
  fi
  # No python. Linux uses renameat2 RENAME_NOREPLACE and does not fall
  # through. Elsewhere there is no atomic no-replace, so publication fails
  # closed. mv could replace an empty directory created after its check.
  if [[ "$os" == Linux ]]; then
    command -v perl >/dev/null 2>&1 || return 1
    case "$(uname -m 2>/dev/null || true)" in
      x86_64|amd64) base=316 ;;
      aarch64|arm64|riscv64) base=276 ;;
      i386|i686) base=353 ;;
      arm*) base=382 ;;
      ppc64*) base=357 ;;
      s390x) base=347 ;;
      *) return 1 ;;
    esac
    perl -e 'syscall($ARGV[0], -100, $ARGV[1], -100, $ARGV[2], 1) == 0 or exit 1' \
      "$base" "$src" "$dest" 2>/dev/null
    return
  fi
  return 1
}

# A live reclaim gate means the lock path may be empty only while its directory
# is held aside for the pid check. Another acquire must not keep a lock it
# creates in that gap.
_gate_blocks_acquire() {
  local gate="$1"
  [[ -d "$gate" ]] || return 1
  if lock_is_stale "$gate"; then
    return 1
  fi
  _gate_is_ours "$gate" && return 1
  return 0
}

# Swap two directories. The lock path stays occupied the whole time, so a
# contender cannot mkdir it while the pid is checked. Linux uses renameat2
# RENAME_EXCHANGE. macOS uses renamex_np RENAME_SWAP.
_exchange_dirs() {
  local src="$1" dest="$2" py nr
  py=$(_python3 2>/dev/null || true)
  if [[ -n "$py" ]]; then
    "$py" -c 'import ctypes, os, sys
src, dest = sys.argv[1], sys.argv[2]
libc = ctypes.CDLL(None, use_errno=True)
renameat2 = getattr(libc, "renameat2", None)
if os.environ.get("THREAD_BOUNDARY_RENAME_NO_WRAPPER") == "1":
    renameat2 = None
if renameat2 is not None:
    renameat2.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    if renameat2(-100, os.fsencode(src), -100, os.fsencode(dest), 2) == 0:
        raise SystemExit(0)
    raise SystemExit(1)
if sys.platform.startswith("linux"):
    import platform
    nrs = {"x86_64": 316, "amd64": 316, "aarch64": 276, "arm64": 276, "riscv64": 276,
           "i386": 353, "i686": 353, "ppc64": 357, "ppc64le": 357, "s390x": 347}
    arm = platform.machine()
    nr = nrs.get(arm)
    if nr is None and arm.startswith("arm"):
        nr = 382
    if nr is not None:
        sc = libc.syscall
        sc.restype = ctypes.c_long
        sc.argtypes = [ctypes.c_long, ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        if sc(nr, -100, os.fsencode(src), -100, os.fsencode(dest), 2) == 0:
            raise SystemExit(0)
        raise SystemExit(1)
renamex_np = getattr(libc, "renamex_np", None)
if renamex_np is not None:
    renamex_np.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if renamex_np(os.fsencode(src), os.fsencode(dest), 2) == 0:
        raise SystemExit(0)
raise SystemExit(1)
' "$src" "$dest" 2>/dev/null || return 1
    return 0
  fi
  command -v perl >/dev/null 2>&1 || return 1
  # These numbers are Linux renameat2. Darwin's uname -m is x86_64 or arm64,
  # and perl is always installed there, so the syscall must not run on macOS.
  [[ "$(uname -s 2>/dev/null || true)" == Linux ]] || return 1
  case "$(uname -m 2>/dev/null || true)" in
    x86_64|amd64) nr=316 ;;
    aarch64|arm64|riscv64) nr=276 ;;
    i386|i686) nr=353 ;;
    arm*) nr=382 ;;
    ppc64*) nr=357 ;;
    s390x) nr=347 ;;
    *) return 1 ;;
  esac
  perl -e 'syscall($ARGV[0], -100, $ARGV[1], -100, $ARGV[2], 2) == 0 or exit 1' \
    "$nr" "$src" "$dest" 2>/dev/null
}

# Remove a directory only when its inode is still the snapshot we checked.
# The path is exchanged with a placeholder, never left empty, and exchanged
# back when the inode is no longer that snapshot.
_retire_if_same() {
  local dir="$1" snap="$2" hold now
  hold="${dir}.hold.$$-$RANDOM"
  if ! mkdir "$hold" 2>/dev/null; then
    return 1
  fi
  printf '%s\n' "$$" >"$hold/pid" 2>/dev/null || true
  if ! _exchange_dirs "$hold" "$dir"; then
    rm -rf "$hold" 2>/dev/null || true
    return 1
  fi
  # The original directory now lives at $hold. $dir is the placeholder.
  _test_hold "${THREAD_BOUNDARY_LOCK_ASIDE_HOLD_SEC:-}" "${dir}.aside-holding"
  now=$(cat "$hold/pid" 2>/dev/null || true)
  pub=$(sed -n '1p' "$dir/pid" 2>/dev/null || true)
  pub=${pub//$'\r'/}
  if [[ "$now" == "$snap" ]] && lock_is_stale "$hold"; then
    if [[ "$pub" == "$$" ]]; then
      rm -rf "$hold" "$dir" 2>/dev/null || true
    else
      rm -rf "$hold" 2>/dev/null || true
    fi
    return 0
  fi
  _rollback_placeholder "$hold" "$dir" "$$" || return 1
  return 1
}

# The directory this process published. State is written only while that
# directory is still the public lock. A swap during cleanup does not leave
# this process allowed to update the session.
_commit_owns() {
  local lock="$1" now want
  want=$(sed -n '1p' "$ROOT/$SESSION.acquired-ino.$$" 2>/dev/null || true)
  want=${want//$'\r'/}
  now=$(dir_inode "$lock" || true)
  [[ -n "$want" && "$now" == "$want" && "$(lock_pid "$lock")" == "$$" ]]
}

# A live lock that this cleanup moved aside goes back on the public path.
# Its owner is the one release_lock may delete. The other directory stays.
_restore_live_aside() {
  local hold="$1" dir="$2" now="$3"
  if [[ "$now" =~ ^[1-9][0-9]*$ ]] && kill -0 "$now" 2>/dev/null; then
    _exchange_dirs "$hold" "$dir" || true
  fi
}

# Swap a placeholder back, then delete it only when it is still ours.
# Exchange only while the public path is still that placeholder. Two live
# directories are not swapped, so a lock acquired on the public path stays there.
_rollback_placeholder() {
  local hold="$1" dir="$2" mark="$3" now pub tries nonce
  tries=0
  while true; do
    now=$(sed -n '1p' "$hold/pid" 2>/dev/null || true)
    now=${now//$'\r'/}
    pub=$(sed -n '1p' "$dir/pid" 2>/dev/null || true)
    pub=${pub//$'\r'/}
    if [[ "$now" == "$mark" ]]; then
      rm -rf "$hold" 2>/dev/null || true
      return 0
    fi
    if [[ "$pub" != "$mark" ]]; then
      _restore_live_aside "$hold" "$dir" "$now"
      return 1
    fi
    _test_wait_release "${THREAD_BOUNDARY_ROLLBACK_WAIT:-}" "${dir}.rollback-holding"
    pub=$(sed -n '1p' "$dir/pid" 2>/dev/null || true)
    pub=${pub//$'\r'/}
    if [[ "$pub" != "$mark" ]]; then
      _restore_live_aside "$hold" "$dir" "$now"
      return 1
    fi
    _test_wait_release "${THREAD_BOUNDARY_ROLLBACK_TAKE_WAIT:-}" "${dir}.rollback-take-holding"
    if ! _exchange_dirs "$hold" "$dir"; then
      tries=$((tries + 1))
      if [[ "$tries" -gt 40 ]]; then
        return 1
      fi
      sleep 0.05
      continue
    fi
    now=$(sed -n '1p' "$hold/pid" 2>/dev/null || true)
    now=${now//$'\r'/}
    if [[ "$now" != "$mark" ]]; then
      nonce="swap-$$-$RANDOM"
      printf '%s\n' "$nonce" >"$dir/swap-nonce" 2>/dev/null || true
      _test_wait_release "${THREAD_BOUNDARY_ROLLBACK_SWAP_WAIT:-}" "${dir}.rollback-swap-holding"
      if [[ "$(sed -n '1p' "$dir/swap-nonce" 2>/dev/null || true)" == "$nonce" ]]; then
        _exchange_dirs "$hold" "$dir" || true
      elif [[ ! -e "$dir" && ! -L "$dir" ]]; then
        # The public path is gone. noreplace publishes this directory only
        # when the path is still absent, so it cannot land inside a new lock.
        _rename_onto "$hold" "$dir" || true
      fi
      return 1
    fi
    tries=$((tries + 1))
    if [[ "$tries" -gt 40 ]]; then
      return 1
    fi
  done
}

# Drop a gate this process marked. A check then rm of the public path deletes
# a successor that exchanged in after the check. Move the public directory
# aside and delete it only when it still carries this nonce. Otherwise put
# that directory back and delete only the placeholder.
_release_ours() {
  local dir="$1" nonce="$2" aside mark
  [[ -n "$nonce" ]] || return 0
  [[ "$(sed -n '1p' "$dir/release-nonce" 2>/dev/null || true)" == "$nonce" ]] || return 0
  _test_wait_release "${THREAD_BOUNDARY_RELEASE_OURS_WAIT:-}" "${dir}.release-ours-holding.$$"
  aside="${dir}.rel.$$-$RANDOM"
  if ! mkdir "$aside" 2>/dev/null; then
    return 0
  fi
  mark="gone-$$-$RANDOM"
  printf '%s\n' "999999" >"$aside/pid" 2>/dev/null || { rm -rf "$aside" 2>/dev/null || true; return 0; }
  printf '%s\n' "$mark" >"$aside/release-nonce" 2>/dev/null || { rm -rf "$aside" 2>/dev/null || true; return 0; }
  if ! _exchange_dirs "$aside" "$dir"; then
    rm -rf "$aside" 2>/dev/null || true
    return 0
  fi
  if [[ "$(sed -n '1p' "$aside/release-nonce" 2>/dev/null || true)" == "$nonce" ]]; then
    rm -rf "$aside" 2>/dev/null || true
    # The public path is the placeholder just published. A successor can
    # exchange onto it after this check. The pause is that interval. Move
    # the path only if it still carries the marker, and put it back if the
    # moved directory is not the placeholder.
    if [[ "$(sed -n '1p' "$dir/release-nonce" 2>/dev/null || true)" == "$mark" ]]; then
      _test_wait_release "${THREAD_BOUNDARY_RELEASE_TRASH_WAIT:-}" "${dir}.release-trash-holding.$$"
      if [[ "$(sed -n '1p' "$dir/release-nonce" 2>/dev/null || true)" == "$mark" ]]; then
        # After the nonce check, before the move. A successor exchanged in
        # here is what mv carries away.
        _test_wait_release "${THREAD_BOUNDARY_RELEASE_MV_WAIT:-}" "${dir}.release-mv-holding.$$"
        trash="${dir}.trash.$$-$RANDOM"
        if mv "$dir" "$trash" 2>/dev/null; then
          # After the move, before putting a foreign directory back. A new
          # gate can appear on the public path in this gap.
          _test_wait_release "${THREAD_BOUNDARY_RELEASE_RESTORE_WAIT:-}" "${dir}.release-restore-holding.$$"
          if [[ "$(sed -n '1p' "$trash/release-nonce" 2>/dev/null || true)" == "$mark" ]]; then
            rm -rf "$trash" 2>/dev/null || true
          elif [[ ! -e "$dir" && ! -L "$dir" ]]; then
            mv "$trash" "$dir" 2>/dev/null || true
          else
            # The public path was recreated. Exchange so the directory we
            # moved is public again, and leave the new one aside.
            _exchange_dirs "$trash" "$dir" || true
          fi
        fi
      fi
    fi
    return 0
  fi
  if [[ "$(sed -n '1p' "$dir/release-nonce" 2>/dev/null || true)" == "$mark" ]]; then
    _exchange_dirs "$aside" "$dir" || true
  fi
  if [[ "$(sed -n '1p' "$aside/release-nonce" 2>/dev/null || true)" == "$mark" ]]; then
    rm -rf "$aside" 2>/dev/null || true
  fi
}

_test_hold() {
  local hold="$1" marker="$2"
  if [[ "$hold" =~ ^[0-9]+$ ]] && [[ "$hold" -le 30 ]]; then
    : >"$marker" 2>/dev/null || true
    sleep "$hold"
  fi
}

# Test-only. Wait until the test writes marker.release, so cleanup cannot
# finish before the replacement the test is installing is held.
_test_wait_release() {
  local flag="$1" marker="$2" i
  [[ "$flag" == 1 ]] || return 0
  : >"$marker" 2>/dev/null || true
  i=0
  while [[ ! -f "${marker}.release" ]]; do
    i=$((i + 1))
    if [[ "$i" -gt 200 ]]; then
      echo "thread-boundary: test wait timed out: $marker" >&2
      if [[ -n "${ROOT:-}" && -n "${SESSION:-}" ]]; then
        : >"$ROOT/$SESSION.wait-timed-out"
      fi
      exit 1
    fi
    sleep 0.05
  done
}

# Take the sibling claim directory. It is not inside the gate: creating it
# must not refresh the gate mtime, or a pidless gate would stop looking stale.
# A dead claim is retired only when the moved directory is still that claim.
# The pid is written before return.
_take_closed() {
  local closed="$1" snap nonce
  nonce="claim-$$-$RANDOM"
  if mkdir "$closed" 2>/dev/null; then
    _write_owner_pid "$closed"
    printf '%s\n' "$nonce" >"$closed/release-nonce" 2>/dev/null || true
    printf '%s\n' "$nonce" >"${closed}.owner-nonce.$$" 2>/dev/null || true
    return 0
  fi
  if ! lock_is_stale "$closed"; then
    return 1
  fi
  snap=$(cat "$closed/pid" 2>/dev/null || true)
  _test_hold "${THREAD_BOUNDARY_CLAIM_RENAME_HOLD_SEC:-}" "${closed}.renaming.$$"
  _test_wait_release "${THREAD_BOUNDARY_CLAIM_RENAME_WAIT:-}" "${closed}.renaming.$$"
  if ! _retire_if_same "$closed" "$snap"; then
    : >"${closed}.rename-done.$$" 2>/dev/null || true
    return 1
  fi
  if ! mkdir "$closed" 2>/dev/null; then
    return 1
  fi
  _write_owner_pid "$closed"
  printf '%s\n' "$nonce" >"$closed/release-nonce" 2>/dev/null || true
  printf '%s\n' "$nonce" >"${closed}.owner-nonce.$$" 2>/dev/null || true
  _test_hold "${THREAD_BOUNDARY_CLAIM_HELD_HOLD_SEC:-}" "${closed}.published-holding"
  return 0
}

# One waiter may move a dead gate aside. The claim records this process.
# The rename runs only when the moved gate is still the snapshot from the
# last check, so an owner that appears during the pause keeps the gate.
_drop_stale_gate() {
  local gate="$1" claim="${1}.closed" hold snap now cnonce
  [[ -d "$gate" ]] || return 1
  if ! lock_is_stale "$gate"; then
    return 1
  fi
  if ! _take_closed "$claim"; then
    return 1
  fi
  if ! lock_is_stale "$gate"; then
    cnonce=$(sed -n '1p' "${claim}.owner-nonce.$$" 2>/dev/null || true)
    _release_ours "$claim" "$cnonce"
    return 1
  fi
  snap=$(cat "$gate/pid" 2>/dev/null || true)
  hold="${THREAD_BOUNDARY_GATE_DROP_HOLD_SEC:-}"
  if [[ "$hold" =~ ^[0-9]+$ ]] && [[ "$hold" -le 30 ]]; then
    sleep "$hold"
  fi
  now=$(cat "$gate/pid" 2>/dev/null || true)
  if [[ "$now" != "$snap" ]] || ! lock_is_stale "$gate"; then
    cnonce=$(sed -n '1p' "${claim}.owner-nonce.$$" 2>/dev/null || true)
    _release_ours "$claim" "$cnonce"
    return 1
  fi
  _test_hold "${THREAD_BOUNDARY_GATE_DROP_RENAME_HOLD_SEC:-}" "${gate}.renaming"
  _retire_if_same "$gate" "$snap" || true
  cnonce=$(sed -n '1p' "${claim}.owner-nonce.$$" 2>/dev/null || true)
  _release_ours "$claim" "$cnonce"
  return 1
}

reclaim_stale() {
  local lock="$1" gate="${1}.reclaim" stage start hold snap now gnonce
  # Publish the gate with its pid already inside. A mkdir that is visible
  # before the pid write is a pidless gate, and a waiter can remove it.
  stage="${gate}.staging.$$-$RANDOM"
  if ! mkdir "$stage" 2>/dev/null; then
    return 1
  fi
  gnonce="gate-$$-$RANDOM"
  _write_owner_pid "$stage"
  printf '%s\n' "$gnonce" >"$stage/release-nonce" 2>/dev/null || true
  if ! _rename_onto "$stage" "$gate"; then
    rm -rf "$stage" 2>/dev/null || true
    _drop_stale_gate "$gate" || true
    return 1
  fi
  if lock_is_stale "$lock"; then
    snap=$(cat "$lock/pid" 2>/dev/null || true)
    # The pause is before the rename. The rename keeps the lock only when
    # the moved directory is still that snapshot.
    hold="${THREAD_BOUNDARY_RECLAIM_HOLD_SEC:-}"
    if [[ "$hold" =~ ^[0-9]+$ ]] && [[ "$hold" -le 30 ]]; then
      sleep "$hold"
    fi
    now=$(cat "$lock/pid" 2>/dev/null || true)
    if _gate_is_ours "$gate" && [[ "$now" == "$snap" ]] && lock_is_stale "$lock"; then
      _test_hold "${THREAD_BOUNDARY_LOCK_RENAME_HOLD_SEC:-}" "${lock}.renaming"
      _retire_if_same "$lock" "$snap" || true
    fi
  fi
  _release_ours "$gate" "$gnonce"
}

# Write into the directory held on fd 8, not into whatever path is there now.
_write_through_fd() {
  local text="$1" py
  py=$(_python3 2>/dev/null || true)
  if [[ -n "$py" ]]; then
    "$py" -c 'import os, sys
text = sys.argv[1]
fd = 8
try:
    out = os.open("pid", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600, dir_fd=fd)
except OSError:
    raise SystemExit(1)
try:
    os.write(out, (text + "\n").encode())
finally:
    os.close(out)
' "$text" || return 1
    return 0
  fi
  if [[ -e /proc/self/fd/8 ]]; then
    printf '%s\n' "$text" > /proc/self/fd/8/pid || return 1
    return 0
  fi
  return 1
}

# 0 when the path is still the directory held on fd 8.
_fd_matches_path() {
  local path="$1" py fd_id path_id
  py=$(_python3 2>/dev/null || true)
  if [[ -n "$py" ]]; then
    "$py" -c 'import os, sys
path = sys.argv[1]
flags = os.O_RDONLY
if hasattr(os, "O_DIRECTORY"):
    flags |= os.O_DIRECTORY
try:
    ours = os.fstat(8)
    live = os.open(path, flags)
except OSError:
    raise SystemExit(1)
try:
    raise SystemExit(0 if os.path.samestat(ours, os.fstat(live)) else 1)
finally:
    os.close(live)
' "$path" && return 0
    return 1
  fi
  [[ -e /proc/self/fd/8 ]] || return 1
  fd_id=$(stat -L -c '%d:%i' /proc/self/fd/8 2>/dev/null || true)
  path_id=$(stat -c '%d:%i' "$path" 2>/dev/null || stat -f '%d:%i' "$path" 2>/dev/null || true)
  [[ -n "$fd_id" && "$fd_id" == "$path_id" ]]
}

# Remove dir only when it still holds snap. The path is exchanged, never
# deleted by name, and exchanged back when the content changed.
_drop_if_content() {
  local dir="$1" snap="$2" hold now
  hold="${dir}.hold.$$-$RANDOM"
  if ! mkdir "$hold" 2>/dev/null; then
    return 1
  fi
  printf '%s\n' "keep-$$" >"$hold/pid" 2>/dev/null || true
  if ! _exchange_dirs "$hold" "$dir"; then
    rm -rf "$hold" 2>/dev/null || true
    return 1
  fi
  # The public path is the placeholder. A pause here must not let cleanup
  # delete a lock someone else published in its place.
  _test_hold "${THREAD_BOUNDARY_DROP_EXCHANGED_HOLD_SEC:-}" "${dir}.drop-exchanged-holding"
  now=$(sed -n '1p' "$hold/pid" 2>/dev/null || true)
  now=${now//$'\r'/}
  pub=$(sed -n '1p' "$dir/pid" 2>/dev/null || true)
  pub=${pub//$'\r'/}
  # After the pid read. The public path is not deleted: a placeholder stays
  # for the five-second recovery, and a replacement published here stays too.
  _test_hold "${THREAD_BOUNDARY_DROP_DECIDE_HOLD_SEC:-}" "${dir}.drop-decide-holding"
  if [[ "$now" == "$snap" && "$pub" == "keep-$$" ]]; then
    rm -rf "$hold" 2>/dev/null || true
    return 0
  fi
  if [[ "$now" == "$snap" ]]; then
    rm -rf "$hold" 2>/dev/null || true
    return 0
  fi
  _rollback_placeholder "$hold" "$dir" "keep-$$" || return 1
  return 1
}

# Drop the directory on fd 8 only when the lock path is still that directory.
# A replacement stays. A pidless directory that cannot be named safely is left
# for the five-second recovery.
_drop_held_lock() {
  local lock="$1" nonce
  nonce="drop-$$-$RANDOM"
  if ! _write_through_fd "$nonce"; then
    exec 8<&-
    return 0
  fi
  _test_hold "${THREAD_BOUNDARY_DROP_HOLD_SEC:-}" "${lock}.drop-holding"
  if _fd_matches_path "$lock" && [[ "$(lock_pid "$lock")" == "$nonce" ]]; then
    # After both checks, before the exchange. A replacement installed here
    # must survive cleanup.
    _test_hold "${THREAD_BOUNDARY_DROP_AFTER_HOLD_SEC:-}" "${lock}.drop-after-holding"
    _test_wait_release "${THREAD_BOUNDARY_DROP_AFTER_WAIT:-}" "${lock}.drop-after-holding"
    _drop_if_content "$lock" "$nonce" || true
  fi
  exec 8<&-
}

# Exchange the lock only while this process still owns the gate and the
# public lock is still the dead pid we checked. A gate moved aside after
# that check must not take the live owner off the public path.
_exchange_lock_if_gate() {
  local hold="$1" lock="$2" gate="$3" pid="$4"
  [[ "$(lock_pid "$gate")" == "$$" ]] || return 1
  [[ "$(lock_pid "$lock")" == "$pid" ]] || return 1
  kill -0 "$pid" 2>/dev/null && return 1
  _exchange_dirs "$hold" "$lock"
}

# Delete the aside only when it is still the dead directory. If a displaced
# restorer swapped the live owner onto this path, put that owner back.
_finish_dead_hold() {
  local hold="$1" lock="$2" pid="$3"
  if [[ "$(lock_pid "$hold")" == "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
    rm -rf "$hold" 2>/dev/null || true
    return 0
  fi
  if [[ "$(lock_pid "$lock")" == "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
    _exchange_dirs "$hold" "$lock" || true
    if [[ "$(lock_pid "$hold")" == "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
      rm -rf "$hold" 2>/dev/null || true
    fi
  fi
}

# A reclaimer that dies after exchanging a lock leaves its pid on the public
# path and the previous directory at $lock.hold.<pid>-*. If that directory is
# still a live owner, put it back. A dead aside is left for normal reclaim.
_restore_abandoned_exchange() {
  local lock="$1" pid hold gate aside pub ph gnonce
  pid=$(lock_pid "$lock")
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
  kill -0 "$pid" 2>/dev/null && return 1
  # One restorer exchanges and deletes. A second exchange would put the live
  # lock aside again, and the first cleanup could then delete it.
  gate="${lock}.restore"
  if mkdir "$gate" 2>/dev/null; then
    gnonce="gate-$$-$RANDOM"
    printf '%s\n' "$$" >"$gate/pid" 2>/dev/null || true
    printf '%s\n' "$gnonce" >"$gate/release-nonce" 2>/dev/null || true
  else
    # A restorer that died before the exchange leaves this gate. Take it
    # only when that restorer is gone, then put the live aside back.
    if ! lock_is_stale "$gate"; then
      return 1
    fi
    _test_hold "${THREAD_BOUNDARY_RESTORE_STALE_HOLD_SEC:-}" "${lock}.restore-stale-holding.$$"
    _test_wait_release "${THREAD_BOUNDARY_RESTORE_STALE_WAIT:-}" "${lock}.restore-stale-holding.$$"
    # Exchange our placeholder in. Do not rm the gate by name: another
    # waiter may have published a new one after the stale check.
    ph="${gate}.ph.$$-$RANDOM"
    if ! mkdir "$ph" 2>/dev/null; then
      return 1
    fi
    gnonce="gate-$$-$RANDOM"
    printf '%s\n' "$$" >"$ph/pid" 2>/dev/null || true
    printf '%s\n' "$gnonce" >"$ph/release-nonce" 2>/dev/null || true
    if ! _exchange_dirs "$ph" "$gate"; then
      rm -rf "$ph" 2>/dev/null || true
      return 1
    fi
    # The name is ours only while it still carries this pid. A live
    # directory left aside belongs to a waiter that will see the loss
    # and stop. Swapping it back would restore a waiter that already left.
    if [[ "$(lock_pid "$gate")" != "$$" ]]; then
      if lock_is_stale "$ph"; then
        rm -rf "$ph" 2>/dev/null || true
      fi
      return 1
    fi
    rm -rf "$ph" 2>/dev/null || true
  fi
  _test_hold "${THREAD_BOUNDARY_RESTORE_GATE_HOLD_SEC:-}" "${lock}.restore-gate-holding"
  if [[ "$(lock_pid "$gate")" != "$$" ]]; then
    return 1
  fi
  if [[ "$(lock_pid "$lock")" != "$pid" ]] || kill -0 "$pid" 2>/dev/null; then
    _release_ours "$gate" "$gnonce"
    return 1
  fi
  for hold in "$lock".hold."$pid"-*; do
    [[ -d "$hold" ]] || continue
    if lock_is_stale "$hold"; then
      continue
    fi
    if [[ "$(lock_pid "$gate")" != "$$" ]]; then
      return 1
    fi
    _test_wait_release "${THREAD_BOUNDARY_RESTORE_EXCHANGE_WAIT:-}" "${lock}.restore-exchange-holding.$$"
    if [[ "$(lock_pid "$gate")" != "$$" ]]; then
      return 1
    fi
    if [[ "$(lock_pid "$lock")" != "$pid" ]] || kill -0 "$pid" 2>/dev/null; then
      _release_ours "$gate" "$gnonce"
      return 1
    fi
    # After those checks, before the lock exchange. A gate release can
    # move this gate aside during the pause. The exchange re-reads the
    # gate and does not run when it is no longer ours.
    _test_wait_release "${THREAD_BOUNDARY_RESTORE_COMMIT_WAIT:-}" "${lock}.restore-commit-holding.$$"
    if ! _exchange_lock_if_gate "$hold" "$lock" "$gate" "$pid"; then
      _release_ours "$gate" "$gnonce"
      return 1
    fi
    _test_hold "${THREAD_BOUNDARY_RESTORE_HOLD_SEC:-}" "${lock}.restore-holding"
    _test_wait_release "${THREAD_BOUNDARY_RESTORE_CLEANUP_WAIT:-}" "${lock}.restore-cleanup-holding.$$"
    # Decide from the directories as they are now. A pid read from before
    # this wait must not choose the exchange or the delete.
    if [[ "$(lock_pid "$gate")" != "$$" ]]; then
      return 1
    fi
    aside=$(lock_pid "$hold")
    pub=$(lock_pid "$lock")
    if [[ "$aside" == "$pid" && "$(lock_pid "$hold")" == "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
      # After the decision to delete, before the delete. Another restorer
      # can exchange the live owner onto this path during the pause.
      _test_wait_release "${THREAD_BOUNDARY_RESTORE_DELETE_WAIT:-}" "${lock}.restore-delete-holding.$$"
      _finish_dead_hold "$hold" "$lock" "$pid"
      _release_ours "$gate" "$gnonce"
      return 0
    fi
    pub=$(lock_pid "$lock")
    if [[ "$pub" == "$pid" && "$(lock_pid "$gate")" == "$$" ]]; then
      _exchange_dirs "$hold" "$lock" || true
    fi
    _release_ours "$gate" "$gnonce"
    return 1
  done
  _release_ours "$gate" "$gnonce"
  return 1
}

acquire() {
  local root="$1" sid="$2" lock i start stage born now_ino
  mkdir -p "$root" 2>/dev/null || return 1
  chmod 700 "$root" 2>/dev/null || true
  lock="$root/.lock-$sid"
  # The start time does not depend on the lock. Computing it before mkdir
  # keeps the gap between the winning mkdir and the pid write to one printf.
  # On macOS that computation spawns python3 and ps, long enough for a waiter
  # to steal the lock if it happens while the lock is already held.
  start=$(proc_start_epoch "$$" || true)
  i=0
  while true; do
    # Open a private directory before its name is the lock path. A waiter
    # cannot replace that directory before this fd refers to it.
    stage="${lock}.born.$$-$RANDOM"
    if [[ ! -e "$lock" ]] && mkdir "$stage" 2>/dev/null; then
      # The pause is before the fd open. The lock path does not exist yet,
      # so a waiter cannot hand this caller a replacement directory to open.
      _test_hold "${THREAD_BOUNDARY_ACQUIRE_BEFORE_OPEN_HOLD_SEC:-}" "${lock}.before-open-holding"
      if exec 8<"$stage"; then
        born=$(dir_inode "$stage" || true)
        _test_wait_release "${THREAD_BOUNDARY_BEFORE_RENAME_WAIT:-}" "${lock}.before-rename-holding"
        if _rename_onto "$stage" "$lock"; then
          # A test may pause here, before the gate check. The lock path is not
          # vacant during a live restore, so this rename does not succeed then.
          _test_hold "${THREAD_BOUNDARY_ACQUIRE_AFTER_MKDIR_HOLD_SEC:-}" "${lock}.mkdir-holding"
          # The previous directory may be aside for its pid check. Keeping this
          # one would let two owners update the session.
          if _gate_blocks_acquire "$lock.reclaim"; then
            _drop_held_lock "$lock"
          else
            # A pidless owner can be swapped out before it publishes. The pid
            # must land in the directory this mkdir created, or this caller
            # does not own the session.
            _test_hold "${THREAD_BOUNDARY_ACQUIRE_AFTER_GATE_HOLD_SEC:-}" "${lock}.gate-holding"
            now_ino=$(dir_inode "$lock" || true)
            if [[ -n "$born" && "$now_ino" == "$born" ]] && _publish_pid "$lock" "$born" "$start"; then
              now_ino=$(dir_inode "$lock" || true)
              if [[ "$now_ino" == "$born" && "$(lock_pid "$lock")" == "$$" ]]; then
                break
              fi
            fi
            _drop_held_lock "$lock"
          fi
        else
          exec 8<&-
          rm -rf "$stage" 2>/dev/null || true
        fi
      else
        rm -rf "$stage" 2>/dev/null || true
      fi
    elif _restore_abandoned_exchange "$lock"; then
      :
    elif [[ -d "$lock.restore" ]] && ! lock_is_stale "$lock.restore"; then
      :
    elif lock_is_stale "$lock"; then
      reclaim_stale "$lock" || true
      if [[ ! -d "$lock" ]]; then
        continue
      fi
    fi
    i=$((i + 1))
    # 0.05s * 120 is past the five-second pidless threshold, so one call
    # still recovers a lock whose owner died before writing a pid. A fresh
    # pidless lock is not removed here: the age check above is the only reclaim.
    if [[ "$i" -gt 120 ]]; then
      return 1
    fi
    sleep 0.05
  done
  _test_hold "${THREAD_BOUNDARY_ACQUIRE_HELD_HOLD_SEC:-}" "${lock}.held-holding"
  now_ino=$(dir_inode "$lock" || true)
  if [[ "$(lock_pid "$lock")" != "$$" || "$now_ino" != "$born" ]]; then
    return 1
  fi
  printf '%s\n' "$born" >"$root/$sid.acquired-ino.$$" || return 1
  printf '%s\n' "$root/$sid.json"
}

_publish_owned_state() {
  local root="$1" sid="$2" lock="$3" py
  # The pause is after this check and before the copy. The copy itself
  # writes only while directory fd 9 is still the public lock, so a
  # release that lands during the pause is left in place.
  _commit_owns "$lock" || return 0
  _test_wait_release "${THREAD_BOUNDARY_RELEASE_AFTER_WAIT:-}" "$lock.release-after-holding"
  py=$(_python3 2>/dev/null || true)
  if [[ -n "$py" ]]; then
    "$py" -c 'import os, sys
dest, lock, owner = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    mine = os.fstat(9)
    public = os.stat(lock)
except OSError:
    sys.exit(0)
if (mine.st_ino, mine.st_dev) != (public.st_ino, public.st_dev):
    sys.exit(0)
try:
    pid = open(os.path.join(lock, "pid"), "r").readline().strip()
except OSError:
    sys.exit(0)
if pid != owner:
    sys.exit(0)
data = os.read(os.open("state", os.O_RDONLY, dir_fd=9), 1 << 20)
fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.write(fd, data)
os.close(fd)
os.chmod(dest, 0o600)
' "$root/$sid.json" "$lock" "$$" 2>/dev/null || true
    return 0
  fi
  if [[ -f /proc/self/fd/9/state ]]; then
    [[ "$(dir_inode /proc/self/fd/9/)" == "$(dir_inode "$lock")" && "$(lock_pid "$lock")" == "$$" ]] || return 0
    cp /proc/self/fd/9/state "$root/$sid.json" 2>/dev/null || true
    chmod 600 "$root/$sid.json" 2>/dev/null || true
  fi
}

release_lock() {
  local root="$1" sid="$2" lock
  lock="$root/.lock-$sid"
  # The session file lives in this process's directory. Copy it out only
  # while that directory is still the public lock. The pause is after the
  # ownership check; a commit that lands during the pause stays.
  if _commit_owns "$lock"; then
    _test_wait_release "${THREAD_BOUNDARY_RELEASE_COPY_WAIT:-}" "$lock.release-copy-holding"
    if _commit_owns "$lock"; then
      # After the second ownership check, before the shared-file copy.
      # The next owner can commit and release during this pause. There is
      # then no public state file to restore, so the copy must not run.
      _test_wait_release "${THREAD_BOUNDARY_RELEASE_PUBLISH_WAIT:-}" "$lock.release-publish-holding"
      if _commit_owns "$lock"; then
        _publish_owned_state "$root" "$sid" "$lock"
      fi
    fi
  fi
  exec 9<&- 2>/dev/null || true
  [[ "$(lock_pid "$lock")" == "$$" ]] || return 0
  rm -rf "$lock" 2>/dev/null || true
}

read_state() {
  local path="$1"
  if [[ -f "$path" ]]; then
    jq -c '.' "$path" 2>/dev/null && return 0
  fi
  printf '%s\n' '{"orchestration":false,"last_merged_issue":null,"last_merged_pr":null,"close_hint_emitted":false,"advisory_emitted":false}'
}

write_state() {
  local path="$1" json="$2" lock want now py
  lock="$ROOT/.lock-$SESSION"
  _commit_owns "$lock" || return 1
  # Open the directory we just proved we own. The fd stays on that inode
  # when a swap moves it aside, so the write cannot land in the new owner's
  # directory. The shared file is copied out at release, and only while
  # this directory is still the public lock.
  exec 9<"$lock" || return 1
  want=$(sed -n '1p' "$ROOT/$SESSION.acquired-ino.$$" 2>/dev/null || true)
  want=${want//$'\r'/}
  now=$(dir_inode /proc/self/fd/9/ || true)
  if [[ -z "$now" ]]; then
    py=$(_python3 2>/dev/null || true)
    if [[ -n "$py" ]]; then
      now=$("$py" -c 'import os; print(os.fstat(9).st_ino)' 2>/dev/null || true)
    fi
  fi
  if [[ -z "$want" || "$now" != "$want" ]]; then
    exec 9<&-
    return 1
  fi
  if [[ -d /proc/self/fd ]]; then
    printf '%s\n' "$json" > /proc/self/fd/9/state || return 1
  else
    py=$(_python3 2>/dev/null || true)
    if [[ -z "$py" ]]; then
      exec 9<&-
      return 1
    fi
    "$py" -c 'import os, sys
os.write(os.open("state", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600, dir_fd=9), (sys.argv[1] + "\n").encode())' "$json" || return 1
  fi
  _test_wait_release "${THREAD_BOUNDARY_COMMIT_WRITE_WAIT:-}" "$ROOT/.lock-$SESSION.commit-write-holding"
}

SESSION=""
ISSUE=""
PR=""
IN_FLIGHT=""
NEW_WORK=0
COMMAND=""

if [[ $# -eq 0 ]]; then
  die_usage "a command is required"
fi

case "$1" in
  -h|--help) usage; exit 0 ;;
  note-merge|note-orchestration|close-hint|advise) COMMAND="$1"; shift ;;
  *) die_usage "unknown command: $1" ;;
esac

while [[ $# -gt 0 ]]; do
  case "$1" in
    --session)
      [[ $# -ge 2 ]] || die_usage "--session requires a value"
      SESSION="$2"
      shift 2
      ;;
    --issue)
      [[ $# -ge 2 ]] || die_usage "--issue requires a value"
      ISSUE="$2"
      shift 2
      ;;
    --pr)
      [[ $# -ge 2 ]] || die_usage "--pr requires a value"
      PR="$2"
      shift 2
      ;;
    --in-flight)
      [[ $# -ge 2 ]] || die_usage "--in-flight requires a value"
      IN_FLIGHT="$2"
      shift 2
      ;;
    --new-work)
      NEW_WORK=1
      shift
      ;;
    *) die_usage "unknown argument: $1" ;;
  esac
done

if [[ -z "$SESSION" ]]; then
  SESSION="${CLAUDE_SESSION_ID:-}"
fi
if [[ -z "$SESSION" ]]; then
  exit 0
fi
valid_session "$SESSION" || die_usage "malformed session id"

case "$COMMAND" in
  note-merge)
    [[ -n "$ISSUE" ]] || die_usage "note-merge requires --issue"
    valid_num "$ISSUE" || die_usage "--issue must be a positive integer"
    if [[ -n "$PR" ]]; then
      valid_num "$PR" || die_usage "--pr must be a positive integer"
    fi
    [[ "$NEW_WORK" -eq 0 && -z "$IN_FLIGHT" ]] || die_usage "note-merge does not take --new-work or --in-flight"
    ;;
  note-orchestration)
    [[ -z "$ISSUE" && -z "$PR" && -z "$IN_FLIGHT" && "$NEW_WORK" -eq 0 ]] || die_usage "note-orchestration takes only --session"
    ;;
  close-hint)
    [[ -n "$IN_FLIGHT" ]] || die_usage "close-hint requires --in-flight"
    [[ "$IN_FLIGHT" =~ ^[0-9]+$ ]] || die_usage "--in-flight must be a non-negative integer"
    [[ -z "$ISSUE" && -z "$PR" && "$NEW_WORK" -eq 0 ]] || die_usage "close-hint takes only --session and --in-flight"
    ;;
  advise)
    if [[ "$NEW_WORK" -eq 1 && -n "$ISSUE" ]]; then
      die_usage "advise takes --issue or --new-work, not both"
    fi
    if [[ "$NEW_WORK" -eq 0 && -z "$ISSUE" ]]; then
      die_usage "advise requires --issue or --new-work"
    fi
    if [[ -n "$ISSUE" ]]; then
      valid_num "$ISSUE" || die_usage "--issue must be a positive integer"
    fi
    [[ -z "$PR" && -z "$IN_FLIGHT" ]] || die_usage "advise does not take --pr or --in-flight"
    ;;
esac

require_jq || exit 0

ROOT="$(state_root)" || exit 0
PATH_OUT="$(acquire "$ROOT" "$SESSION")" || true
# acquire runs in a command substitution, so a test-wait timeout's exit 1
# does not become this process's status. The marker does.
if [[ -f "$ROOT/$SESSION.wait-timed-out" ]]; then
  exit 1
fi
[[ -n "$PATH_OUT" ]] || exit 0
# After the pid check. Cleanup may move this directory aside before the
# state update. The update runs only if this process still owns that directory.
_test_wait_release "${THREAD_BOUNDARY_COMMIT_WAIT:-}" "$ROOT/.lock-$SESSION.commit-holding.$$"
if ! _commit_owns "$ROOT/.lock-$SESSION"; then
  exit 0
fi
trap 'release_lock "$ROOT" "$SESSION"' EXIT

CURRENT="$(read_state "$PATH_OUT")"

case "$COMMAND" in
  note-merge)
    UPDATED="$(jq -c --argjson issue "$ISSUE" --arg pr "$PR" '
      .last_merged_issue = $issue
      | .last_merged_pr = (if $pr == "" then .last_merged_pr else ($pr | tonumber) end)
    ' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$UPDATED" || exit 0
    ;;
  note-orchestration)
    UPDATED="$(jq -c '.orchestration = true' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$UPDATED" || exit 0
    ;;
  close-hint)
    DECISION="$(jq -c --argjson inflight "$IN_FLIGHT" --arg line "$CLOSE_LINE" '
      if (.orchestration == true) or (.close_hint_emitted == true) or (.last_merged_issue == null) or ($inflight != 0)
      then {emit: false, state: .}
      else {emit: true, state: (.close_hint_emitted = true), line: $line}
      end
    ' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$(jq -c '.state' <<<"$DECISION")" || exit 0
    if [[ "$(jq -r '.emit' <<<"$DECISION")" == "true" ]]; then
      printf '%s\n' "$(jq -r '.line' <<<"$DECISION")"
    fi
    ;;
  advise)
    DECISION="$(jq -c --argjson new_work "$NEW_WORK" --arg issue "$ISSUE" '
      def same: ($issue != "" and (.last_merged_issue | tostring) == $issue);
      if (.orchestration == true) or (.advisory_emitted == true) or (.last_merged_issue == null) or same
      then {emit: false, state: .}
      else {emit: true, state: (.advisory_emitted = true), issue: .last_merged_issue}
      end
    ' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$(jq -c '.state' <<<"$DECISION")" || exit 0
    if [[ "$(jq -r '.emit' <<<"$DECISION")" == "true" ]]; then
      printf 'A fresh thread would be cheaper — issue #%s already merged. Continuing here.\n' \
        "$(jq -r '.issue' <<<"$DECISION")"
    fi
    ;;
esac

exit 0
