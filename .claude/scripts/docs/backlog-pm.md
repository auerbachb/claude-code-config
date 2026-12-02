# Backlog & PM

<!-- catalog:category id=backlog-pm order=80 -->
<!-- catalog:covers Scripts that surface stale issues, duplicate candidates, forgotten PRs, and backlog metrics -->

Scripts that surface stale issues, duplicate candidates, forgotten PRs, and backlog metrics.

Full contract — flags, exit codes, behavior — lives in each script's `--help` output and header; where a reference doc owns the mechanism, this page names it.

| Script | Purpose |
|--------|---------|
<!-- catalog:rows:begin -->
| [backlog-health.sh](../backlog-health.sh) | Aggregate backlog health metrics wrapping `backlog-staleness.sh` |
| [backlog-staleness.sh](../backlog-staleness.sh) | Detect stale backlog issues (solved by merged PR, inactive, superseded, potential duplicate) |
| [board-meta-cache.sh](../board-meta-cache.sh) | Round-scoped title and estimate cache for /board (`~/.claude/board-meta/<owner>-<repo>.json`): one round per file, keyed by session and dispatched_at; failed lookups and live PR status are never stored |
| [candidate-ownership.sh](../candidate-ownership.sh) | Read-only pre-dispatch sweep — does another thread already own this candidate, is it live or dead, and how is it resumed |
| [chip-offer-registry.sh](../chip-offer-registry.sh) | Repo-scoped, lifecycle-aware registry of chip offers across all emitters, with an atomic reservation at the creation boundary |
| [churn-hotspot-wrap-plan.sh](../churn-hotspot-wrap-plan.sh) | Classify churn detector JSON into `/wrap` action and suppression sets using recorded decision baselines |
| [churn-hotspots.sh](../churn-hotspots.sh) | Detect files touched by many distinct merged PRs as refactor candidates |
| [estimate-log.sh](../estimate-log.sh) | Record and report guess-vs-actual durations for merged PRs in `~/.claude/estimate-log.jsonl` |
| [estimate-resolve.sh](../estimate-resolve.sh) | Resolve an issue number to its estimate string so every dispatch helper reports the same figure |
| [forgotten-pr-triage.sh](../forgotten-pr-triage.sh) | Detect and classify open PRs that have gone quiet past a staleness threshold |
| [issue-claim-batch.sh](../issue-claim-batch.sh) | Check, claim, renew or release a planned batch of issues in one call, one JSON verdict per issue |
| [issue-claim.sh](../issue-claim.sh) | Claim an issue at pick time so two threads cannot work the same issue at once |
| [issue-dedup.sh](../issue-dedup.sh) | Score open issues against keywords to find duplicate candidates before filing |
| [issue-deps.sh](../issue-deps.sh) | Parse issue dependency markers (`Depends on #N`, `blocked by`, `unblocks`, …) from bodies and comments — the one reading `/pm` 1B.3, `/wave` 5.1, and the desk's derived impact share; `edges` and transitive `dependents` |
| [issue-file.sh](../issue-file.sh) | Validate a seven-section issue body and file it with checked labels: the one create path for /issue-maker and the desk's idea: intent |
| [makespan.sh](../makespan.sh) | Model batch makespan from per-issue estimates, respecting the concurrency ceiling, dependency chains, and reviewer throughput |
| [owner-task.sh](../owner-task.sh) | Keep one GitHub-stored list per repo of human tasks (add, list, done with proof, where), redirecting public repos to a private bucket |
| [park-generation.sh](../park-generation.sh) | Mints a durable usage-limit park identity from OS entropy |
| [park-retire.sh](../park-retire.sh) | Retires a bound park snapshot without adopting a replacement |
| [park-wake-publish.sh](../park-wake-publish.sh) | Publishes a wake identity onto its bound park; recovery can replace a proven-dead wake |
| [pm-board-page.sh](../pm-board-page.sh) | Publish a private read-only project board from verified PM evidence. |
| [pm-config-get.sh](../pm-config-get.sh) | Extract a named section from `.claude/pm-config.md` |
| [pm-epic.sh](../pm-epic.sh) | `/pm epic #N` (issues #2545, #2546, #2584): parse the epic argument, read a named parent's same-repo children from its `## Increment chain` checklist, GitHub sub-issues and `#N` task-list items, keep the parent's `## Epic scope` coverage record (covered vs remaining items, wave by wave, at most five children a wave), decide when the next wave is due, close the parent only once every child is closed and no scope remains, and bind that epic per session (one session per epic, legacy repo value kept until a same-number claim migrates it) |
| [pm-human-tasks.sh](../pm-human-tasks.sh) | `/pm` human tasks (issue #2563): save each operator-only item /pm surfaces through `owner-task.sh add`, skipping one already on the list for the same what and source (done ones included), and count the repo's open tasks from `owner-task.sh list --json`, reporting an unreadable list as unreadable, never as zero |
| [pm-priority.sh](../pm-priority.sh) | Operator backlog priority for `/pm` (`<main-root>/.claude/pm-priority.json`) — `/desk` records `top`/`bump`/`park`/`drop`, `/pm` overlays it on its ranking with `apply` |
| [pm-rank-cache.sh](../pm-rank-cache.sh) | `/pm`'s latest backlog ranking cache (`~/.claude/pm-rank/<owner>-<repo>.json`): `/pm` 1B.4c writes the order it presents, the desk's derived impact reads an issue's rank while the cache is under 24 hours old (else rank unknown) |
| [pm-run-receipt.sh](../pm-run-receipt.sh) | Record and render the step receipt for a /pm invocation. |
| [pm-standing-queue.sh](../pm-standing-queue.sh) | Read or compare-and-set one PM dispatcher's unclaimed standing refill queue |
| [post-merge-bookkeeping.sh](../post-merge-bookkeeping.sh) | Retry confirmed-merge estimate logging and issue-claim cleanup in evidence-preserving order |
| [prompt-reservation.sh](../prompt-reservation.sh) | Reserve an attended /subagent launch prompt across threads with the session-state CAS writer |
| [run-mode.sh](../run-mode.sh) | Read or set the PM run mode (default\|speed\|cheap) stored at .repos["<key>"].run_mode |
| [split-thresholds.sh](../split-thresholds.sh) | Resolve `SPLIT_OVER_MIN` / `INCREMENT_BOUND_MIN` (env → pm-config.md `## Budget` → shipped defaults) so every capture- and pick-time sizing surface reads one figure |
| [window-plan.sh](../window-plan.sh) | Parse a user-stated planning window ("until 5:00 PM", "overnight") into canonical machine values |
<!-- catalog:rows:end -->

---

[← back to the index](../README.md)
