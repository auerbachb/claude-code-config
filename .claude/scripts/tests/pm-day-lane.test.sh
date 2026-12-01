#!/usr/bin/env bash
# Lane-scoped /pm day reservations and held-PR ownership — issue #2588.
# catalog: tests — Tests pm-day-lane.sh plus the real day-claim and fleet-reservation bash: disjoint lanes arm, overlapping and unprovable scopes do not, a holding lane blocks the fleet, and init keeps the lane scope
#
# The classifiers run as the real script. The claim, the init write, and the
# fleet reservation run as the fenced bash those skills ship, against a
# throwaway session-state file. A printed "ok" that did not write the lane
# fails the state assertion.
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/../../.." && pwd)"
LANE="$REPO_ROOT/.claude/scripts/pm-day-lane.sh"
QUIET="$REPO_ROOT/.claude/scripts/monitor-quiet-tick.sh"
SESSION_STATE_SH="$REPO_ROOT/.claude/scripts/session-state.sh"
# shellcheck source=lib/skill-bash.sh
source "$TEST_DIR/lib/skill-bash.sh"

TMP_HOME="$(mktemp -d)"
cleanup() { rm -rf "$TMP_HOME"; }
trap cleanup EXIT
export HOME="$TMP_HOME"
mkdir -p "$HOME/.claude"
REPO_KEY="auerbachb/sales-kit"
NOW_EPOCH="$(date -u +%s)"
NOW_ISO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

PASS=0
FAIL=0
check_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1)); echo "ok   — $desc"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — $desc (expected '$expected', got '$actual')"
  fi
}

run_json() {
  local cmd="$1" payload="$2" rc=0 out
  out="$(printf '%s\n' "$payload" | "$LANE" "$cmd" 2>/dev/null)" || rc=$?
  printf '%s %s' "$rc" "$out"
}

live='{"active":true,"monitor_task_id":"task","monitor_generation":"g","last_tick_at":"'"$NOW_ISO"'","cadence_effective_minutes":5,"scope_paths":["integrations"],"scope_labels":[]}'
unpublished='{"active":true,"monitor_task_id":null,"monitor_generation":"day-0123456789abcdef0123456789abcdef","scope_paths":["docs"],"scope_labels":[]}'
stale='{"active":true,"monitor_task_id":"task","monitor_generation":"g","last_tick_at":"2020-01-01T00:00:00Z","cadence_effective_minutes":5,"scope_paths":["docs"],"scope_labels":[]}'

check_eq "unscoped path" '.repos["auerbachb/sales-kit"].day' \
  "$("$LANE" path --repo "$REPO_KEY")"
check_eq "lane path" '.repos["auerbachb/sales-kit"].day_lanes["PM-C"]' \
  "$("$LANE" path --repo "$REPO_KEY" --lane PM-C)"
bad_rc=0
"$LANE" path --repo "$REPO_KEY" --lane '../x' >/dev/null 2>&1 || bad_rc=$?
check_eq "a lane token with a slash is rejected" 2 "$bad_rc"

base="$(jq -cn --argjson now "$NOW_EPOCH" --arg self "PM-C" \
  --argjson paths '["integrations"]' --argjson labels '[]' \
  '{now:$now, self:$self, paths:$paths, labels:$labels, day:null, lanes:null}')"
check_eq "a first lane with nobody else holding is ok" "0 ok" "$(run_json conflict "$base")"

overlap="$(jq -c --argjson lanes "$(jq -cn --argjson live "$live" '{ "PM-B": $live }')" \
  '.lanes=$lanes | .paths=["integrations/slack"]' <<<"$base")"
check_eq "a path prefix overlap names the other lane" "8 conflict overlap PM-B" \
  "$(run_json conflict "$overlap")"

beside="$(jq -c '.paths=["src/api"] | .lanes={"PM-B":{"active":true,"monitor_task_id":"t","monitor_generation":"g","last_tick_at":"'"$NOW_ISO"'","cadence_effective_minutes":5,"scope_paths":["src/api2"],"scope_labels":[]}}' <<<"$base")"
check_eq "src/api does not overlap src/api2" "0 ok" "$(run_json conflict "$beside")"

