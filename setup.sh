#!/bin/bash
# setup.sh — Idempotent installer for claude-code-config
#
# Derives all paths from the script's own location (SCRIPT_DIR).
# Safe to run multiple times — merges settings without overwriting user
# customizations, exits fast on failure with a clear error message.
#
# Usage: bash ./setup.sh

set -euo pipefail

# ---------------------------------------------------------------------------
# Path derivation — everything is relative to this script's location
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ---------------------------------------------------------------------------
# Prerequisites
# ---------------------------------------------------------------------------
if ! command -v git >/dev/null 2>&1; then
  echo "FAIL: git is not installed or not in PATH." >&2
  exit 1
fi

# Validate SCRIPT_DIR is a git repo root (catches copied/symlinked setup.sh)
if ! REPO_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel 2>/dev/null)"; then
  echo "FAIL: setup.sh must be run from a cloned git repository." >&2
  exit 1
fi
if [[ "$REPO_ROOT" != "$SCRIPT_DIR" ]]; then
  echo "FAIL: setup.sh must live at the repo root. Found repo root: $REPO_ROOT" >&2
  exit 1
fi

CLAUDE_DIR="$HOME/.claude"
SKILLS_WORKTREE="$CLAUDE_DIR/skills-worktree"


# Track pass/fail per step for final summary
declare -a STEP_NAMES=()
declare -a STEP_RESULTS=()

step_pass() { STEP_NAMES+=("$1"); STEP_RESULTS+=("PASS"); }
step_fail() { STEP_NAMES+=("$1"); STEP_RESULTS+=("FAIL"); echo "FAIL: $1 — $2" >&2; }

# ---------------------------------------------------------------------------
# Step 1: Create ~/.claude directory structure
# ---------------------------------------------------------------------------
echo "Step 1: Creating ~/.claude directory structure..."

mkdir -p "$CLAUDE_DIR/skills"

if [[ -d "$CLAUDE_DIR/skills" ]]; then
  step_pass "Directory structure"
