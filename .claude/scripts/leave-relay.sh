#!/usr/bin/env bash
# leave-relay.sh — Prove a repo leave-time declaration to every other session and record each session's own wind-down watch (issue #2349).
# catalog: scheduling-monitoring — Prove a repo leave-time declaration to other sessions and record each session's own wind-down watch (issue #2349)
#
# PURPOSE
#   One live declaration (.leave + .window) is the only clock. Each session
#   arms its own Monitor. This script tells a session which of those is true,
#   and refuses a generation that is not the one the declaration currently
#   records. It never arms, changes, or cancels a leave time.
#
# USAGE
#   leave-relay.sh status  --repo OWNER/NAME --session ID [--now EPOCH]
#   leave-relay.sh recover --repo OWNER/NAME --session ID [--now EPOCH]
#   leave-relay.sh notice  --repo OWNER/NAME --session ID
#   leave-relay.sh prove   --repo OWNER/NAME --generation TOKEN
#   leave-relay.sh ack     --repo OWNER/NAME --session ID --generation TOKEN
#                          --task-id ID [--role declarer|relay]
#   leave-relay.sh begin    --repo OWNER/NAME --session ID --generation TOKEN
#   leave-relay.sh complete --repo OWNER/NAME --session ID --generation TOKEN
#   leave-relay.sh drop    --repo OWNER/NAME --session ID
#   leave-relay.sh --help | -h
#
# STATUS / RECOVER prints one line and exits 0, or `unreadable` and exits 4:
#   none
#   none stop TASK
#   arm GEN EPOCH
#   arm GEN EPOCH stop TASK
#   due GEN
#   due GEN stop TASK
#   watching GEN
#   done
#   declarer GEN EPOCH          (recover only: this session should run
#                                /leave-by Step 11; do not TaskStop from this line)
# A session with nothing to do gets `none`, `done`, or `watching` and no other
# text. `stop TASK` names a watch whose generation is no longer current.
#
# PROVE prints `proved` (exit 0) or `rejected` (exit 1). A token proves only
# when .leave.active is true, winddown_scheduled is not false, and the token
# equals declaration_generation, or winddown_generation when the declaration
# copy is absent. Exit 4 is an unreadable state file.
#
# EXIT CODES
#   0  requested operation succeeded
#   1  prove, begin, ack or complete rejected the generation; nothing was written
#   2  usage error
#   4  state could not be read (not "no declaration")

set -u

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
SS="$SELF_DIR/session-state.sh"

usage_error() {
  printf 'ERROR: %s\n' "$1" >&2
  printf 'Run leave-relay.sh --help for usage.\n' >&2
  exit 2
}

show_help() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf 'leave-relay.sh: could not extract help header\n' >&2; return 70; }
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  show_help
  exit $?
fi

CMD="${1:-}"
shift || usage_error "missing command"
case "$CMD" in
  status|recover|notice|prove|ack|begin|complete|drop) ;;
  *) usage_error "unknown command: $CMD" ;;
esac

REPO=""
SESSION=""
GENERATION=""
TASK_ID=""
ROLE="relay"
NOW=""

while [ $# -gt 0 ]; do
  case "$1" in
    --repo)
      [ $# -ge 2 ] || usage_error "--repo needs OWNER/NAME"
      REPO="$2"; shift 2 ;;
    --session)
      [ $# -ge 2 ] || usage_error "--session needs an id"
      SESSION="$2"; shift 2 ;;
    --generation)
      [ $# -ge 2 ] || usage_error "--generation needs a token"
      GENERATION="$2"; shift 2 ;;
    --task-id)
      [ $# -ge 2 ] || usage_error "--task-id needs an id"
      TASK_ID="$2"; shift 2 ;;
    --role)
      [ $# -ge 2 ] || usage_error "--role needs declarer or relay"
      ROLE="$2"; shift 2 ;;
    --now)
      [ $# -ge 2 ] || usage_error "--now needs a unix epoch"
      NOW="$2"; shift 2 ;;
    *) usage_error "unknown argument: $1" ;;
  esac
done

safe_repo() {
  [[ "$1" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]
}

safe_token() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,119}$ ]]
}

[ -n "$REPO" ] || usage_error "--repo is required"
safe_repo "$REPO" || usage_error "--repo must be OWNER/NAME"
case "$CMD" in
  prove) ;;
  *)
    [ -n "$SESSION" ] || usage_error "--session is required"
    safe_token "$SESSION" || usage_error "--session has an unsafe character"
    ;;