nested="$(jq -c '.lanes={"PM-B":{"active":true,"monitor_task_id":"t","monitor_generation":"g","last_tick_at":"'"$NOW_ISO"'","cadence_effective_minutes":5,"scope_paths":["src/api/handlers"],"scope_labels":[]}}' <<<"$beside")"
check_eq "src/api overlaps src/api/handlers" "8 conflict overlap PM-B" "$(run_json conflict "$nested")"

stale_ok="$(jq -c --argjson lanes "$(jq -cn --argjson stale "$stale" '{ "PM-B": $stale }')" '.lanes=$lanes' <<<"$base")"
check_eq "a stale sibling does not block" "0 ok" "$(run_json conflict "$stale_ok")"

day_hold="$(jq -c --argjson day "$(jq -cn --argjson live "$live" '$live | .scope_paths=[] | .scope_labels=[]')" \
  '.day=$day' <<<"$base")"
check_eq "a live unscoped day owns every PR" "8 conflict overlap repo" "$(run_json conflict "$day_hold")"

parked="$(jq -c --arg until "$(date -u -d @$((NOW_EPOCH + 3600)) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r $((NOW_EPOCH + 3600)) +%Y-%m-%dT%H:%M:%SZ)" \
  '.day={active:false, parked_until:$until, limit_kind:"rolling_window", limit_cause:"reactive"}' <<<"$base")"
check_eq "a standing shared park blocks a lane" "8 conflict parked repo" "$(run_json conflict "$parked")"

expired="$(jq -c --arg until "2020-01-01T00:00:00Z" \
  '.day={active:false, parked_until:$until, limit_cause:"reactive"}' <<<"$base")"
check_eq "an expired reactive park is clear" "0 ok" "$(run_json conflict "$expired")"

weekly_expired="$(jq -c --arg until "2020-01-01T00:00:00Z" \
  '.day={active:false, parked_until:$until, limit_kind:"weekly", limit_cause:"reactive"}' <<<"$base")"
check_eq "an expired weekly park still stands without a resume proof" "8 conflict parked repo" \
  "$(run_json conflict "$weekly_expired")"
weekly_proved="$(jq -c '.weekly_resumed=true' <<<"$weekly_expired")"
check_eq "an exact resume proof clears an expired weekly park" "0 ok" \
  "$(run_json conflict "$weekly_proved")"
weekly_future="$(jq -c --arg until "$(date -u -d @$((NOW_EPOCH + 3600)) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r $((NOW_EPOCH + 3600)) +%Y-%m-%dT%H:%M:%SZ)" \
  '.day.parked_until=$until | .weekly_resumed=true' <<<"$weekly_expired")"
check_eq "a future weekly park stands even with a resume proof" "8 conflict parked repo" \
  "$(run_json conflict "$weekly_future")"

mixed="$(jq -c '.labels=["hold"]' <<<"$base")"
mixed="$(jq -c --argjson lanes "$(jq -cn --argjson live "$live" '{ "PM-B": $live }')" '.lanes=$lanes' <<<"$mixed")"
check_eq "labels against paths are unprovable" "8 conflict unprovable PM-B" "$(run_json conflict "$mixed")"

self_skip="$(jq -c --argjson lanes "$(jq -cn --argjson live "$live" '{ "PM-C": $live }')" '.lanes=$lanes' <<<"$base")"
check_eq "a lane does not conflict with its own record" "0 ok" "$(run_json conflict "$self_skip")"

bad_path="$(jq -c '.paths=["../etc"]' <<<"$base")"
check_eq "a path that escapes the tree is unreadable" "4 unreadable input" "$(run_json conflict "$bad_path")"

holds_in="$(jq -cn --argjson now "$NOW_EPOCH" --argjson lanes "$(jq -cn --argjson u "$unpublished" '{ "PM-B": $u }')" \
  '{now:$now, lanes:$lanes}')"
