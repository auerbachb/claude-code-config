<!-- pm-routing:begin -->
Route `day:arm`. Read after Step 2 when arming. Read on D3 cadence change when the tick needs the Monitor template.
<!-- pm-routing:end -->
### 2D.2: Arm

By the time this runs, 2D.1 has settled ownership and **Steps 1 and 2 have already run in full and unchanged** — the entry mode (1A resume or 1B cold start), Step 1C's cleanup gates, Step 1D's triage, and the ranking and first dispatch. Day mode does not skip the first turn's work; it keeps going after it. Initialize state and arm one `Monitor`:

**Resolve the goal first — the init write below replaces the whole `day` object, so anything read after it reads what was just written, not what was there.** `/pm day resume` with no goal text must carry the interrupted run's goal forward rather than wiping it:

<!-- test-anchor: pm-day-arm-prior-goal -->
```bash
# 2D.1 sets this to the lane path when --lane is set. Derive it again when
# this is a fresh shell, so a lane reservation is never read from, or put
# back on, the repo-wide day object.
if [ -z "${DAY_STATE_PATH:-}" ]; then
  if [ -n "${PM_DAY_LANE:-}" ]; then
    DAY_STATE_PATH=".repos[\"$REPO_KEY\"].day_lanes[\"$PM_DAY_LANE\"]"
  else
    DAY_STATE_PATH=".repos[\"$REPO_KEY\"].day"
  fi
fi
PRIOR_GOAL_RC=0
PRIOR_DAY_JSON=$("$SESSION_STATE_SH" --get-json "$DAY_STATE_PATH") || PRIOR_GOAL_RC=$?
if [ "$PRIOR_GOAL_RC" -eq 6 ]; then
  PRIOR_GOAL_RC=0
  PRIOR_DAY_JSON=$("$SESSION_STATE_SH" --get-json "$DAY_STATE_PATH") || PRIOR_GOAL_RC=$?
fi
case "$PRIOR_GOAL_RC" in
  0)
    PRIOR_GOAL_JSON=$(jq -cs '
      if length != 1 then error("invalid day snapshot")
      else .[0] |
        if . == null then null
        elif type == "object" and (.goal | type == "string" or type == "null") then .goal
        else error("invalid saved day goal") end
      end' <<< "$PRIOR_DAY_JSON") || PRIOR_GOAL_RC=4
    ;;
  3) PRIOR_DAY_JSON=null; PRIOR_GOAL_JSON=null ;;
esac
```

If `PRIOR_GOAL_RC` is neither `0` nor `3`, report that the saved goal could not be read and stop before initialization. Exit `3` means no state file. Initialization still requires the active reservation. A stored JSON `null` means no saved goal. Retry a lock timeout (exit `6`) once, as documented in `handoff-files.md`. The saved JSON stays encoded so even a trailing newline or the literal word `null` survives.

Also read `PRIOR_HITS` before the init write so the thrash-guard counter can be carried forward across re-arms (2D.6). Use a lenient default on failure — an unreadable counter resets to 0 rather than blocking the arm:

```bash
PRIOR_HITS_RC=0
PRIOR_HITS=$("$SESSION_STATE_SH" --get "$DAY_STATE_PATH.consecutive_limit_hits") || PRIOR_HITS_RC=$?
[ "$PRIOR_HITS_RC" -eq 3 ] && PRIOR_HITS=0
# Unreadable or non-integer: start clean — each new limit hit will still increment from 0
[[ "$PRIOR_HITS" =~ ^[0-9]+$ ]] || PRIOR_HITS=0
```

Take `BUSINESS_GOAL` when supplied, otherwise the saved JSON. Build the whole day object in one call. Compare it against the same day snapshot that supplied the saved goal, so a newer arm or park keeps its state.

