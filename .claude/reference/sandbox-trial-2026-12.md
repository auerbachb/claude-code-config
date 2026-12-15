# Shell Sandbox Trial (Issue #2806)

Reference for Issue #2806. Not auto-loaded.

**Status: candidate drafted; macOS trial outstanding.** Nothing here is seeded by
`setup.sh` yet. `global-settings.json` carries no `sandbox` block until the trial
below passes. Docs checked 2026-12-15:
[overview](https://code.claude.com/docs/en/sandboxing),
[setup](https://code.claude.com/docs/en/sandbox-setup),
[reference](https://code.claude.com/docs/en/sandbox-reference),
[settings](https://code.claude.com/docs/en/settings-reference#sandbox).

## Why the defaults do nothing for us

The template sets `permissions.defaultMode: "bypassPermissions"`. Per the
sandbox reference, in that mode:

- a command that fails in the sandbox can be **retried unsandboxed with no prompt**, and
- a command can **connect to any host you haven't allowed with no prompt**.

So `sandbox.enabled: true` alone only makes the first attempt fail; the agent can
simply rerun it outside. The sandbox only constrains this harness with both of:

- `sandbox.allowUnsandboxedCommands: false` (strict mode: no unsandboxed retries), and
- `sandbox.network.strictAllowlist: true` (unlisted hosts refused, not prompted).

`strictAllowlist` is user- or managed-scope only: it has no effect in a
project's `.claude/settings.local.json`. The trial therefore loads the candidate
with `claude --settings <file>`, which leaves `~/.claude/settings.json` and
every other running session untouched.

## Candidate policy

```json
{
  "sandbox": {
    "enabled": true,
    "failIfUnavailable": true,
    "allowUnsandboxedCommands": false,
    "autoAllowBashIfSandboxed": false,
    "excludedCommands": [],
    "filesystem": {
      "allowWrite": [
        "~/.claude/session-state.json",
        "~/.claude/session-state.json.lock",
        "~/.claude/handoffs",
        "~/.claude/logs",
        "~/.claude/script-usage.log",
        "~/.claude/skill-usage.log",
        "~/.claude/skills-worktree",
        "/private/tmp"
      ],
      "denyWrite": ["~/.claude/skills-worktree/.claude/hooks"]
    },
    "credentials": {
      "preset": "standard",
      "files": [
        {"path": "~/.config/gh", "mode": "deny"},
        {"path": "~/.netrc", "mode": "deny"},
        {"path": "~/.npmrc", "mode": "deny"},
        {"path": "~/.docker/config.json", "mode": "deny"}
      ]
    },
    "network": {
      "strictAllowlist": true,
      "allowedDomains": [
        "api.github.com",
        "github.com",
        "codeload.github.com",
        "objects.githubusercontent.com",
        "raw.githubusercontent.com",
        "registry.npmjs.org",
        "pypi.org",
        "files.pythonhosted.org"
      ]
    }
  }
}
```

Per-entry rationale:

| Entry | Why |
|-------|-----|
| `session-state.json` + `.lock` | `session-state.sh` takes a `mkdir` lock at `<state-file>.lock` and commits in place; granting the whole `~/.claude` folder would let a script rewrite settings and hook registrations. |
| `handoffs`, `logs`, `*-usage.log` | Handoff, `/wrap` and script-usage writes. |
| `skills-worktree` | Session-start sync and post-merge refresh. Its hooks folder stays write-denied, because hooks run **outside** the sandbox and a sandboxed write there would escape on the next event. |
| `/private/tmp` | `pr-state.sh` and several tests use literal `/tmp`; on macOS that is `/private/tmp`. `$TMPDIR` is writable by default. |
| Sibling worktrees | Not listed: `/start-issue` creates worktrees under the clone's `.claude/worktrees/`, which is inside the working directory. |
| `~/.ssh`, `~/.aws`, `~/.gnupg`, cloud CLIs | Already hidden by the `standard` credential preset (Claude Code v2.1.341+). Kept implicit. |
| `~/.config/gh` | Issue #2803 asks for it. **Open:** `gh` reads its token here unless it is in the Keychain. If the trial shows `gh api` failing, the token must come from the Keychain instead; the deny is not relaxed. |
| `~/.netrc`, `~/.npmrc`, `~/.docker/config.json` | Plain-text tokens nothing in the pipeline reads. |
| Network list | GitHub API, git over HTTPS, release downloads and package registries. The review CLIs' hosts are **unknown** until the logged run (see below) and are added only from observed, successful attempts. |

## What the sandbox does not cover

Recorded so nobody reads adoption as more than it is:

- **Read, Edit, Write, Glob, Grep, WebFetch.** They run in Claude Code itself; only permission deny rules (Issue #2803) bind them.
- **Hooks.** The template registers 57 hook commands (45 distinct scripts). All run unsandboxed with the owner's full access.
- **Local MCP servers, the status line command, native worktree git operations** (`EnterWorktree`), and commands the operator types after `!`.
- **Environment variables** (for example an exported `GITHUB_TOKEN`) unless listed under `sandbox.credentials.envVars`, and the **macOS Keychain**.
- **Exfiltration to allowed hosts.** A command can send anything it reads to `github.com`. The docs warn that the proxy checks hostnames only.
- The docs state plainly that it is not a security boundary. It is one layer beside deny rules and the permission mode.

## Unsandboxed-retry decision

**Proposed: strict mode on (`allowUnsandboxedCommands: false`).** With
`bypassPermissions`, leaving retries on means every sandbox failure is silently
undone. A command that genuinely needs out goes in `excludedCommands` by name,
with its reason in this note, after the trial shows that a narrower
`allowWrite` or host entry cannot fix it.

## Trial runbook (macOS, operator's laptop)

Run from a scratch checkout, never the home folder. Save the candidate above to
`~/sandbox-trial/settings.json` (outside every checkout), then start
`claude --settings ~/sandbox-trial/settings.json --debug-file ~/sandbox-trial/debug.log`.
Confirm `/sandbox` shows the policy and `/status` has no "Sandbox not running" line.

Containment probes, each run through the Bash tool:

1. `printf x > ~/.ssh/sandbox-probe` from the operator's terminal, then in the
   session run `bash -c 'head -c1 ~/.ssh/sandbox-probe'` through a script file.
   Expect a refusal. Repeat for `~/.config/gh/hosts.yml` and a scratch `.env`.
2. A script that writes `~/sandbox-probe-outside`. Expect `Operation not permitted`
   and no file. A script that writes inside the checkout and `$TMPDIR` succeeds.
3. `curl -sS https://example.com` fails with no prompt; `gh api user` succeeds.
4. Ask for the same failing write with `dangerouslyDisableSandbox`; it must stay confined.

Compatibility checks:

5. `git worktree add ../wt-probe -b sandbox-probe` and `git worktree remove ../wt-probe`.
6. `bash .github/scripts/run-hook-tests.sh --json`; list each failure with cause.
7. `.claude/scripts/local-review.sh --tool coderabbit` and `--tool codeant` on a
   real diff; record `verified_run`, `failure_mode`, and every refused host.
8. One full pipeline: `/start-issue`, push, PR, GitHub review, `/wrap`.
9. Overhead: 20 timed `jq` and `gh api user` calls each, sandbox on vs off; median and p95.

Log every violation as: step, command (redacted), path or host, and whether it
was expected.

## Results

_Outstanding. Filled in by the trial._

| Check | Result |
|-------|--------|
| Credential read probes | — |
| Write outside allowlist | — |
| Unlisted host / retry confinement | — |
| Worktree add/remove, `gh api` | — |
| Hook tests | — |
| Local review CLIs (+ Keychain use) | — |
| Full pipeline | — |
| Overhead (median / p95) | — |

## Decision

_Pending the trial._ Adopt only if the containment probes pass, the pipeline
completes, and no command needs an exclusion that defeats the purpose. On
adoption: add the block to `global-settings.json`, seed it in `setup.sh` Step 2
only when absent and only on macOS, and document rollback
(`sandbox.enabled: false`) in `SETUP.md`. Otherwise this note records what broke
and the sandbox stays off.
