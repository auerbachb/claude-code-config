# Main Hygiene — Dirty-Main Guard

> **Always:** At session start, run the dirty-main guard on root main before pulling. Work on feature branches, leave root main clean between sessions, and tell the user which recovery branch holds quarantined work.
> **Ask first:** Never for checking or quarantining root main.
> **Never:** Quarantine anything except the resolved root checkout on main, or reset root main by hand.

## Using the guard

```bash
.claude/scripts/dirty-main-guard.sh --check       # exit 0 clean, 1 dirty
.claude/scripts/dirty-main-guard.sh --quarantine  # preserve + reset
```

`--check` reports `dirty:` for tracked changes or unpushed commits. It resolves linked worktrees to their root and skips roots on another branch. Untracked files never block and stay in place.

`--quarantine` saves tracked changes and unpushed commits in `recovery/dirty-main-YYYYMMDD-HHMMSS` before resetting root main to `origin/main`. After each response, the `dirty-main-warn.sh` Stop hook only warns.

## Recovery workflow

Inspect the recovery branch, then land its work through an issue, feature branch and squash PR. Never land directly on main. Delete the recovery branch only after merge and with user approval. See `.claude/reference/dirty-main-guard.md` for inspection commands or `dirty-main-guard.sh --help` for options.