check_eq "an unpublished reservation holds" "0 hold" "$(run_json holds "$holds_in")"
check_eq "no lanes is clear" "0 clear" "$(run_json holds "$(jq -cn --argjson now "$NOW_EPOCH" '{now:$now, lanes:null}')")"

owners_in="$(jq -cn --argjson now "$NOW_EPOCH" \
  --argjson day "$(jq -cn --arg iso "$NOW_ISO" '{active:true, monitor_task_id:"t", monitor_generation:"g", last_tick_at:$iso, cadence_effective_minutes:5}')" \
  --argjson lanes "$(jq -cn --argjson live "$live" '{ "PM-C": $live }')" \
  '{now:$now, day:$day, lanes:$lanes}')"
check_eq "owners lists the unscoped day and the live lane" \
  '0 [{"lane":"","paths":[],"labels":[]},{"lane":"PM-C","paths":["integrations"],"labels":[]}]' \
  "$(run_json owners "$owners_in")"

assign_owners='[{"lane":"PM-C","paths":["integrations"],"labels":[]},{"lane":"PM-B","paths":[],"labels":["channels"]}]'
check_eq "a file under one path lane assigns to that lane" "0 PM-C" \
  "$(run_json assign "$(jq -cn --argjson owners "$assign_owners" '{paths:["integrations/slack.sh"], labels:[], owners:$owners}')")"
# Drop the empty-scope owner so the label lane can be the single match.
label_owners='[{"lane":"PM-C","paths":["integrations"],"labels":[]},{"lane":"PM-B","paths":[],"labels":["channels"]}]'
check_eq "a matching label assigns to that lane" "0 PM-B" \
  "$(run_json assign "$(jq -cn --argjson owners "$label_owners" '{paths:["docs/readme.md"], labels:["channels"], owners:$owners}')")"
check_eq "a file outside every scope is none" "0 none" \
  "$(run_json assign "$(jq -cn --argjson owners "$label_owners" '{paths:["docs/readme.md"], labels:[], owners:$owners}')")"
check_eq "an empty-scope owner is the repo" "0 repo" \
  "$(run_json assign "$(jq -cn '{paths:["docs/readme.md"], labels:[], owners:[{lane:"", paths:[], labels:[]}]}')")"
check_eq "two matching holders are a conflict" "8 conflict" \
  "$(run_json assign "$(jq -cn '{paths:["integrations/a.sh"], labels:["channels"], owners:[{lane:"PM-C", paths:["integrations"], labels:[]},{lane:"PM-B", paths:[], labels:["channels"]}]}')")"

# files stops at 100: a shorter list than changed_files cannot prove a path
# scope disjoint.
check_eq "a truncated file list against a path lane is a conflict" "8 conflict" \
  "$(run_json assign "$(jq -cn --argjson owners "$label_owners" '{paths:["docs/readme.md"], labels:[], changed_files:250, owners:$owners}')")"
check_eq "a complete file list with changed_files assigns normally" "0 PM-C" \
  "$(run_json assign "$(jq -cn --argjson owners "$label_owners" '{paths:["integrations/a.sh"], labels:[], changed_files:1, owners:$owners}')")"
check_eq "a truncated list does not matter to label-only holders" "0 PM-B" \
  "$(run_json assign "$(jq -cn '{paths:["x"], labels:["channels"], changed_files:250, owners:[{lane:"PM-B", paths:[], labels:["channels"]}]}')")"

echo "== skill bash =="
BLOCK_OWNER="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" pm-day-start-ownership)" || exit 1
BLOCK_GOAL="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-arm.md" pm-day-arm-prior-goal)" || exit 1
BLOCK_INIT="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-arm.md" pm-day-arm-init)" || exit 1
FLEET="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pr-monitor-and-manage/SKILL.md" pm-fleet-day-reservation)" || exit 1

reset_state() {
  rm -f "$HOME/.claude/session-state.json"
  "$SESSION_STATE_SH" --set '.pmm_active=false' >/dev/null
}

