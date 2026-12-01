#!/usr/bin/env bash
# pm-day-lane.sh — lane-scoped /pm day reservations and single-PR ownership (issue #2588).
# catalog: scheduling-monitoring — Decide whether a day lane may arm, which records currently hold dispatch, and which single lane owns one PR
#
# USAGE
#   pm-day-lane.sh path --repo owner/name [--lane NAME]
#   pm-day-lane.sh conflict <<JSON
#   pm-day-lane.sh holds <<JSON
#   pm-day-lane.sh owners <<JSON
#   pm-day-lane.sh park-stands <<JSON
#   pm-day-lane.sh assign <<JSON
#
# path
#   Prints the session-state path for this start.
#   No --lane: .repos["owner/name"].day
#   --lane:    .repos["owner/name"].day_lanes["NAME"]
#
# conflict  — one JSON object on stdin:
#   {now, self, paths, labels, day, lanes}
#   self is "" for the unscoped day or the lane name being armed.
#   paths and labels are the scope this start would publish. An unscoped
#   start owns every PR; its paths and labels are ignored.
#   day is the repo-wide day object or null. lanes is the day_lanes object
#   or null. now is a Unix epoch.
#   Prints `ok` and exits 0 when this start leaves every PR with one owner.
#   Prints `conflict overlap <name>`, `conflict unprovable <name>`, or
#   `conflict parked repo` and exits 8 when it would share a PR.
#   Prints `unreadable ...` and exits 4 when a record or scope cannot be
#   classified. A missing script result is not permission to arm.
#
#   A record holds when it is the unpublished reservation
#   (active, no task id, monitor_generation `day-` plus 32 hex digits) or
#   active with a heartbeat inside max(3 × cadence, 15 minutes). A stale or
#   inactive record does not hold. This start's own lane is not a sibling.
#   An empty scope owns every PR. Path prefixes overlap only at a directory
#   boundary (`src/api` overlaps `src/api/handlers`, not `src/api2`). Labels
#   overlap on an equal name. A path-only scope and a label-only scope are
#   not provably disjoint, and neither is a scope that names both, so those
#   pairs conflict. A lane also conflicts when the shared day record still
#   has a usage-limit park standing.
#
# holds  — {now, lanes}. Prints `hold` when any lane record holds, else
#   `clear`. Exit 0 for either word, 4 when a record is unreadable.
#
# owners — {now, day, lanes}. Prints a JSON array of holders
#   {lane, paths, labels}. The unscoped day uses lane "". Exit 4 unreadable.
#
# park-stands — {now, day}. Prints `stands` when the shared day park would
#   not take the normal arm route, else `clear`. Exit 4 unreadable.
#
# assign — {paths, labels, owners, changed_files?}. paths and labels are one
#   PR's files and label names. owners is the array `owners` prints. Prints
#   the single lane name, `repo` for the unscoped day, or `none`. Prints
#   `conflict` and exits 8 when two holders match. changed_files is the PR's
#   own file count (`gh pr view --json files,changedFiles`); `files` stops at
#   100, so when fewer paths than changed_files arrive and any holder scopes
#   by path, the scope is unprovable and the answer is `conflict` (exit 8).
#   Exit 4 unreadable.
#
# EXIT STATUS
#   0  ok / hold / clear / stands / a single assign answer
#   2  usage
#   4  unreadable input
#   8  ownership conflict
set -uo pipefail

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
}
usage_fail() { printf 'pm-day-lane.sh: %s\n' "$*" >&2; exit 2; }

CMD="${1:-}"
shift || true
REPO=""
LANE=""
case "$CMD" in
  path|conflict|holds|owners|park-stands|assign|-h|--help) ;;
  "") usage_fail "missing command" ;;
  *) usage_fail "unknown command: $CMD" ;;
esac
if [[ "$CMD" == "-h" || "$CMD" == "--help" ]]; then
  usage
  exit 0
