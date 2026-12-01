#!/usr/bin/env bash
# background-task-registry.sh — Locked runtime-identity registry for background work.
# catalog: session-state-locking — Locked exact-runtime-ID registry for current and historical Agent, Bash, Monitor, and Workflow tasks
#
# Tracks current-session Agent, Bash, Monitor, and Workflow tasks by the exact
# runtime ID returned by Claude Code. Entries live under
# .repos["owner/name"].background_tasks in ~/.claude/session-state.json.
#
# USAGE
#   background-task-registry.sh [--repo owner/name] --register --session ID
#       --task-id ID --type agent|bash|monitor|workflow [--name NAME]
#       [--parent-agent ID] [--output-file PATH] [--checkpoint-path PATH]
#       [--recovery-path PATH]
#       [--work-item TEXT] [--task-pid PID]
#   background-task-registry.sh [--repo owner/name] --transition --session ID
#       --task-id ID --status running|stopping|stopped|done|failed|stop_failed|rearming|rearmed|abandoned
#       [--from-status STATUS]
#   background-task-registry.sh [--repo owner/name] --list [--session ID]
#       [--status STATUS] [--live]
#   background-task-registry.sh [--repo owner/name] --count [--session ID]
#       [--status STATUS] [--live]
#   background-task-registry.sh [--repo owner/name] --reap --session ID
#       --live-ids-file PATH [--all-repos]
#   background-task-registry.sh [--repo owner/name] --reap-proven [--all-repos]
#
# Omit `--session` for an unfiltered inventory; an explicit empty ID is invalid.
# `--live` includes running, stopping, and stop_failed entries. A `rearming`
# entry is a launch reservation, not a runtime identity; the resumed runtime
# registers its own ID before shutdown audits treat it as stoppable. Stale entries
# remain live (fail closed) and are annotated with `stale: true`; age never
# silently converts a possibly-billable task into a terminal one.
#
# `--reap` retires live entries for `--session` whose task_id is absent from
# the JSON array in `--live-ids-file`. That file is a runtime in-flight list
# that was successfully read (Stop/SubagentStop `background_tasks`). A missing
# file, a non-array, or a non-empty array with no string ids is refused and
# writes nothing. An empty array means the runtime confirmed nothing is in
# flight. `--all-repos` applies that one session list to every repo bucket.
# An entry registered or updated within the last
# CLAUDE_BACKGROUND_TASK_REAP_GRACE_S seconds (default 120) is never retired
# by `--reap`: the runtime builds the list before Stop hooks run, so a task a
# background subagent registered after that snapshot is absent from it while
# still running. Delay only keeps an entry open; the next Stop closes it.
#
# `--reap-proven` retires a live entry only when its own recorded task pid is
# confirmed gone (`kill -0` reports no such process, or the pid was reused and
# its start time, read under LC_ALL=C TZ=UTC, differs) or, when no pid was recorded, its output file is a regular
# non-symlink whose last line is the runtime's `[exited with code N]` marker.
# No pid and no marker stays running, however old the entry is. A live pid
# whose start time still matches is never retired. Age is not an input.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCK_LIB="$SCRIPT_DIR/state-lock.sh"
STATE_FILE="${CLAUDE_SESSION_STATE_FILE:-$HOME/.claude/session-state.json}"
ORIG_ARGS=("$@")

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }
die_usage() { echo "background-task-registry.sh: $1" >&2; exit 2; }
die_missing() { echo "background-task-registry.sh: $1" >&2; exit 3; }
die_parse() { echo "background-task-registry.sh: $1" >&2; exit 4; }
die_write() { echo "background-task-registry.sh: $1" >&2; exit 5; }
die_conflict() { echo "background-task-registry.sh: $1" >&2; exit 7; }

retry_or_fail() {
  local n="${CLAUDE_STATE_RMW_RETRY:-0}" max="${CLAUDE_STATE_RMW_MAX_RETRY:-8}"
  if (( n < max )); then
    export CLAUDE_STATE_RMW_RETRY=$(( n + 1 ))
    sleep "0.0$(( (RANDOM % 8) + 1 ))"
    exec bash "$0" "${ORIG_ARGS[@]}"
  fi
  echo "background-task-registry.sh: lock was broken $max times; giving up" >&2
  exit 6
}

