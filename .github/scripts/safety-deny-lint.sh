#!/usr/bin/env bash
# Safety deny-rule lint (Issue #2803).
#
# global-settings.json ships a set of permissions.deny entries that exist for
# safety, not for context hygiene: reads of real .env files and home-directory
# credential files, and `git clean`. A deny rule is enforced by Claude Code in
# every permission mode, so these are the prohibitions that do not depend on the
# model having read .claude/rules/safety.md. This lint fails when any of them
# is missing from the template, so a cleanup of the (much longer) noise list
# cannot drop one by accident.
#
# The expected set is the fixed lists below. The .env names are literal: the
# template carve-out (TEMPLATE_SUFFIXES in .claude/hooks/env-guard.py) holds
# because no listed name can match a template, which this lint checks.
# Rationale and the enforcement table: .claude/reference/safety-enforcement.md.
#
# Usage:
#   bash .github/scripts/safety-deny-lint.sh            # check global-settings.json
#   bash .github/scripts/safety-deny-lint.sh --print    # print expected entries, one per line
#   bash .github/scripts/safety-deny-lint.sh --settings <file>   # check another settings file
#
# Exit codes: 0 pass, 1 missing entries or carve-out mismatch, 2 usage/IO error.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SAFETY_DENY_LINT_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"

MODE=check
SETTINGS="$REPO_ROOT/global-settings.json"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --print) MODE=print; shift ;;
    --settings)
      [[ $# -ge 2 ]] || { echo "safety-deny-lint: --settings needs a file" >&2; exit 2; }
      SETTINGS="$2"; shift 2 ;;
    -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
    *) echo "safety-deny-lint: unknown argument: $1" >&2; exit 2 ;;
  esac
done

exec python3 -I - "$MODE" "$REPO_ROOT/.claude/hooks/env-guard.py" "$SETTINGS" <<'PY'
import ast
import fnmatch
import json
import sys

mode, guard_path, settings_path = sys.argv[1], sys.argv[2], sys.argv[3]

# Fixed entries. Keep in step with .claude/reference/safety-enforcement.md.
CREDENTIAL_READS = [
    "Read(~/.ssh/**)",
    "Read(~/.aws/**)",
    "Read(~/.config/gh/**)",
    "Read(~/.netrc)",
    "Read(~/.git-credentials)",
    "Read(~/.npmrc)",
    "Read(~/.pypirc)",
    "Read(~/.docker/config.json)",
    "Read(~/.gnupg/**)",
    "Read(~/.config/gcloud/**)",
    "Read(~/.kube/config)",
]
GIT_CLEAN = [
    "Bash(git clean)",
    "Bash(git clean *)",
    "Bash(git -C * clean -*)",
    "Bash(git -c * clean -*)",
]
ENV_PREFIX = "//**/"


def template_suffixes(path):
    try:
        tree = ast.parse(open(path).read(), path)
    except OSError as e:
        print(f"safety-deny-lint: cannot read {path}: {e}", file=sys.stderr)
        sys.exit(2)
    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and any(
            isinstance(t, ast.Name) and t.id == "TEMPLATE_SUFFIXES" for t in node.targets
        ):
            value = node.value
            if isinstance(value, ast.Call) and value.args:
                value = value.args[0]
            return sorted(ast.literal_eval(value))
    print(f"safety-deny-lint: TEMPLATE_SUFFIXES not found in {path}", file=sys.stderr)
    sys.exit(2)


# Literal .env names only. Claude Code's path matcher does not honour negated
# bracket classes ([!x] and [^x] act as positive classes; checked live on
# 2.1.332), and an allow rule cannot carve an exception out of a deny, so a
# single `.env.*` deny would also block the templates. The long tail of other
# suffixes stays prose-only (.claude/reference/safety-enforcement.md).
ENV_NAMES = [
    ".env",
    ".env.local",
    ".env.*.local",
    ".env.development",
    ".env.dev",
    ".env.production",
    ".env.prod",
    ".env.staging",
    ".env.stage",
    ".env.test",
    ".env.ci",
    ".env.preview",
    ".env.keys",
    ".env.backup",
    ".env.bak",
]


def expected(words):
    return [f"Read({ENV_PREFIX}{n})" for n in ENV_NAMES] + CREDENTIAL_READS + GIT_CLEAN


def carve_out_errors(words):
    """No .env deny may match a template file, in any letter case."""
    errs = []
    templates = []
    for w in words:
        templates += [f".env.{w}", f".env.{w.upper()}", f".env.{w.capitalize()}"]
    for n in ENV_NAMES:
        for t in templates:
            if fnmatch.fnmatchcase(t, n):
                errs.append(f"deny pattern {n} would also block template {t}")
        if "[" in n or "?" in n:
            errs.append(f"deny pattern {n} uses a bracket class or ?, which Claude Code's matcher does not reliably honour")
    return errs


words = template_suffixes(guard_path)
want = expected(words)

if mode == "print":
    print("\n".join(want))
    sys.exit(0)

errors = carve_out_errors(words)
try:
    with open(settings_path) as f:
        deny = json.load(f).get("permissions", {}).get("deny", [])
except (OSError, ValueError) as e:
    print(f"safety-deny-lint: cannot read {settings_path}: {e}", file=sys.stderr)
    sys.exit(2)
present = set(deny if isinstance(deny, list) else [])
for entry in want:
    if entry not in present:
        errors.append(f"missing safety deny entry: {entry}")

if errors:
    for e in errors:
        print(f"::error file={settings_path}::{e}")
    print(f"safety-deny-lint: {len(errors)} error(s) found")
    sys.exit(1)
print(f"safety-deny-lint: OK ({len(want)} safety deny entries present)")
PY
