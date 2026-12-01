#!/usr/bin/env bash
# execution-pause.sh — Session-scoped, repo-scoped background-launch gate.
# catalog: session-state-locking — Arm, inspect, or explicitly clear a repo/session-scoped background-launch gate
#
# USAGE
#   execution-pause.sh [--repo owner/name] --activate --session ID
#       --command end|pause --window-minutes N
#   execution-pause.sh [--repo owner/name] --clear --session ID
#   execution-pause.sh [--repo owner/name] --status --session ID
#   execution-pause.sh --repo owner/name --end-proof --session NATIVE_UUID
#   execution-pause.sh --repo owner/name --snapshot-legacy --session ID
#   execution-pause.sh --repo owner/name --clear --session ID
#       --expect-legacy-token SHA256 --native-session UUID
#   execution-pause.sh --repo owner/name --legacy-resume-scope --session ID
#       --native-session UUID
#
# Legacy recovery requires matching active end state and marker. A changed
# token or newly active native gate exits 7. Unreadable evidence exits 4.
#
# `--status` prints active|inactive and exits 0. It takes no state lock.
# Activate, clear, and guarded legacy clear bracket their writes with a
# per-scope generation (odd before the first write, even after the last).
# Status reads that generation around the state and marker snapshot and
# retries while it is odd or changing; after the retry budget it fails
# closed (active). A generation left odd by a crash is recovered once it is
# older than CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S and the state lock is free.
# An on-disk marker still mirrors an active write. A torn, missing, or
# invalid snapshot fails closed. --end-proof returns matching positive /end
# evidence from both sources, without clearing either.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SESSION_STATE_SH="$SCRIPT_DIR/session-state.sh"
LOCK_LIB="$SCRIPT_DIR/state-lock.sh"
# session-state.sh reads this exact file, so the outer marker lock must use it too.
STATE_FILE="$HOME/.claude/session-state.json"
DEFAULT_MARKER_DIR="$HOME/.claude/execution-pause-markers"
MARKER_DIR="${CLAUDE_EXECUTION_PAUSE_MARKER_DIR:-$DEFAULT_MARKER_DIR}"
MARKER_DIR_IS_DEFAULT=0
[[ -n "${CLAUDE_EXECUTION_PAUSE_MARKER_DIR:-}" ]] || MARKER_DIR_IS_DEFAULT=1
DEFAULT_SEQ_DIR="$HOME/.claude/execution-pause-sequences"
SEQ_DIR="${CLAUDE_EXECUTION_PAUSE_SEQ_DIR:-$DEFAULT_SEQ_DIR}"
SEQ_DIR_IS_DEFAULT=0
[[ -n "${CLAUDE_EXECUTION_PAUSE_SEQ_DIR:-}" ]] || SEQ_DIR_IS_DEFAULT=1
umask 077

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "execution-pause.sh: $1" >&2; exit 2; }

MODE=""; REPO_OPT=""; SESSION_ID="${CLAUDE_SESSION_ID:-}"; COMMAND_NAME=""; WINDOW=""
EXPECT_LEGACY_TOKEN=""; NATIVE_SESSION=""
while (( $# > 0 )); do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --activate|--clear|--status|--snapshot-legacy|--legacy-resume-scope|--end-proof) [[ -z "$MODE" ]] || die "only one mode may be supplied"; MODE="${1#--}" ;;
    --repo|--session|--command|--window-minutes|--expect-legacy-token|--native-session)
      (( $# >= 2 )) || die "$1 requires a value"
      key="$1"; value="$2"; shift
      case "$key" in
        --repo) REPO_OPT="$value" ;;
        --session) SESSION_ID="$value" ;;
        --command) COMMAND_NAME="$value" ;;
        --window-minutes) WINDOW="$value" ;;
        --expect-legacy-token) [[ -n "$value" ]] || die "empty legacy token"; EXPECT_LEGACY_TOKEN="$value" ;;
        --native-session) [[ -n "$value" ]] || die "empty native session"; NATIVE_SESSION="$value" ;;
      esac ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done

[[ -n "$MODE" ]] || die "no mode supplied"
[[ -n "$SESSION_ID" ]] || die "--session is required"
[[ -x "$SESSION_STATE_SH" ]] || { echo "execution-pause.sh: session-state.sh unavailable" >&2; exit 5; }
if [[ "$MODE" == activate ]]; then
  case "$COMMAND_NAME" in end|pause) ;; *) die "--activate requires --command end|pause" ;; esac
  [[ "$WINDOW" =~ ^[0-9]+$ ]] || die "--activate requires non-negative --window-minutes"
