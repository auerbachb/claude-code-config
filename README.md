# Claude Code Configuration

A reusable `CLAUDE.md` configuration that teaches [Claude Code](https://docs.anthropic.com/en/docs/claude-code) to collaborate with [CodeRabbit](https://coderabbit.ai), Cursor BugBot, [Greptile](https://greptile.com), and CodeAnt for automated PR planning, code review, and merge workflows — all driven from your terminal. Includes a full PM skill family for project orchestration across threads.

The [local Codex configuration](docs/codex-port/README.md#using-the-five-local-skills) provides five read-only skills for PR status, code review, Markdown audits, standups and chat summaries.

## Table of Contents

- [What You Get](#what-you-get)
- [Getting Started](#getting-started)
- [Slash Commands](#slash-commands)
- [Rule Files](#rule-files)
- [Hook Scripts](#hook-scripts)
- [Scripts Library](#scripts-library)
- [Config Files](#config-files)
- [GitHub Actions](#github-actions)
- [Architecture](#architecture)
- [Documentation map](#documentation-map)
- [Per-Project Override](#per-project-override)
- [FAQ](#faq)
- [Troubleshooting](#troubleshooting)
- [Customizing](#customizing)
- [Contributing](#contributing)
- [License](#license)

---

## What You Get

After setup, Claude Code will automatically:

- **Plan before coding** — Triggers `@coderabbitai plan` on new issues, builds its own plan in parallel, then merges both into one implementation spec before writing any code.
- **Review locally, then on GitHub** — Runs CodeRabbit CLI reviews before pushing (instant feedback, no PR noise). After PR creation, CodeRabbit is the primary reviewer and CodeAnt provides a supplemental AI review signal; BugBot (Cursor) and Greptile are paid and run only on an owner grant spent through `paid-review-grant.sh` (#1897, #1898); without one, agents keep polling for a free review or the no-review override.
- **Verify and merge** — Checks every acceptance criteria checkbox against the code, confirms CI is green, then squash-merges. The running worktree and branch are left intact and reaped out-of-band by `/pm-clean`.
- **Orchestrate multi-agent work** — Decomposes large tasks into phases (fix, review, merge) with health monitoring, handoff files, and heartbeat enforcement.
- **Manage your project** — 40 slash commands for backlog prioritization, OKR-aware ranking, daily standups, PR-fleet monitoring, and cross-thread orchestration.

A paid reviewer runs only on an owner grant. Once that reviewer is the one on the PR, stay with it:

| Reviewer | Tier | Role |
|----------|------|------|
| CodeRabbit | Primary | Local CLI review before push, then explicit GitHub approval on the current HEAD SHA |
| BugBot (Cursor) | Second tier | Paid fallback, run only with the owner's approval, when CodeRabbit is rate-limited or times out; a clean current-HEAD BugBot pass can satisfy the merge gate |
| Greptile | Last resort | Paid fallback, run only with the owner's approval, when both CodeRabbit and BugBot fail; severity-gated review path |
| CodeAnt | Supplemental | Additional AI code review signal on PRs; findings are handled alongside other review feedback |
| Self-review | Emergency only | Risk-reduction fallback when all reviewers are unavailable; does not satisfy the merge gate |

---

## Getting Started

### Prerequisites

| Tool | Install | Purpose |
|------|---------|---------|
| [Claude Code](https://docs.anthropic.com/en/docs/claude-code) | `npm install -g @anthropic-ai/claude-code` | The CLI / desktop app itself |
| [GitHub CLI (`gh`)](https://cli.github.com/) | `brew install gh && gh auth login` | Issue/PR creation, API calls |
| [CodeRabbit](https://coderabbit.ai) | Install the GitHub App on your repos | AI code review on PRs |
| [CodeRabbit CLI](https://docs.coderabbit.ai/cli) | `brew install coderabbit` (macOS) or `curl -fsSL https://cli.coderabbit.ai/install.sh \| sh`; then `coderabbit auth login` (see [SETUP.md](SETUP.md) for the `$CODERABBIT_API_KEY` non-interactive option) | Local pre-push reviews |
| CodeAnt | Install the GitHub App on your repos | Supplemental AI code review on PRs |
| [CodeAnt CLI](https://docs.codeant.ai/cli/setup.md) | `npm install -g codeant-cli` (Node.js required); auth via `codeant login` | Local pre-push reviews |

**Optional:** [Greptile](https://greptile.com) — paid AI code reviewer. It runs when the owner approves a review. Install the GitHub App and configure via the [Greptile dashboard](https://app.greptile.com).

> **Account identity:** during setup, Claude must explicitly ask which email/account to use for git identity and for each CLI tool it authenticates (GitHub CLI, CodeRabbit, CodeAnt today — the checklist is extensible) — never assume one. See [SETUP.md — Account identity](SETUP.md#account-identity--ask-never-assume) for the checklist and where each credential is stored.

### Install

> **Using an LLM to set this up?** See **[SETUP.md](SETUP.md)** — it has the same `bash ./setup.sh` command with LLM-friendly context.

**Step 1: Clone**

```bash
git clone https://github.com/auerbachb/claude-code-config.git
cd claude-code-config
```

Pick a permanent location — symlinks will point here.

**Step 2: Run the installer**

```bash
bash ./setup.sh
```

This single command handles everything:
1. Creates `~/.claude/skills/` directory
2. Merges settings from `global-settings.json` into `~/.claude/settings.json` (preserves existing keys)
3. Sets up the [skills worktree](#architecture) and symlinks (`CLAUDE.md`, rules, all skills)
4. Registers all hooks with correct paths
5. Installs the git pre-commit hook that blocks root-`main` commits
6. Verifies the installation and prints a pass/fail summary

The script is idempotent — safe to re-run at any time.

> **Graphite retired 2026-11-03** ([#1889](https://github.com/auerbachb/claude-code-config/issues/1889)): setup no longer seeds the Graphite plugins or runs `gt repo init`. It does not uninstall an existing install — remove `graphite` / `graphite-mcp` under `/plugin`, or set their `enabledPlugins` entries to `false` in `~/.claude/settings.json`.

**Step 3: Verify**

```bash
ls -la ~/.claude/CLAUDE.md     # -> ~/.claude/skills-worktree/CLAUDE.md
ls -la ~/.claude/rules         # -> ~/.claude/skills-worktree/.claude/rules
ls -la ~/.claude/skills/       # each skill -> ~/.claude/skills-worktree/.claude/skills/<name>
```

### Set up CodeRabbit for a repo (per-repo)

1. Install CodeRabbit on the repo (via GitHub App settings)
2. Optionally add a `.coderabbit.yaml` to the repo root for custom review rules
3. The config auto-detects whether CodeRabbit is installed — without it, those sections are skipped

---

## Slash Commands

All 40 commands are invoked as `/command` in a Claude Code session. They are defined as skill files in `.claude/skills/` and symlinked globally.

| Command | Category | Description |
|---------|----------|-------------|
| `/pm` | PM | Rank the backlog by business-goal impact, dispatch work and track threads. Loads the procedure for the current phase. |
| `/pm-clean` | PM | Detect stale issues and suggest closures; sole home for the stale worktree/branch sweep |
| `/subagent` | PM | Run Quick/Light issues as Phase A/B/C subagents from a PM thread |
| `/wave` | PM | Offer the largest dependency- and overlap-free set of backlog issues as click-to-launch chips, capped at the concurrent-pipeline ceiling |
| `/board` | PM | Render the canonical "Running now" table on demand in any orchestration thread — the current round's phases, recorded starts, projected ends, and remaining time, recomputed live from durable state. Complete from the dispatching thread; any other thread renders no queued rows at all and labels the delivered count approximate, since round membership is not yet durable. Changes no pipeline, writing only the shared table-render timestamp |
| `/start-issue` | Planning | End-to-end issue-to-coding setup — plan polling, plan merge, worktree, branch |
| `/issue-maker` | Planning | Capture-only thread mode — drafts and opens well-structured issues, reflects before writing, no implementation |
| `/fixpr` | Review | Single-pass PR cleanup — fixes review findings and CI failures, replies to findings, resolves threads |
| `/babysit-pr` | Review | Watch one PR on a persistent Monitor and auto-dispatch `/fixpr` or `/wrap` until it merges or hard-blocks |
| `/babysit-pr-stop` | Review | Clean-cancel companion to `/babysit-pr` — stops the watcher for one PR |
| `/pr-monitor-and-manage` | Review | PR fleet manager — rediscover open PRs each tick and drive the per-PR decision tree until the fleet is clean |
| `/pr-monitor-and-manage-stop` | Review | Clean-cancel companion to `/pr-monitor-and-manage` — tears down the fleet Monitor and its state |
| `/pr-monitor-and-manage-wake` | Review | Resume companion to `/pr-monitor-and-manage` — wakes a paused fleet monitor and re-arms it |
| `/receiving-code-review` | Review | Judgment layer for evaluating bot review findings before implementing — six-step READ→UNDERSTAND→VERIFY→EVALUATE→RESPOND→IMPLEMENT pattern with rationalization table and decline discipline |
| `/tldr` | Workflow | Plain-English summary of what the thread changed and what it means for you, with a needs-you line first; `/tldr all` covers the whole thread |
| `/why-stopped` | Workflow | Answers "why weren't you working?" from the thread's stoppage entry in the desk database and saves the operator's correction against it |
| `/standup` | Workflow | Daily standup summary (single contributor) |
| `/pr-status` | Workflow | Dashboard of open PRs with review state |
| `/review-stack-audit` | Workflow | Monthly re-measure of the AI review stack — each tool's billed state, observed caps, throughput, and unique value, compared against the recorded baseline; files one issue per drift finding, advisory only, never edits |
| `/infra-cost-audit` | Workflow | Read provider-reported infrastructure usage across configured repositories and flag costly settings; preview findings by default |
| `/memory-clean` | Workflow | Audit the durable memory store — report orphaned files, dangling index pointers, index size, advisory stale entries; prune only on confirmation |
| `/markdown-audit` | Workflow | Bottom-up audit of a Markdown file, folder or the whole repo at seven levels (sentence, block, section, page, document, sibling group, repo) — located findings with cut/merge/move/keep and words removable per level; read-only, stores the report outside the checkout, files only the findings you accept, and feeds (does not replace) the weekly slimming pass |
| `/quotas` | Workflow | How much of each registered account's weekly cap is gone and when it resets — one row per account per window (used %, remaining %, reset in Eastern, countdown) for `claude` and `codex`; display only, never a dispatch or spend gate |
| `/quotas-setup` | Workflow | Register the AI subscription accounts whose quotas you track — one isolated login profile per account (`claude`, `codex`, `cursor`), the provider's own login flow launched for each, and a report of which are logged in; labels and paths only, never a credential, and never a dispatch or spend gate |
| `/go-on` | Workflow | Universal resume — classify the stoppage from recorded evidence (`/pause`, `/end`, token-exhaustion handoff, crash, stalled review loop) and continue from the right place; refill stays paused without `--resume-refill` |
| `/merge-conflict` | Workflow | Classify merge/rebase conflicts against `main`, auto-resolve safe hunks, report complex ones (also dispatched from `/fixpr`) |
| `/merge` | Workflow | Squash merge with merge gate + AC verification |
| `/admin-merge` | Workflow | Merge a solo-owner PR blocked by branch protection — auto-runs the no-protection-change plain shape, prints the `enforce_admins` toggle shape for the user (Claude never modifies branch protection) |
| `/wrap` | Workflow | End-of-session: verify, squash merge, aggressively reset root `main`, detect follow-ups, extract lessons |
| `/end` | Workflow | Long-horizon token/credit stop with a 5-minute default checkpoint window: blocks launches, stops owned current-session background tasks, and attempts to atomically publish a canonical cross-agent handoff with exact worktree/recovery state; publication failures preserve a recovery draft |
| `/end-resume` | Workflow | Explicitly reopen work stopped by `/end`; optionally clear the independent refill pause with `--resume-refill` |
| `/pause` | Workflow | Short-break or laptop-close pause with a 15-minute default runway: land safe work, park recovery state, and hard-stop every owned background task |
| `/pause-resume` | Workflow | Restore the paused board, explicitly reopen launches, and re-arm selected stopped work without duplicating live tasks |
| `/safe-close` | Workflow | Checks whether this thread can be closed: a verdict line (safe, or not yet with a count), then everything the thread still owns — running tasks, unlanded PRs and worktrees, open questions, held claims, leftover state — each tagged lost, keeps running, orphaned or harmless; unverifiable items count as unknown and force not-yet. `--check` only looks; bare `/safe-close` then asks once and stops this thread's own background tasks, subagents, Monitors, wake-ups and ceiling watch (mid-flight work is finished, parked for `/go-on`, or dropped only if you say so), re-checks that each is gone, then tidies what the thread left behind — finished worktrees and branches (through the finished-work sweep), claims with no open PR, handoffs of merged PRs, its own session-state entries and scratch files, while keeping and naming anything that still holds work and asking once before clearing a park record, launch gate or leave marker — and re-runs the check: a clean re-run offers to archive the thread (only on your yes), a not-clean one lists what remains and archives nothing |
| `/desk` | Workflow | The human queue's control session — one place to answer every question agent threads ask: waiting Decisions as clickable menus in numbered sets of up to four, long-form ones as one text prompt at a time (multipart ones part by part, the typed reply stored word for word — outer whitespace trimmed, a lone option letter stored as that option), `discuss <n\|D-id>` to talk an item through before answering, menu clicks or typed replies (`2: B`, `D-43: B`) written to the store, and each asking thread woken with a pointer. Ticks on a persistent Monitor; while it is live, worker threads stop rendering their own menus. Lives in `desk/skill/` (symlinked as `.claude/skills/desk`) |
| `/inbox` | Workflow | `import <scan.pdf>` previews marked answers and comments from a numbered desk export for confirmation |
| `/leave-by` | Workflow | Say once when you have to stop ("I need to leave at 7 PM") — arms that time as the repo's planning deadline so dispatch declines pipelines that cannot finish before it, then checks in unprompted at a configurable lead (default 30 min, `--lead Nm`) and winds down through `/pause`, so everything is merged or resumable by the time you go |
| `/presence` | Workflow | Say where you are and for how long ("here for 2 hours", "away overnight", "closing the laptop at 7") — one global here-or-away state every thread reads with one call, asked through a single dialog that only one thread opens; away also arms unattended mode, and closing the laptop goes through `/leave-by` |
| `/afk` | Workflow | Alias of `/presence` for stepping away ("afk 30 min") — first asks, in one bounded menu round, the decisions running and queued work will need while you are gone and records the answers where the work reads them, then sets away; with no duration it asks how long once |
| `/back` | Workflow | The one command for coming back, after an hour or a night ("I'm back") — marks you here (an early return counts) and asks how long once, then, in this order: a link to your saved-question menus when available, Desk decisions in rounds of four, your open human tasks as a checklist, and a digest of what happened since you left, scaled to how long you were gone. `/back all` covers every thread and repo and names any source it could not read; it starts nothing and dispatches nothing |

Run `/pm` first to bootstrap the PM config, then use the other PM skills as needed. Workflow commands (`/merge`, `/wrap`, `/go-on`, etc.) work independently.

---

## Rule Files

Rule files in `.claude/rules/` auto-load alongside `CLAUDE.md` and define the detailed workflows. Each file's own header block states its scope.

The canonical rule index — grouped by area (Issues & planning, Review & merge, Orchestration, Safety & hygiene) — lives in **[CLAUDE.md §Rule Files](CLAUDE.md#rule-files-clauderules)** and is kept in sync by `rule-lint.sh`.

---

## Hook Scripts

Hook scripts in `.claude/hooks/` automate Claude Code session lifecycle events. All hooks are idempotent and fail-safe.

Hooks auto-register on every session start — no manual setup needed after the initial install.

For the full per-hook manifest (script name, event, purpose) and auto-registration mechanics see **[.claude/hooks/README.md](.claude/hooks/README.md)**. For the hook event sequence see **[ARCHITECTURE.md §Hook Lifecycle](ARCHITECTURE.md#hook-lifecycle)** and **[ARCHITECTURE.md §Hook Auto-Registration](ARCHITECTURE.md#hook-auto-registration)**.

---

## Scripts Library

Shared helpers in `.claude/scripts/` are used by skills, hooks, and review subagents for repeatable GitHub, git, and PM workflow operations.

See **[.claude/scripts/README.md](.claude/scripts/README.md)** for the script catalog — a category index linking one doc per category under [.claude/scripts/docs/](.claude/scripts/docs/), each carrying a one-sentence purpose per script. For full contracts, arguments, and exit codes run the script with `--help` or read the script header.

---

## Config Files

| File | Location | Purpose |
|------|----------|---------|
| `CLAUDE.md` | Repo root (symlinked to `~/.claude/`) | Core instructions: worktree policy, PR workflow, branch naming, acceptance criteria, CI merge gate |
| `global-settings.json` | Merged into `~/.claude/settings.json` | Hooks, the **`statusLine`** command (ET time · branch · agents · watchers — see [ARCHITECTURE.md](ARCHITECTURE.md#status-line)), permissions (`allow` rules for autonomous operation), model preference, and experimental flags |
| `.coderabbit.yaml` | Repo root | CodeRabbit review config: assertive profile, token-efficiency checks, knowledge base integration |
| `.claude/pm-config.md` | Per-repo (bootstrapped by `/pm`) | PM config: role, OKRs, team roster, infrastructure/architecture detection |
| `~/.claude/session-state.json` | Runtime (auto-created) | Session orchestration state: PR phases, **CR hourly consumption** (`cr_hourly.events`), per-PR `cr_explicit_triggers`, active subagents, Greptile daily budget |

---

## GitHub Actions

| Workflow | File | Purpose |
|----------|------|---------|
| CodeRabbit Plan on Issues | `cr-plan-on-issue.yml` | Auto-comments `@coderabbitai plan` on new issues (skips bot-created). Produces implementation plans before coding begins. |

---

## Architecture

`CLAUDE.md`, rules, and all skills are served through a **skills worktree** (`~/.claude/skills-worktree/`) — a git worktree pinned to `main` that decouples config availability from the root repo's branch state. These symlinked assets stay available regardless of what branch the root repo is on.

The `session-start-sync.sh` hook keeps the worktree in sync with `origin/main` at the start of each session. New hooks added to `global-settings.json` are auto-registered without re-running setup.

For the full architecture reference — symlink topology, hook lifecycle, session lifecycle, multi-agent orchestration, review loop flowcharts, and design decisions — see **[ARCHITECTURE.md](ARCHITECTURE.md)**.

Mermaid diagram stubs (skills worktree, review pipeline, hook sequence) live under [.claude/reference/diagrams/](.claude/reference/diagrams/) and are filled in alongside doc updates.

---

## Documentation map

Long-form material is split so **rules + `CLAUDE.md` stay token-efficient** (see the word-budget section in `CLAUDE.md`). Use this table to find the right doc.

| Path | Audience | Auto-loaded? |
|------|----------|----------------|
| [README.md](README.md) (this file) | New users, operators | No |
| [SETUP.md](SETUP.md) | Installers, LLM-guided setup | No |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Anyone debugging symlinks, hooks, worktrees | No |
| [Claude Code and Codex port plan](docs/codex-port/README.md) | Maintainers planning separate provider configurations and skill ports | No |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Contributors | No |
| [CLAUDE.md](CLAUDE.md) | Every Claude Code session (global symlink) | **Yes** (with project `CLAUDE.md` taking precedence when present) |
| [.claude/rules/](.claude/rules/) | Session workflows | **Yes** — each `*.md` alongside `CLAUDE.md` |
| [.claude/skills/](.claude/skills/) | Slash-command procedures | On skill invocation |
| [.claude/agents/](.claude/agents/) | Subagent definitions | On Agent tool spawn |
| [.claude/reference/](.claude/reference/) | Schemas, long `gh` recipes, audits | **No** — on-demand only |
| [.claude/scripts/README.md](.claude/scripts/README.md) | Script contracts | No |

**Audits and research** (reference, not rules): [ai-review-tool-audit-2026-04.md](.claude/reference/ai-review-tool-audit-2026-04.md), [repo-audit-2026-05.md](.claude/reference/repo-audit-2026-05.md), [graphite-stacked-prs-research-2026-05.md](.claude/reference/graphite-stacked-prs-research-2026-05.md) (historical; Graphite retired 2026-11-03).

---

## Per-Project Override

The global config applies to all projects. To customize per repo, copy files into the project:

```bash
cp CLAUDE.md /path/to/your/project/CLAUDE.md
mkdir -p /path/to/your/project/.claude/rules
cp -R .claude/rules/. /path/to/your/project/.claude/rules/
```

Claude Code loads project-level `CLAUDE.md` first, then falls back to `~/.claude/CLAUDE.md`. The same precedence applies to `.claude/rules/*.md`.

> **Project `.claude/settings.json` files: deny rules and hooks only.** Claude Code merges permission lists across scopes, so a project file that holds only `deny` rules and hooks adds to the global wildcard instead of replacing it. Keep `allow` rules and `defaultMode` in `~/.claude/settings.json`: `bypassPermissions` and `auto` do not take effect from a project file. This repo commits its own safety set (secret-read and `git clean` denies, the `.env` and linter-config guards) so the guards travel into cloud sessions and fresh clones; what loads where is in [`.claude/reference/settings-load-scopes.md`](.claude/reference/settings-load-scopes.md).

---

## FAQ

**Why does the config require worktrees?**
Without worktrees, all Claude Code sessions share a single working directory. If two agents work on the same repo, they overwrite each other's edits. Worktrees give each agent its own isolated directory and branch. See [ARCHITECTURE.md §Skills Worktree](ARCHITECTURE.md#skills-worktree) for the full rationale.

**What's the difference between local and GitHub reviews?**
Local reviews run the CodeRabbit CLI in your terminal — instant, no PR noise, no quota cost. GitHub reviews happen after PR creation. The agent asks one free reviewer, CodeAnt or CodeRabbit, once per HEAD after the named checks are green. BugBot and Greptile run only on an owner grant. The request rule is [`.claude/reference/review-request-timing.md`](.claude/reference/review-request-timing.md).

**Does this work with CodeRabbit's free tier?**
Yes. Rate limits in the config are tuned for Pro. Free tier limits are lower — you may want to increase polling timeouts.

**What happens when CodeRabbit is slow or down?**
Local review times out after 2 minutes. On GitHub the same one-request rule applies. If no free reviewer has a verdict on the current HEAD when the no-review window ends (default 10 minutes) and every other hard stop passes, the merge is logged as unreviewed. Paid review still needs an owner grant. A self-review does not satisfy the merge gate. The window and the log are in [`.claude/reference/no-review-override.md`](.claude/reference/no-review-override.md).

**Can I use this without CodeRabbit / BugBot / Greptile?**
Yes. The PR workflow, branch naming, acceptance criteria, and squash-merge flow work without them. With no free reviewer available, the no-review override is what can still meet the gate after its window. BugBot and Greptile stay on an owner grant.

**What is `pm-config.md`?**
A per-repo config bootstrapped by `/pm`. Stores team roster, OKRs, and infrastructure detection. Only needed for PM skills — the review workflow works without it.

---

## Troubleshooting

### Claude Code keeps asking for permission even with bypass enabled

Three independent causes — fix all that apply.

**Cause 1: A project-level `.claude/settings.json` sets permissions it should not.**

Claude Code merges `permissions.allow`, `deny` and `ask` across user, project and local files; a project file does not replace the global one. Prompts come from what the project file adds: an `ask` rule, a `defaultMode` other than the one you want (a project file cannot turn on `bypassPermissions` or `auto`), or `allow` rules that wait for workspace trust. Deny rules and hooks alone do not add prompts. This repo's own `.claude/settings.json` holds only those.

**Fix:** Run `/status` to see which settings files loaded. Move `allow` rules and `defaultMode` from the project file into `~/.claude/settings.json`, and remove any `ask` rule you did not mean to add. Do not delete a project settings file wholesale: in this repo that removes the guards that protect cloud sessions.

Related: [anthropics/claude-code#17017](https://github.com/anthropics/claude-code/issues/17017), [#13340](https://github.com/anthropics/claude-code/issues/13340), [#27139](https://github.com/anthropics/claude-code/issues/27139) (older reports from before list merging was documented).

**Cause 2: Trust dialog flags on new worktrees.**

Each worktree path gets its own project entry in `~/.claude.json`. The docs say worktrees use the main checkout's trust root, but a live fresh-worktree check is still unverified; see `.claude/reference/trust-dialog-repair.md`.

**Fix:** The `trust-flag-repair.sh` hook auto-repairs flags after every response. For manual repair:

```bash
python3 -c "
import json, os
path = os.path.expanduser('~/.claude.json')
with open(path) as f: data = json.load(f)
flags = ['hasTrustDialogAccepted', 'hasClaudeMdExternalIncludesApproved', 'hasClaudeMdExternalIncludesWarningShown']
total = 0
for proj in data.get('projects', {}).values():
    if not isinstance(proj, dict): continue
    for flag in flags:
        if not proj.get(flag): proj[flag] = True; total += 1
if total:
    with open(path, 'w') as f: json.dump(data, f, indent=2)
    print(f'Fixed {total} flag(s).')
else: print('All flags already set.')
"
```

**Cause 3: Worktree-symlink topology (this repo only).**

This repo's global symlinks point back into itself, so worktrees see them as "external includes." The `trust-flag-repair.sh` hook mitigates this after the first response. See `.claude/reference/trust-dialog-repair.md` for full details.

Upstream issues: [#34437](https://github.com/anthropics/claude-code/issues/34437), [#23109](https://github.com/anthropics/claude-code/issues/23109), [#28506](https://github.com/anthropics/claude-code/issues/28506), [#9113](https://github.com/anthropics/claude-code/issues/9113).

---

## Customizing

The config is plain Markdown. Edit to match your workflow:

- **Change branch naming** — Modify the `issue-N-short-description` pattern in `CLAUDE.md`
- **Adjust polling intervals** — The 60-second interval and reviewer timeouts are in `cr-github-review.md`, `bugbot.md`, and `greptile.md`
- **Adjust Greptile budget** — Change the `budget` field in `session-state.json` (default: 40/day)
- **Restrict autonomy** — Add restrictions in `CLAUDE.md` for certain paths
- **Customize PM config** — Edit `.claude/pm-config.md` for team roster, OKRs, workflow rules

## Contributing

Found an edge case or improvement? PRs welcome. This config evolved from real-world usage across multiple repos.

## License

MIT
