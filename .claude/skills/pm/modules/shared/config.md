<!-- pm-routing:begin -->
Route `shared:config`. Create `.claude/pm-config.md` when a cold start finds it absent. Refresh its auto-generated sections when the start gate of a cold or resumed `/pm` finds it present (automatic mode), or when the operator asks in chat (`/pm refresh config`, explicit mode with confirmation; it triggers only when the phrase is the whole argument after the day, cleanup, window and run-mode tokens (so `/pm speed refresh config` is an explicit refresh)). Resolve `PM_CONFIG_GET` from `/pm` Step 0; if it is empty, stop with `ERROR: pm-config-get.sh not found (checked all three paths) — PM config unavailable`.
<!-- pm-routing:end -->

### Config procedure (shared:config)

This module owns `.claude/pm-config.md`. It moved here from the retired PM handoff skill (#2344). A cold `/pm` run creates the file when it is missing. The refresh re-scans Infrastructure and Architecture while preserving every user-edited section. It runs automatically at the start of every cold or resumed `/pm` (#2405), and on demand through `/pm refresh config`. Step numbers below are local to this module.

## Step 1: Detect mode (bootstrap vs. standard)

Probe for the config file via the shared parser. `pm-config-get.sh` returns
rc=2 for two distinct conditions it does not itself distinguish — "file
missing" and "file exists but unreadable" (see its EXIT STATUS contract) —
so disambiguate here with a plain existence check before dispatching.
Skipping this check means a permissions glitch or transient filesystem issue
on an *existing* config would be silently overwritten by Step 2's bootstrap.

```bash
CONFIG_FILE=".claude/pm-config.md"
"$PM_CONFIG_GET" --list >/dev/null 2>&1
CONFIG_RC=$?

if [[ "$CONFIG_RC" -eq 0 || "$CONFIG_RC" -eq 1 ]]; then
  MODE="CONFIG_EXISTS"
elif [[ "$CONFIG_RC" -eq 2 && ! -e "$CONFIG_FILE" && ! -L "$CONFIG_FILE" ]]; then
  MODE="BOOTSTRAP"
else
  MODE="UNREADABLE"
fi
```

`CONFIG_RC` 0 or 1 both mean the file was read successfully (1 just means
zero sections or an empty section body — see the script's EXIT STATUS
contract), so both map to `CONFIG_EXISTS`. Anything else — rc=2 with the
file present, a usage error (rc=3), or any other unexpected exit code — maps
to `UNREADABLE` rather than being silently treated as a healthy config.

- If `MODE == BOOTSTRAP` (file genuinely absent — a dangling symlink is not absent): a cold start creates the config from the repo scan (Step 2, via `rank:load` 1B.1). A resumed start never creates it: it reports the file as missing and continues without config. The start gate does nothing here.
- If `MODE == UNREADABLE` (file exists but `pm-config-get.sh` returned an error for it, or returned an exit code outside the documented contract): **STOP.** Tell the user: "`.claude/pm-config.md` exists but could not be read — check file permissions and encoding before continuing." Do NOT proceed to Step 2 — bootstrapping here would silently overwrite the existing file's content, including any user-customized Role/OKRs/Team/Notes sections and any non-canonical sections.
- Otherwise (**CONFIG_EXISTS**): go to Step 3 in the mode the caller set. **Automatic** is the default at every start. **Explicit** applies when `CONFIG_REFRESH=true` (`/pm refresh config`). Step 3 is the same in both; they differ only at Steps 3e and 3g.

## Step 2: Bootstrap — create pm-config.md from repo discovery

Runs only when the file is absent (`MODE == BOOTSTRAP`). Scan the repo to auto-generate `.claude/pm-config.md`.

### 2a: Get repo identity

```bash
gh repo view --json nameWithOwner,description,url --jq '{name: .nameWithOwner, description: .description, url: .url}'
```

### 2b: Detect infrastructure

Check for infrastructure signals by testing file/directory existence:

| Signal file | Service |
|-------------|---------|
| `railway.toml` or `railway.json` | Railway |
| `vercel.json` or `.vercel/` | Vercel |
| `fly.toml` | Fly.io |
| `render.yaml` | Render |
| `docker-compose.yml` or `Dockerfile` | Docker |
| `supabase/` or `supabase.json` | Supabase |
| `.neon` or references to `neon.tech` in config | Neon DB |
| `netlify.toml` | Netlify |
| `package.json` | Node.js (extract key deps like Next.js, Express, React) |
| `requirements.txt` or `pyproject.toml` or `Pipfile` | Python (extract key deps) |
| `.env.example` | Environment variables (list key names, not values) |

For each detected service, record it with a brief note on its role.

### 2c: Map architecture

Scan the directory structure (depth 2) and identify patterns:

- **Entry points:** `main.py`, `app.py`, `index.ts`, `server.js`, etc.
- **Standard directories:** `src/`, `lib/`, `app/`, `tests/`, `migrations/`, `.github/workflows/`, `frontend/`, `backend/`, `api/`, `web/`, `utils/`
- **Database patterns:** `prisma/`, `drizzle/`, `alembic/`, `migrations/` (numbered SQL files)
- **Test patterns:** `tests/`, `__tests__/`, `cypress/`, `playwright/`, `*.test.*`
- **CI patterns:** `.github/workflows/` (list workflow names)
- **Config files:** `.coderabbit.yaml`, `tsconfig.json`, `pyproject.toml`, etc.

Record the directory layout and notable patterns. When that evidence identifies independent services, propose their repo-relative globs under [Independent areas](../../../../reference/independent-areas.md). Prefer separate service entry points or manifests. Generic shared folders and ambiguous service boundaries are insufficient evidence. Use lowercase unique names, leave speculative hints blank, and show the proposed areas in the bootstrap summary.

### 2d: Generate pm-config.md

Render the config below to a **stage file**, never directly to `.claude/pm-config.md`. The probe in Step 1 and the publish in 2e are separate steps, so another process can create the file in between; 2e publishes without replacing anything. First create the stage file beside the destination:

```bash
CONFIG_FILE=".claude/pm-config.md"
mkdir -p "$(dirname "$CONFIG_FILE")" || exit 1
BOOTSTRAP_STAGE=$(mktemp "$CONFIG_FILE.bootstrap.XXXXXX") || exit 1
chmod 0644 "$BOOTSTRAP_STAGE" || { rm -f "$BOOTSTRAP_STAGE"; exit 1; }
echo "BOOTSTRAP_STAGE=$BOOTSTRAP_STAGE"
```

Write the rendered template to the printed `BOOTSTRAP_STAGE` path only, using this structure:

```markdown
# PM Config — {repo name}

## Role
You are the project manager for {repo URL} — {repo description}.

You manage the backlog, track progress, write GitHub issues, and generate prompts for parallel cloud threads (Claude Code on the Web) to do the actual coding work. You do NOT write code yourself — you orchestrate.

## OKRs
{Leave empty with a placeholder: "No OKRs set. Edit this section by hand to define objectives."}

## Workflow Rules
1. Check repo state: `gh issue list --state open --limit 500`, `gh pr list --state open`, `gh pr list --state merged --limit 10`
2. Identify what can run in parallel (no dependency conflicts)
3. Write detailed prompts for each thread — each prompt should:
   - Reference the GitHub issue URL
   - Describe what exists in the codebase (relevant files, tables, patterns to reuse)
   - State dependencies that are already met
   - Include: "Follow the full issue planning flow: check issue comments for @coderabbitai plan, merge plans into issue body, then implement. Create a worktree, run local CR review before pushing, create the PR with `Closes #N` and, when the thread holds a claim, the output of `pr-claim-line.sh N --holder <claimed holder>` (not the command itself; resolve the script to the first executable of `$HOME/.claude/skills-worktree/.claude/scripts/pr-claim-line.sh`, `$HOME/.claude/scripts/pr-claim-line.sh`, `.claude/scripts/pr-claim-line.sh`, skipping the installed paths when `HOME` is unset or empty) on its own line of the PR body."
4. When threads finish, verify PRs merged, then identify next batch
5. Create new GitHub issues when gaps are identified
6. **Do NOT spawn subagents or use the Agent tool to execute work.** Your job is to write prompts and present them to the user. The user will paste them into new Claude Code threads (web or CLI). Only use subagents if the user explicitly asks (e.g., "go ahead and run those", "spin up agents for those").

## Independent areas

<!--
| Area | Paths | Labels | Keywords |
| --- | --- | --- | --- |
{Add one row per proposed service, with its repo-relative folder glob.}
-->

## Active work

```ini
# ACTIVE_WORK_CAP=6
# PIPELINE_CEILING=4
```

> Emit both keys **commented out**, exactly as above. `active-work-cap.sh` owns the default and every skill file is supposed to avoid restating the number — but a written value wins over the built-in one, so bootstrapping a live `ACTIVE_WORK_CAP=6` into every repo would freeze today's default there forever and a later change to `CAP_DEFAULT` would never reach them. Commented, the knob stays discoverable in the file an operator actually opens, while the script keeps ownership until someone deliberately uncomments it.

- **ACTIVE_WORK_CAP** — repo-wide cap on simultaneously active coding work: your open PRs + live offered chips + running inline pipelines not yet at PR. Positive integer in **[1, 20]**. Absent falls back to the built-in default silently; only a present-but-unparseable or out-of-range value warns on stderr. **`CLAUDE_ACTIVE_WORK_CAP` env overrides** when set. Read via `active-work-cap.sh`.
- **Default 6** — CodeRabbit allows 5 reviews/hour/developer, so past 5 concurrent PRs a PR cannot get one review round per hour and rebase re-review overtakes productive review. Derivation: `.claude/reference/active-work-cap.md`.
- **PIPELINE_CEILING** — per-thread concurrent-pipeline ceiling for `/subagent`, `/pm` and `/wave`. Positive integer in **[1, 20]**, **default 4**; same silent-when-absent, warn-when-invalid fallback. **`CLAUDE_PIPELINE_CEILING` env overrides** when set. Read via `active-work-cap.sh --ceiling`. Uncomment it only in a repo that should run wider (or narrower) than the default.
- Governing limit is `min(mode width, ACTIVE_WORK_CAP)`, where the mode width is `--width` (default and speed 15; cheap `PIPELINE_CEILING`) — the cap never raises a thread's own pipeline band, and no mode raises the cap: running 10 wide means raising both.

## Reporting

`/pm` reports changed boards every 30 minutes by default and reports
merged or blocked outcomes immediately. Set `report_every_min: 0` to opt out
or a positive number to choose another interval. An explicit status request
always works.

## Budget

```ini
# daily_credit_budget_usd = 25
```

> Emit the key **commented out**, exactly as above. `credit-budget.sh` owns the default — a written value wins, so bootstrapping a live value would freeze it for the repo. Commented, the knob stays discoverable while the script keeps ownership until someone deliberately uncomments it.

- **daily_credit_budget_usd** — owner's stated daily Anthropic credit overage tolerance (USD). ET calendar day window. **`CLAUDE_DAILY_CREDIT_BUDGET_USD` env overrides** when set. Read via `credit-budget.sh`. Governs Anthropic credit spend only; third-party reviewer-tool costs are tracked separately.
- **Default 25** — $25/day authorized overage. Evaluated against authoritative harness signals only; local token/cost estimation is never used. Gates autonomous dispatch (day mode, refill) only — explicit user chat requests always proceed with a one-line note.

## Infrastructure
{Auto-detected infrastructure from 2b}

## Architecture
{Auto-detected architecture from 2c}

## Dependency Rules
- Always check what's open before suggesting parallel work
- Never suggest threads that depend on each other
- Prompts must be self-contained (the receiving thread has no prior context)

## Team
{Leave empty with placeholder: "No team members configured. Add GitHub usernames and roles here."}

## Notes
{Leave empty with placeholder: "Add repo-specific context the PM should always know."}
```

### 2e: Publish without replacing

Publish the stage file only if the destination is still absent. Pass the stage path printed by 2d as `BOOTSTRAP_STAGE`; shell state does not persist between blocks.

<!-- test-anchor: pm-config-bootstrap-publish -->
```bash
CONFIG_FILE="${CONFIG_FILE:-.claude/pm-config.md}"
stage="${BOOTSTRAP_STAGE:-}"
fail() {
  echo "BOOTSTRAP_PUBLISH=error"
  echo "reason: $1" >&2
  exit 1
}
if [[ -z "$stage" || ! -f "$stage" || -L "$stage" ]]; then
  echo "BOOTSTRAP_PUBLISH=error"
  echo "reason: BOOTSTRAP_STAGE is unset or not a regular file" >&2
  exit 1
fi
trap 'rm -f "$stage"' EXIT
command -v python3 >/dev/null 2>&1 || fail "python3 not found; no overwriting fallback is used"
# os.link refuses any existing entry (file, directory, dangling symlink): exit 0
# created, 10 destination exists, 11 any other OSError.
LINK_ERR=$(python3 -c '
import os, sys
try:
    os.link(sys.argv[1], sys.argv[2])
except FileExistsError:
    sys.exit(10)
except OSError as e:
    sys.stderr.write(str(e))
    sys.exit(11)
' "$stage" "$CONFIG_FILE" 2>&1)
LINK_RC=$?
case "$LINK_RC" in
  0) echo "BOOTSTRAP_PUBLISH=created" ;;
  10) echo "BOOTSTRAP_PUBLISH=existing" ;;
  *) fail "${LINK_ERR:-link failed with status $LINK_RC}" ;;
