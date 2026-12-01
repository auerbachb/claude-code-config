# Thread Default Model Decision (#2604)

## Decision

The shared config adopts a cheaper thread default, with a manual premium choice at thread start.

- The thread default is `sonnet` (`global-settings.json` `model`).
- The sub-agent fallback is `haiku` (`env.CLAUDE_CODE_SUBAGENT_MODEL`).
- The starting effort for orchestration threads is Medium. An orchestration thread is one that runs `/pm`, monitoring, or bookkeeping.
- The user sets the model and the effort at thread start and never switches either mid-thread. A chip-guard picker switch that happens before any other work is part of thread start (`chip-launching.md`). A routed escalation starts a new worker context and does not change the parent thread (`task-model-routing.md`).
- The user selects Opus at thread start for planning, hard debugging, and rules or orchestration changes. An orchestration change edits rules, `CLAUDE.md`, or orchestration code, and keeps the `/start-issue` recommendation for that work: Opus at Extra. Ordinary single-issue coding stays on that skill's Sonnet / Low recommendation. The settings change does not replace those lines.

## Rationale

Three options were compared. Premium everywhere is the previous template: the thread default and the sub-agent fallback were both `opus`. A cheaper default with a manual premium choice at thread start is the option adopted above. `opusplan` is the built-in plan-on-Opus / execute-on-Sonnet mode.

The parent thread's mechanical turns are the cost this decision moves. The figures below are this repo's own reports. Each one is dated and limited. This note claims no measured savings.

**Two-session parent baseline** (`orchestrator-cost-baseline-2026-11.md`, sessions of 2026-11-16). Two completed `/pm` sessions, both on a Fable parent. Parent tokens, four fields, known subtotal: 265,711,131 and 275,551,601. Changed-nothing turns: 22 and 23. In the ranked parent classes, cached reads are nearly the whole sum. The changed-nothing class is 11,526,545 cached reads of 11,579,728 tokens in the first session and 16,764,814 of 16,813,846 in the second; the other ranked classes in those tables have the same shape. Limits: the baseline has no dollar cost. It has two sessions only, and both parents are Fable. The repo has no Sonnet-versus-Haiku parent comparison. Token share and dollar share are different quantities.

**Historical price ladder** (`token-efficiency-audit-2026-07.md`, 2026-07-28). The audit records Haiku at $1/$5, Sonnet at $3/$15, and Opus at $5/$25 per million tokens, and cache reads at about 10% of the input price. That is the ladder the audit cited. It is not a price check on the day of this decision, and it is not a dollar cost for the baseline sessions.

**Cache guidance** (same audit, 2026-07-28, adopted). Set the model and the effort at session start. Each model keeps its own cache, so a mid-thread switch cold-starts the new model and the re-read often costs more than staying put.

**Poller caution** (same audit, FU-4 evaluation, 2026-08-05). Running a whole monitor session on a cheaper tier was rejected: dispatch judgment (`hard-blocked`, `merge-ready`, escalation routing) could be misrouted, and one misrouted hard-blocked PR is a false economy. `/start-issue` already recommends Sonnet for ordinary work. Haiku has no parent-thread comparison in this repo, so it is not the thread default. Sonnet is one rung below Opus on the recorded ladder and does not take that dispatch-judgment risk.

**Sub-agent fallback.** The router cost ladder is Haiku, then Sonnet, then Opus (`task-model-routing.md`). The cheapest choice that ladder can make is Haiku, including cheap mode, where every issue tier starts on Haiku. A Sonnet fallback would cost more than the router's choice whenever Haiku is eligible. Haiku does not. Routed workers still receive an explicit model, so router behavior is unchanged. Custom agent frontmatter is already `haiku`.

**Scope that stays as it is.** Owner pins, the per-spawn router, agent frontmatter, and chip `**Model:**` / `**Effort:**` lines are unchanged. Run modes (Issue #2428, `run-modes.md`) set each launched worker's starting tier. They do not set the thread itself.

**Runtime.** Before Claude Code 2.1.251 the environment fallback overrode the invocation model and the definition frontmatter. The July–August records in `subagent-model-audit-2026-11.md` match that ordering; the version history for those months is not in the records, so the cause is an inference the audit already labels. The router preflight blocks routing unless the runtime is at least 2.1.251 and `CLAUDE_CODE_SUBAGENT_MODEL_FORCE` is explicitly false (`task-model-routing.md`). The fallback does not change the built-in Explore and Plan agents. A definition that sets its own `model` never reaches the pin.

**Existing installs.** `setup.sh` seeds a missing `model` and a missing `env.CLAUDE_CODE_SUBAGENT_MODEL`. A value the owner already set is kept. An owner who already has `opus` keeps it until they edit `~/.claude/settings.json` by hand.

**Starting effort.** The template has no effort key. Seeding `CLAUDE_CODE_EFFORT_LEVEL` would override sub-agent frontmatter and invocation effort, so it is not added. Medium is the recommendation the user sets on the effort picker when the orchestration thread starts.

## Explicitly Rejected

**Premium everywhere.** The previous template pinned the thread and the fallback to Opus. The baseline parent sessions spent 265,711,131 and 275,551,601 tokens, mostly cached reads, including 22 and 23 changed-nothing turns, on a Fable parent. Leaving the pin on Opus keeps every mechanical turn on the premium family. Rejected. No dollar saving is claimed for the move to Sonnet.

**`opusplan`.** The Claude Code model-configuration page documents this alias for the terminal: Opus while plan mode is active, then an automatic switch to Sonnet for execution (`/model`, `--model`, and the settings `model` field). That switch is inside one session, so the per-model cache cold-starts, which the 2026-07-28 cache guidance rejects. Desktop support is unknown for Desktop threads. The Desktop application docs describe a model picker and do not document the alias or the automatic switch (both pages checked 2026-12-01). Documented for the terminal.

## Follow-up measurement

Issue #2457's before/after method, kept separate from the pending premium-parent after-numbers in `orchestrator-cost-baseline-2026-11.md` and `lean-orchestrator.md`. On later Sonnet-parent `/pm` sessions, run `orchestrator-cost-report.sh --session ID --json` and `spend-telemetry-report.sh --days 30`. Record the model, the effort, the workload, and the coverage for each session. An incomplete share is reported as unknown.

## References

- Issue #2604 — this decision
- Issue #2428 — run modes for launched pipelines, not the thread
- Issue #2457 — the before/after measurement method
- `orchestrator-cost-baseline-2026-11.md` — the two-session parent baseline
- `token-efficiency-audit-2026-07.md` — the July price ladder, the cache guidance, and the poller caution
- `task-model-routing.md` — the cost ladder and the runtime preflight
- `subagent-model-audit-2026-11.md` — resolution order, Explore and Plan, and the pre-2.1.251 inference
- `lean-orchestrator.md` — pending premium-parent after-numbers, kept separate
- `run-modes.md` — worker tiers, not the thread default
- `.claude/skills/start-issue/SKILL.md` — Sonnet/Low, Opus/High, and Opus/Extra recommendations, unchanged
- `chip-launching.md` — chip `**Model:**` / `**Effort:**` lines and the picker switch at thread start
- [Model configuration](https://code.claude.com/docs/en/model-config) — `opusplan` on the terminal, checked 2026-12-01
- [Desktop application](https://code.claude.com/docs/en/desktop) — no `opusplan` alias, checked 2026-12-01