# $1 lane (empty = unscoped), $2 paths csv, $3 labels csv. Prints nothing on
# success. The claim reads its own snapshot, so the caller only seeds state.
run_claim() {
  local lane="$1" paths="$2" labels="$3" path snap snap_rc=0
  if [[ -n "$lane" ]]; then
    path=".repos[\"$REPO_KEY\"].day_lanes[\"$lane\"]"
  else
    path=".repos[\"$REPO_KEY\"].day"
  fi
  snap="$("$SESSION_STATE_SH" --get-json "$path" 2>/dev/null)" || snap_rc=$?
  if [[ "$snap_rc" -eq 3 ]]; then snap=null; snap_rc=0; fi
  [[ "$snap_rc" -eq 0 ]] || return 4
  local -a env_lane=()
  if [[ -n "$lane" ]]; then env_lane=(PM_DAY_LANE="$lane"); fi
  env ${env_lane[@]+"${env_lane[@]}"} PM_DAY_LANE_PATHS="$paths" PM_DAY_LANE_LABELS="$labels" \
    ${PM_DAY_WEEKLY_RESUMED_SNAPSHOT+PM_DAY_WEEKLY_RESUMED_SNAPSHOT="$PM_DAY_WEEKLY_RESUMED_SNAPSHOT"} \
    DAY_SNAPSHOT="$snap" DAY_SNAPSHOT_RC=0 PMM_EXPECTED=false DAY_CADENCE_MIN=5 \
    SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    bash -u -c "$BLOCK_OWNER"$'\n''pm_day_claim_start'
}

claim_rc() {
  local rc=0
  CLAIM_OUT="$(run_claim "$@" 2>&1)" || rc=$?
  printf '%s' "$rc"
}

reset_state
check_eq "two disjoint lanes both reserve" 0 "$(claim_rc PM-B integrations "")"
check_eq "the second disjoint lane reserves too" 0 "$(claim_rc PM-C docs "")"
check_eq "each lane kept its path scope" \
  '[["integrations"],["docs"]]' \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day_lanes" \
    | jq -c '[.["PM-B"].scope_paths, .["PM-C"].scope_paths]')"

reset_state
claim_rc PM-B integrations "" >/dev/null
before="$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"]")"
overlap_rc=0
CLAIM_OUT="$(run_claim PM-C integrations/slack "" 2>&1)" || overlap_rc=$?
check_eq "an overlapping lane is exit 8" 8 "$overlap_rc"
check_eq "the overlap names the holder" "conflict overlap PM-B" "$CLAIM_OUT"
check_eq "a refused lane writes nothing" "$before" \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"]")"

