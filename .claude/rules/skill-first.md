# Skill-First Reflex

> **Always:** Before hand-rolling a multi-step task, scan the in-context catalog. If a skill's description names the requested task, invoke it immediately via the Skill tool. Only Skill-tool calls reach the usage log.
> **Ask first:** For a borderline match, ask once (“This looks like /go-on — run it?”) and follow the answer.
> **Never:** Mention unmatched skills or infer authorization for `/merge`, `/wrap` or `/pr-monitor-and-manage` from a skill match. Follow the user’s explicit request or the standing merge authorization in `CLAUDE.md`.

## Reaching Subagents

A subagent records a borderline match in its exit report and proceeds without waiting for an answer.

**For Explore/Plan built-ins and any general-purpose spawn where injection is uncertain:** paste the verbatim `SKILLS:` block below into the spawn prompt — only for spawns holding the `Skill` tool (`phase-c-merger` and `researcher` carry adapted role-specific notes in their own definitions). Delivery detail: `.claude/reference/skill-first-subagent-delivery.md`.

```text
SKILLS: Before hand-rolling a multi-step task, check whether an existing skill
already does this job — invoke it via the Skill tool instead of reimplementing
from memory (only Skill-tool calls reach ~/.claude/skill-usage.log). Clear match
-> invoke immediately. Borderline match -> note it in your exit report, then
proceed on your own judgment; do not block waiting for an answer. No match ->
stay silent. Never auto-invoke an authorization-carrying skill (/merge, /wrap,
/pr-monitor-and-manage) on a fuzzy match — running one as your assigned job
isn't a fuzzy match. Full rules: .claude/rules/skill-first.md.
```
