---
name: babysit-pr
description: Watch a single PR on a persistent Monitor and auto-dispatch /fixpr (recoverable blockers) or /wrap (merge-ready). Reads PR state via pr-state.sh + merge-gate.sh each tick, classifies into {merged, merge-ready, conflicting, has-recoverable-blockers, required-ci-rerun, waiting-on-bots, hard-blocked}, tracks in-flight dispatches in session-state for idempotency, applies stable-state backoff, records each tick and surfaces owner-action blockers, and hard-terminates on merge/hard-blocked/N blocker ticks/user stop. Stop with /babysit-pr-stop. Invoke as `/babysit-pr <PR> [--cadence Nm] [--max-iter N] [--silent] [--auto-resolve-conflicts] [--max-conflict-rounds N]`.
triggers:
  - babysit pr
  - babysit this pr
  - watch this pr
  - keep an eye on pr
argument-hint: "<PR> [--cadence Nm] [--max-iter N] [--silent] [--auto-resolve-conflicts] [--max-conflict-rounds N]"
---

> **Human output:** Follow `.claude/reference/decision-only-output.md` over older heartbeat, timestamp, mandatory-table, startup/teardown, or report examples below. Routine checks, dispatches and automatic recovery stay silent; immediately surface owner-action blockers, safety events or exhausted recovery. Explicit status/verbose requests retain tables and reports. Preserve every machine footer, full diagnostic log, gate result and resumable state; use bounded JSON projections before targeted evidence recovery.

Watch one PR and drive it toward merge **without looping forever**. Each tick reads the PR's state through the shared scripts, classifies it, and dispatches the right skill — `/fixpr` to fix recoverable blockers, `/wrap` to merge when the gate is met — then re-arms the poll until a terminal condition fires.

`/babysit-pr` is a **thin orchestrator**: it never re-implements PR-state aggregation, the merge gate, fix logic, or the merge flow. It reads `pr-state.sh` + `merge-gate.sh`, and it dispatches `/fixpr` / `/wrap`. All code-verification, thread resolution, CI fixing, and merge-gate enforcement stay inside those skills (`fixpr/SKILL.md`, `wrap/SKILL.md`, `cr-merge-gate.md`). This skill only decides *which* to call and *when to stop*.