esac
```

The stage file name is removed in every outcome; the destination is never removed or changed. Branch on the single `BOOTSTRAP_PUBLISH=` line:

- `created`: tell the user the config was bootstrapped and they should review/customize the Role, OKRs, Team, and Notes sections. Show this only for `created`.
- `existing`: another process created the config after the Step 1 probe. Do not say it was bootstrapped, and do not write over it. Say the existing file is used unchanged and set `MODE=CONFIG_EXISTS`. Re-run the Step 1 probe on it: rc 0 or 1 continues to Step 3 only when the operator requested `refresh config` (Step 3 then applies its own confirmation and preservation rules to the winner); otherwise return with no write. Any other rc (a directory, a dangling symlink) is `UNREADABLE`: report the error and stop.
- `error`: report the publication failure with its reason and stop. No success message, and do not continue to ranking with partial data.

`shared:config` returns the **effective** file, which is either the one just created or the concurrent winner. The caller must load its sections from that file after this module returns. Control returns to the caller: `rank:load` re-reads that file with its `pm-rank-load-config` snapshot reader (the post-bootstrap re-read).

**Non-canonical sections (e.g. `Complexity triggers`).** Cold start reaches here (`MODE == BOOTSTRAP`) only when the config file is genuinely absent; the start gate never bootstraps — an existing-but-unreadable file instead stops with an error (`MODE == UNREADABLE`, see #606) rather than reaching this bootstrap. So this path never has parseable prior sections to work from, and there is nothing to preserve here. If this path is ever extended to regenerate over an existing, successfully-parsed config (rather than only creating a fresh one), it must apply the identical rule the config-refresh path uses in its Step 3f: Infrastructure and Architecture are always emitted (regenerated unconditionally); the other six canonical sections (Role, OKRs, Workflow Rules, Dependency Rules, Team, Notes) are emitted only if they were actually present in the original config — never fabricate an empty one; and any other section name is re-inserted verbatim, anchored immediately after the nearest canonical section that preceded it in the original file (or at the top if none did). Never silently drop a section absent from the canonical list — see Step 3f below for the full algorithm and worked example.

## Step 3: Read and refresh the existing config

This module is the one place `.claude/pm-config.md` is created (Step 2) or refreshed (this step). The auto-generated sections (Infrastructure, Architecture) are regenerated from the repo's current state; every user-edited section is preserved verbatim. Automatic refresh rewrites the file only when the reconstructed content differs from what is on disk, so a start where nothing changed writes nothing. Explicit refresh shows the diff and asks before writing. The refresh makes no GitHub or network call: it reads local files and the config itself, so it needs no time bound.

**Stale worktree and branch cleanup is not part of this flow.** `/pm-clean` is the sole documented caller of `stale-cleanup.sh` — never invoke it from this module. Config staleness and workspace staleness are independent concerns with independent skills.

### Section classification

| Section | Type | Behavior on refresh |
|---------|------|---------------------|
| Role | User-edited | Preserved verbatim |
| OKRs | User-edited | Preserved verbatim |
| Workflow Rules | User-edited | Preserved verbatim |
| Dependency Rules | User-edited | Preserved verbatim |
| Team | User-edited | Preserved verbatim |
| Notes | User-edited | Preserved verbatim |
| Infrastructure | Auto-generated | Regenerated from repo scan |
| Architecture | Auto-generated | Regenerated from repo scan |
| Any other section name | Non-canonical | Preserved verbatim, repositioned next to its nearest canonical neighbor (see Step 3f) |

> **"Verbatim" means body content is never rewritten, not that the file round-trips byte-for-byte.** `pm-config-get.sh` trims trailing whitespace from every body it extracts (its documented contract), so a preserved section can come back with trailing blank lines collapsed. That normalization applies uniformly to canonical and non-canonical sections alike and is the only permitted difference — no other edit to a preserved body is ever acceptable.

### Step 3a: Parse existing config into sections

Enumerate section names via the shared parser, then extract each body by name:

**Capture every parser exit code.** This step now feeds a path that can *overwrite* `pm-config.md` (Step 3f), so a read error must never be mistaken for "that section is empty." Process substitution hides `--list`'s status and a bare `2>/dev/null` discards the reason, so read both explicitly:

```bash
# Enumerate headers, then fetch each body verbatim.
# Private diagnostic files per run. A mktemp failure only loses the diagnostic text;
# the exit codes below still decide, so the refresh never proceeds on a failed read.
LIST_ERR="$(mktemp)" || LIST_ERR=/dev/null
SEC_ERR="$(mktemp)" || SEC_ERR=/dev/null
SECTION_LIST=$("$PM_CONFIG_GET" --list 2>"$LIST_ERR"); LIST_RC=$?
if (( LIST_RC != 0 && LIST_RC != 1 )); then
  echo "ERROR: pm-config-get.sh --list exited ${LIST_RC} — $(cat "$LIST_ERR")" >&2
  REFRESH_OK=false            # skip Steps 3b-3g; never write on an unexplained read failure
