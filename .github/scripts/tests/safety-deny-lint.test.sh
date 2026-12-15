#!/usr/bin/env bash
# Unit tests for safety-deny-lint.sh (Issue #2803)
#
#   (a) the real global-settings.json passes
#   (b) removing any one safety entry fails and names it
#   (c) a template suffix the generator cannot cover fails loudly
#   (d) --print lists the same set the check enforces

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
LINT="${REPO_ROOT}/.github/scripts/safety-deny-lint.sh"

TMP_ROOT=$(mktemp -d -t safety-deny-lint.XXXXXX)
trap 'rm -rf "$TMP_ROOT"' EXIT

failures=0
ok() { echo "ok   — $1"; }
fail() { echo "FAIL — $1"; failures=$((failures + 1)); }

# (a) real repo passes
if out=$(bash "$LINT" 2>&1); then ok "real global-settings.json passes"; else fail "real global-settings.json: $out"; fi

# (b) each entry removed in turn fails, naming the entry
mapfile -t entries < <(bash "$LINT" --print)
(( ${#entries[@]} > 0 )) || fail "--print listed nothing"
for entry in "${entries[@]}"; do
  fixture="$TMP_ROOT/settings.json"
  python3 -I - "$REPO_ROOT/global-settings.json" "$fixture" "$entry" <<'PY'
import json, sys
src, dst, entry = sys.argv[1:4]
d = json.load(open(src))
d["permissions"]["deny"] = [e for e in d["permissions"]["deny"] if e != entry]
json.dump(d, open(dst, "w"))
PY
  if out=$(bash "$LINT" --settings "$fixture" 2>&1); then
    fail "removing '$entry' still passed"
  elif ! grep -qF "missing safety deny entry: $entry" <<< "$out"; then
    fail "removing '$entry' failed without naming it: $out"
  fi
done
(( failures == 0 )) && ok "removing any one of ${#entries[@]} entries fails and names it"

# (c) a suffix list the generator cannot express exits 2
fake="$TMP_ROOT/root"
mkdir -p "$fake/.claude/hooks"
printf "TEMPLATE_SUFFIXES = frozenset({'example', 'extra'})\n" > "$fake/.claude/hooks/env-guard.py"
rc=0
SAFETY_DENY_LINT_ROOT="$fake" bash "$LINT" --print >/dev/null 2>&1 || rc=$?
if (( rc == 2 )); then ok "shared first letter in TEMPLATE_SUFFIXES exits 2"; else fail "shared first letter exited $rc, want 2"; fi

# (d) --print and check agree: a settings file holding only the printed set passes
only="$TMP_ROOT/only.json"
bash "$LINT" --print | python3 -I -c 'import json,sys; json.dump({"permissions":{"deny":sys.stdin.read().split("\n")[:-1]}}, open(sys.argv[1],"w"))' "$only"
if out=$(bash "$LINT" --settings "$only" 2>&1); then ok "--print set satisfies the check"; else fail "--print set fails the check: $out"; fi

if (( failures > 0 )); then
  echo "safety-deny-lint tests: ${failures} failure(s)"
  exit 1
fi
echo "OK: safety-deny-lint tests passed"