resolve_repo_key() {
  local raw="$1" remote slug
  [[ -n "$raw" ]] || raw="${CLAUDE_SESSION_REPO:-}"
  if [[ -n "$raw" ]]; then
    if [[ "$raw" == "_unknown" ]]; then printf '_unknown'; return; fi
    [[ "$raw" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || \
      die_usage "--repo must look like owner/name (got: $raw)"
    printf '%s' "$raw" | tr '[:upper:]' '[:lower:]'
    return
  fi
  remote="$(git remote get-url origin 2>/dev/null)" || { printf '_unknown'; return; }
  slug="$(printf '%s' "$remote" | sed -e 's|\.git$||' -e 's|.*github\.com[:/]\([^/]*/[^/]*\)$|\1|')"
  [[ "$slug" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || { printf '_unknown'; return; }
  printf '%s' "$slug" | tr '[:upper:]' '[:lower:]'
}

read_document() {
  if [[ ! -f "$STATE_FILE" ]]; then
    if [[ "$MODE" == list || "$MODE" == count ]]; then
      die_missing "$STATE_FILE is missing; background-task inventory is unavailable"
    fi
    printf '{}'
    return
  fi
  local doc type
  doc="$(<"$STATE_FILE")" || die_write "could not read $STATE_FILE"
  type="$(printf '%s' "$doc" | jq -r 'type' 2>/dev/null)" || \
    die_parse "$STATE_FILE is not valid JSON"
  [[ "$type" == object ]] || die_parse "$STATE_FILE must contain a JSON object"
  printf '%s' "$doc"
}

write_document() {
  local doc="$1" dir tmp
  [[ "$(printf '%s' "$doc" | jq -r 'type' 2>/dev/null)" == object ]] || \
    die_parse "refusing to publish a non-object registry document"
  dir="$(dirname "$STATE_FILE")"
  mkdir -p "$dir" || die_write "could not create $dir"
  tmp="$(mktemp "$dir/.background-tasks.XXXXXX")" || die_write "mktemp failed in $dir"
  printf '%s\n' "$doc" > "$tmp" || { rm -f "$tmp"; die_write "temp write failed"; }
  # Ownership check + mv under the commit gate (#2460).
  local commit_rc=0 commit_err=""
  commit_err="$(state_lock_commit "$tmp" "$STATE_FILE" 2>&1)" || commit_rc=$?
  # exit 6 = unchanged, retry (lock lost or gate busy); anything else is a
  # real write failure whose diagnostic must reach the operator.
  (( commit_rc == 0 || commit_rc == STATE_LOCK_EXIT_TIMEOUT )) || [[ -z "$commit_err" ]] || printf '%s\n' "$commit_err" >&2
  if (( commit_rc == STATE_LOCK_EXIT_TIMEOUT )); then
    state_lock_release
    retry_or_fail
  fi
  (( commit_rc == 0 )) || die_write "could not publish $STATE_FILE"
}

MODE=""
REPO_OPT=""
SESSION_ID="${CLAUDE_SESSION_ID:-}"
TASK_ID=""
TASK_TYPE=""
TASK_NAME=""
TARGET_STATUS=""
EXPECTED_STATUS=""
STATUS_FILTER=""
PARENT_AGENT=""
OUTPUT_FILE=""
CHECKPOINT_PATH=""
RECOVERY_PATH=""
WORK_ITEM=""
TASK_PID=""
LIVE_IDS_FILE=""
LIVE_ONLY=false
ALL_REPOS=false

while (( $# > 0 )); do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --register|--transition|--list|--count|--reap|--reap-proven)
      [[ -z "$MODE" ]] || die_usage "only one mode may be supplied"
      MODE="${1#--}" ;;
    --repo|--session|--task-id|--type|--name|--status|--from-status|--parent-agent|--output-file|--checkpoint-path|--recovery-path|--work-item|--task-pid|--live-ids-file)
      (( $# >= 2 )) || die_usage "$1 requires a value"
      key="$1"; value="$2"; shift
      case "$key" in
        --repo) REPO_OPT="$value" ;;
        --session)
          [[ -n "$value" ]] || die_usage "--session cannot be empty"
          SESSION_ID="$value" ;;
        --task-id) TASK_ID="$value" ;;
        --type) TASK_TYPE="$value" ;;
        --name) TASK_NAME="$value" ;;
        --status)
          if [[ "$MODE" == list || "$MODE" == count ]]; then STATUS_FILTER="$value"; else TARGET_STATUS="$value"; fi ;;
        --from-status) EXPECTED_STATUS="$value" ;;
        --parent-agent) PARENT_AGENT="$value" ;;
        --output-file) OUTPUT_FILE="$value" ;;
        --checkpoint-path) CHECKPOINT_PATH="$value" ;;
        --recovery-path) RECOVERY_PATH="$value" ;;
        --work-item) WORK_ITEM="$value" ;;
        --task-pid) TASK_PID="$value" ;;
        --live-ids-file) LIVE_IDS_FILE="$value" ;;
      esac ;;
    --live) LIVE_ONLY=true ;;
    --all-repos) ALL_REPOS=true ;;
    *) die_usage "unknown argument: $1" ;;
  esac
  shift