fi

if [[ "$MODE" == snapshot-legacy || "$MODE" == legacy-resume-scope || -n "$EXPECT_LEGACY_TOKEN$NATIVE_SESSION" ]]; then
  [[ "$REPO_OPT" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "legacy proof requires an explicit repo"
fi
if [[ "$MODE" == legacy-resume-scope || -n "$EXPECT_LEGACY_TOKEN$NATIVE_SESSION" ]]; then
  [[ "$NATIVE_SESSION" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ &&
     "$NATIVE_SESSION" != "$SESSION_ID" ]] || die "legacy recovery requires a distinct native UUID"
  if [[ "$MODE" == legacy-resume-scope ]]; then
    [[ -z "$EXPECT_LEGACY_TOKEN" ]] || die "legacy resume scope does not take a token"
  else
    [[ "$MODE" == clear && "$EXPECT_LEGACY_TOKEN" =~ ^[0-9a-f]{64}$ ]] ||
      die "guarded clear requires an exact token"
  fi
fi

session_state() {
  if [[ -n "$REPO_OPT" ]]; then
    "$SESSION_STATE_SH" --repo "$REPO_OPT" "$@"
  else
    "$SESSION_STATE_SH" "$@"
  fi
}
REPO_KEY="$(session_state --repo-key 2>/dev/null)" || exit 5
if [[ "$MODE" == end-proof ]]; then
  [[ -n "$REPO_OPT" && "$REPO_KEY" =~ ^[a-z0-9][a-z0-9-]*/[a-z0-9_.-]+$ &&
     "$SESSION_ID" =~ ^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$ ]] ||
    die "--end-proof requires an explicit repository and native session UUID"
fi
sha256_input() {
  local digest=""
  if command -v sha256sum >/dev/null 2>&1; then
    digest="$(sha256sum | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    digest="$(shasum -a 256 | awk '{print $1}')"
  fi
  [[ "$digest" =~ ^[[:xdigit:]]{64}$ ]] || return 1
  printf '%s' "$digest" | tr '[:upper:]' '[:lower:]'
}
scope_hash() { printf '%s\0%s' "$REPO_KEY" "$1" | sha256_input; }
pause_path() {
  jq -nr --arg repo "$REPO_KEY" --arg session "$1" \
    '".repos[\($repo|tojson)].execution_pauses[\($session|tojson)]"'
}
legacy_launch_scope_path() {
  jq -nr --arg repo "$REPO_KEY" --arg session "$1" \
    '".repos[\($repo|tojson)].legacy_end_resume_scopes[\($session|tojson)]"'
}

SCOPE_HASH="$(scope_hash "$SESSION_ID")" || {
  echo "execution-pause.sh: no working SHA-256 utility for marker identity" >&2
  exit 5
}
MARKER="$MARKER_DIR/claude-execution-pause-v2-$SCOPE_HASH"
PATH_EXPR="$(pause_path "$SESSION_ID")" || exit 5
SEQ_FILE="$SEQ_DIR/claude-execution-pause-seq-$SCOPE_HASH"
# Written before activate takes the state lock. Status treats a fresh file as
# a pending activation, so the pre-odd window is not inactive. Clear does not
# remove it. A stale file is ignored, the same window as an abandoned odd
# generation, so a killed activate cannot block launches forever.
# Each activation owns its own file (`.<pid>` suffix), so one activation
# finishing cannot erase an overlapping activation's still-pending intent.
INTENT_PREFIX="$SEQ_DIR/claude-execution-pause-intent-$SCOPE_HASH"
INTENT_FILE="$INTENT_PREFIX.$$"
PAUSE_TRANSITION_OPEN=0
PAUSE_INTENT_OWNED=0

# Seqlock generation for one repo/session scope (issue #2587). Writers, under
# the state lock, set it odd before the first pause write and even after the
# last. `--status` reads it around the snapshot and never takes that lock on
# the fast path, so a held lock cannot refuse a launch. The file lives outside
# the marker directory: marker globs stay one file per armed scope.
prepare_seq_dir() {
  mkdir -p "$SEQ_DIR" 2>/dev/null || return 1
  if [[ "$SEQ_DIR_IS_DEFAULT" == 1 ]]; then
    chmod 700 "$SEQ_DIR" 2>/dev/null || return 1
  fi
}
# Prints "<seq> <epoch>" or returns 1 when the file is torn or invalid.
# A missing file is generation 0 at epoch 0: no transition has started.
read_pause_seq() {
  local seq="" epoch="" extra=""
  if [[ ! -e "$SEQ_FILE" ]]; then
    printf '0 0\n'
    return 0
  fi
  [[ -f "$SEQ_FILE" && ! -L "$SEQ_FILE" ]] || return 1
  {
    IFS= read -r seq || return 1
    IFS= read -r epoch || return 1
    # A third read that returns data, with or without a newline, is trailing
    # junk. EOF with an empty buffer is the end of a two-line file.
    extra=""
    if IFS= read -r extra || [[ -n "$extra" ]]; then
      return 1
    fi
  } < "$SEQ_FILE" || return 1
  [[ "$seq" =~ ^[0-9]+$ && "$epoch" =~ ^[0-9]+$ ]] || return 1
  (( ${#seq} <= 18 && ${#epoch} <= 18 )) || return 1
  printf '%s %s\n' "$seq" "$epoch"
}
write_pause_seq() {
  local seq="$1" tmp now
  [[ "$seq" =~ ^[0-9]+$ ]] || return 1
  now="$(date +%s)" || return 1
  [[ "$now" =~ ^[0-9]+$ ]] || return 1
  prepare_seq_dir || return 1
  tmp="$(mktemp "$SEQ_DIR/.pause-seq.XXXXXX")" || return 1
  printf '%s\n%s\n' "$seq" "$now" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$SEQ_FILE" || { rm -f "$tmp"; return 1; }
}
begin_transition() {
  local cur seq next
  cur="$(read_pause_seq)" || return 1
  read -r seq _ <<<"$cur" || return 1
  if (( 10#$seq % 2 == 0 )); then next=$((10#$seq + 1)); else next=$((10#$seq + 2)); fi
  write_pause_seq "$next" || return 1
  PAUSE_TRANSITION_OPEN=1
}
end_transition() {
  local cur seq next
  [[ "$PAUSE_TRANSITION_OPEN" == 1 ]] || return 0
  cur="$(read_pause_seq)" || return 1
  read -r seq _ <<<"$cur" || return 1
  if (( 10#$seq % 2 == 1 )); then
    next=$((10#$seq + 1))
    write_pause_seq "$next" || return 1
  fi
  PAUSE_TRANSITION_OPEN=0
}
close_pause_transition() {
  end_transition || true
  PAUSE_TRANSITION_OPEN=0
}
# Test hook. Production leaves CLAUDE_EXECUTION_PAUSE_SYNC_DIR unset and
# returns immediately. A point pauses only when both of its fifos exist.
sync_point() {
  local name="$1" dir="${CLAUDE_EXECUTION_PAUSE_SYNC_DIR:-}" reached go
  [[ -n "$dir" ]] || return 0
  reached="$dir/$name.reached"
  go="$dir/$name.go"
  [[ -p "$reached" && -p "$go" ]] || return 0
  printf 'reached\n' > "$reached" || return 0
  IFS= read -r _ < "$go" || true
  rm -f "$reached" "$go" 2>/dev/null || true
}
# Portable millisecond clock. BSD/macOS `date` has no `%3N` (it prints a
# literal `N`), so prefer bash's EPOCHREALTIME, then perl, then whole seconds.
# CLAUDE_EXECUTION_PAUSE_TEST_CLOCK replaces the clock in tests only. Callers
# validate the result; a non-numeric value makes status fail closed.
status_now_ms() {
  local t
  if [[ -n "${CLAUDE_EXECUTION_PAUSE_TEST_CLOCK:-}" ]]; then
    printf '%s' "$CLAUDE_EXECUTION_PAUSE_TEST_CLOCK"
  elif [[ -n "${EPOCHREALTIME:-}" ]]; then
    t="${EPOCHREALTIME/[.,]/}"
    [[ "$t" =~ ^[0-9]{4,}$ ]] || return 1
    printf '%s' "$(( 10#${t:0:${#t}-3} ))"
  elif command -v perl >/dev/null 2>&1; then
    perl -MTime::HiRes=time -e 'printf "%d", time()*1000'
  else
    t="$(date +%s)" || return 1
    [[ "$t" =~ ^[0-9]+$ ]] || return 1
    printf '%s' "$(( 10#$t * 1000 ))"
  fi
}
# Returns 1 when another sleep would run past the status deadline. The launch
# hook's host timeout is 5s; a 9999ms override must not outlive that budget.
seq_retry_sleep() {
  local ms="${CLAUDE_EXECUTION_PAUSE_SEQ_RETRY_MS:-20}" now left
  [[ "$ms" =~ ^[0-9]{1,4}$ ]] || ms=20
  ms=$((10#$ms))
  (( ms == 0 )) && return 0
  if [[ -n "${STATUS_DEADLINE_MS:-}" ]]; then
    now="$(status_now_ms)" || return 1
    [[ "$now" =~ ^[0-9]+$ ]] || return 1
    left=$((STATUS_DEADLINE_MS - 10#$now))
    (( left > ms )) || return 1
  fi
  if (( ms < 1000 )); then
    sleep "0.$(printf '%03d' "$ms")"
  else
    sleep "$((ms / 1000))"
  fi
}
# Odd and older than the stale window. A live writer holds the state lock for
# the whole odd span, so recovery also has to win that lock before it may
# bump the generation; a fresh odd is left for the writer to finish.
seq_odd_is_stale() {
  local seq="$1" epoch="$2" stale now
  (( 10#$seq % 2 == 1 )) || return 1
  stale="${CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S:-30}"
  [[ "$stale" =~ ^[0-9]+$ ]] || stale=30
  now="$(date +%s)" || return 1
  [[ "$now" =~ ^[0-9]+$ ]] || return 1
  (( 10#$now - 10#$epoch >= 10#$stale ))
}
# Returns 0 when this call moved a stale odd generation to even.
# Never call this from inside a state-lock holder's process tree: the lock is
# re-entrant there (CLAUDE_STATE_LOCK_HELD), so it would "win" the lock its own
# ancestor holds and bump a generation that ancestor is still writing.
recover_stale_odd() {
  local expect="$1" cur seq epoch
  state_lock_acquire "$STATE_FILE" 0 2>/dev/null || return 1
  if ! cur="$(read_pause_seq)"; then
    state_lock_release
    return 1
  fi
  read -r seq epoch <<<"$cur" || { state_lock_release; return 1; }
  if [[ "$seq" == "$expect" ]] && seq_odd_is_stale "$seq" "$epoch"; then
    write_pause_seq "$((10#$seq + 1))" || { state_lock_release; return 1; }
    state_lock_release
    return 0
  fi
  state_lock_release
  return 1
}

# Writers hold the state lock across the whole transition, and the nested
# session-state.sh process re-enters it. `--status` does not: the generation
# above is what makes its snapshot safe, and taking the lock here is what
# refused launches while another agent was writing state (issue #2587).
[[ -f "$LOCK_LIB" ]] || { echo "execution-pause.sh: state-lock.sh unavailable" >&2; exit 5; }
# shellcheck source=state-lock.sh
source "$LOCK_LIB"
write_pause_intent() {
  local tmp now
  now="$(date +%s)" || return 1
  [[ "$now" =~ ^[0-9]+$ ]] || return 1
  prepare_seq_dir || return 1
  tmp="$(mktemp "$SEQ_DIR/.pause-intent.XXXXXX")" || return 1
  printf '%s\n%s\n' "$SESSION_ID" "$now" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$INTENT_FILE" || { rm -f "$tmp"; return 1; }
  PAUSE_INTENT_OWNED=1
}
clear_pause_intent() {
  [[ "$PAUSE_INTENT_OWNED" == 1 ]] || return 0
  rm -f "$INTENT_FILE" 2>/dev/null || true
  PAUSE_INTENT_OWNED=0
}
# 0 when any activation in this scope has a fresh intent file. A missing
# file is not pending. An unreadable epoch fails closed (pending). A stale
# epoch is not pending.
intent_is_pending() {
  local f
  for f in "$INTENT_PREFIX" "$INTENT_PREFIX".*; do
    intent_file_is_pending "$f" && return 0
  done
  return 1
}
intent_file_is_pending() {
  local file="$1" sid="" epoch="" now stale
  [[ -f "$file" && ! -L "$file" ]] || return 1
  {
    IFS= read -r sid || return 0
    IFS= read -r epoch || return 0
  } < "$file" || return 0
  [[ "$sid" == "$SESSION_ID" && "$epoch" =~ ^[0-9]+$ ]] || return 0
  stale="${CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S:-30}"
  [[ "$stale" =~ ^[0-9]+$ ]] || stale=30
  now="$(date +%s)" || return 0
  [[ "$now" =~ ^[0-9]+$ ]] || return 0
  (( 10#$now - 10#$epoch >= 10#$stale )) && return 1
  return 0
}
if [[ "$MODE" == activate ]]; then
  write_pause_intent || {
    echo "execution-pause.sh: could not record the pending activation" >&2
    exit 5
  }
  trap 'clear_pause_intent' EXIT
fi
if [[ "$MODE" != status ]]; then
  state_lock_acquire "$STATE_FILE" || exit $?
  # Close an open generation BEFORE releasing the lock. Replacing the trap
  # state_lock_acquire just installed is required: its own trap releases first.
  trap 'clear_pause_intent; close_pause_transition; state_lock_release' EXIT
  if [[ "$MODE" == activate ]]; then
    # Lock held, generation still even, marker not published (issue #2587).
    sync_point activate:after-lock
    begin_transition || {
      echo "execution-pause.sh: could not open the pause generation" >&2
      exit 5
    }
  fi
fi

read_end_proof() {
  jq -Sce --arg session "$SESSION_ID" '
    select(type == "object" and .active == true and .command == "end"
           and .session_id == $session and .cleared_at == null)
    | select((.at | type) == "string" and (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
             and (.deadline_epoch | type) == "number" and (.window_minutes | type) == "number")
    | {session_id, command, at, deadline_epoch, window_minutes}
  '
}

legacy_snapshot() {
  local state marker normalized_marker token pending
  state="$(session_state --raw-path --get-json "$PATH_EXPR")" || return 4
  [[ -f "$MARKER" && ! -L "$MARKER" ]] || return 4
  marker="$(cat "$MARKER")" || return 4
  normalized_marker="$(jq -cSe . <<< "$marker")" || return 4
  pending="$(jq -c 'if type == "object" and .active == false then .legacy_resume // null else null end' \
    <<< "$state")" || return 4
  state="$(jq -cSe --arg session "$SESSION_ID" '
    select(type == "object" and .command == "end" and .session_id == $session and (.at | type == "string"))
    | if .active == true and .cleared_at == null then .
      elif .active == false and (.legacy_resume | type == "object") then
        del(.legacy_resume) | .active = true | .cleared_at = null
      else empty end
  ' <<< "$state")" || return 4
  [[ "$normalized_marker" == "$state" ]] || return 4
  token="$(printf '%s\0%s\0%s' "$SCOPE_HASH" "$state" "$marker" | sha256_input)" || return 4
  jq -nc --arg token "$token" --argjson state "$state" --argjson pending "$pending" \
    '{token:$token,at:$state.at,pending:$pending}'
}

native_gate_token() {
  local session="$1" native_hash native_path state
  native_hash="$(scope_hash "$session")" || return 4
  native_path="$(pause_path "$session")" || return 4
  if [[ -e "$MARKER_DIR/claude-execution-pause-v2-$native_hash" ||
        -L "$MARKER_DIR/claude-execution-pause-v2-$native_hash" ]]; then
    return 7
  fi
  state="$(session_state --raw-path --get-json "$native_path")" || return 4
  if jq -e 'type == "object" and .active == true' <<< "$state" >/dev/null; then return 7; fi
  state="$(jq -cS 'if . == null or (type == "object" and .active == false)
                   then . else error("native gate malformed") end' <<< "$state")" || return 4
  printf '%s\0%s' "$native_hash" "$state" | sha256_input
}

legacy_resume_scope() {
  local state binding expected current rc
  rc=0
  state="$(session_state --raw-path --get-json "$PATH_EXPR")" || rc=$?
  [[ "$rc" -ne 3 ]] || return 3
  [[ "$rc" -eq 0 ]] || return 4
  binding="$(jq -c --arg native "$NATIVE_SESSION" --arg legacy "$SESSION_ID" '
    if type == "object" and .command == "end" and .active == false and .session_id == $legacy
       and .legacy_resume.native == $native then .legacy_resume else null end
  ' <<< "$state")" || return 4
  [[ "$binding" != null ]] || return 3
  [[ ! -e "$MARKER" && ! -L "$MARKER" ]] || return 4
  expected="$(jq -er '.native_token | select(type == "string" and test("^[a-f0-9]{64}$"))' \
    <<< "$binding")" || return 4
  rc=0
  current="$(native_gate_token "$NATIVE_SESSION")" || rc=$?
  [[ "$rc" -ne 7 ]] || return 3
  [[ "$rc" -eq 0 ]] || return "$rc"
  [[ "$current" == "$expected" ]] || return 3
  printf '%s\n' "$SESSION_ID"
}

legacy_launch_held() {
  local scope binding legacy recorded current tasks_path tasks legacy_hash legacy_path active
  local saved_seq before after leg1 leg2
  scope="$(legacy_launch_scope_path "$SESSION_ID")" || return 1
  binding="$(session_state --raw-path --get-json "$scope")" || return 1
  [[ "$binding" != null ]] || return 1
  legacy="$(jq -er '.legacy | select(type == "string" and length > 0)' <<< "$binding")" || return 0
  recorded="$(jq -er '.native_token | select(type == "string" and test("^[a-f0-9]{64}$"))' \
    <<< "$binding")" || return 0
  current="$(native_gate_token "$SESSION_ID")" || return 0
  [[ "$current" == "$recorded" ]] || return 1
  tasks_path="$(jq -nr --arg repo "$REPO_KEY" '".repos[\($repo|tojson)].background_tasks"')" || return 0
  tasks="$(session_state --raw-path --get-json "$tasks_path")" || return 0
  active="$(jq -r --arg legacy "$legacy" '
    if . == null then false
    elif type == "array" then any(.[]; .session_id == $legacy and .status == "rearming")
    else error("task inventory malformed") end
  ' <<< "$tasks")" || return 0
  [[ "$active" == true ]] || return 1
  legacy_hash="$(scope_hash "$legacy")" || return 0
  # The legacy scope has its own generation. An odd or changed value means
  # that activation has the lock and has not finished publishing. A held
  # state lock by itself is not a pause: other writers share it.
  saved_seq="$SEQ_FILE"
  SEQ_FILE="$SEQ_DIR/claude-execution-pause-seq-$legacy_hash"
  before="$(read_pause_seq)" || { SEQ_FILE="$saved_seq"; return 0; }
  read -r leg1 _ <<<"$before" || { SEQ_FILE="$saved_seq"; return 0; }
  if (( 10#$leg1 % 2 == 1 )); then SEQ_FILE="$saved_seq"; return 0; fi
  if [[ -e "$MARKER_DIR/claude-execution-pause-v2-$legacy_hash" ||
        -L "$MARKER_DIR/claude-execution-pause-v2-$legacy_hash" ]]; then
    SEQ_FILE="$saved_seq"
    return 0
  fi
  legacy_path="$(pause_path "$legacy")" || { SEQ_FILE="$saved_seq"; return 0; }
  active="$(session_state --raw-path --get-json "$legacy_path.active")" || { SEQ_FILE="$saved_seq"; return 0; }
  after="$(read_pause_seq)" || { SEQ_FILE="$saved_seq"; return 0; }
  SEQ_FILE="$saved_seq"
  read -r leg2 _ <<<"$after" || return 0
  if [[ "$leg1" != "$leg2" ]] || (( 10#$leg2 % 2 == 1 )); then return 0; fi
  [[ "$active" != false && "$active" != null ]]
}

case "$MODE" in
  snapshot-legacy)
    legacy_snapshot || exit $?
    ;;
  legacy-resume-scope)
    legacy_resume_scope || exit $?
    ;;
  activate)
    # Generation was opened as soon as the lock was held. Marker not published
    # yet (issue #2587, case 1).
    sync_point activate:after-odd
    NOW="$(date -u +%FT%TZ)"
    DEADLINE_EPOCH=$(( $(date -u +%s) + WINDOW * 60 ))
    # Record id stored in the pause document. The seqlock counter is separate.
    GENERATION="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')" || exit 5
    [[ "$GENERATION" =~ ^[0-9a-f]{32}$ ]] || exit 5
    VALUE="$(jq -nc --arg command "$COMMAND_NAME" --arg session "$SESSION_ID" --arg at "$NOW" \
      --argjson window "$WINDOW" --argjson deadline "$DEADLINE_EPOCH" --arg generation "$GENERATION" \
      '{generation:$generation,active:true,command:$command,session_id:$session,window_minutes:$window,deadline_epoch:$deadline,at:$at,cleared_at:null}')" || exit 5
    mkdir -p "$MARKER_DIR" 2>/dev/null || {
      echo "execution-pause.sh: could not create marker directory $MARKER_DIR" >&2
      exit 5
    }
    if [[ "$MARKER_DIR_IS_DEFAULT" == 1 ]]; then
      chmod 700 "$MARKER_DIR" 2>/dev/null || {
        echo "execution-pause.sh: could not secure marker directory $MARKER_DIR" >&2
        exit 5
      }
    fi
    MARKER_TMP="$(mktemp "$MARKER_DIR/.execution-pause.XXXXXX")" || {
      echo "execution-pause.sh: could not create marker temp file in $MARKER_DIR" >&2
      exit 5
    }
    printf '%s\n' "$VALUE" > "$MARKER_TMP" || {
      rm -f "$MARKER_TMP"
      echo "execution-pause.sh: could not write marker temp file $MARKER_TMP" >&2
      exit 5
    }
    mv "$MARKER_TMP" "$MARKER" || {
      rm -f "$MARKER_TMP"
      echo "execution-pause.sh: could not publish marker $MARKER" >&2
      exit 5
    }
    # Publish state only after durable positive marker evidence exists. If the
    # state write fails, the surviving marker deliberately keeps launches
    # blocked until an explicit clear/recovery.
    session_state --raw-path --set "$PATH_EXPR=$VALUE" || exit $?
    # Marker and state are published; generation is still odd (case 3).
    sync_point activate:before-even
    end_transition || {
      echo "execution-pause.sh: could not close the pause generation" >&2
      exit 5
    }
    clear_pause_intent
    state_lock_release
    ;;
  clear)
    begin_transition || {
      echo "execution-pause.sh: could not open the pause generation" >&2
      exit 5
    }
    sync_point clear:after-odd
    EXTRA_CLEAR_ARGS=()
    if [[ -n "$EXPECT_LEGACY_TOKEN" ]]; then
      CURRENT="$(legacy_snapshot)" || exit $?
      CURRENT_TOKEN="$(jq -er .token <<< "$CURRENT")" || exit 4
      [[ "$CURRENT_TOKEN" == "$EXPECT_LEGACY_TOKEN" ]] || exit 7
      NATIVE_TOKEN="$(native_gate_token "$NATIVE_SESSION")" || exit $?
      BINDING="$(jq -nc --arg native "$NATIVE_SESSION" --arg token "$NATIVE_TOKEN" \
        '{native:$native,native_token:$token}')" || exit 4
      jq -e --argjson binding "$BINDING" '.pending == null or .pending == $binding' \
        <<< "$CURRENT" >/dev/null || exit 7
      LAUNCH_SCOPE="$(legacy_launch_scope_path "$NATIVE_SESSION")" || exit 4
      LAUNCH_BINDING="$(jq -nc --arg legacy "$SESSION_ID" --arg token "$NATIVE_TOKEN" \
        '{legacy:$legacy,native_token:$token}')" || exit 4
      EXTRA_CLEAR_ARGS=(--set "$PATH_EXPR.legacy_resume=$BINDING" --set "$LAUNCH_SCOPE=$LAUNCH_BINDING")
    fi
    NOW="$(date -u +%FT%TZ)"
    session_state --raw-path \
      --set "$PATH_EXPR.active=false" --set "$PATH_EXPR.cleared_at=\"$NOW\"" \
      ${EXTRA_CLEAR_ARGS[@]+"${EXTRA_CLEAR_ARGS[@]}"} || exit $?
    rm -f "$MARKER" 2>/dev/null || {
      echo "execution-pause.sh: could not remove marker $MARKER" >&2
      exit 5
    }
    # State is inactive and the marker is gone; generation is still odd, so a
    # concurrent activation that has not republished is still visible (case 2).
    sync_point clear:after-marker-remove
    end_transition || {
      echo "execution-pause.sh: could not close the pause generation" >&2
      exit 5
    }
    state_lock_release
    ;;
  end-proof)
    # A positive /end must have completed both writes. A marker alone
    # continues to block launches, but is not permission to resume.
    if [[ -f "$MARKER" && ! -L "$MARKER" && -O "$MARKER" ]] &&
       MARKER_BYTES="$(wc -c < "$MARKER")" && (( MARKER_BYTES <= 4096 )) &&
       MARKER_PROOF="$(read_end_proof < "$MARKER" 2>/dev/null)" &&
       STATE_PROOF="$(session_state --raw-path --get "$PATH_EXPR" 2>/dev/null | read_end_proof 2>/dev/null)" &&
       [[ -n "$MARKER_PROOF" && "$MARKER_PROOF" == "$STATE_PROOF" ]]; then
      printf '%s\n' "$MARKER_PROOF"
      state_lock_release
      exit 0
    fi
    echo "execution-pause.sh: exact /end proof is unavailable" >&2
    exit 4
    ;;
  status)
    # No state lock. An odd or changed generation discards the snapshot
    # (cases 1–4). A torn, missing, or invalid read fails closed. A crash
    # that leaves the generation odd is recovered once it is stale and the
    # lock is free, so launches are not blocked forever.
    STATUS_RETRIES="${CLAUDE_EXECUTION_PAUSE_SEQ_RETRIES:-8}"
    [[ "$STATUS_RETRIES" =~ ^[1-9][0-9]?$ ]] || STATUS_RETRIES=8
    STATUS_BUDGET_MS=4000
    if [[ "${CLAUDE_STATE_LOCK_TIMEOUT:-}" =~ ^[1-4]$ ]]; then
      STATUS_BUDGET_MS=$((10#$CLAUDE_STATE_LOCK_TIMEOUT * 1000))
    fi
    # A clock that fails or prints garbage must not abort status with no
    # verdict: the launch gate would read that as "not paused".
    if ! STATUS_NOW_MS="$(status_now_ms)" || [[ ! "$STATUS_NOW_MS" =~ ^[0-9]{1,15}$ ]]; then
      echo "execution-pause.sh: millisecond clock unavailable; failing closed" >&2
      printf 'active\n'
      exit 0
    fi
    STATUS_DEADLINE_MS=$(( 10#$STATUS_NOW_MS + STATUS_BUDGET_MS ))
    STATUS_ATTEMPT=0
    while (( STATUS_ATTEMPT < STATUS_RETRIES )); do
      STATUS_ATTEMPT=$((STATUS_ATTEMPT + 1))
      if ! SEQ_CUR="$(read_pause_seq)"; then
        seq_retry_sleep || break
        continue
      fi
      read -r SEQ1 SEQ_EPOCH <<<"$SEQ_CUR" || {
        seq_retry_sleep || break
        continue
      }
      if (( 10#$SEQ1 % 2 == 1 )); then
        if seq_odd_is_stale "$SEQ1" "$SEQ_EPOCH"; then
          recover_stale_odd "$SEQ1" || true
          continue
        fi
        seq_retry_sleep || break
        continue
      fi
      RC=0
      VALUE="$(session_state --raw-path --get-json "$PATH_EXPR.active" 2>/dev/null)" || RC=$?
      # Case 4b pauses here, after the state read and before the marker read.
      sync_point status:after-state
      MARKER_ON=0
      [[ -f "$MARKER" ]] && MARKER_ON=1
      LEGACY_ON=0
      if [[ "$MARKER_ON" == 0 && "$RC" -eq 0 && ( "$VALUE" == false || "$VALUE" == null ) &&
            "${CLAUDE_EXECUTION_PAUSE_LAUNCH_CHECK:-}" == 1 &&
            "$SESSION_ID" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] &&
         legacy_launch_held; then
        LEGACY_ON=1
      fi
      # Case 4 pauses here, after the snapshot and before the second read.
      sync_point status:after-snapshot
      if ! SEQ_CUR="$(read_pause_seq)"; then
        seq_retry_sleep || break
        continue
      fi
      read -r SEQ2 _ <<<"$SEQ_CUR" || {
        seq_retry_sleep || break
        continue
      }
      if [[ "$SEQ1" != "$SEQ2" ]] || (( 10#$SEQ2 % 2 == 1 )); then
        seq_retry_sleep || break
        continue
      fi
      # A surviving marker is authoritative. Clear writes active=false before
      # removing the marker; if removal fails, launches stay blocked.
      if [[ "$MARKER_ON" == 1 || "$LEGACY_ON" == 1 ]]; then printf 'active\n'; exit 0; fi
      if [[ "$RC" -eq 0 && "$VALUE" == true ]]; then printf 'active\n'; exit 0; fi
      if intent_is_pending; then printf 'active\n'; exit 0; fi
      if [[ "$RC" -eq 0 && ( "$VALUE" == false || "$VALUE" == null ) ]]; then
        printf 'inactive\n'
        exit 0
      fi
      if [[ "$RC" -eq 3 ]]; then printf 'inactive\n'; exit 0; fi
      echo "execution-pause.sh: pause snapshot was torn, missing, or invalid; failing closed" >&2
      printf 'active\n'
      exit 0
    done
    echo "execution-pause.sh: pause generation did not settle; failing closed" >&2
    printf 'active\n'
    exit 0
    ;;
esac
