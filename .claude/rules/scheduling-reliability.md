# Scheduling Reliability

> **Always:** Use a persistent `Monitor` for user-facing "poll every N" requests — including the default in-flight-PR watch (`CLAUDE.md`). Run the pre-exit checklist. Record polling state in `session-state.json`. Monitors expire: use maximum `timeout_ms` (`persistent: true` only if listed); re-arm on each expiry notice until the workflow ends (`monitor-expiry.md`).
> **Ask first:** Never — scheduling reliability is autonomous.
> **Never:** Use `CronCreate`, dynamic `/loop`, or chained one-shot `ScheduleWakeup` calls for a recurring user-facing poll. Promise to "check back in N minutes" without an active `Monitor`. Exit a wake-up turn without confirming the monitor is live and the last tick fired. Leave background work running with no ceiling armed.

This file covers between-turn polling; **background work in flight is a polling context too**. In-turn silence is default (CLAUDE.md #3); the bgwork-ceiling backstop is the liveness signal.

## Tool Selection Decision Tree

| User request / context | Primitive |
|------------------------|-----------|
| Recurring: "poll/check/watch every N", "keep running /skill" | **`Monitor`** |
| Wall-clock cadence, ≥3 concurrent polls | **`Monitor`** |
| One-shot "wake me in N minutes" | `ScheduleWakeup` — single tick only |
| Declared leave time ("I'm out at 7 PM") | **`/leave-by`** — arms the window; declared also arms a `Monitor`, elicited none |
| Background work in flight (subagent, background process, watcher) | **ceiling watch** — `bgwork-ceiling.sh --arm-command` → `Monitor` |

## Declared Leave Times

Routing only; `/leave-by` owns the source gate, countermand, and check-in wording.

- Route a wall-clock stop stated in chat to `/leave-by`, from **any** orchestration thread. Arming one is not becoming a `/pm` thread. Only a live user message arms, changes, or cancels one; a message during the runway **re-plans**.
- **With none armed, ask** (#1679): attended threads elicit it via `/leave-by --elicit` before the first new-pipeline launch; an overrun asks once per issue per deadline. Never headless, in `/pm day`/`--window`, or at phase transitions.
- The deadline is repo-scoped (`.window.deadline_epoch`); read it through `session-state.sh` and decline over-running pipelines at every launch (`/subagent` Step 7, `phase-protocols.md` §Launch gate) against the pause point `deadline_epoch − lead_minutes×60`.
- **At session start and after compaction, recover it explicitly** — `--session-view` projects no `.leave`, so an unrecovered declaration dies with its Monitor and the wind-down never fires. Run `/leave-by` Step 11 whenever `.repos["<key>"].leave` exists.

Mechanism and rationale: `.claude/reference/leave-time.md`.

## PM Monitoring Primitive

Division (`.claude/reference/pm-monitoring-decision.md`):

- `/pm` creates no polls; `/pm day` owns one repo `Monitor`, excluding `/pr-monitor-and-manage`.
- `/pr-monitor-and-manage` owns PR-fleet between-message polling (`Monitor`, including `--auto-wake`).
- `CronCreate` — **never**: see contract below.

Skill-owned polling updates `session-state.json` per skill's contract; stale state → `monitor-mode.md` PM Monitoring Recovery.

### Recurring scheduler contract (authoritative)

**CronCreate is unreliable** — reproducibly zero ticks under common usage (#914, #924) — and **session-only and in-memory**: `durable` has **no effect**, nothing survives a session boundary. Use `Monitor`; **durable work belongs in on-disk state, not a job.** A durable scheduler exists (`mcp__scheduled-tasks__*`); why we decline it: `.claude/reference/cross-session-durability.md`. Failure-mode detail: `.claude/reference/scheduling-failure-modes.md` Pattern 7.

## Mandatory Pre-Exit Checklist for Polling Turns

Before any polling turn ends (`Monitor`, legacy one-shot, or a turn ending with background work in flight), verify all three:

1. **Next tick scheduled — and ticking?** Presence is not liveness: a listed job can produce zero ticks (Pattern 7); confirm `babysit.last_tick_at` is within its interval.
   - `Monitor`: verify its task is active and its command emitted the latest expected tick.
   - Legacy `ScheduleWakeup`: confirm this turn's next-tick call returned cleanly; never chain it — switch to `Monitor`.
   - Background work: `bgwork-ceiling.sh --check` passes; else arm the hook advisory's exact command.
2. **Any explicit status request, owner-action blocker, safety event, decision, verified stall, unknown health, or stopped/exhausted recovery?** Surface it immediately, even when the owner cannot repair the underlying service. Honor requested periodic reports; otherwise stay silent. Record and handle recoverable failures. The clean merge line still emits; file-write counts, refill picks, first/resume ticks never trigger output; TABLE FLOOR lines do (`decision-only-output.md`).
3. **Monitoring state recorded?** Update `~/.claude/session-state.json` with tick time, next expected tick, and watermarks (last review ID, last HEAD SHA, etc.). See `handoff-files.md`.

## Stable-State Backoff

Hash each tick's `(head_sha, cr_state, bugbot_state, greptile_state, ci_blocking_conclusions_sorted, blocker_kind)` into `prs.{N}.digest_streak` (exclude free text). Widen at ≥3 to `max(15m, 3×base)`; 51–75m narrows to 45m (`prompt-cache-expiry.md`). At ≥9, keep polling pending CI/review, stop known frozen PRs, and pause `/pm day` resumably. Stop on user input required. Cap the next tick at `eligible_at` while `window_running`. Resume base cadence on progress. The advisory hook sees Bash calls only. Ceiling watches stay separate.

## Failure Recovery

On a dropped tick: re-establish with `Monitor`; record in `polling_failures[]`; if new, append to `.claude/reference/scheduling-failure-modes.md`.

Monitor mode: `monitor-mode.md`; ceiling mechanism and rationale: `.claude/reference/bgwork-ceiling.md`.