reset_state
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day={\"active\":true,\"monitor_task_id\":\"t\",\"monitor_generation\":\"g\",\"last_tick_at\":\"$NOW_ISO\",\"cadence_effective_minutes\":5}" >/dev/null
live_rc=0
CLAIM_OUT="$(run_claim PM-C integrations "" 2>&1)" || live_rc=$?
check_eq "a live unscoped day blocks a lane" 8 "$live_rc"
check_eq "the lane names the repo day" "conflict overlap repo" "$CLAIM_OUT"

reset_state
claim_rc PM-B integrations "" >/dev/null
hold_rc=0
CLAIM_OUT="$(run_claim "" "" "" 2>&1)" || hold_rc=$?
check_eq "a holding lane blocks the unscoped day" 8 "$hold_rc"
if [[ "$CLAIM_OUT" == "conflict overlap PM-B" ]]; then
  PASS=$((PASS + 1)); echo "ok   — unscoped conflict names the lane"
else
  FAIL=$((FAIL + 1)); echo "FAIL — unscoped conflict line (got '$CLAIM_OUT')"
fi

reset_state
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day_lanes={\"PM-B\":{\"active\":true,\"monitor_task_id\":\"t\",\"monitor_generation\":\"g\",\"last_tick_at\":\"2020-01-01T00:00:00Z\",\"cadence_effective_minutes\":5,\"scope_paths\":[\"docs\"],\"scope_labels\":[]}}" >/dev/null
check_eq "a stale lane does not block a disjoint start" 0 "$(claim_rc PM-C integrations "")"

reset_state
until="$(date -u -d @$((NOW_EPOCH + 3600)) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r $((NOW_EPOCH + 3600)) +%Y-%m-%dT%H:%M:%SZ)"
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day={\"active\":false,\"parked_until\":\"$until\",\"limit_kind\":\"rolling_window\",\"limit_cause\":\"reactive\"}" >/dev/null
park_rc=0
CLAIM_OUT="$(run_claim PM-C integrations "" 2>&1)" || park_rc=$?
check_eq "a lane does not arm over the shared park" 8 "$park_rc"
check_eq "the park conflict is named" "conflict parked repo" "$CLAIM_OUT"

reset_state
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day={\"active\":false,\"parked_until\":\"2020-01-01T00:00:00Z\",\"limit_kind\":\"weekly\",\"limit_cause\":\"reactive\"}" >/dev/null
weekly_day="$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day")"
weekly_block_rc=0
CLAIM_OUT="$(run_claim PM-C integrations "" 2>&1)" || weekly_block_rc=$?
check_eq "an expired weekly park blocks a lane without the resume proof" 8 "$weekly_block_rc"
check_eq "the weekly park conflict is named" "conflict parked repo" "$CLAIM_OUT"
weekly_ok_rc=0
CLAIM_OUT="$(PM_DAY_WEEKLY_RESUMED_SNAPSHOT="$weekly_day" run_claim PM-C integrations "" 2>&1)" || weekly_ok_rc=$?
check_eq "the exact weekly resume proof lets the lane claim" 0 "$weekly_ok_rc"

# Claim and init in one shell so the lane fields the claim published are the
# ones init has to copy back onto the replacement object.
reset_state
init_rc=0
INIT_OUT="$(env PM_DAY_LANE=PM-C PM_DAY_LANE_PATHS=integrations PM_DAY_LANE_LABELS= \
  DAY_SNAPSHOT=null DAY_SNAPSHOT_RC=0 PMM_EXPECTED=false DAY_CADENCE_MIN=5 \
  PRIOR_HITS=0 MAX_PIPELINE_FAILURES=3 NOW="$NOW_ISO" BUSINESS_GOAL= \
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
  bash -u -c "$BLOCK_OWNER"$'\n''pm_day_claim_start || exit $?'$'\n'"$BLOCK_GOAL"$'\n'"$BLOCK_INIT"$'\n''exit "$INIT_RC"' 2>&1)" || init_rc=$?
check_eq "lane init completes" 0 "$init_rc"
check_eq "init keeps the lane scope" '["PM-C",["integrations"],[]]' \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day_lanes[\"PM-C\"]" \
    | jq -c '[.lane, .scope_paths, .scope_labels]')"

# 2D.2 runs in a later Bash call than the claim. Only the carried values
# (generation, reservation, PMM_EXPECTED, the lane flags) reach it; the
# claim-time *_JSON scope variables and DAY_STATE_PATH do not.
reset_state
CARRY="$(env PM_DAY_LANE=PM-C PM_DAY_LANE_PATHS=integrations PM_DAY_LANE_LABELS= \
  DAY_SNAPSHOT=null DAY_SNAPSHOT_RC=0 PMM_EXPECTED=false DAY_CADENCE_MIN=5 \
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
  bash -u -c "$BLOCK_OWNER"$'\n''pm_day_claim_start >/dev/null || exit $?'$'\n''jq -cn --arg g "$DAY_ARM_GENERATION" --argjson r "$DAY_RESERVATION" "{g:\$g, r:\$r}"')"
fresh_rc=0
env PM_DAY_LANE=PM-C PM_DAY_LANE_PATHS=integrations PM_DAY_LANE_LABELS= \
  DAY_ARM_GENERATION="$(jq -r .g <<<"$CARRY")" DAY_RESERVATION="$(jq -c .r <<<"$CARRY")" \
  PMM_EXPECTED=false DAY_CADENCE_MIN=5 PRIOR_HITS=0 MAX_PIPELINE_FAILURES=3 NOW="$NOW_ISO" BUSINESS_GOAL= \
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
  bash -u -c "$BLOCK_GOAL"$'\n'"$BLOCK_INIT"$'\n''exit "$INIT_RC"' >/dev/null 2>&1 || fresh_rc=$?
check_eq "lane init in a fresh shell completes" 0 "$fresh_rc"
check_eq "a fresh-shell init keeps the reserved scope" '["PM-C",["integrations"],[]]' \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day_lanes[\"PM-C\"]" \
    | jq -c '[.lane, .scope_paths, .scope_labels]')"
check_eq "a fresh-shell lane init leaves the repo day alone" null \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day")"

# A reservation that lost its scope must not publish an empty one when the
# lane flags name a scope: an empty scope would own every PR.
reset_state
empty_res="$(jq -cn '{active:true, monitor_generation:"day-0123456789abcdef0123456789abcdef", monitor_task_id:null, last_tick_at:"x", cadence_effective_minutes:5, stop_requested:false, lane:"PM-C", scope_paths:[], scope_labels:[]}')"
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day_lanes={\"PM-C\":$empty_res}" >/dev/null
empty_rc=0
env PM_DAY_LANE=PM-C PM_DAY_LANE_PATHS=integrations PM_DAY_LANE_LABELS= \
  DAY_ARM_GENERATION=day-0123456789abcdef0123456789abcdef DAY_RESERVATION="$empty_res" \
  PMM_EXPECTED=false DAY_CADENCE_MIN=5 PRIOR_HITS=0 MAX_PIPELINE_FAILURES=3 NOW="$NOW_ISO" BUSINESS_GOAL= \
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
  bash -u -c "$BLOCK_GOAL"$'\n'"$BLOCK_INIT"$'\n''exit "$INIT_RC"' >/dev/null 2>&1 || empty_rc=$?
check_eq "init refuses to publish an empty scope for a scoped lane" 4 "$empty_rc"
check_eq "the refused init leaves the reservation as it was" "$empty_res" \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day_lanes[\"PM-C\"]" | jq -c .)"

# The tick gate and teardown act on the lane record, not .day.
BLOCK_GATE="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-tick.md" pm-day-tick-gate)" || exit 1
BLOCK_STOP="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-teardown.md" pm-day-teardown-stop)" || exit 1
reset_state
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day={\"active\":true,\"monitor_generation\":\"repo-gen\",\"stop_requested\":false}" \
  --set ".repos[\"$REPO_KEY\"].day_lanes={\"PM-C\":{\"active\":true,\"monitor_generation\":\"lane-gen\",\"monitor_task_id\":\"t\",\"stop_requested\":false}}" >/dev/null
gate() {
  env "$@" SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" bash -u -c "$BLOCK_GATE" 2>/dev/null
}
check_eq "a lane tick passes the gate on its own record" "DAY_TICK_GATE=accept" \
  "$(gate PM_DAY_LANE=PM-C TICK_GENERATION=lane-gen)"
check_eq "a lane tick is not judged by the repo day generation" "DAY_TICK_GATE=stale" \
  "$(gate PM_DAY_LANE=PM-C TICK_GENERATION=repo-gen)"
check_eq "an unscoped tick still reads .day" "DAY_TICK_GATE=accept" \
  "$(gate TICK_GENERATION=repo-gen)"
check_eq "a bad lane token is stale" "DAY_TICK_GATE=stale" \
  "$(gate PM_DAY_LANE=../x TICK_GENERATION=lane-gen)"
env PM_DAY_LANE=PM-C SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
  bash -u -c "$BLOCK_STOP" >/dev/null 2>&1
check_eq "a lane stop flags the lane record" true \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day_lanes[\"PM-C\"].stop_requested")"
check_eq "a lane stop leaves the repo day running" false \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day.stop_requested")"
check_eq "after the lane stop its next tick is stale" "DAY_TICK_GATE=stale" \
  "$(gate PM_DAY_LANE=PM-C TICK_GENERATION=lane-gen)"
teardown_doc="$(sed -n '/^### 2D.4/,$p' "$REPO_ROOT/.claude/skills/pm/modules/day-teardown.md")"
case "$teardown_doc" in
  *'.day.stop_requested'*|*'recorded `day.monitor_task_id`'*)
    FAIL=$((FAIL + 1)); echo "FAIL — teardown still names the repo-wide day record" ;;
  *) PASS=$((PASS + 1)); echo "ok   — teardown steps name \$DAY_STATE_PATH" ;;
