# In a Cloud Thread

> **Always:** Check `CLAUDE_CODE_REMOTE` first. When it is `true` you are in a cloud session or Project thread: use the replacement below for each laptop-only step, and keep every gate, hard stop and safety rule.
> **Ask first:** Whatever the step you replace would have asked first.
> **Never:** Stall on a missing laptop tool or file. Skip a step silently: replace it, or name what stood down in the PR body. Read a failed laptop helper as a passing or failing gate verdict.

A cloud thread runs in a fresh clone on a harness-assigned branch. It has no `Monitor`, no desk hook, no `~/.claude` state, no review CLIs, and only REST `gh api`. This file overrides the laptop-only steps it names in `CLAUDE.md` and the rule files.

| Laptop step | In a cloud thread |
|---|---|
| `Monitor` for polls; never chained `ScheduleWakeup` (`CLAUDE.md` #4, `scheduling-reliability.md`) | `subscribe_pr_activity` for PR reviews, CI and comments; `send_later` for a one-off check-in; `create_trigger` for any other recurring poll. The bgwork ceiling stands down unless this thread runs its own subagents. |
| `subl` for the operator's files (`CLAUDE.md` #6) | Attach the file or link it in the reply. |
| Dirty-main guard, `EnterWorktree`, `issue-N-*` branch (`CLAUDE.md` "Use a worktree", `main-hygiene.md`) | Work on the assigned branch. The PR still says `Closes #N`. |
| Memory store `~/.claude/projects/*/memory/` | Project memory tools. |
| Skills-worktree check (`skill-symlinks.md`) | Stands down; the clone is the source. |
| `session-state.json`, handoff files, post-compaction recovery (`handoff-files.md`, `monitor-mode.md`) | Stand down when the files are absent; rebuild state from GitHub and the thread. |
| `AskUserQuestion`, human queue, "never ask in prose" (`human-queue.md`, `ask-menu.md`) | A decision card (`request_decision`); a plain question only when no card tool exists. |
| Claim at pick time (`issue-planning.md` step 0) | `issue-claim.sh` writes over REST and works here (Issue #2820). A real `unknown` still stops. |
| Local CodeRabbit and CodeAnt CLIs (`cr-local-review.md`) | Not installed: self-review, coverage `none` in the PR body. |
| `gh pr merge --squash` (`CLAUDE.md`, `cr-merge-gate.md` Step 3) | Once the gate passes: `gh api -X PUT repos/{o}/{r}/pulls/{n}/ccr/auto_merge -f merge_method=squash`. |
| GraphQL `reviewThreads`, `resolve-review-threads.sh` (`cr-merge-gate.md` Step 1c) | Read `…/pulls/{n}/ccr/review_threads`; resolve with `…/ccr/comments/{id}/resolve`. |
| Pipeline ceiling and refill (`subagent-orchestration.md`, `/subagent` Step 7) | The coordinator launches threads; a thread neither counts nor refills. |
| Dedicated monitor mode (`monitor-mode.md`) | Applies only while this thread runs its own subagents. |

A helper that fails on a GraphQL `403` (for example `merge-gate.sh`) proves nothing either way. Check that gate yourself over REST and the `ccr/` routes, and say so in the PR. REST has no `reviewDecision`. Merge only when `…/pulls/{n}` reports `mergeable_state: clean` (GitHub's own verdict on required reviews and checks) and no reviewer's `CHANGES_REQUESTED` stands, on any commit, without a later `APPROVED` or dismissal from them. Anything else, or anything you cannot read, means do not merge. Helper ports: Issue #2816.
