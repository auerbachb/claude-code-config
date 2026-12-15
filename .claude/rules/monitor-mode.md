# Monitor Mode and Recovery

> **Always:** Enter monitor mode while subagents are active. Arm the silence ceiling when background work starts (`scheduling-reliability.md`). Record subagent failures; surface owner-action blockers and exhausted recovery. Recover state after compaction.
> **Ask first:** Breaking monitor mode for an explicit user request: warn that monitoring pauses.
> **Never:** Do substantive work while subagents are active. Let a stalled PR go unreported. Ask permission to monitor.

## Dedicated Monitor Mode

**Entry:** any active subagent, or non-empty `active_agents` in `session-state.json`. **Exit:** all subagents complete or failed, pending B/C launches executed, state updated.

While active, the parent only orchestrates: poll subagents, verify outputs, run phase transitions, refill free capacity, update state. Code edits, issue/PR creation and source analysis go to subagents or scripts (`.claude/reference/lean-orchestrator.md`). Message only on blockers, decisions or failures.

If the user asks for substantive work, say that monitoring of N PR(s) pauses, do it, then re-enter monitor mode.

## Monitor Loop — Per-Cycle Checklist

Every ~60s, in order:
1. Process completed subagents and parse exit reports.
2. Run phase transitions (`phase-protocols.md`), including transitions stalled in `session-state.json`.
3. For each session PR still on `reviewer == cr`, run `.claude/scripts/escalate-review.sh <PR_NUMBER>` and act on its `STATUS=` verdict.
4. Below the pipeline ceiling, refill: queued chain heads, then `/pm` Step 3.4's backlog pass (under `/pm` only).
5. Emit per `scheduling-reliability.md` §Mandatory Pre-Exit Checklist item 2.
6. Investigate stale agents: >15 min Phase A, >10 min Phase B, >5 min Phase C.
7. Before ending the turn, confirm the ceiling is armed: `bgwork-ceiling.sh --check`.

## Subagent Health Monitoring

Poll every cycle. Record a failure with PR/issue, phase, failure mode and remaining work, and recover automatically when authorized. Verify outputs before marking complete (`gh pr view` for pushes, replies for feedback). Respawn: crash asks, exhaustion auto, limit-parked parks and arms a wake (`phase-protocols.md` §Limit-parked).

## Liveness

Rules: `scheduling-reliability.md` §Mandatory Pre-Exit Checklist. Parent freshness is not child progress. `CHILD STALL SUSPECT` from the ceiling tick asks for investigation; it never proves a crash or authorizes a stop or respawn. Missing evidence stays `CHILD PROGRESS UNKNOWN`. Mechanism: `bgwork-ceiling.md`. Closing message: `final-wrapup-format.md`.

## Post-Compaction Recovery

If a summary references prior work you do not remember, recover before anything else:
1. Rerun session-start checks.
2. Read `session-state.json`, then the handoffs; reconcile each open PR on GitHub (all 3 endpoints, `cr-github-review.md`). Re-arm a usage-limit park's wake only for an unexpired `rolling_window` park (`subagent-thread-limit-park.md` §6).
3. Per polled PR: `polling-state-gate.sh <N> --verify-state`, then `polling-state-gate.sh <N>`.
4. Reconcile PR, HEAD, reviewer and pending work; check stale agents and stalled transitions; launch as needed.
5. Resume silently unless recovery shows a blocker, failure or decision.

## PM Monitoring Recovery

If `monitoring_active=true`, or passive mode has non-empty `prs`/`active_agents`, rebuild from `prs`, `active_agents`, handoffs and GitHub.

- No workers left → `monitoring_active=false`.
- `/pm` monitoring is passive: never restart a Monitor for `/pm`; fleet monitoring belongs to `/pr-monitor-and-manage`.
- Jobs in `polling_jobs[]` recover per that skill's contract (`pm-monitoring-decision.md`); log drops in `polling_failures[]`.
