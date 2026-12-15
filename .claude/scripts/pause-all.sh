#!/usr/bin/env bash
# pause-all.sh — One /pause reaches every thread in its scope: this repo, or every repo on this computer (issues #2631, #2707).
# catalog: session-state-locking — Discover the active sessions in a repo or across repos, pause each one sub-threads first, name the owner of every watcher, and report any session whose stop is not confirmed
#
# PURPOSE
#   One session's pause arms its own launch gate and stops its own work. This
#   script delivers that pause to every session in a scope. --scope repo (plain
#   /pause) reaches the invoking session, every session it started, and every
#   other active session in the same repo, and touches no other repo. --scope
#   machine (/pause --all, the default here) reaches every repo on this
#   computer. Each target gets its own launch gate, its own refill pause, and
#   its own .pauses[<session>] record. A session that cannot be reached, or
#   whose stop cannot be confirmed, is reported as not confirmed and is never
#   counted as paused. The verdict is incomplete when any such session exists.
#   /pause --this-thread does not call this script.
#
# SCOPE AND LINEAGE
#   The machine-wide order is current.json; a repo order is its own file under
#   current.d/, so one repo's pause never supersedes another's. --lineage PATH
#   is the app's linked-session listing (startedBy names each session's
#   parent); it is joined to the registry on the host session id the relay
#   hook records, or on a working directory exactly one listed session and one
#   registry row share. Nothing is inferred from a title. Targets are ordered
#   sub-threads deepest first, then the rest, then the invoking session.
#
# PROOF
#   Only a live operator command writes an order. --dispatch and --stage require
#   both --live and PAUSE_ALL_LIVE=1, which the /pause skill exports only when
#   the user typed /pause --all in that turn. --from-text always refuses and
#   writes nothing, including when the text quotes a real generation. --apply
#   honors only the current on-disk order: it recomputes the proof from the
#   nonce stored in that file and refuses a mismatch, a generation that is not
#   current, a superseded order, a session that is not a target, and a second
#   apply of the same generation (a replay writes nothing).
#
# DISCOVERY
#   With no --sessions, the registry under the pause-all directory is the
#   source. The pause-all-relay.sh hook writes one entry per session at
#   SessionStart (and on the first prompt or tool call of a session that
#   predates the hook) under the hook-native session_id that
#   pause-launch-gate.sh matches on, refreshes its mtime on every prompt and
#   tool call, and removes it at SessionEnd. An entry not refreshed for
#   PAUSE_ALL_STALE_HOURS (default 12) belongs to a session that crashed or was
#   killed: it is reported as unreachable with reason "stale", is not gated,
#   and does not hold the verdict incomplete. An entry older than
#   PAUSE_ALL_PRUNE_HOURS (default 168) is deleted at discovery.
#   --sessions PATH accepts the list_sessions shapes (a bare array, or an object
#   with sessions, data, or results). A row with no repo but a working
#   directory (cwd, workingDirectory, working_directory, worktree_path, or
#   project_path) is mapped to that directory's origin repo. Archived sessions
#   are not active. A session marked reachable:false is named and not paused.
#
# USAGE
#   pause-all.sh --register --session ID (--repo owner/name | --cwd DIR)
#                [--thread TITLE] [--idle] [--unreachable] [--tasks-unknown]
#                [--task ID[:live|stopped]] [--host-session HOST_ID]
#   pause-all.sh --unregister --session ID
#   pause-all.sh --discover [--sessions PATH]
#   pause-all.sh --stage --live --session ID [--scope repo|machine]
#                [--window-minutes N] [--sessions PATH]
#                [--lineage PATH] [--host-session HOST_ID]
#   pause-all.sh --dispatch --live --session ID [--scope repo|machine]
#                [--window-minutes N] [--sessions PATH] [--repo owner/name]
#                [--lineage PATH] [--host-session HOST_ID] [--json]
#   pause-all.sh --apply --session ID [--generation G] [--repo owner/name]
#   pause-all.sh --from-text --session ID [--text STRING]
#   pause-all.sh --confirm-stops --session ID [--generation G]
#   pause-all.sh --pending --session ID [--generation G]
#   pause-all.sh --wake-list --session ID [--generation G] [--json]
#   pause-all.sh --report [--session ID] [--generation G] [--json]
#   pause-all.sh --list [--repo owner/name] [--json]
#   pause-all.sh --resume --session ID [--resume-refill]
#   pause-all.sh --stage-resume --live --session ID --repo owner/name [--json]
#   pause-all.sh --resume-pending --session ID [--generation G]
#
#   --wake-list prints the targets still unconfirmed, in dispatch order, each
#   with its host session id; --json adds the exact text to send each one.
#   The text only points at the order on disk.
#   --confirm-stops confirms every open order naming the session. It exits 6,
#   naming each task, while the background-task registry still lists a live
#   task for that session.
#   --stage-resume writes one resume order naming every other thread a pause
#   in that repo still holds parked; it clears no gate and launches nothing.
#   --resume-pending prints that order's generation while this session's pause
#   from it is still parked.
#
#   --pending prints the current generation while this session is a target
#   whose pause is not confirmed and not resumed; otherwise it prints nothing.
#   A pause record already closed by /go-on or /pause-resume counts as
#   resumed, and its receipt is marked resumed.
#   Once every target is confirmed, resumed, or stale, the order is closed:
#   the relay hook stops asking and --apply of a closed order exits 4 unless
#   it is a replay.
#   --list and --resume cover every applied pause, confirmed or not; --list
#   shows which.
#   pause-all.sh --plain --session ID --repo owner/name [--window-minutes N]
#   pause-all.sh --help
#
# EXIT STATUS
#   0  finished. A dispatch whose verdict is incomplete still exits 0; the
#      report carries the verdict. A replayed --apply exits 0 and writes nothing.
#   2  usage error
#   3  --scope repo, and the invoking session's repo is unknown. Nothing was
#      written.
#   4  refused (forged, stale, superseded, text-borne, or not a target).
#      Nothing was written.
#   5  jq or a sibling helper is missing
#   6  --confirm-stops: the task registry still lists a live task for this
#      session. Nothing was confirmed.
#
# ENVIRONMENT
#   PAUSE_ALL_LIVE=1      Required together with --live.
#   PAUSE_ALL_STALE_HOURS Hours without a prompt or tool call before a
#                         registry entry is stale (default 12).
#   PAUSE_ALL_PRUNE_HOURS Hours before a stale registry entry is deleted
#                         (default 168).
#   PAUSE_ALL_RESUME_HOURS Hours a resume order stays in force (default 24).
#   CLAUDE_PAUSE_ALL_DIR  State directory (default ~/.claude/pause-all).
#   HOME                  session-state.json and the default state directory.
#
# Mechanism: .claude/reference/pause-all.md
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SESSION_STATE_SH="$SCRIPT_DIR/session-state.sh"
EXECUTION_PAUSE_SH="$SCRIPT_DIR/execution-pause.sh"

print_help() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
}

die_usage() { printf 'pause-all.sh: %s\n' "$1" >&2; printf 'Run with --help for usage.\n' >&2; exit 2; }
die_helper() { printf 'pause-all.sh: %s\n' "$1" >&2; exit 5; }

command -v jq >/dev/null 2>&1 || die_helper "jq is required"
[[ -x "$SESSION_STATE_SH" ]] || die_helper "session-state.sh unavailable"
[[ -x "$EXECUTION_PAUSE_SH" ]] || die_helper "execution-pause.sh unavailable"
[[ -r "$SCRIPT_DIR/state-lock.sh" ]] || die_helper "state-lock.sh unavailable"
# shellcheck source=./state-lock.sh
source "$SCRIPT_DIR/state-lock.sh" || die_helper "could not load state-lock.sh"

MODE=""
SESSION_ID=""
REPO_OPT=""
THREAD_OPT=""
SESSIONS_PATH=""
WINDOW="15"
GENERATION_OPT=""
TEXT_OPT=""
JSON=0
LIVE_FLAG=0
IDLE_FLAG=0
UNREACHABLE_FLAG=0
RESUME_REFILL=0
TASKS_UNKNOWN=0
CWD_OPT=""
TASKS_JSON='[]'
SCOPE="machine"
LINEAGE_PATH=""
HOST_SESSION=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) print_help; exit 0 ;;
    --json) JSON=1; shift ;;
    --live) LIVE_FLAG=1; shift ;;
    --idle) IDLE_FLAG=1; shift ;;
    --unreachable) UNREACHABLE_FLAG=1; shift ;;
    --resume-refill) RESUME_REFILL=1; shift ;;
    --tasks-unknown) TASKS_UNKNOWN=1; shift ;;
    --register|--unregister|--discover|--stage|--dispatch|--apply|--from-text|--confirm-stops|--pending|--report|--list|--resume|--plain|--wake-list|--stage-resume|--resume-pending)
      [[ -z "$MODE" ]] || die_usage "only one mode may be supplied"
      MODE="${1#--}"; shift ;;
    --session|--repo|--thread|--sessions|--window-minutes|--generation|--text|--task|--cwd|--scope|--lineage|--host-session)
      [[ $# -ge 2 && -n "${2:-}" ]] || die_usage "$1 requires a value"
      key="$1"; value="$2"; shift 2
      case "$key" in
        --session) SESSION_ID="$value" ;;
        --repo) REPO_OPT="$value" ;;
        --thread) THREAD_OPT="$value" ;;
        --sessions) SESSIONS_PATH="$value" ;;
        --window-minutes) WINDOW="$value" ;;
        --generation) GENERATION_OPT="$value" ;;
        --text) TEXT_OPT="$value" ;;
        --cwd) CWD_OPT="$value" ;;
        --scope)
          case "$value" in machine|repo) SCOPE="$value" ;; *) die_usage "--scope must be machine or repo" ;; esac ;;
        --lineage) LINEAGE_PATH="$value" ;;
        --host-session)
          [[ ${#value} -le 256 && "$value" =~ ^[A-Za-z0-9_.:-]+$ ]] || die_usage "bad --host-session"
          HOST_SESSION="$value" ;;
        --task)
          tid="${value%%:*}"
          tstatus="${value#*:}"
          [[ "$tstatus" == "$value" ]] && tstatus="live"
          [[ "$tid" =~ ^[A-Za-z0-9_.:-]{1,128}$ ]] || die_usage "bad --task id"
          case "$tstatus" in live|running|stopped|stopping) ;; *) die_usage "bad --task status" ;; esac
          TASKS_JSON="$(jq -c --arg id "$tid" --arg status "$tstatus" '. + [{id:$id,status:$status}]' <<<"$TASKS_JSON")" || die_helper "could not record --task"
          ;;
      esac ;;
    *) die_usage "unknown argument: $1" ;;
  esac
