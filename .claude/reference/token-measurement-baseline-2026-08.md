# Per-Repo Token Measurement Baseline — August 2026

> **Graphite AI review retired 2026-11-03** ([#1889](https://github.com/auerbachb/claude-code-config/issues/1889)): Team plan cancelled, $450 pro-rated refund. Graphite content below is historical.

**Issue:** [#781](https://github.com/auerbachb/claude-code-config/issues/781) (FU-6: `/context` + ccusage baseline, MCP prune list, `permissions.deny`)

**Date:** 2026-08-10

**Related precedent:** [`token-efficiency-audit-2026-07.md`](token-efficiency-audit-2026-07.md) (FU-6 source, MCP schema cost figures, `permissions.deny` rationale), [Issue #710](https://github.com/auerbachb/claude-code-config/issues/710) (legacy spend telemetry, repaired by [#1877](https://github.com/auerbachb/claude-code-config/issues/1877)), [`harness-model-audit-2026-06.md`](harness-model-audit-2026-06.md) (static-evidence convention this doc follows)

**Scope guard:** This document covers per-repo context-floor measurement, MCP prune inventory, Desktop account-connector inventory, and junk-dir read-denial. Spend telemetry does not measure `/context` startup floors or MCP schema share. The first manual capture ([#1158](https://github.com/auerbachb/claude-code-config/issues/1158)), the deferred-MCP comparison ([#1160](https://github.com/auerbachb/claude-code-config/issues/1160)), and the account-connector pass ([#2607](https://github.com/auerbachb/claude-code-config/issues/2607)) are recorded below.

---

## Living-Tracker Instructions

**Re-run and append each measurement cycle** (à la `skill-repo-diff.md`):
1. Run the ccusage wrapper: `.claude/scripts/ccusage-baseline.sh --json`
2. Capture `/context` output manually (see MANUAL CAPTURE below)
3. Append a dated row to the [Baseline Table](#baseline-table)
4. Re-classify MCP servers if the installed set changes

**Gap acknowledgment:** Context-floor figures still require the manual `/context` procedure below. The current spend telemetry repair records message-level model and token metadata but cannot report startup context floors or MCP schema share. The `ccusage` figures are accurate at run time; `/context` figures depend on the session configuration at capture time.

---

## Reproducible Measurement

### MANUAL CAPTURE — `/context` Context Floor

> **This section requires interactive capture.** `/context` is a Claude Code slash command that prints the current session's context breakdown. It cannot be scripted.

**Procedure (run during an active Claude Code session):**

1. Open a Claude Code session in this repo.
2. Run `/context` in the chat.
3. Record the following sections from the output:

| Section | What to record |
|---------|---------------|
| **System prompt** | Token count shown |
| **System tools** | Token count shown |
| **MCP tools** | Token count per server + total |
| **Memory / CLAUDE.md** | Token count shown |
| **Agents** | Count and token footprint if shown |
| **Messages (context window used)** | Token count + percentage |

4. Paste the captured numbers into the [Baseline Table](#baseline-table) under a dated row.

**Reference values from token-efficiency-audit-2026-07.md:**
- Rule corpus: ~12K words (always-loaded CLAUDE.md + 18 unscoped rules)
- Community-documented floor before "hi": 20–30K tokens
- MCP schema cost estimate: ~1K+/tool; 10–20K tokens/server; 55K observed for 5 servers
  (source: token-efficiency-audit-2026-07.md §Quantitative benchmarks, tier B)

### Scripted Capture — ccusage Spend Baseline

```bash
# Human-readable summary (active block + window total)
bash .claude/scripts/ccusage-baseline.sh

# Machine-readable JSON (for the table below)
bash .claude/scripts/ccusage-baseline.sh --json

# Last 3 days only
bash .claude/scripts/ccusage-baseline.sh --recent

# Filter from a specific date
bash .claude/scripts/ccusage-baseline.sh --since 20260801
```

Exit codes: `0` data found, `1` no blocks in window, `2` usage error, `3` ccusage not found, `4` invocation error.

**Tip:** If `ccusage` is not installed, the script exits 3 with install instructions. Install via:
```bash
npm install -g ccusage
# or: npx ccusage@latest --help
```

---

## Baseline Table

> **Dates are measurement timestamps, not averages.** Each row captures a snapshot at a specific session. Context floor varies by active MCP servers and loaded skills.

| Date | Context floor (tokens) | MCP schema share (tokens) | Active block cost (USD) | Window cost (USD) | Window tokens | Notes |
|------|----------------------|--------------------------|------------------------|-------------------|---------------|-------|
| 2026-11-09 | ≈67,700 | ≈11,800 | Not sampled | Not sampled | Not sampled | Claude Code 2.1.321, Sonnet 4.6, fresh interactive `/context all` before any chat prompt; MCP loaded on demand. See breakdown below. |
| 2026-12-01 | A: Not sampled — blocked. B: Not sampled — blocked | A: Not sampled — blocked. B: Not sampled — blocked | Not sampled | Not sampled | Not sampled | Desktop Code tab not opened. Both readings are blocked. See [Desktop account connectors](#desktop-account-connectors). |
| 2026-12-01 before | unavailable | unavailable | Not sampled | Not sampled | Not sampled | Issue #2609, commit `4a0703e0`. No Claude Code session (`claude` absent, `~/.claude/skills` absent). Skills category, four-category floor, and total were not read. Source size of the skill listing is in the section below. |
| 2026-12-01 after | unavailable | unavailable | Not sampled | Not sampled | Not sampled | Same conditions. Nothing in this change drops a listing entry, so there is no second live reading. Duplicate source size and upstream report: section below. |

**How to fill in the context floor:** Run `/context` during a session in this repo, copy the token counts from the System prompt + System tools + MCP tools + Memory sections, sum them, and enter here.

**First capture, 2026-11-09 UTC:** At repository commit `c73bf0f1`, Claude Code estimated 7.8k system prompt, 12.2k system tools, 11.8k MCP tools, and 35.9k memory-file tokens. Their sum is about 67.7k. The UI's full reading was 72k/200k (36%); it also included 1.6k MCP server instructions, 514 custom-agent tokens, 2.2k skills tokens, and 8 message tokens. Those categories are outside the four-part floor. The on-demand MCP listing showed 15 loaded tools: documentation (3, ≈0.47k), meetings (5, ≈6.16k), and artifacts (7, ≈5.14k), summing to about 11.8k after rounding. The table's cost and window-token columns are for `ccusage`; this capture did not measure them.

**Connector capture, 2026-12-01 UTC:** Thread A and Thread B were not read. The floor and MCP cells are blocked. Detail is in [Desktop account connectors](#desktop-account-connectors). That section is a Desktop Code-tab measurement; the 2026-11-09 row is a terminal session and is not the same surface.

### Skill-listing duplicate, 2026-12-01 UTC (issue #2609)

The two baseline rows above are paired before/after readings for the skill listing. Both December 1 live `/context` readings were **unavailable**. The measuring environment had no `claude` binary and no `~/.claude/skills` directory, so the skills category, the four-category floor, and the session total were not read. Unavailable is not zero. Session conditions: no desktop thread, no terminal thread, no model, no MCP mode, no active `CLAUDE_CONFIG_DIR` profile.

What was measured is source size at commit `4a0703e0`, from the frontmatter `description` of each `.claude/skills/*/SKILL.md`. This is source size, not tokens. One plain listing line is `- /<name>: <description>`.

| | Entries | Characters | Words |
|---|---:|---:|---:|
| One listing | 40 | 15,213 | 2,275 |
| Description text alone | 40 | 14,580 | 2,195 |
| Extra copy when each skill is listed twice | 40 | 15,213 | 2,275 |

Every description is shorter than the 1,536-character listing cap (longest: `quotas-setup`, 912), so a prefixed entry that includes the description repeats it in full. The duplicate is the personal symlink plus this repo's skill tree. No setting in this repo drops one of them. The upstream report, which carries this cost, is [anthropics/claude-code#113346](https://github.com/anthropics/claude-code/issues/113346). Full record: [`skill-double-listing.md`](skill-double-listing.md).

### Terminal skill discovery, 2026-12-03 UTC

Fresh macOS Claude Code CLI 2.1.311 sessions ran `/context` on Sonnet with the default personal configuration, hooks disabled and no MCP servers. The source checkout for the added-folder test was `b6cba3f6`, with 40 repository skills. Each run used a new session. Counts below come from its initialization record and token categories from its own context report.

| Working directory | Extra directory | Registered skills | Repo names, plain + prefixed | Skills tokens | Total tokens |
|---|---|---:|---:|---:|---:|
| Second Git repository | Config checkout | 98 | 40 + 40 | 10k | 44.5k |
| Same second repository | None | 58 | 40 + 0 | 7.2k | 41.7k |
| Config checkout | None | 58 | 40 + 0 | 7.2k | 44.8k |
| Same config checkout | Same working directory again | 58 | 40 + 0 | 7.2k | 44.8k |

Removing the extra directory from the second repository removed all 40 prefixed entries. The displayed difference was about 2.8k tokens per fresh context. The CLI rounds both category and total counts. This comparison measures terminal discovery only. No Desktop saved-folder setting was changed or observed.

---

## MCP Server Inventory and Prune List

> **Classification method:** each server is checked against references in `.claude/rules/*.md` and `.claude/skills/*/SKILL.md` for actual tool invocations (`mcp__<server>__*`). Servers with no harness references are prune candidates for this repo. The account-connector pass uses a wider search: `.claude/rules/`, every Markdown file under `.claude/skills/` (nested modules included), and `desk/skill/`.

### Installed MCP Servers

**Plugin-based servers** (global scope — configured in `~/.claude/settings.json` via `enabledPlugins`):

| Server key | Plugin | Referenced in harness | Classification |
|-----------|--------|----------------------|----------------|
| `graphite@claude-code-graphite` | graphite CLI plugin | Graphite CLI (`graphite-app[bot]`) as supplemental reviewer in `cr-github-review.md` and `codeant-supplemental.md` | **KEEP** — used in review chain |
| `graphite-mcp@claude-code-graphite` | graphite MCP plugin | No `mcp__graphite*` tool calls found in rules/skills | **PRUNE CANDIDATE** — MCP schema loaded but no tool calls; CLI path is sufficient |

**User-configured MCP servers** (in `~/.claude.json`):

| Server key | Referenced in harness | Classification |
|-----------|----------------------|----------------|
| `Neon` | No `mcp__Neon__*` calls in this repo's rules/skills | **PRUNE CANDIDATE for this repo** — may be used in other repos; project-level opt-out is the right mechanism |

**Built-in / platform MCP servers** (loaded automatically by Claude Code):

| Server | Tool prefix | Referenced in harness | Classification |
|--------|------------|----------------------|----------------|
| Claude Browser | `mcp__Claude_Browser__*` | `safety.md` capability-discovery rung 4; `cr-github-review.md` fallback | **KEEP** — used in browser capability ladder. Built-in browser tool, kept as-is |
| CCD Session | `mcp__ccd_session__*` | `monitor-mode.md`, `subagent-orchestration.md` (spawn_task, dismiss_task) | **KEEP** — orchestration primitive. Session management, not an account connector |
| Claude-in-Chrome | `mcp__claude-in-chrome__*` | `safety.md` (logged-in-session browser rung) | **KEEP** — alternate browser rung. Browser-extension tool, kept as-is |
| Scheduled Tasks | `mcp__scheduled-tasks__*` | `scheduling-reliability.md` (not used — explicitly declined per #827) | **KEEP LISTED, NOT USED** — harness intentionally uses Monitor instead. Account-connector decision for coding threads: switch off |

The browser and scheduled-tasks decisions for Desktop-delivered connectors are in [Desktop account connectors](#desktop-account-connectors). `mcp__ccd_session__*` and `mcp__ccd_session_mgmt__*` stay session management.

**Note (2026-12-01, Issue #2346).** The CCD Session row names `spawn_task` because that was the chip tool this snapshot's harness text called. Chip instructions now say **live card tool**: `spawn_task` when the session still exposes it, otherwise `start_session` with `initiation: own_initiative`, otherwise whatever later name offers the card. The snapshot row above is unchanged.

### MCP Disable Paths

**Path A — Global plugin opt-out** (for plugin-based servers like `graphite-mcp@claude-code-graphite`):

Edit `~/.claude/settings.json` and set the plugin's `enabledPlugins` entry to `false`:
```json
"enabledPlugins": {
  "graphite-mcp@claude-code-graphite": false
}
```
This disables the plugin globally. `setup.sh` seeds the initial value from `global-settings.json`; changes to `enabledPlugins` persist in `~/.claude/settings.json`.

**Path B — Project-scoped `.mcp.json`** (for future repo-defined MCP servers):

For MCP servers defined at the project level (not plugin-based), use the project `.mcp.json` approval mechanism:
- `disabledMcpjsonServers` — list of server names to disable for this project
- `enabledMcpjsonServers` — allowlist (if set, only listed servers are enabled)

No `.mcp.json` file exists in this repo currently. Plugin-based servers require Path A. Desktop-delivered account connectors are not plugin servers and not `.mcp.json` servers. Path A and Path B do not reach them. See [Desktop account connectors](#desktop-account-connectors).

**Recommendation:** Disable `graphite-mcp@claude-code-graphite` globally if the Graphite MCP adds no active tooling to sessions in this repo. The Graphite CLI (`graphite@claude-code-graphite`) is independent and should remain enabled.

### MCP Schema Cost Estimate

From `token-efficiency-audit-2026-07.md` §Quantitative benchmarks (tier B evidence):
- ~1K+ tokens per tool definition
- ~10–20K tokens per MCP server (all its tools combined)
- ~55K tokens observed for a 5-server session

**Tool Search** defers MCP schemas until needed. The historical 77k→8.7k benchmark came from a different session. In the paired local measurement below, default deferral reduced the MCP category from 116.2k to 11.8k tokens.

#### Paired Tool Search measurement (2026-11-09 UTC)

Both fresh interactive terminals used the same checkout (`c73bf0f1`), signed-in profile, Claude Code 2.1.321, and Sonnet 4.6. Neither received a chat prompt. The default terminal reported **loaded on demand** in `/context all`. Only the comparison terminal set `ENABLE_TOOL_SEARCH=false` for its own process, the [documented upfront-loading control](https://code.claude.com/docs/en/mcp#configure-tool-search).

| Estimated category | Default, on demand | Upfront loading |
|--------------------|-------------------:|----------------:|
| System prompt | 7.8k | 7.6k |
| System tools | 12.2k | 32.5k |
| MCP tools | 11.8k | 116.2k |
| Memory files | 35.9k | 35.9k |
| Four-category floor | **67.7k** | **192.2k** |
| Full UI reading | 72k/200k (36%) | 196.5k/200k (98%) |

Deferral saved about **104.4k MCP tokens** and **124.5k tokens across the four-category floor** in these sessions. Keep the default. This is a paired startup estimate for one profile and its connected tools, not a per-turn savings guarantee or a spend measurement. No settings file or installed MCP server was changed.

---

## `permissions.deny` Junk-Dir Blocks

> **Note on syntax:** `permissions.deny` uses the same `"Tool(pattern)"` form as `permissions.allow` in `global-settings.json`. The array below is the template array. [Issue #2606](https://github.com/auerbachb/claude-code-config/issues/2606) adds the lockfile, generated-file, and dump entries.

### Rationale

`.claudeignore` is **advisory-only** — Claude Code respects it for file suggestions but does not enforce read boundaries. `permissions.deny` adds enforceable restrictions that keep high-noise directories (node_modules, build outputs, caches) and machine-written files out of tool results.

### Additions (Issue #2606)

| Group | Patterns | Why |
| --- | --- | --- |
| Lockfiles | `package-lock.json`, `pnpm-lock.yaml`, `yarn.lock`, `Podfile.lock`, `Cargo.lock`, `poetry.lock`, `uv.lock`, `.cursor/hooks/state/*.lock`, `.claude/scheduled_tasks.lock` | Machine-written. One accidental read of a dependency lockfile can cost tens of thousands of tokens. The hook-state and scheduled-task locks are lockfiles, not source. |
| iOS build output | `DerivedData/**` | Xcode build products. |
| Coverage | `coverage/**` | Generated reports. |
| Turborepo | `.turbo/**` | Cache output. |
| Minified and source maps | `*.min.js`, `*.map` | Bundled output and source maps. |
| SQL dumps | `*.dump.sql`, `*-dump.sql`, `*_dump.sql`, `dump.sql`, `*.dump` | Database dumps. Migrations such as `desk/schema/NNN_*.sql` and `import.sql` do not match. A repository that names dumps differently adds its own entry. |
| Generated API types | `*.generated.ts`, `*.gen.ts`, `__generated__/**` | Generated types. Hand-written TypeScript does not match. A repository that uses another generated-name adds its own entry. |

Every pattern is prefixed with `**/`, the same way the existing directory entries are, so a file at the working-directory root matches too.

### Lockfiles are unreadable and unsearchable

Lockfiles are unreadable as well as unsearchable. The template denies `Read`, `Glob`, and `Grep` for each lockfile pattern, including `**/.cursor/hooks/state/*.lock` and `**/.claude/scheduled_tasks.lock`. The same three tools are denied for every other addition in the table. Reads and searches are both denied; the question of leaving search open for a dependency-version lookup is closed. For a version lookup, use the package manifest or a package-manager command (`npm ls`, `pnpm why`, `yarn why`, `cargo tree`, `poetry show`, `uv tree`).

A `Read` deny also excludes matching paths from built-in Grep and Glob on a best-effort basis. Patterns are relative to the working directory, so a file in a parent directory is outside these entries.

### Shell commands are not covered

Shell commands are not covered by these entries. `Bash(*)` stays allowed. A recursive `grep -r`, a script, or a subprocess can still read a denied file. A recognized command that names a file directly, such as `cat`, can be refused; that side effect is not a guarantee.

### Propagation

`global-settings.json` is the template. `setup.sh` merges it into `~/.claude/settings.json`. Missing top-level keys and missing immediate sub-keys are still seeded, and existing `allow` and `defaultMode` values are left in place. `permissions.deny` is the exception to the one-level rule: each template entry the installer has not offered yet, and that is not already in the array, is added once, in template order. When the array already contains a `(!` negation, the new entries go before the first one. Otherwise they are appended.

The installer records offered entries in `~/.claude/.config-seeded-permissions.json` (a `deny` list). That file is not a Claude Code settings key. The original 19 junk-dir entries are treated as already offered on a pre-ledger install, so an entry the owner already removed from that original list is not put back.

**SETUP CAVEAT:** Permission entries do not propagate on their own. They reach `~/.claude/settings.json` only on a manual `bash ./setup.sh` run. Session-start sync does not copy them.

- Removing one entry leaves it removed across later runs.
- Removing the whole `deny` key reseeds the full template array on the next manual run.
- A new template entry is added once on that manual run.
- Deleting the ledger causes the next run to treat the original 19 entries as already offered and to offer again any later template entry that is missing from the array.

### How to lift an entry for one repository

A project-level `allow` cannot override a user-level `deny`.

- **This session:** `claude --setting-sources project,local` loads project and local settings only, so the user deny list (and the user hooks) stays unloaded. An optional `--settings <copy of ~/.claude/settings.json with that entry removed>` is inferred from the settings-source docs and was not run for this change. Confirm the loaded sources with `/status`.
- **Until you put it back:** delete the entry from `~/.claude/settings.json`. Later `setup.sh` runs do not re-add an entry the ledger already records. Add the entry by hand when the work is done.
- A user-level negation such as `Read(!**/package-lock.json)` applies in every repository. It cannot name one absolute path. Newly offered entries are inserted before the first `(!` entry so an existing negation still covers them.

### Deny Array (in `global-settings.json`)

```json
"deny": [
  "Read(**/node_modules/**)",
  "Glob(**/node_modules/**)",
  "Grep(**/node_modules/**)",
  "Read(**/.git/objects/**)",
  "Glob(**/.git/objects/**)",
  "Read(**/dist/**)",
  "Glob(**/dist/**)",
  "Read(**/build/**)",
  "Glob(**/build/**)",
  "Read(**/.venv/**)",
  "Glob(**/.venv/**)",
  "Read(**/__pycache__/**)",
  "Glob(**/__pycache__/**)",
  "Read(**/.tox/**)",
  "Read(**/.mypy_cache/**)",
  "Read(**/.pytest_cache/**)",
  "Read(**/.ruff_cache/**)",
  "Read(**/.next/**)",
  "Glob(**/.next/**)",
  "Read(**/package-lock.json)",
  "Glob(**/package-lock.json)",
  "Grep(**/package-lock.json)",
  "Read(**/pnpm-lock.yaml)",
  "Glob(**/pnpm-lock.yaml)",
  "Grep(**/pnpm-lock.yaml)",
  "Read(**/yarn.lock)",
  "Glob(**/yarn.lock)",
  "Grep(**/yarn.lock)",
  "Read(**/Podfile.lock)",
  "Glob(**/Podfile.lock)",
  "Grep(**/Podfile.lock)",
  "Read(**/Cargo.lock)",
  "Glob(**/Cargo.lock)",
  "Grep(**/Cargo.lock)",
  "Read(**/poetry.lock)",
  "Glob(**/poetry.lock)",
  "Grep(**/poetry.lock)",
  "Read(**/uv.lock)",
  "Glob(**/uv.lock)",
  "Grep(**/uv.lock)",
  "Read(**/.cursor/hooks/state/*.lock)",
  "Glob(**/.cursor/hooks/state/*.lock)",
  "Grep(**/.cursor/hooks/state/*.lock)",
  "Read(**/.claude/scheduled_tasks.lock)",
  "Glob(**/.claude/scheduled_tasks.lock)",
  "Grep(**/.claude/scheduled_tasks.lock)",
  "Read(**/DerivedData/**)",
  "Glob(**/DerivedData/**)",
  "Grep(**/DerivedData/**)",
  "Read(**/coverage/**)",
  "Glob(**/coverage/**)",
  "Grep(**/coverage/**)",
  "Read(**/.turbo/**)",
  "Glob(**/.turbo/**)",
  "Grep(**/.turbo/**)",
  "Read(**/*.min.js)",
  "Glob(**/*.min.js)",
  "Grep(**/*.min.js)",
  "Read(**/*.map)",
  "Glob(**/*.map)",
  "Grep(**/*.map)",
  "Read(**/*.dump.sql)",
  "Glob(**/*.dump.sql)",
  "Grep(**/*.dump.sql)",
  "Read(**/*-dump.sql)",
  "Glob(**/*-dump.sql)",
  "Grep(**/*-dump.sql)",
  "Read(**/*_dump.sql)",
  "Glob(**/*_dump.sql)",
  "Grep(**/*_dump.sql)",
  "Read(**/dump.sql)",
  "Glob(**/dump.sql)",
  "Grep(**/dump.sql)",
  "Read(**/*.dump)",
  "Glob(**/*.dump)",
  "Grep(**/*.dump)",
  "Read(**/*.generated.ts)",
  "Glob(**/*.generated.ts)",
  "Grep(**/*.generated.ts)",
  "Read(**/*.gen.ts)",
  "Glob(**/*.gen.ts)",
  "Grep(**/*.gen.ts)",
  "Read(**/__generated__/**)",
  "Glob(**/__generated__/**)",
  "Grep(**/__generated__/**)"
]
```

---

## Desktop account connectors

**Issue:** [#2607](https://github.com/auerbachb/claude-code-config/issues/2607). Recorded 2026-12-01 UTC against tree `4a0703e0`. This section is the account-connector pass. It does not change the four-category floor definition, and it does not replace the 2026-11-09 terminal row.

No account, user, or `~/.claude/settings.json` setting was changed. `setup.sh` and `share-config` were not run. Names and counts only: no mailbox content, credentials, or profile identifier.

### Surface and readings (2026-12-01 UTC)

The measurement surface for this issue is a fresh Claude Desktop Code-tab thread in this repo. This record was written from a Cursor cloud agent. The Desktop app was not opened, so there is no Desktop version, Claude Code version, `CLAUDE_CODE_ENTRYPOINT`, model, or profile reading.

Thread A is `blocked`. `/context all` was not run before a prompt, and Desktop "Check usage" was not available. A terminal session and this Cursor session were not substituted for the Code tab.

Thread B is `blocked`. Its cells are "Not sampled — blocked: no repo- or thread-scoped control". No connector was switched off.

`ccusage` is the cost-column source only. `.claude/scripts/ccusage-baseline.sh --json` on this machine at 2026-12-01T17:02:10Z (ccusage 20.1.2, telemetry disabled) exited 1 with no billing blocks. Those columns stay **Not sampled**. The script's empty-window totals are zeros because the window is empty, and an empty window is not a measured thread cost. `ccusage` attributes a billing window across sessions. It does not attribute one thread's startup context, and this machine is not a Desktop Code-tab session.

The A/B cells below are missing readings. They are not startup snapshots of one profile, and they are not per-turn spend.

| Category | Thread A, all connectors on | Thread B, unused connectors off |
|----------|-----------------------------|----------------------------------|
| System prompt | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| System tools | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| MCP tools | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| MCP server instructions | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| Memory files | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| Agents | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| Skills | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| Messages | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| Full UI total | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |
| Four-category floor | Not sampled — blocked | Not sampled — blocked: no repo- or thread-scoped control |

**Per-connector cost:** `inconclusive`. `/context` did not show per-server tool-name totals or per-server instruction totals, because no Code-tab thread was read. The missing breakdown is that per-server split.

**Saving.** Thread A minus Thread B for MCP tools plus MCP server instructions: **Not sampled**. Full UI total delta: **Not sampled**. The 2,000-token threshold cannot be evaluated. A saving under 2,000 tokens was not observed, and a saving of at least 2,000 tokens was not observed. Nothing was switched off.

### Account-connector inventory

Desktop-delivered account connectors are a separate set from plugin servers, user-configured servers, and `.mcp.json` servers. The `mcp__*` allowances in `global-settings.json` are not evidence that a connector is connected.

The search is wider than the earlier entrypoint-only pass over `.claude/rules/*.md` and `.claude/skills/*/SKILL.md`. This pass searched `.claude/rules/`, every Markdown file under `.claude/skills/` including nested modules, and `desk/skill/`, at `4a0703e0`. The test is functional, matching the earlier inventory: keep a connector when a rule or skill prescribes the capability it serves, including a conditional use. A named reference that the harness declines counts as not called. A missing identifier in this repo does not prove the operator leaves the connector unused in other work.

Runtime prefixes for mail, drive, meeting notes, documents, screen control, and artifacts were **not observed**. No Code-tab `/context` listing was available. Browser and scheduled-tasks prefixes below are the identifiers already used in this repo.

| Connector | Prefix in this repo | Decision for coding threads here | Evidence |
|-----------|---------------------|----------------------------------|----------|
| Mail | Not observed | **Switch off** | No call in the search scope |
| Drive | Not observed | **Switch off** | No call in the search scope |
| Meeting notes | Not observed | **Switch off** | No call in the search scope |
| Documents | No `mcp__*` identifier. Skills say "docs tool" | **Keep** | `.claude/skills/issue-maker/modules/create/doc-gate.md` offers a shared doc only when the session has a docs tool or skill. `.claude/skills/issue-maker/modules/create/coherence.md` reads that doc with the docs tool that wrote it. The live mapping from that phrase to a Desktop connector prefix is not sampled |
| Browser | `mcp__Claude_Browser__*`, `mcp__claude-in-chrome__*` | **Keep** (built-in and extension browser tools, not account connectors) | `.claude/rules/safety.md` and `.claude/skills/quotas/SKILL.md` prescribe both prefixes. `.claude/skills/pr-monitor-and-manage/SKILL.md` prescribes the same ladder. `.claude/reference/browser-capability-rung.md` is the ladder those calls follow |
| Screen control | Not observed | **Switch off** | No call in the search scope. The same search found no "screen control", "computer use", or `computer-use` call |
| Scheduled tasks | `mcp__scheduled-tasks__*` | **Switch off** | `.claude/rules/scheduling-reliability.md` names the prefix and declines it in favor of Monitor. `.claude/reference/cross-session-durability.md` records why |
| Artifacts | No `mcp__*` identifier | **Keep** | `.claude/skills/pm/modules/flow/progress.md` and `.claude/skills/pm/modules/flow/launch.md` point at the persistent project board in `.claude/reference/pm-output-templates.md`. That section publishes through a private Artifact publisher after the operator chooses publication. The live mapping to a Desktop connector prefix is not sampled |

`mcp__ccd_session__*` and `mcp__ccd_session_mgmt__*` are session management (chips, usage, session list). Rules and skills call them. They are not account connectors and they are not on the switch-off list.

### Switch-off path

The switch-off path is **`blocked`**. The missing control is a switch that applies to this repo or to one thread and leaves the account's other work connected. Nothing was switched off. The smallest next check is to open a local Code-tab session of this repo after a Desktop update, use the `+` menu beside the prompt, and record whether a connector can be left out of that thread alone.

Project settings do not control connectors the Desktop app delivers to local and SSH Code sessions. Official sources:

- [How connectors reach Claude Code](https://code.claude.com/docs/en/mcp#how-connectors-reach-claude-code) and [Disable claude.ai connectors](https://code.claude.com/docs/en/mcp#disable-claudeai-connectors): the Desktop app registers these connectors as in-process `type: "sdk"` servers. `disableClaudeAiConnectors`, `ENABLE_CLAUDEAI_MCP_SERVERS`, and `allowAllClaudeAiMcps` apply only to connectors Claude Code fetches itself. No MCP setting and no `managed-mcp.json` reaches the Desktop-delivered set. `/mcp` toggles a fetched connector for the current project by writing `disabledMcpServers` in `~/.claude.json`. That toggle is the fetched-connector path.
- [`disabledMcpjsonServers`](https://code.claude.com/docs/en/settings-reference): rejects servers named in a project's `.mcp.json`. This repo has no `.mcp.json`. The key does not name Desktop-delivered connectors.
- [`deniedMcpServers`](https://code.claude.com/docs/en/settings-reference): in-process `type: "sdk"` servers are exempt, which is how Desktop delivers these connectors.
- [Connect external tools](https://code.claude.com/docs/en/desktop#connect-external-tools): the Code tab `+` menu adds connectors in a local or SSH session. Manage and disconnect go through Customize (or Plugins) in the sidebar, and that configuration syncs through the claude.ai account. The page does not describe a per-thread switch-off.
- The documented way for a user to keep a Desktop-delivered connector out of their own sessions is to disconnect it at [claude.ai/customize/connectors](https://claude.ai/customize/connectors). That disconnect covers the user's sessions. It is account-wide. It is not an approved path for this repo, and it was not used.
- Organization connector tool controls can mark a tool `blocked`. The same setting applies in Desktop and in claude.ai chat, so it cannot withhold a tool from coding threads here while leaving chat alone. That control was not used.

The open question on the issue is answered from those pages: a project settings file cannot switch these connectors off for this repo. Whether the Code tab `+` menu can omit one connector from a single thread was not checked live. That check is the blocked item above.

### Sub-agents

**Connector instruction text:** `blocked`. No all-on Code-tab thread was opened, so a `general-purpose` sub-agent was not spawned there, and neither was `phase-c-merger` or `researcher`. This page does not claim that sub-agents inherit the connector instruction blocks, and it does not claim that the blocks are absent. The next check is the one the issue names: in a fresh all-on Code-tab thread, spawn `general-purpose` with a brief that does not mention connectors or the browser, and record three separate counts — instruction text present and where it sits, connector tool names available, and tools actually called. Do not ask for a connector call. A self-report without provenance stays `inconclusive`.

**Tool access is a different record.** `.claude/reference/browser-capability-rung.md` §Subagent reachability lists `phase-a-fixer`, `phase-b-reviewer`, `pm-worker`, `phase-c-merger`, and `researcher`; it has no row for `silent-failure-hunter`. `phase-a-fixer`, `phase-b-reviewer`, and `pm-worker` declare no `tools:` line, so they inherit the full tool set of the session that spawns them. `phase-c-merger`, `researcher`, and `silent-failure-hunter` declare `tools:` and do not list a connector prefix, so those tools are outside their set. Custom agents also inherit the project `CLAUDE.md` and `.claude/rules/*.md` snapshot (`.claude/reference/phase-decomposition.md`). That snapshot is the rule corpus. It is not a measurement of the Desktop connector instruction blocks.

### Smoke tests

Not applicable. No connector was switched off, because Thread B was blocked and the 2,000-token rule was not applied. The browser-ladder task and the artifact publish were not run.

The next check runs only after a scoped switch-off whose measured saving is at least 2,000 tokens: a read-only, web-only task that reaches the browser rung in `.claude/rules/safety.md` through `mcp__Claude_Browser__*`, with no sign-in and no settings change, and the `/pm` board rendered with `--html` as `.claude/reference/pm-output-templates.md` describes. Publish only after an explicit confirmation, to a private stable URL. If no private publisher is available, that artifact check stays `blocked` and the local-file fallback is the check that remains.

---

## Follow-Up Items

- [x] **FU-6a:** First interactive capture recorded in the [Baseline Table](#baseline-table) (#1158)
- [ ] **FU-6b:** Re-measure after disabling `graphite-mcp@claude-code-graphite` to quantify the schema savings. Issue #2607 did not measure that server
- [ ] **FU-6c:** Issue #1877 repairs message-usage telemetry but does not measure context-floor rows; keep manual `/context` capture until a supported source replaces it. The connector pass was not that replacement
- [x] **FU-6d:** [Paired startup measurement](#paired-tool-search-measurement-2026-11-09-utc) verified default MCP deferral and measured its impact (#1160)
- [ ] **FU-6e:** Desktop account connectors ([#2607](https://github.com/auerbachb/claude-code-config/issues/2607)). The inventory, the `blocked` switch-off path, and the project-settings answer are in [Desktop account connectors](#desktop-account-connectors). Still open: a fresh Code-tab pair at one commit and one model with no prompt typed, the 2,000-token decision, whether sub-agents inherit the connector instruction text, and the post-switch smoke tests. FU-6b stays open. FU-6c still applies
