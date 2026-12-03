# Subagent Context

> **Always:** Spawn subagents via custom agent definitions in `.claude/agents/` (see "How to Spawn Subagents" below). Permission mode is inherited or set in frontmatter. Set `model` explicitly at every call site per Model Selection below. Use phase decomposition (A/B/C). Write handoff files on phase completion (see `handoff-files.md`). Print Structured Exit Report before every subagent exit (see `phase-protocols.md`). Arm the silence ceiling in the same step as the spawn (`scheduling-reliability.md`).
> **Ask first:** Respawning a crashed/no-handoff subagent — tell the user what happened first; exhaustion with valid handoff auto-respawns ("Always do"). A subagent killed by an account usage limit is neither: it parks and wakes, unasked (`subagent-thread-limit-park.md`).
> **Never:** Summarize rules for subagents. Spawn without an explicit `model` parameter. Fire-and-forget subagents.

## How to Spawn Subagents

Use `.claude/agents/` definitions. Custom `subagent_type` agents automatically inherit the project CLAUDE.md hierarchy + `.claude/rules/*.md` — no manual rule injection needed. Every Agent call must include:
1. `subagent_type`: `phase-a-fixer`, `phase-b-reviewer`, `phase-c-merger`, `pm-worker`, or `researcher`. **Precondition:** resolution requires the `name:` frontmatter field and a session started (or restarted) after the file exists — see `.claude/agents/README.md`.
2. Explicit `model` (see "Model Selection").
3. Runtime context: PR/issue/branch, repo, handoff path, HEAD SHA, reviewer, optional pre-fetched findings.
4. The verbatim `SAFETY:` block from `safety.md` — kept as a deliberate safety-critical restatement even though it is inherited.
5. The verbatim `MINDSET:` block from `safety.md` — same rationale (try CLI/browser before handoff — see "Capability Discovery") — and `QUESTIONS:` from `human-queue.md`.
6. Same step, but not part of the call: arm the silence ceiling (`scheduling-reliability.md`).

See `.claude/agents/README.md` for the full placeholder reference and spawning examples.

### Fallback: Explore/Plan and Non-Custom Spawns

Any spawn that does NOT use a `.claude/agents/` definition — built-in Explore/Plan, a bare `general-purpose` call, or a custom type the session has not registered (`Agent type '<name>' not found`) — gets the verbatim SAFETY/MINDSET/QUESTIONS/SKILLS blocks pasted manually, plus the role-specific procedure from `.claude/reference/phase-decomposition.md`. **Never paste the full CLAUDE.md + rules corpus.** Causes and rationale: `.claude/reference/phase-decomposition.md` §Non-custom spawns.

## Model Selection

**Run-mode selection (every spawn).** Choose the cheapest suitable available
model. Run `.claude/reference/task-model-routing.md`'s dispatch block per task/phase:
the run mode (`default`, `speed`, `cheap`) and issue tier give a recommended starting
point; you decide what suits this task, recording a one-line `parent_choice` reason
when you depart from it. Owner pins, Fable rules, permissions and gates still
bind. Persist request and decision through scoped
state helpers before dispatch; failed writes launch nothing. Pass the chosen alias
explicitly; frontmatter is a cheap fallback.

Retries keep their tier while producing useful evidence. You may move a
retry after one unsatisfactory attempt, with a reason; the table's thresholds
(speed: one failure; default/cheap: two equivalent failures or poor-patch churn)
force reconsideration. Preserve discoveries, local checks, batched changed pushes,
independent review and merge gates. Store actual cost or unknown; routine retries stay silent.

**`effort` is per-launch for non-fork agents (≥2.1.292) and is not routed** — prompts never set it; with none set, session effort applies only on the parent's model (`agent-launch-mode-effort-check-2026-12.md`). **Set model at spawn, never mid-session** (`token-efficiency-audit-2026-07.md` §FU-4).

## Phase Transition Autonomy (Quick Reference)

**Always do:** follow `cr-local-review.md` and `cr-github-review.md` through review, push, PR creation, polling and fixes. Follow `phase-protocols.md` for A/B/C transitions, merge readiness, acceptance checks and limit-parked or exhausted agents. The crash exception is in Ask first above. Keep review procedures in their owning rules.

## Token/Turn Exhaustion Protocol (MANDATORY)

Follow `handoff-files.md` §Token Exhaustion Handoff. The parent auto-launches a replacement on a valid handoff.

## Task Decomposition

Give each subagent one phase with explicit exit criteria. **A/B/C decomposition:** procedures in `.claude/agents/phase-{a,b,c}-*.md`; step details: `.claude/reference/phase-decomposition.md`; rationale: `.claude/reference/too-big-recalibration-2026-07.md`.

**Phase C:** Do not duplicate `/wrap` logic; its session-sweep output is **advisory only — never block a merge on a sweep finding**.

**Orchestration:**

- **Transitions:** the parent may launch Phase A in parallel across PRs. For cleanup, successor deadlines and verification, follow `phase-protocols.md`.
- **Ceiling:** the run mode's width from `active-work-cap.sh --width` (default and speed 15 unless configured; cheap `CHEAP_MODE_WIDTH`, default `PIPELINE_CEILING`, may be lower) CR-polled PRs, never over the repo-wide `active_work_cap` (`min()` governs, never raises — `active-work-cap.md`); past CR's hourly cap expect `no_reviewer`. Refill when below — `CLAUDE.md` "KEEP THE PIPELINE FULL".
- **Scope:** counts only PRs you authored (`@me`); a collaborator's or bot's PRs never enter it (contention is context, never a gate).
- **Overflow:** past-ceiling work **queues inline, never becomes a thread chip** (slots: `.claude/skills/subagent/SKILL.md` Step 7).