fi
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --repo|--lane)
      [[ $# -ge 2 ]] || usage_fail "$1 needs a value"
      case "$1" in
        --repo) REPO="$2" ;;
        --lane) LANE="$2" ;;
      esac
      shift 2 ;;
    *) usage_fail "unknown argument: $1" ;;
  esac
done

if [[ "$CMD" == path ]]; then
  [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || usage_fail "--repo must be owner/name"
  if [[ -z "$LANE" ]]; then
    printf '.repos["%s"].day\n' "$REPO"
  elif [[ "$LANE" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$ ]]; then
    printf '.repos["%s"].day_lanes["%s"]\n' "$REPO" "$LANE"
  else
    usage_fail "--lane must be a short token"
  fi
  exit 0
fi
[[ -z "$REPO" && -z "$LANE" ]] || usage_fail "$CMD does not take --repo or --lane"

INPUT="$(cat)"
[[ -n "$INPUT" ]] || { printf 'unreadable empty input\n'; exit 4; }

# Shared classifiers. Each command adds a final filter that prints one line.
JQ_LIB='
def classify($now):
  if . == null then "clear"
  elif type != "object" then "unreadable"
  elif ((.active | type) != "boolean" and .active != null) then "unreadable"
  elif .active != true then "clear"
  elif .monitor_task_id == null and
       (.monitor_generation | type == "string" and test("^day-[0-9a-f]{32}$"))
  then "hold"
  else
    (.cadence_effective_minutes) as $raw
    | (if $raw == null then 5
       elif ($raw | type) == "number" and $raw >= 0 and $raw < 1000000 and ($raw | floor) == $raw then $raw
       elif ($raw | type) == "string" and ($raw | test("^[0-9]+$")) then ($raw | tonumber)
       else "bad" end) as $cadence
    | if $cadence == "bad" then "unreadable"
      else
        (try (.last_tick_at | fromdateiso8601) catch null) as $last
        | if $last == null or ($now - $last) > ([3 * $cadence, 15] | max) * 60 then "clear"
          else "hold" end
      end
  end;
def valid_path:
  type == "string" and length > 0 and length < 200 and . != "."
  and test("^[A-Za-z0-9._/-]+$") and (contains("..") | not) and (startswith("/") | not);
def valid_label:
  type == "string" and test("^[A-Za-z0-9][A-Za-z0-9_.:+/-]{0,63}$");
def scope_ok:
  ((.paths | type) == "array") and ((.labels | type) == "array")
  and all(.paths[]; valid_path) and all(.labels[]; valid_label);
def norm:
  gsub("^/+"; "") | gsub("/+$"; "") | gsub("/+"; "/");
def path_hit($file; $prefix):
  ($file | tostring | norm) as $f | ($prefix | tostring | norm) as $p
  | $f != "" and $p != "" and ($f == $p or ($f | startswith($p + "/")));
def prefixes_overlap($a; $b):
  path_hit($a; $b) or path_hit($b; $a);
def scope_relation($a; $b):
  if ($a | scope_ok | not) or ($b | scope_ok | not) then "unreadable"
  else
    ($a.paths | length) as $ap | ($a.labels | length) as $al
    | ($b.paths | length) as $bp | ($b.labels | length) as $bl
    | if ($ap == 0 and $al == 0) or ($bp == 0 and $bl == 0) then "overlap"
      elif ($ap > 0 and $al > 0) or ($bp > 0 and $bl > 0) then "unprovable"
      elif ($ap > 0 and $bp > 0) then
        if any($a.paths[]; . as $x | any($b.paths[]; prefixes_overlap($x; .))) then "overlap" else "ok" end
      elif ($al > 0 and $bl > 0) then
        if any($a.labels[]; . as $x | any($b.labels[]; . == $x)) then "overlap" else "ok" end
      else "unprovable" end
  end;
def record_scope:
  {paths: (.scope_paths // []), labels: (.scope_labels // [])};
def park_state($now; $resumed):
  if . == null then "clear"
  elif type != "object" then "unreadable"
  elif ((.park_claim_token | type) == "string" and .park_claim_token != "" and .park_claim_token != "null")
    then "stands"
  elif .limit_cause == "preemptive" and .limit_kind == "rolling_window" then "stands"
  elif (.limit_probe_fires_remaining | type) == "number" then "stands"
  elif .limit_kind == "weekly" and $resumed != true then "stands"
  elif .limit_kind == "weekly" then
    (try (.parked_until | fromdateiso8601) catch null) as $until
    | if $until == null or $until > $now then "stands" else "clear" end
  elif .park_claim_token != null and (.park_claim_token | type) != "string" then "unreadable"
  elif .limit_cause != null and .limit_cause != "reactive" and .limit_cause != "preemptive" then "unreadable"
  elif .limit_kind != null and .limit_kind != "rolling_window" and .limit_kind != "weekly" then "unreadable"
  elif .parked_until == null then "clear"
  elif (.parked_until | type) != "string" then "unreadable"
  else
    (try (.parked_until | fromdateiso8601) catch null) as $until
    | if $until == null then "unreadable"
      elif $until > $now then "stands"
      else "clear" end
  end;
def one_object:
  if type != "object" then error("input") else . end;
'

run_jq() {
  local filter="$1"
  local out rc=0
  out="$(jq -er "$JQ_LIB $filter" <<<"$INPUT" 2>/dev/null)" || rc=$?
  if [[ $rc -ne 0 || -z "$out" ]]; then
    printf 'unreadable input\n'
    return 4
  fi
  printf '%s\n' "$out"
  return 0
}

take_jq() {
  local rc=0
  JQ_OUT="$(run_jq "$1")" || rc=$?
  if [[ $rc -ne 0 ]]; then
    printf '%s\n' "$JQ_OUT"
    exit "$rc"
  fi
}

case "$CMD" in
  holds)
    take_jq '
      one_object
      | if (.now | type) != "number" then error("now") else . end
      | . as $in
      | if $in.lanes == null then "clear"
        elif ($in.lanes | type) != "object" then error("lanes")
        else
          reduce ($in.lanes | to_entries[]) as $e ("clear";
            if . == "unreadable" then .
            elif (($e.key | type) != "string") or ($e.key | test("^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$") | not) then "unreadable"
            else
              ($e.value | classify($in.now)) as $state
              | if $state == "unreadable" then "unreadable"
                elif $state == "hold" then "hold"
                else . end
            end)
        end'
    case "$JQ_OUT" in
      hold|clear) printf '%s\n' "$JQ_OUT"; exit 0 ;;
      *) printf 'unreadable lanes\n'; exit 4 ;;
    esac
    ;;
  park-stands)
    take_jq '
      one_object
      | if (.now | type) != "number" then error("now") else . end
      | (.day | park_state(.now; false))'
    case "$JQ_OUT" in
      stands|clear) printf '%s\n' "$JQ_OUT"; exit 0 ;;
      *) printf 'unreadable day\n'; exit 4 ;;
    esac
    ;;
  owners)
    take_jq '
      one_object
      | if (.now | type) != "number" then error("now") else . end
      | . as $in
      | (if $in.day == null then "clear" else ($in.day | classify($in.now)) end) as $day_state
      | if $day_state == "unreadable" then error("day") else . end
      | (if $in.lanes == null then {}
         elif ($in.lanes | type) != "object" then error("lanes")
         else $in.lanes end) as $lanes
      | (reduce ($lanes | to_entries[]) as $e ([];
          if (($e.key | type) != "string") or ($e.key | test("^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$") | not) then error("lane")
          else . end
          | ($e.value | classify($in.now)) as $state
          | if $state == "unreadable" then error("lane")
            elif $state == "hold" then
              . + [{lane: $e.key} + ($e.value | record_scope)]
            else . end)) as $lane_holders
      | (if $day_state == "hold" then [{lane: ""} + ($in.day | record_scope)] else [] end) as $day_holders
      | ($day_holders + $lane_holders)
      | if all(.[]; scope_ok) then @json else error("scope") end'
    printf '%s\n' "$JQ_OUT"
    exit 0
    ;;
  assign)
    take_jq '
      one_object
      | if ((.paths | type) != "array") or ((.labels | type) != "array") or ((.owners | type) != "array")
        then error("shape") else . end
      | . as $in
      | if (all($in.paths[]; type == "string") and all($in.labels[]; type == "string")) | not
        then error("pr") else . end
      | if ($in.changed_files != null)
           and ((($in.changed_files | type) != "number") or $in.changed_files < 0)
        then error("changed_files") else . end
      | (($in.changed_files != null) and (($in.paths | length) < $in.changed_files)) as $truncated
      | [ $in.owners[] |
          if type != "object" or ((.lane | type) != "string") then error("owner") else . end
          | if (.lane != "" and (.lane | test("^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$") | not))
            then error("owner") else . end
          | {paths: (.paths // []), labels: (.labels // [])} as $scope
          | if ($scope | scope_ok | not) then error("scope") else . end
          | select(
              (($scope.paths | length) == 0 and ($scope.labels | length) == 0)
              or any($in.paths[]; . as $f | any($scope.paths[]; path_hit($f; .)))
              or any($in.labels[]; . as $lab | any($scope.labels[]; . == $lab))
            )
          | .lane
        ] as $hits
      | if $truncated and any($in.owners[]; ((.paths // []) | length) > 0) then "conflict"
        elif ($hits | length) == 0 then "none"
        elif ($hits | length) == 1 then (if $hits[0] == "" then "repo" else $hits[0] end)
        else "conflict" end'
    if [[ "$JQ_OUT" == conflict ]]; then
      printf 'conflict\n'
      exit 8
    fi
    printf '%s\n' "$JQ_OUT"
    exit 0
    ;;
  conflict)
    take_jq '
      one_object
      | if (.now | type) != "number" or (.self | type) != "string" then error("shape") else . end
      | if .self != "" and (.self | test("^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$") | not) then error("self") else . end
      | . as $in
      | (if $in.self == "" then {paths: [], labels: []}
         else {paths: ($in.paths // []), labels: ($in.labels // [])} end) as $self_scope
      | if ($self_scope | scope_ok | not) then error("scope") else . end
      | (if $in.self == "" then "clear" else ($in.day | park_state($in.now; $in.weekly_resumed == true)) end) as $park
      | (if $in.self == "" or $in.day == null then "clear" else ($in.day | classify($in.now)) end) as $day_state
      | (if $in.lanes == null then {}
         elif ($in.lanes | type) != "object" then error("lanes")
         else $in.lanes end) as $lanes
      | (if $park == "unreadable" then "unreadable day"
         elif $park == "stands" then "conflict parked repo"
         elif $day_state == "unreadable" then "unreadable day"
         elif $day_state == "hold" then
           scope_relation($self_scope; ($in.day | record_scope)) as $rel
           | if $rel == "ok" then "continue"
             elif $rel == "unreadable" then "unreadable day"
             else "conflict \($rel) repo" end
         else "continue" end) as $day_answer
      | if $day_answer != "continue" then $day_answer
        else
          reduce ($lanes | to_entries[]) as $e ("ok";
            if . != "ok" then .
            elif $e.key == $in.self then .
            elif (($e.key | type) != "string") or ($e.key | test("^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$") | not)
              then "unreadable lane"
            else
              ($e.value | classify($in.now)) as $hold
              | if $hold == "unreadable" then "unreadable lane"
                elif $hold != "hold" then .
                else
                  scope_relation($self_scope; ($e.value | record_scope)) as $rel
                  | if $rel == "ok" then .
                    elif $rel == "unreadable" then "unreadable lane"
                    else "conflict \($rel) \($e.key)" end
                end
            end)
        end'
    case "$JQ_OUT" in
      ok) printf 'ok\n'; exit 0 ;;
      conflict\ *) printf '%s\n' "$JQ_OUT"; exit 8 ;;
      unreadable\ *) printf '%s\n' "$JQ_OUT"; exit 4 ;;
      *) printf 'unreadable input\n'; exit 4 ;;
    esac
    ;;
esac