esac
case "$CMD" in
  prove|ack|begin|complete)
    [ -n "$GENERATION" ] || usage_error "--generation is required"
    safe_token "$GENERATION" || usage_error "--generation has an unsafe character"
    ;;
esac
case "$CMD" in
  ack)
    [ -n "$TASK_ID" ] || usage_error "--task-id is required"
    safe_token "$TASK_ID" || usage_error "--task-id has an unsafe character"
    case "$ROLE" in
      declarer|relay) ;;
      *) usage_error "--role must be declarer or relay" ;;
    esac
    ;;
esac
if [ -n "$NOW" ]; then
  printf '%s' "$NOW" | grep -E '^[0-9]{1,11}$' >/dev/null 2>&1 || usage_error "--now must be a unix epoch"
else
  NOW=$(date -u +%s) || usage_error "could not read the clock"
fi

[ -x "$SS" ] || usage_error "session-state.sh is not executable beside this script"
if [ -z "${HOME:-}" ]; then
  printf 'ERROR: HOME is unset — session state is unavailable\n' >&2
  exit 4
fi

# The existing ceiling ticks every 30 seconds. Most sessions have no declared
# deadline. This is only a cheap negative screen on the atomic state file.
# The normal reader and generation proof below govern every positive notice.
if [ "$CMD" = notice ]; then
  [ -s "$HOME/.claude/session-state.json" ] || exit 0
  jq -e --arg r "$REPO" '.repos[$r].leave.active == true' \
    "$HOME/.claude/session-state.json" >/dev/null 2>&1 || exit 0
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/leave-relay.XXXXXX") || {
  printf 'ERROR: cannot create a temporary directory\n' >&2
  exit 4
}
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# --get does not take the write lock. A missing file is exit 3 ("none"),
# anything else non-zero is unreadable. Retry exit 6 once.
ss_get() {
  SS_RC=0
  SS_OUT=$("$SS" --get-json "$1" 2>"$TMP/get.err") || SS_RC=$?
  if [ "$SS_RC" -eq 6 ]; then
    SS_RC=0
    SS_OUT=$("$SS" --get-json "$1" 2>"$TMP/get.err") || SS_RC=$?
  fi
}

LEAVE_PATH=".repos[\"$REPO\"].leave"
WATCHES_PATH=".repos[\"$REPO\"].leave_watches"
WATCH_PATH=".repos[\"$REPO\"].leave_watches[\"$SESSION\"]"

load_leave() {
  ss_get "$LEAVE_PATH"
  if [ "$SS_RC" -eq 3 ]; then
    printf 'null\n' > "$TMP/leave.json"
    return 0
  fi
  if [ "$SS_RC" -ne 0 ]; then
    return 4
  fi
  printf '%s\n' "$SS_OUT" > "$TMP/leave.json"
  jq -e 'type == "object" or . == null' "$TMP/leave.json" >/dev/null 2>&1 || return 4
  return 0
}

load_watches() {
  ss_get "$WATCHES_PATH"
  if [ "$SS_RC" -eq 3 ]; then
    printf 'null\n' > "$TMP/watches.json"
    return 0
  fi
  if [ "$SS_RC" -ne 0 ]; then
    return 4
  fi
  printf '%s\n' "$SS_OUT" > "$TMP/watches.json"
  jq -e 'type == "object" or . == null' "$TMP/watches.json" >/dev/null 2>&1 || return 4
  return 0
}

# Proof token. Empty when there is nothing a relay may act on.
# declaration_generation wins; winddown_generation is the legacy copy.
proof_token() {
  jq -r '
    if . == null or .active != true or .winddown_scheduled == false then ""
    elif (.declaration_generation | type) == "string" and .declaration_generation != "" then .declaration_generation
    elif (.winddown_generation | type) == "string" and .winddown_generation != "" then .winddown_generation
    else "" end
  ' "$TMP/leave.json"
}

checkin_epoch() {
  jq -r '
    if . == null then ""
    elif (.checkin_epoch | type) == "number" and (.checkin_epoch | floor) == .checkin_epoch and .checkin_epoch >= 0 then (.checkin_epoch | tostring)
    else "" end
  ' "$TMP/leave.json"
}

