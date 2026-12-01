# Agent launch mode and effort check (Issue #2345)

Checked 2026-12-01 before editing launch instructions. This session is a Cursor cloud agent. It cannot read the Claude Code Agent tool schema, and it did not spawn a phase agent.

## Gate

Both claims have a source, and no checked source contradicts them. The launch-instruction edits proceeded. Runtime permission settings were not changed.

| Claim | Status | Why |
|---|---|---|
| The Agent tool's `mode` parameter reads "Deprecated; ignored" | filer-reported | The filing session recorded that tool text. This session has no Claude Code Agent tool definition to re-read. |
| An unset permission mode is inherited, and a parent in `bypassPermissions`, `acceptEdits`, or `auto` ignores a child `permissionMode` | verified | Sub-agents documentation, retrieved 2026-12-01. Consistent with a launch `mode` argument changing nothing under this repo's `defaultMode`. |
| Plugin subagents ignore `permissionMode` | verified | Same documentation page. |
| A parent in `plan` keeps the child in plan mode | verified | Same documentation page. |
| The Agent tool accepts a per-launch `effort` for a non-fork subagent on Claude Code ≥ 2.1.292 | verified | Sub-agents documentation and the v2.1.292 release note. |
| Effort values include `low`, `medium`, `high`, `xhigh`, `max` | verified for the frontmatter field | The documentation lists those values on the `effort` field and says available levels depend on the model. It does not print a separate list for the invocation parameter. |
| With no effort set, session effort applies only when the child runs on the parent's model | verified | Same documentation page, after `CLAUDE_CODE_EFFORT_LEVEL`, the spawning subagent's effort, and `CLAUDE_CODE_SUBAGENT_EFFORT`. |
| Prompt text is not a documented effort control | verified | The page lists the invocation parameter, frontmatter `effort`, and the environment variables above. It does not list prompt text. |

## Sources

`{kind, ref, checked_at}`

- `{doc, https://code.claude.com/docs/en/sub-agents, 2026-12-01}` — permission-mode inheritance and parent override, plugin `permissionMode` ignored, plan-mode lock, non-fork per-invocation `effort` (Claude Code ≥ 2.1.292), precedence `CLAUDE_CODE_EFFORT_LEVEL` > invocation `effort` > frontmatter `effort`, and the same-model condition for session effort. Status: verified.
- `{release, https://github.com/anthropics/claude-code/releases/tag/v2.1.292, 2026-12-01}` — "Added an `effort` parameter to the Agent tool, so Claude runs a sub-agent at the effort level you ask for." Published 2026-10-06. Status: verified.
- `{tool-schema, Claude Code Agent tool definition, 2026-11-13}` — filer-reported in Issue #2345: `mode` reads "Deprecated; ignored" and an `effort` parameter exists. This session could not re-read it. Claude Code version of that session was not recorded. Status: filer-reported.
- `{local, rg over this repo for a 2026-11-13 harness-audit report, 2026-12-01}` — no report file. Issue #2341 merged on 2026-11-14 and deleted the `harness-audit` skill. Status: verified absence.

## Decisions

**Effort routing: no change.** `model-route.sh` / `model-route.py` stay model-only. A caller may pass `effort` on a non-fork launch when the task needs it. Routing does not pick the level. A router that emitted effort would be a new policy, and this issue asks for an accurate statement.

**Agent `permissionMode`: no change.** The six definitions under `.claude/agents/` keep inheriting the parent mode. None declares `permissionMode`. The implementation task for Issue #2345 said not to change runtime permission behavior, so no definition-level field was added. Under this repo's `permissions.defaultMode` of `bypassPermissions`, the documented parent override would ignore that field anyway.

## Left unchanged on purpose

- `global-settings.json` `permissions.defaultMode`.
- `repo-audit-2026-05.md` and `global-settings-hotspot-decision.md` (historical records of that default).
- `token-efficiency-audit-2026-07.md`.
- `chip-launching.md` (its effort line is the chip header, a different interface).
- The audit's "what not to change" list: the authorship guard, `.env` rules, destructive-command bans, the paid-review gate, and quota authority. `safety.md` changed by one line, the Subagent Warning introduction. The SAFETY block is unchanged.
- Issue #2341's deleted skills (`pm-forgotten-pr`, `harness-audit`) are absent on this base. The same launch instruction in `.claude/skills/pm/modules/flow/forgotten-prs.md` was removed.

## Smoke test

Not run. This session has no Claude Code Agent tool, so it could not spawn `phase-b-reviewer` without `mode` and record an effective model or tool list.
