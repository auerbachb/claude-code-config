# Skill Double-Listing: personal symlinks and this repo (issue #2609)

Decision record for the model-facing skill listing in sessions opened in
`claude-code-config`. Not auto-loaded; read on demand.

The rules corpus had the same shape of double-load and was fixed with
`claudeMdExcludes`. That setting does not apply to skills. See
`double-loading-fix.md`.

## Symptom

In a desktop-app thread opened in this repo on 2026-11-30, every skill in this
config appeared twice: once under its plain name and once with a repository
prefix. Several of the prefixed copies repeated the full description. With the
skill set measured below, a second listing is a full extra copy of every
description on every turn of every thread opened here.

A thread opened in another repository has no second tree of these skills, so
the personal copies are the only listing.

## The two sources

Both sources are files this config publishes. They are not a plugin, and they
are not claude.ai account sync (`anthropic-skills:`).

1. **Personal scope, plain name.** `publish-skill-symlinks.sh` keeps
   `~/.claude/skills/` as a real directory of one symlink per skill:

   `~/.claude/skills/<name>` → `~/.claude/skills-worktree/.claude/skills/<name>`

   The worktree is a separate checkout pinned to `main`. These load in every
   repository. `/<name>` runs this copy: documented precedence is enterprise,
   then personal, then project
   ([skills](https://code.claude.com/docs/en/skills)).

2. **This repository's tree, repository prefix.** The same directories exist
   as real directories at `<checkout>/.claude/skills/<name>`. That path is a
   different inode from the worktree, so the startup dedup that collapses two
   locations pointing at the same file does not apply. A repository-directory
   prefix (`/<repo-dir>:<name>`) is the documented command name when Claude
   Code discovers that tree as a nested `.claude/skills/` directory, or as an
   added directory (`--add-dir`, `/add-dir`, or a Desktop **Folders** entry)
   whose folder name clashes with a personal skill. `permissions.additionalDirectories`
   grants file access only and does not load skills.

The issue's likely pair is this pair. Documented precedence makes the personal
copy and the project-root copy produce one plain command, and says which copy
`/<name>` runs. It does not say the lower-precedence copy is left out of the
listing the model receives on every turn. The prefixed entry is source 2.

### What the prefix rules out

| Prefix | Source | This report |
|---|---|---|
| none | Personal symlink, or the project skill when it wins the name | The plain entry |
| `<repo-dir>:` | Nested `.claude/skills/`, or an added directory named for the repo | The duplicate |
| `<plugin>:` | An enabled plugin | Not the observed shape |
| `anthropic-skills:` | claude.ai account sync | A different bug ([#91053](https://github.com/anthropics/claude-code/issues/91053)) |

The literal prefix text, the Desktop folder list, the Claude Code version, and
a terminal session were not captured. This environment has no `claude` binary
and no `~/.claude/skills` directory. Those checks are unverified. The prefix
class above is the one that matches a repository prefix on skills that also
exist as personal symlinks.

## Approaches evaluated

| # | Approach | Listing | Other repositories | Verdict |
|---|---|---|---|---|
| 1 | `skillOverrides` set to `"off"` for each name | Hides the plain entry and the prefixed entry together | Hides the skill everywhere the setting applies | Rejected — the skill must stay runnable |
| 2 | Extend `claudeMdExcludes` to skill paths | No effect. The setting skips `CLAUDE.md` and `.claude/rules` only ([settings](https://code.claude.com/docs/en/settings-reference)) | None | Rejected — unsupported |
| 3 | Drop the personal symlinks, or point them at the checkout | One copy inside this repo | Other repositories lose the skills, or follow a feature branch | Rejected — breaks the worktree invariant in `skill-symlinks.md` |
| 4 | Remove a duplicate Desktop **Folders** / `--add-dir` entry and keep the session folder | Drops an added-directory copy | Unaffected | Right local action when that entry exists. Unverified here: no desktop session was available to inspect |
| 5 | Client lists the higher-precedence skill once | One entry, `/<name>` still runs the personal copy | One entry, same copy | **Required.** No project setting does this |

## Resolution

No change to `.claude/settings.json`, the publishers, the sync scripts, the
skill files, or the always-loaded rules. Those leaves either keep both
entries or hide the skill that other repositories run.

The client fix is filed as
[anthropics/claude-code#113346](https://github.com/anthropics/claude-code/issues/113346).
When a personal skill and a project or directory-scoped skill share a name,
and `/<name>` already runs the personal skill, the model-facing listing and
the `/context` skills category should contain that skill once. A skill that
exists only in another directory keeps its prefixed command.

Two nearby reports are different:

- [#109687](https://github.com/anthropics/claude-code/issues/109687) —
  `~/.claude/skills` itself is a symlink into the project, and dynamic
  discovery compares path strings. Here `~/.claude/skills` is a real
  directory, and the two copies are different files. A realpath compare would
  not collapse them.
- [#103369](https://github.com/anthropics/claude-code/issues/103369) — a
  path exclude for a nested foreign subtree. A name-precedence dedupe fixes
  this repository without that setting. `skillOverrides` cannot, because it
  is keyed by name.

### Which copy `/<name>` runs in this repo

The plain entry runs the `origin/main` worktree copy, not the branch checkout.
Personal scope outranks project scope. During a skill-editing branch, the
session therefore follows `main` until the branch merges and the worktree
syncs. That matches the worktree design. It is a limitation of leaving the
publishers unchanged, and it is the copy a thread in any other repository
already runs.

### If the prefix is an added folder

When a Desktop saved environment lists this checkout under **Folders** in
addition to the session folder, or a terminal session passes the checkout to
`--add-dir` / `/add-dir`, remove that extra entry and keep the session
folder. Restore it by adding the folder again. Do not remove the personal
symlinks to fix one session. This check was not run in the environment that
wrote this record.

## Measured cost

On December 3, fresh Claude Code CLI 2.1.311 sessions on macOS reproduced the prefixed entries. From a second Git repository, adding the config checkout with `--add-dir` registered 40 extra names and raised the displayed Skills category from 7.2k to 10k tokens. Launching inside the config checkout directly listed all 40 project skills once, even when that same working directory was supplied again with `--add-dir`. The [baseline](token-measurement-baseline-2026-08.md#terminal-skill-discovery-2026-12-03-utc) records the paired readings and settings. Desktop folder behavior still needs a live reading.

Source size at `4a0703e0` (40 `SKILL.md` files under `.claude/skills/`),
labeled as source size, not tokens. Every description is a single frontmatter
line. The longest is `quotas-setup` at 912 characters, under the
1,536-character listing cap, so a second entry that includes the description
repeats each description in full.

| Listing | Entries | Characters | Words |
|---|---:|---:|---:|
| One plain listing (`- /<name>: <description>`) | 40 | 15,213 | 2,275 |
| Description text alone | 40 | 14,580 | 2,195 |
| Extra copy when each skill is listed twice | 40 | 15,213 | 2,275 |

Reproduce with the frontmatter `description` lines of
`.claude/skills/*/SKILL.md` at that commit. A later skill add or description
edit changes the size. It does not change the two sources.

## Verification

| Check | Result |
|---|---|
| Cause written down (the two sources above) | Done in this file |
| Fresh thread in this repo lists each skill once | CLI verified in the main checkout and a linked worktree. Each of the 40 repository names appeared once. Desktop remains unmeasured. |
| Fresh thread in another repo lists and runs every skill | In a second Git repository, the default personal config registered all 40 once. Runtime invocation requires an authenticated profile with the skills installed. |
| `/tldr` in this repo and in a second repo | The signed-in profile ran it inside the project. In the second repo that profile had no personal skill installation and reported the command unavailable. The default personal config had the skill and required login for inference. |
| Custom sub-agent types (`researcher`, `silent-failure-hunter`) | Both names appeared in the fresh default CLI registry in both repositories. |
| Skills token reading before and after | 10k with the extra config folder, 7.2k without it in the same second repository. These are rounded CLI category readings. |

## References

- Issue #2609
- [anthropics/claude-code#113346](https://github.com/anthropics/claude-code/issues/113346)
- `double-loading-fix.md` — the rules analogue; `claudeMdExcludes` stops at rules
- `skill-symlink-setup.md` — how the personal symlinks are installed
- Claude Code docs: skills, settings (`claudeMdExcludes`, `skillOverrides`, `permissions.additionalDirectories`)
