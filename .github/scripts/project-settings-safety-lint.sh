#!/usr/bin/env bash
# Project settings safety lint (issue #2804).
#
# The repo's own .claude/settings.json carries the minimum safety set so it
# travels with the repo into cloud sessions and fresh clones: the safety deny
# rules from issue #2803 and the two guard hooks. global-settings.json carries
# the same deny rules for laptops that ran setup.sh. This lint keeps the two
# from drifting and keeps the project file's shape intact.
#
# Checks:
#   1. .claude/settings.json is valid JSON and keeps its claudeMdExcludes entries.
#   2. Every permissions.deny entry in .claude/settings.json is also in
#      global-settings.json permissions.deny.
#   3. The project deny list holds every safety entry. The expected set comes
#      from `.github/scripts/safety-deny-lint.sh --print` (issue #2803's
#      canonical list) and the project list must equal it. Until that script
#      exists, the fallback treats every Bash(...) rule, .env-path rule and
#      home-directory (~/) rule in global-settings.json as a safety entry. The
#      other template entries (Read/Glob/Grep on node_modules, .venv, build
#      output ...) are context hygiene (issue #2606) and stay template-only.
#   4. .claude/settings.json registers env-guard.py and config-protection.py as
#      PreToolUse hooks through "$CLAUDE_PROJECT_DIR" with --project-scope,
#      and both scripts exist and are executable. Each guard's matcher equals
#      its matcher in global-settings.json, so both scopes guard the same tools.
#
# Reference: .claude/reference/settings-load-scopes.md
# CI wiring: auto-discovered by .github/scripts/run-doc-lints.sh.
# Exit 0 on pass, 1 on any failure.

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

CANONICAL=""
CANONICAL_OK=0
if [[ -f .github/scripts/safety-deny-lint.sh ]]; then
  if CANONICAL=$(bash .github/scripts/safety-deny-lint.sh --print); then
    CANONICAL_OK=1
  else
    echo "::error file=.github/scripts/safety-deny-lint.sh::--print failed"
    exit 1
  fi
fi
export CANONICAL CANONICAL_OK

python3 - <<'PY'
import json
import os
import re
import sys

errors = []

def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except Exception as exc:  # report, never crash silently
        errors.append(f"{path}: cannot parse JSON ({exc})")
        return None
    if not isinstance(data, dict):
        errors.append(f"{path}: top level is not a JSON object")
        return None
    return data

project = load(".claude/settings.json")
template = load("global-settings.json")

if project is not None and template is not None:
    excludes = project.get("claudeMdExcludes") or []
    for entry in ("**/skills-worktree/CLAUDE.md", "**/skills-worktree/.claude/rules/**"):
        if entry not in excludes:
            errors.append(f".claude/settings.json: claudeMdExcludes lost {entry!r}")

    project_deny = (project.get("permissions") or {}).get("deny") or []
    template_deny = (template.get("permissions") or {}).get("deny") or []
    if not project_deny:
        errors.append(".claude/settings.json: permissions.deny is empty")

    for entry in project_deny:
        if entry not in template_deny:
            errors.append(
                f"deny entry {entry!r} is in .claude/settings.json but not in global-settings.json"
            )

    if os.environ.get("CANONICAL_OK") == "1":
        source = "safety-deny-lint.sh --print"
        expected = [l.strip() for l in os.environ.get("CANONICAL", "").splitlines() if l.strip()]
        if not expected:
            errors.append("safety-deny-lint.sh --print returned no entries")
        for entry in project_deny:
            if entry not in expected:
                errors.append(f"deny entry {entry!r} in .claude/settings.json is not in {source}")
    else:
        source = "global-settings.json"
        safety_re = re.compile(r"^Bash\(|\(~/|(?:^|[(/])\.env(?:\)|\.)")
        expected = [e for e in template_deny if safety_re.search(e)]
    for entry in expected:
        if entry not in project_deny:
            errors.append(f"safety deny entry {entry!r} from {source} is missing from .claude/settings.json")

    commands = []
    for group in ((project.get("hooks") or {}).get("PreToolUse") or []):
        for handler in group.get("hooks") or []:
            commands.append(str(handler.get("command", "")))

    def matchers(settings, guard):
        found = []
        for group in ((settings.get("hooks") or {}).get("PreToolUse") or []):
            for handler in group.get("hooks") or []:
                if str(handler.get("command", "")).split(" --")[0].endswith(f"/.claude/hooks/{guard}"):
                    found.append(group.get("matcher", ""))
        return found

    for guard in ("env-guard.py", "config-protection.py"):
        want = f'"$CLAUDE_PROJECT_DIR"/.claude/hooks/{guard} --project-scope'
        if want not in commands:
            errors.append(f".claude/settings.json: PreToolUse does not register {want!r}")
        if sorted(matchers(project, guard)) != sorted(matchers(template, guard)):
            errors.append(
                f"{guard}: matcher in .claude/settings.json {matchers(project, guard)} "
                f"differs from global-settings.json {matchers(template, guard)}"
            )
        path = f".claude/hooks/{guard}"
        if not (os.path.isfile(path) and os.access(path, os.X_OK)):
            errors.append(f"{path}: missing or not executable")

if errors:
    for err in errors:
        print(f"::error file=.claude/settings.json::{err}")
    print(f"project-settings-safety-lint: {len(errors)} error(s) found")
    sys.exit(1)
print("project-settings-safety-lint: OK")
PY