else
  # `while read` rather than `mapfile` — macOS ships Bash 3.2, which has no mapfile.
  SECTIONS=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && SECTIONS+=("$line")
  done <<<"$SECTION_LIST"
  REFRESH_OK=true
  for name in "${SECTIONS[@]}"; do
    [[ -n "$name" ]] || continue
    body="$("$PM_CONFIG_GET" --section "$name" 2>"$SEC_ERR")"; SEC_RC=$?
    if (( SEC_RC != 0 && SEC_RC != 1 )); then
      echo "ERROR: pm-config-get.sh --section '${name}' exited ${SEC_RC} — $(cat "$SEC_ERR")" >&2
      REFRESH_OK=false; break   # abort the refresh before anything is written
    fi
    # store (name, body) — reused by Steps 3b-3g
  done
fi
[[ "$LIST_ERR" == /dev/null ]] || rm -f -- "$LIST_ERR"
[[ "$SEC_ERR" == /dev/null ]] || rm -f -- "$SEC_ERR"
```

Only **0** (section present, non-empty body) and **1** (section missing or body empty) are documented non-error statuses — those two continue. Anything else (2 = config file missing, 3 = usage, or any unexpected code) sets `REFRESH_OK=false`: report the error, **skip Steps 3b-3g entirely so `pm-config.md` is never rewritten from a partial parse**, and return to the caller with whatever sections were read. A failed read degrades the config capture; it must never corrupt the config itself.

`pm-config-get.sh` handles line-anchored `^## ` matching (no mid-line matches), the next-header/EOF boundary, and preserves body content verbatim. Preserve the file's title line (`# PM Config — ...`) separately — it sits above all `## ` sections.