else
  step_fail "Directory structure" "Could not create $CLAUDE_DIR/skills"
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 1b: Note the inert legacy /quota data files (issue #499 rollback)
#
# The /quota API-spend tracker was rolled back. Its on-disk artifacts
# (~/.claude/quota-usage.log and ~/.claude/quota-config.json) are user data and
# are intentionally NOT deleted here — this step only annotates them as inert in
# ~/.claude/README.md. The note is written between marker comments so re-running
# setup refreshes it in place instead of duplicating it. The data files
# themselves are never created, read, modified, or removed by this step.
# ---------------------------------------------------------------------------
echo "Step 1b: Recording inert-state note for legacy /quota data..."

CLAUDE_README="$CLAUDE_DIR/README.md"
if python3 - "$CLAUDE_README" <<'PYTHON_NOTE'
import sys

readme_path = sys.argv[1]
begin = "<!-- QUOTA-ROLLBACK-NOTE:BEGIN -->"
end = "<!-- QUOTA-ROLLBACK-NOTE:END -->"

note = f"""{begin}
## Legacy `/quota` artifacts (inert)

The `/quota` API-spend tracker was rolled back (issue #499). The following files
are **no longer written or read** by any hook, script, or skill:

- `~/.claude/quota-usage.log`
- `~/.claude/quota-config.json`

They are preserved as historical user data — safe to archive or delete manually.
Anthropic's in-app usage UI is the authoritative source for quota and spend.
{end}"""

try:
    with open(readme_path, encoding="utf-8") as f:
        content = f.read()
except FileNotFoundError:
    content = ""

if begin in content and end in content:
    head = content.split(begin, 1)[0]
    tail = content.split(end, 1)[1]
    content = head + note + tail
else:
    if content and not content.endswith("\n"):
        content += "\n"
    if content:
        content += "\n"
    content += note + "\n"

with open(readme_path, "w", encoding="utf-8") as f:
    f.write(content)
PYTHON_NOTE
then
  step_pass "Inert-state note"
else
  step_fail "Inert-state note" "Could not write $CLAUDE_README"
fi

# ---------------------------------------------------------------------------
# Step 2: Merge non-hook settings into settings.json (preserves existing keys)
# ---------------------------------------------------------------------------
echo "Step 2: Merging settings from global-settings.json..."

SETTINGS_SRC="$SCRIPT_DIR/global-settings.json"
SETTINGS_DST="$CLAUDE_DIR/settings.json"

if [[ ! -f "$SETTINGS_SRC" ]]; then
  step_fail "Merge settings" "Source file not found: $SETTINGS_SRC"
  exit 1
fi

# Ensure hooks are executable before anything else (handles missing execute bits
# from tarballs, WSL, or CI environments where git didn't preserve modes).
# Cover both shell and Python hooks — the manifest includes env-guard.py.
chmod +x "$SCRIPT_DIR/.claude/hooks"/*.sh "$SCRIPT_DIR/.claude/hooks"/*.py 2>/dev/null || true

# Merge non-hook keys from template into existing settings.json.
# Existing keys are NEVER overwritten — only missing keys are seeded.
# permissions.deny is the exception (issue #2606): entries the template adds
# are appended once. A ledger under ~/.claude/ remembers what was offered, so
# an entry the owner removed is not put back and nothing is duplicated.
# Hooks are NOT touched here — setup-skills-worktree.sh Step 6 handles them.
# `statusLine` is skipped for the same reason (issue #779): see SKIP_KEYS below.
if ! python3 - "$SETTINGS_SRC" "$SETTINGS_DST" <<'PYTHON_MERGE'
import json
import os
import sys
import tempfile

template_path = sys.argv[1]
settings_path = sys.argv[2]

# Read template
with open(template_path) as f:
    template = json.load(f)

# Read existing settings (or start empty)
if os.path.isfile(settings_path):
    try:
        with open(settings_path) as f:
            settings = json.load(f)
    except json.JSONDecodeError as e:
        import shutil
        backup = settings_path + ".bak"
        shutil.copy2(settings_path, backup)
        print(f"  WARNING: {settings_path} has invalid JSON: {e}")
        print(f"  Backed up to {backup}, starting fresh")
        settings = {}
else:
    settings = {}

if not isinstance(settings, dict):
    import shutil
    backup = settings_path + ".bak"
    shutil.copy2(settings_path, backup)
    print(f"  WARNING: {settings_path} top-level is not an object; backed up to {backup}, starting fresh")
    settings = {}

# Seed missing non-hook keys from template
# Never overwrite existing keys — user customizations take precedence
#
# Both skipped keys carry /path/to/claude-code-config/... placeholders that only
# the skills-worktree registration path can resolve, so seeding them verbatim
# here would write a broken path into settings.json. The skills worktree is
# pinned to origin/main, so a script still on a feature branch is absent from it
# — the registration path skips those, whereas a blind merge would leave the
# placeholder behind permanently. hooks: setup-skills-worktree.sh Step 6.
# statusLine: Step 6b -> register-hooks.py --statusline-only (issue #779).
#
# Skipping cannot strand the feature. Two independent paths seed it, and both
# seed rather than repair when the key is simply absent (register-hooks.py
# sync_statusline: `live is None` -> seed):
#   1. install time  — setup-skills-worktree.sh Step 6b (non-fatal by design:
#                      an unresolved status line is cosmetic, never a failed
#                      install), and
#   2. every session — session-start-sync.sh runs register-hooks.py, so a miss
#                      at step 1 self-heals on the next session.
# Seeding here instead would write the placeholder verbatim and fail
# tests/test-setup.sh's "No placeholder paths" assertion.
SKIP_KEYS = {"hooks", "statusLine"}
added = []
for key, value in template.items():
    if key in SKIP_KEYS:
        continue
    if key not in settings:
        settings[key] = value
        added.append(key)
    else:
        # For dict values, seed missing sub-keys (one level deep)
        if isinstance(value, dict) and isinstance(settings[key], dict):
            for sub_key, sub_value in value.items():
                if sub_key not in settings[key]:
                    settings[key][sub_key] = sub_value
                    added.append(f"{key}.{sub_key}")

# permissions.deny is appended, not replaced (issue #2606).
# PRE_LEDGER_DEFAULTS is frozen history: the 19 entries that shipped before
# the ledger. It is not a second copy of the template. New template entries
# stay out of this list so an upgrade can still offer them once.
PRE_LEDGER_DEFAULTS = [
    "Read(**/node_modules/**)",
    "Glob(**/node_modules/**)",
    "Grep(**/node_modules/**)",
    "Read(**/.git/objects/**)",
    "Glob(**/.git/objects/**)",
    "Read(**/dist/**)",
    "Glob(**/dist/**)",
    "Read(**/build/**)",
    "Glob(**/build/**)",
    "Read(**/.venv/**)",
    "Glob(**/.venv/**)",
    "Read(**/__pycache__/**)",
    "Glob(**/__pycache__/**)",
    "Read(**/.tox/**)",
    "Read(**/.mypy_cache/**)",
    "Read(**/.pytest_cache/**)",
    "Read(**/.ruff_cache/**)",
    "Read(**/.next/**)",
    "Glob(**/.next/**)",
]
LEDGER_NAME = ".config-seeded-permissions.json"

def deny_strings(value):
    if not isinstance(value, list):
        return []
    return [entry for entry in value if isinstance(entry, str)]

def load_ledger(path):
    if not os.path.isfile(path):
        return None
    try:
        with open(path) as f:
            data = json.load(f)
    except (json.JSONDecodeError, UnicodeDecodeError, OSError) as e:
        print(f"  WARNING: {path} could not be read as a deny ledger ({e}); initializing the deny ledger from the original defaults and the current deny array")
        return None
    if (
        not isinstance(data, dict)
        or not isinstance(data.get("deny"), list)
        or not all(isinstance(entry, str) for entry in data["deny"])
    ):
        print(f"  WARNING: {path} is not a deny ledger; initializing from the original defaults and the current deny array")
        return None
    return data["deny"]

def extend_unique(dest, items):
    for item in items:
        if item not in dest:
            dest.append(item)

template_perms = template.get("permissions")
template_deny = deny_strings(template_perms.get("deny")) if isinstance(template_perms, dict) else []
deny_added = 0
update_ledger = False
offered = []

if template_deny:
    perms = settings.get("permissions")
    if not isinstance(perms, dict):
        print("  WARNING: permissions is not an object; leaving permissions.deny unchanged")
    else:
        deny = perms.get("deny", None)
        if not isinstance(deny, list):
            if deny is not None or "deny" in perms:
                print("  WARNING: permissions.deny is not an array; leaving it unchanged")
            else:
                print("  WARNING: permissions.deny is absent after seeding; leaving it unchanged")
        else:
            settings_dir = os.path.dirname(settings_path) or "."
            ledger_path = os.path.join(settings_dir, LEDGER_NAME)
            ledger = load_ledger(ledger_path)
            if ledger is None:
                offered = list(PRE_LEDGER_DEFAULTS)
                extend_unique(offered, deny_strings(deny))
            else:
                offered = list(ledger)
            present = set(deny_strings(deny))
            new_entries = [entry for entry in template_deny if entry not in offered and entry not in present]
            if new_entries:
                negation_at = next((i for i, entry in enumerate(deny) if isinstance(entry, str) and "(!" in entry), None)
                if negation_at is None:
                    deny.extend(new_entries)
                else:
                    perms["deny"] = deny[:negation_at] + new_entries + deny[negation_at:]
                deny_added = len(new_entries)
            extend_unique(offered, template_deny)
            update_ledger = True

# Ensure hooks key exists (setup-skills-worktree.sh expects it)
if "hooks" not in settings:
    settings["hooks"] = {}

def write_atomic(path, obj):
    # os.replace replaces a symlink with a regular file. Write the target so a
    # symlinked settings.json stays a symlink to the managed config.
    target = os.path.realpath(path) if os.path.islink(path) else path
    directory = os.path.dirname(target) or "."
    fd, tmp_path = tempfile.mkstemp(dir=directory, suffix=".tmp")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(obj, f, indent=2)
            f.write("\n")
        os.replace(tmp_path, target)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise

# Write atomically. The ledger is written only after settings.json is in place.
settings_dir = os.path.dirname(settings_path) or "."
ledger_path = os.path.join(settings_dir, LEDGER_NAME)
write_atomic(settings_path, settings)
if update_ledger:
    try:
        write_atomic(ledger_path, {"deny": offered})
    except BaseException as e:
        print(f"  FAIL: could not write deny ledger {ledger_path}: {e}", file=sys.stderr)
        sys.exit(1)

if added:
    print(f"  Seeded {len(added)} missing key(s): {', '.join(added)}")
if deny_added:
    noun = "entry" if deny_added == 1 else "entries"
    print(f"  Added {deny_added} deny {noun}")
if not added and not deny_added:
    print("  All settings already present — no changes needed")
PYTHON_MERGE
then
  step_fail "Merge settings" "Python merge script failed"
  exit 1
fi

step_pass "Merge settings"

# ---------------------------------------------------------------------------
# Step 3: Ensure hook scripts are executable
# ---------------------------------------------------------------------------
echo "Step 3: Verifying hook permissions..."

hooks_dir="$SCRIPT_DIR/.claude/hooks"
if [[ -d "$hooks_dir" ]]; then
  chmod +x "$hooks_dir"/*.sh "$hooks_dir"/*.py 2>/dev/null || true

  hook_check_errors=0
  for f in "$hooks_dir"/*.sh "$hooks_dir"/*.py; do
    [[ -f "$f" ]] || continue
    if [[ ! -x "$f" ]]; then
      echo "  ERROR: Could not make executable: $f" >&2
      hook_check_errors=$((hook_check_errors + 1))
    fi
  done

  if [[ $hook_check_errors -gt 0 ]]; then
    step_fail "Hook permissions" "$hook_check_errors hook(s) still not executable after chmod"
    exit 1
  fi
  step_pass "Hook permissions"
else
  step_fail "Hook permissions" "Hooks directory not found: $hooks_dir"
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 4: Set up skills worktree (also creates CLAUDE.md + rules symlinks)
# ---------------------------------------------------------------------------
echo "Step 4: Setting up skills worktree..."

SETUP_WORKTREE="$SCRIPT_DIR/setup-skills-worktree.sh"

if [[ ! -f "$SETUP_WORKTREE" ]]; then
  step_fail "Skills worktree" "Script not found: $SETUP_WORKTREE"
  exit 1
fi

if ! bash "$SETUP_WORKTREE"; then
  step_fail "Skills worktree" "setup-skills-worktree.sh exited with non-zero status"
  exit 1
fi

# Verify: skills worktree directory exists
if [[ ! -d "$SKILLS_WORKTREE/.claude/skills" ]]; then
  step_fail "Skills worktree" "Skills worktree directory not created at $SKILLS_WORKTREE"
  exit 1
fi

# Verify: all setup-managed skill entries are symlinks pointing into the skills
# worktree.  User-owned personal skills (target outside setup-managed dirs) are
# preserved by setup-skills-worktree.sh and skipped here — they don't count
# against the managed total and are not errors.
#
# Use "$CLAUDE_DIR/skills"/* (no trailing slash) to include all entries, not
# just directories — this catches file-type symlinks and dangling symlinks.
# Normalize symlink targets before the prefix check (mirrors the predicate in
# setup-skills-worktree.sh) so traversal paths cannot pass the worktree check.
skill_count=0
skill_errors=0
for entry in "$CLAUDE_DIR/skills"/*; do
  [[ -e "$entry" || -L "$entry" ]] || continue
  if [[ ! -L "$entry" ]]; then
    skill_count=$((skill_count + 1))
    echo "  ERROR: Not a symlink (copy?): $entry" >&2
    skill_errors=$((skill_errors + 1))
  else
    raw_resolved="$(readlink "$entry")"
    # Normalize to remove traversal sequences — prevents a crafted target like
    # "$SKILLS_WORKTREE/../../../etc" from passing the prefix check raw.
    if [[ "$raw_resolved" == /* ]]; then
      resolved="$(python3 -c "import os,sys; print(os.path.normpath(sys.argv[1]))" \
                 "$raw_resolved" 2>/dev/null)" || resolved=""
    else
      resolved="$(python3 -c "import os,sys; print(os.path.normpath(os.path.join(sys.argv[1],sys.argv[2])))" \
                 "$CLAUDE_DIR/skills" "$raw_resolved" 2>/dev/null)" || resolved=""
    fi
    if [[ -z "$resolved" ]]; then
      # Normalization failed (python3 absent or error) — treat as user-owned; preserve.
      echo "  INFO: User-owned skill symlink (normalization skipped): $(basename "$entry")"
    elif [[ "$resolved" == "$SKILLS_WORKTREE/.claude/skills/"* ]]; then
      skill_count=$((skill_count + 1))  # Correctly managed
    elif [[ "$resolved" == "$REPO_ROOT/.claude/skills/"* ]]; then
      # Legacy root-repo path — setup-skills-worktree.sh should have migrated it.
      skill_count=$((skill_count + 1))
      echo "  ERROR: Symlink targets legacy root-repo path (rerun setup): $entry -> $resolved" >&2
      skill_errors=$((skill_errors + 1))
    else
      # User-owned personal skill pointing outside setup-managed dirs.
      # setup-skills-worktree.sh preserves these; skip them in the managed count.
      echo "  INFO: User-owned skill symlink preserved: $(basename "$entry") -> $resolved"
    fi
  fi
done

if [[ $skill_count -eq 0 ]]; then
  step_fail "Skills worktree" "No skills found in $CLAUDE_DIR/skills/"
  exit 1
fi

if [[ $skill_errors -gt 0 ]]; then
  step_fail "Skills worktree" "$skill_errors skill(s) not correctly symlinked to worktree"
  exit 1
fi

step_pass "Skills worktree"

# ---------------------------------------------------------------------------
# Step 5: Verify CLAUDE.md symlink (through skills worktree)
# ---------------------------------------------------------------------------
echo "Step 5: Verifying CLAUDE.md symlink..."

# The skills worktree setup (step 4) creates this symlink.
# Verify it points to the worktree, not directly to the root repo.
CLAUDE_MD_LINK="$CLAUDE_DIR/CLAUDE.md"
CLAUDE_MD_EXPECTED="$SKILLS_WORKTREE/CLAUDE.md"

if [[ ! -L "$CLAUDE_MD_LINK" ]]; then
  # Worktree script didn't create it — create it now
  if [[ -f "$CLAUDE_MD_EXPECTED" ]]; then
    ln -sfn "$CLAUDE_MD_EXPECTED" "$CLAUDE_MD_LINK"
  else
    step_fail "Symlink CLAUDE.md" "Expected source not found: $CLAUDE_MD_EXPECTED"
    exit 1
  fi
fi

actual_target="$(readlink "$CLAUDE_MD_LINK")"
if [[ "$actual_target" == "$CLAUDE_MD_EXPECTED" ]]; then
  step_pass "Symlink CLAUDE.md"
elif [[ "$actual_target" == "$SCRIPT_DIR/CLAUDE.md" ]]; then
  # Points to root repo instead of worktree — fix it
  ln -sfn "$CLAUDE_MD_EXPECTED" "$CLAUDE_MD_LINK"
  step_pass "Symlink CLAUDE.md (migrated to worktree)"
else
  step_fail "Symlink CLAUDE.md" "Points to $actual_target, expected $CLAUDE_MD_EXPECTED"
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 6: Verify rules symlink (through skills worktree)
# ---------------------------------------------------------------------------
echo "Step 6: Verifying rules symlink..."

RULES_LINK="$CLAUDE_DIR/rules"
RULES_EXPECTED="$SKILLS_WORKTREE/.claude/rules"

if [[ ! -L "$RULES_LINK" ]]; then
  if [[ -d "$RULES_EXPECTED" ]]; then
    ln -sfn "$RULES_EXPECTED" "$RULES_LINK"
  else
    step_fail "Symlink rules" "Expected source not found: $RULES_EXPECTED"
    exit 1
  fi
fi

actual_target="$(readlink "$RULES_LINK")"
if [[ "$actual_target" == "$RULES_EXPECTED" ]]; then
  step_pass "Symlink rules"
elif [[ "$actual_target" == "$SCRIPT_DIR/.claude/rules" ]]; then
  ln -sfn "$RULES_EXPECTED" "$RULES_LINK"
  step_pass "Symlink rules (migrated to worktree)"
else
  step_fail "Symlink rules" "Points to $actual_target, expected $RULES_EXPECTED"
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 7: Verify hooks registered in settings.json
# ---------------------------------------------------------------------------
echo "Step 7: Verifying hook registration..."

# setup-skills-worktree.sh Step 6 should have registered all hooks.
# Verify that hook paths exist, are executable, and point to the skills worktree.
hook_verify_errors=0
while IFS=$'\t' read -r hook_kind hook_value; do
  [[ -z "$hook_kind" ]] && continue
  if [[ "$hook_kind" == "invalid" ]]; then
    echo "  ERROR: Hook has invalid command value: $hook_value" >&2
    hook_verify_errors=$((hook_verify_errors + 1))
  elif [[ ! -f "$hook_value" ]]; then
    echo "  ERROR: Hook not found: $hook_value" >&2
    hook_verify_errors=$((hook_verify_errors + 1))
  elif [[ ! -x "$hook_value" ]]; then
    echo "  ERROR: Hook not executable: $hook_value" >&2
    hook_verify_errors=$((hook_verify_errors + 1))
  fi
done < <(python3 - "$SETTINGS_DST" <<'PYTHON_HOOK_PATHS'
import json, shlex, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
hooks = data.get("hooks", {})
if not isinstance(hooks, dict):
    sys.exit(0)
# Emit one TAB-separated "kind<TAB>value" record per command-type hook:
#   path<TAB><argv0>    -> caller checks the executable exists and is runnable
#   invalid<TAB><repr>  -> malformed command value; caller counts a failure
# Verify the executable path (argv0), not the whole command string, so a hook
# registered with args ("foo.sh --check") is not misread as a bare path. A
# command-type hook whose command is missing, blank, non-string, or all
# whitespace is malformed and must FAIL verification — Step 7 verifies hook
# registrations, so silently skipping an unusable entry would report a false pass.
for event_entries in hooks.values():
    if not isinstance(event_entries, list):
        continue
    for group in event_entries:
        if not isinstance(group, dict):
            continue
        for hook in group.get("hooks", []):
            if not isinstance(hook, dict) or hook.get("type") != "command":
                continue
            cmd = hook.get("command", "")
            if not isinstance(cmd, str) or not cmd:
                print(f"invalid\t{cmd!r}")
                continue
            try:
                argv = shlex.split(cmd)
            except ValueError:
                argv = cmd.split()
            if argv:
                print(f"path\t{argv[0]}")
            else:
                print(f"invalid\t{cmd!r}")
PYTHON_HOOK_PATHS
)

if [[ $hook_verify_errors -gt 0 ]]; then
  step_fail "Hook registration" "$hook_verify_errors hook(s) missing or not executable in settings.json"
else
  step_pass "Hook registration"
fi

# Drift check: every hook listed in global-settings.json MUST be registered in
# ~/.claude/settings.json. Catches the failure mode from #145, where a hook is
# added to global-settings.json but not to setup-skills-worktree.sh's manifest,
# silently never reaching the user's deployed settings.
drift_rc=0
drift_output="$(python3 - "$SETTINGS_SRC" "$SETTINGS_DST" 2>&1 <<'PYTHON_DRIFT_CHECK'
import json, os, shlex, sys

def hook_keys(data):
    """Yield (event, matcher_or_empty, script_basename) for each hook entry.

    Normalizes the command via shlex so entries like "dirty-main-warn.sh --check"
    compare by basename of the executable token, not the full command string.
    """
    hooks = data.get("hooks", {})
    if not isinstance(hooks, dict):
        return
    for event, groups in hooks.items():
        if not isinstance(groups, list):
            continue
        for group in groups:
            if not isinstance(group, dict):
                continue
            matcher = group.get("matcher") or ""
            hook_list = group.get("hooks", [])
            if not isinstance(hook_list, list):
                continue
            for h in hook_list:
                if not isinstance(h, dict):
                    continue
                cmd = h.get("command", "")
                try:
                    argv = shlex.split(cmd) if isinstance(cmd, str) else []
                except ValueError:
                    argv = []
                script = os.path.basename(argv[0]) if argv else ""
                if script:
                    yield (event, matcher, script)

try:
    with open(sys.argv[1]) as f:
        template = json.load(f)
except (OSError, json.JSONDecodeError) as e:
    print(f"read-template-failed: {e}", file=sys.stderr)
    sys.exit(2)
try:
    with open(sys.argv[2]) as f:
        deployed = json.load(f)
except (OSError, json.JSONDecodeError) as e:
    print(f"read-deployed-failed: {e}", file=sys.stderr)
    sys.exit(2)

template_hooks = set(hook_keys(template))
deployed_hooks = set(hook_keys(deployed))
for missing in sorted(template_hooks - deployed_hooks):
    print(f"missing\t{missing[0]}\t{missing[1]}\t{missing[2]}")
PYTHON_DRIFT_CHECK
)" || drift_rc=$?

if [[ $drift_rc -ne 0 ]]; then
  echo "  Drift check script error (exit $drift_rc):" >&2
  [[ -n "$drift_output" ]] && echo "$drift_output" | sed 's/^/    /' >&2
  step_fail "Hook drift check" "drift-check script failed to read $SETTINGS_SRC or $SETTINGS_DST"
elif [[ -n "$drift_output" ]]; then
  echo "  Drift detected — global-settings.json lists hooks that are missing from $SETTINGS_DST:" >&2
  while IFS=$'\t' read -r tag event matcher script; do
    [[ "$tag" == "missing" ]] || continue
    matcher_display="${matcher:-(none)}"
    echo "    - $event / matcher=$matcher_display / $script" >&2
  done <<<"$drift_output"
  echo "  Fix: re-run setup-skills-worktree.sh — it reads global-settings.json directly and will register the missing hooks." >&2
  step_fail "Hook drift check" "global-settings.json has hooks not registered in $SETTINGS_DST"
else
  step_pass "Hook drift check"
fi

# ---------------------------------------------------------------------------
# Step 8: Install Git pre-commit hook (blocks commits on root/main)
# ---------------------------------------------------------------------------
echo "Step 8: Installing Git pre-commit hook..."

HOOK_SRC="$SCRIPT_DIR/.claude/git-hooks/pre-commit"

# Resolve the shared hooks dir via Git metadata so setup.sh works from the
# root checkout OR from a linked worktree (where `.git` is a file, not a
# directory). We deliberately use --git-common-dir, not --git-path hooks:
# in a worktree the latter points at the per-worktree hooks directory, and
# a pre-commit hook installed there would not block commits on `main` in
# the root checkout — the whole point of this hook.
GIT_COMMON_DIR="$(git -C "$SCRIPT_DIR" rev-parse --git-common-dir 2>/dev/null || true)"
if [[ -z "$GIT_COMMON_DIR" ]]; then
  step_fail "Git pre-commit hook" "Not inside a git repository: $SCRIPT_DIR"
  exit 1
fi
# --git-common-dir can return a relative path; resolve to absolute.
if [[ "$GIT_COMMON_DIR" != /* ]]; then
  GIT_COMMON_DIR="$SCRIPT_DIR/$GIT_COMMON_DIR"
fi
HOOKS_DIR="$GIT_COMMON_DIR/hooks"
HOOK_DST="$HOOKS_DIR/pre-commit"

if [[ ! -f "$HOOK_SRC" ]]; then
  step_fail "Git pre-commit hook" "Source hook not found: $HOOK_SRC"
  exit 1
fi

if [[ ! -d "$HOOKS_DIR" ]]; then
  step_fail "Git pre-commit hook" "Hooks directory missing: $HOOKS_DIR"
  exit 1
fi

if [[ ! -e "$HOOK_DST" ]]; then
  cp "$HOOK_SRC" "$HOOK_DST"
  chmod +x "$HOOK_DST"
  echo "  Installed pre-commit hook."
  step_pass "Git pre-commit hook"
elif cmp -s "$HOOK_SRC" "$HOOK_DST"; then
  chmod +x "$HOOK_DST"
  echo "  Pre-commit hook already installed — no changes."
  step_pass "Git pre-commit hook"
else
  echo "  WARNING: $HOOK_DST exists but differs from $HOOK_SRC." >&2
  echo "           Leaving user hook in place. Merge manually if you want our rule." >&2
  echo "           Inspect with: diff -u \"$HOOK_DST\" \"$HOOK_SRC\"" >&2
  step_pass "Git pre-commit hook (user customization preserved)"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo ""
echo "=============================="
echo "  setup.sh — Results"
echo "=============================="

all_passed=true
for i in "${!STEP_NAMES[@]}"; do
  result="${STEP_RESULTS[$i]}"
  name="${STEP_NAMES[$i]}"
  if [[ "$result" == "PASS" ]]; then
    echo "  [PASS] $name"
  else
    echo "  [FAIL] $name"
    all_passed=false
  fi
done

echo "=============================="

if $all_passed; then
  echo "All steps passed. Claude Code config is installed."
  echo ""
  echo "Verify with:"
  echo "  ls -la ~/.claude/CLAUDE.md"
  echo "  ls -la ~/.claude/rules"
  echo "  ls -la ~/.claude/skills/"
  echo "  grep 'path/to' ~/.claude/settings.json && echo 'ERROR: placeholders remain' || echo 'OK'"
  exit 0
else
  echo "Some steps failed. Review the errors above."
  exit 1
fi
