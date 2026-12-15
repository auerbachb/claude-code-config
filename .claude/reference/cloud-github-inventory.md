# Cloud GitHub caller inventory

Claude Code cloud sessions and Project threads reach GitHub through a proxy that serves REST calls made with `gh api` and refuses `gh pr …`, `gh repo …`, `gh issue …`, `gh label …`, `gh run …`, `gh search …` and every GraphQL query with HTTP 403 ("GitHub GraphQL is not available from Claude Code sessions"). This lists every script under `.claude/scripts/` (tests excluded) that makes one of those calls, with the REST route that replaces it, so the remaining ports can go in order (Issue #2816).

Shared REST helpers: `.claude/scripts/lib/gh-rest.sh`. A script keeps its convenience call first and switches to REST only when the call is refused (`gh_rest_is_refusal`), then exports `GH_REST_ONLY=1` so its children skip the refused call. Paged reads behind the proxy use `per_page=100&page=N` (`gh_rest_paginate`), never `--paginate`. Routes named `ccr/…` exist only on the proxy; locally those operations stay on GraphQL.

Status: **done** = works in a cloud session today; **todo** = still fails there.

Snapshot taken 2026-12-15 by scanning non-comment lines for the commands below. Re-run the scan in the PR that ports a script and update its row.

## By command

| Command | REST equivalent |
|---|---|
| `gh pr view` | `GET pulls/{n}` (`gh_rest_pr_view`); `reviewDecision` has no REST field |
| `gh pr list` | `GET pulls?state=…&head=owner:branch`, paged |
| `gh pr merge` | `PUT pulls/{n}/merge` (`merge_method=squash`); auto-merge: `PUT pulls/{n}/ccr/auto_merge` (proxy only) |
| `gh pr edit` | `PATCH pulls/{n}`; labels and assignees: `POST issues/{n}/labels`, `POST issues/{n}/assignees` |
| `gh pr comment` | `POST issues/{n}/comments` |
| `gh pr create` | `POST pulls` |
| `gh pr checks` | `GET commits/{sha}/check-runs` + `GET commits/{sha}/statuses`, paged |
| `gh pr diff` | `GET pulls/{n}/files`, paged, or `GET pulls/{n}` with `Accept: application/vnd.github.diff` |
| `gh pr ready` | `POST pulls/{n}/ccr/ready_for_review` (proxy only; no public REST route) |
| `gh pr close` | `PATCH pulls/{n}` `state=closed` |
| `gh repo view` | git remote (`gh_rest_owner_repo`), or `GET repos/{o}/{r}` |
| `gh issue view` | `GET issues/{n}` (+ `GET issues/{n}/comments`, paged) |
| `gh issue list` | `GET issues?state=…`, paged (drop items with `pull_request`), or `GET search/issues` |
| `gh issue create` | `POST issues` |
| `gh issue edit` | `PATCH issues/{n}`; labels: `POST`/`DELETE issues/{n}/labels` |
| `gh issue comment` | `POST issues/{n}/comments` |
| `gh issue close` | `PATCH issues/{n}` `state=closed` |
| `gh label` | `GET`/`POST repos/{o}/{r}/labels`, paged |
| `gh run` | `GET actions/runs`, `GET actions/runs/{id}`, `POST actions/runs/{id}/rerun-failed-jobs` |
| `gh search` | `GET search/issues` |
| `gh api graphql` | per script, below |

## By script

| Script | Refused calls | Status | REST path |
|---|---|---|---|
| `ac-checkboxes.sh` | `pr view` | todo | see By command |
| `ac-gate.sh` | `pr view`, `issue view` | todo | see By command |
| `active-work-cap.sh` | `pr list`, `repo view`, `graphql` | todo | issue states and closing references: `GET issues/{n}` per issue; closing references have **no REST path** (use the `Closes #N` text of the PR body); see By command |
| `admin-merge.sh` | `pr view`, `pr merge`, `repo view` | todo | see By command |
| `back-report.sh` | `pr list`, `run`, `search` | todo | see By command |
| `backlog-health.sh` | `issue list` | todo | see By command |
| `backlog-staleness.sh` | `pr list`, `issue list` | todo | see By command |
| `candidate-ownership.sh` | `pr list`, `repo view`, `issue list` | todo | see By command |
| `churn-hotspots.sh` | `pr list`, `repo view` | todo | see By command |
| `ci-status.sh` | `pr view`, `repo view` | done | REST fallback after refusal |
| `clean-behind-check.sh` | `pr view`, `repo view` | todo | see By command |
| `complexity-score.sh` | `pr view` | todo | see By command |
| `cr-plan-filter.py` | `issue view` | todo | see By command |
| `cr-plan.sh` | `issue view` | todo | see By command |
| `cycle-count.sh` | `pr view` | todo | see By command |
| `dismiss-stale-bot-changes.sh` | `pr view`, `repo view` | todo | see By command |
| `escalate-review.sh` | `repo view` | todo | see By command |
| `estimate-log.sh` | `pr list` | todo | see By command |
| `estimate-resolve.sh` | `issue view` | todo | see By command |
| `fixpr-reviewer-triggers.sh` | `pr comment` | todo | see By command |
| `forgotten-pr-triage.sh` | `pr list`, `issue view` | todo | see By command |
| `issue-claim-batch.sh` | `graphql` | todo | issue claim fields: `GET issues/{n}` |
| `issue-claim.sh` | `issue edit`, `issue comment`, `label` | todo | see By command |
| `issue-dedup.sh` | `issue list` | todo | see By command |
| `issue-deps.sh` | `issue list` | todo | see By command |
| `issue-file.sh` | `issue create` | todo | see By command |
| `lib/orchestrator-cost-report.py` | `pr view`, `pr checks`, `issue view` | todo | see By command |
| `lib/pr-snapshot.sh` | `graphql` | done | HEAD re-read: `GET pulls/{n}` `.head.sha` — **done** under `GH_REST_ONLY` |
| `lib/slow-read-cache.sh` | `graphql` | todo | branch tip: `GET branches/{b}` `.commit.sha` |
| `lib/workspace_artifacts.py` | `pr view` | todo | see By command |
| `maybe-trigger-ai-review.sh` | `pr view`, `pr comment`, `repo view` | todo | see By command |
| `merge-gate.sh` | `pr view`, `repo view`, `graphql` | todo | review threads: `GET pulls/{n}/ccr/review_threads` (proxy only); `mergeStateStatus`/`mergeable`: `GET pulls/{n}` mapped by `gh_rest_map_merge_state`; `reviewDecision`: **no REST path**; see By command |
| `merge-sequence.sh` | `pr view`, `repo view` | todo | see By command |
| `monitor-quiet-tick.sh` | `pr view`, `pr list`, `repo view`, `issue list` | todo | see By command |
| `off-peak-minute.sh` | `repo view` | todo | see By command |
| `owner-task.sh` | `repo view` | todo | see By command |
| `ownerless-state-retire.sh` | `pr view` | todo | see By command |
| `paid-review-grant.sh` | `pr view`, `pr comment` | todo | see By command |
| `pm-epic.sh` | `issue edit`, `issue close`, `graphql` | todo | sub-issues: `GET issues/{n}/sub_issues`; see By command |
| `pmm-pre-dispatch.sh` | `pr list` | todo | see By command |
| `poll-watermarks.sh` | `repo view` | todo | see By command |
| `polling-state-gate.sh` | `pr view`, `repo view` | todo | see By command |
| `portable-handoff-context.sh` | `pr view` | todo | see By command |
| `post-merge-bookkeeping.sh` | `pr view` | todo | see By command |
| `pr-body-review-note.sh` | `pr view`, `pr edit` | todo | see By command |
| `pr-claim-check.sh` | `repo view` | todo | see By command |
| `pr-issue-ref.sh` | `pr view`, `repo view`, `issue view` | todo | see By command |
| `pr-preflight.sh` | `pr view`, `pr comment`, `pr ready`, `repo view` | todo | see By command |
| `pr-state.sh` | `pr view`, `repo view`, `graphql` | done | review threads: `GET pulls/{n}/ccr/review_threads` — **done** (REST fallback); REST fallback after refusal |
| `release-decide.sh` | `pr view`, `pr edit`, `repo view`, `run` | todo | see By command |
| `release-policy.sh` | `pr list`, `repo view`, `run` | todo | see By command |
| `release-sweep.sh` | `run` | todo | see By command |
| `reply-thread.sh` | `pr comment`, `repo view` | todo | see By command |
| `repo-bootstrap.sh` | `pr view`, `repo view`, `issue view`, `issue edit`, `issue comment`, `label` | todo | see By command |
| `rerun-cancelled-required-ci.sh` | `pr view`, `repo view` | todo | see By command |
| `resolve-review-threads.sh` | `repo view`, `graphql` | todo | resolve: `POST pulls/{n}/ccr/comments/{id}/resolve` (proxy only); `minimizeComment`: **no REST path**; see By command |
| `review-ci-report.sh` | `graphql` | todo | `statusCheckRollup`/`timelineItems`: check-runs + statuses + `GET issues/{n}/timeline`; `rateLimit`: `GET rate_limit` |
| `review-coverage-measure.sh` | `pr list`, `repo view` | todo | see By command |
| `review-daily-cap.sh` | `graphql` | todo | PR review history: `GET pulls?state=all` + `GET pulls/{n}/reviews`, paged |
| `review-repos.sh` | `graphql` | todo | file probe: `GET repos/{o}/{r}/contents/{path}` per repo |
| `review-tier.sh` | `pr view`, `repo view` | todo | see By command |
| `review-triggers-allowed.sh` | `pr view`, `repo view` | todo | see By command |
| `safe-close-clean.sh` | `pr view`, `pr list` | todo | see By command |
| `safe-close-inventory.sh` | `pr view`, `pr list`, `issue list` | todo | see By command |
| `session-state-audit.sh` | `pr view`, `pr list` | todo | see By command |
| `spend-telemetry-link.sh` | `pr view` | todo | see By command |
| `stale-cleanup.sh` | `pr list` | todo | see By command |
| `unreviewed-merge-ledger.sh` | `pr view`, `pr merge`, `pr edit`, `repo view`, `label` | todo | see By command |
| `check-runs-snapshot.sh` | `--paginate` only | done | `gh_rest_paginate` under `GH_REST_ONLY` |

## Not in this list

- Skills, hooks and agent docs that tell the agent to run `gh pr view` or `gh issue …` directly. They need the same port in their own text.
- `AGENTS.md` tells sessions without the claim helper to fall back to `gh issue view` and `gh issue edit`. Both are refused in a Claude cloud session; `issue-claim.sh --claim` also fails there (its write path uses GraphQL).
- Local review CLIs (`coderabbit`, `codeant`) are not installed in cloud containers (Issue #2817).