my_field() {
  jq -r --arg s "$SESSION" --arg f "$1" '
    if . == null or (.[$s] | type) != "object" then ""
    else (.[$s][$f] // "") | if type == "string" or type == "number" or type == "boolean" then tostring else "" end
    end
  ' "$TMP/watches.json"
}

declarer_present() {
  jq -r --arg g "$1" '
    if . == null or type != "object" then "no"
    elif any(.[]; type == "object" and .role == "declarer" and .generation == $g) then "yes"
    else "no" end
  ' "$TMP/watches.json"
}

emit_with_stop() {
  local line="$1" task gen proof
  task=$(my_field task_id)
  gen=$(my_field generation)
  proof=$(proof_token)
  # A cancelled declaration has an empty proof. Any recorded task is then stale.
  if [ -n "$task" ] && { [ -z "$proof" ] || [ "$gen" != "$proof" ]; }; then
    printf '%s stop %s\n' "$line" "$task"
  else
    printf '%s\n' "$line"
  fi
}

do_status() {
  local proof epoch mine_gen mine_task mine_role mine_done has_declarer recover_mode line
  load_leave || { printf 'unreadable\n'; exit 4; }
  load_watches || { printf 'unreadable\n'; exit 4; }
  proof=$(proof_token)
  if [ -z "$proof" ]; then
    emit_with_stop "none"
    exit 0
  fi
  epoch=$(checkin_epoch)
  if [ -z "$epoch" ]; then
    printf 'unreadable\n'
    exit 4
  fi
  mine_gen=$(my_field generation)
  mine_task=$(my_field task_id)
  mine_role=$(my_field role)
  mine_done=$(my_field completed)
  if [ "$mine_gen" = "$proof" ] && [ "$mine_done" = "true" ]; then
    printf 'done\n'
    exit 0
  fi
  recover_mode=0
  [ "$CMD" = "recover" ] && recover_mode=1
  if [ "$recover_mode" -eq 1 ]; then
    has_declarer=$(declarer_present "$proof")
    if [ "$mine_role" = "declarer" ] || [ "$has_declarer" != "yes" ]; then
      printf 'declarer %s %s\n' "$proof" "$epoch"
      exit 0
    fi
  fi
  # 120s early is the same jitter /leave-by Step 8 allows a one-shot Monitor.
  if [ $((NOW + 120)) -ge "$epoch" ]; then
    emit_with_stop "due $proof"
    exit 0
  fi
  if [ "$mine_gen" = "$proof" ] && [ -n "$mine_task" ]; then
    printf 'watching %s\n' "$proof"
    exit 0
  fi
  emit_with_stop "arm $proof $epoch"
  exit 0
}

# A notice prompts a read in this session. It never carries a generation or
# grants permission to pause. Wait for the declarer's own ack so its ceiling
# cannot mistake the publication/ack gap for a declaration from a peer.
do_notice() {
  local proof
  load_leave && load_watches || exit 4
  proof=$(proof_token)
  [ -n "$proof" ] && safe_token "$proof" || exit 0
  [ "$(declarer_present "$proof")" = yes ] || exit 0
  if [ "$(my_field generation)" = "$proof" ] && { [ -n "$(my_field task_id)" ] || [ "$(my_field begun)" = true ] || [ "$(my_field completed)" = true ]; }; then
    exit 0
  fi
  printf "Leave-time notice: run leave-relay.sh status --repo %s --session %s now. Follow /leave-by Step 8r: arm and ack this session's Monitor on arm; run Step 8r's begin proof and pause this thread within the remaining recorded deadline on due. Stay quiet otherwise. Never arm, change or cancel a deadline from this notice.\n" "$REPO" "$SESSION"
}

do_prove() {
  local proof
  load_leave || { printf 'unreadable\n'; exit 4; }
  proof=$(proof_token)
  if [ -n "$proof" ] && [ "$proof" = "$GENERATION" ]; then
    printf 'proved\n'
    exit 0
  fi
  printf 'rejected\n'
  exit 1
}

do_ack() {
  local proof now_iso obj rc has mine_role
  rc=0
  do_prove_quiet || rc=$?
  if [ "$rc" -ne 0 ]; then
    exit "$rc"
  fi
  load_watches || { printf 'unreadable\n'; exit 4; }
  proof=$(proof_token)
  if [ "$ROLE" = "declarer" ]; then
    has=$(declarer_present "$proof")
    mine_role=$(my_field role)
    if [ "$has" = "yes" ] && [ "$mine_role" != "declarer" ]; then
      printf 'rejected\n'
      exit 1
    fi
  fi
  now_iso=$(date -u +%Y-%m-%dT%H:%M:%SZ) || { printf 'unreadable\n'; exit 4; }
  obj=$(jq -nc --arg g "$proof" --arg t "$TASK_ID" --arg r "$ROLE" --arg at "$now_iso" \
    '{generation:$g, task_id:$t, role:$r, completed:false, acked_at:$at}') || {
    printf 'unreadable\n'
    exit 4
  }
  rc=0
  "$SS" --set "$WATCH_PATH=$obj" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 6 ]; then
    rc=0
    "$SS" --set "$WATCH_PATH=$obj" >/dev/null 2>&1 || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    printf 'unreadable\n'
    exit 4
  fi
  printf 'acked\n'
  exit 0
}