esac

reset_state
env DAY_SNAPSHOT=null DAY_SNAPSHOT_RC=0 PMM_EXPECTED=false DAY_CADENCE_MIN=5 \
  PRIOR_HITS=0 MAX_PIPELINE_FAILURES=3 NOW="$NOW_ISO" BUSINESS_GOAL= \
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
  bash -u -c "$BLOCK_OWNER"$'\n''pm_day_claim_start || exit $?'$'\n'"$BLOCK_GOAL"$'\n'"$BLOCK_INIT"$'\n''exit "$INIT_RC"' >/dev/null
check_eq "an unscoped init does not grow lane fields" null \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day.lane")"

fleet_of() {
  "$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day=$1" >/dev/null || return 4
  if [[ -n "${2:-}" ]]; then
    "$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day_lanes=$2" >/dev/null || return 4
  fi
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" bash -u -c "$FLEET"
}
reset_state
check_eq "the fleet holds an unpublished lane" "DAY_RESERVATION_STATE=reserved" \
  "$(fleet_of '{"active":false}' "$(jq -cn --argjson u "$unpublished" '{ "PM-B": $u }')")"
check_eq "the fleet holds a live published lane" "DAY_RESERVATION_STATE=reserved" \
  "$(fleet_of '{"active":false}' "$(jq -cn --argjson live "$live" '{ "PM-C": $live }')")"
