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
# The expected set is computed here, not copied:
#   - .env read denies are generated from TEMPLATE_SUFFIXES in
#     .claude/hooks/env-guard.py. An allow rule cannot carve an exception out
#     of a deny rule, so the template carve-out is built into the deny patterns
#     themselves with negated character classes: together they match every
#     `.env.<suffix>` except the template suffixes (case-insensitive). The lint
#     also checks that claim against sample names with Python's fnmatch.
#   - credential-file and git-clean entries are the fixed list below.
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


def both(c):
    return f"[{c.lower()}{c.upper()}]"


def env_suffix_patterns(words):
    """Glob suffixes that, together, match every .env.<s> where s is not a template word."""
    words = [w.lower() for w in words]
    firsts = sorted({w[0] for w in words})
    pats = ["", "[!" + "".join(c.lower() + c.upper() for c in firsts) + "]*"]
    for first in firsts:
        group = [w for w in words if w[0] == first]
        if len(group) != 1:
            # A shared first letter would need a deeper trie; fail loudly rather
            # than emit patterns that silently deny a template.
            print("safety-deny-lint: template suffixes share a first letter; extend the generator", file=sys.stderr)
            sys.exit(2)
        w = group[0]
        for i in range(1, len(w)):
            head = "".join(both(c) for c in w[:i])
            pats.append(head)                      # a proper prefix of the word
            pats.append(f"{head}[!{w[i].lower()}{w[i].upper()}]*")  # diverges at position i
        pats.append("".join(both(c) for c in w) + "?*")  # the word plus more
    return pats


def expected(words):
    env = [f"Read({ENV_PREFIX}.env)"] + [f"Read({ENV_PREFIX}.env.{p})" for p in env_suffix_patterns(words)]
    return env + CREDENTIAL_READS + GIT_CLEAN


def carve_out_errors(words):
    pats = [".env." + p for p in env_suffix_patterns(words)]
    hit = lambda name: any(fnmatch.fnmatchcase(name, p) for p in pats)
    errs = []
    allowed = [f".env.{w}" for w in words] + [f".env.{w.upper()}" for w in words] + [f".env.{w.capitalize()}" for w in words]
    denied = [".env.", ".env.local", ".env.production", ".env.production.local", ".env.test", ".env.e",
              ".env.ex", ".env.examples", ".env.example.local", ".env.exampl", ".env.s", ".env.sampler",
              ".env.t", ".env.templates", ".env.temp", ".env.dev", ".env.staging", ".env.Local", ".env.1"]
    for name in allowed:
        if hit(name):
            errs.append(f"template file {name} would be denied")
    for name in denied:
        if not hit(name):
            errs.append(f"secret file {name} would stay readable")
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