<!-- test-anchor: pm-day-arm-init -->
```bash
INIT_RC=$PRIOR_GOAL_RC
if [ "$INIT_RC" -eq 0 ] &&
    ! jq -e --arg gen "${DAY_ARM_GENERATION:-}" --argjson reserved "${DAY_RESERVATION:-null}" '
      $gen != "" and . == $reserved and .active == true and
      .stop_requested == false and .monitor_generation == $gen and .monitor_task_id == null
    ' >/dev/null <<< "$PRIOR_DAY_JSON"; then
  INIT_RC=7
fi
if [ "$INIT_RC" -eq 0 ]; then
  ARM_NOW=$(date -u +%FT%TZ) || INIT_RC=4
fi
if [ "$INIT_RC" -eq 0 ]; then
  DAY_GENERATION="$DAY_ARM_GENERATION"
  DAY_JSON=$(jq -cn \
    --arg now "$NOW" --arg heartbeat "$ARM_NOW" --arg generation "$DAY_GENERATION" --arg new_goal "${BUSINESS_GOAL:-}" \
    --argjson prior_goal "$PRIOR_GOAL_JSON" \
    --argjson base "$DAY_CADENCE_MIN" --argjson maxfail "$MAX_PIPELINE_FAILURES" \
    --argjson phits "$PRIOR_HITS" \
    '{active:true, started_at:$now, last_tick_at:$heartbeat,
      cadence_base_minutes:$base, cadence_effective_minutes:$base,
      tick_count:0, digest:null, digest_streak:0,
      failure_streak:0, max_pipeline_failures:$maxfail,
      refill_halted:false, halt_reason:null, stop_requested:false,
      monitor_task_id:null, monitor_generation:$generation, paused_at:null,
      parked_until:null, limit_kind:null, park_generation:null,
      limit_resume_task_id:null, limit_resume_generation:null,
      consecutive_limit_hits:$phits,
      goal:(if $new_goal == "" then $prior_goal else $new_goal end)}') || INIT_RC=$?
  # The init object replaces the reservation. Keep the lane scope on it or the
  # next ownership check reads an empty scope and treats the lane as owning
  # every PR. The scope comes from the reservation this init just matched,
  # not from claim-time shell variables: 2D.2 runs in a later Bash call.
  # A lane whose flags name a scope refuses to publish an empty one.
  # Unscoped arms leave the object unchanged.
  if [ "$INIT_RC" -eq 0 ] && [ -n "${PM_DAY_LANE:-}" ]; then
    DAY_JSON=$(jq -c --arg lane "$PM_DAY_LANE" \
      --arg want_paths "${PM_DAY_LANE_PATHS:-}" --arg want_labels "${PM_DAY_LANE_LABELS:-}" \
      --argjson prior "$PRIOR_DAY_JSON" '
        def named($s): $s | split(",") | map(gsub("^\\s+|\\s+$"; "")) | any(length > 0);
        if ($prior.lane != $lane)
           or (($prior.scope_paths | type) != "array") or (($prior.scope_labels | type) != "array")
        then error("reservation lacks this lane scope")
        elif (named($want_paths) or named($want_labels))
             and ($prior.scope_paths | length) == 0 and ($prior.scope_labels | length) == 0
        then error("lane scope would publish empty")
        else . + {lane:$lane, scope_paths:$prior.scope_paths, scope_labels:$prior.scope_labels} end
      ' <<<"$DAY_JSON") || INIT_RC=4
  fi

  if [ "$INIT_RC" -eq 0 ]; then
    "$SESSION_STATE_SH" --cas "$DAY_STATE_PATH=$DAY_JSON" --expect "$PRIOR_DAY_JSON" \
      --expect-at '.pmm_active' "$PMM_EXPECTED" || INIT_RC=$?
  fi
fi
if [ "$INIT_RC" -eq 0 ]; then DAY_RESERVATION="$DAY_JSON"; fi
```

The preamble validates the numeric arguments as unsigned integers before jq builds the state.

**This write must succeed before anything is armed.** A changed reservation,
a newer day update, a fleet conflict, or a failed read or write stops this
attempt. Release only this invocation's unpublished reservation with
`pm_day_release_start`, if it still matches. Report the failure and stop.

Use the goal in `DAY_JSON` for the first heartbeat, and say when it was carried forward from a previous run rather than given this time — a resumed goal the user cannot see is one they cannot correct.

Then arm the `Monitor` with `timeout_ms` at the runtime maximum (1800000 where capped), `persistent: true` only if the Monitor schema lists it, and description `PM day mode`, sleep-first so the loop's own first tick is the one run inline below.