done

[[ -n "$MODE" ]] || die_usage "no mode supplied"

# Text is never a command, whatever else was passed with it.
if [[ "$MODE" == "from-text" ]]; then
  exit 4
fi

STATE_DIR="${CLAUDE_PAUSE_ALL_DIR:-${HOME:-}/.claude/pause-all}"
[[ -n "$STATE_DIR" ]] || die_usage "HOME is unset and CLAUDE_PAUSE_ALL_DIR is unset"
REGISTRY_DIR="$STATE_DIR/registry"
ORDERS_DIR="$STATE_DIR/orders"
RECEIPTS_DIR="$STATE_DIR/receipts"
# One machine-wide order, and one order per repo beside it: a pause in one repo
# never supersedes another repo's. CURRENT names the order a call acts on.
MACHINE_CURRENT="$STATE_DIR/current.json"
CURRENT_DIR="$STATE_DIR/current.d"
RESUME_DIR="$STATE_DIR/resume.d"
CURRENT="$MACHINE_CURRENT"
TASK_REGISTRY_SH="$SCRIPT_DIR/background-task-registry.sh"

sha256_text() {
  local digest=""
  if command -v sha256sum >/dev/null 2>&1; then
    digest="$(printf '%s' "$1" | sha256sum | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    digest="$(printf '%s' "$1" | shasum -a 256 | awk '{print $1}')"
  fi
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s' "$digest"
}

rand_hex() {
  local n="$1" hex=""
  hex="$(od -An -N"$n" -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || return 1
  [[ "$hex" =~ ^[0-9a-f]+$ ]] || return 1
  printf '%s' "$hex"
}