reset_state
check_eq "the fleet stays ordinary when no lane exists" "DAY_RESERVATION_STATE=ordinary" \
  "$(fleet_of '{"active":false}' "")"
check_eq "a stale lane leaves the fleet ordinary" "DAY_RESERVATION_STATE=ordinary" \
  "$(fleet_of '{"active":false}' "$(jq -cn --argjson stale "$stale" '{ "PM-B": $stale }')")"
check_eq "a non-object lane map is unreadable" "DAY_RESERVATION_STATE=unreadable" \
  "$(fleet_of '{"active":false}' '[]')"
settle=$(sed -n '/Then settle the race/,/Decision and rationale/p' \
  "$REPO_ROOT/.claude/skills/pr-monitor-and-manage/SKILL.md")
case "$settle" in
  *'pm-day-lane.sh holds'*) ;;
  *) FAIL=$((FAIL + 1)); echo "FAIL — the post-claim reread does not re-run the lane hold"; settle="" ;;
esac
case "$settle" in
  *'re-read `.repos[<key>].day.active`'* )
    FAIL=$((FAIL + 1)); echo "FAIL — the post-claim reread still looks only at day.active" ;;
  "") ;;
  *) PASS=$((PASS + 1)); echo "ok   — the fleet rechecks the lane hold after it claims" ;;
esac

# Quiet ticks write the lane object, not the repo-wide day.
reset_state
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day={\"tick_count\":1}" \
  --set ".repos[\"$REPO_KEY\"].day_lanes={\"PM-C\":{\"tick_count\":1}}" >/dev/null
"$QUIET" --record --kind pm-day --repo "$REPO_KEY" --lane PM-C --quiet-ok false >/dev/null
check_eq "a lane quiet record stays on the lane" false \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day_lanes[\"PM-C\"].quiet.quiet_ok")"
check_eq "a lane quiet record does not touch the unscoped day" null \
  "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day.quiet")"
lane_usage=0
"$QUIET" --kind babysit --pr 7 --repo "$REPO_KEY" --lane PM-C --generation g >/dev/null 2>&1 || lane_usage=$?
check_eq "--lane on a babysit gate is a usage error" 2 "$lane_usage"

echo
echo "passed: $PASS   failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