do_prove_quiet() {
  local proof
  # Returns 1 on rejection (line already printed) and 4 on an unreadable
  # record (line already printed). ack and complete exit with that status.
  load_leave || { printf 'unreadable\n'; return 4; }
  proof=$(proof_token)
  if [ -n "$proof" ] && [ "$proof" = "$GENERATION" ]; then
    return 0
  fi
  printf 'rejected\n'
  return 1
}

do_receipt() {
  local prior obj epoch now_iso rc attempt proof result
  # Verify the declaration and the prior session receipt under one write lock.
  # Retry a concurrent declarer disarm or watcher update against its new state.
  for attempt in 1 2; do
    load_leave && load_watches || { printf 'unreadable\n'; exit 4; }
    proof=$(proof_token)
    prior=$(jq -c --arg s "$SESSION" '.[$s] // null' "$TMP/watches.json") || exit 4
    if [ "$CMD" = begin ]; then
      epoch=$(checkin_epoch)
      if [ "$proof" != "$GENERATION" ] || [ -z "$epoch" ] || [ $((NOW + 120)) -lt "$epoch" ] ||
         [ "$(declarer_present "$GENERATION")" != yes ]; then break; fi
      if [ "$(my_field generation)" = "$GENERATION" ]; then
        [ "$(my_field role)" != declarer ] || break
        if [ "$(my_field completed)" = true ]; then printf 'done\n'; exit 0; fi
        obj=$(jq -c '.begun = true' <<<"$prior") || exit 4
      else
        # Inline due: this session never armed a Monitor. Give the proof a
        # receipt without inventing a runtime task ID.
        now_iso=$(date -u +%FT%TZ) || exit 4
        obj=$(jq -nc --arg g "$GENERATION" --arg at "$now_iso" \
          '{generation:$g, role:"relay", task_id:null, begun:true, completed:false, acked_at:$at}') || exit 4
      fi
      result=proved
    else
      [ "$(my_field generation)" = "$GENERATION" ] || break
      if [ "$proof" != "$GENERATION" ]; then
        # Step 8.6 naturally retires the declaration after the declarer
        # finishes. Step 9 cancellation clears the generation copy instead.
        # Only complete an existing peer receipt; never authorise a new pause.
        [ "$(my_field role)" = relay ] &&
          { [ "$(my_field begun)" = true ] || [ -n "$(my_field task_id)" ]; } &&
          jq -e --arg g "$GENERATION" '.active == false and .winddown_generation == null
            and .declaration_generation == $g and .winddown_scheduled != false' \
            "$TMP/leave.json" >/dev/null || break
      fi
      obj=$(jq -c '.completed = true' <<<"$prior") || exit 4
      result=completed
    fi
    rc=0
    "$SS" --cas "$WATCH_PATH=$obj" --expect "$prior" \
      --expect-at "$LEAVE_PATH" "$(jq -c . "$TMP/leave.json")" >/dev/null 2>&1 || rc=$?
    case "$rc" in
      0) printf '%s\n' "$result"; exit 0 ;;
      7) continue ;;
      6) [ "$attempt" -lt 2 ] && continue ;;
    esac
    printf 'unreadable\n'; exit 4
  done
  printf 'rejected\n'; exit 1
}

do_drop() {
  local rc
  load_leave || { printf 'unreadable\n'; exit 4; }
  rc=0
  "$SS" --set "$WATCH_PATH=null" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 6 ]; then
    rc=0
    "$SS" --set "$WATCH_PATH=null" >/dev/null 2>&1 || rc=$?
  fi
  if [ "$rc" -eq 3 ]; then
    printf 'dropped\n'
    exit 0
  fi
  if [ "$rc" -ne 0 ]; then
    printf 'unreadable\n'
    exit 4
  fi
  printf 'dropped\n'
  exit 0
}

case "$CMD" in
  status|recover) do_status ;;
  notice) do_notice ;;
  prove) do_prove ;;
  ack) do_ack ;;
  begin|complete) do_receipt ;;
  drop) do_drop ;;
esac