**Classify each section and record non-canonical anchors.** Compare every name in `SECTIONS` against the canonical list (Role, OKRs, Workflow Rules, Infrastructure, Architecture, Dependency Rules, Team, Notes — the fixed schema in Step 3f):

- **Canonical** — one of the eight names above. Handled by Step 3b (preserved) or Steps 3c-3d (regenerated).
- **Non-canonical** — any other name (e.g. `Complexity triggers`). Store its body verbatim, and record its **anchor**: the nearest canonical section name that precedes it in `SECTIONS`' original order. If no canonical section precedes it (it appears before the first canonical section in the file), anchor it to `TOP` (immediately below the title line, before Role).

The `Independent areas`, `Active work`, and `Budget` sections that Step 2d's bootstrap template emits are **non-canonical by this definition** — none of these names is in the eight-name list, so all three take the non-canonical path here and are preserved verbatim at their recorded anchors like any other. A config this skill bootstrapped therefore round-trips through a refresh unchanged apart from Infrastructure and Architecture.

Non-canonical sections are never dropped — Step 3f re-inserts each one immediately after its recorded anchor. Sections sharing the same anchor keep their original relative order. Order is **not** guaranteed across different anchors: Step 3f emits canonical sections in the fixed schema order regardless of how they appeared in the original file, so two non-canonical sections anchored to canonical sections that were themselves out of fixed order will follow their anchors' fixed-schema order, not their original file order.

