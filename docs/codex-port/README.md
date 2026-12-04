# Plan for separate Claude Code and Codex configurations

**Migration design.** Keep the existing `.claude/` provider tree, add a sibling `.codex/` provider tree and extract shared code only when two tested callers need the same contract. The first Codex release should let an operator get a PR status report, evaluate a review finding, audit Markdown, request a standup and summarize the current chat. Defer operations that launch workers, alter GitHub state or control Desk until each has a verified authority and lifecycle model.

The [inventory](inventory.md) accounts for all **1,598 tracked paths** at [a347546c](https://github.com/auerbachb/claude-code-config/tree/a347546cb51a70cb943c54d075ebef6ea4528ab0), classifies all **40 skills**, and covers all rules and hook event families. The first local skill release is available below. The evidence comes from the tracked repository, official product documentation checked on December 3, 2026, and the installed CLI's version and help (`codex-cli 0.170.0`). Authenticated connector writes, paid model evaluations and a Desk controller trial remain later gates. [Tracking issue](https://github.com/auerbachb/claude-code-config/issues/2757)

## Using the five local skills

Open a trusted checkout in Codex and start a new chat. The tracked
`.agents/skills/` links load these packages directly from `.codex/skill-src/`.
The project configuration uses the Codex `AGENTS.md` hierarchy. For a reporting
session, start `codex --sandbox read-only`. The Markdown analyzer streams its
inputs through pipes and can run with filesystem writes disabled. GitHub reports
need an authorized connector or a shell that permits authenticated GitHub reads.
If access is unavailable, the reports identify the missing evidence.

| Request | Result |
| --- | --- |
| `$pr-status` | Open PRs with current head, checks, unresolved discussions and evidence gaps. Requires GitHub read access. |
| `$receiving-code-review` followed by a finding | Assessment against the current code and a proposed response. |
| `$markdown-audit` followed by a file or directory | Located findings from a read-only audit of the selected checkout. |
| `$standup` | Merged PRs and closed issues in the selected repositories since the preceding workday, plus the signed-in user’s currently open PRs. |
| `$tldr` | A recap of the visible conversation, including pending decisions. |

**Optional personal install.** Run `./setup-codex.sh --plan` to preview paths,
then `./setup-codex.sh --apply` to make the five skills available in unrelated
repositories. The publisher uses Python 3.9+, Git, and a local checkout.
It installs links under `~/.agents/skills/` and two named profiles under
`$CODEX_HOME` (default `~/.codex`). With a personal install, use
`codex -p config-report` in other repositories and `codex -p config-report-project`
in this source repo or its worktrees. Both profiles select a read-only shell.
The project profile hides the personal copies so each skill appears once.
Plain sessions with both installations can list both copies.

Reapply to update. `./setup-codex.sh --uninstall` removes the recorded links.
Content-addressed snapshots remain under
`${XDG_DATA_HOME:-$HOME/.local/share}/claude-code-config/codex-pilot/releases/`.
If a destination or active snapshot has been edited, the publisher reports its
path so the owner can preserve the changes before retrying. Personal settings,
credentials and Claude installation are outside the publisher's scope.

## Source and install layout

```text
repo/
  .claude/                    Claude skills, agents, rules, hooks and provider adapters
  .codex/                     Codex project configuration
    config.toml               trusted project defaults
    hooks.json                selected local hook registrations, after the hook pilot
    hooks/                    adapters for actual Codex payloads
    rules/                    tested shell escalation rules
    agents/                   standalone agent TOML, when role tests pass
    skill-src/<name>/         Codex-authored SKILL.md, references and scripts
    profiles/                 distribution templates for optional user profiles
  .agents/skills/<name>       repo discovery links to selected .codex/skill-src entries
  shared/                     extracted contracts, scripts and hermetic fixtures
  desk/                       shared queue CLI, schema and provider-specific capture/delivery
  AGENTS.md                   project guidance and the existing managed claim block
  CLAUDE.md                   Claude project and global guidance entry point
  global-settings.json        existing Claude installer template
  setup.sh                    existing Claude install entry point
  setup-skills-worktree.sh    existing Claude publication entry point
  setup-codex.sh              proposed opt-in Codex publisher with plan/apply/uninstall
  .github/ and tests/         cross-provider checks
```

`skill-src/` and `profiles/` above are **authoring directories chosen for this repo**. Publish skills into Codex's documented `.agents/skills` discovery locations. Publish an optional CLI profile as `$CODEX_HOME/<name>.config.toml` when that client version supports it. Codex walks from the working directory up to the repo root for project skills, also reads `$HOME/.agents/skills`, supports linked skill directories, and can list two skills with the same name. Use one publication mode per skill per project. An installer should show collisions and allow an owner to select the repo or personal copy. Smoke-test discovery in this repo, a nested folder, a linked worktree and an unrelated repo. [Build skills](https://learn.chatgpt.com/docs/build-skills) · [Advanced configuration](https://learn.chatgpt.com/docs/config-file/config-advanced)

Keep the existing Claude worktree, settings merge, per-skill and per-agent links, and session-start and launchd refresh paths working through the existing entry points. `global-settings.json` and root `CLAUDE.md` are active compatibility contracts. The 622 tracked files mentioning a literal Claude-home path make a repo-wide move expensive. If a future change relocates a root template or helper, leave its old entry point in place until installer, selectors, generated catalogs and downstream bootstrap fixtures exercise the new location. [Architecture](../../ARCHITECTURE.md) · [Claude symlink rules](../../.claude/rules/skill-symlinks.md)

For personal Codex installs, publish from a versioned checkout or release directory such as `~/.local/share/agent-config/releases/<sha>/`. Keep a manifest of installed paths, source revision and pre-install ownership. Use a lock and an atomic revision switch. The preview reports owned paths to update and collisions requiring owner input. A second apply must yield zero changes. Keep owner configuration and pre-existing `AGENTS.override.md` intact. Prefer a named profile over rewriting personal settings. An edited owned file requires a new diff at rollback. Scope uninstall to entries and links the manifest still owns. Verify interrupted and simultaneous installs. Account tokens, session archives, chat history, usage records, local Desk rows and trust decisions belong outside the distribution.

## Map the harnesses by behavior

| Existing behavior and evidence | Codex design decision | Proof before release |
| --- | --- | --- |
| `CLAUDE.md`, 20 auto-loaded Markdown rules, and `.claude/settings.json` deduplication | Keep persistent project instructions short in root or nested `AGENTS.md`. Start with claims, worktree boundaries, verification and release authority. Load lengthy review and PM procedures from skills. Codex uses one nonempty instruction file per level, applies deeper instructions later and defaults to a 32 KiB project-doc limit. | Run in a nested synthetic project with global, project and override instructions. Verify scope and the claim block. [Instruction discovery](https://learn.chatgpt.com/docs/agent-configuration/agents-md) |
| `global-settings.json` selects Sonnet, sets two Claude environment variables, `bypassPermissions`, 9 allows, 85 denies and a terminal status line | Make Codex configuration a separate schema. A candidate local coding profile uses `sandbox_mode = "workspace-write"` and `approval_policy = "on-request"`. Use a read-only profile for reporting. Respect client and administrator constraints. Translate each required safety property into sandboxing, a scoped command rule, a hook decision or a server-side permission with a test. The script status line can stay in Claude. | Strict config parsing with the supported CLI, isolated filesystem/permission probes, and explicit unsupported routes. Record app/CLI version and effective capabilities. [Configuration reference](https://learn.chatgpt.com/docs/config-file/config-reference) · [Sandbox](https://learn.chatgpt.com/docs/sandboxing) · [Command rules](https://learn.chatgpt.com/docs/agent-configuration/rules) |
| Claude skill `triggers`, `argument-hint`, `allowed-tools`, `model`, `disable-model-invocation`, slash commands and `$ARGUMENTS` | Write a native `SKILL.md` with `name` and a task-specific `description`. Put argument examples in the body, resolve references relative to the installed package and test explicit `$skill` invocation. Use `agents/openai.yaml` for UI metadata, tool dependencies or `policy.allow_implicit_invocation: false`. Choose models at the client/agent layer. A skill's prose cannot restrict connector scopes. | Test discovery, explicit invocation, expected and unrelated prompts, missing tools, and execution from another repo. Retain source attribution where applicable. [Build skills](https://learn.chatgpt.com/docs/build-skills) |
| `issue-claim*.sh`, `pr-claim-line.sh`, `merge-gate.sh` and current-head review evidence | Extract a CLI boundary with explicit repo, issue/PR, caller and revision. Retain exit codes and JSON shapes for existing Claude callers, hashed holder in PR body, stale/unknown distinctions, and server-side checks on current HEAD. Separate read operations from authorized writes. | Race two simulated providers, then retry after a crash. Exercise closed/unknown/held claims, changed SHA, stale review, unresolved threads and withdrawn authorization. [Claims](../../AGENTS.md) · [Merge gate](../../.claude/scripts/merge-gate.sh) |
| Claude event matcher, input/output schema and hook auto-registration | Register reviewed Codex adapters in a trusted `.codex/hooks.json` layer. For example, normalize `PreToolUse` shell/patch input to repo, worktree, candidate paths and operation. Call the existing guard logic and return Codex's supported deny response. Keep prompts and raw arguments out of telemetry. Separate operations whose provider lacks a matching event. | On a scratch repo exercise shell, `apply_patch` and the relevant connector route, including untrusted, missing, duplicate and simultaneous hook cases. Record blocked, allowed and uncovered paths. Never rely on hook registration alone for branch protection. [Hook coverage, trust and schemas](https://learn.chatgpt.com/docs/hooks) |
| Six Claude agent roles and `model-fleet.json` | Map `researcher` and `silent-failure-hunter` to evidence-only review roles. Map `phase-a-fixer` to a scoped implementation role, `phase-b-reviewer` to independent review, `phase-c-merger` to evidence verification with merge authority in a separately authorized action, and `pm-worker` to scoped issue administration. Codex agent TOML uses `name`, `description` and `developer_instructions`. It inherits parent permissions, provider and MCP servers. Pin both model and effort only for an intentionally fixed role. | Launch the evidence-only role from a capability-restricted parent. Verify effectful credentials and tools are unavailable where required, child identity is bound, and handoff schema/revision is checked. Honor explicit delegation and each surface's available tools. [Claude role catalog](../../.claude/agents/README.md) · [Codex subagents](https://learn.chatgpt.com/docs/agent-configuration/subagents) |
| Claude `Monitor`, chip launching, `AskUserQuestion`, pause/wake and `~/.claude` handoff files | A finite PR watch stays in its active chat through its terminal result. For supported desktop workflows, inspect or wait on explicitly authorized task identities. Use a native question control when available or a numbered reply. For requested recurring work, use a separately configured scheduled task with its own scope. Store any portable handoff under a versioned contract keyed by provider, project, task and generation. | Simulate cancellation, restart, missing capability, stale ownership and a second worker. Never infer a decision from silence. A CLI-only install must accurately report which desktop controls are unavailable. [Scheduled tasks](https://learn.chatgpt.com/docs/automations) · [Existing handoff schema](../../.claude/reference/handoff-file-schema.json) |

### What a native pilot looks like

For `pr-status` the current skill resolves `pr-state.sh`, `merge-gate.sh` and `cr-review-hourly.sh` from Claude install paths. Preserve its output contract and missing-helper error. Verify all three and their transitive reads/writes before extraction. A connector-backed dashboard must fetch the PR head, checks including their SHA, unresolved thread state with pagination and review authority. If the connector lacks a field, use the authenticated scoped CLI query when available. If neither can establish it, show **unknown** and explain the missing evidence. This pilot gets read-only GitHub access. A branch-protected merge remains a separate capability. [Current skill](../../.claude/skills/pr-status/SKILL.md)

`receiving-code-review` can carry its evidence rubric and attribution into a short native skill. Replace Claude rule file pointers with installed shared references. `markdown-audit` can reuse its Python analyzer after testing module-relative resource lookup from an unrelated worktree. `tldr` can use the current chat without inspecting private session stores. `standup` needs the workday helper and repo-bound history. Its fixture should span a workday boundary. Test each at the installed entry point with the same sanitized corpus on both providers. [Review rubric](../../.claude/skills/receiving-code-review/SKILL.md) · [Audit analyzer](../../.claude/skills/markdown-audit/mdaudit.py) · [Standup skill](../../.claude/skills/standup/SKILL.md)

### Tool access and surfaces

| Surface | Intended support | Fallback or release gate |
| --- | --- | --- |
| Local Codex CLI and IDE | Repo guidance, native skills, local files, Git/`gh` and configured MCP when available. Use `codex exec` in hermetic test projects for authorized smoke tests. | Probe the supported client and capabilities. Provide text answers and active-session polling when desktop chat controls are unavailable. [Non-interactive mode](https://learn.chatgpt.com/docs/non-interactive-mode) |
| Codex desktop | Same repository skills with connected GitHub tools when authorized. Scope worktree and chat operations to the project and use actual tool discovery. | Keep a chat ID separate from a Git branch, OS process or Claude session ID. Recheck after restart. Use app scheduling only for an authorized recurring workflow. [Customization](https://learn.chatgpt.com/docs/customization/overview) · [Scheduled tasks](https://learn.chatgpt.com/docs/automations) |
| Hosted ChatGPT Work | For useful read-only workflows, package instructions and references as a plugin and use authorized app/MCP operations. Private GitHub, Drive, Slack or calendar data requires a scoped connection. | A local repo install does not deploy a Work plugin. Test real connector coverage in a test workspace. Show missing permissions or unavailable data. A local CLI or local Postgres dependency requires an explicitly connected environment. [Plugin packaging](https://developers.openai.com/plugins/build/plugins) · [MCP](https://learn.chatgpt.com/docs/extend/mcp) |
| Codex cloud jobs | Use checked-out source, explicit setup and configured permissions. Gate a fixture-backed read-only job before supporting a hosted workflow. | No dependency on a developer's Mac, Keychain, launchd, Claude worktree or personal connector session. Cloud orchestration has different hook support. [Cloud environments](https://learn.chatgpt.com/docs/environments/cloud-environments) · [Hook surfaces](https://learn.chatgpt.com/docs/hooks) |

An example connector action is “fetch the current PR head and check runs for the bound repository.” Discover the actual connected tool names and permission scopes at run time. On a 403 distinguish inaccessible data from an empty result. Where a local `gh` fallback exists, verify its repository and authentication context first. Keep write authorization attached to the specific operation, including replying, filing, inviting paid reviewers and merging. Regular Chat, Work, Codex CLI, Codex desktop and API authentication can expose different capabilities. Do not distribute tokens, raw private content or browser profiles.

### OpenAI model routing

Use **GPT-6.2 Astra, Extra High** (`gpt-6.2-astra` and `model_reasoning_effort = "xhigh"`) for an explicitly requested architecture audit like this one. Evaluate **GPT-6.2 Sol, Medium** for routine implementation, review and writing. A repeated, deterministic summarization job can evaluate **GPT-6 Luna, Low** against Sol using the same fixtures. Keep surfaces, dated model IDs, allowed efforts, task classes and cost controls in a Codex-owned routing record. Probe available models on the target client and honor explicit user choice. If that choice is unavailable, report the limitation before a material substitution. [Model selection](https://learn.chatgpt.com/docs/model-selection) · [Codex model IDs](https://learn.chatgpt.com/docs/models)

Retain Claude's model fleet, reserve logic and evaluation results as provider-owned. Do not infer OpenAI limits from Claude's context, output caps or pricing table. A separate OpenAI evaluation can report task success, unauthorized actions, false “ready” outcomes, latency and measured usage. Record model ID, effort, prompts, fixture revision and budget. Treat missing provider totals as unknown. Use deterministic checks for claims, files, gates and authorization before adding a model judge. Keep paid evaluations opt-in and use a predeclared budget. [Current routing contract](../../.claude/reference/task-model-routing.md) · [Existing evaluation harness](../../.claude/scripts/behaviour-test.sh)

### Desk and account state

The existing Desk has one active controller and stores operator answers in PostgreSQL. Read-only access through `desk/bin/human-queue.sh` is an early, separable option. Keep the Claude controller until a disposable Codex profile demonstrates scoped ticks through an idle interval, an active question and a restart inside the configured 15-minute freshness limit. Verify handoff to a second controller rejects the old controller, answers survive, and a queued Decision pointer has a separate acknowledgment. A queued pointer is evidence of enqueue only. [Existing Codex Desk decision](../../.claude/reference/codex-desk-decision.md) · [Store and CLI](../../desk/README.md)

The existing Codex usage reader already negotiates an account-specific app-server rate-limit read. Reuse fixture tests for supported shapes and report missing or stale observations. Keep account registration, browser/profile bindings and credentials separate from either provider's install manifest. Owner verification of adopted Mac folders already has its own issue. [Quota adapter](../../.claude/reference/ai-quotas-codex.md) · [Existing owner verification](https://github.com/auerbachb/claude-code-config/issues/2643)

## Delivery sequence and exit gates

Each row is a future reviewable work item. Phase 2 and phase 3 can proceed independently after phase 1. Only completed gates should change advertised capabilities.

| Phase and dependency | Deliverable | Acceptance and rollback |
| --- | --- | --- |
| **1. Establish baselines** | Record inventories, rule budgets, executable/symlink modes, installer behavior, existing check names and a capability matrix per client. Make changed-path selection aware of proposed provider and shared paths before introducing runtime files. | Existing Claude setup in a throwaway home still discovers all 40 skills, six agents and expected hooks. Test fresh install, repeat install, owner edits, legacy paths and dirty checkout. Require full-suite selection for unknown runtime paths. Roll back the isolated test/selector change if detection regresses. |
| **2. Ship local read-only skills** · 1 | A separate opt-in Codex publisher, discovery projection, short guidance and the five pilots. Start with the rubric and Markdown analyzer, then add dashboard helpers, standup and summary. | Confirm explicit and implicit discovery, unrelated prompts, missing access, external CWD, nested scopes and unchanged Claude installation. Verify repeat install, collisions and uninstall from a synthetic account. Revert the managed revision or withdraw the five projections. |
| **3. Extract shared contracts** · 1 | Extract one caller pair per PR. Begin with claim/holder decisions, current-HEAD PR evidence, then handoff IDs and state locking. Keep provider-specific paths in wrappers. | Feed old and new callers identical fixtures and compare JSON, exit codes, stderr contract, lock scope, retries and concurrent writes. Read older handoffs with missing provider fields as legacy Claude records. Restore old implementations via wrappers while retaining compatible records. |
| **4. Add bounded writes and guards** · 2 + 3 | Native Codex hook adapters plus reviewed `start-issue`, `issue-maker`, `fixpr` and ordinary merge workflows. Exercise local and connector operations independently. | Real trusted/untrusted scratch projects, PR sandbox fixtures, deny/allow pairs, current-head rechecks and permission downgrades. Withhold any action whose guard is unavailable. Roll back the writer skill and its hook registrations together while preserving GitHub protection. |
| **5. Introduce orchestration** · 4 | Add role TOMLs, scoped PM ranking/dispatch, owned PR watchers, typed handoffs and incremental pause/resume capabilities. Release read-only Desk views independently. | Simulate missing workers, duplicate wakes, stale controller, crashes, unknown local state, dropped connections and changed HEAD. Canary one explicitly selected local project. Turn off new launches, checkpoint bound tasks, and drain them before restoring the previous release. |
| **6. Extend surfaces and graduate** · 2 for read-only packaging, 5 for controller operations | Package eligible workflows for Work/hosted surfaces and document CLI/desktop/cloud limits. Desk control, privileged exceptions and account lifecycle each need their own acceptance. | Test authorized and unconnected accounts, declared MCP scopes, clean hosted checkout, restart/liveness and cross-provider rollback. Enable each verified surface separately. Withdraw the optional package or hand Desk control back, preserving durable answers. |

**CI integration.** Keep the six existing workflows. `ac-gate.yml` and `pr-claim-check.yml` enforce PR evidence, `cr-plan-on-issue.yml` and `cursor-review-pr-comment.yml` handle review integration, and `rule-lint.yml` and `hook-scripts.yml` carry lint and test coverage. The current shell runner discovers four specific test directories. The changed-path selector recognizes `.claude/`, `.github/`, `desk/` and `tests/` references. Extend both before putting suites under `.codex/` or `shared/`, or initially register fixture suites in an already-discovered directory. Preserve macOS's existing weekly/manual lane and Linux/Python PR checks. Exercise Python 3.9 compatibility. Use fixtures and stub GitHub, tool and model responses in normal CI. [Test discovery](../../.github/scripts/run-hook-tests.sh) · [Path selector](../../.github/scripts/select-hook-tests.sh) · [Workflow definitions](../../.github/workflows/)

**Release decision.** For each pilot require deterministic fixture agreement on required output fields, zero unauthorized writes, zero false merge-ready decisions, and a reproducible install/rollback from the previous supported revision. Record which surface/version and fixture produced each result. Run live tests separately from offline CI with synthetic repositories, throwaway Desk schemas and explicitly authorized accounts. If a surface lacks a reliable test or capability, keep that skill at its documented disposition and ship the independently verified slices.