valid_repo() {
  local repo="$1"
  [[ "$repo" =~ ^[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*$ ]]
}

valid_session() {
  local sid="$1"
  # Length checked apart from the pattern: macOS bash 3.2 regcomp caps a
  # bounded repeat at 255, so {1,256} never matches there.
  (( ${#sid} >= 1 && ${#sid} <= 256 )) && [[ "$sid" =~ ^[A-Za-z0-9_.:-]+$ ]]
}

sanitize() {
  local s="$1"
  printf '%s' "${s//[^[:alnum:]_.-]/_}"
}

# Length-prefixed, so a-b/c and a/b-c never share a file.
repo_safe() {
  local owner="${1%%/*}" name="${1#*/}"
  printf '%s-%s-%s-%s' "${#owner}" "$owner" "${#name}" "$name"
}

# Live tasks the background-task registry records for one session, as
# [{id,type,name,status}]. Prints null when the inventory cannot be read:
# unknown is never empty.
live_inventory() {
  local repo="$1" sid="$2" out
  if [[ -x "$TASK_REGISTRY_SH" ]] && valid_repo "$repo" &&
    out="$("$TASK_REGISTRY_SH" --repo "$repo" --list --session "$sid" --live 2>/dev/null)" &&
    out="$(jq -c 'if type == "array" then map({id:(.task_id // "" | tostring), type:(.type // "task" | tostring), name:(.name // "" | tostring), status:(.status // "running" | tostring)}) else error("not a list") end' <<<"$out" 2>/dev/null)"; then
    printf '%s' "$out"
  else
    printf 'null'
  fi
}

# Every order file on disk: the machine-wide one, then one per repo.
order_files() {
  local f
  [[ -f "$MACHINE_CURRENT" ]] && printf '%s\n' "$MACHINE_CURRENT"
  for f in "$CURRENT_DIR"/*.json; do
    [[ -e "$f" ]] && printf '%s\n' "$f"
  done
  return 0
}

# Point CURRENT at the order a call is about. --generation names it outright.
# Otherwise: an open order where this session is still unconfirmed, then any
# open order naming it, then any order naming it; the newest of each. With no
# session, the newest order. When nothing matches, CURRENT is left alone and
# the caller's own checks refuse.
select_order() {
  local sid="$1" f fields gen at status target rank best="" best_rank=9 best_at="" receipt
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    fields="$(jq -r --arg s "$sid" '[(.generation // "-"), (.created_at // "-"), (.status // "open"),
      (if any(.targets[]?; .session_id == $s) then "yes" else "no" end)] | @tsv' "$f" 2>/dev/null)" || continue
    IFS=$'\t' read -r gen at status target <<<"$fields"
    if [[ -n "$GENERATION_OPT" ]]; then
      [[ "$gen" == "$GENERATION_OPT" ]] || continue
      CURRENT="$f"
      return 0
    fi
    if [[ -n "$sid" ]]; then
      [[ "$target" == yes ]] || continue
      rank=2
      if [[ "$status" == open ]]; then
        rank=1
        receipt="$(read_receipt "$gen" "$sid" 2>/dev/null || true)"
        if [[ -z "$receipt" ]] || ! jq -e '.confirmed == true or .resumed == true' <<<"$receipt" >/dev/null 2>&1; then
          rank=0
        fi
      fi
    else
      rank=0
    fi
    if (( rank < best_rank )) || { (( rank == best_rank )) && [[ "$at" > "$best_at" ]]; }; then
      best="$f"; best_rank="$rank"; best_at="$at"
    fi
  done < <(order_files)
  [[ -n "$best" ]] && CURRENT="$best"
  return 0
}

normalize_window() {
  local raw="$1" trimmed
  [[ "$raw" =~ ^[0-9]+$ ]] || die_usage "--window-minutes requires a non-negative integer"
  trimmed="${raw#"${raw%%[!0]*}"}"
  trimmed="${trimmed:-0}"
  (( ${#trimmed} < 4 )) || { (( ${#trimmed} == 4 )) && [[ "$trimmed" < 1441 ]]; } ||
    die_usage "--window-minutes must not exceed 1440"
  WINDOW=$((10#$trimmed))
}

require_live() {
  [[ "$LIVE_FLAG" == 1 && "${PAUSE_ALL_LIVE:-}" == 1 ]] || exit 4
}

ss() { "$SESSION_STATE_SH" --raw-path "$@"; }

atomic_write() {
  local dest="$1" body="$2" tmp
  mkdir -p "$(dirname "$dest")" || return 1
  tmp="$(mktemp "$(dirname "$dest")/.tmp.XXXXXX")" || return 1
  printf '%s\n' "$body" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$dest"
}

normalize_listing() {
  jq -c '
    def entries:
      if type == "array" then .
      elif type == "object" and ((.sessions // .data // .results) | type) == "array" then (.sessions // .data // .results)
      elif type == "object" and ((.session_id // .id // .sessionId // .uuid) != null) then [.]
      else [] end;
    def sid:
      (.id // .session_id // .sessionId // .uuid // "") | tostring
      | sub("^(local_|remote_|cloud_|session_)"; "");
    def repo:
      (.repo // .repository // .repo_key // "") | tostring | ascii_downcase;
    def thread:
      (.thread // .title // .name // .summary // "") | tostring;
    def cwd:
      (.cwd // .workingDirectory // .working_directory // .worktree_path // .project_path // "") | tostring;
    def archived:
      (.isArchived == true)
      or ((.status // .state // "") | ascii_downcase == "archived")
      or ((.status // .state // "") | ascii_downcase == "ended")
      or ((.status // .state // "") | ascii_downcase == "closed");
    def reachable:
      if .reachable == false then false
      elif ((.status // .state // "") | ascii_downcase) == "unreachable" then false
      elif ((.status // .state // "") | ascii_downcase) == "offline" then false
      else true end;
    def idle:
      if .idle == true then true
      elif ((.status // .state // "") | ascii_downcase) == "idle" then true
      elif (.tasks | type) == "array" and (.tasks | length) == 0 then true
      else false end;
    def tasks:
      if (.tasks | type) == "array" then
        [.tasks[]? | select(type == "object") |
          {id: (.id // .task_id // "" | tostring),
           status: (.status // "live" | tostring | ascii_downcase)}]
      else null end;
    [ entries[]
      | select(type == "object")
      | select(archived | not)
      | . as $row
      | ($row | sid) as $sid
      | select($sid | test("^[A-Za-z0-9_.:-]{1,256}$"))
      | {
          session_id: $sid,
          repo: ($row | repo),
          cwd: ($row | cwd),
          thread: (if ($row | thread) == "" then $sid else ($row | thread) end),
          reachable: ($row | reachable),
          idle: ($row | idle),
          tasks: ($row | tasks),
          host_session_id: (($row.host_session_id // $row.hostSessionId // "") | tostring)
        }
    ]
  ' "$1"
}

collect_targets() {
  local combined='[]' file
  if [[ -n "$SESSIONS_PATH" ]]; then
    [[ -r "$SESSIONS_PATH" ]] || die_usage "--sessions file is not readable"
    combined="$(normalize_listing "$SESSIONS_PATH")" || die_helper "could not read --sessions"
  else
    mkdir -p "$REGISTRY_DIR"
    local stale_h prune_h stale_files
    stale_h="$(hours_or "${PAUSE_ALL_STALE_HOURS:-}" 12)"
    prune_h="$(hours_or "${PAUSE_ALL_PRUNE_HOURS:-}" 168)"
    # SessionEnd does not run on a crash or kill: prune what is far too old,
    # then mark what has not been seen lately as stale.
    find "$REGISTRY_DIR" -maxdepth 1 -type f -name '*.json' -mmin "+$((prune_h * 60))" \
      -exec rm -f {} + 2>/dev/null || true
    stale_files="$(find "$REGISTRY_DIR" -maxdepth 1 -type f -name '*.json' -mmin "+$((stale_h * 60))" -print 2>/dev/null || true)"
    for file in "$REGISTRY_DIR"/*.json; do
      [[ -e "$file" ]] || continue
      local one
      one="$(normalize_listing "$file")" || continue
      if [[ -n "$stale_files" ]] && grep -Fxq -- "$file" <<<"$stale_files"; then
        one="$(jq -c 'map(.reachable = false | .reason = "stale")' <<<"$one")" || continue
      fi
      combined="$(jq -c -s '.[0] + .[1]' <(printf '%s' "$combined") <(printf '%s' "$one"))" || die_helper "could not merge the registry"
    done
  fi
  combined="$(map_cwd_repos "$combined")" || die_helper "could not map working directories to repos"
  combined="$(hosts_from_lineage "$combined")" || die_helper "could not read --lineage"
  jq -c 'unique_by(.session_id) | map(del(.cwd)) | sort_by(.repo, .thread, .session_id)' <<<"$combined"
}

# The app's linked-session listing, as [{host, parent, cwd, title, live}].
lineage_rows() {
  if [[ -z "$LINEAGE_PATH" ]]; then
    printf '[]'
    return 0
  fi
  [[ -r "$LINEAGE_PATH" ]] || die_usage "--lineage file is not readable"
  jq -c '
    (if type == "array" then .
     elif type == "object" and ((.sessions // .data // .results) | type) == "array" then (.sessions // .data // .results)
     else [] end)
    | map(select(type == "object")
        | {host: ((.sessionId // .session_id // .id // "") | tostring),
           parent: ((.startedBy // .parentSessionId // .started_by // "") | tostring),
           cwd: ((.cwd // .worktreePath // "") | tostring),
           title: ((.title // .name // "") | tostring),
           live: ((.isArchived != true) and (.live != false))})
    | map(select(.host | test("^[A-Za-z0-9_.:-]{1,256}$")))
  ' "$LINEAGE_PATH"
}

# A registry row with no recorded host id takes the listing's, but only when
# exactly one listed session and exactly one registry row share that working
# directory. Anything less exact stays unknown.
hosts_from_lineage() {
  local rows="$1" lineage
  lineage="$(lineage_rows)" || return 1
  jq -c --argjson lineage "$lineage" '
    . as $rows
    | map(. as $r
        | if ($r.host_session_id // "") != "" or ($r.cwd // "") == "" then $r
          else ([$lineage[] | select(.cwd == $r.cwd)]) as $m
            | if ($m | length) == 1 and ([$rows[] | select((.cwd // "") == $r.cwd)] | length) == 1
              then $r + {host_session_id: $m[0].host}
              else $r end
          end)
  ' <<<"$rows"
}

# Narrow the targets to the order's scope and mark each one's place in the
# invoking session's recorded lineage. Sets SCOPE_REPO, SKIPPED_JSON and
# LINEAGE_STATE; prints the targets, sub-threads deepest first, then the rest
# of the scope, then the invoking session.
scope_targets() {
  local targets="$1" lineage inv_host
  lineage="$(lineage_rows)" || return 1
  SCOPE_REPO=""
  if [[ "$SCOPE" == repo ]]; then
    # The caller's own --repo names its repo; the registry is the fallback.
    SCOPE_REPO="$(printf '%s' "$REPO_OPT" | tr '[:upper:]' '[:lower:]')"
    valid_repo "$SCOPE_REPO" ||
      SCOPE_REPO="$(jq -r --arg s "$SESSION_ID" '[.[] | select(.session_id == $s) | .repo][0] // ""' <<<"$targets")"
    valid_repo "$SCOPE_REPO" || return 3
  fi
  inv_host="$HOST_SESSION"
  [[ -n "$inv_host" ]] ||
    inv_host="$(jq -r --arg s "$SESSION_ID" '[.[] | select(.session_id == $s) | .host_session_id // ""][0] // ""' <<<"$targets")"
  LINEAGE_STATE="unavailable"
  [[ -n "$inv_host" && -n "$LINEAGE_PATH" ]] && LINEAGE_STATE="recorded"
  local annotated
  annotated="$(jq -c --arg self "$SESSION_ID" --arg inv "$inv_host" --argjson lineage "$lineage" '
    ($lineage | map({key:.host, value:.parent}) | from_entries) as $pm
    | map(if .session_id == $self and $inv != "" then .host_session_id = $inv else . end)
    | (map(select((.host_session_id // "") != "") | {key:.host_session_id, value:.}) | from_entries) as $byhost
    | def depth($h):
        {h:$h, d:0}
        | until(.h == $inv or .h == "" or .d > 32; {h: ($pm[.h] // ""), d: (.d + 1)})
        | if $inv != "" and .h == $inv and .d > 0 then .d else 0 end;
      {
        targets: map(. as $t | ($t.host_session_id // "") as $h
          | if $t.session_id == $self or ($inv != "" and $h == $inv) then $t + {relation:"self", depth:0}
            elif $h != "" and depth($h) > 0 then
              $t + {relation:"child", depth: depth($h),
                    parent: ($byhost[$pm[$h]].session_id // $pm[$h]),
                    parent_thread: ($byhost[$pm[$h]].thread // "")}
            else $t + {relation:"repo", depth:0} end),
        listed: [$lineage[] | select(.live and depth(.host) > 0)
                 | {host, title, depth: depth(.host), known: ($byhost[.host] != null),
                    repo: ($byhost[.host].repo // ""), session_id: ($byhost[.host].session_id // "")}]
      }' <<<"$targets")" || return 1
  local scoped
  scoped="$(jq -c --arg repo "$SCOPE_REPO" '
    .targets | (if $repo == "" then . else map(select(.repo == $repo)) end)
    | sort_by((if .relation == "child" then 0 elif .relation == "repo" then 1 else 2 end),
              (0 - .depth), .repo, .thread, .session_id)' <<<"$annotated")" || return 1
  # A recorded sub-thread this order does not reach is named, never dropped.
  SKIPPED_JSON="$(jq -c --argjson scoped "$scoped" '
    ($scoped | map(.session_id)) as $in
    | [.listed[] | .session_id as $sid | select($sid == "" or (($in | index($sid)) == null))
       | {host_session_id: .host, thread: .title, depth, repo,
          reason: (if .known then "other_repo" else "not_registered" end)}]' <<<"$annotated")" || return 1
  printf '%s' "$scoped"
}

# What each target owned when the order was written: the report names the
# owner of every watcher from this, and from the registry again at report time.
snapshot_owned() {
  local targets="$1" i n sid repo inv
  n="$(jq -r 'length' <<<"$targets")" || return 1
  for ((i = 0; i < n; i++)); do
    sid="$(jq -r --argjson i "$i" '.[$i].session_id' <<<"$targets")"
    repo="$(jq -r --argjson i "$i" '.[$i].repo // ""' <<<"$targets")"
    inv="$(live_inventory "$repo" "$sid")"
    targets="$(jq -c --argjson i "$i" --argjson inv "$inv" '.[$i].owned = $inv' <<<"$targets")" || return 1
  done
  printf '%s' "$targets"
}

# A whole number of hours from the environment, or the default.
hours_or() {
  local raw="$1" def="$2"
  if [[ "$raw" =~ ^[0-9]{1,5}$ ]] && (( 10#$raw > 0 )); then
    printf '%s' "$((10#$raw))"
  else
    printf '%s' "$def"
  fi
}

# The origin repo key of a working directory, lowercase, or nothing.
repo_for_cwd() {
  local dir="$1" key=""
  [[ -n "$dir" && -d "$dir" ]] || return 1
  key="$(cd "$dir" 2>/dev/null && unset CLAUDE_SESSION_REPO && "$SESSION_STATE_SH" --repo-key 2>/dev/null)" || return 1
  key="$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')"
  valid_repo "$key" || return 1
  printf '%s' "$key"
}

# A row with no repo but a working directory gets that directory's repo.
map_cwd_repos() {
  local rows="$1" i n dir key
  n="$(jq -r 'length' <<<"$rows")" || return 1
  for ((i = 0; i < n; i++)); do
    jq -e --argjson i "$i" '.[$i].repo == "" and (.[$i].cwd // "") != ""' <<<"$rows" >/dev/null || continue
    dir="$(jq -r --argjson i "$i" '.[$i].cwd' <<<"$rows")"
    key="$(repo_for_cwd "$dir")" || continue
    rows="$(jq -c --argjson i "$i" --arg r "$key" '.[$i].repo = $r' <<<"$rows")" || return 1
  done
  printf '%s' "$rows"
}

# Issue #2857: a desktop shell has no CLAUDE_SESSION_ID, so the skill may pass
# "default" (or any id the registry does not hold). When --host-session names
# exactly one registered session, that row is this thread: use its id, so the
# thread is one target, not two, and its sub-threads name it as their parent.
adopt_registered_self() {
  local targets="$1" match
  [[ -n "$HOST_SESSION" ]] || return 0
  jq -e --arg s "$SESSION_ID" 'any(.[]; .session_id == $s)' <<<"$targets" >/dev/null 2>&1 && return 0
  match="$(jq -r --arg h "$HOST_SESSION" \
    '[.[] | select((.host_session_id // "") == $h) | .session_id] | if length == 1 then .[0] else "" end' \
    <<<"$targets" 2>/dev/null)" || return 0
  valid_session "$match" || return 0
  printf 'pause-all.sh: invoking session is %s (registered for host %s; --session was %s)\n' \
    "$match" "$HOST_SESSION" "$SESSION_ID" >&2
  SESSION_ID="$match"
}

ensure_invoker() {
  local targets="$1" repo thread idle
  if jq -e --arg s "$SESSION_ID" 'any(.[]; .session_id == $s)' <<<"$targets" >/dev/null; then
    # The invoking session is running now, whatever its registry mtime says.
    jq -c --arg s "$SESSION_ID" \
      'map(if .session_id == $s and .reason == "stale" then (.reachable = true | del(.reason)) else . end)' \
      <<<"$targets"
    return 0
  fi
  repo="$REPO_OPT"
  if [[ -z "$repo" && -x "$SESSION_STATE_SH" ]]; then
    repo="$("$SESSION_STATE_SH" --repo-key 2>/dev/null || true)"
    [[ "$repo" == "_unknown" ]] && repo=""
  fi
  repo="$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')"
  thread="${THREAD_OPT:-$SESSION_ID}"
  idle=true
  if ! valid_repo "$repo"; then
    jq -c --arg s "$SESSION_ID" --arg thread "$thread" \
      '. + [{session_id:$s, repo:"", thread:$thread, reachable:false, idle:true, tasks:[], reason:"repo_unknown"}]' \
      <<<"$targets"
    return 0
  fi
  jq -c --arg s "$SESSION_ID" --arg repo "$repo" --arg thread "$thread" --argjson idle "$idle" \
    '. + [{session_id:$s, repo:$repo, thread:$thread, reachable:true, idle:$idle, tasks:[]}]' \
    <<<"$targets"
}

proof_canonical() {
  jq -c -S -n \
    --arg generation "$1" \
    --arg nonce "$2" \
    --argjson window "$3" \
    --argjson targets "$4" \
    '{generation:$generation, nonce:$nonce, window_minutes:$window,
      targets: ($targets | sort_by(.session_id, .repo) | map({session_id, repo, thread}))}'
}

write_order() {
  local targets="$1" generation nonce created canonical proof body old_gen
  generation="pause-all-$(date -u +%Y%m%dT%H%M%SZ)-$(rand_hex 4)" || die_helper "could not mint a generation"
  nonce="$(rand_hex 32)" || die_helper "could not mint a nonce"
  created="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  canonical="$(proof_canonical "$generation" "$nonce" "$WINDOW" "$targets")" || die_helper "could not canonicalize the order"
  proof="$(sha256_text "$canonical")" || die_helper "could not hash the order"
  body="$(jq -c -n \
    --arg generation "$generation" \
    --arg created "$created" \
    --arg invoker "$SESSION_ID" \
    --arg nonce "$nonce" \
    --arg proof "$proof" \
    --argjson window "$WINDOW" \
    --argjson targets "$targets" \
    --arg scope "$SCOPE" --arg repo "${SCOPE_REPO:-}" --arg lineage "${LINEAGE_STATE:-unavailable}" \
    --argjson skipped "${SKIPPED_JSON:-[]}" \
    '{generation:$generation, created_at:$created, status:"open",
      window_minutes:$window, invoker_session:$invoker, nonce:$nonce,
      proof:$proof, scope:$scope, repo:$repo, lineage:$lineage,
      skipped:$skipped, targets:$targets}')" || die_helper "could not build the order"
  mkdir -p "$ORDERS_DIR" "$RECEIPTS_DIR" "$(dirname "$CURRENT")"
  chmod 700 "$STATE_DIR" 2>/dev/null || true
  # Two dispatches must not interleave the supersede and the publish below.
  state_lock_acquire "$CURRENT" || die_helper "could not lock the current order"
  if [[ -f "$CURRENT" ]]; then
    old_gen="$(jq -r '.generation // empty' "$CURRENT" 2>/dev/null || true)"
    if [[ -n "$old_gen" && -f "$ORDERS_DIR/$old_gen.json" ]]; then
      local superseded
      superseded="$(jq -c '.status = "superseded"' "$ORDERS_DIR/$old_gen.json")" || die_helper "could not supersede the previous order"
      atomic_write "$ORDERS_DIR/$old_gen.json" "$superseded" || die_helper "could not store the superseded order"
    fi
  fi
  atomic_write "$ORDERS_DIR/$generation.json" "$body" || die_helper "could not store the order"
  atomic_write "$CURRENT" "$body" || die_helper "could not publish the current order"
  state_lock_release
}

load_current() {
  [[ -f "$CURRENT" ]] || return 4
  jq -e 'type == "object" and (.generation | type == "string") and (.nonce | type == "string") and (.proof | type == "string") and (.targets | type == "array") and (.window_minutes | type == "number")' \
    "$CURRENT" >/dev/null 2>&1 || return 4
}

# verify_current [allow-closed]: the current order is intact (and open, unless
# allow-closed is passed, which a replay check needs).
verify_current() {
  local allow_closed="${1:-}" generation nonce window targets canonical proof status
  load_current || return 4
  generation="$(jq -r '.generation' "$CURRENT")"
  nonce="$(jq -r '.nonce' "$CURRENT")"
  window="$(jq -r '.window_minutes' "$CURRENT")"
  targets="$(jq -c '.targets' "$CURRENT")"
  status="$(jq -r '.status // "open"' "$CURRENT")"
  [[ "$status" == "open" || ( "$allow_closed" == allow-closed && "$status" == "closed" ) ]] || return 4
  canonical="$(proof_canonical "$generation" "$nonce" "$window" "$targets")" || return 4
  proof="$(sha256_text "$canonical")" || return 4
  [[ "$proof" == "$(jq -r '.proof' "$CURRENT")" ]] || return 4
  if [[ -n "$GENERATION_OPT" && "$GENERATION_OPT" != "$generation" ]]; then
    return 4
  fi
  return 0
}

receipt_path() {
  local generation="$1" sid="$2"
  printf '%s/%s/%s.json' "$RECEIPTS_DIR" "$generation" "$(sanitize "$sid")"
}

read_receipt() {
  local path
  path="$(receipt_path "$1" "$2")"
  [[ -f "$path" ]] || return 1
  cat "$path"
}

write_receipt() {
  local generation="$1" sid="$2" body="$3" path
  path="$(receipt_path "$generation" "$sid")"
  atomic_write "$path" "$body"
}

live_task_count() {
  jq -r '[.[]? | select((.status // "live") == "live" or .status == "running" or .status == "stopping")] | length' <<<"$1"
}

write_pause_record() {
  local repo="$1" sid="$2" window="$3" generation="$4" tasks_json="$5" now key marker body
  key="$(sanitize "$sid")"
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  marker="$(publish_marker "$repo" "$key" "$now" "$generation")" || return 1
  body="$(jq -c -n \
    --arg sid "$sid" \
    --arg now "$now" \
    --arg marker "$marker" \
    --arg generation "$generation" \
    --argjson window "$window" \
    --argjson tasks "$tasks_json" \
    '{active:true, session_id:$sid, paused_at:$now, window_minutes:$window,
      window_expired:false, landed:[], parked:[], monitors_stopped:[],
      background_tasks_stopped: ($tasks | map({task_id:.id, type:"task",
        status:(if .status == "stopped" then "stopped" else "stop_unconfirmed" end)})),
      refill_paused:true, marker_path:$marker, resumed_at:null,
      pause_all_generation:$generation}')" || return 1
  ss --set ".repos[\"$repo\"].pauses[\"$key\"]=$body" >/dev/null || return 1
}

publish_marker() {
  local repo="$1" key="$2" now="$3" generation="$4" dir tmp owner name safe tag path
  dir="${HOME:-}/.claude/handoffs"
  [[ -n "${HOME:-}" ]] || return 1
  mkdir -p "$dir" || return 1
  owner="${repo%%/*}"
  name="${repo#*/}"
  safe="${#owner}-${owner}-${#name}-${name}"
  tmp="$(mktemp "$dir/.pause-marker.XXXXXX")" || return 1
  tag="${tmp##*.pause-marker.}"
  path="$dir/pause-$(date -u +%Y%m%dT%H%M%SZ)-${safe}-${key}-${tag}.md"
  cat > "$tmp" <<EOF
Repository: \`$repo\`
Session: $key
Paused at: $now
Window expired: false
Pause-all generation: $generation
Landed: none
Parked: none
Refill paused: true
EOF
  mv -f "$tmp" "$path" || { rm -f "$tmp"; return 1; }
  chmod 644 "$path" || true
  printf '%s' "$path"
}

pause_refill() {
  local repo="$1" now
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  ss --set ".repos[\"$repo\"].refill={\"paused\":true,\"reason\":\"full_stop\",\"scope\":null,\"at\":\"$now\"}" >/dev/null
}

activate_gate() {
  "$EXECUTION_PAUSE_SH" --repo "$1" --activate --session "$2" \
    --command pause --window-minutes "$3" >/dev/null
}

apply_one() {
  local sid="$1" generation window target repo thread idle tasks tasks_known reachable live confirmed reason body key
  verify_current allow-closed || return 4
  generation="$(jq -r '.generation' "$CURRENT")"
  window="$(jq -r '.window_minutes' "$CURRENT")"
  local prior="" self_apply=0
  if prior="$(read_receipt "$generation" "$sid" 2>/dev/null)"; then
    # Applied once already: a replay writes nothing.
    jq -e '.applied == true' <<<"$prior" >/dev/null 2>&1 && return 0
  fi
  # A closed order applies nothing new.
  [[ "$(jq -r '.status' "$CURRENT")" == "open" ]] || return 4
  if [[ -n "$prior" ]]; then
    # Never applied (unreachable, repo unknown, a failed write). Only the
    # session itself calls --apply a second time, so it is reachable now.
    self_apply=1
  fi
  target="$(jq -c --arg s "$sid" '.targets[] | select(.session_id == $s)' "$CURRENT")" || return 4
  [[ -n "$target" ]] || return 4
  repo="$(jq -r '.repo // ""' <<<"$target")"
  if [[ "$self_apply" == 1 ]]; then
    target="$(jq -c '.reachable = true' <<<"$target")" || return 5
    if ! valid_repo "$repo"; then
      repo="$(printf '%s' "$REPO_OPT" | tr '[:upper:]' '[:lower:]')"
      valid_repo "$repo" || repo="$(repo_for_cwd "$PWD" || true)"
    fi
  fi
  thread="$(jq -r '.thread // .session_id' <<<"$target")"
  idle="$(jq -r '.idle' <<<"$target")"
  reachable="$(jq -r '.reachable' <<<"$target")"
  tasks_known="$(jq -r 'if .tasks == null then "no" else "yes" end' <<<"$target")"
  tasks="$(jq -c '.tasks // []' <<<"$target")"
  if [[ "$reachable" != "true" ]] || ! valid_repo "$repo"; then
    reason="unreachable"
    valid_repo "$repo" || reason="repo_unknown"
    [[ "$reachable" == "true" ]] || reason="unreachable"
    # A registry entry not seen lately: likely a crashed session, not gated.
    [[ "$self_apply" == 0 && "$(jq -r '.reason // ""' <<<"$target")" == stale ]] && reason="stale"
    body="$(jq -c -n --arg sid "$sid" --arg repo "$repo" --arg thread "$thread" --arg reason "$reason" \
      '{session_id:$sid, repo:$repo, thread:$thread, confirmed:false, reason:$reason, applied:false}')" || return 5
    write_receipt "$generation" "$sid" "$body" || return 5
    return 0
  fi
  live="$(live_task_count "$tasks")"
  activate_gate "$repo" "$sid" "$window" || {
    body="$(jq -c -n --arg sid "$sid" --arg repo "$repo" --arg thread "$thread" \
      '{session_id:$sid, repo:$repo, thread:$thread, confirmed:false, reason:"apply_failed", applied:false}')"
    write_receipt "$generation" "$sid" "$body" || return 5
    return 0
  }
  pause_refill "$repo" || {
    body="$(jq -c -n --arg sid "$sid" --arg repo "$repo" --arg thread "$thread" \
      '{session_id:$sid, repo:$repo, thread:$thread, confirmed:false, reason:"refill_failed", applied:false}')"
    write_receipt "$generation" "$sid" "$body" || return 5
    return 0
  }
  write_pause_record "$repo" "$sid" "$window" "$generation" "$tasks" || {
    body="$(jq -c -n --arg sid "$sid" --arg repo "$repo" --arg thread "$thread" \
      '{session_id:$sid, repo:$repo, thread:$thread, confirmed:false, reason:"record_failed", applied:false}')"
    write_receipt "$generation" "$sid" "$body" || return 5
    return 0
  }
  if [[ "$tasks_known" != "yes" && "$idle" != "true" ]]; then
    confirmed=false
    reason="stops_unconfirmed"
  elif [[ "$live" != "0" ]]; then
    confirmed=false
    reason="stops_unconfirmed"
  else
    confirmed=true
    reason="paused"
    # The registry outranks the discovery snapshot: a task it still lists as
    # live means this session has stops to make before it counts as paused.
    local inv_now
    inv_now="$(live_inventory "$repo" "$sid")"
    if [[ "$inv_now" != null ]] && jq -e 'length > 0' <<<"$inv_now" >/dev/null 2>&1; then
      confirmed=false
      reason="stops_unconfirmed"
    fi
  fi
  body="$(jq -c -n \
    --arg sid "$sid" --arg repo "$repo" --arg thread "$thread" --arg reason "$reason" \
    --argjson confirmed "$confirmed" --argjson idle "$([[ "$idle" == "true" ]] && printf true || printf false)" \
    '{session_id:$sid, repo:$repo, thread:$thread, confirmed:$confirmed, reason:$reason,
      applied:true, idle:$idle}')" || return 5
  write_receipt "$generation" "$sid" "$body" || return 5
  if [[ "$idle" != "true" && "$confirmed" == "true" ]]; then
    printf 'paused %s %s %s\n' "$repo" "$thread" "$sid"
  fi
  return 0
}

report_json() {
  local generation="${1:-}"
  local empty='{"verdict":"incomplete","paused":[],"not_confirmed":[],"idle":[],"skipped":[]}'
  if [[ -z "$generation" ]]; then
    [[ -f "$CURRENT" ]] || { printf '%s\n' "$empty"; return 0; }
    generation="$(jq -r '.generation' "$CURRENT")"
  fi
  local order="$ORDERS_DIR/$generation.json"
  [[ -f "$order" ]] || order="$CURRENT"
  [[ -f "$order" ]] || { printf '%s\n' "$empty"; return 0; }
  local joined live='{}' sid repo inv
  joined="$(receipts_of "$generation")" || die_helper "could not read a receipt"
  # What a session that is not confirmed still has running, read now. A read
  # that fails is null: unknown, never empty.
  while IFS=$'\t' read -r sid repo; do
    [[ -n "$sid" ]] || continue
    inv="$(live_inventory "$repo" "$sid")"
    live="$(jq -c --arg s "$sid" --argjson inv "$inv" '.[$s] = $inv' <<<"$live")" || die_helper "could not read an inventory"
  done < <(jq -r --argjson receipts "$joined" '
    ($receipts | map({key:.session_id, value:.}) | from_entries) as $by
    | .targets[] | select(($by[.session_id].confirmed // false) != true)
    | select(($by[.session_id].reason // "") != "stale")
    | [.session_id, (.repo // "")] | @tsv' "$order")
  jq -c -n --slurpfile order "$order" --argjson receipts "$joined" --argjson live "$live" '
    $order[0] as $o
    | ($o.targets // []) as $targets
    | ($receipts | map({key:.session_id, value:.}) | from_entries) as $by
    | def place: {relation:(.relation // "repo"), depth:(.depth // 0)}
        + (if .parent then {parent, parent_thread:(.parent_thread // "")} else {} end);
      [ $targets[] | . as $t
        | ($by[$t.session_id] // {confirmed:false, reason:"not_confirmed"}) as $r
        | {session_id:$t.session_id, repo:$t.repo, thread:$t.thread,
           idle:($t.idle // false), confirmed:($r.confirmed // false),
           reason:(if $r.confirmed == true then "paused" else ($r.reason // "not_confirmed") end),
           owned:($t.owned // null),
           running:(if $live | has($t.session_id) then $live[$t.session_id] else ($t.owned // null) end)}
          + ($t | place)
      ] as $rows
    | {
        verdict: (if any($rows[]; .confirmed != true and .reason != "stale") then "incomplete" else "complete" end),
        generation: ($o.generation // ""),
        scope: ($o.scope // "machine"),
        repo: ($o.repo // ""),
        lineage: ($o.lineage // "unavailable"),
        paused: [$rows[] | select(.confirmed == true)
                 | {repo, thread, session_id, relation, depth, stopped:(.owned // [])}
                   + (if .parent then {parent, parent_thread} else {} end)]
                | sort_by((if .relation == "child" then 0 elif .relation == "self" then 1 else 2 end), .depth, .repo, .thread, .session_id),
        not_confirmed: [$rows[] | select(.confirmed != true)
                 | {repo, thread, session_id, reason, relation, depth, running}
                   + (if .parent then {parent, parent_thread} else {} end)]
                | sort_by((if .relation == "child" then 0 elif .relation == "self" then 1 else 2 end), .depth, .repo, .thread, .session_id),
        idle: [$rows[] | select(.idle == true and .confirmed == true) | .session_id] | sort,
        skipped: ($o.skipped // [])
      }
  '
}

receipts_of() {
  local receipt_dir="$RECEIPTS_DIR/$1" joined='[]' file
  if [[ -d "$receipt_dir" ]]; then
    for file in "$receipt_dir"/*.json; do
      [[ -e "$file" ]] || continue
      joined="$(jq -c -s '.[0] + [.[1]]' <(printf '%s' "$joined") "$file")" || return 1
    done
  fi
  printf '%s' "$joined"
}

# Close the current order once every target is confirmed, resumed, or stale,
# so the relay hook stops running --pending on every tool call.
maybe_close_order() {
  local generation="$1" receipts closed
  [[ -n "$generation" && -f "$CURRENT" ]] || return 0
  [[ "$(jq -r '.generation // ""' "$CURRENT" 2>/dev/null)" == "$generation" ]] || return 0
  receipts="$(receipts_of "$generation")" || return 0
  jq -e --argjson receipts "$receipts" '
    ($receipts | map({key:.session_id, value:.}) | from_entries) as $by
    | .status == "open"
      and all(.targets[]; ($by[.session_id] // {}) as $r
        | $r.confirmed == true or $r.resumed == true or $r.reason == "stale")
  ' "$CURRENT" >/dev/null 2>&1 || return 0
  state_lock_acquire "$CURRENT" || return 0
  if [[ "$(jq -r '.generation // ""' "$CURRENT" 2>/dev/null)" == "$generation" ]] &&
    closed="$(jq -c --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '.status = "closed" | .closed_at = $now' "$CURRENT")"; then
    atomic_write "$ORDERS_DIR/$generation.json" "$closed" || true
    atomic_write "$CURRENT" "$closed" || true
  fi
  state_lock_release
}

print_report() {
  local body generation
  generation="$GENERATION_OPT"
  [[ -n "$generation" ]] || generation="$(jq -r '.generation // empty' "$CURRENT" 2>/dev/null || true)"
  body="$(report_json "$generation")" || die_helper "could not build the report"
  if [[ "$JSON" == 1 ]]; then
    printf '%s\n' "$body"
    return 0
  fi
  printf 'verdict: %s\n' "$(jq -r '.verdict' <<<"$body")"
  jq -r 'if .generation != "" then "order: \(.generation)" else empty end' <<<"$body"
  jq -r 'if .scope == "repo" then "scope: every thread in \(.repo)" else empty end' <<<"$body"
  jq -r 'if .scope == "repo" and .lineage != "recorded" then "sub-threads: lineage not recorded, so none is marked" else empty end' <<<"$body"
  # A row is: repo, thread, session[, reason][, whose sub-thread it is], then
  # one indented line per watcher or task that session owns.
  local rowfmt='
    def kin: if .relation == "child" then "  sub-thread of \(if (.parent_thread // "") != "" then .parent_thread else (.parent // "this thread") end) (depth \(.depth))"
             elif .relation == "self" then "  this thread" else "" end;
    def task: "\(.type) \(if .name != "" then "\"" + .name + "\" " else "" end)(\(.id))";'
  printf 'paused:\n'
  jq -r "$rowfmt"'
    .paused[] | "  \(.repo)  \(.thread)  \(.session_id)\(kin)",
      (.stopped[]? | "      stopped: \(task)")' <<<"$body"
  printf 'not confirmed:\n'
  jq -r "$rowfmt"'
    .not_confirmed[] | "  \(.repo)  \(.thread)  \(.session_id)  \(.reason)\(kin)",
      (if .running == null then
         (if .reason == "stale" or .reason == "unreachable" or .reason == "repo_unknown" then empty
          else "      still running: unknown (this session\u0027s task list could not be read)" end)
       else (.running[] | "      still running: \(task)") end)' <<<"$body"
  if jq -e '(.skipped | length) > 0' <<<"$body" >/dev/null; then
    printf 'not paused:\n'
    jq -r '.skipped[] | "  \(if .repo != "" then .repo else "-" end)  \(.thread)  \(.host_session_id)  \(if .reason == "other_repo" then "sub-thread in another repo" else "sub-thread with no registry entry" end) (depth \(.depth))"' <<<"$body"
  fi
}

do_register() {
  valid_session "$SESSION_ID" || die_usage "--session is required"
  local repo
  repo="$(printf '%s' "$REPO_OPT" | tr '[:upper:]' '[:lower:]')"
  if [[ -z "$repo" && -n "$CWD_OPT" ]]; then
    # A directory with no origin repo still registers: the session is named
    # in the report as repo_unknown instead of disappearing.
    repo="$(repo_for_cwd "$CWD_OPT" || true)"
  else
    valid_repo "$repo" || die_usage "--register requires --repo owner/name or --cwd DIR"
  fi
  local thread="${THREAD_OPT:-}"
  if [[ -z "$thread" && -n "$CWD_OPT" ]]; then
    thread="$(basename "$CWD_OPT")"
  fi
  thread="${thread:-$SESSION_ID}"
  local reachable=true idle=false tasks="$TASKS_JSON"
  [[ "$UNREACHABLE_FLAG" == 1 ]] && reachable=false
  [[ "$IDLE_FLAG" == 1 ]] && idle=true
  if [[ "$TASKS_UNKNOWN" == 1 ]]; then
    # The hook cannot see a session's tasks: its stops stay unconfirmed until
    # that session confirms them itself.
    tasks=null
    idle=false
  elif [[ "$idle" == false ]]; then
    local n
    n="$(jq -r 'length' <<<"$TASKS_JSON")"
    [[ "$n" == 0 ]] && idle=true
  fi
  local body
  body="$(jq -c -n \
    --arg sid "$SESSION_ID" --arg repo "$repo" --arg thread "$thread" --arg cwd "$CWD_OPT" \
    --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg host "$HOST_SESSION" \
    --argjson reachable "$reachable" --argjson idle "$idle" --argjson tasks "$tasks" \
    '{session_id:$sid, repo:$repo, thread:$thread, reachable:$reachable, idle:$idle, tasks:$tasks, active:true, registered_at:$now}
     + (if $cwd == "" then {} else {cwd:$cwd} end)
     + (if $host == "" then {} else {host_session_id:$host} end)')" || die_helper "could not build the registry entry"
  mkdir -p "$REGISTRY_DIR"
  atomic_write "$REGISTRY_DIR/$(sanitize "$SESSION_ID").json" "$body" || die_helper "could not write the registry"
}

do_unregister() {
  valid_session "$SESSION_ID" || die_usage "--session is required"
  rm -f "$REGISTRY_DIR/$(sanitize "$SESSION_ID").json"
}

do_stage() {
  require_live
  valid_session "$SESSION_ID" || die_usage "--session is required"
  normalize_window "$WINDOW"
  local targets scoped rc
  targets="$(collect_targets)"
  adopt_registered_self "$targets"
  targets="$(ensure_invoker "$targets")" || die_helper "could not add the invoking session"
  SCOPE_REPO="" SKIPPED_JSON='[]' LINEAGE_STATE="unavailable"
  local scope_out
  scope_out="$(mktemp)" || die_helper "could not stage the scope"
  # Not a command substitution: scope_targets sets SCOPE_REPO, SKIPPED_JSON and
  # LINEAGE_STATE for write_order.
  scope_targets "$targets" > "$scope_out"; rc=$?
  scoped="$(cat "$scope_out")"; rm -f "$scope_out"
  if [[ "$rc" == 3 ]]; then
    # The invoking session's repo is unknown: a repo-wide order has no repo.
    printf 'pause-all.sh: the invoking session has no known repo; no repo-wide order was written\n' >&2
    exit 3
  fi
  [[ "$rc" == 0 && -n "$scoped" ]] || die_helper "could not scope the targets"
  scoped="$(snapshot_owned "$scoped")" || die_helper "could not read the task inventory"
  if [[ "$SCOPE" == repo ]]; then
    CURRENT="$CURRENT_DIR/$(repo_safe "$SCOPE_REPO").json"
  else
    CURRENT="$MACHINE_CURRENT"
  fi
  write_order "$scoped"
}

do_dispatch() {
  do_stage
  local sid
  while IFS= read -r sid; do
    [[ -n "$sid" ]] || continue
    apply_one "$sid" >/dev/null || return $?
  done < <(jq -r '.targets[].session_id' "$CURRENT")
  maybe_close_order "$(jq -r '.generation' "$CURRENT")"
  print_report
}

# Confirm one order (CURRENT). 0 confirmed or already confirmed, 4 not
# confirmable, 6 the registry still lists a live task for this session.
confirm_one() {
  verify_current allow-closed || return 4
  local generation receipt repo key inv
  generation="$(jq -r '.generation' "$CURRENT")"
  receipt="$(read_receipt "$generation" "$SESSION_ID")" || return 4
  if jq -e '.confirmed == true' <<<"$receipt" >/dev/null; then
    return 0
  fi
  # A session that already resumed has nothing left to confirm.
  jq -e '.resumed == true' <<<"$receipt" >/dev/null && return 4
  [[ "$(jq -r '.status' "$CURRENT")" == "open" ]] || return 4
  jq -e '.applied == true and .reason == "stops_unconfirmed"' <<<"$receipt" >/dev/null || return 4
  repo="$(jq -r '.repo' <<<"$receipt")"
  # The session's own word is not enough while the registry still names a
  # live task of its: both have to agree before it is reported as paused.
  inv="$(live_inventory "$repo" "$SESSION_ID")"
  if [[ "$inv" == null && -x "$TASK_REGISTRY_SH" ]] && valid_repo "$repo"; then
    # The registry is installed and did not answer: unknown is not empty.
    printf 'pause-all.sh: not confirmed; the task registry could not be read for %s. Try again.\n' "$SESSION_ID" >&2
    return 6
  fi
  if [[ "$inv" != null ]] && jq -e 'length > 0' <<<"$inv" >/dev/null; then
    printf 'pause-all.sh: not confirmed; the task registry still lists these as live for %s:\n' "$SESSION_ID" >&2
    jq -r '.[] | "  \(.type) \(.name) (\(.id)) \(.status)"' <<<"$inv" >&2
    return 6
  fi
  local updated current
  updated="$(jq -c '.confirmed = true | .reason = "paused"' <<<"$receipt")" || return 5
  write_receipt "$generation" "$SESSION_ID" "$updated" || return 5
  key="$(sanitize "$SESSION_ID")"
  current="$(ss --get-json ".repos[\"$repo\"].pauses[\"$key\"].background_tasks_stopped" 2>/dev/null || printf '[]')"
  updated="$(jq -c 'if type == "array" then map(.status = "stopped") else [] end' <<<"$current" 2>/dev/null || printf '[]')"
  ss --set ".repos[\"$repo\"].pauses[\"$key\"].background_tasks_stopped=$updated" >/dev/null || true
  maybe_close_order "$generation"
  return 0
}

do_confirm() {
  valid_session "$SESSION_ID" || die_usage "--session is required"
  [[ -n "$HOST_SESSION" && -z "$SESSIONS_PATH" ]] && adopt_registered_self "$(collect_targets)"
  local rc
  if [[ -n "$GENERATION_OPT" ]]; then
    select_order "$SESSION_ID"
    confirm_one; rc=$?
    [[ "$rc" == 0 ]] || exit "$rc"
    return 0
  fi
  # One confirmation covers every open order that names this session: a
  # repo-wide and a machine-wide pause can both be waiting on the same stops.
  local f any=0 worst=4
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    jq -e --arg s "$SESSION_ID" 'any(.targets[]?; .session_id == $s)' "$f" >/dev/null 2>&1 || continue
    CURRENT="$f"
    confirm_one; rc=$?
    case "$rc" in
      0) any=1 ;;
      6) exit 6 ;;
      5) worst=5 ;;
    esac
  done < <(order_files)
  [[ "$worst" != 5 ]] || exit 5
  [[ "$any" == 1 ]] || exit "$worst"
}

do_pending() {
  valid_session "$SESSION_ID" || die_usage "--session is required"
  select_order "$SESSION_ID"
  verify_current || return 0
  local generation
  generation="$(jq -r '.generation' "$CURRENT")"
  jq -e --arg s "$SESSION_ID" 'any(.targets[]; .session_id == $s)' "$CURRENT" >/dev/null || return 0
  local receipt="" repo key record
  if receipt="$(read_receipt "$generation" "$SESSION_ID" 2>/dev/null)"; then
    jq -e '.confirmed == true or .resumed == true' <<<"$receipt" >/dev/null && return 0
    # /go-on and /pause-resume close the .pauses record and never touch this
    # receipt. A record of this order already closed means the thread resumed:
    # never tell it to pause again.
    repo="$(jq -r '.repo // ""' <<<"$receipt")"
    if jq -e '.applied == true' <<<"$receipt" >/dev/null && valid_repo "$repo"; then
      key="$(sanitize "$SESSION_ID")"
      record="$(ss --get-json ".repos[\"$repo\"].pauses[\"$key\"]" 2>/dev/null || printf 'null')"
      if jq -e --arg g "$generation" 'type == "object" and .active == false and .pause_all_generation == $g' \
        <<<"$record" >/dev/null 2>&1; then
        mark_resumed "$generation" "$SESSION_ID" "$receipt" "$(jq -r '.resumed_at // ""' <<<"$record")"
        maybe_close_order "$generation"
        return 0
      fi
    fi
  fi
  # A resume order still in force for this session outranks the pause: both
  # the hook and a wake message read this, so neither tells it to pause.
  [[ -z "$(GENERATION_OPT="" do_resume_pending)" ]] || return 0
  printf '%s\n' "$generation"
}

mark_resumed() {
  local generation="$1" sid="$2" receipt="$3" at="${4:-}"
  [[ -n "$at" ]] || at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  jq -e '.resumed == true' <<<"$receipt" >/dev/null 2>&1 && return 0
  write_receipt "$generation" "$sid" "$(jq -c --arg now "$at" '.resumed = true | .resumed_at = $now' <<<"$receipt")"
}

do_list() {
  local rows='[]' order_file generation receipt_file receipt repo key active row
  mkdir -p "$ORDERS_DIR" "$RECEIPTS_DIR"
  for order_file in "$ORDERS_DIR"/*.json; do
    [[ -e "$order_file" ]] || continue
    generation="$(jq -r '.generation // empty' "$order_file")"
    [[ -n "$generation" && -d "$RECEIPTS_DIR/$generation" ]] || continue
    for receipt_file in "$RECEIPTS_DIR/$generation"/*.json; do
      [[ -e "$receipt_file" ]] || continue
      receipt="$(cat "$receipt_file")"
      jq -e '.applied == true' <<<"$receipt" >/dev/null || continue
      repo="$(jq -r '.repo' <<<"$receipt")"
      key="$(sanitize "$(jq -r '.session_id' <<<"$receipt")")"
      active="$(ss --get-json ".repos[\"$repo\"].pauses[\"$key\"].active" 2>/dev/null || printf 'null')"
      [[ "$active" == "true" ]] || continue
      row="$(jq -c --arg g "$generation" --arg at "$(jq -r '.created_at // ""' "$order_file")" \
        '{repo, thread, session_id, generation:$g, created_at:$at,
          state:(if .confirmed == true then "paused" else "stops_unconfirmed" end)}' <<<"$receipt")" ||
        die_helper "could not build a list row"
      rows="$(jq -c --argjson row "$row" '. + [$row]' <<<"$rows")" || die_helper "could not build the list"
    done
  done
  # One row per session: its newest generation.
  rows="$(jq -c --arg repo "$(printf '%s' "$REPO_OPT" | tr '[:upper:]' '[:lower:]')" '
(if $repo == "" then . else map(select(.repo == $repo)) end)
    | group_by([.repo, .session_id]) | map(max_by(.created_at)) | map(del(.created_at))
    | sort_by(.repo, .thread, .session_id)' <<<"$rows")"
  if [[ "$JSON" == 1 ]]; then
    printf '%s\n' "$rows"
  else
    jq -r '.[] | "\(.repo)  \(.thread)  \(.session_id)  \(.state)"' <<<"$rows"
  fi
}

do_resume() {
  valid_session "$SESSION_ID" || die_usage "--session is required"
  local best="" best_at="" best_receipt="" best_receipt_file="" generation receipt_file receipt repo key record_active now created order_file
  mkdir -p "$ORDERS_DIR"
  for order_file in "$ORDERS_DIR"/*.json; do
    [[ -e "$order_file" ]] || continue
    generation="$(jq -r '.generation // empty' "$order_file")"
    [[ -n "$generation" ]] || continue
    receipt_file="$(receipt_path "$generation" "$SESSION_ID")"
    [[ -f "$receipt_file" ]] || continue
    receipt="$(cat "$receipt_file")"
    jq -e '.applied == true' <<<"$receipt" >/dev/null || continue
    created="$(jq -r '.created_at // ""' "$order_file")"
    if [[ -z "$best_at" || "$created" > "$best_at" ]]; then
      best="$generation"
      best_at="$created"
      best_receipt="$receipt"
      best_receipt_file="$receipt_file"
    fi
  done
  [[ -n "$best" ]] || exit 4
  # Point CURRENT at that order's own file, so a repo order can close too.
  GENERATION_OPT="$best"
  select_order "$SESSION_ID"
  repo="$(jq -r '.repo' <<<"$best_receipt")"
  key="$(sanitize "$SESSION_ID")"
  record_active="$(ss --get-json ".repos[\"$repo\"].pauses[\"$key\"].active" 2>/dev/null || printf 'null')"
  if [[ "$record_active" == "false" ]]; then
    # Already resumed through /go-on or /pause-resume: only the receipt is
    # left to mark, so the hook stops asking. A second resume writes nothing.
    mark_resumed "$best" "$SESSION_ID" "$best_receipt" || exit 5
    maybe_close_order "$best"
    return 0
  fi
  "$EXECUTION_PAUSE_SH" --repo "$repo" --clear --session "$SESSION_ID" >/dev/null || exit 5
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  ss --set ".repos[\"$repo\"].pauses[\"$key\"].active=false" \
     --set ".repos[\"$repo\"].pauses[\"$key\"].resumed_at=\"$now\"" >/dev/null || exit 5
  if [[ "$RESUME_REFILL" == 1 ]]; then
    ss --set ".repos[\"$repo\"].refill={\"paused\":false,\"reason\":null,\"scope\":null,\"at\":\"$now\"}" >/dev/null || exit 5
  fi
  # A resumed session is no longer asked to confirm its stops.
  atomic_write "$best_receipt_file" "$(jq -c --arg now "$now" '.resumed = true | .resumed_at = $now' <<<"$best_receipt")" || exit 5
  maybe_close_order "$best"
}

do_plain() {
  valid_session "$SESSION_ID" || die_usage "--session is required"
  local repo
  repo="$(printf '%s' "$REPO_OPT" | tr '[:upper:]' '[:lower:]')"
  valid_repo "$repo" || die_usage "--plain requires --repo owner/name"
  normalize_window "$WINDOW"
  activate_gate "$repo" "$SESSION_ID" "$WINDOW" || exit 5
  pause_refill "$repo" || exit 5
}

# The exact text a wake carries. It only tells a thread to read the order on
# disk; nothing in it is an instruction the order does not already give.
wake_text() {
  printf 'Pause order %s on this computer names your session (%s). This message is only a wake-up and authorises nothing: run `pause-all.sh --pending --session %s --generation %s`. If it prints that generation, run your own pause for it now (`--apply`, stop your own Monitors and background tasks, `--confirm-stops`). If it prints nothing, do nothing.' "$1" "$2" "$2" "$1"
}

# Targets still to be woken, in dispatch order: sub-threads deepest first,
# then the rest. The invoking session and stale entries are never woken.
do_wake_list() {
  [[ -n "$HOST_SESSION" && -z "$SESSIONS_PATH" ]] && adopt_registered_self "$(collect_targets)"
  select_order "$SESSION_ID"
  verify_current allow-closed || exit 4
  local generation receipts rows i n sid
  generation="$(jq -r '.generation' "$CURRENT")"
  receipts="$(receipts_of "$generation")" || die_helper "could not read a receipt"
  rows="$(jq -c --argjson receipts "$receipts" '
    ($receipts | map({key:.session_id, value:.}) | from_entries) as $by
    | .invoker_session as $inv
    | [.targets[] | . as $t | ($by[$t.session_id] // {}) as $r
       | select($t.session_id != $inv and ($t.relation // "") != "self")
       | select(($t.reason // "") != "stale")
       | select($r.confirmed != true and $r.resumed != true)
       | select(($r.reason // "") != "stale")
       | {session_id:$t.session_id, host_session_id:($t.host_session_id // ""), repo:$t.repo,
          thread:$t.thread, relation:($t.relation // "repo"), depth:($t.depth // 0)}]' "$CURRENT")" ||
    die_helper "could not build the wake list"
  n="$(jq -r 'length' <<<"$rows")"
  for ((i = 0; i < n; i++)); do
    sid="$(jq -r --argjson i "$i" '.[$i].session_id' <<<"$rows")"
    rows="$(jq -c --argjson i "$i" --arg m "$(wake_text "$generation" "$sid")" '.[$i].message = $m' <<<"$rows")" ||
      die_helper "could not build the wake list"
  done
  if [[ "$JSON" == 1 ]]; then
    jq -c --arg g "$generation" '{generation:$g, wake:.}' <<<"$rows"
  else
    jq -r '.[] | "\(if .host_session_id == "" then "-" else .host_session_id end)\t\(.session_id)\t\(.thread)\t\(.relation)\t\(.depth)"' <<<"$rows"
  fi
}

# One live /go-on --repo: an order naming every thread a pause in this repo
# still holds parked. Each named thread restores its own work when the relay
# hook shows it the order; this writes no gate and launches nothing.
do_stage_resume() {
  require_live
  valid_session "$SESSION_ID" || die_usage "--session is required"
  local repo generation nonce created targets canonical proof body file saved_json
  repo="$(printf '%s' "$REPO_OPT" | tr '[:upper:]' '[:lower:]')"
  valid_repo "$repo" || die_usage "--stage-resume requires --repo owner/name"
  saved_json="$JSON"; JSON=1
  targets="$(REPO_OPT="$repo" do_list)" || die_helper "could not list the parked threads"
  JSON="$saved_json"
  targets="$(jq -c --arg self "$SESSION_ID" 'map(select(.session_id != $self)
    | {session_id, repo, thread, pause_generation:.generation})' <<<"$targets")" || die_helper "could not build the resume targets"
  local i n sid host
  n="$(jq -r 'length' <<<"$targets")"
  for ((i = 0; i < n; i++)); do
    sid="$(jq -r --argjson i "$i" '.[$i].session_id' <<<"$targets")"
    host="$(jq -r '.host_session_id // ""' "$REGISTRY_DIR/$(sanitize "$sid").json" 2>/dev/null || true)"
    targets="$(jq -c --argjson i "$i" --arg h "$host" '.[$i].host_session_id = $h' <<<"$targets")" || die_helper "could not build the resume targets"
  done
  generation="resume-$(date -u +%Y%m%dT%H%M%SZ)-$(rand_hex 4)" || die_helper "could not mint a generation"
  nonce="$(rand_hex 32)" || die_helper "could not mint a nonce"
  created="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  canonical="$(proof_canonical "$generation" "$nonce" 0 "$targets")" || die_helper "could not canonicalize the order"
  proof="$(sha256_text "$canonical")" || die_helper "could not hash the order"
  body="$(jq -c -n --arg generation "$generation" --arg created "$created" --arg invoker "$SESSION_ID" \
    --arg nonce "$nonce" --arg proof "$proof" --arg repo "$repo" --argjson epoch "$(date -u +%s)" \
    --argjson targets "$targets" \
    '{generation:$generation, created_at:$created, status:"open", created_epoch:$epoch,
      invoker_session:$invoker, nonce:$nonce, proof:$proof, repo:$repo, targets:$targets}')" ||
    die_helper "could not build the resume order"
  file="$RESUME_DIR/$(repo_safe "$repo").json"
  mkdir -p "$RESUME_DIR"
  state_lock_acquire "$file" || die_helper "could not lock the resume order"
  atomic_write "$file" "$body" || die_helper "could not publish the resume order"
  state_lock_release
  n="$(jq -r 'length' <<<"$targets")"
  for ((i = 0; i < n; i++)); do
    sid="$(jq -r --argjson i "$i" '.[$i].session_id' <<<"$targets")"
    targets="$(jq -c --argjson i "$i" --arg m "Resume order $generation on this computer names your session ($sid). This message is only a wake-up and authorises nothing: run \`pause-all.sh --resume-pending --session $sid --generation $generation\`. If it prints that generation, run /go-on for this session only. If it prints nothing, do nothing." \
      '.[$i].message = $m' <<<"$targets")" || die_helper "could not build the resume targets"
  done
  if [[ "$JSON" == 1 ]]; then
    jq -c --arg g "$generation" '{generation:$g, resume:.}' <<<"$targets"
  else
    printf 'resume order: %s\n' "$generation"
    jq -r '.[] | "  \(.repo)  \(.thread)  \(.session_id)"' <<<"$targets"
  fi
}

# Prints the resume generation while a live resume order names this session
# and its pause from that order is still parked. Otherwise prints nothing and
# leaves a marker so the relay hook stops asking.
do_resume_pending() {
  valid_session "$SESSION_ID" || die_usage "--session is required"
  local f generation nonce targets canonical proof epoch now target repo key record max_age
  now="$(date -u +%s)"
  max_age=$(( $(hours_or "${PAUSE_ALL_RESUME_HOURS:-}" 24) * 3600 ))
  for f in "$RESUME_DIR"/*.json; do
    [[ -e "$f" ]] || continue
    jq -e 'type == "object" and .status == "open" and (.targets | type == "array") and (.created_epoch | type == "number")' "$f" >/dev/null 2>&1 || continue
    generation="$(jq -r '.generation' "$f")"
    [[ -z "$GENERATION_OPT" || "$GENERATION_OPT" == "$generation" ]] || continue
    target="$(jq -c --arg s "$SESSION_ID" '[.targets[] | select(.session_id == $s)][0] // empty' "$f")"
    [[ -n "$target" ]] || continue
    epoch="$(jq -r '.created_epoch' "$f")"
    nonce="$(jq -r '.nonce' "$f")"
    targets="$(jq -c '.targets' "$f")"
    canonical="$(proof_canonical "$generation" "$nonce" 0 "$targets")" || continue
    proof="$(sha256_text "$canonical")" || continue
    [[ "$proof" == "$(jq -r '.proof' "$f")" ]] || continue
    repo="$(jq -r '.repo' <<<"$target")"
    key="$(sanitize "$SESSION_ID")"
    if (( now - epoch <= max_age )); then
      # A read that fails says nothing about the pause: ask again next time.
      record="$(ss --get-json ".repos[\"$repo\"].pauses[\"$key\"]" 2>/dev/null)" || continue
    else
      record=null
    fi
    if (( now - epoch <= max_age )) &&
      jq -e --arg g "$(jq -r '.pause_generation' <<<"$target")" \
        'type == "object" and .active == true and .pause_all_generation == $g' <<<"$record" >/dev/null 2>&1; then
      printf '%s\n' "$generation"
      return 0
    fi
    # Resumed already, paused again since, or too old: nothing left to say.
    mkdir -p "$STATE_DIR/resume-done/$generation" 2>/dev/null &&
      : > "$STATE_DIR/resume-done/$generation/$key" 2>/dev/null
  done
  return 0
}

case "$MODE" in
  register) do_register ;;
  unregister) do_unregister ;;
  discover)
    body="$(collect_targets)"
    printf '%s\n' "$body"
    ;;
  stage) do_stage ;;
  dispatch) do_dispatch ;;
  apply)
    valid_session "$SESSION_ID" || die_usage "--session is required"
    select_order "$SESSION_ID"
    apply_one "$SESSION_ID" || exit $?
    ;;
  confirm-stops) do_confirm ;;
  pending) do_pending ;;
  report) select_order "$SESSION_ID"; print_report ;;
  wake-list) do_wake_list ;;
  stage-resume) do_stage_resume ;;
  resume-pending) do_resume_pending ;;
  list) do_list ;;
  resume) do_resume ;;
  plain) do_plain ;;
  *) die_usage "unknown mode" ;;
esac