**On a capped runtime the watch expires** (Issue #2201). An expiry notice that names the exact recorded `monitor_task_id` while the recorded day generation is still `$DAY_GENERATION` is an expiry receipt (`.claude/reference/monitor-expiry.md`). Respect park, manual-resume and probe-count bounds first: a parked, stopped or ended day re-arms nothing. Otherwise re-arm this same loop with a fresh generation and publish the new task and generation by compare-and-set against the recorded pair, the receipt standing in for the exact stop of that one ID. An unbound notice is unknown liveness and takes the existing stale path.

<!-- test-anchor: pm-day-monitor-loop -->
```bash
QUIET_SH=""
for c in "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/monitor-quiet-tick.sh}" \
         "${HOME:+$HOME/.claude/scripts/monitor-quiet-tick.sh}" ".claude/scripts/monitor-quiet-tick.sh"; do
  if [[ -n "$c" && -x "$c" ]]; then QUIET_SH="$c"; break; fi
done
# Issue #2508. The first sleep of this process is only the time left until the
# next tick (DAY_CADENCE_MIN minus the age of day.last_tick_at, floored at 0).
# A re-arm after the runtime's timeout_ms cap (30 minutes) must not restart a
# full cadence the cap will kill again. Later sleeps stay the full cadence, so
# a tick that is already due cannot tight-loop before last_tick_at is recorded.
# An absent or unreadable tick keeps the full cadence (first arm).
DAY_FIRST_SLEEP=1
while true; do
  delay=$(( DAY_CADENCE_MIN * 60 ))
  if [[ "$DAY_FIRST_SLEEP" == 1 ]]; then
    DAY_FIRST_SLEEP=0
    DAY_STATE_SH=""
    for c in "${SESSION_STATE_SH:-}" \
             "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/session-state.sh}" \
             "${HOME:+$HOME/.claude/scripts/session-state.sh}" \
             ".claude/scripts/session-state.sh"; do
      if [[ -n "$c" && -x "$c" ]]; then DAY_STATE_SH="$c"; break; fi
    done
    if [[ -n "$DAY_STATE_SH" && -n "${REPO_KEY:-}" ]]; then
      tick_path="${DAY_STATE_PATH:-.repos[\"$REPO_KEY\"].day}"
      last=$("$DAY_STATE_SH" --get "$tick_path.last_tick_at" 2>/dev/null) || last=""
      if [[ "$last" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
        last_epoch=$(TZ=UTC date -j -f '%Y-%m-%dT%H:%M:%SZ' "$last" '+%s' 2>/dev/null \
          || date -u -d "$last" '+%s' 2>/dev/null || true)
        now_epoch=$(date -u +%s 2>/dev/null || true)
        if [[ "$last_epoch" =~ ^[0-9]+$ && "$now_epoch" =~ ^[0-9]+$ ]]; then
          elapsed=$(( now_epoch - last_epoch ))
          if (( elapsed < 0 )); then elapsed=0; fi
          if (( elapsed >= delay )); then delay=0; else delay=$(( delay - elapsed )); fi
        fi
      fi
    fi
  fi
  sleep "$delay" || break
  if [[ -n "$QUIET_SH" ]]; then
    quiet_rc=0
    quiet_args=(--kind pm-day --repo "$REPO_KEY" --generation "$DAY_GENERATION")
    if [ -n "${PM_DAY_LANE:-}" ]; then quiet_args+=(--lane "$PM_DAY_LANE"); fi
    "$QUIET_SH" "${quiet_args[@]}" >/dev/null 2>&1 || quiet_rc=$?
    if (( quiet_rc == 10 )); then continue; fi
  fi
  tick_line="/pm day --tick --day-generation $DAY_GENERATION --cadence ${DAY_CADENCE_MIN}m"
  if [ -n "${PM_DAY_LANE:-}" ]; then tick_line="$tick_line --lane $PM_DAY_LANE"; fi
  if [ -n "${PM_DAY_LANE_PATHS:-}" ]; then tick_line="$tick_line --lane-paths $PM_DAY_LANE_PATHS"; fi
  if [ -n "${PM_DAY_LANE_LABELS:-}" ]; then tick_line="$tick_line --lane-labels $PM_DAY_LANE_LABELS"; fi
  printf '%s\n' "$tick_line"
done
```

The first sleep is the remainder until the next tick, not a fresh full cadence (issue #2508, `.claude/reference/monitor-expiry.md`). A cadence of 30 minutes or more would otherwise expire on every re-arm and never tick.

**An unchanged tick prints nothing** (issue #2459). `monitor-quiet-tick.sh` exits `10` only when the shell-computed input digest matches the contract D5 recorded and the next streak stays inside the current cadence tier and below `stable-frozen`. It then advances `digest_streak`, `tick_count` and `last_tick_at` itself. Every other case prints the line as before: a changed digest, the tick that would widen the cadence or reach streak 9, a stale or missing contract, a park or stop, or any read/write failure.

Backoff (issue #2445): `.claude/scripts/lib/gh-rate-budget.sh --interval <seconds>` prints the seconds to sleep, the same number unless GitHub reports the allowance low; the tick may use it for the effective cadence and keeps the bare value when it prints nothing numeric (`.claude/reference/gh-rate-budget.md`).

Record the returned task ID immediately under the same active reservation.

<!-- test-anchor: pm-day-start-publish -->

```bash
pm_day_publish_start() {
  local published
  [[ -n "${MONITOR_TASK_ID:-}" && "$MONITOR_TASK_ID" != null ]] || return 4
  published=$(jq -c --arg task "$MONITOR_TASK_ID" '.monitor_task_id=$task' \
    <<< "$DAY_RESERVATION") || return 4
  "$SESSION_STATE_SH" --cas "$DAY_STATE_PATH=$published" --expect "$DAY_RESERVATION" \
    --expect-at '.pmm_active' "$PMM_EXPECTED"
}
PUBLISH_RC=0
pm_day_publish_start || PUBLISH_RC=$?
```

Check that write's exit code before entering the immediate tick. A nonzero
`PUBLISH_RC` takes the publication failure path.

- If arming failed, release only this invocation's unpublished reservation.
- If publication failed, stop only the native task returned by this attempt,
  then release only the unpublished reservation still owned by this attempt.
  Leave a replacement record untouched. Name the task ID if the stop failed.

Either way, tell the user day mode is not running: a thread that believes it armed and did not is the silent-watcher failure `scheduling-reliability.md` exists to prevent. The pipelines Step 1 already started keep running; they just have no between-turn loop.

<!-- pm-routing:begin -->
Only after successful Monitor publication, bind the immediate tick to the exact generation published by this arming invocation. Pass it into the normal D0 gate. Preserve the user invocation's receipt.

<!-- test-anchor: pm-day-arm-immediate-generation -->
```bash
TICK_GENERATION="$DAY_GENERATION"
```
<!-- pm-routing:end -->
Then **run one tick immediately** (2D.3) — the `sleep` fires first, so without this the board sits idle for a full cadence.