This is reused by `/pr-monitor-and-manage` (issue #460): that skill invokes `/babysit-pr` per discovered PR rather than re-implementing the per-PR decision tree.

## Safety boundaries (HARD STOPS — non-negotiable, `safety.md` / #450)

`/babysit-pr` is read-only plus the dispatches below. It MUST NOT:

- **Never babysit a PR you did not author (issue #733, `safety.md`).** Enrolling a PR in a watch loop is a "touch". Before the first tick, gate the target with `"$PR_AUTHORSHIP_SH" <PR>` (exit 0 = yours). Not yours / undetermined → refuse with one line naming the authorship guard, and do NOT enrol — unless the user named this specific PR in chat this session (per-PR override; say you are operating under it). `polling-state-gate.sh --ensure-session` also refuses non-author enrolment as a fail-safe (bypass only with `--allow-nonauthor` under that override).
- **Never modify branch protection** — no calls to `.../branches/.../protection`.
- **Never dismiss human-authored reviews.** Only `/fixpr`'s `dismiss-stale-bot-changes.sh` (bot allowlist, wrong `commit_id`) may dismiss, and only bot reviews.
- **Never resolve a review thread** itself — thread resolution happens only inside `/fixpr` Steps 1–4 after code-verification. `/babysit-pr` does not call `resolveReviewThread`.
- **Never bypass `/fixpr`'s code-verification step** — it dispatches the full `/fixpr` workflow, never a shortcut.
- **Never post `@coderabbitai full review`** without `cr-review-hourly.sh --check` passing first. The **only** sanctioned trigger path in this skill is the T1b pre-flight (`pr-preflight.sh`, issue #493), which gates CR on `cr-review-hourly.sh` (`--check` + atomic `--record-explicit`) automatically, never triggers Greptile, and never flips another user's draft. `/fixpr` owns any further triggers after a push.

A human `CHANGES_REQUESTED` on HEAD is `hard-blocked` → record and exit. Never auto-dismiss it.

- **Auto-resolve mode (`--auto-resolve-conflicts`) performs unattended rebases and force-pushes.** The resolver (`.claude/skills/merge-conflict/resolve_merge_conflicts.py`) only applies mechanically-simple hunks per its "when in doubt, complex" contract; any complex hunk aborts the rebase and reports the specific file + line range + reason instead of applying it. Because unattended force-pushes are a bigger authorization step than the rest of the dispatch table, this mode is **opt-in** — the default on `CONFLICTING` is a conservative stop that recommends `/merge-conflict`.

## Arguments & knobs

| Argument | Default | Meaning |
|----------|---------|---------|
| `<PR>` (required) | — | PR number to watch. Must be an open PR. |
| `--cadence Nm` | `5m` | Base poll cadence. Floor `1m` (60s) — clamp anything lower. |
| `--max-iter N` | `6` | Hard termination after N unchanged recovery or dispatch-hold ticks. Pending CI and reviews keep polling. |
| `--silent` | on | Compatibility flag: decision-only output is already the default; explicit status requests render the stored tick details. |
| `--auto-resolve-conflicts` | off | Opt-in: on `CONFLICTING`, dispatch `/fixpr` in safe-only mode (`BABYSIT_SAFE_CONFLICT_MODE=1`) to rebase and auto-resolve mechanically-simple hunks. Any complex hunk aborts the rebase and terminates with a per-hunk report. Off by default — performs unattended rebases and force-pushes. |
| ~~`--durable`~~ | removed | Accepted and ignored (issue #827). It swapped the session watcher for a `CronCreate` job to buy cross-session continuity that never existed. Issue #914 measured cron producing zero ticks; issue #924 found dynamic `/loop` unreliable too. The watcher is always a persistent `Monitor`. Why this is not re-implemented on the durable scheduler the harness *does* provide: `.claude/reference/cross-session-durability.md`. |
| `--max-conflict-rounds N` | `3` | Hard termination after N consecutive conflict rounds. Each round that enters the auto-resolve path increments `conflict_streak`, which does not reset on SHA change — only on a non-`conflicting` tick. |

Parse from `$ARGUMENTS`. The first bare integer is `<PR>`. Validate `--cadence` matches `^[0-9]+m$`; clamp `< 1m` to `1m`. Validate `--max-iter` is a positive integer. `--auto-resolve-conflicts` is a boolean flag (present = true, absent = false; stored as `AUTO_RESOLVE_CONFLICTS=true|false`). `--max-conflict-rounds N` must be a positive integer; default `3` (stored as `MAX_CONFLICT_ROUNDS`).

`--monitor-generation <token>` is runtime-only. Parse it only for an internal `--tick`; never
accept it as user configuration or copy it across a re-arm. Every Monitor arm generates a fresh
token and embeds it in its emitted command so an event already queued by a stopped Monitor cannot
act as the replacement generation.

Parse the internal fields explicitly before the ordinary argument parser consumes the remaining
flags. A direct invocation carrying `--monitor-generation` is invalid; only a Monitor-emitted tick
may present it:

```bash
BABYSIT_INTERNAL_TICK=false
[[ " $ARGUMENTS " == *" --tick "* ]] && BABYSIT_INTERNAL_TICK=true
TICK_GENERATION=""
_BABYSIT_EXPECT_GENERATION=false
for _BABYSIT_ARG in $ARGUMENTS; do
  if [[ "$_BABYSIT_EXPECT_GENERATION" == true ]]; then
    TICK_GENERATION="$_BABYSIT_ARG"
    _BABYSIT_EXPECT_GENERATION=false
    continue
  fi
  [[ "$_BABYSIT_ARG" == "--monitor-generation" ]] && _BABYSIT_EXPECT_GENERATION=true
done
if [[ "$_BABYSIT_EXPECT_GENERATION" == true ]]; then
  echo "ERROR: --monitor-generation requires a token." >&2
  exit 2
fi
if [[ "$BABYSIT_INTERNAL_TICK" != true && -n "$TICK_GENERATION" ]]; then
  echo "ERROR: --monitor-generation is runtime-only and requires --tick." >&2
  exit 2
fi
```

The ordinary parser must ignore `--tick`, `--monitor-generation`, and the generation token already
captured above. It must never reinterpret the token as the PR number or persist it as watcher
configuration.

`--durable` is still **accepted** so a saved chip payload or muscle memory does not hard-error; print one line and carry on with `Monitor`:

```text
[babysit] --durable was removed (issue #827) — it never provided cross-session continuity. Watching on Monitor.
```

## Two modes: arm vs tick

This skill runs in one of two modes, disambiguated by the internal `--tick` flag:

- **Arm mode** (`/babysit-pr <PR> …`, no `--tick`): validate, initialize `session-state.json`, arm the recurring poll, run **one** tick immediately, then end the turn.
- **Tick mode** (`/babysit-pr <PR> --tick`): the body the poll re-invokes each cycle. Runs exactly one tick of classification + dispatch + bookkeeping. **Never re-arms the monitor** except to change cadence on a backoff threshold crossing.

The persistent `Monitor` command armed in arm mode emits `/babysit-pr <PR> --tick` (plus the resolved cadence flags) once per cadence, so every emitted event enters tick mode — see A3.

---

## Resolve the shared scripts (once, both modes)

Use the standard three-candidate lookup (same pattern as `fixpr/SKILL.md`). Prefer the global install; fall back to the in-repo copy when developing the skill itself.

```bash
resolve_script() {
  # $1 = script basename; echoes the first executable path or empty
  local name="$1" candidate
  for candidate in \
    "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/$name}" \
    "${HOME:+$HOME/.claude/scripts/$name}" \
    ".claude/scripts/$name"; do
    if [[ -x "$candidate" ]]; then echo "$candidate"; return 0; fi
  done
  return 1
}

PR_STATE_SH=$(resolve_script pr-state.sh)        || { echo "ERROR: pr-state.sh not found" >&2; exit 1; }
MERGE_GATE_SH=$(resolve_script merge-gate.sh)     || { echo "ERROR: merge-gate.sh not found" >&2; exit 1; }
SESSION_STATE_SH=$(resolve_script session-state.sh) || { echo "ERROR: session-state.sh not found" >&2; exit 1; }
CR_HOURLY_SH=$(resolve_script cr-review-hourly.sh)   || true   # optional; degrade gracefully
GREPTILE_SH=$(resolve_script greptile-budget.sh)     || true   # optional; degrade gracefully
PREFLIGHT_SH=$(resolve_script pr-preflight.sh)       || true   # optional; degrade gracefully (#493)
USAGE_HORIZON_SH=$(resolve_script usage-horizon.sh)  || true   # optional; unresolved holds the `unknown` verdict (#1444)
QUIET_SH=$(resolve_script monitor-quiet-tick.sh)     || true   # optional; unresolved = every tick emits, as before (#2459)
PR_AUTHORSHIP_SH=$(resolve_script pr-authorship.sh) || { echo "ERROR: pr-authorship.sh not found (checked all three paths) — babysit authorship gate unavailable" >&2; exit 1; }
ADMIN_MERGE_SH=$(resolve_script admin-merge.sh)     || { echo "ERROR: admin-merge.sh not found (checked all three paths) — clean-BEHIND recovery unavailable" >&2; exit 1; }

to_epoch() {
  # Portable ISO-8601 UTC (e.g. 2026-07-21T17:13:05Z) -> epoch seconds.
  # Tries GNU date, then BSD/macOS date. Returns non-zero (no stdout) if both
  # fail -- callers MUST check the exit code, never assume a numeric result
  # (a silently fabricated epoch previously corrupted TTL/age math -- #634).
  local iso="$1"
  date -u -d "$iso" +%s 2>/dev/null && return 0
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$iso" +%s 2>/dev/null && return 0
  return 1
}

bump_parse_failure_counter() {
  # $1 = field name under .prs["<PR>"].babysit, $2 = limit. Echoes the new
  # count on stdout (always -- callers can log it regardless of outcome).
  # Returns 0 while still under the limit (caller keeps its safe default).
  # Returns 1 once the count reaches the limit, OR if persisting the
  # increment itself fails -- an untrackable counter can never be trusted to
  # self-heal, so a write failure is treated the same as "limit reached"
  # (#634: a bounded counter that can silently fail to persist is really an
  # unbounded one).
  local field="$1" limit="$2" raw count
  raw=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.$field" 2>/dev/null)
  [[ "$raw" =~ ^[0-9]+$ ]] || raw=0   # missing/null/corrupt -> 0, never feed raw jq output to arithmetic
  count=$(( raw + 1 ))
  echo "$count"
  "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.$field=$count" >/dev/null 2>&1 || return 1
  (( count < limit ))
}
```

**Always read/write `session-state.json` via `session-state.sh --get`/`--set`** (atomic, sibling-preserving) — never raw `jq` writes (`handoff-files.md`). State for this skill lives under `.prs["<N>"]`:

- Backoff fields reuse the **shared schema fields** `.prs["<N>"].digest` and `.prs["<N>"].digest_streak` (per `scheduling-reliability.md` / `session-state-schema.json`) so the backoff watchdog sees a consistent streak.
- Babysit-specific fields live under a nested `.prs["<N>"].babysit` object so they don't collide with phase/reviewer fields other skills write.

```jsonc
// .prs["<N>"].babysit
{
  "active": true,
  "started_at": "2026-06-25T19:00:00Z",
  "last_tick_at": "2026-06-25T19:00:00Z",   // refreshed every tick — freshness signal for A2
  "last_tick_parse_failures": 0, // consecutive A2 to_epoch() failures on last_tick_at; treated as stale (reclaimed) at BABYSIT_PARSE_FAIL_LIMIT (default 3)
  "cadence_base_minutes": 5,
  "cadence_effective_minutes": 5,
  "classification": null,     // last single-PR gate classification
  "review_wait": null,        // {head_sha, eligible_at_epoch} from the current gate
  "armed_review_deadline": 0, // epoch target in this Monitor command; 0 means regular cadence only
  "tick_count": 0,
  "blocker_streak": 0,          // consecutive blocker-state ticks (drives --max-iter)
  "max_blocker_ticks": 6,
  "silent": false,
  "stop_requested": false,      // set true by /babysit-pr-stop
  "dispatch_in_flight": null,   // {"skill":"fixpr"|"wrap","started_at":"…"} while a dispatch runs
  "dispatch_parse_failures": 0, // consecutive T0 to_epoch() failures on dispatch_in_flight.started_at; force-reclaimed at BABYSIT_PARSE_FAIL_LIMIT (default 3)
  "last_dispatch": null,        // {"skill":"…","started_at":"…","completed_at":"…","status":"…"}
  "auto_resolve_conflicts": false, // from --auto-resolve-conflicts; enables unattended rebase+force-push on simple conflicts
  "max_conflict_rounds": 3,        // from --max-conflict-rounds; hard cap on consecutive conflict rounds
  "conflict_streak": 0,            // consecutive conflict rounds entered this watcher run; does not reset on SHA change — only on a non-conflicting tick
  "horizon_status": null,          // last usage-horizon verdict seen by T1a (#1444): clear|approaching|critical|unknown. Heartbeat + cadence bookkeeping in THIS watcher's own namespace — never a park record, never read by day mode
  "horizon_held_since": null       // ISO-8601 of the first consecutive `critical` tick; null once the verdict leaves `critical`
}
```

---

## ARM MODE

Run only when invoked **without** `--tick`.

### A1. Validate the PR

```bash
PR_JSON=$(gh pr view "$PR" --json number,state,headRefOid 2>&1) || {
  echo "ERROR: PR #$PR not found or gh failed: $PR_JSON" >&2; exit 1; }
PR_PR_STATE=$(jq -r '.state' <<<"$PR_JSON")     # OPEN | MERGED | CLOSED
if [[ "$PR_PR_STATE" != "OPEN" ]]; then
  echo "PR #$PR is $PR_PR_STATE — nothing to babysit."; exit 0
fi
```

### A2. Refuse duplicate watchers (idempotent setup)

A live watcher writes `babysit.last_tick_at` every tick (T5). Treat `active == true` as a duplicate **only when the watcher is actually fresh** — otherwise a crashed/aborted session would leave `active=true` forever and brick re-arm. The freshness window is generous: `3 ×` the effective cadence, floored at the dispatch TTL (`BABYSIT_DISPATCH_TTL_MIN`, default 30m) so a long in-flight `/fixpr` never looks dead.

```bash
ALREADY=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.active"); RC=$?
if [[ "$RC" -eq 3 ]]; then ALREADY="null"; elif [[ "$RC" -ne 0 ]]; then
  echo "ERROR: session-state.sh --get failed (exit $RC) — aborting arm to avoid double-watch." >&2; exit "$RC"
fi
if [[ "$ALREADY" == "true" ]]; then
  RETAINED_TASK_ID=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.monitor_task_id" 2>/dev/null || echo "null")
  RETAINED_GENERATION=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.monitor_generation" 2>/dev/null || echo "null")
  STOP_PENDING=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.stop_requested" 2>/dev/null || echo "false")
  if [[ "$STOP_PENDING" == "true" ]]; then
    echo "ERROR: babysit-pr teardown incomplete for PR #$PR (retained Monitor task ID: $RETAINED_TASK_ID) — retry /babysit-pr-stop $PR or repair the runtime task before re-arming." >&2
    exit 1
  fi
  if [[ -z "$RETAINED_TASK_ID" || "$RETAINED_TASK_ID" == "null" ||
        -z "$RETAINED_GENERATION" || "$RETAINED_GENERATION" == "null" ]]; then
    "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.stop_requested=true" >/dev/null 2>&1 || true
    echo "ERROR: active babysit-pr watcher for PR #$PR lacks a complete Monitor identity (task ID + generation) — refusing blind stale reclaim; inspect the runtime task and repair teardown before re-arming." >&2
    exit 1
  fi
  LAST_TICK=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.last_tick_at" 2>/dev/null || echo "")
  EFF_MIN=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.cadence_effective_minutes" 2>/dev/null || echo 5)
  [[ "$EFF_MIN" =~ ^[0-9]+$ ]] || EFF_MIN=5
  FRESH_MIN=$(( EFF_MIN * 3 )); (( FRESH_MIN < ${BABYSIT_DISPATCH_TTL_MIN:-30} )) && FRESH_MIN=${BABYSIT_DISPATCH_TTL_MIN:-30}
  PARSE_FAIL_LIMIT="${BABYSIT_PARSE_FAIL_LIMIT:-3}"
  AGE_MIN=999999
  if [[ -n "$LAST_TICK" && "$LAST_TICK" != "null" ]]; then
    if LAST_TICK_EPOCH=$(to_epoch "$LAST_TICK"); then
      AGE_MIN=$(( ( $(date -u +%s) - LAST_TICK_EPOCH ) / 60 ))
      "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.last_tick_parse_failures=0" >/dev/null 2>&1 || true
    else
      if A2_FAIL_COUNT=$(bump_parse_failure_counter last_tick_parse_failures "$PARSE_FAIL_LIMIT"); then
        echo "WARNING: could not parse babysit.last_tick_at ('$LAST_TICK') as epoch on this platform's date (failure ${A2_FAIL_COUNT}/${PARSE_FAIL_LIMIT}) — treating watcher as fresh (safe default) instead of reclaiming it blind. If this persists, run /babysit-pr-stop $PR." >&2
        AGE_MIN=0
      else
        echo "WARNING: babysit.last_tick_at ('$LAST_TICK') failed to parse ${A2_FAIL_COUNT} arm attempts in a row, or the failure counter itself could not be persisted — treating watcher slot as corrupted and reclaiming it rather than blocking re-arm forever." >&2
        # AGE_MIN stays at its 999999 default above -> falls through to the stale/reclaim path below.
      fi
    fi
  fi
  if (( AGE_MIN < FRESH_MIN )); then
    echo "Already babysitting PR #$PR (last tick ${AGE_MIN}m ago) — not arming a second watcher. Use /babysit-pr-stop $PR to stop."
    exit 0
  fi
  echo "[babysit] stale watcher for PR #$PR (last tick ${AGE_MIN}m ago ≥ ${FRESH_MIN}m) — reclaiming and re-arming."
  "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.stop_requested=true" || {
    echo "ERROR: could not publish the stale-watch teardown guard — leaving the recorded Monitor untouched." >&2; exit 1; }
fi
```

Before A3, a stale reclaim **must stop the exact `$RETAINED_TASK_ID` with `TaskStop`**. If that
stop fails, retain `active=true`, the exact task ID+generation pair, and `stop_requested=true`;
report incomplete teardown and abort. Only after exact `TaskStop` succeeds may A3 replace the
babysit object and arm one new Monitor. Never infer that a silent Monitor died, and never arm beside
it.

Execute that teardown before the A3 initialization block. Call `TaskStop` with
`task_id="$RETAINED_TASK_ID"`, then bind its tool result to `TASK_STOP_SUCCEEDED`; do not simulate a
successful stop from silence or age:

```bash
if [[ "$ALREADY" == "true" ]]; then
  # TaskStop tool call: task_id="$RETAINED_TASK_ID"
  # Set TASK_STOP_SUCCEEDED=true only when that exact tool call succeeds.
  if [[ "${TASK_STOP_SUCCEEDED:-false}" != "true" ]]; then
    echo "ERROR: stale babysit watcher teardown failed for PR #$PR (Monitor task $RETAINED_TASK_ID, generation $RETAINED_GENERATION) — retaining the complete identity and stop_requested=true; not re-arming." >&2
    exit 1
  fi
fi
```

After success, leave `stop_requested=true` and the old identity pair recorded until A3 replaces the
whole babysit object atomically. That keeps any already-queued old-generation event inert during
the stop-to-publication gap.

### A3. Initialize state and arm the poll

Write the babysit object (one atomic `--set` batch), seeding backoff fields to a neutral start:

```bash
NOW=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
"$SESSION_STATE_SH" \
  --set ".prs[\"$PR\"].babysit={\"active\":true,\"started_at\":\"$NOW\",\"last_tick_at\":\"$NOW\",\"last_tick_parse_failures\":0,\"cadence_base_minutes\":$BASE_MIN,\"cadence_effective_minutes\":$BASE_MIN,\"tick_count\":0,\"blocker_streak\":0,\"max_blocker_ticks\":$MAX_ITER,\"silent\":$SILENT,\"stop_requested\":false,\"cadence_transition\":false,\"monitor_task_id\":null,\"monitor_generation\":null,\"dispatch_in_flight\":null,\"dispatch_parse_failures\":0,\"last_dispatch\":null,\"auto_resolve_conflicts\":$AUTO_RESOLVE_CONFLICTS,\"max_conflict_rounds\":$MAX_CONFLICT_ROUNDS,\"conflict_streak\":0}" \
  --set ".prs[\"$PR\"].digest_streak=0"
```

Generate a fresh non-secret token with `MONITOR_GENERATION="$(date -u +%Y%m%dT%H%M%SZ)-$$-${RANDOM:-0}"`.
Arm a persistent `Monitor` with description `babysit PR #<PR>` and the loop below. Bind the
validated PR number, generation and numeric cadence in the Monitor command as `PR`,
`MONITOR_GENERATION` and `MONITOR_CADENCE` (initially `$BASE_MIN`). Set
`MONITOR_REVIEW_DEADLINE=0` on first arm. T5 uses the same loop for replacements.

<!-- test-anchor: babysit-pr-monitor-loop -->

```bash
RATE_SH=""
for c in "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/lib/gh-rate-budget.sh}" \
         "${HOME:+$HOME/.claude/scripts/lib/gh-rate-budget.sh}" ".claude/scripts/lib/gh-rate-budget.sh"; do
  if [[ -n "$c" && -x "$c" ]]; then RATE_SH="$c"; break; fi
done
QUIET_SH=""
for c in "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/monitor-quiet-tick.sh}" \
         "${HOME:+$HOME/.claude/scripts/monitor-quiet-tick.sh}" ".claude/scripts/monitor-quiet-tick.sh"; do
  if [[ -n "$c" && -x "$c" ]]; then QUIET_SH="$c"; break; fi
done
while true; do
  deadline_tick=false
  delay=$(( MONITOR_CADENCE * 60 ))
  if [[ -n "$RATE_SH" ]]; then
    # Low GitHub allowance (REST or GraphQL, as GitHub reports it) stretches the wait; any
    # failure or non-numeric answer keeps the normal cadence (issue #2445).
    wide=$("$RATE_SH" --interval "$delay" || true)
    case "$wide" in ''|*[!0-9]*) ;; *) delay="$wide" ;; esac
  fi
  if (( MONITOR_REVIEW_DEADLINE > 0 )); then
    now=$(date +%s) || exit 1
    if (( MONITOR_REVIEW_DEADLINE <= now + delay )); then
      delay=$(( MONITOR_REVIEW_DEADLINE - now ))
      if (( delay < 0 )); then delay=0; fi
      MONITOR_REVIEW_DEADLINE=0
      deadline_tick=true
    fi
  fi
  sleep "$delay" || break
  # Quiet unchanged tick (issue #2459): exit 10 means the digest is unchanged and no
  # threshold is crossed; the helper advanced the counters, so print nothing. Any other
  # exit, a missing helper, or the review-deadline tick prints the line as before. The
  # deadline tick disarms the contract first, so no later tick goes quiet while it is handled.
  if [[ -n "$QUIET_SH" && "$deadline_tick" != true ]]; then
    quiet_rc=0
    "$QUIET_SH" --kind babysit --pr "$PR" --generation "$MONITOR_GENERATION" >/dev/null 2>&1 || quiet_rc=$?
    if (( quiet_rc == 10 )); then continue; fi
  elif [[ -n "$QUIET_SH" ]]; then
    "$QUIET_SH" --disarm --kind babysit --pr "$PR" >/dev/null 2>&1 || true
  fi
  printf '%s\n' "/babysit-pr $PR --tick --monitor-generation $MONITOR_GENERATION --cadence ${MONITOR_CADENCE}m"
done
```

Each stdout line becomes an out-of-turn chat event. `sleep` comes first because arm mode runs one
tick immediately. **An unchanged tick prints nothing** (issue #2459): `monitor-quiet-tick.sh`
recomputes the input digest in the shell and, only against the contract the last model tick
recorded (T6a), advances `digest_streak`, `blocker_streak`, `tick_count` and `last_tick_at`
itself. The tick that would widen the cadence, reach `stable-frozen` or reach `--max-iter` is
always emitted, with the counter left for the model, so backoff and termination fire on the same
tick as before; a missing contract, a changed digest or any read/write failure emits too. The
review-deadline tick skips the gate and runs `--disarm` before printing, so no later tick goes
quiet while that one is being handled. Pass `timeout_ms` at the runtime maximum (1800000 where capped) and `persistent: true` only if the Monitor schema lists it — on a capped runtime the watch expires and is re-armed by **EXPIRY MODE** below. Capture the returned task ID, and persist it as
`.prs["$PR"].babysit.monitor_task_id`. The watcher stays session-scoped by design — one that
outlived its session would be auto-dispatching `/wrap` merges into an empty room.

**Never substitute either `/loop` mode or `CronCreate`.** Issue #914 measured listed cron jobs
producing zero ticks across an 11-minute idle window; issue #924 recorded two dynamic `/loop`
watchers stopping until a manual turn. `Monitor` is the only recurring primitive with positive
out-of-turn liveness evidence.

**Arming is not ticking.** A watcher can be `active` in state, listed by the runtime, and silent — that is Pattern 7 in `.claude/reference/scheduling-failure-modes.md`, first observed on this very skill (PR #908, where all six ticks were driven by hand). Two things now catch it: `babysit-tick-watchdog.sh` warns once `last_tick_at` exceeds 2 × the effective cadence, and the pre-exit checklist asks for liveness rather than presence.

**The silence ceiling is a backstop, not this watcher's cadence.** `bgwork-ceiling.sh` trips on a silence budget far wider than any poll interval, so a run where the ceiling is producing the only ticks is a **broken poll**, not a working watch — in #908 it surfaced each stall roughly 18 minutes late, after the branch had gone `BEHIND` twice. If ticks are only appearing alongside ceiling breaches, stop and re-arm rather than riding the backstop.

**Roll back if arming fails.** The `--set` above already published `active=true` with a fresh `last_tick_at`, so a failed arm leaves a watcher that A2 reads as *live* for the whole freshness window (30m by default) while nothing is ticking — re-arm is blocked precisely when it is needed. A Monitor call that errors or returns no task ID is a failed arm. Treat init+arm as one transaction:

```bash
if [[ -z "${MONITOR_TASK_ID:-}" || "$MONITOR_TASK_ID" == "null" ]]; then
  "$SESSION_STATE_SH" \
    --set ".prs[\"$PR\"].babysit.active=false" \
    --set ".prs[\"$PR\"].babysit.last_tick_at=null" \
    --set ".prs[\"$PR\"].babysit.monitor_task_id=null" \
    --set ".prs[\"$PR\"].babysit.monitor_generation=null"
  echo "ERROR: could not arm the Monitor for PR #$PR — watcher state rolled back, re-run /babysit-pr $PR." >&2
  exit 1
fi
"$SESSION_STATE_SH" \
  --set ".prs[\"$PR\"].babysit.monitor_task_id=$MONITOR_TASK_ID" \
  --set ".prs[\"$PR\"].babysit.monitor_generation=\"$MONITOR_GENERATION\""
```

If that task-ID publication fails, do not continue to the immediate tick: the Monitor is live but
not discoverable from durable state. Call `TaskStop` for the exact returned `$MONITOR_TASK_ID`. If
that rollback stop succeeds, reopen A2 with this atomic rollback:

```bash
"$SESSION_STATE_SH" \
  --set ".prs[\"$PR\"].babysit.active=false" \
  --set ".prs[\"$PR\"].babysit.last_tick_at=null" \
  --set ".prs[\"$PR\"].babysit.monitor_task_id=null" \
  --set ".prs[\"$PR\"].babysit.monitor_generation=null"
```

If rollback `TaskStop` fails, retain `active=true`, best-effort set `stop_requested=true` and publish
the exact task ID plus generation so A2 refuses a later re-arm independent of tick age. Report both
identifiers and exit non-zero. Do not claim that the watcher was cleaned up.

Then **run one tick immediately** (fall through to TICK MODE below) so the user gets instant feedback, and emit the initial heartbeat. Per the `scheduling-reliability.md` **pre-exit checklist**, before ending the arm turn confirm: (1) the Monitor task is active, (2) a timestamped heartbeat was sent, (3) state was recorded.

---

## TICK MODE

Run on every poll cycle (and once at the end of arm mode). One tick = classify → maybe dispatch → bookkeep → check termination → maybe re-arm → heartbeat.

### T0. Stop / terminal short-circuit (check FIRST)

<!-- test-anchor: babysit-pr-t0-owner-gate -->

```bash
T0_SNAPSHOT=$("$SESSION_STATE_SH" --get-json ".prs[\"$PR\"].babysit") || {
  echo 'ERROR: watcher state unreadable at tick entry; stopping no task.' >&2; exit 1; }
if ! printf '%s' "$T0_SNAPSHOT" | jq -e '
  . == null or (type == "object" and (.active | type == "boolean")
  and (.stop_requested == null or (.stop_requested | type == "boolean"))
  and (.cadence_transition == null or (.cadence_transition | type == "boolean"))
  and (.monitor_generation == null or (.monitor_generation | type == "string" and length > 0)))' >/dev/null; then
  echo 'ERROR: malformed watcher at tick entry; stopping no task.' >&2; exit 1
fi
RECORDED_GENERATION=$(printf '%s' "$T0_SNAPSHOT" | jq -r '.monitor_generation // "null"')
if [[ "$BABYSIT_INTERNAL_TICK" == true ]]; then
  GATE_GENERATION="${TICK_GENERATION:-}"
  if [[ -z "$GATE_GENERATION" || "$GATE_GENERATION" == null || "$TICK_GENERATION" != "$RECORDED_GENERATION" ]]; then
    echo 'TICK_GATE=lost'
    exit 0
  fi
else
  GATE_GENERATION="${MONITOR_GENERATION:-}"
  if [[ -z "$GATE_GENERATION" || "$GATE_GENERATION" == null || "$GATE_GENERATION" != "$RECORDED_GENERATION" ]]; then
    echo 'TICK_GATE=lost'
    exit 0
  fi
fi
if [[ $(printf '%s' "$T0_SNAPSHOT" | jq -r '.cadence_transition == true') == true ]]; then
  # The transition owner stops its captured old task. This is NOT a user stop.
  echo 'TICK_GATE=cadence-transition'
  exit 0
fi
STOP=$(printf '%s' "$T0_SNAPSHOT" | jq -r '.stop_requested == true')
ACTIVE=$(printf '%s' "$T0_SNAPSHOT" | jq -r '.active == true')
if [[ "$STOP" == true || "$ACTIVE" != true ]]; then
  echo 'TICK_GATE=user-stop'
  exit 0
fi
echo 'TICK_GATE=continue'

```

Only `TICK_GATE=continue` proceeds. `user-stop` enters T-END under the same
authorizing generation. `lost` and `cadence-transition` end this tick quietly;
never reinterpret a cadence guard as an instruction to stop a freshly read task.

If `dispatch_in_flight` is set, decide whether it is **still running** or **stale** using an explicit TTL (`BABYSIT_DISPATCH_TTL_MIN`, default `30` — comfortably longer than `/fixpr`'s 20-min wait cap plus `/wrap` recovery, so a live dispatch is never mistaken for stale).

A `started_at` that fails to parse on **both** GNU and BSD `date` (see `to_epoch()` above) is treated as still-running for that tick — the safe direction, since this check runs every tick unattended and wrongly reclaiming a live dispatch causes a duplicate `/fixpr`/`/wrap` run. But "safe for one tick" must not mean "stuck forever" if the value is genuinely corrupted (not just a transient hiccup): `dispatch_parse_failures` counts consecutive parse failures for the current `dispatch_in_flight`, and once it reaches `BABYSIT_PARSE_FAIL_LIMIT` (default `3`) the entry is force-reclaimed as corrupted rather than left blocking indefinitely:

```bash
TTL_MIN="${BABYSIT_DISPATCH_TTL_MIN:-30}"
PARSE_FAIL_LIMIT="${BABYSIT_PARSE_FAIL_LIMIT:-3}"
IN_FLIGHT=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.dispatch_in_flight" 2>/dev/null || echo "null")
DISPATCH_BLOCKING=0
if [[ "$IN_FLIGHT" != "null" && -n "$IN_FLIGHT" ]]; then
  STARTED=$(jq -r '.started_at // empty' <<<"$IN_FLIGHT")
  RECLAIM_REASON=""
  if STARTED_EPOCH=$(to_epoch "$STARTED"); then
    AGE_MIN=$(( ( $(date -u +%s) - STARTED_EPOCH ) / 60 ))
    "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.dispatch_parse_failures=0" >/dev/null 2>&1 || true
    (( AGE_MIN >= TTL_MIN )) && RECLAIM_REASON="stale (age ${AGE_MIN}m >= ${TTL_MIN}m TTL)"
  else
    if FAIL_COUNT=$(bump_parse_failure_counter dispatch_parse_failures "$PARSE_FAIL_LIMIT"); then
      echo "WARNING: could not parse dispatch_in_flight.started_at ('$STARTED') as epoch on this platform's date (failure ${FAIL_COUNT}/${PARSE_FAIL_LIMIT}) — treating dispatch as still in-flight this tick. If this persists, run /babysit-pr-stop $PR." >&2
    else
      echo "WARNING: dispatch_in_flight.started_at ('$STARTED') failed to parse ${FAIL_COUNT} ticks in a row, or the failure counter itself could not be persisted — treating as corrupted and force-reclaiming rather than blocking forever." >&2
      RECLAIM_REASON="corrupted (unparseable started_at, parse-failure counter reached ${PARSE_FAIL_LIMIT} or could not be persisted)"
    fi
  fi
  if [[ -n "$RECLAIM_REASON" ]]; then
    # Stale (TTL exceeded) or corrupted (parse-fail limit exceeded): reclaim so it never blocks forever.
    "$SESSION_STATE_SH" \
      --set ".prs[\"$PR\"].babysit.last_dispatch=$(jq -c '. + {completed_at: (now|todate), status: "stale-reclaimed"}' <<<"$IN_FLIGHT")" \
      --set ".prs[\"$PR\"].babysit.dispatch_in_flight=null" \
      --set ".prs[\"$PR\"].babysit.dispatch_parse_failures=0"
    echo "[babysit] reclaimed $RECLAIM_REASON dispatch — proceeding"
  else
    DISPATCH_BLOCKING=1            # a prior tick's /fixpr or /wrap is genuinely still running (or unparseable, within grace)
  fi
fi
```

If `DISPATCH_BLOCKING == 1`, **skip this tick's dispatch** (idempotency — see T4): emit a "dispatch in progress" heartbeat and finish the tick without classifying-and-dispatching on top of the running dispatch. Otherwise continue normally (a stale or corrupted in-flight has been reclaimed above).

### T1. Read PR state (the two shared scripts — never re-implement)

```bash
# Authoritative merge-readiness + blocker breakdown.
GATE_JSON=$("$MERGE_GATE_SH" "$PR"); GATE_EXIT=$?
```

**Fail closed before classifying** — `merge-gate.sh` exit codes are: `0` met (valid JSON), `1` not-met (valid JSON), `2` usage error, `3` PR not found/closed/merged, `4` gh/jq error. Only `0`/`1` produce real gate JSON. Do **not** let a transient tooling failure (`2`/`4`) or a bad `gh pr view` fall through into the jq parsing below — that would manufacture a bogus classification or dispatch:

```bash
case "$GATE_EXIT" in
  0|1) ;;                                  # valid gate JSON — proceed to classify
  3)  # PR not found / closed / merged — let T3's terminal handling decide (merged vs closed)
      PR_NOW=$(gh pr view "$PR" --json state --jq '{state}' 2>/dev/null || echo '{}')
      # fall through to T3 with GATE_JSON unused; T3 row 1/2 classify merged/closed
      SKIP_STATE_READ=1 ;;
  *)  # exit 2/4/other — tooling/transient error. Heartbeat + skip this tick (no classify, no dispatch).
      TS=$(TZ='America/New_York' date +'%a %b %-d %I:%M %p ET')
      echo "[$TS] #$PR tick: merge-gate.sh failed (exit $GATE_EXIT) — skipping classification this tick, retrying next cadence."
      # update last_tick_at so A2 freshness still reflects a live watcher, then end the tick
      "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.last_tick_at=$(date -u +'%Y-%m-%dT%H:%M:%SZ')" 2>/dev/null || true
      return 0 2>/dev/null || exit 0 ;;
esac
```

When `SKIP_STATE_READ` is unset, fetch the full state bundle (findings/threads/CI/SHA). Guard `gh pr view` and `pr-state.sh` the same way — a non-zero exit means skip the tick, never classify on empty data:

```bash
if [[ -z "${SKIP_STATE_READ:-}" ]]; then
  PR_CREATED=$(gh pr view "$PR" --json createdAt --jq '.createdAt') || {
    echo "[babysit] gh pr view failed — skipping tick, retry next cadence." >&2; exit 0; }
  BUNDLE=$("$PR_STATE_SH" --pr "$PR" --since "$PR_CREATED") || {
    echo "[babysit] pr-state.sh failed — skipping tick, retry next cadence." >&2; exit 0; }
fi
```

### T1a. Usage-horizon consult (read-only — issue #1444)

Runs on the state read and **before T1b's pre-flight**, which is the earliest point anything on this tick can start new work: `pr-preflight.sh` flips a draft ready and engages four reviewers, so a verdict read after it would already have spent the runway it exists to protect. Everything downstream — T2's rate-cap snapshot, T3's classification, T4's dispatch — then runs with the verdict already in hand.

**Run `subagent-thread-limit-park.md` §7.1's gate block, then §8.1's posture block** — resolve that document through the same three-candidate order as the scripts above and run the blocks it holds; do not re-derive either branch here. Feed §7.1 the counter the **harness** printed into this turn's context (`<total_tokens>N tokens left</total_tokens>`) and nothing else — never a figure from the transcript, this watcher's own accounting, or an earlier tick. An absent counter is `unknown`, and an unresolved `USAGE_HORIZON_SH` is `unknown` too. `unknown` is never `clear`.

| `HORIZON_STATUS` | T4 dispatch | T5 cadence | State written |
|------------------|-------------|------------|---------------|
| `clear` | normal | normal tiers | `horizon_status`, `horizon_held_since=null` |
| `approaching` | new `/fixpr` **suppressed**; `/wrap` on a `merge-ready` PR still dispatches | normal tiers | `horizon_status`, `horizon_held_since=null` |
| `unknown` | same as `approaching` | normal tiers | `horizon_status` only — **never parks, never widens** |
| `critical` | **all dispatch suppressed** | held at the horizon cadence (T5) | `horizon_status`, `horizon_held_since` |

**Why `/wrap` survives `approaching` and `unknown`.** A merge-ready PR is finishing work, not starting it (`subagent-thread-limit-park.md` §7.2, §8.1); refusing to land it would hold the PR — and this watcher — open across the whole window. `/fixpr` starts a new round of bot reviews and CI, which is exactly the new work those verdicts stop. `critical` stops both because the watcher itself is standing down.

**In-flight dispatch is never orphaned.** `dispatch_in_flight` idempotency in T4 is untouched by any verdict: a `/fixpr` or `/wrap` already running keeps running and is still reconciled by T0 on the next tick. This step suppresses *new* dispatch and nothing else.

**This watcher claims no park (§8).** It watches one PR it did not launch. Everything it writes stays under `.prs["<PR>"].babysit.*`; it never runs `session-state.sh --cas` on `limit_cause` and never `--set` anything under `.repos["<key>"].day.*`, on any verdict. `WATCH_PARK_SEEN` from §8.1 is a read-only probe used only for the heartbeat's wording.

### T1b. Pre-flight — draft→ready + four-reviewer trigger (issue #493)

**Run after the gate-exit check (which sets `SKIP_STATE_READ`), then re-fetch `GATE_JSON` and `BUNDLE` so that T1c field extraction and T3 classification operate on post-trigger snapshots.** A reviewer just engaged by pre-flight is not misclassified as "missing" and does not cause a spurious `/fixpr` dispatch on the same tick.

Run the shared `pr-preflight.sh` so a draft PR you own is flipped ready and all three conditionally-triggered reviewers (CodeAnt, CodeRabbit, Cursor) are engaged on the current SHA before T2/T3 decide anything. This is the **same** script `/fixpr` Step 0c and `/pr-monitor-and-manage` use — `/babysit-pr` never re-implements the draft flip or trigger logic. Since #576 "engaged on the current SHA" is enforced rather than assumed: a reviewer whose only artifact is on a superseded commit is re-triggered, so a PR does not sit in `waiting-on-bots` relying on each bot's own auto-review-on-push. It is idempotent (a PR whose reviewers are all fresh on HEAD is a no-op), rate-cap safe (skips only `@coderabbitai full review` when `cr-review-hourly.sh` reports the cap hit, posting the others), never flips another user's draft, and never triggers Greptile.

Run **only** on a valid state read (skip when `SKIP_STATE_READ=1` — a gone/merged/closed PR needs no pre-flight):

**Horizon gate (issue #1444).** With `WATCH_LAUNCH_OK=false` (T1a verdict `approaching`, `unknown`, or `critical`) the pre-flight is **skipped whole**, draft flip included. Engaging four reviewers starts a fresh round of bot reviews and CI — the same new work T4 suppresses `/fixpr` for, and the reason T1a has to be read before this step rather than after it. Nothing is lost by the skip: pre-flight is idempotent, so the first `clear` tick runs it in full, and a `merge-ready` PR needs no trigger to be `/wrap`ped under `approaching`. Say so on the heartbeat (T7) rather than letting a silently-skipped pre-flight look like a PR whose reviewers were already fresh.

```bash
PREFLIGHT_SUMMARY_JSON=""
if [[ "${WATCH_LAUNCH_OK:-true}" != "true" ]]; then
  echo "[babysit] pre-flight held (horizon ${HORIZON_STATUS:-unknown}) — no draft flip, no reviewer triggers this tick"
elif [[ -z "${SKIP_STATE_READ:-}" && -n "$PREFLIGHT_SH" ]]; then
  PREFLIGHT_OUT=$("$PREFLIGHT_SH" "$PR") || echo "[babysit] pr-preflight.sh exited non-zero (exit $?) — continuing tick" >&2
  echo "$PREFLIGHT_OUT"   # its timestamped action lines double as part of this tick's heartbeat
  PREFLIGHT_SUMMARY_JSON=$(sed -n 's/^PREFLIGHT_SUMMARY: //p' <<<"$PREFLIGHT_OUT")
elif [[ -z "$PREFLIGHT_SH" && -z "${SKIP_STATE_READ:-}" ]]; then
  echo "[babysit] pr-preflight.sh not found — skipping draft/reviewer pre-flight this tick"
fi
```

Re-fetch `GATE_JSON` and `BUNDLE` after pre-flight so that any reviewer or draft-state change made by pre-flight is captured before T3 classifies. Guard the same way as T1 — skip the tick on tooling error. The quiet-tick digest (issue #2459) is taken first, before the reads this tick classifies on. An event that lands later is then outside it, and the next Monitor tick emits for it instead of staying quiet. An empty digest only costs quietness (T6a):

```bash
TICK_START_DIGEST=""
if [[ -z "${SKIP_STATE_READ:-}" ]]; then
  if [[ -n "${QUIET_SH:-}" ]]; then
    TICK_START_DIGEST=$("$QUIET_SH" --print-digest --kind babysit --pr "$PR" 2>/dev/null) || TICK_START_DIGEST=""
  fi
  GATE_JSON=$("$MERGE_GATE_SH" "$PR"); GATE_EXIT=$?
  if [[ "$GATE_EXIT" != "0" && "$GATE_EXIT" != "1" ]]; then
    TS=$(TZ='America/New_York' date +'%a %b %-d %I:%M %p ET')
    echo "[$TS] #$PR tick: merge-gate.sh post-preflight re-fetch failed (exit $GATE_EXIT) — skipping classification this tick."
    "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.last_tick_at=$(date -u +'%Y-%m-%dT%H:%M:%SZ')" 2>/dev/null || true
    return 0 2>/dev/null || exit 0
  fi
  PR_CREATED=$(gh pr view "$PR" --json createdAt --jq '.createdAt') || {
    echo "[babysit] gh pr view failed (post-preflight re-fetch) — skipping tick, retry next cadence." >&2; exit 0; }
  BUNDLE=$("$PR_STATE_SH" --pr "$PR" --since "$PR_CREATED") || {
    echo "[babysit] pr-state.sh failed (post-preflight re-fetch) — skipping tick, retry next cadence." >&2; exit 0; }
fi
```

### T1c. Extract fields from post-preflight snapshots

Pull the fields the classifier needs (only when `GATE_EXIT` was `0`/`1` and the bundle was read). These snapshots were taken after pre-flight ran, so they reflect the post-trigger bot state:

```bash
HEAD_SHA=$(jq -r '.head_sha // ""'                 <<<"$GATE_JSON")
GATE_MET=$(jq -r '.met'                            <<<"$GATE_JSON")
HUMAN_CR=$(jq -r '.human_changes_requested | length' <<<"$GATE_JSON")
MERGE_STATE=$(jq -r '.merge_state // ""'           <<<"$GATE_JSON")
MERGEABLE=$(jq -r '.mergeable // ""'               <<<"$GATE_JSON")
CI_FAILING=$(jq -r '.ci_status.failing // 0'       <<<"$GATE_JSON")
CI_INCOMPLETE=$(jq -r '.ci_status.in_progress // 0' <<<"$GATE_JSON")
STALE_BOT_CR=$(jq -r '.stale_bot_changes_requested_count // 0' <<<"$GATE_JSON")
MISSING=$(jq -r '.missing | join(" | ")'           <<<"$GATE_JSON")
NRO_WINDOW_RUNNING=$(jq -r '.no_review_override.reason == "window_running"' <<<"$GATE_JSON")
CANCELLED_RETRY=$(jq -r '(.required_contexts.cancelled_retry // null) != null' <<<"$GATE_JSON")
# Sorted blocking CI conclusions — the `ci_blocking_conclusions_sorted` field of
# the T5 digest tuple. merge-gate.sh exposes blocking runs as .ci_status.blocking[].
CI_BLOCKING_SORTED=$(jq -r '[.ci_status.blocking[].conclusion] | sort | join(",")' <<<"$GATE_JSON")

UNRESOLVED=$(jq -r '.threads.unresolved_count'      < "$BUNDLE")
NEW_FINDINGS=$(jq -r '.new_since_baseline.finding_count // 0' < "$BUNDLE")
CR_STATE=$(jq -r '.bot_statuses.CodeRabbit.state // "none"'   < "$BUNDLE")
GREP_STATE=$(jq -r '.bot_statuses.Greptile.state // "none"'   < "$BUNDLE")
# BugBot reports via check-run, not commit status; derive a coarse state.
BUGBOT_STATE=$(jq -r '[.check_runs.all[] | select((.name//""|ascii_downcase)|contains("cursor") or contains("bugbot"))] | (if length==0 then "none" elif any(.[]; .status!="completed") then "pending" else "done" end)' < "$BUNDLE" 2>/dev/null || echo "none")
```

(When `SKIP_STATE_READ=1` was set above — gate exit `3` — skip straight to T3's terminal handling, which classifies `merged` vs `closed-unmerged` from `PR_NOW`.)

Record the draft→ready action and any triggered reviewers in the T7 heartbeat / final summary from `$PREFLIGHT_SUMMARY_JSON`.

### T2. Rate-cap snapshot (MUST run before classification)

`/babysit-pr` never posts review triggers itself — `/fixpr` owns triggers and their caps. But the **classifier (T3) must already know** the budget state, so this snapshot runs **first**: it decides whether "missing fresh bot review" is a recoverable gap (a reviewer can still be triggered) or a `hard-blocked` budget-exhaustion (no path to the gate this window).

```bash
CR_BUDGET_OK=1; GREP_BUDGET_OK=1
if [[ -n "$CR_HOURLY_SH" ]]; then "$CR_HOURLY_SH" --check >/dev/null 2>&1 || CR_BUDGET_OK=0; fi
if [[ -n "$GREPTILE_SH" ]]; then "$GREPTILE_SH" --check >/dev/null 2>&1 || GREP_BUDGET_OK=0; fi
```

- **CodeRabbit:** `cr-review-hourly.sh --check` exit `1` ⇒ `CR_BUDGET_OK=0` (hourly budget exhausted). `/babysit-pr` only consults `--check`, never consumes — `/fixpr`'s own `--record-explicit` enforces the ≤2/PR/hour cap atomically when it actually posts `@coderabbitai full review`.
- **Greptile:** `greptile-budget.sh --check` exit `1` ⇒ `GREP_BUDGET_OK=0` (daily budget exhausted).
- **BugBot (`@cursor review`):** per-seat and **spend-metered** (#1199) — never posted without the owner's explicit approval in chat (issue #1897) — recorded as a grant, spent only by `paid-review-grant.sh --trigger` (#1898) — so never gate the classifier on it.

The classifier treats exhausted review budgets as a hard block only when no review is already running on this HEAD and the no-review window is closed. Keep waiting on a CodeAnt run identified by the current gate, or a pending review check from a known publisher on this HEAD.

<!-- test-anchor: babysit-pr-t2-review-budget -->

```bash
ACTIVE_REVIEW_PENDING=$(jq -ncr --arg head "$HEAD_SHA" --argjson gate "$GATE_JSON" --slurpfile bundle "$BUNDLE" '
  $gate.review_evidence.reviewers["codeant-ai[bot]"] as $ca
  | (($ca.run_started_at // "") != "" and $ca.run_done == false)
    or ($bundle[0] as $current
        | $current.pr.head_sha == $head
        and any($current.check_runs.all[]?;
          ((.app.slug // "") | IN("codeant-ai", "codeant", "coderabbitai", "coderabbit",
                                  "cursor", "cursor-com", "greptile-apps", "greptile"))
          and .status != "completed"))') || exit 1
REVIEW_BUDGET_BLOCKED=false
if [[ "$CR_BUDGET_OK" == 0 && "$GREP_BUDGET_OK" == 0 &&
      "$NRO_WINDOW_RUNNING" != true && "$ACTIVE_REVIEW_PENDING" != true ]]; then
  REVIEW_BUDGET_BLOCKED=true
fi
```

### T3. Classify (first match wins, in this order)

Re-fetch the authoritative open/merged state once:

```bash
PR_NOW=$(gh pr view "$PR" --json state --jq '{state}')
PR_STATE_NOW=$(jq -r '.state' <<<"$PR_NOW")
PR_MERGED=$(jq -r '(.state == "MERGED")' <<<"$PR_NOW")
```

| # | Class | Condition | Action |
|---|-------|-----------|--------|
| 1 | `merged` | `PR_MERGED == true` (or gate exit 3 because merged) | **Exit** — terminal success. |
| 2 | `hard-blocked` | `HUMAN_CR > 0` (human `CHANGES_REQUESTED` on HEAD), **or** PR `CLOSED` unmerged, **or** the only gap is a fresh review and `REVIEW_BUDGET_BLOCKED == true` (T2), **or** a Greptile P0 needing design input persists | **Record blocker, exit.** Never auto-dismiss. |
| 3 | `merge-ready` | `GATE_MET == true` (gate exit 0) | **Dispatch `/wrap`** (T4). |
| 4 | `conflicting` | `MERGEABLE == CONFLICTING` (checked before other recoverable signals; first-match priority) | See T4 `conflicting` dispatch — branches on `--auto-resolve-conflicts` flag and `conflict_streak` cap. |
| 5 | `has-recoverable-blockers` | gate exit 1 **and** any of: `UNRESOLVED > 0`, `NEW_FINDINGS > 0`, `CI_FAILING > 0`, `STALE_BOT_CR > 0`, `MERGE_STATE` ∈ {`BEHIND`,`DIRTY`} | When `MERGE_STATE == BEHIND` is the **only** blocker, first complete `cr-merge-gate.md` Step 2 (per-criterion Test Plan verification at this SHA — ticked boxes alone are a proxy), then run `"$ADMIN_MERGE_SH" <PR> --auto-plain --ac-verified` (issue #754): exit 0 → merged, relay its evidence block and **exit** (terminal, as class 1); exit 8 → record the printed bypass as a blocker and exit; exit 1 → fall through; exit 9 → stop, the closing-reference guard refused (`unverified-closing-reference`) — do not rebase and do not offer `/admin-merge`. Otherwise **dispatch `/fixpr`** (T4). |
| 6 | `required-ci-rerun` | `CANCELLED_RETRY == true` | Use T4's shared exact-job retry. |
| 7 | `waiting-on-bots` | gate exit 1 and the only gaps are pending review/CI: `CI_INCOMPLETE > 0`, or an active review or running no-review window, or a missing bot approval / `REVIEW_REQUIRED` with no findings/threads/failing-CI and at least one review budget remaining | **Heartbeat only, no dispatch.** Bots are still working on the current SHA. |

`waiting-on-bots` is the "do nothing, just wait" state — the gate isn't met but there is nothing actionable yet (no findings to fix, no threads to resolve, CI still running, a bot hasn't posted its verdict). Do **not** dispatch `/fixpr` here — that would burn CR/CI cycles on a PR that just needs time. `/fixpr` owns its own bounded post-push wait (#454); `/babysit-pr` simply tolerates the gap across ticks.

### T4. Dispatch with idempotency (`session-state.json` is the source of truth)

Dispatch `/wrap` for `merge-ready` and `/fixpr` for recoverable blockers. Conflicts may dispatch safe-only `/fixpr` or terminate. `required-ci-rerun` uses the exact-job helper.

**Horizon gate (issue #1444), checked before every dispatch below.** With `WATCH_LAUNCH_OK=false` (T1a verdict `approaching`, `unknown`, or `critical`), the `has-recoverable-blockers` and `conflicting` routes dispatch nothing this tick — the class stands, the blocker is reported on the heartbeat with the verdict as its reason, and the next tick re-consults. With `WATCH_FINISH_OK=false` (`critical` only), the `merge-ready` `/wrap` route is suppressed too, so a `critical` tick dispatches nothing at all. A suppressed dispatch counts toward `--max-iter`. An ordinary wait for CI or review continues because no dispatch was due. A hold can release itself while the watcher is armed.

#### T4: `required-ci-rerun`

Apply T0's ownership/in-flight checks and the launch horizon before requesting CI. When a launch is held, retain the verdict for the next tick. For an authorized rerun, execute the shared helper, which revalidates the gate and owns the repo/PR/HEAD claim.

<!-- test-anchor: babysit-required-ci-rerun -->

```bash
if [[ "$CLASS" == required-ci-rerun && "${WATCH_LAUNCH_OK:-true}" != true ]]; then
  DISPATCH_SUPPRESSED=true
elif [[ "$CLASS" == required-ci-rerun ]]; then
  REQUIRED_CI_SH=$(resolve_script rerun-cancelled-required-ci.sh || true)
  if [[ -n "$REQUIRED_CI_SH" ]]; then
    REQUIRED_CI_RESULT=$("$REQUIRED_CI_SH" "$PR") || true
  else
    REQUIRED_CI_RESULT='{"status":"validation_failed","reason":"required CI retry helper unavailable"}'
  fi
  if jq -e '.wait_for_ci == true or .status == "not_eligible" or .status == "superseded"' \
      >/dev/null <<<"$REQUIRED_CI_RESULT"; then
    CLASS=waiting-on-bots
  else
    CLASS=hard-blocked
  fi
fi
```

Then continue with bookkeeping. Include any recorded retry failure or exhausted request in the terminal blocker reason. A requested job waits for a fresh gate, with no fix or merge dispatch on that tick.

#### T4: `conflicting` dispatch

Read the watcher's config from session-state:

```bash
AUTO_RESOLVE=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.auto_resolve_conflicts" 2>/dev/null || echo "false")
MAX_ROUNDS=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.max_conflict_rounds" 2>/dev/null || echo 3)
[[ "$MAX_ROUNDS" =~ ^[0-9]+$ ]] || MAX_ROUNDS=3
CONFLICT_STREAK=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.conflict_streak" 2>/dev/null || echo 0)
[[ "$CONFLICT_STREAK" =~ ^[0-9]+$ ]] || CONFLICT_STREAK=0
```

Branch:

- **If `AUTO_RESOLVE != "true"`** (flag not set — default): **terminate**. Record blocker `merge-conflict` and emit:
  ```
  [babysit] PR #$PR is CONFLICTING — stopping (default). Run /merge-conflict to classify hunks, then re-arm babysit. Use --auto-resolve-conflicts to enable unattended rebase.
  ```
  → go to T-END with reason `hard-blocked`, blocker `merge-conflict`.

- **If `AUTO_RESOLVE == "true"` and `CONFLICT_STREAK >= MAX_ROUNDS`**: **terminate** (churn cap hit). Emit:
  ```
  [babysit] conflict-round-cap: $CONFLICT_STREAK consecutive conflict rounds on PR #$PR (cap=$MAX_ROUNDS). Surfacing to a human.
  ```
  → go to T-END with reason `conflict-round-cap`.

- **Otherwise** (`AUTO_RESOLVE == "true"` and `CONFLICT_STREAK < MAX_ROUNDS`): increment `conflict_streak`, then dispatch `/fixpr` in safe-only mode:

  ```bash
  NEW_STREAK=$((CONFLICT_STREAK + 1))
  "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.conflict_streak=$NEW_STREAK" >/dev/null
  # Mark in-flight (standard idempotency guard — step 2 of the shared dispatch protocol below)
  # Pass BABYSIT_SAFE_CONFLICT_MODE=1 so /fixpr Step 6 invokes the resolver directly
  TARGET="fixpr"
  EXTRA_ENV="BABYSIT_SAFE_CONFLICT_MODE=1"
  ```

  After dispatch completes, branch on `DISPATCH_STATUS`:
  - `CONFLICTS` (complex hunk found, rebase aborted): **terminate**. Parse `CONFLICT_COMPLEX_REPORT_JSON` from the fixpr output (the `CONFLICT_COMPLEX_REPORT_JSON:` line) and store into `.babysit.last_dispatch`:
    ```bash
    "$SESSION_STATE_SH" --set ".prs[\"$PR\"].babysit.last_dispatch=$(
      jq -c --argjson report "$COMPLEX_REPORT_JSON" \
        '. + {complex_report: $report}' <<<"$LAST_DISPATCH_JSON"
    )" >/dev/null 2>&1 || true
    ```
    → go to T-END with reason `hard-blocked`, blocker `merge-conflict-complex`.
  - Any other status (`CLEAN`, `REVIEW_PENDING`, `BEHIND`, etc.): rebase+push succeeded (all hunks were simple). **Reset `blocker_streak` to 0** (forward progress); let `conflict_streak` persist for the next tick. Resume normal polling — the next tick re-reads the new HEAD SHA from the gate.

1. **Idempotency guard (already evaluated in T0).** `DISPATCH_BLOCKING` from T0 is authoritative: it is `1` only when a prior `dispatch_in_flight` is **within** the `BABYSIT_DISPATCH_TTL_MIN` window (genuinely still running) — a stale entry was already reclaimed to `null` there. If `DISPATCH_BLOCKING == 1`, **refuse to re-dispatch**: emit "dispatch in progress (<skill>), skipping" and finish the tick. This prevents two overlapping `/fixpr` (or `/wrap`) runs racing on the same PR when a dispatch outlives the cadence, while the TTL guarantees a crashed dispatch cannot wedge the watcher forever.
2. **Mark in-flight before invoking:**

   ```bash
   START=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
   "$SESSION_STATE_SH" \
     --set ".prs[\"$PR\"].babysit.dispatch_in_flight={\"skill\":\"$TARGET\",\"started_at\":\"$START\"}" \
     --set ".prs[\"$PR\"].babysit.dispatch_parse_failures=0"
   ```

3. **Invoke the full skill.** Execute the complete `.claude/skills/$TARGET/SKILL.md` workflow inline (or via a Phase A subagent in `bypassPermissions` mode with the `safety.md` block when the parent is in monitor mode — `subagent-orchestration.md`). `/fixpr` runs Steps 0–7 including its Step 4d post-push wait; `/wrap` runs its merge-gate recovery + AC + squash-merge + main-sync. **Do not shortcut either.**
4. **Clear in-flight after it returns:**

   ```bash
   DONE=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
   "$SESSION_STATE_SH" \
     --set ".prs[\"$PR\"].babysit.last_dispatch={\"skill\":\"$TARGET\",\"started_at\":\"$START\",\"completed_at\":\"$DONE\",\"status\":\"$DISPATCH_STATUS\"}" \
     --set ".prs[\"$PR\"].babysit.dispatch_in_flight=null"
   ```

   `DISPATCH_STATUS` = the parsed `Status:` / `FIXPR_WRAP_STATUS:` from `/fixpr`, or `merged`/`blocked`/`stopped` from `/wrap`.
5. **On dispatch error:** record `status: "error"`, clear `dispatch_in_flight`, do **not** retry within this tick — the next tick re-classifies from scratch.

After a `/wrap` dispatch that reports the PR merged, the next tick (T3 #1) sees `merged` and terminates. After a `/fixpr` dispatch, the next tick re-reads state on the new SHA.

### T5. Backoff + bookkeeping (`scheduling-reliability.md` stable-state backoff)

Compute the per-tick **digest** over the canonical tuple (free-text blockers excluded):

```
digest = sha256( head_sha | cr_state | bugbot_state | greptile_state | ci_blocking_conclusions_sorted | blocker_kind )
```

where `blocker_kind` is the classification name (`merge-ready` / `has-recoverable-blockers` / `waiting-on-bots` / `hard-blocked`) and `ci_blocking_conclusions_sorted` is the sorted list of blocking CI conclusions from the gate JSON.

```bash
DIGEST=$(printf '%s|%s|%s|%s|%s|%s' "$HEAD_SHA" "$CR_STATE" "$BUGBOT_STATE" "$GREP_STATE" "$CI_BLOCKING_SORTED" "$CLASS" | sha256sum | awk '{print "sha256:"$1}')
PREV_DIGEST=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].digest" 2>/dev/null || echo "null")
PREV_STREAK=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].digest_streak" 2>/dev/null || echo 0)
[[ "$PREV_STREAK" =~ ^[0-9]+$ ]] || PREV_STREAK=0
if [[ "$DIGEST" == "$PREV_DIGEST" ]]; then STREAK=$((PREV_STREAK + 1)); else STREAK=1; fi
```

**Cadence tiers** (`scheduling-reliability.md` widens a stable state and keeps an active gate wait). The widened cadence is **derived from the configured base**, never hard-coded, so it is **always slower than the base** regardless of `--cadence`:

<!-- test-anchor: babysit-pr-t5-cadence-widen -->
```bash
# Widened cadence: at least 15m, and at least 3× the base — whichever is larger.
# base 5m → 15m (satisfies the AC); base 1m → 15m; base 17m → 51m (still inside
# the hour). base 20m → 45m (60–75m is at or past the one-hour prompt cache, so
# it is pulled back inside it).
WIDE_MIN=$(( BASE_MIN * 3 )); (( WIDE_MIN < 15 )) && WIDE_MIN=15
(( WIDE_MIN >= 60 && WIDE_MIN <= 75 )) && WIDE_MIN=45
(( WIDE_MIN < BASE_MIN )) && WIDE_MIN=$BASE_MIN     # guard: never faster than base
PREV_EFFECTIVE_MIN=$("$SESSION_STATE_SH" --get ".prs[\"$PR\"].babysit.cadence_effective_minutes" 2>/dev/null || echo "$BASE_MIN")
[[ "$PREV_EFFECTIVE_MIN" =~ ^[0-9]+$ ]] || PREV_EFFECTIVE_MIN=$BASE_MIN
if (( STREAK >= 3 )); then EFFECTIVE_MIN=$WIDE_MIN; else EFFECTIVE_MIN=$BASE_MIN; fi

# Usage-horizon hold (#1444). A `critical` verdict widens to the probe cadence
# that `subagent-thread-limit-park.md` §7.4 uses for the same window, so a
# stood-down watcher polls at the rate the park's own wake probes at instead of
# hammering a closed window at 5m. It only ever WIDENS: max() against the
# backoff tier keeps a frozen-state 45m cadence from being pulled back to 30m.
# `approaching` and `unknown` do NOT widen — `unknown` especially, since a
# routinely-displaced session (§7.3) would otherwise drift its own cadence out
# on a posture that means nothing about this account's runway.
HORIZON_HOLD_MIN=30
if [[ -n "${CLAUDE_HORIZON_PROBE_CADENCE_MINUTES:-}" ]]; then
  if [[ "$CLAUDE_HORIZON_PROBE_CADENCE_MINUTES" =~ ^[0-9]{1,6}$ ]] && (( 10#$CLAUDE_HORIZON_PROBE_CADENCE_MINUTES > 0 )); then
    HORIZON_HOLD_MIN=$(( 10#$CLAUDE_HORIZON_PROBE_CADENCE_MINUTES ))
  else
    echo "horizon: rejected CLAUDE_HORIZON_PROBE_CADENCE_MINUTES='$CLAUDE_HORIZON_PROBE_CADENCE_MINUTES' — using 30" >&2
  fi
fi
if [[ "${HORIZON_STATUS:-unknown}" == critical ]]; then
  (( EFFECTIVE_MIN < HORIZON_HOLD_MIN )) && EFFECTIVE_MIN=$HORIZON_HOLD_MIN
fi
```

**The hold releases itself.** The cadence is recomputed from `HORIZON_STATUS` every tick, so the first tick that reads `clear` returns to whichever tier the digest streak selects — there is no held flag to clear and nothing to resume by hand. `horizon_held_since` is stamped on the first consecutive `critical` tick and nulled the moment the verdict leaves `critical`; it exists for the heartbeat and for the session summary, and no other loop reads it.

| `digest_streak` | Effective cadence |
|-----------------|-------------------|
| `< 3` | base (`--cadence`, default 5m) |
| `>= 3` | `WIDE_MIN` = `max(15m, 3 × base)`, then 60–75m is pulled back to 45m — for the default 5m base this is **15m** (satisfies the AC) |
| `>= 9` | Retain the widened tier while CI or review is pending. Apply T6 to other states. |

**Revert to base cadence on any state change** (digest differs → `STREAK` reset to 1 → `cadence_effective_minutes` returns to `BASE_MIN`).

**Blocker streak.** Count an unchanged recovery tick or a tick where T4 suppressed a dispatch. Ordinary pending CI or review clears the recovery streak. A changed digest or successful dispatch also clears it. Bind `DISPATCH_SUPPRESSED=true` only when T4 held a dispatch that otherwise would have run. Bind `DISPATCH_MADE_PROGRESS=true` when dispatch confirmed a merge or new HEAD. Read the prior recovery streak from the T0 snapshot.

<!-- test-anchor: babysit-pr-t5-blocker-streak -->

```bash
BLOCKER_STREAK=0
if [[ "$DIGEST" == "$PREV_DIGEST" && "${DISPATCH_MADE_PROGRESS:-false}" != true ]] &&
   [[ "$CLASS" == has-recoverable-blockers || "${DISPATCH_SUPPRESSED:-false}" == true ]]; then
  PREV_BLOCKER_STREAK=$(jq -r '
    .blocker_streak | select(type == "number" and . >= 0 and floor == .)
  ' <<<"$T0_SNAPSHOT") || exit 1
  BLOCKER_STREAK=$(( ${PREV_BLOCKER_STREAK:-0} + 1 ))
fi
```

**Conflict-streak** bookkeeping per tick:
- `CLASS == conflicting` and dispatch status was `CONFLICTS` (complex hunk, aborted): `conflict_streak` was already incremented in T4 dispatch; tick terminates via T-END (no T5 persist needed).
- `CLASS == conflicting` and dispatch succeeded (rebase+push): `conflict_streak` was already incremented in T4; `blocker_streak` reset to `0`; do NOT reset `conflict_streak`.
- `CLASS != conflicting` (any other class, including after a successful rebase): reset `conflict_streak` to `0`.

Compute `CONFLICT_STREAK_NEW` for the persist block:

```bash
# If T4 incremented conflict_streak (conflicting dispatch), it already wrote the new value
# and stored it in $NEW_STREAK. Otherwise (non-conflicting tick), reset to 0.
if [[ "$CLASS" == "conflicting" ]]; then
  CONFLICT_STREAK_NEW="${NEW_STREAK:-$CONFLICT_STREAK}"  # T4 set NEW_STREAK on a conflicting dispatch
else
  CONFLICT_STREAK_NEW=0
fi
```

Persist the digest, classification, current review deadline and other bookkeeping atomically under the generation that authorized this tick. Re-read the whole watcher and self-compare that snapshot, so a stop, replacement or other revision between read and write discards the entire batch without refreshing a newer watcher or continuing to termination or re-arm. A failed read/write is an error, never a clean supersession. Then increment the tick count. `$DIGEST` (the `sha256:…` string computed above) is not valid JSON, so `session-state.sh --set` stores it as a string literal. Cadence and task identity are committed together below; publishing the desired cadence here would make a failed `TaskStop` look like a successful tier crossing.

<!-- test-anchor: babysit-pr-t5-persist -->

```bash
# Keep the generation that authorized this tick; never adopt a fresh one here.
if [[ "$BABYSIT_INTERNAL_TICK" == true ]]; then
  GATE_GENERATION="${TICK_GENERATION:-}"
else
  GATE_GENERATION="${MONITOR_GENERATION:-}"
fi
if [[ -z "$GATE_GENERATION" || "$GATE_GENERATION" == null ]]; then
  echo 'ERROR: bookkeeping has no authorizing Monitor generation.' >&2
  exit 1
fi
T5_SNAPSHOT=$("$SESSION_STATE_SH" --get-json ".prs[\"$PR\"].babysit") || {
  echo 'ERROR: could not read the watcher before bookkeeping.' >&2; exit 1; }
if ! printf '%s' "$T5_SNAPSHOT" | jq -e '
  . == null or (type == "object" and (.active | type == "boolean")
  and (.stop_requested == null or (.stop_requested | type == "boolean"))
  and (.cadence_transition == null or (.cadence_transition | type == "boolean"))
  and (.monitor_generation == null or (.monitor_generation | type == "string" and length > 0)))' >/dev/null; then
  echo 'ERROR: watcher bookkeeping snapshot is malformed.' >&2
  exit 1
fi
if ! printf '%s' "$T5_SNAPSHOT" | jq -e --arg gen "$GATE_GENERATION" '
  type == "object" and .monitor_generation == $gen and .active == true
  and .stop_requested != true and .cadence_transition != true' >/dev/null; then
  echo '[babysit] Watcher changed or stopped; discarding this tick.'
  exit 0
fi
# Identity is required on EVERY tick, even when the effective cadence is unchanged.
if ! printf '%s' "$T5_SNAPSHOT" | jq -e '
  .monitor_task_id | (type == "string" and length > 0) or
  (type == "number" and . >= 0 and floor == .)' >/dev/null; then
  T5_MISSING_GUARD_JSON=$(printf '%s' "$T5_SNAPSHOT" | jq -c '.stop_requested=true | .cadence_transition=false') || exit 1
  MISSING_RC=0
  "$SESSION_STATE_SH" --cas ".prs[\"$PR\"].babysit=$T5_MISSING_GUARD_JSON" --expect "$T5_SNAPSHOT" || MISSING_RC=$?
  if [[ "$MISSING_RC" -eq 7 ]]; then
    echo '[babysit] Watcher changed while checking its identity; discarding this tick.'
    exit 0
  fi
  echo "ERROR: current Monitor identity missing (guard rc=$MISSING_RC); stopping and arming nothing." >&2
  exit 1
fi
NOW=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

# HORIZON_HELD_SINCE is the JSON value the write below stores: the stamp is set
# on the FIRST consecutive `critical` tick, carried unchanged through the ones
# after it, and cleared the moment the verdict leaves `critical`. Compute it
# here rather than describing it — an unassigned variable under `set -u` aborts
# the tick, and without `set -u` it silently stores nothing (#1444, #1653).
PREV_HELD=$(printf '%s' "$T5_SNAPSHOT" | jq -r '
  .horizon_held_since | if . == null then "" elif type == "string" then .
  else error("invalid held-since stamp") end') || {
  echo 'ERROR: watcher held-since stamp is unreadable.' >&2; exit 1; }
if [[ "${HORIZON_STATUS:-unknown}" != "critical" ]]; then
  HELD_RAW=""                                   # any non-critical verdict clears it
elif [[ -n "$PREV_HELD" && "$PREV_HELD" != "null" ]]; then
  HELD_RAW="$PREV_HELD"                         # already held — keep the original stamp
else
  HELD_RAW="$NOW"                               # first consecutive critical tick
fi
# jq -n --arg produces a correctly quoted JSON string (or the literal null),
# so a stamp never reaches --set as a bare unquoted token.
if [[ -n "$HELD_RAW" ]]; then
  HORIZON_HELD_SINCE=$(jq -cn --arg v "$HELD_RAW" '$v')
else
  HORIZON_HELD_SINCE=null
fi

# Record only a deadline from this tick's gate and HEAD.
REVIEW_WAIT=$(printf '%s\n' "${GATE_JSON:-}" | jq -cs --arg head "${HEAD_SHA:-}" '
  (.[0] // {}) as $gate
  | if $head != "" and $gate.head_sha == $head
      and $gate.no_review_override.reason == "window_running" then
      ($gate.no_review_override.eligible_at | try fromdateiso8601 catch null) as $epoch
      | if $epoch != null and $epoch > 0 then {head_sha:$head, eligible_at_epoch:$epoch}
        else null end
    else null end') || exit 1

PERSIST_RC=0
"$SESSION_STATE_SH" \
  --cas ".prs[\"$PR\"].babysit=$T5_SNAPSHOT" --expect "$T5_SNAPSHOT" \
  --set ".prs[\"$PR\"].digest=$DIGEST" \
  --set ".prs[\"$PR\"].digest_streak=$STREAK" \
  --set ".prs[\"$PR\"].babysit.blocker_streak=$BLOCKER_STREAK" \
  --set ".prs[\"$PR\"].babysit.classification=${CLASS:-null}" \
  --set ".prs[\"$PR\"].babysit.review_wait=$REVIEW_WAIT" \
  --set ".prs[\"$PR\"].babysit.conflict_streak=$CONFLICT_STREAK_NEW" \
  --set ".prs[\"$PR\"].babysit.tick_count=$NEW_TICK_COUNT" \
  --set ".prs[\"$PR\"].babysit.horizon_status=\"${HORIZON_STATUS:-unknown}\"" \
  --set ".prs[\"$PR\"].babysit.horizon_held_since=$HORIZON_HELD_SINCE" \
  --set ".prs[\"$PR\"].babysit.last_tick_at=$NOW" || PERSIST_RC=$?
if [[ "$PERSIST_RC" -eq 7 ]]; then
  echo '[babysit] Watcher changed during bookkeeping; discarding this tick.'
  exit 0
elif [[ "$PERSIST_RC" -ne 0 ]]; then
  echo "ERROR: watcher bookkeeping failed (rc=$PERSIST_RC); not re-arming." >&2
  exit 1
fi
```

`HORIZON_HELD_SINCE` is computed by the block above rather than assumed: on a `critical` tick it reuses the existing `.prs["<PR>"].babysit.horizon_held_since` when that is already a non-null string and stamps `"$NOW"` otherwise, and on every other verdict it is the literal `null`. Both fields are this watcher's own bookkeeping — nothing outside `.prs["<PR>"].babysit` is written on any verdict (#1444).

**Run T6 after persisting and before replacing the Monitor.** If T6 continues the watch, retain the current task when its cadence and review wake suffice. Re-arm on a cadence change or when a newly observed deadline needs a wake. The immediate A3 tick can discover a deadline after the first Monitor has begun sleeping. Replacing that sleep through the same generation fence ensures the deadline can shorten it. The Monitor consumes the deadline once, then resumes its regular period. A stale wake only asks for a fresh gate read.

<!-- test-anchor: babysit-pr-t5-rearm-decision -->

```bash
NEXT_REVIEW_DEADLINE=$(jq -r '.eligible_at_epoch // 0' <<<"$REVIEW_WAIT") || exit 1
ARMED_REVIEW_DEADLINE=$(jq -r '.armed_review_deadline // 0' <<<"$T5_SNAPSHOT") || exit 1
REARM=false
if [[ "$EFFECTIVE_MIN" != "$PREV_EFFECTIVE_MIN" ]] ||
   [[ "$NEXT_REVIEW_DEADLINE" != 0 && "$NEXT_REVIEW_DEADLINE" != "$ARMED_REVIEW_DEADLINE" ]]; then
  REARM=true
fi
```

If `REARM=false`, continue to T7 with the same task. Otherwise capture the exact watcher
this tick is authorized to stop and atomically set `cadence_transition=true`, distinct from
the operator's `stop_requested` guard. A lost compare exits the tick. Keep the generation
that authorized T0/T5.

<!-- test-anchor: babysit-pr-t5-cadence-guard -->

```bash
if [[ -z "${GATE_GENERATION:-}" || "$GATE_GENERATION" == null ]]; then
  echo 'ERROR: cadence teardown has no authorizing generation; stopping no task.' >&2; exit 1
fi
CADENCE_SNAPSHOT=$("$SESSION_STATE_SH" --get-json ".prs[\"$PR\"].babysit") || {
  echo 'ERROR: cannot read the watcher before cadence teardown.' >&2; exit 1; }
if ! printf '%s' "$CADENCE_SNAPSHOT" | jq -e '
  type == "object" and (.active | type == "boolean")
  and (.stop_requested == null or (.stop_requested | type == "boolean"))
  and (.cadence_transition == null or (.cadence_transition | type == "boolean"))
  and (.monitor_generation == null or (.monitor_generation | type == "string"))' >/dev/null; then
  echo 'ERROR: malformed cadence watcher; stopping no task.' >&2; exit 1
fi
if ! printf '%s' "$CADENCE_SNAPSHOT" | jq -e --arg gen "$GATE_GENERATION" '
  .active == true and .stop_requested != true and .cadence_transition != true and .monitor_generation == $gen' >/dev/null; then
  echo '[babysit] Watcher changed before cadence teardown; discarding this tick.'
  exit 0
fi
CADENCE_TASK_ID=$(printf '%s' "$CADENCE_SNAPSHOT" | jq -er '
  .monitor_task_id | select((type == "string" and length > 0) or
  (type == "number" and . >= 0 and floor == .))') || CADENCE_TASK_ID=""
if [[ -z "$CADENCE_TASK_ID" ]]; then
  # Retain the existing missing-ID stop posture without arming anything.
  CADENCE_GUARDED_JSON=$(printf '%s' "$CADENCE_SNAPSHOT" | jq -c '.stop_requested=true | .cadence_transition=false') || exit 1
else
  CADENCE_GUARDED_JSON=$(printf '%s' "$CADENCE_SNAPSHOT" | jq -c '.cadence_transition=true') || exit 1
fi
GUARD_RC=0
"$SESSION_STATE_SH" --cas ".prs[\"$PR\"].babysit=$CADENCE_GUARDED_JSON" \
  --expect "$CADENCE_SNAPSHOT" || GUARD_RC=$?
if [[ "$GUARD_RC" -eq 7 ]]; then
  echo '[babysit] Watcher changed while guarding cadence; discarding this tick.'
  exit 0
elif [[ "$GUARD_RC" -ne 0 ]]; then
  echo "ERROR: cadence guard failed (rc=$GUARD_RC); stopping no task." >&2; exit 1
fi

if [[ -z "$CADENCE_TASK_ID" ]]; then
  echo 'ERROR: current Monitor identity is missing; stopping and arming nothing.' >&2
  exit 1
fi
```

Call `TaskStop` only for the captured `$CADENCE_TASK_ID`. If that exact stop fails,
retain the guarded identity and old cadence, report incomplete teardown, and abort.
After success, mint `$NEW_MONITOR_GENERATION` and arm the A3 loop with that token as
`MONITOR_GENERATION`, `$EFFECTIVE_MIN` as `MONITOR_CADENCE` and
`$NEXT_REVIEW_DEADLINE` as `MONITOR_REVIEW_DEADLINE`. Publish the task and wake
through the same captured ownership compare. An actual widen's advisory record joins
that transaction.

<!-- test-anchor: babysit-pr-t5-cadence-publish -->

```bash
NEW_TASK_JSON=$(jq -cn --arg v "$NEW_MONITOR_TASK_ID" '$v | try fromjson catch $v') || exit 1
if ! printf '%s' "$NEW_TASK_JSON" | jq -e '
  (type == "string" and length > 0) or (type == "number" and . >= 0 and floor == .)' >/dev/null; then
  echo 'ERROR: replacement Monitor identity is invalid; stop the returned task.' >&2
  exit 1
fi
if [[ -z "${NEW_MONITOR_GENERATION:-}" || "$NEW_MONITOR_GENERATION" == null || "$NEW_MONITOR_GENERATION" == "$GATE_GENERATION" ]]; then
  echo 'ERROR: replacement generation is not fresh; stop the owned replacement task.' >&2
  exit 1
fi
PROPOSED_PUBLISH_JSON=$(printf '%s' "$CADENCE_GUARDED_JSON" | jq -c \
  --argjson task "$NEW_TASK_JSON" --arg gen "$NEW_MONITOR_GENERATION" --argjson cadence "$EFFECTIVE_MIN" \
  --argjson deadline "${NEXT_REVIEW_DEADLINE:-0}" \
  '.monitor_task_id=$task | .monitor_generation=$gen | .cadence_effective_minutes=$cadence
   | .armed_review_deadline=$deadline | .stop_requested=false | .cadence_transition=false') || exit 1
PUBLISH_ARGS=(--cas ".prs[\"$PR\"].babysit=$PROPOSED_PUBLISH_JSON" --expect "$CADENCE_GUARDED_JSON")
if [[ "$EFFECTIVE_MIN" -gt "$PREV_EFFECTIVE_MIN" ]]; then
  CADENCE_ACTION=$(jq -cn --arg interval "${EFFECTIVE_MIN}m" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{type:"update",interval:$interval,at:$at}') || exit 1
  PUBLISH_ARGS+=(--set ".prs[\"$PR\"].last_cron_action=$CADENCE_ACTION")
fi
PUBLISH_RC=0
"$SESSION_STATE_SH" "${PUBLISH_ARGS[@]}" || PUBLISH_RC=$?
if [[ "$PUBLISH_RC" -eq 0 ]]; then
  echo 'CADENCE_PUBLISH=armed'
elif [[ "$PUBLISH_RC" -eq 7 ]]; then
  echo 'CADENCE_PUBLISH=lost'
else
  echo "CADENCE_PUBLISH=failed rc=$PUBLISH_RC"
fi
```

Only `armed` continues to T7. A nonzero block exit or absent/unreadable result is `failed`, never armed. On `lost` or `failed`, stop only this tick's exact
`$NEW_MONITOR_TASK_ID`, bind `REPLACEMENT_STOP_SUCCEEDED` to that tool result, and run
the rollback below. If arming itself failed before a task existed, set that binding
to true and run the same owned cleanup. Never call a successful stop from silence.
An unknown publication can have committed, so cleanup accepts either the exact old
guarded snapshot or this tick's exact proposed publication; any other state is
retained. A failed replacement stop records the potentially live owned identity
only while that ownership still compares, otherwise reports it without overwriting
the winning watcher. Neither outcome claims a successful cadence change. A verified owned stop records the actual delete action in the same cleanup CAS, so an update from an uncertain publication cannot survive as a false widen acknowledgement.

<!-- test-anchor: babysit-pr-t5-cadence-rollback -->

```bash
ROLLBACK_SNAPSHOT=$("$SESSION_STATE_SH" --get-json ".prs[\"$PR\"].babysit") || {
  echo 'ERROR: rollback state unknown; retain state and report the owned replacement task.' >&2; exit 1; }
if ! printf '%s' "$ROLLBACK_SNAPSHOT" | jq -e --argjson old "$CADENCE_GUARDED_JSON" \
  --argjson published "${PROPOSED_PUBLISH_JSON:-null}" \
  'type == "object" and (. == $old or ($published != null and . == $published))' >/dev/null; then
  echo 'ERROR: rollback lost ownership; retained the winning watcher. Report any unstopped owned replacement task.' >&2
  exit 1
fi
if [[ "${REPLACEMENT_STOP_SUCCEEDED:-false}" == true ]]; then
  ROLLBACK_VALUE=$(printf '%s' "$ROLLBACK_SNAPSHOT" | jq -c --argjson cadence "$PREV_EFFECTIVE_MIN" \
    '.active=false | .stop_requested=false | .cadence_transition=false | .monitor_task_id=null
     | .monitor_generation=null | .cadence_effective_minutes=$cadence | .armed_review_deadline=0') || exit 1
else
  if [[ -z "${NEW_MONITOR_GENERATION:-}" || "$NEW_MONITOR_GENERATION" == null || "$NEW_MONITOR_GENERATION" == "$GATE_GENERATION" ]]; then
    echo 'ERROR: cannot register the stranded replacement generation; retain state and report its exact task ID.' >&2
    exit 1
  fi
  ROLLBACK_VALUE=$(printf '%s' "$ROLLBACK_SNAPSHOT" | jq -c --argjson task "$NEW_TASK_JSON" \
    --arg gen "$NEW_MONITOR_GENERATION" --argjson cadence "$EFFECTIVE_MIN" --argjson deadline "${NEXT_REVIEW_DEADLINE:-0}" \
    '.active=true | .stop_requested=true | .cadence_transition=false | .monitor_task_id=$task
     | .monitor_generation=$gen | .cadence_effective_minutes=$cadence | .armed_review_deadline=$deadline') || exit 1
fi
ROLLBACK_ARGS=(--cas ".prs[\"$PR\"].babysit=$ROLLBACK_VALUE" --expect "$ROLLBACK_SNAPSHOT")
if [[ "${REPLACEMENT_STOP_SUCCEEDED:-false}" == true ]]; then
  ROLLBACK_ACTION=$(jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{type:"delete",interval:"paused",at:$at}') || exit 1
  ROLLBACK_ARGS+=(--set ".prs[\"$PR\"].last_cron_action=$ROLLBACK_ACTION")
fi
ROLLBACK_RC=0
"$SESSION_STATE_SH" "${ROLLBACK_ARGS[@]}" || ROLLBACK_RC=$?
if [[ "$ROLLBACK_RC" -ne 0 ]]; then
  echo "ERROR: rollback not verified (rc=$ROLLBACK_RC); retain state and report the owned task." >&2
fi
# A failed re-arm is terminal even when owned cleanup succeeds.
exit 1
```

### T6. Termination check

Terminate (→ T-END) when **any** hold:

- `CLASS == merged` → reason `merged`.
- `CLASS == hard-blocked` → reason `hard-blocked` (record the specific blocker: human reviewer login(s), conflict, budget exhaustion, persistent P0).
- `CLASS == conflicting` and `AUTO_RESOLVE != "true"` → reason `hard-blocked`, blocker `merge-conflict` (terminated from T4; see T-END for recommended command).
- `CLASS == conflicting` and `conflict_streak >= max_conflict_rounds` → reason `conflict-round-cap` (churn cap hit; see T-END for round count and blocker report).
- `CLASS == conflicting` and dispatch returned `CONFLICTS` (complex hunk) → reason `hard-blocked`, blocker `merge-conflict-complex` (see T-END for per-hunk report).
- PR `CLOSED` unmerged → reason `closed-unmerged`.
- `stop_requested == true` / `active != true` → reason `user-stop`.
- The recovery/backoff check below sets `blocker-tick-cap` or `stable-frozen`.
  A pending CI/review wait keeps its Monitor even after either threshold.

<!-- test-anchor: babysit-pr-t6-backoff-termination -->

```bash
BACKOFF_STOP_REASON=
if [[ "$CLASS" != waiting-on-bots ]]; then
  MAX_BLOCKER_TICKS=$(jq -r '
    .max_blocker_ticks | select(type == "number" and . > 0 and floor == .)
  ' <<<"$T0_SNAPSHOT") || exit 1
  if (( BLOCKER_STREAK >= ${MAX_BLOCKER_TICKS:-6} )); then
    BACKOFF_STOP_REASON=blocker-tick-cap
  elif (( STREAK >= 9 )); then
    BACKOFF_STOP_REASON=stable-frozen
  fi
fi
```

If `BACKOFF_STOP_REASON` is set, pass it to T-END. Otherwise finish T5’s cadence/deadline check. The next Monitor event re-enters tick mode.

### T6a. Quiet-tick contract (issue #2459)

Last step of a tick that continues — after T5's persist and cadence/deadline check, never on a
T-END path. It tells the Monitor shell whether the next *unchanged* tick can stay quiet. Quiet
is allowed only where this tick did nothing a repeat would redo: a `waiting-on-bots` wait, or a
dispatch T4 held under the horizon gate. Never with a dispatch in flight, a `critical` horizon or
a stop reason. `FREEZE_AT` mirrors T6, which never stops a pending wait at streak 9.

<!-- test-anchor: babysit-pr-t6a-quiet-record -->

```bash
QUIET_OK=false
if [[ -z "$BACKOFF_STOP_REASON" && "${DISPATCH_BLOCKING:-0}" != 1 && "${HORIZON_STATUS:-unknown}" != critical ]] &&
   [[ "$CLASS" == waiting-on-bots || "${DISPATCH_SUPPRESSED:-false}" == true ]]; then
  QUIET_OK=true
fi
BLOCKER_COUNTING=false
if [[ "$CLASS" == has-recoverable-blockers || "${DISPATCH_SUPPRESSED:-false}" == true ]]; then BLOCKER_COUNTING=true; fi
FREEZE_AT=9
if [[ "$CLASS" == waiting-on-bots ]]; then FREEZE_AT=none; fi
if [[ -n "${QUIET_SH:-}" ]]; then
  "$QUIET_SH" --record --kind babysit --pr "$PR" --quiet-ok "$QUIET_OK" \
    --blocker-counting "$BLOCKER_COUNTING" --freeze-at "$FREEZE_AT" \
    --tick-start-digest "${TICK_START_DIGEST:-}" >/dev/null ||
    echo "[babysit] quiet-tick contract not stored — the next Monitor tick wakes this skill as before" >&2
fi
```

A failed or missing contract only costs quietness: the shell emits every tick it cannot prove
unchanged against a current contract (its `tick_count` must match the watcher's). The contract
stores the digest T1b took before classifying, never a fresh read: a fresh read would absorb an
event that arrived while this tick ran, and the next ticks would stay quiet over it.

### T7. Notification decision

Apply `decision-only-output.md`. Persist tick/class, dispatch, backoff, horizon holds and evidence in `.babysit` even when silent. Waiting, dispatch-in-progress, routine recovery, and state changes alone print nothing. On an owner-only blocker, safety event, exhausted recovery or genuine stall, surface a concise action/choice with consequence and evidence. Explicit status requests can render those stored fields without ceremony-only timestamps. `--silent` is a compatibility flag, not an opt-out from required notices.

### T-END. Terminate cleanly

Capture and compare the watcher this tick is authorized to stop. A cadence
transition belongs to its transition owner; it is not a user-stop request. A lost
compare or different generation returns without stopping a task or writing a
completion report. Never adopt a task ID from a replacement watcher.

<!-- test-anchor: babysit-pr-terminal-owner-guard -->

```bash
if [[ "$BABYSIT_INTERNAL_TICK" == true ]]; then
  TERMINAL_AUTH_GENERATION="${TICK_GENERATION:-}"
else
  TERMINAL_AUTH_GENERATION="${MONITOR_GENERATION:-}"
fi
if [[ -z "$TERMINAL_AUTH_GENERATION" || "$TERMINAL_AUTH_GENERATION" == null ]]; then
  echo 'ERROR: terminal teardown has no authorizing generation; stopping no task.' >&2; exit 1
fi
TERMINAL_SNAPSHOT=$("$SESSION_STATE_SH" --get-json ".prs[\"$PR\"].babysit") || {
  echo 'ERROR: terminal watcher state unreadable; stopping no task.' >&2; exit 1; }
if ! printf '%s' "$TERMINAL_SNAPSHOT" | jq -e '
  . == null or (type == "object" and (.active | type == "boolean")
  and (.stop_requested == null or (.stop_requested | type == "boolean"))
  and (.cadence_transition == null or (.cadence_transition | type == "boolean")))' >/dev/null; then
  echo 'ERROR: malformed terminal watcher; stopping no task.' >&2; exit 1
fi
if printf '%s' "$TERMINAL_SNAPSHOT" | jq -e '. == null or (.active == false and .monitor_task_id == null)' >/dev/null; then
  echo 'TERMINAL_GUARD=already-stopped'
  exit 0
fi
if ! printf '%s' "$TERMINAL_SNAPSHOT" | jq -e --arg gen "$TERMINAL_AUTH_GENERATION" '.monitor_generation == $gen' >/dev/null; then
  echo 'TERMINAL_GUARD=lost'
  exit 0
fi
if printf '%s' "$TERMINAL_SNAPSHOT" | jq -e '.cadence_transition == true' >/dev/null; then
  echo 'TERMINAL_GUARD=cadence-transition'
  exit 0
fi
TERMINAL_GUARDED_JSON=$(printf '%s' "$TERMINAL_SNAPSHOT" | jq -c '.stop_requested=true') || exit 1
TERMINAL_RC=0
"$SESSION_STATE_SH" --cas ".prs[\"$PR\"].babysit=$TERMINAL_GUARDED_JSON" \
  --expect "$TERMINAL_SNAPSHOT" || TERMINAL_RC=$?
if [[ "$TERMINAL_RC" -eq 7 ]]; then echo 'TERMINAL_GUARD=lost'; exit 0; fi
if [[ "$TERMINAL_RC" -ne 0 ]]; then echo 'ERROR: terminal guard failed; stopping no task.' >&2; exit 1; fi
TERMINAL_TASK_ID=$(printf '%s' "$TERMINAL_SNAPSHOT" | jq -er '
  .monitor_task_id | select((type == "string" and length > 0) or
  (type == "number" and . >= 0 and floor == .))') || {
  echo 'ERROR: terminal Monitor identity missing; retained the owned stop guard.' >&2; exit 1; }
echo 'TERMINAL_GUARD=owned'
```

**Cancelling the poll remains required.** Only `owned` permits `TaskStop`, and only
for the captured `$TERMINAL_TASK_ID`; never reread an ID before the tool call. Bind
`TERMINAL_STOP_SUCCEEDED` only from that exact result. A failed stop retains the
owned guard and identity for diagnosis; report incomplete teardown and re-arm
nothing. `lost` or `cadence-transition` ends this old tick without touching the
winning watcher. `already-stopped` needs no task call and no state write.

After a verified exact stop, compare the captured guarded snapshot again while
clearing its identity and recording the delete advisory atomically. An intervening
replacement or dispatch revision is retained, never overwritten. Preserve a
non-null `dispatch_in_flight` marker in the snapshot rather than erasing work still
running in `/fixpr` or `/wrap`.

<!-- test-anchor: babysit-pr-terminal-owner-cleanup -->

```bash
if [[ "${TERMINAL_STOP_SUCCEEDED:-false}" != true ]]; then
  echo 'ERROR: exact terminal TaskStop not verified; retained the owned watcher.' >&2; exit 1
fi
TERMINAL_VALUE=$(printf '%s' "$TERMINAL_GUARDED_JSON" | jq -c \
  '.active=false | .monitor_task_id=null | .monitor_generation=null | .cadence_transition=false') || exit 1
TERMINAL_ACTION=$(jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{type:"delete",interval:"paused",at:$at}') || exit 1
TERMINAL_RC=0
"$SESSION_STATE_SH" --cas ".prs[\"$PR\"].babysit=$TERMINAL_VALUE" --expect "$TERMINAL_GUARDED_JSON" \
  --set ".prs[\"$PR\"].last_cron_action=$TERMINAL_ACTION" || TERMINAL_RC=$?
if [[ "$TERMINAL_RC" -ne 0 ]]; then
  echo "ERROR: terminal cleanup not verified (rc=$TERMINAL_RC); retained current state." >&2
  exit 1
fi
echo 'TERMINAL_CLEANUP=cleared'
```

Only `cleared` permits the successful terminal report. If exact stop or cleanup
failed, report `babysit-pr teardown incomplete` with the owned task and generation.
A2 refuses re-arm regardless of tick age while the stop-requested watcher remains active.
Any later summary-field persistence must compare this exact owned terminal result;
never write a summary into a newly re-armed watcher.

Persist the final summary fields below in the existing babysit state/handoff; render this full report only on an explicit status/verbose request. Default terminal output follows `final-wrapup-format.md`:

```
=== babysit-pr complete ===
PR:           #<PR>
Pre-flight:   <last tick's draft→ready + reviewers triggered, from $PREFLIGHT_SUMMARY_JSON; "clean" when no-op across ticks>
Final state:  <class>
Reason:       merged | hard-blocked | conflict-round-cap | closed-unmerged | blocker-tick-cap | stable-frozen | user-stop
Ticks:        <tick_count>
Dispatches:   <count> (/fixpr ×N, /wrap ×M)
Last dispatch: <skill> → <status>
Blocker:      <named blocker when hard-blocked / blocker-tick-cap / conflict-round-cap, else "none">
Conflict rounds: <conflict_streak> of <max_conflict_rounds> (omit when conflict_streak == 0)
```

**Conflict-specific terminal output:**

- **`conflict-round-cap`** (churn cap hit): after the standard summary, print:
  ```
  Conflict rounds attempted: <conflict_streak> (cap=<max_conflict_rounds>)
  Branch kept re-conflicting — resolve manually, then re-arm babysit.
  ```

- **`hard-blocked` with blocker `merge-conflict`** (default behavior, flag not set): after the standard summary, print:
  ```
  PR is CONFLICTING. Run /merge-conflict to classify hunks and resolve manually,
  or re-arm with --auto-resolve-conflicts to enable unattended simple-hunk resolution.
  ```

- **`hard-blocked` with blocker `merge-conflict-complex`** (auto-resolve mode, complex hunk found): after the standard summary, print the per-hunk report from the resolver verbatim — one entry per line:
  ```
  Complex conflict hunks (require human resolution):
    <file>: <location> — <reason>
    <file>: <location> — <reason>
    ...
  Rebase was aborted. Resolve the above hunks manually, then re-arm babysit.
  ```
  The per-hunk entries come from `complex_report` stored in `.babysit.last_dispatch.complex_report` (set in T4 on `CONFLICTS` return). Parse via `jq -r '.complex_report[] | "  \(.file): \(.location) — \(.reason)"'`.

---

## EXPIRY MODE

On a runtime that caps Monitor `timeout_ms` (the desktop app: 30 minutes, no
`persistent` parameter) the watch ends on its own and the thread gets **one**
expiry notice (Issue #2201). Re-arming on that notice is a required step, not an
inference — the procedure and its terms are in `.claude/reference/monitor-expiry.md`.

1. **Bind the notice.** Read `.prs["$PR"].babysit`. It is an **expiry receipt** only
   when the notice names the exact recorded `monitor_task_id`, `active == true` and
   `cadence_transition != true`. Capture the recorded `monitor_generation`. With
   `stop_requested == true` the receipt still binds but re-arms nothing: it stands in
   for T0's exact `TaskStop` of that ID (an expired task cannot be stopped again), so
   finish T0's termination and clear the watcher state. A notice that does not bind (another ID, a newer generation,
   a cleared watcher) is not a receipt: liveness is unknown, so take the existing
   stale path (A2 stale reclaim, or `/babysit-pr-stop` then `/babysit-pr`) — silence
   is not death.
2. **Terminal conditions first.** Run one tick (TICK MODE) under the captured
   generation. If it reaches T-END (merged/closed PR, hard blocker, `--max-iter`,
   stable-frozen, user stop), the receipt stands in for T-END's `TaskStop` of that
   exact ID: bind `TERMINAL_STOP_SUCCEEDED=true` and finish T-END. Re-arm nothing.
   If the tick instead reaches T5's cadence replacement (cadence changed or a new
   review deadline), do not let T5 attempt a `TaskStop` of the expired task: that
   replacement **is** step 3, run once with the receipt as its exact stop.
3. **Otherwise replace the watch through T5's cadence path** with the captured
   generation as `GATE_GENERATION`, `EFFECTIVE_MIN` equal to the recorded
   `cadence_effective_minutes`, and the recorded `armed_review_deadline` (0 if past)
   as `NEXT_REVIEW_DEADLINE`. Run the cadence guard block; in place of its
   `TaskStop`, the receipt counts as the successful exact stop of
   `$CADENCE_TASK_ID` — **only** when that equals the ID the notice named. Then arm
   with a fresh generation and publish/roll back exactly as T5 does.

The receipt satisfies the exact-stop requirement for that one ID and nothing else.
`babysit-tick-watchdog.sh` also runs at Stop, so a missed notice surfaces as a
"no persisted tick observed" notice on the thread's next Stop.

## Notes

- **Stop anytime:** `/babysit-pr-stop <PR>` sets `stop_requested=true`; the next tick's T0 terminates cleanly. See `.claude/skills/babysit-pr-stop/SKILL.md`.
- **One watcher per PR** — arm mode refuses a duplicate (A2).
- **Session-scoped by design.** The watcher dies with the session. A watcher left `active` by a session that ended is cleared at the next session start by `session-scheduling-reconcile.sh`, so `/pr-status` never reports a watcher that is not running.
- **One persistent Monitor per PR** — arm mode refuses a duplicate and stores the task ID for stop/re-arm.
- **Monitor mode:** while a dispatch subagent is in flight, the parent follows `monitor-mode.md` (orchestration only, ≤5-min heartbeat). The per-tick heartbeat satisfies the heartbeat requirement.
- **Post-merge install:** after this skill lands on `main`, symlink it globally via the skills worktree per `skill-symlinks.md`.
