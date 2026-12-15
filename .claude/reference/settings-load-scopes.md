# What loads where: local, cloud and Project-thread sessions (issue #2804)

Decision record and lookup table for the safety set committed in this repo's
`.claude/settings.json`. Not auto-loaded; read on demand.

## Why the project file carries a safety set

Every hook and permission rule this config ships lives in `global-settings.json`,
which `setup.sh` merges into `~/.claude/settings.json` on a laptop. A cloud
session never reads that file. A cloud session on 2026-12-15 had no
`~/.claude/settings.json` at all, so the `.env` guard, the linter-config guard
and every deny rule were missing while the rules still said they were in force.

The repo's own `.claude/settings.json` now carries the minimum safety set:

- the safety `permissions.deny` entries from Issue #2803 (secret reads, credential
  folders, `git clean`);
- `env-guard.py` and `config-protection.py` as `PreToolUse` hooks, registered
  through `"$CLAUDE_PROJECT_DIR"` so they resolve inside whichever clone or
  worktree the session opened;
- the existing `claudeMdExcludes` key, unchanged (`double-loading-fix.md`).

`.github/scripts/project-settings-safety-lint.sh` keeps this list equal to the
canonical safety list and checks the hook registrations.

## What loads where

Checked against the Claude Code docs on 2026-12-15 (settings: "Settings in
cloud sessions"; projects: "What threads pick up from your repositories").

| Source | Local session (installer ran) | Local fresh clone (no installer) | Single-repo cloud session | Claude Code Project thread (cloud) |
|---|---|---|---|---|
| `CLAUDE.md`, `.claude/rules/` | Loaded | Loaded | Loaded | Loaded at thread start |
| Skills, agents, commands under `.claude/` | Loaded | Loaded | Loaded | Loaded |
| `~/.claude/settings.json` (template hooks, deny rules, `bypassPermissions`) | Loaded | Absent | Absent | Absent |
| Repo `.claude/settings.json` deny rules | Applied | Applied | Applied | **Not applied** |
| Repo `.claude/settings.json` hooks | Run | Run, after workspace trust | Run | **Not run** |
| Server-managed settings (claude.ai admin) | Applied | Applied | Applied | Applied |

Deny and ask rules from a project file apply right away; project `allow` rules
wait for workspace trust (settings docs, "A committed key doesn't reach
teammates"). This repo's trust-flag repair (`trust-dialog-fix.md`) sets the
trust flags on every known project entry, so an installed laptop trusts new
worktrees after the first response. A fresh clone with no installer gets the
trust dialog once.

### Project threads

In a Project thread the committed rules do nothing: the docs say a cloud thread
loads `CLAUDE.md`, rules, skills and agents but not the repository's
`.claude/settings.json` hooks, permission rules or `env`. There the backstops are
server-managed settings, the cloud environment's network policy, and GitHub's own
protections (branch protection, required reviews). Running the thread as a
Remote Control session on the laptop brings the laptop's hooks and rules back.

## Guards never run twice locally

On an installed laptop both registrations exist: the user-scope one points at
the root repo's copy and the project one at `$CLAUDE_PROJECT_DIR`. The commands
differ, so Claude Code's same-handler de-duplication does not merge them.

**Choice:** the project registration passes `--project-scope`. With that flag a
guard exits 0 at once when `~/.claude/settings.json` (or `$CLAUDE_CONFIG_DIR`)
registers an existing copy of the same guard under `PreToolUse`, with a matcher that covers every guarded tool
(`.claude/hooks/lib/hook_scope.py`). The user-scope copy then does the blocking.

**Why not gate on `CLAUDE_CODE_REMOTE`:** that variable is only set in cloud
sessions, so a fresh local clone without the installer would get no guard at
all. The scope check covers cloud, fresh clone and installed laptop alike.

**Fail direction:** an unreadable settings file, `disableAllHooks`, or a user
registration whose script path no longer exists all mean the project copy runs.
A guard running twice is harmless; running zero times is not. Tests:
`tests/test_hook_scope.py`.

## Limits

- `permissions.defaultMode` values `auto` and `bypassPermissions` do not take
  effect from project settings, so the project file adds deny rules and hooks only.
- A session with several repositories in an Anthropic-hosted environment reads
  only `enabledPlugins` and `extraKnownMarketplaces` from each repository's
  `.claude/settings.json`.
- Managed settings with `allowManagedPermissionRulesOnly` ignore the project
  deny rules.
- Open: whether `repo-bootstrap.sh --apply` should install the same minimum set
  into other repos is a separate issue.
