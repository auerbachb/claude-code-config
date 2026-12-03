# Main Hygiene — Dirty-Main Guard

> **Always:** Run the dirty-main guard at session start before pulling main. Mention the recovery branch to the user when the guard quarantines state. Stay on feature branches — the root repo sits clean on main between sessions.
> **Ask first:** Never — `--check` is read-only and `--quarantine` is non-destructive (creates a recovery branch before resetting main).
> **Never:** Call `--quarantine` on a worktree / feature branch. Delete recovery branches without the user's say-so. Hand-roll `git reset --hard origin/main` on the root repo — use the guard so dirty state is preserved.

## Using the guard

```bash
.claude/scripts/dirty-main-guard.sh --check       # exit 0 clean, 1 dirty
.claude/scripts/dirty-main-guard.sh --quarantine  # preserve + reset
```

`--check` reports `dirty:` for uncommitted tracked changes or unpushed commits on root main. Untracked files never block. A linked worktree resolves to its root checkout. The guard skips a root checked out on another branch.

`--quarantine` preserves tracked changes and unpushed commits in `recovery/dirty-main-YYYYMMDD-HHMMSS` before resetting main to `origin/main`. Untracked files stay put. See `.claude/reference/dirty-main-guard.md` and `dirty-main-guard.sh --help`.

The `dirty-main-warn.sh` Stop hook checks after every response. It warns without quarantining.

## Recovery workflow

Inspect and land recovery work through an issue, feature branch and squash PR. Never land it directly on main. Delete the recovery branch only after merge and with user approval. Inspection commands: `.claude/reference/dirty-main-guard.md`.
