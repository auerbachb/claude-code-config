# Session State & Locking

<!-- catalog:category id=session-state-locking order=60 -->
<!-- catalog:covers Scripts that read and write `~/.claude/session-state.json` and per-PR handoff files -->

Scripts that read and write `~/.claude/session-state.json` and per-PR handoff files.

Full contract — flags, exit codes, behavior — lives in each script's `--help` output and header (for a sourced library, the header); where a reference doc owns the mechanism, this page names it.

| Script | Purpose |
|--------|---------|
<!-- catalog:rows:begin -->
| [background-task-registry.sh](../background-task-registry.sh) | Locked exact-runtime-ID registry for current and historical Agent, Bash, Monitor, and Workflow tasks |
| [chip-claim-receipt.sh](../chip-claim-receipt.sh) | Save or recover an acquired Form A claim in its assigned Git worktree |
| [execution-pause.sh](../execution-pause.sh) | Arm, inspect, or explicitly clear a repo/session-scoped background-launch gate |
| [handoff-migrate.sh](../handoff-migrate.sh) | One-time migration of flat handoff files to per-repo scoped paths |
| [handoff-state.sh](../handoff-state.sh) | Locked read/write helper for per-repo handoff files (`~/.claude/handoffs/`) |
| [issue-completion.sh](../issue-completion.sh) | Independently verify merged-issue completion and reconcile one explicitly scope-verified issue |
| [ownerless-state-retire.sh](../ownerless-state-retire.sh) | Repo-scoped, dry-run-first retirement of old ownerless subagent and pipeline records that can be shown finished (named PR merged or closed, or older than a stated age with no live runtime id); locked compare-and-set writes, nothing deleted |
| [pause-all.sh](../pause-all.sh) | Discover the active sessions in a repo or across repos, pause each one sub-threads first, name the owner of every watcher, and report any session whose stop is not confirmed |
| [recovery-evidence.sh](../recovery-evidence.sh) | Capture and classify raw recovery verdict evidence without turning parse/execution failure into success |
| [safe-close-clean.sh](../safe-close-clean.sh) | Plans and applies /safe-close's cleanup from the read-only inventory's JSON: every removal except plain scratch files goes through an existing helper, work-holding things are kept and named, and it never states a verdict |
| [safe-close-inventory.sh](../safe-close-inventory.sh) | Read-only inventory of everything a thread started or still owns, with a safe-to-close verdict; each item tagged lost / keeps_running / orphaned / harmless, unreadable categories reported unknown |
| [safe-close-stop.sh](../safe-close-stop.sh) | Plans, parks, and verifies /safe-close's stop step from the read-only inventory's JSON; reuses /pause's resume record and registry, and never reads a stop's exit status as proof |
| [session-state-audit.sh](../session-state-audit.sh) | Audit and guarded repair of `~/.claude/session-state.json` |
| [session-state-compact.sh](../session-state-compact.sh) | Archive old per-PR, per-agent and terminal background-task entries so the state file stays small (issue #2433) |
| [session-state.sh](../session-state.sh) | Canonical read/write helper for `~/.claude/session-state.json` (atomic, scoped, field-typed) |
| [state-lock-sweep.sh](../state-lock-sweep.sh) | Inventory (default) or remove leftover `<state>.lock.rel.*` / `.lock.stale.*` lock-aside directories (issue #2402) |
| [state-lock.sh](../state-lock.sh) | *(library — source, do not execute)* Portable mkdir-based advisory lock for session-state writes |
| [wrap-gate-audit.sh](../wrap-gate-audit.sh) | Capture a live /wrap merge-gate run and persist its recovery audit, each in one plain command |
<!-- catalog:rows:end -->

---

[← back to the index](../README.md)
