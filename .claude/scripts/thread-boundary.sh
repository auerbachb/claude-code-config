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
# Bash 3.2 compatible (macOS).

set -euo pipefail
# Command substitutions and background calls inherit an EXIT trap on bash 4+.
trap - EXIT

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
  local pid="$1" rest ticks epoch
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 0
  if [[ -r "/proc/$pid/stat" ]]; then
    rest=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null || true)
    ticks=$(printf '%s\n' "$rest" | awk '{print $20}' 2>/dev/null || true)
    if [[ "$ticks" =~ ^[0-9]+$ ]]; then
      printf 't:%s\n' "$ticks"
    fi
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    epoch=$(python3 -c '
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

# 0 when the directory should be removed. A dead PID is removed immediately.
# No readable PID is stale once the directory is five seconds old, so a crash
# between mkdir and the pid write cannot wedge the session. One second is not
# enough: directory mtimes are whole seconds, so a lock a fraction of a second
# old can already look a second old (issue #2663). A live PID whose recorded
# start identity disagrees with the process has been reused. A live Linux PID
# with no comparable identity is kept: start ticks are not a wall clock.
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
      # Both timestamps truncate fractional seconds. Six ticks are needed
      # to establish that at least five full seconds have elapsed.
      [[ "$age" -gt 5 ]] && return 0
    fi
    return 1
  fi
  live=$(proc_start_epoch "$pid" || true)
  if _is_identity "$live"; then
    if _is_identity "$start"; then
      _identity_mismatch "$start" "$live" && return 0
    elif [[ "$live" == t:* ]]; then
      return 1
    else
      live="${live#e:}"
      mtime=$(lock_mtime "$lock" || true)
      if [[ "$mtime" =~ ^[0-9]+$ && "$live" =~ ^[0-9]+$ && "$live" -gt "$mtime" ]]; then
        return 0
      fi
    fi
  fi
  return 1
}

# A permanent kernel-lock inode serializes new writers, including the stale
# directory check/removal. The kernel releases ownership on exit or crash.
# FD 9 was opened by this shell, so the helper locks the same open file
# description and the parent keeps it until after its EXIT trap.
take_kernel_lock() {
  if command -v flock >/dev/null 2>&1; then
    flock -x -w 7 9
  elif command -v perl >/dev/null 2>&1; then
    perl -MFcntl=:flock -e 'open(my $fd, ">&", 9) or exit 1; alarm 7; flock($fd, LOCK_EX) or exit 1'
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import fcntl, signal; signal.alarm(7); fcntl.flock(9, fcntl.LOCK_EX)'
  else
    return 125
  fi
}

# While holding the kernel lock, honor an existing live legacy reclaimer.
# The public mkdir/pid remains visible to older, already-running callers.
reclaim_stale() {
  local lock="$1" gate="${1}.reclaim"
  [[ "$KERNEL_LOCKED" -eq 1 ]] || return 1
  if [[ -d "$gate" ]]; then
    lock_is_stale "$gate" || return 1
    rm -rf "$gate" 2>/dev/null || return 1
  fi
  if lock_is_stale "$lock"; then
    rm -rf "$lock" 2>/dev/null || return 1
  fi
}

# Read-modify-write under a mkdir lock. Prints the file path on stdout.
# Returns 1 when the directory or the lock cannot be taken.
acquire() {
  # This function runs in a command substitution. Drop an inherited EXIT trap
  # before any return so a parent trap cannot run in this subshell.
  trap - EXIT
  local root="$1" sid="$2" lock i start
  lock="$root/.lock-$sid"
  # The start time does not depend on the lock. Computing it before mkdir
  # keeps the gap between the winning mkdir and the pid write to one printf.
  start=$(proc_start_epoch "$$" || true)
  i=0
  while ! mkdir "$lock" 2>/dev/null; do
    if lock_is_stale "$lock"; then
      reclaim_stale "$lock" || true
      if [[ ! -d "$lock" ]]; then
        continue
      fi
    fi
    i=$((i + 1))
    # 0.05s * 120 is past the five-second pidless threshold, so one call
    # still recovers a lock whose owner died before writing a pid.
    if [[ "$i" -gt 120 ]]; then
      return 1
    fi
    sleep 0.05
  done
  # Publish ownership before using the session state. A failed pid write
  # leaves a recoverable empty directory and never starts an unowned write.
  printf '%s\n%s\n' "$$" "$start" >"$lock/pid" 2>/dev/null || return 1
  printf '%s\n' "$root/$sid.json"
}

release_lock() {
  local root="$1" sid="$2"
  rm -rf "$root/.lock-$sid" 2>/dev/null || true
}

read_state() {
  local path="$1"
  if [[ -f "$path" ]]; then
    jq -c '.' "$path" 2>/dev/null && return 0
  fi
  printf '%s\n' '{"orchestration":false,"last_merged_issue":null,"last_merged_pr":null,"close_hint_emitted":false,"advisory_emitted":false}'
}

write_state() {
  local path="$1" json="$2" tmp
  tmp="$path.tmp.$$"
  printf '%s\n' "$json" >"$tmp" || return 1
  chmod 600 "$tmp" 2>/dev/null || true
  mv "$tmp" "$path"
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
mkdir -p "$ROOT" 2>/dev/null || exit 0
chmod 700 "$ROOT" 2>/dev/null || true
umask 077
exec 9>>"$ROOT/.txn-$SESSION" || exit 0
KERNEL_LOCKED=0
if take_kernel_lock; then
  KERNEL_LOCKED=1
else
  # A minimal shell without a kernel-lock frontend can still acquire a
  # fresh mkdir lock. It cannot reclaim an existing owner's directory.
  [[ "$?" -eq 125 ]] || exit 0
fi
PATH_OUT="$(acquire "$ROOT" "$SESSION")" || exit 0
# Only the acquiring shell may clean up. The mkdir-only fallback relies on
# this ownership throughout all read and write command substitutions.
LOCK_SHELL_DEPTH=$BASH_SUBSHELL
trap 'if [[ "$BASH_SUBSHELL" == "$LOCK_SHELL_DEPTH" ]]; then release_lock "$ROOT" "$SESSION"; fi' EXIT

CURRENT="$(read_state "$PATH_OUT")"

case "$COMMAND" in
  note-merge)
    UPDATED="$(jq -c --argjson issue "$ISSUE" --arg pr "$PR" '
      .last_merged_issue = $issue
      | .last_merged_pr = (if $pr == "" then .last_merged_pr else ($pr | tonumber) end)
    ' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$UPDATED"
    ;;
  note-orchestration)
    UPDATED="$(jq -c '.orchestration = true' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$UPDATED"
    ;;
  close-hint)
    DECISION="$(jq -c --argjson inflight "$IN_FLIGHT" --arg line "$CLOSE_LINE" '
      if (.orchestration == true) or (.close_hint_emitted == true) or (.last_merged_issue == null) or ($inflight != 0)
      then {emit: false, state: .}
      else {emit: true, state: (.close_hint_emitted = true), line: $line}
      end
    ' <<<"$CURRENT")"
    write_state "$PATH_OUT" "$(jq -c '.state' <<<"$DECISION")"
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
    write_state "$PATH_OUT" "$(jq -c '.state' <<<"$DECISION")"
    if [[ "$(jq -r '.emit' <<<"$DECISION")" == "true" ]]; then
      printf 'A fresh thread would be cheaper — issue #%s already merged. Continuing here.\n' \
        "$(jq -r '.issue' <<<"$DECISION")"
    fi
    ;;
esac

exit 0