**Duplicate section names are a malformed-config case, not a reassembly case.** `pm-config-get.sh --section "$name"` returns only the *first* occurrence's body — if `SECTIONS` (from `--list`) contains the same name twice (any name, canonical or non-canonical), extracting "by name" cannot recover the second occurrence's actual content; blindly reassembling would silently duplicate the first occurrence's body into both slots and lose the second one. Check for duplicates in `SECTIONS` before proceeding: if found, **skip the refresh entirely** (Steps 3b-3g) and tell the user which header name repeats, so they can fix the file manually — do not guess which occurrence is "correct" or attempt an automatic merge. Return to the caller with the sections as parsed. The malformed config prevents the refresh write, and the `/pm` start proceeds.

### Step 3b: Preserve user-edited sections

Store the content of these sections verbatim — do not modify them:
- Role
- OKRs
- Workflow Rules
- Dependency Rules
- Team
- Notes

**Non-canonical sections are preserved the same way.** Any section name not in the canonical list above (see Step 3f) is treated exactly like a user-edited section: store its body content unmodified and never rewrite it. Do not ask the user to re-add it — Step 3f automatically re-inserts it at the anchor recorded in Step 3a. (`pm-config-get.sh` trims trailing whitespace from every extracted body per its documented contract — this applies uniformly to canonical and non-canonical sections and isn't specific to this preservation rule.)

### Step 3c: Re-scan infrastructure

Run the infrastructure detection in Step 2b against the current repo. Its signal table is the single copy of those rules.

Generate a new Infrastructure section from the scan results.

### Step 3d: Re-scan architecture

Scan the directory structure (depth 2) and detect:
- Entry points, standard directories, database patterns, test patterns, CI workflows, config files

Same detection logic as Step 2c. Generate a new Architecture section.

**Scan health (applies to 3c and 3d).** A scan that did not finish is a failed scan, and a failed scan is never written silently. A scan is incomplete when any detection command exits non-zero, or when Infrastructure or Architecture comes out empty while the existing section had content. What happens next depends on the mode:

- **Automatic mode:** Set `REFRESH_OK=false` (Step 3a's gate), print one line — `pm-config.md refresh skipped: <section> scan incomplete; file kept.` — and return to the caller. The file is not rewritten.
- **Explicit mode:** Leave `REFRESH_OK` unchanged and set `SCAN_INCOMPLETE=<section>` instead. Show the empty or failed result, with a warning naming the section, in the Step 3e diff. The operator's confirmation at Step 3e decides whether the write happens; declining keeps the file as it is.

### Step 3e: Display diff for review (explicit) or apply it (automatic)

Build the reconstruction first, then branch on the mode. In **automatic** mode no prompt is shown: items 5 and 6 decide, and a refused read or duplicate header prints a one-line warning instead of a silent skip. In **explicit** mode, show what will change:

1. Compare the current Infrastructure section against the newly scanned version
2. Compare the current Architecture section against the newly scanned version
3. Display changes in a clear format:
   ```
   ### Infrastructure changes
   - Added: Fly.io (detected fly.toml)
   - Removed: Heroku (heroku.yml no longer present)
   - Unchanged: Railway, Vercel, Docker

   ### Architecture changes
   - Added: api/ directory (new)
   - Updated: CI workflows (added deploy.yml)
   ```
4. **Preview the whole reconstructed file, not just those two sections.** Step 3f rewrites `pm-config.md` end to end, so the write can also reorder canonical sections into the fixed schema order, move a non-canonical section to its recorded anchor, and collapse trailing whitespace (Step 3a's note). Build the Step 3f output in memory and `diff` it against the file on disk. In explicit mode, show that diff alongside the summaries above — a confirmation gate that previews only Infrastructure and Architecture is asking the user to approve edits they were never shown.
5. If the reconstructed file is byte-identical to the one on disk: do not write the file. **Automatic:** print nothing and return to the caller. **Explicit:** report "Infrastructure and Architecture are unchanged — config is up to date." and return to the caller.
6. If the diff is non-empty and the mode is **automatic**: write without asking — proceed to Step 3f, then print the Step 3g line. The user-edited sections are carried over verbatim, so no approval is needed for them.
7. If the diff is non-empty and the mode is **explicit**: ask the user: "Apply these updates to `.claude/pm-config.md`?" Wait for confirmation before writing — via `AskUserQuestion` when available, prose fallback in headless runs (`ask-menu.md`). If the user declines, do not write. Report "Config refresh declined — no changes written," and return to the caller using the sections as parsed in Step 3a.
8. If the user confirms (explicit mode), proceed to Step 3f to apply them.

### Step 3f: Reassemble and write config

**Gate:** only run this step when `REFRESH_OK` is true (Step 3a), no duplicate header was found (Step 3a), and the write is authorised: a non-identical diff in automatic mode (Step 3e item 6), or the user's confirmation in explicit mode (Step 3e item 8). Any of those failing means no write happens at all.

**Re-check the file has not changed under you.** In explicit mode, Step 3e pauses for a human answer, and the natural thing to do while deciding is to open `pm-config.md` — so the parse this write is built from can be stale by the time the answer arrives. The same check guards automatic mode against a concurrent `/pm` in another thread. Record the file's hash in Step 3a, immediately before parsing, and compare it again here:

```bash
CONFIG_HASH_BEFORE=$(git hash-object "$CONFIG_FILE")   # Step 3a, before parsing
# ... Steps 3a-3e ...
if [[ "$(git hash-object "$CONFIG_FILE")" != "$CONFIG_HASH_BEFORE" ]]; then
  echo "pm-config.md changed while the refresh was awaiting confirmation — nothing written." >&2
  # Re-run Steps 3a-3e against the new content, or return to the caller without refreshing.
fi
```

On a mismatch, **abort the pending write** and either rebuild the preview from the current file or skip the refresh entirely — never replace content the user edited after seeing the diff. This flow's whole contract is that user edits survive it.

Reconstruct `.claude/pm-config.md` using the fixed schema order below for the eight canonical sections (regardless of the order they appeared in the existing file):

1. Title line (preserved from original)
2. Role (preserved)
3. OKRs (preserved)
4. Workflow Rules (preserved)
5. Infrastructure (regenerated)
6. Architecture (regenerated)
7. Dependency Rules (preserved)
8. Team (preserved)
9. Notes (preserved)

Infrastructure and Architecture are always written — Steps 3c-3d regenerate them unconditionally, regardless of whether they existed in the original file. For the six *preserved* canonical sections (Role, OKRs, Workflow Rules, Dependency Rules, Team, Notes), skip any that wasn't present in the original file — do not fabricate an empty one.

**Re-insert each non-canonical section at its recorded anchor** (from Step 3a):
- A section anchored to `TOP` goes immediately after the title line, before Role.
- A section anchored to a canonical name goes immediately after that canonical section's body in the output — ahead of whatever canonical section is next in the fixed-order list, even if that next section is absent from the file entirely (e.g. `Workflow Rules` not existing doesn't push the anchored section past `Infrastructure`).
- Sections sharing the same anchor keep their original relative order (Step 3a).
- An anchor can only ever be a canonical section that itself appeared in `SECTIONS`, so the "anchor absent from output" case should not occur; if it somehow does, fall back to `TOP`.

*Worked example — this repo's own `pm-config.md`:* the original order is Role, OKRs, **Complexity triggers**, Infrastructure, Architecture, Team, Notes. `Complexity triggers` is non-canonical and anchored to OKRs (its nearest preceding canonical section). `Workflow Rules` and `Dependency Rules` are both absent and skipped. Reassembly emits Role, OKRs, **Complexity triggers**, Infrastructure, Architecture, Team, Notes, in the same content and order as the original — `Complexity triggers` stays pinned immediately after OKRs regardless of which canonical sections around it are present.

**Write atomically.** Never write into `.claude/pm-config.md` directly. Build the reconstruction in a temp file in the same directory, so the final step is a same-filesystem rename:

```bash
TMP_CFG=""
TMP_CFG="$(mktemp "${CONFIG_FILE}.refresh.XXXXXX")" || { echo "pm-config.md refresh skipped: temp file unavailable; file kept." >&2; REFRESH_OK=false; }
# mktemp creates the file as 0600. Seed it from the current config with `cp -p`, which keeps the
# original mode on both BSD and GNU (`chmod --reference` is GNU-only). The content is replaced below.
if [[ "$REFRESH_OK" == true ]] && ! cp -p -- "$CONFIG_FILE" "$TMP_CFG" 2>/dev/null; then
  echo "pm-config.md refresh skipped: could not copy the file mode; file kept." >&2; REFRESH_OK=false
fi
if [[ "$REFRESH_OK" == true ]]; then
  # ... write the reconstruction above into "$TMP_CFG" with `>` (truncates in place, keeps the mode);
  #     any write error sets REFRESH_OK=false ...
  # Verify: non-empty, and every expected "## " header exactly once (each SECTIONS name plus
  # Infrastructure and Architecture). Set VERIFY_OK=true only when that check passes; any
  # mismatch leaves VERIFY_OK unset or false and sets REFRESH_OK=false.
  :
fi
if [[ "$REFRESH_OK" == true && "${VERIFY_OK:-false}" == true ]] && mv -f -- "$TMP_CFG" "$CONFIG_FILE"; then
  :   # renamed: the file now holds the verified reconstruction with its original mode
else
  # Any failed gate, failed verification, or failed rename: never rename. Drop the temp file and keep the file.
  [[ -n "$TMP_CFG" ]] && rm -f -- "$TMP_CFG"
  echo "pm-config.md refresh skipped or failed; file kept." >&2
fi
```

The rename is the only step that touches `.claude/pm-config.md`, and it runs only when the scan gate, the verification, and the write all passed. A crash or error before the rename leaves the previous file in place. The temp file is removed on every path that does not rename it.

### Step 3g: Report config changes

**Automatic mode:** print one line instead of the block below, naming the regenerated sections that changed — e.g. `pm-config.md refreshed: Infrastructure (added Fly.io), Architecture (new api/ directory). User-edited sections untouched.` Print nothing when Step 3e item 5 found no change.

**Explicit mode:** output a summary showing what changed in the config:

```
## PM Config Refreshed

**Preserved (unchanged):**
- Role, OKRs, Workflow Rules, Dependency Rules, Team, Notes
- Non-canonical sections (if any), kept verbatim and reinserted at their recorded anchor — e.g. "Complexity triggers", "Active work", "Budget"

**Regenerated:**
- Infrastructure: {brief diff — e.g., "added Fly.io, removed Heroku"}
- Architecture: {brief diff — e.g., "detected new api/ directory"}
```

In explicit mode, if nothing changed in the auto-generated sections, say so: "Infrastructure and Architecture are unchanged — config is up to date." Either way, return to the caller — the start proceeds whether or not the config needed a refresh.

