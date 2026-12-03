# Configuration port inventory

Baseline [a347546c](https://github.com/auerbachb/claude-code-config/tree/a347546cb51a70cb943c54d075ebef6ea4528ab0) contains **1,598 tracked entries**. The counts below include tests, diagrams, dotfiles, vendored fixtures and four symlinks. They exclude untracked worktrees, home directories and local session data. This is a path census with a content review of the manifests, configuration, catalogs, representative implementations and their tests. A helper earns shared status only after its call graph and fixtures pass the gates in the [migration plan](README.md).

## Coverage by source

Each tracked path falls into one row. Counts refer to this commit.

| Source | Entries | Destination and treatment |
| --- | ---: | --- |
| `.claude/scripts/` | 622 | 201 top-level files, 77 library files, 331 test or support files and 13 generated category docs. Keep existing paths callable. Extract individual contracts behind wrappers as two provider clients need them. |
| `.claude/reference/` | 332 | 321 root entries, 7 catalog pages and 4 diagrams. Keep historical audits dated. Promote a schema or current runbook with its consumers and owning tests. Publish only material a Codex skill actually uses. |
| `.claude/skills/` | 117 | 39 manifest-backed directories with their scripts/modules and one Desk symlink. Dispositions below include the symlink target. |
| `.claude/hooks/` | 84 | 44 direct files, including Desk links, 37 test/support files and 3 libraries. Keep the Claude event adapters. Evaluate the decisions behind them against Codex's event coverage. |
| `.claude/rules/` | 21 | 20 Markdown rules and the budget cap. Keep the existing Claude load path and lint budget. Codex guidance routes to selected contracts as set out below. |
| `.claude/behaviour-tests/` | 16 | 14 scenarios, one judge prompt and one pricing file. Adapt provider-neutral intent to a separate Codex evaluation lane. The current runner submits a rule corpus to Claude's API and does not exercise tool enforcement. |
| `.claude/agents/` | 7 | Six Claude agent definitions plus the index. Map each role separately in the plan. |
| `.claude/memory/` | 5 | Tracked project notes. Curate stable project facts into guidance or references through review. Exclude runtime memory from distribution. |
| Other `.claude/` entries | 7 | `settings.json` controls duplicate Claude instructions. `account-config.md` holds account policy, `pm-config.md` holds repo policy, `model-fleet.json` and its resolvers belong to Claude. `skill-usage.csv` and `data/skill-usage.json` are telemetry artifacts. `git-hooks/pre-commit` protects root-main commits across clients. |
| `desk/` | 271 | 83 executable/library entries in `bin/`, 17 SQL migrations, 101 tests/support files, 31 docs, 23 skill files, 6 hooks, 7 figures and 3 root files. Keep the PostgreSQL store, schema and CLI as one subsystem. Put event capture, delivery and controller ownership behind explicit provider boundaries. |
| `.github/` | 68 | 60 scripts and tests, 6 workflows, Dependabot and hook timing weights. Preserve status-check identities, permissions, selector behavior and reviewer grant rules. |
| `tests/` | 36 | 32 Python test modules, two shell entry points, installer Dockerfile and README. Add Codex or two-provider installation fixtures alongside the relevant existing ones. |
| Root files | 12 | `AGENTS.md`, `CLAUDE.md`, `global-settings.json`, `setup.sh`, `setup-skills-worktree.sh`, `.coderabbit.yaml`, `.gitignore`, `README.md`, `ARCHITECTURE.md`, `CONTRIBUTING.md`, `SETUP.md`, `LICENSE`. Preserve named entry points, vendor config and license. Update onboarding and ownership diagrams when a supported install exists. |
| **Total** | **1,598** | **1,211** under `.claude/` and **387** elsewhere. |

The script catalog already separates PR state and polling, review escalation, merge sequencing, release cadence, review threads, state locking, scheduling, PM, token measurement, telemetry, trust/worktrees, utilities and tests. Start extraction with claim receipts, normalized PR evidence and lock primitives. Scheduling, model/usage observation, launchd and trust repair have stronger provider or machine dependencies. Keep release/TestFlight behavior opt-in to projects that use it. Library and fixture directories require their own dependency scan in addition to the generated catalog. [Script catalog](../../.claude/scripts/README.md) · [Reference catalog](../../.claude/reference/README.md)

A scan of tracked regular text files counted **622** with at least one literal Claude home path (`~/.claude`, `$HOME/.claude` or `${HOME}/.claude`), **332** with `CLAUDE_` environment names and **276** with at least one of `AskUserQuestion`, `TaskCreate`, `TaskStop`, `SendMessage`, `Monitor`, `PreToolUse` or `PostToolUse`. Counts overlap and include prose and tests. Dynamic path construction is outside these counts. Preserve the old path while migrating a helper and search its callers before cutting it over.

## Skills and their dependencies

The Claude catalog exposes 40 names. Git tracks 39 `SKILL.md` files under `.claude/skills/` and the fortieth under `desk/skill/`. `.claude/skills/desk` points to the latter. Across the 40 manifests, all use `name` and `description`, 33 use `argument-hint`, 28 use `triggers`, 6 specify `model`, 4 specify `allowed-tools` and 1 uses `disable-model-invocation`. Load companion files with their parent skill. For example, the PM subtree has 31 entries, issue-maker has 22, and go-on has 10. [Claude skills](../../.claude/skills/) · [Desk skill](../../desk/skill/)

“Pilot” means an early Codex workflow with fixture-backed behavior. “Adapt” requires the dependency in the last column. “Split” gives one part a separate release gate. “Hold” keeps the current Claude capability available and defines what would justify Codex support. Names are source names, independent of the target's invocation syntax.

| Source skill | Decision | Codex scope and acceptance condition |
| --- | --- | --- |
| `admin-merge` | Hold | Preserve the owner-only exception semantics in the existing helper. Ship only after an explicit authorized operation, branch policy and negative authorization tests can be distinguished on the target surface. |
| `afk` | Adapt | Use the presence contract and bounded questions. Test exact session scope and expiry. |
| `babysit-pr` | Adapt | Watch one requested PR in its active chat. Poll current-head evidence until completion or a named blocker. Test cancellation, changed HEAD and recoverable CI failure. |
| `babysit-pr-stop` | Adapt | Cancel the watcher owned by this chat and PR. Verify other watchers continue. |
| `back` | Adapt | Read authorized Desk answers and a scoped presence digest. Test missing or stale Desk. |
| `board` | Adapt | Build the board from durable round membership and timestamps. Show “unknown” when bindings are missing. |
| `desk` | Split | Start with read-only CLI views. Gate controller takeover, scoped ticks and answer delivery on a real same-chat liveness trial. |
| `end` | Hold | Require an inventory of recoverable tasks owned by this chat and durable checkpoints before claiming long-stop parity. |
| `end-resume` | Hold | Validate provider, repository, profile and exact chat against the checkpoint. Resume only selected work. |
| `fixpr` | Adapt | Reuse normalized review evidence. Test stale reviews, duplicate findings, current-HEAD CI, scope for fixes, replies and thread resolution. |
| `go-on` | Split | First offer a recovery report from a deliberately saved handoff. Resume launch/merge work only after ownership and idempotency fixtures pass. |
| `inbox` | Adapt | Use a user-provided scan and Desk's import/confirmation flow. Test duplicate imports and unresolved marks with synthetic images. |
| `infra-cost-audit` | Adapt | Retain the isolated collector and opt-in provider configuration. Report inaccessible providers as unknown. Test preview without contacting billing accounts. |
| `issue-maker` | Adapt | Use the connected GitHub action or authenticated CLI in the bound repository. Preserve drafts, batches, explicit writes and duplicate detection. |
| `leave-by` | Adapt | Store time zone and deadline with scoped dispatch state. A passing test declines an overlong pipeline across local midnight. |
| `markdown-audit` | Pilot | Package the existing analyzer and rubric beside the Codex skill. Separate its read-only report from approved issue filing. |
| `memory-clean` | Hold | Current input is Claude project memory. Any Codex counterpart needs a supported, scoped memory-management interface and explicit deletion criteria. |
| `merge` | Adapt | Call the shared merge gate on the exact SHA. Recheck after concurrent pushes and before a permitted merge. |
| `merge-conflict` | Adapt | Use its resolver in a disposable worktree. Test staged and conflicted files plus ambiguous cases handed to the operator. |
| `pause` | Split | Stop owned work in this chat first. Defer repository-wide or machine-wide control until scoped cancellation and receipt tests pass. |
| `pause-resume` | Hold | Require matching pause generation and explicit work selection. Test retry after a partial resume. |
| `pm` | Split | Deliver GitHub-backed read-only backlog ranking first. Retain PM modules for planning, mode changes, dispatch and continuous work behind separate gates. |
| `pm-clean` | Split | Start with a preview of stale issues and worktrees. Gate changes on ownership, dirty worktrees and explicit operator selection. |
| `pr-monitor-and-manage` | Split | Start with a fleet snapshot. Add active-chat management only after tests for bounded workers, cancellation and per-PR claim ownership. |
| `pr-monitor-and-manage-stop` | Hold | Enable with the fleet manager. Verify only the selected manager generation is stopped. |
| `pr-monitor-and-manage-wake` | Hold | Enable with durable manager identity and resume-once tests across restarts. |
| `pr-status` | Pilot | Supply the read-only dashboard with current-HEAD checks, unresolved discussions and missing-data states. Its three helper dependencies need resolution outside the Claude checkout. |
| `presence` | Adapt | Retain declarative availability and expiry. Bind the scope to an explicit repo/user context and test independent users. |
| `quotas` | Split | Reuse the existing Codex rate-limit adapter via a profile selected by the operator. Keep absent figures unknown. Quota visibility grants no authority to dispatch or spend. |
| `quotas-setup` | Hold | Keep account registration and interactive sign-in separate from distribution. Use synthetic profiles for the port. Existing-account adoption has its own owner test. |
| `receiving-code-review` | Pilot | Carry the evidence and reasoned-decline rubric with its attribution. Test a useful and a stale suggestion against the actual code. |
| `review-stack-audit` | Adapt | Reuse vendor evidence and owner grant rules. Verify a report can be produced without triggering paid reviews. |
| `safe-close` | Split | Return a scoped inventory first. Gate every “safe” verdict on verified ownership and outstanding task coverage. |
| `standup` | Pilot | Read authorized repo history, preserve the defined workday and report the date window and missing sources. |
| `start-issue` | Adapt | Require an open issue, authoritative claim and explicit holder before worktree creation. Test two providers racing, including closed and unknown outcomes. |
| `subagent` | Adapt | Resolve roles and capabilities for the current Codex client. Test explicit delegation, independent review and return of a scoped result. |
| `tldr` | Pilot | Summarize the current chat. Expose the optional cost mode only if a verified Codex usage source supports its metric. |
| `wave` | Split | Calculate dependency- and path-disjoint candidates first. Treat opening Codex chats as an explicit app action requiring the available client capability. |
| `why-stopped` | Hold | Require a deliberately recorded provider-specific reason, scoped timestamp and editable Desk receipt. Missing evidence stays unknown. |
| `wrap` | Split | Separate reporting, reviewer evidence and authorized merge from Claude-specific post-merge sync and memory capture. Test a changed SHA and partial post-merge bookkeeping. |

## Rules, hooks and installed paths

The 20 Claude rules divide into the following destinations. The names below are stems in [the rules directory](../../.claude/rules/).

| Claude rules | Codex destination |
| --- | --- |
| `main-hygiene`, `safety`, `repo-bootstrap`, `issue-planning` | Brief repository `AGENTS.md` guidance plus shared claim/guard checks and CI. Keep the bootstrap-managed claim block intact. |
| `cr-local-review`, `cr-github-review`, `cr-merge-gate`, `bugbot`, `greptile` | On-demand review skill references backed by shared executable evidence and paid-review grants. |
| `phase-protocols`, `subagent-orchestration`, `handoff-files`, `chip-spawn` | Explicit role instructions, typed handoff contract and provider-native launches. |
| `monitor-mode`, `scheduling-reliability`, `human-queue`, `ask-menu` | Surface-specific procedures with bounded waits, available question tools or typed replies, and scoped Desk integration. |
| `skill-first`, `skill-symlinks`, `trust-dialog-fix` | Native skill discovery and package installation. Retain Claude symlink and trust repair procedures exclusively in the Claude installation. |

The [global template](../../global-settings.json) has **54 handler registrations**, **42 distinct command paths** and **12 event names**. Arguments such as `--stop` are ignored when counting distinct command paths. The three tracked hook symlinks point to Desk's capture, question-leak and stoppage scripts. The fourth symlink is the Desk skill. Registration count measures call sites. Several handlers run on multiple events.

| Claude event | Registrations | Codex disposition |
| --- | ---: | --- |
| `PreToolUse` | 9 | Adapt claim, worktree and protected-file decisions to real shell, patch and connector event shapes. Verify deny/allow pairs before enabling a writer. |
| `PostToolUse` | 7 | Revalidate post-merge and polling signals. Stage telemetry independently from enforcement. |
| `UserPromptSubmit` | 10 | Select only scoped state updates justified by a Codex use case. Recheck input shape and repeated delivery. |
| `SessionStart` | 6 | Start with diagnostics. Keep Claude settings, trust repair, checkout refresh and account selection in their existing installer. |
| `SessionEnd` | 3 | Revalidate cleanup ownership and end reasons using synthetic sessions. |
| `Stop` | 9 | Inventory owned work and capture durable receipts before proposing cleanup. Validate interruptions separately. |
| `SubagentStop` | 5 | Match each Codex child to its parent, worktree and claim before any state transition. |
| `PreCompact`, `PostCompact` | 1 each | Exercise checkpoint preservation, duplicate delivery and reconciliation using provider-owned receipts. |
| `StopFailure` | 1 | Claude rate-limit event. Use an explicitly supported Codex rate-limit/error source when available. |
| `TaskCreated`, `TaskCompleted` | 1 each | Claude task-spend telemetry. Require an independently verified Codex lifecycle or usage source before porting. |

Matching event names still require payload and trust tests. Local Codex maps unified exec to `Bash` and patches to `apply_patch`. A later stdin poll can produce the command's completion. Hosted tools can fall outside local hooks. Matching hooks may run concurrently, and untrusted non-managed hooks are skipped. Design credentials, sandbox, repository permissions and server-side checks to carry their own responsibilities. [Codex hooks](https://learn.chatgpt.com/docs/hooks)

## Reproduce the census

Run from a clone with the baseline object. The path listing does not need either provider installed. The second pipeline displays exact symlink modes and paths.

```sh
base=a347546cb51a70cb943c54d075ebef6ea4528ab0
git ls-tree -r --name-only "$base" | awk -F/ '{n[$1]++} END {for (k in n) print k, n[k]}' | sort
git ls-tree -r "$base" | awk '$1 == "120000"'
git ls-tree -r --name-only "$base" | awk '/^(\.claude\/skills\/[^/]+|desk\/skill)\/SKILL\.md$/'
git show "$base:global-settings.json" | jq '.hooks | map_values([.[].hooks | length] | add)'
```

For a path-by-path ledger, run the following from the repository root containing this plan. It joins Git's modes and symlink destinations to the disposition tables above, validates their counts, and writes one row per baseline entry to stdout. Redirect stdout to a file to filter or diff the ledger. For individual helper extraction the source row is a starting disposition, subject to the call-graph and fixture review in phase 3.

```sh
python3 - <<'PY'
from collections import Counter
from pathlib import Path
import csv
import re
import subprocess
import sys

base = "a347546cb51a70cb943c54d075ebef6ea4528ab0"
document = Path("docs/codex-port/inventory.md").read_text()
scope_table = document.split("## Coverage by source", 1)[1].split("| **Total**", 1)[0]
scope_rows = re.findall(r"^\| ([^|]+?) \| (\d[\d,]*) \| ([^|]+?) \|$", scope_table, re.M)
skills = dict(re.findall(r"^\| `([^`]+)` \| (Pilot|Adapt|Split|Hold) \|", document, re.M))
dispositions = {scope: description for scope, count, description in scope_rows}
counts = Counter()
seen_skills = set()
entries = subprocess.check_output(["git", "ls-tree", "-rz", base])
writer = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
writer.writerow(["path", "mode", "source group", "group or skill disposition", "link target"])
for entry in entries.rstrip(b"\0").split(b"\0"):
    meta, path = entry.decode().split("\t", 1)
    mode, _, oid = meta.split()
    scope = next((s for s in dispositions if s.startswith("`") and path.startswith(s.strip("`"))), None)
    if scope is None:
        scope = "Other `.claude/` entries" if path.startswith(".claude/") else "Root files"
        assert scope != "Root files" or "/" not in path, path
    counts[scope] += 1
    skill = path.split("/")[2] if path.startswith(".claude/skills/") else None
    if path.startswith("desk/skill/"):
        skill = "desk"
    if skill:
        seen_skills.add(skill)
    target = subprocess.check_output(["git", "cat-file", "blob", oid]).decode() if mode == "120000" else ""
    writer.writerow([path, mode, scope, skills[skill] if skill else dispositions[scope], target])
assert counts == {s: int(n.replace(",", "")) for s, n, _ in scope_rows}
assert seen_skills == set(skills) and len(skills) == 40
assert sum(counts.values()) == 1598
PY
```
