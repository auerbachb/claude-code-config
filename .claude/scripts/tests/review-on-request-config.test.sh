#!/usr/bin/env bash
# catalog: tests — Issue #2258: CodeRabbit reviews a PR only when asked, and the top-level docs match that rule.
# Bash 3.2 compatible. No here-strings, no pipes into grep -q.
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
PASS=0
FAIL=0

if ! python3 -c 'import yaml' >/dev/null 2>&1; then
  printf 'FAIL — PyYAML is required to read .coderabbit.yaml (pip3 install --user pyyaml)\n' >&2
  exit 1
fi
ok() { PASS=$((PASS + 1)); printf 'ok   — %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL — %s\n' "$*" >&2; }

has_line() {
  # has_line <file> <fixed string>
  grep -F "$2" "$1" >/dev/null 2>&1
}

missing_line() {
  if has_line "$1" "$2"; then
    bad "$3"
  else
    ok "$3"
  fi
}

require_line() {
  if has_line "$1" "$2"; then
    ok "$3"
  else
    bad "$3"
  fi
}

PY_RC=0
PY_OUT="$(python3 - "$REPO_ROOT/.coderabbit.yaml" <<'PY'
import sys
import yaml

with open(sys.argv[1], "r") as handle:
    data = yaml.safe_load(handle)

reviews = data.get("reviews") if isinstance(data, dict) else None
if not isinstance(reviews, dict):
    sys.stdout.write("reviews=missing\n")
    sys.exit(0)

auto = reviews.get("auto_review")
if not isinstance(auto, dict):
    sys.stdout.write("auto_review=missing\n")
    sys.exit(0)

keys = ",".join(sorted(str(key) for key in auto))
enabled = auto.get("enabled")
if enabled is True:
    enabled_text = "true"
elif enabled is False:
    enabled_text = "false"
else:
    enabled_text = "other"

profile = reviews.get("profile")
paths = reviews.get("path_instructions")
path_count = len(paths) if isinstance(paths, list) else 0
sys.stdout.write("keys=%s\nenabled=%s\nprofile=%s\npaths=%s\n" % (keys, enabled_text, profile, path_count))
PY
)" || PY_RC=$?

if [ "$PY_RC" -ne 0 ]; then
  bad "coderabbit.yaml did not parse"
fi

KEYS_LINE="$(printf '%s\n' "$PY_OUT" | awk '/^keys=/{print; exit}')"
if [ "$KEYS_LINE" = "keys=enabled" ]; then
  ok "auto_review sets only enabled"
else
  bad "auto_review keys: ${KEYS_LINE:-missing}"
fi
case "$PY_OUT" in
  *"enabled=false"*) ok "auto_review.enabled is false" ;;
  *) bad "auto_review.enabled is not false" ;;
esac
case "$PY_OUT" in
  *"profile=assertive"*) ok "review profile stays assertive" ;;
  *) bad "review profile changed" ;;
esac
case "$PY_OUT" in
  *"paths=3"*) ok "path instructions are still three" ;;
  *) bad "path instructions changed" ;;
esac

require_line "$REPO_ROOT/README.md" ".claude/reference/review-request-timing.md" \
  "README points at the request-timing rule"
require_line "$REPO_ROOT/README.md" ".claude/reference/no-review-override.md" \
  "README points at the no-review override"
missing_line "$REPO_ROOT/README.md" "sticky chain" \
  "README no longer describes the sticky chain"
missing_line "$REPO_ROOT/README.md" "Greptile after BugBot timeout" \
  "README no longer sends Greptile after a BugBot timeout"

require_line "$REPO_ROOT/ARCHITECTURE.md" "reviews.auto_review.enabled: false" \
  "ARCHITECTURE records the CodeRabbit switch"
require_line "$REPO_ROOT/ARCHITECTURE.md" "One free request" \
  "ARCHITECTURE describes one free request per green HEAD"
missing_line "$REPO_ROOT/ARCHITECTURE.md" "CR auto-reviews on GitHub" \
  "ARCHITECTURE no longer says CodeRabbit auto-reviews a push"
missing_line "$REPO_ROOT/ARCHITECTURE.md" "auto-runs on every push" \
  "ARCHITECTURE no longer says BugBot auto-runs on every push"

require_line "$REPO_ROOT/.claude/reference/phase-decomposition.md" "no_reviewer" \
  "phase decomposition keeps a missing free verdict on the free path"
missing_line "$REPO_ROOT/.claude/reference/phase-decomposition.md" "Greptile trigger" \
  "phase decomposition no longer auto-triggers Greptile"
missing_line "$REPO_ROOT/.claude/reference/diagrams/review-merge-pipeline.md" "reviewer sticky chain" \
  "review diagram no longer titles the sticky chain"

printf '\nreview-on-request-config.test.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
