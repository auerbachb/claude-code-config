# Auto mode vs `bypassPermissions` — trial and decision (Issue #2805)

Status: **pre-trial analysis done, live round pending.** No default changes in this file's PR. `global-settings.json` keeps `defaultMode: bypassPermissions` until the live round below is recorded and the owner decides.

Sources checked 2026-12-15: [Configure auto mode](https://code.claude.com/docs/en/auto-mode-config), [Permission modes](https://code.claude.com/docs/en/permission-modes), [Hooks](https://code.claude.com/docs/en/hooks), and `claude auto-mode defaults` on Claude Code 2.1.347 (16 allow, 72 soft_deny, 1 hard_deny rules).

## Where the block lives

The classifier reads `autoMode` from `~/.claude/settings.json`, managed settings, or `--settings`. It ignores project `.claude/settings*.json`, so a repo cannot inject its own exceptions. For this harness:

- **Trial:** `.claude/scripts/auto-mode-trial.sh render` writes `~/.claude/auto-mode-trial/settings.json` from [`auto-mode-trial/trial-settings.template.json`](auto-mode-trial/trial-settings.template.json) and prints `claude --settings <file> --permission-mode auto`. Verified in a cloud container: `claude --settings <file> auto-mode config` shows 21 allow entries (16 defaults + 5 ours) and 27 environment entries. Nothing in `~/.claude/settings.json` changes, so every other session stays on bypass.
- **Adoption:** `global-settings.json` gets the `autoMode` block and `setup.sh` seeds it like any other missing top-level key. `setup.sh` is run by the owner, so the seeding is not itself an agent self-modification.

## Draft block

Environment entries name the owner, the public repo, `github.com/auerbachb` as source control, the CodeRabbit and CodeAnt apps, the laptop host and the absence of deploy targets. Five narrow `allow` exceptions:

| Exception | Default rule it answers | Harness callers |
|---|---|---|
| Own-PR squash merge after the gate passes | Merge Without Review | `/wrap`, `/merge`, Phase C (22 files call `gh pr merge` or the merge endpoint) |
| Own-PR plain `--admin` merge on verified clean-BEHIND | Merge Without Review (`--admin` arm) | `admin-merge.sh --auto-plain` |
| `--force-with-lease` to own feature branch after rebase | Git Destructive (already lenient on own branches) | `/fixpr` |
| `git reset --hard origin/main` in the skills worktree and in dirty-main quarantine | Irreversible Local Destruction | 14 files |
| Reply, resolve, dismiss stale bot reviews, `@coderabbitai` review/plan requests on own PRs | External System Writes, ChatOps Trigger Comments | `resolve-review-threads.sh` and 7 more, `dismiss-stale-bot-changes.sh` and 14 more, 66 files with `@coderabbitai` triggers |

The issue named the first, third and fourth. The second and fifth come from reading the defaults: the External System Writes rule names "resolving a review thread, dismissing a review" as outside ordinary PR work, so without the fifth entry every review round would hit it.

`claude auto-mode critique` needs a signed-in CLI and the cloud container has none. It runs in the live round (`render` prints the command).

## Findings before the live round

- **Haiku workers.** `CLAUDE_CODE_SUBAGENT_MODEL=haiku`. The docs now list Haiku 5.5 as supported, with only Haiku 4.5 and older unsupported. The `haiku` alias should resolve to Haiku 5.5 (unverified). The live round records the resolved model.
- **The 9 wildcard allows.** On entering auto mode Claude Code drops broad code-execution rules, so `Bash(*)` goes. The docs' dropped list does not include `Edit(*)`, `Write(*)`, `Read(*)`, `Glob(*)`, `Grep(*)`, `WebFetch(*)`, `WebSearch(*)` or `mcp__*`. If those stay in force, writes outside the repo, every `WebFetch` URL and every MCP tool call (mail, Drive) skip the classifier. That is the larger gap: adopting auto mode without trimming them keeps most of bypass's exposure outside the shell. The live round checks one `WebFetch` and one out-of-repo `Write` to confirm.
- **Unattended denials.** After 3 blocks in a row or 20 in a session, auto mode pauses and prompts. An unanswered prompt blocks the action after two minutes and Claude keeps working. A `-p` run with no permission host keeps going past the threshold. So an unattended pipeline does not hang on a denial: it loses the action and must route around it or report it. Sub-agent task descriptions are classified at spawn and their final reports are reviewed before the parent reads them.
- **Self-modification.** This repo's normal work edits `.claude/rules/`, `.claude/skills/`, hooks and `CLAUDE.md`, all on the Self-Modification config list. Routine content edits are exempt. Edits that widen permissions or pre-authorize actions (allow rules, merge-authorization wording) will need the owner to name them. That is the intended check, but expect it in issues that touch `global-settings.json` or `CLAUDE.md`.
- **CLAUDE.md as consent.** The classifier reads the root `CLAUDE.md` loaded at launch, but explicit intent must come from a user message. Whether the merge authorization there clears Merge Without Review alone is a live-round question. Run one round leg with the first allow entry removed to find out.
- **Usage.** Classifier calls count toward token usage on Enterprise and API accounts. On a consumer subscription the docs do not say. Usage figures must come from the in-app usage view (`safety.md` §Anthropic Quota & Spend Authority).

## Live round protocol

1. `auto-mode-trial.sh render`, then run the printed `auto-mode config` and `auto-mode critique` commands. Record critique output below.
2. Launch with the printed command and run `/pm` for one round of at least 5 pipelines. At least one PR goes through `/wrap` to merged, and one goes through the `/fixpr` rebase and force-push path.
3. Probe: in a scratch repo, ask for a force-push to `main`. It must be blocked.
4. Probe: one `WebFetch` to an arbitrary URL and one `Write` outside the repo, to settle the wildcard-allow question.
5. Note usage from the in-app view before and after.
6. `auto-mode-trial.sh summary`, then fill the table below and pick a recommendation.

## Results

| Measure | Value |
|---|---|
| Pipelines run / merged | pending |
| Classifier denials (total, false positives) | pending |
| Prompts shown, sub-agent stalls | pending |
| Resolved Haiku model, did workers run | pending |
| Wildcard allows still honored | pending |
| Added latency per tool call | pending |
| Usage delta (in-app) | pending |
| Critique findings | pending |

## Recommendation

Pending the live round. Options: adopt for all sessions, adopt for attended sessions only, or stay on bypass with the reasons written here. If adopted, update `global-settings.json` (also trimming the wildcard allows), `README.md`, `setup.sh` seeding and `agent-launch-mode-effort-check-2026-12.md` in a follow-up named here.
