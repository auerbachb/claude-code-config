# Safety Prohibitions — What Enforces Each One (Issue #2803)

`.claude/rules/safety.md` holds the binding rules. This page records, for each absolute prohibition there, what actually stops it when the model gets it wrong: a **deny rule** in `global-settings.json` (`permissions.deny`), a **hook** under `.claude/hooks/`, a **script gate** inside the shared helpers every automated flow goes through, or **prose only** (the model has to have read and kept the rule).

## Why deny rules

Every session set up from this repo runs with `defaultMode: bypassPermissions`. Per the Claude Code permissions docs (checked 2026-12-15), deny rules still apply in that mode and every other one, are checked before the auto-mode classifier, and cannot be overridden by a hook. They cover Claude's file tools and the shell commands Claude Code can analyse (`cat`, `head`, `tail`, `sed`, redirections). They do **not** cover what a script or child process does once running; that gap belongs to a sandbox, a separate issue.

The test for a deny rule: "if Claude gets this wrong once, can it be taken back?" A secret that has been read sits in the transcript and can travel into summaries, sub-agent prompts and logs. A deleted untracked file is gone. Both answers are no.

`.github/scripts/safety-deny-lint.sh` fails CI when any entry below is missing from the template (`--print` lists them). `setup.sh` appends new template deny entries to an existing `~/.claude/settings.json` once, through its ledger (Issue #2606), so a removed entry is not put back.

## Enforcement table

| Prohibition (`safety.md`) | Enforcement | Detail |
|---|---|---|
| Modify, move or delete a `.env` file | **Hook** + **deny rule** | `env-guard.py` blocks Write/Edit/MultiEdit/NotebookEdit and mutating Bash on `.env` paths (best-effort token analysis). The `.env` Read denies also block Edit and Write on the same paths. |
| Read a real `.env` file (new) | **Deny rule** (common names) | `Read(//**/.env)` plus literal names such as `.env.local`, `.env.*.local`, `.env.production`. Other suffixes are prose only: see below. |
| Read home credential files (new) | **Deny rule** | See the credential list below. |
| `git clean` in any directory | **Deny rule** | `Bash(git clean)`, `Bash(git clean *)`, `Bash(git -C * clean -*)`, `Bash(git -c * clean -*)`. Forms not matched are listed below. |
| Recursive `rm`, `git checkout .`, `git stash`, `git reset --hard` in the root repo | **Prose only** | Deliberately no deny rule: `/fixpr` rebases, the skills-worktree sync and the dirty-main quarantine depend on `reset --hard`, and these commands are legitimate inside worktrees. |
| `cd` to the root repo and run file operations | **Hook** (partial) | `worktree-guard.sh` blocks Write/Edit/NotebookEdit into a checkout on `main`. Bash file operations there are prose only. |
| Commit secrets | **Prose only** | No secret scanner runs on commits. The read denies lower the odds a secret reaches a diff. |
| Paste raw credentials into prompts, issues, PRs, comments, commits or logs | **Prose only** | The read denies keep the most common sources out of the transcript. |
| Weaken `.gitignore` to commit a config | **Prose only** | `config-protection.py` does not cover `.gitignore`. |
| `curl … \| sh` untrusted URLs | **Prose only** | |
| Install a package without confirming its name | **Prose only** | |
| Disable TLS verification | **Prose only** | |
| Write to a PR you did not author | **Script gate** | `pr-authorship.sh`, called by `polling-state-gate.sh --ensure-session` and `admin-merge.sh` (`authorship-guard.md`). A raw `gh api` write is prose only. |
| Paid AI review without owner approval in chat | **Script gate** | `paid-review-grant.sh --trigger` and `greptile-budget.sh --consume`; `bugbot-refused-head.sh` suppresses re-nudges. A hand-typed trigger comment is prose only. |
| Gate work on a locally estimated quota | **Prose only**; reserve pause is a **hook** | `quota-reserve-guard.sh` pauses autonomous work only on the provider-reported weekly figure. |

## `.env` names and the template carve-out

An allow rule cannot carve an exception out of a deny rule, so `Read(//**/.env.*)` would also block `.env.example` (reads and edits, since a Read deny blocks Edit and Write on the same path). Claude Code's path matcher also does not honour negated bracket classes: checked live on 2.1.332, `[!eEsStT]` and `[^eEsStT]` both behave as positive classes, so a pattern set built from them blocks the templates and lets `.env.local` through.

The deny list is therefore literal names: `.env`, `.env.local`, `.env.*.local`, `.env.development`, `.env.dev`, `.env.production`, `.env.prod`, `.env.staging`, `.env.stage`, `.env.test`, `.env.ci`, `.env.preview`, `.env.keys` (dotenvx private keys), `.env.backup`, `.env.bak`. None can match `.env.example`, `.env.sample` or `.env.template`, which the lint checks against `TEMPLATE_SUFFIXES` in `.claude/hooks/env-guard.py`. A secret file with any other suffix is still readable; that gap is prose only. Add a name here and in the lint when a project uses one.

The `//**/` prefix anchors at the filesystem root, so a `.env` in another project or above the working directory is covered too.

To check that a variable is defined without reading its value, use `.claude/scripts/env-names.sh [FILE] [--has NAME]`, which prints names only.

## Credential files

Included (all `Read(~/…)`):

| Path | Why |
|---|---|
| `~/.ssh/**` | Private keys. The `ssh` and `git` binaries still read them; only Claude's own reads are refused. |
| `~/.aws/**` | AWS access keys. |
| `~/.config/gh/**` | GitHub CLI token. `gh` keeps working, since a deny rule does not reach the child process. |
| `~/.netrc` | Plaintext host passwords and tokens. |
| `~/.git-credentials` | Plaintext git credential store. |
| `~/.npmrc` | npm auth tokens. A project-level `.npmrc` stays readable. |
| `~/.pypirc` | PyPI upload tokens. |
| `~/.docker/config.json` | Registry auth. |
| `~/.gnupg/**` | Signing keys. |
| `~/.config/gcloud/**` | Google Cloud credentials. `gcloud` and `gsutil` keep working. |
| `~/.kube/config` | Cluster tokens. `kubectl config current-context` still answers. |

Considered and left out:

| Path | Why left out |
|---|---|
| `~/.claude.json` | `trust-dialog-fix.md` has Claude read and repair its trust flags. |
| `~/.zshrc`, `~/.bashrc` and other shell startup files | Often hold API keys (e.g. `CODERABBIT_API_KEY`), but agents read them to debug PATH and shell setup. Move keys to a file that is denied instead. |
| Vercel, Railway and other provider CLI token folders | Locations differ by OS and version; a wrong path gives false comfort. Add one once its path is confirmed. |
| `~/.claude/.credentials.json` | Claude Code manages its own sign-in file (unverified that it already refuses reads); worth a follow-up. |

## `git clean` forms a deny rule cannot match

A Bash rule matches the command text Claude writes after compound commands are split and `timeout`/`nice`/`nohup`-style wrappers are stripped. These still get through, and stay prose only:

- The binary by path: `/usr/bin/git clean -fd`
- A shell or interpreter: `sh -c 'git clean -fd'`, `bash script.sh`, `xargs git clean`, `env git clean -fd`
- Other global options before the subcommand: `git --git-dir=… --work-tree=… clean -fd`
- A git alias: `git config alias.c clean` then `git c -fd`
- `git -C <path> clean` with no flag. Harmless while `clean.requireForce` keeps its default of true, since git then refuses to delete anything.

`Bash(git -C * clean -*)` may also refuse an unrelated `git -C` command whose later text contains ` clean -`, such as a commit message. Reword the message if that happens.