done

[[ -n "$MODE" ]] || die_usage "no mode supplied"
[[ -z "$EXPECTED_STATUS" || "$MODE" == transition ]] || die_usage "--from-status requires --transition"
[[ "$ALL_REPOS" == false || "$MODE" == reap || "$MODE" == reap-proven ]] || \
  die_usage "--all-repos requires --reap or --reap-proven"
REPO_KEY="$(resolve_repo_key "$REPO_OPT")"

# `ps -o lstart` prints local time in the current locale. Read it under one
# fixed locale and zone so a registration and a later reap, possibly run with
# different TZ or LANG, compare the same string for the same process.
ps_lstart() {
  LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null
}

# Start time of a recorded task pid, or empty when the process cannot be
# observed. A later reap compares this exact string so a reused pid is not
# treated as the original process, and a live match is not treated as gone.
pid_start_token() {
  local pid="$1" rc=0 start=""
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 0
  start="$(ps_lstart "$pid")" || rc=$?
  start="${start#"${start%%[![:space:]]*}"}"
  start="${start%"${start##*[![:space:]]}"}"
  if (( rc == 0 )) && [[ -n "$start" ]]; then
    printf '%s' "$start"
  fi
}

# Target status for a live entry the runtime no longer lists, or whose
# recorded process is gone without an exit code. stopping -> stopped; a
# running or stop_failed entry was not ours to stop, so it becomes abandoned.
unlisted_status() {
  case "$1" in
    stopping) printf 'stopped' ;;
    *) printf 'abandoned' ;;
  esac
}

# 0 when the recorded pid is confirmed not to be the original process.
# Gone means `kill -0` failed with "No such process" (ESRCH). A permission
# error (EPERM) means a process holds the pid, so it is checked like a live
# one. A live process whose start time still matches is not gone; one whose
# start time was never recorded is not gone either, because absence of a
# start token must not turn some other process into proof. A failed or empty
# `ps`, or any other `kill` failure, is unreadable evidence: not gone.
pid_confirmed_gone() {
  local pid="$1" recorded="$2" rc=0 now_start="" kill_err=""
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
  (( 10#$pid > 1 )) || return 1
  if ! kill_err="$(LC_ALL=C kill -0 "$pid" 2>&1)"; then
    case "$kill_err" in
      *"No such process"*) return 0 ;;
      *"Operation not permitted"*) ;;
      *) return 1 ;;
    esac
  fi
  command -v ps >/dev/null 2>&1 || return 1
  now_start="$(ps_lstart "$pid")" || rc=$?
  now_start="${now_start#"${now_start%%[![:space:]]*}"}"
  now_start="${now_start%"${now_start##*[![:space:]]}"}"
  (( rc == 0 )) && [[ -n "$now_start" ]] || return 1
  [[ -n "$recorded" && "$now_start" != "$recorded" ]]
}

