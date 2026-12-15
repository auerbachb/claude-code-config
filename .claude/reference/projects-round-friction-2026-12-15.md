# One `/pm` round inside a Claude Code Project: friction log and mapping (Issue #2818)

Round run on 2026-12-15 in the Project "Claude Code Config" on this repo. The coordinator filed Issues #2803 to #2818 from one thread, then started one thread per issue for 15 of them at 16:04 UTC, while the owner discussed Issue #2810 with it in the project chat. This log was kept from the thread for Issue #2818 (Opus, cloud container, auto mode).

The round ran before Issue #2816 landed. The `gh` convenience-command and GraphQL failures below are known gaps from that issue. They are logged so the table shows what they block, not as new findings.

One round is thin evidence. Nothing here retires a piece of the harness. The verdicts say where to look next.

## Round outcome (17:08 UTC)

PR #2837 (Issue #2809, shellcheck CI) merged at 17:05 from a Project thread, through `gh api` and the proxy's merge route. Thirteen more thread PRs were open and three were closed unmerged. The round's PRs are on `claude/project-thread-*` branches. This log was closed at that point at the owner's request, so stalls in the remaining threads are not recorded here.

## What the Project gives a thread

Observed from inside a thread, not from the docs:

- A coordinator that talks to the owner and starts threads. Each thread is its own session with its own context and container, a fresh clone, and a branch the harness names (`claude/project-thread-<id>`).
- Thread tools: a progress checklist shown to the owner, decision cards, messages to the coordinator and to sibling threads, `list_threads` with a state per thread (working, blocked, review_ready, done, failed, stopped), resolving a thread, project memory shared by every thread, and a project-files folder that outlives threads.
- Scheduling tools: a one-shot wake (`send_later`), recurring triggers, and `subscribe_pr_activity`, which delivers a PR's comments, CI and reviews as turns.
- Context is compacted by the platform. Model and effort are set per thread (the issue-filing thread ran on Fable at high effort at the owner's request; this one runs on Opus).
- The repo's rules, skills and agent definitions load. `phase-a-fixer`, `phase-b-reviewer`, `phase-c-merger`, `pm-worker` and `researcher` are offered as Agent types.
- Missing: the `Monitor` tool, `EnterWorktree`, `AskUserQuestion`, the owner's `~/.claude` (no settings hooks, no permission rules, no skills worktree, no `session-state.json`, no handoffs), `subl`, review CLIs and shellcheck. GitHub answers only REST through `gh api`.

## Friction log

Times are UTC on 2026-12-15.

| # | Time | What the thread was doing | Rule or script | What happened | What unblocked it |
|---|------|---------------------------|----------------|---------------|-------------------|
| 1 | 16:04 | Coordinator fanning out the backlog | `/pm`, `/subagent` Step 7, `active-work-cap.sh`, overlap chains | 15 threads started in about 45 s. No ceiling check, no overlap chain, no claims. Issues #2804, #2803 and #2806 all touch deny rules and settings; Issues #2805 and #2806 both touch permission mode. They run in parallel. | Nothing yet. Overlap will surface as merge conflicts, if at all. |
| 2 | 16:05 | Session-start checks | `main-hygiene.md`, `repo-root.sh`, `dirty-main-guard.sh` | Both work. The clone is fresh, so the guard has nothing to protect. | Not needed. |
| 3 | 16:05 | Claim the issue at pick time | `issue-planning.md` step 0, `issue-claim.sh --claim` | `--check` works (`unclaimed`). `--claim` reads over REST, then writes over GraphQL, gets HTTP 403 and fails closed as `unknown`, which the rule says means STOP. It wrote nothing, so the issue shows no claim. No sibling thread claimed its issue either. | Proceeded unclaimed: the coordinator assigned exactly one thread per issue, so the claim's job was already done by the assignment. |
| 4 | 16:05 | Enter a worktree on `issue-N-*` | `CLAUDE.md` "ALWAYS USE A WORKTREE", `stale-worktree-warn.sh` | No `EnterWorktree` tool. The harness requires the branch `claude/project-thread-pawxyz`, which carries no issue number. | Worked on the harness branch in the fresh clone. The container is the isolation the worktree rule exists for. |
| 5 | 16:06 | Read and record session state | `handoff-files.md`, `session-state.sh --session-view` | `state file not found: /root/.claude/session-state.json`. No handoffs directory. | Nothing to recover from: the thread's own context and project memory carry the state. |
| 6 | 16:06 | Arm the background-work ceiling | `scheduling-reliability.md`, `bgwork-ceiling.sh --check` | Exits clean, because nothing on disk is in flight. There is no `Monitor` to arm a watch on. | Not needed: the platform shows each thread's state to the coordinator. |
| 7 | 16:06 | Read presence | `human-queue.md`, `presence.sh status` | `unset (no presence declared)`. The owner had said "I'm here all day" in the project chat, which the script cannot see. | The thread reads the chat instead. |
| 8 | 16:07 | Run the merge gate | `cr-merge-gate.md`, `merge-gate.sh`, `ci-status.sh` | `gh repo view failed`; the gate reports `met:false` with an empty owner. | Known gap, Issue #2816. The PR is checked by hand over `gh api` until then. |
| 9 | 16:07 | Local review before push | `cr-local-review.md` | No CodeRabbit or CodeAnt CLI in the container. | Known gap, Issue #2817. Self-review, noted in the PR body. |
| 10 | 16:08 | Open the PR | `cr-local-review.md` exit criteria, `/wrap` | `gh pr create` and `gh pr merge` are refused. | `gh api repos/{o}/{r}/pulls` creates it; the proxy's `ccr/auto_merge` route is the merge path. |
| 11 | 16:08 | Watch the PR | `CLAUDE.md` item 4, `/babysit-pr`, `cr-github-review.md` | The rules require a `Monitor`. There is none. | `subscribe_pr_activity` delivers the same events as turns. |
| 12 | 16:08 | Ask the owner | `human-queue.md`, `ask-menu.md` | No `AskUserQuestion`. The rule forbids asking in prose. | Decision cards (`request_decision`) are the Project's menu. |

## Mapping table

Verdicts: **keep** (still earns its upkeep in a Project), **covered by Projects** (the Project does this job), **needs a cloud variant** (the job remains but the mechanism cannot run in a thread).

| Harness piece | Project equivalent | Verdict | Evidence from the round |
|---|---|---|---|
| `/pm` board (`/board`, ranked backlog) | Coordinator plus `list_threads` states and the Overview | needs a cloud variant | Thread states and titles came for free (log 1). Ranking, overlap chains and the ceiling did not happen: the coordinator started every issue at once. The ranking judgment is still the harness's job; it has to live in the coordinator's instructions. |
| `/subagent` phases A/B/C | One thread per issue, carrying the issue from code to merge in one context | covered by Projects | Each thread holds the whole issue with platform compaction (log 5). The phase split existed to fit context windows and survive exhaustion. The phase agents still load and may still help inside a thread for an independent review pass. |
| Task chips (`chip-spawn.md`) | Coordinator starts threads; a thread asks the coordinator with `message_coordinator` | covered by Projects | Fifteen threads started with no chips and no model-guard preamble. Model is set per thread by the platform. |
| Monitor mode | Coordinator receives thread replies; threads report on a checklist | covered by Projects | The coordinator never polled; thread state is pushed (log 6). |
| Background-work ceiling (`bgwork-ceiling.sh`) | Thread states `working`, `blocked`, `failed`, `stopped` shown to the coordinator | covered by Projects | The script had nothing to watch and no `Monitor` to arm (log 6). A stalled thread is visible in `list_threads`. |
| Compaction recovery | Platform-managed context per thread | covered by Projects | No state files exist to recover from (log 5). Recovery for a stopped thread container is untested in this round. |
| Handoff files and `session-state.json` | Thread context, project memory, project files | needs a cloud variant | Absent in the container (log 5). The durable facts they hold (PR, pushed HEAD, reviewer, watermarks) are on GitHub once pushed; an unpushed commit dies with the container, so a thread must push before it stops. The rest is the thread's context. Rules still order writes to them. |
| Human queue and presence (`/desk`, `/presence`, `/afk`) | Decision cards, the project chat, "user last wrote N ago" in each wake | covered by Projects | The owner said "I'm here all day" in chat; `presence.sh` could not see it (log 7). Cards replace `AskUserQuestion` (log 12). |
| Issue claims (`issue-claim.sh`) | One thread per issue, assigned by the coordinator | needs a cloud variant | `--claim` fails closed on GraphQL (log 3). Inside one Project the assignment does the claim's job. Across a Project and a laptop session the claim is still the only guard, so the write path needs REST. |
| Merge gate (`cr-merge-gate.md`, `merge-gate.sh`) | None. CI and review run on GitHub as before | keep, needs a cloud variant | The gate's logic is still the hard stop and nothing in the Project replaces it. Its read path fails on `gh repo view` (log 8, Issue #2816). |
| `/wrap` | None for the merge; `set_thread_resolved` for closing the thread | keep, needs a cloud variant | `gh pr merge` is refused (log 10). The merge has to go through `ccr/auto_merge`. Follow-up detection and lessons have no Project equivalent. |
| Model routing (`task-model-routing.md`) | Per-thread model and effort set by the coordinator or the owner | needs a cloud variant | The owner pinned Fable at high effort for the filing thread; the fan-out threads got the coordinator's default. No `model-route.sh` call, no routing record. The talk's split (Fable coordinator, Opus threads) maps to Project settings, not to subagent `model` parameters. Issue #2814 trials it. |
| `Monitor` polling and `/babysit-pr` | `subscribe_pr_activity`, `send_later`, triggers | covered by Projects | No `Monitor` tool (log 11). PR events arrive as turns. |
| Worktree-first workflow | Fresh container and clone per thread | covered by Projects | No `EnterWorktree`; harness names the branch (log 4). The branch carries no issue number, so anything that reads the issue from an `issue-N-*` branch name (for example `/go-on`'s publish module, which then drops the `Closes #N` footer) must take it from the thread instead. |
| Skills worktree and `~/.claude` symlinks | Repo's `.claude/` loads from the clone | covered by Projects | Rules, skills and agents loaded with no symlinks. Hooks and permission rules from user settings did not (Issue #2804). |
| Local review CLIs | None | needs a cloud variant | Not installed (log 9, Issue #2817). |

## Rule passages that are wrong or impossible in a cloud thread

Input for a "what is different in a cloud thread" section. The rules are not edited here.

- `CLAUDE.md` item 4 and `scheduling-reliability.md`: "Back any poll … with a `Monitor`" and "Never … chained one-shot `ScheduleWakeup`". No `Monitor` exists; the Project's PR subscription and `send_later` are the tools.
- `CLAUDE.md` item 6: "`subl` for the operator's files". No editor, no operator desktop.
- `CLAUDE.md` "ALWAYS USE A WORKTREE" and `issue-planning.md` step 9: `EnterWorktree` and `issue-N-*` branches. The harness assigns `claude/project-thread-*`.
- `CLAUDE.md` "Memory System": `~/.claude/projects/*/memory/`. Threads have project memory instead.
- `skill-symlinks.md` "Session Start: Verify Skills Worktree". There is no `~/.claude/skills-worktree`; the clone is the source.
- `handoff-files.md` and `monitor-mode.md` "Post-Compaction Recovery": read `session-state.json` first. The file does not exist.
- `human-queue.md` and `ask-menu.md`: "Ask through `AskUserQuestion`" and "Never ask the operator in prose". Neither the tool nor the desk hook exists; decision cards do.
- `issue-planning.md` step 0: `unknown` claim means STOP. In a thread the write always returns `unknown`, so read literally the rule stops every thread.
- `cr-local-review.md`: run both CLIs before push. Neither is installed.
- `cr-merge-gate.md` Step 3 and `CLAUDE.md` "PR & ISSUE WORKFLOW": `gh pr merge --squash`. Refused; the merge route is `ccr/auto_merge`.
- `cr-merge-gate.md` Step 1c: "via GraphQL `reviewThreads`". GraphQL is refused; `ccr/review_threads` is the route.
- `subagent-orchestration.md` "Ceiling" and `/subagent` Step 7: the ceiling assumes this session launches the work. In a Project the coordinator launches threads and no script sees the count.
- `monitor-mode.md` "Dedicated Monitor Mode": a thread that spawns no subagents is never in it, and the coordinator does not run this corpus's loop.

## Follow-up issues

Filed from this round; the existing Issues #2804, #2816 and #2817 already cover hooks and permissions, the PR and CI helpers, and the review CLIs.

- Issue #2820: `issue-claim.sh --claim` writes over REST (log 3).
- Issue #2821: a coordinator brief for the Project instructions: rank, filter overlap, cap threads, route models (log 1, the `/pm` board and model routing rows).
- Issue #2822: an "in a cloud thread" section covering the rule passages above (logs 4 to 7, 11, 12).
