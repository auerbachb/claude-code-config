# Skill Symlink Setup — Commands and Rationale

Expanded detail for `.claude/rules/skill-symlinks.md`. The binding rules are there; this file carries the setup commands and the reasoning.

## Why a dedicated worktree instead of direct root-repo symlinks

`~/.claude/skills-worktree/` stays permanently on `main`.

If `~/.claude/skills/<name>` pointed straight at the root repo, every symlink target would follow whatever branch the root repo happened to be on. Check out a feature branch that predates a skill and the skill vanishes globally; check out one mid-refactor and every session picks up half-finished instructions. The worktree decouples "what the repo is doing right now" from "what the installed skills are."

Copies have the opposite failure: they go stale silently and drift from the repo that is supposed to be the source of truth.

## Session-start bootstrap

Verify the worktree exists; if missing, run the setup script:

```bash
if [[ ! -d "$HOME/.claude/skills-worktree/.claude/skills" ]]; then
  REPO_ROOT="$(.claude/scripts/repo-root.sh 2>/dev/null || true)"
  if [[ -n "$REPO_ROOT" && -d "$REPO_ROOT" ]]; then
    bash "$REPO_ROOT/setup-skills-worktree.sh"
  else
    echo "ERROR: could not resolve root repo — cannot bootstrap skills worktree" >&2
  fi
fi
```

## Where the symlink installation lives

`.claude/scripts/publish-skill-symlinks.sh` owns the skill, `CLAUDE.md`, `rules` and `account-config.md` legs (issues #1524, #1808 — the last links `~/.claude/account-config.md` to the worktree's `.claude/account-config.md`, the account-level settings `review-repos.sh` reads); `publish-agent-symlinks.sh` owns the agents leg (issue #1197). `setup-skills-worktree.sh` delegates to both rather than carrying its own copy of the state machine.

That matters because the publishers no longer run only at setup time. They also run on **every session start** (`session-start-sync.sh`) and on **every scheduled tick** (`claude-config-sync.sh`, hourly under launchd — `skill-sync-hooks.md`), which is what makes a skill merged on another machine appear here without anyone re-running setup. Both are idempotent and silent when nothing changed, and both leave user-owned skill and agent symlinks — any target outside the worktree and outside the legacy root-repo directories they migrate from — alone. `CLAUDE.md`, `rules` and `account-config.md` are different: each has exactly one correct target, so a symlink pointing elsewhere is repointed at the worktree (a regular file at those paths is still never overwritten).

## Installing a new skill's symlink

The publishers do this on their own. The manual form below is for a link you want immediately, without waiting for the next session start or scheduled tick.

Only after the skill has reached `main`:

```bash
SKILL="$HOME/.claude/skills-worktree/.claude/skills/<name>"
git -C "$HOME/.claude/skills-worktree" fetch origin main --quiet \
  && git -C "$HOME/.claude/skills-worktree" reset --hard origin/main --quiet \
  && [[ -e "$SKILL" ]] \
  && ln -s "$SKILL" "$HOME/.claude/skills/<name>"
```

Chained deliberately. If the fetch or reset fails, or the skill is not present in the refreshed worktree (wrong name, or it never reached `main`), the symlink is never created. An unchained run would link a path that does not exist, producing a dangling skill that fails at load time.

Create `~/.claude/skills/` first with `mkdir -p` if it does not exist.

## Removing a retired skill's symlink

The mirror image of the install. Only after the deletion has reached `main`:

```bash
git -C "$HOME/.claude/skills-worktree" fetch origin main --quiet \
  && git -C "$HOME/.claude/skills-worktree" reset --hard origin/main --quiet \
  && [[ ! -e "$HOME/.claude/skills-worktree/.claude/skills/<name>" ]] \
  && rm -f "$HOME/.claude/skills/<name>"
```

Chained for the same reason the install is: the `[[ ! -e ]]` guard confirms the skill is genuinely gone from the refreshed worktree before the link is removed. Run against an unsynced worktree — or a branch where the deletion has not landed — it declines rather than unlinking a skill that still exists.

`rm` on the symlink itself never touches the worktree contents: `~/.claude/skills/<name>` is a link, and removing it deletes the link, not its target. Do not use `rm -r`, which would follow into a directory if the entry turned out to be a copy rather than a symlink.

Ordering matters. Removing the link **before** the deletion merges leaves the publishers free to re-create it on the next session start or scheduled tick, since the skill is still present on `main`. Merge first, sync, then unlink.

## Installing the phase-agent symlinks

`setup-skills-worktree.sh` Step 5b delegates to `publish-agent-symlinks.sh`, which publishes `.claude/agents/*.md` into
`~/.claude/agents/` so `subagent_type: "phase-a-fixer"` resolves from any repo,
not just this one. Claude Code discovers agent definitions at both user scope
(`~/.claude/agents/`) and project scope (`<repo>/.claude/agents/`), with project
winning on a `name:` collision — so working in this repo still uses the branch's
own copies, and every other repo gets the `main`-pinned ones.

The leg mirrors **skills**, not **rules**: a real `~/.claude/agents/` directory
holding one symlink per file, rather than one directory symlink. The docs are
explicit that `.claude/rules/` resolves symlinks and silent about `agents/`, and
the per-entry skills topology is already proven on this machine. Reasoning:
`portable-skill-resolution.md` (issue #1189).

**Restart caveat.** A brand-new `~/.claude/agents/` directory is the one case the
file watcher cannot pick up mid-session — it does not cover a directory that did
not exist at session start. The setup script says so when it creates the
directory. Until the restart, spawn `general-purpose` and paste the verbatim
SAFETY/MINDSET/SKILLS blocks plus the role procedure, per
`.claude/rules/subagent-orchestration.md` "Failed custom spawn fallback".

## Verifying and migrating existing links

```bash
ls -la ~/.claude/skills/ ~/.claude/agents/ ~/.claude/CLAUDE.md ~/.claude/rules ~/.claude/account-config.md
```

Every entry should resolve to `~/.claude/skills-worktree/...`.

- **Regular files** (not symlinks) trigger a setup-script warning and are deliberately not overwritten — they may be hand-authored local content.
- **Root-repo-targeted symlinks** are the case to migrate. Run the setup script unconditionally, skipping the missing-worktree guard from the bootstrap snippet above:

  ```bash
  bash "$(.claude/scripts/repo-root.sh)"/setup-skills-worktree.sh
  ```

## Duplicate listings in this repo

A thread opened in this repo can show each skill twice, once under the plain name
and once under a repository-directory prefix. The plain name is the personal
symlink above. The prefix is this checkout's `.claude/skills/` discovered again
as a nested or added directory. `claudeMdExcludes` does not apply to skills,
and `skillOverrides` would hide the plain name as well. Cause, the rejected
fixes, and the upstream report: `.claude/reference/skill-double-listing.md`.

## Related

- `.claude/reference/skill-sync-hooks.md` — the hooks that sync the worktree to `origin/main` on session start and after merges
- `.claude/reference/double-loading-fix.md` — why this repo suppresses the global CLAUDE.md copy via `claudeMdExcludes`
- `.claude/reference/skill-double-listing.md` — personal symlink plus this repo's skill tree listed twice (#2609)