# Prints the terminal status implied by a runtime exit marker, or returns 1
# when the file does not prove the process ended. Symlinks are ignored.
# stopping stays stopped; a zero exit is done; any other code is failed.
output_exit_target() {
  local path="$1" current="$2" last="" code=""
  [[ "$current" == running || "$current" == stopping || "$current" == stop_failed ]] || return 1
  [[ -n "$path" && -f "$path" && ! -L "$path" ]] || return 1
  last="$(tail -n 20 -- "$path" 2>/dev/null | awk 'NF { line = $0 } END { print line }')" || return 1
  last="${last#"${last%%[![:space:]]*}"}"
  last="${last%"${last##*[![:space:]]}"}"
  [[ "$last" =~ ^\[exited\ with\ code\ (-?[0-9]+)\]$ ]] || return 1
  if [[ "$current" == stopping ]]; then
    printf 'stopped'
    return 0
  fi
  code="${BASH_REMATCH[1]}"
  if [[ "$code" == 0 ]]; then printf 'done'; else printf 'failed'; fi
}

case "$MODE" in
  register)
    [[ -n "$SESSION_ID" ]] || die_usage "--register requires --session"
    [[ -n "$TASK_ID" ]] || die_usage "--register requires --task-id"
    case "$TASK_TYPE" in agent|bash|monitor|workflow) ;; *) die_usage "invalid --type '$TASK_TYPE'" ;; esac
    [[ -n "$TASK_NAME" ]] || TASK_NAME="$TASK_TYPE:$TASK_ID"
    if [[ -n "$TASK_PID" ]]; then
      [[ "$TASK_PID" =~ ^[1-9][0-9]*$ ]] || die_usage "invalid --task-pid '$TASK_PID'"
      (( 10#$TASK_PID > 1 )) || die_usage "invalid --task-pid '$TASK_PID'"
    fi
    TASK_PID_START=""
    if [[ -n "$TASK_PID" ]]; then
      TASK_PID_START="$(pid_start_token "$TASK_PID")"
    fi
    [[ -f "$LOCK_LIB" ]] || die_write "state-lock.sh not found at $LOCK_LIB"
    # shellcheck source=state-lock.sh
    source "$LOCK_LIB"
    state_lock_acquire "$STATE_FILE" || exit $?
    trap 'state_lock_release' EXIT
    DOC="$(read_document)" || exit $?
    NOW="$(date -u +%FT%TZ)"
    NEW_DOC="$(printf '%s' "$DOC" | jq \
      --arg repo "$REPO_KEY" --arg sid "$SESSION_ID" --arg id "$TASK_ID" \
      --arg type "$TASK_TYPE" --arg name "$TASK_NAME" --arg parent "$PARENT_AGENT" \
      --arg output "$OUTPUT_FILE" --arg checkpoint "$CHECKPOINT_PATH" --arg recovery "$RECOVERY_PATH" \
      --arg work "$WORK_ITEM" --arg pid "$TASK_PID" --arg pidstart "$TASK_PID_START" --arg now "$NOW" '
        .repos = (.repos // {})
        | .repos[$repo] = (.repos[$repo] // {})
        | (.repos[$repo].background_tasks // []) as $tasks
        | ({task_id:$id, name:$name, type:$type, session_id:$sid,
            repo_key:$repo,
            parent_agent_id:($parent | if length > 0 then . else null end),
            work_item:($work | if length > 0 then . else null end),
            output_file:($output | if length > 0 then . else null end),
            checkpoint_path:($checkpoint | if length > 0 then . else null end),
            recovery_path:($recovery | if length > 0 then . else null end),
            task_pid:(if $pid == "" then null else ($pid | tonumber) end),
            task_pid_start:(if $pidstart == "" then null else $pidstart end),
            status:"running", started_at:$now, updated_at:$now}
           # Registration is a partial upsert: an omitted artifact argument
           # preserves previously known recovery metadata for this runtime ID.
           | with_entries(select(.value != null))) as $entry
        | .repos[$repo].background_tasks =
            (if any($tasks[]?; .task_id == $id and .session_id == $sid)
             then $tasks | map(if .task_id == $id and .session_id == $sid
                               then . as $current
                                 | ($current + $entry)
                                 | .status = ($current.status // "running")
                                 | .started_at = ($current.started_at // $now)
                               else . end)
             else $tasks + [$entry] end)
        | .last_updated = $now
        | .schema_version = (.schema_version // 2)
      ' 2>/dev/null)" || die_parse "could not register task"
    write_document "$NEW_DOC"
    ;;

  transition)
    [[ -n "$SESSION_ID" ]] || die_usage "--transition requires --session"
    [[ -n "$TASK_ID" ]] || die_usage "--transition requires --task-id"
    case "$TARGET_STATUS" in running|stopping|stopped|done|failed|stop_failed|rearming|rearmed|abandoned) ;;
      *) die_usage "invalid transition status '$TARGET_STATUS'" ;;
    esac
    if [[ -n "$EXPECTED_STATUS" ]]; then
      case "$EXPECTED_STATUS" in running|stopping|stopped|done|failed|stop_failed|rearming|rearmed|abandoned) ;;
        *) die_usage "invalid --from-status '$EXPECTED_STATUS'" ;;
      esac
    fi
    [[ -f "$LOCK_LIB" ]] || die_write "state-lock.sh not found at $LOCK_LIB"
    # shellcheck source=state-lock.sh
    source "$LOCK_LIB"
    state_lock_acquire "$STATE_FILE" || exit $?
    trap 'state_lock_release' EXIT
    DOC="$(read_document)" || exit $?
    FOUND="$(printf '%s' "$DOC" | jq -r --arg r "$REPO_KEY" --arg s "$SESSION_ID" --arg i "$TASK_ID" \
      '[.repos[$r].background_tasks[]? | select(.session_id==$s and .task_id==$i)] | length' 2>/dev/null)" || \
      die_parse "could not inspect registry"
    (( FOUND > 0 )) || die_missing "task '$TASK_ID' not found for session '$SESSION_ID'"
    CURRENT_STATUS="$(printf '%s' "$DOC" | jq -r --arg r "$REPO_KEY" --arg s "$SESSION_ID" --arg i "$TASK_ID" \
      '.repos[$r].background_tasks[]? | select(.session_id==$s and .task_id==$i) | .status' 2>/dev/null)" || \
      die_parse "could not inspect current task status"
    if [[ -n "$EXPECTED_STATUS" && "$CURRENT_STATUS" != "$EXPECTED_STATUS" ]]; then
      die_conflict "task '$TASK_ID' is '$CURRENT_STATUS', expected '$EXPECTED_STATUS'"
    fi
    # Terminal outcomes are monotonic. Delayed SubagentStop/TaskStop events
    # are common during wind-down and must not rewrite a newer recovery
    # decision (for example stopped -> done or done -> stopped).
    TRANSITION_ALLOWED=0
    if [[ "$CURRENT_STATUS" == "$TARGET_STATUS" ]]; then
      TRANSITION_ALLOWED=1
    else
      case "$CURRENT_STATUS:$TARGET_STATUS" in
        running:stopping|running:stopped|running:done|running:failed|running:stop_failed|running:abandoned|\
        stopping:stopped|stopping:done|stopping:failed|stopping:stop_failed|stopping:abandoned|\
        stop_failed:stopping|stop_failed:stopped|stop_failed:done|stop_failed:failed|stop_failed:abandoned|\
        stopped:rearming|stopped:rearmed|rearming:rearmed|rearming:stopped|rearming:failed|rearming:abandoned)
          TRANSITION_ALLOWED=1 ;;
      esac
    fi
    # A stale terminal notification is an idempotent no-op, not a tracking
    # failure: preserve the newer state and let the hook complete cleanly.
    (( TRANSITION_ALLOWED == 1 )) || exit 0
    NOW="$(date -u +%FT%TZ)"
    NEW_DOC="$(printf '%s' "$DOC" | jq --arg r "$REPO_KEY" --arg s "$SESSION_ID" \
      --arg i "$TASK_ID" --arg status "$TARGET_STATUS" --arg now "$NOW" '
        .repos[$r].background_tasks |= map(
          if .session_id==$s and .task_id==$i
          then .status=$status | .updated_at=$now else . end)
        | .last_updated=$now
      ' 2>/dev/null)" || die_parse "could not transition task"
    write_document "$NEW_DOC"
    ;;

  reap)
    [[ -n "$SESSION_ID" ]] || die_usage "--reap requires --session"
    [[ -n "$LIVE_IDS_FILE" ]] || die_usage "--reap requires --live-ids-file"
    [[ -f "$LIVE_IDS_FILE" ]] || die_missing "live id list not found: $LIVE_IDS_FILE"
    LIVE_IDS="$(jq -c '
        if type != "array" then error("live id list must be a JSON array")
        elif length > 0 and ([.[] | select(type == "string" and length > 0)] | length) == 0
          then error("live id list has entries but no string ids")
        else map(select(type == "string" and length > 0)) | unique
        end
      ' "$LIVE_IDS_FILE")" || die_parse "live id list was refused"
    [[ -n "$LIVE_IDS" ]] || die_parse "live id list must be a JSON array"
    REAP_GRACE_S="${CLAUDE_BACKGROUND_TASK_REAP_GRACE_S:-120}"
    [[ "$REAP_GRACE_S" =~ ^[0-9]+$ ]] || die_usage "CLAUDE_BACKGROUND_TASK_REAP_GRACE_S must be a non-negative integer"
    [[ -f "$LOCK_LIB" ]] || die_write "state-lock.sh not found at $LOCK_LIB"
    # shellcheck source=state-lock.sh
    source "$LOCK_LIB"
    state_lock_acquire "$STATE_FILE" || exit $?
    trap 'state_lock_release' EXIT
    DOC="$(read_document)" || exit $?
    NOW="$(date -u +%FT%TZ)"
    RESULT="$(printf '%s' "$DOC" | jq -c \
      --arg repo "$REPO_KEY" --arg sid "$SESSION_ID" --arg now "$NOW" \
      --argjson all "$([[ "$ALL_REPOS" == true ]] && printf true || printf false)" \
      --argjson live "$LIVE_IDS" --argjson grace "$REAP_GRACE_S" '
        def in_scope($rk): $all or $rk == $repo;
        ($now | fromdateiso8601) as $now_s
        | def touched_s:
          [.started_at, .updated_at][]
          | select(type == "string") | (fromdateiso8601? // empty);
        # Registered or updated after the runtime may have taken its list.
        def within_grace: ([touched_s] | max // null) as $t
          | $t != null and $t > ($now_s - $grace);
        def live_unlisted:
          (.status == "running" or .status == "stopping" or .status == "stop_failed")
          and (.task_id | type == "string" and length > 0)
          and .session_id == $sid
          and (.task_id as $id | $live | index($id) | not)
          and (within_grace | not);
        [ .repos // {} | to_entries[] | .key as $rk
          | select(in_scope($rk))
          | .value.background_tasks[]? | select(live_unlisted) ] as $hit
        | if ($hit | length) == 0 then {retired:0, doc:.}
          else
            .repos |= with_entries(
              if in_scope(.key) and (.value.background_tasks | type) == "array"
              then .value.background_tasks |= map(
                if live_unlisted
                then .status = (if .status == "stopping" then "stopped" else "abandoned" end)
                     | .updated_at = $now
                else . end)
              else . end)
            | .last_updated = $now
            | {retired: ($hit | length), doc:.}
          end
      ' 2>/dev/null)" || die_parse "could not reap unlisted tasks"
    RETIRED="$(printf '%s' "$RESULT" | jq -r '.retired' 2>/dev/null)" || die_parse "could not read reap result"
    [[ "$RETIRED" =~ ^[0-9]+$ ]] || die_parse "could not read reap result"
    if (( RETIRED > 0 )); then
      NEW_DOC="$(printf '%s' "$RESULT" | jq -c '.doc' 2>/dev/null)" || die_parse "could not read reaped document"
      write_document "$NEW_DOC"
    fi
    printf '{"retired":%s}\n' "$RETIRED"
    ;;

  reap-proven)
    [[ -f "$LOCK_LIB" ]] || die_write "state-lock.sh not found at $LOCK_LIB"
    # shellcheck source=state-lock.sh
    source "$LOCK_LIB"
    state_lock_acquire "$STATE_FILE" || exit $?
    trap 'state_lock_release' EXIT
    DOC="$(read_document)" || exit $?
    CANDIDATES="$(printf '%s' "$DOC" | jq -c \
      --arg repo "$REPO_KEY" \
      --argjson all "$([[ "$ALL_REPOS" == true ]] && printf true || printf false)" '
        [ .repos // {} | to_entries[] | .key as $rk
          | select($all or $rk == $repo)
          | .value.background_tasks[]?
          | select(.status == "running" or .status == "stopping" or .status == "stop_failed")
          | select(.task_id | type == "string" and length > 0)
          | select(.session_id | type == "string" and length > 0)
          | {repo:$rk, session_id, task_id, status,
             task_pid: (.task_pid | if type == "number" then tostring else "" end),
             task_pid_start: (.task_pid_start // ""),
             output_file: (.output_file // "")}
        ]
      ' 2>/dev/null)" || die_parse "could not inspect registry for proven reap"
    RETIRE_LINES="$(mktemp)" || die_write "mktemp failed"
    trap 'rm -f "$RETIRE_LINES"; state_lock_release' EXIT
    : > "$RETIRE_LINES"
    # One jq emits every candidate. The loop only stats processes and output
    # files; it must not spawn a jq per row while the state lock is held.
    while IFS=$'\x1f' read -r cur_repo cur_session cur_id cur_status cur_pid cur_start cur_output || [[ -n "${cur_repo:-}" ]]; do
      [[ -n "$cur_repo" && -n "$cur_session" && -n "$cur_id" ]] || continue
      target=""
      if [[ -n "$cur_pid" ]]; then
        if pid_confirmed_gone "$cur_pid" "$cur_start"; then
          target="$(unlisted_status "$cur_status")"
        fi
      elif exit_target="$(output_exit_target "$cur_output" "$cur_status")"; then
        target="$exit_target"
      fi
      [[ -n "$target" ]] || continue
      jq -nc --arg repo "$cur_repo" --arg session "$cur_session" --arg id "$cur_id" --arg status "$target" \
        '{repo:$repo, session_id:$session, task_id:$id, status:$status}' >> "$RETIRE_LINES"
    done < <(printf '%s' "$CANDIDATES" | jq -r '
        .[] | [.repo, .session_id, .task_id, .status, .task_pid, .task_pid_start, .output_file]
        | join("\u001f")')
    RETIRE_JSON="$(jq -s '.' "$RETIRE_LINES" 2>/dev/null)" || die_parse "could not build proven-reap set"
    rm -f "$RETIRE_LINES"
    RETIRED="$(printf '%s' "$RETIRE_JSON" | jq -r 'length' 2>/dev/null)" || die_parse "could not count proven reap"
    [[ "$RETIRED" =~ ^[0-9]+$ ]] || die_parse "could not count proven reap"
    if (( RETIRED > 0 )); then
      NOW="$(date -u +%FT%TZ)"
      NEW_DOC="$(printf '%s' "$DOC" | jq -c --argjson retire "$RETIRE_JSON" --arg now "$NOW" '
          reduce $retire[] as $r (.;
            .repos[$r.repo].background_tasks |= map(
              if .session_id == $r.session_id and .task_id == $r.task_id
                 and (.status == "running" or .status == "stopping" or .status == "stop_failed")
              then .status = $r.status | .updated_at = $now
              else . end)
          )
          | .last_updated = $now
        ' 2>/dev/null)" || die_parse "could not apply proven reap"
      write_document "$NEW_DOC"
    fi
    printf '{"retired":%s}\n' "$RETIRED"
    ;;

  list|count)
    DOC="$(read_document)" || exit $?
    TTL="${CLAUDE_BACKGROUND_TASK_TTL_S:-86400}"
    [[ "$TTL" =~ ^[0-9]+$ ]] || TTL=86400
    NOW_EPOCH="$(date -u +%s)"
    OUT="$(printf '%s' "$DOC" | jq \
      --arg r "$REPO_KEY" --arg sid "$SESSION_ID" --arg status "$STATUS_FILTER" \
      --argjson live "$LIVE_ONLY" --argjson now "$NOW_EPOCH" --argjson ttl "$TTL" '
        [ .repos[$r].background_tasks[]?
          | select($sid == "" or .session_id == $sid)
          | select($status == "" or .status == $status)
          | select(($live | not) or (.status == "running" or .status == "stopping" or .status == "stop_failed"))
          | . + {stale: ((.updated_at // .started_at // "") as $t
              | if $t == "" then true
                else ($t | fromdateiso8601? // null) as $e
                | if $e == null then true else ($now - $e) >= $ttl end end)}
        ]
      ' 2>/dev/null)" || die_parse "could not list background tasks"
    if [[ "$MODE" == count ]]; then jq -r 'length' <<<"$OUT"; else printf '%s\n' "$OUT"; fi
    ;;
esac
