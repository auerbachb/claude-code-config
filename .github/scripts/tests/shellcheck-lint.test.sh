#!/usr/bin/env bash
# Unit tests for shellcheck-lint.sh (issue #2809)
#
# Auto-discovered by run-hook-tests.sh — no workflow edit needed.
#
# Part 1  baseline logic, hermetic: each case builds a throwaway git repo and
#         points the lint at it (SHELLCHECK_LINT_ROOT) with a stub shellcheck
#         that reports one finding per `# FAKE SC<code>` marker line. Covers a
#         new finding, a fixed finding (stale row, then --update shrinks it),
#         a baseline that grew against the base branch, --update refusing to
#         add, scope discovery and the version pin.
# Part 2  real ShellCheck, when the pinned version is already on PATH or in
#         the lint's download cache (no network in this test): an
#         unquoted-variable bug fails the gate. Skipped with a note otherwise;
#         the rule-lint CI job always runs the real binary against the repo.

set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)" || { echo "cannot resolve repo root" >&2; exit 1; }
LINT="${REPO_ROOT}/.github/scripts/shellcheck-lint.sh"
[ -f "$LINT" ] || { echo "FAIL — lint script not found at $LINT"; exit 1; }

TMP_ROOT="$(mktemp -d -t shellcheck-lint.XXXXXX)"
cleanup() { rm -rf "$TMP_ROOT"; return 0; }
trap cleanup EXIT

failures=0
case_num=0
ok()  { echo "ok   — $1"; }
bad() { echo "FAIL — $1"; failures=$((failures + 1)); }

PINNED="$(sed -n 's/^SHELLCHECK_VERSION="\(.*\)"$/\1/p' "$LINT")"
[ -n "$PINNED" ] || { echo "FAIL — cannot read SHELLCHECK_VERSION from $LINT"; exit 1; }

# --- stub shellcheck ----------------------------------------------------------
STUB_DIR="$TMP_ROOT/stub"
mkdir -p "$STUB_DIR"
STUB="$STUB_DIR/shellcheck"
cat > "$STUB" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then
  printf 'ShellCheck - stub\nversion: %s\n' "\${STUB_VERSION:-$PINNED}"
  exit 0
fi
while [ "\$#" -gt 0 ] && [ "\$1" != -- ]; do shift; done
shift
for f in "\$@"; do [ -f "\$f" ] || { echo "\$f: No such file" >&2; exit 2; }; done
{
  for f in "\$@"; do
    grep -n '# FAKE SC[0-9]*' "\$f" | sed 's/^\([0-9]*\):.*# FAKE SC\([0-9]*\).*/\1 \2/' |
      while read -r line code; do
        jq -cn --arg f "\$f" --argjson l "\$line" --argjson c "\$code" \
          '{file: \$f, line: \$l, column: 1, level: "warning", code: \$c, message: "stub finding"}'
      done
  done
} | jq -cs '{comments: .}'
rc=0
for f in "\$@"; do grep -q '# FAKE SC' "\$f" && rc=1; done
exit \$rc
STUB
chmod +x "$STUB"

# make_repo DIR — a git repo with three in-scope scripts and one out-of-scope.
make_repo() {
  local dir="$1"
  mkdir -p "$dir/.github/scripts" "$dir/.claude/hooks" "$dir/docs" "$dir/desk/bin"
  printf '#!/usr/bin/env bash\necho a # FAKE SC2086\necho b # FAKE SC2086\n' > "$dir/.github/scripts/a.sh"
  printf '#!/usr/bin/env bash\necho c # FAKE SC2034\n' > "$dir/.claude/hooks/b.sh"
  printf '#!/bin/bash\necho d\n' > "$dir/desk/bin/tool"
  printf 'print("x")  # FAKE SC9999\n' > "$dir/desk/bin/tool.py"
  printf '#!/usr/bin/env bash\necho out # FAKE SC1000\n' > "$dir/docs/out-of-scope.sh"
  printf '#!/usr/bin/env bash\necho s # FAKE SC2164\n' > "$dir/setup-x.sh"
  mkdir -p "$dir/setup-dir"
  printf '#!/usr/bin/env bash\necho n # FAKE SC1001\n' > "$dir/setup-dir/nested.sh"
  printf '#!/usr/bin/env bash\necho sp\n' > "$dir/.claude/hooks/with space.sh"
  git -C "$dir" init -q
  git -C "$dir" add -A
}

# run_lint DIR [args...] — sets OUT and RC. Base comparison is supplied by
# SHELLCHECK_LINT_BASE_FILE (default `none`), so no git remote is needed.
run_lint() {
  local dir="$1"; shift
  OUT=$(env -u GITHUB_BASE_REF -u GITHUB_STEP_SUMMARY \
    SHELLCHECK_BIN="$STUB" SHELLCHECK_LINT_ROOT="$dir" \
    SHELLCHECK_LINT_BASE_FILE="${BASE_FILE:-none}" SHELLCHECK_LINT_JOBS=2 \
    bash "$LINT" "$@" 2>&1) && RC=0 || RC=$?
}

check() { # NAME WANT_RC REGEX
  if [ "$RC" -ne "$2" ]; then
    bad "$1: expected exit $2, got $RC"; awk '{print "       " $0}' <<<"$OUT"; return
  fi
  if [ -n "$3" ] && ! grep -qE -- "$3" <<<"$OUT"; then
    bad "$1: output did not match /$3/"; awk '{print "       " $0}' <<<"$OUT"; return
  fi
  ok "$1"
}

new_case() { case_num=$((case_num + 1)); D="$TMP_ROOT/case$case_num"; make_repo "$D"; BASE_FILE=none; }

echo "=== Part 1: baseline logic (stub shellcheck) ==="

new_case
run_lint "$D" --update
check "--update seeds a missing baseline" 0 "Seeded .github/shellcheck-baseline.tsv: 4 finding"
if [ "$(grep -vc '^#' "$D/.github/shellcheck-baseline.tsv")" = 3 ] &&
   grep -qxF "$(printf '.github/scripts/a.sh\tSC2086\t2')" "$D/.github/shellcheck-baseline.tsv" &&
   grep -qxF "$(printf 'setup-x.sh\tSC2164\t1')" "$D/.github/shellcheck-baseline.tsv"; then
  ok "seeded rows are per file and code; root setup*.sh in scope; docs/, .py and setup-dir/ out"
else
  bad "seeded baseline content unexpected"; sed 's/^/       /' "$D/.github/shellcheck-baseline.tsv"
fi
git -C "$D" add -A
run_lint "$D"
check "a matching baseline passes and reports its size" 0 "Shellcheck baseline: 4 finding\(s\) in 3 row\(s\)\."
check "a file name with a space is scanned, not split" 0 "Scanned 5 file\(s\)"
cp "$D/.github/shellcheck-baseline.tsv" "$TMP_ROOT/base1.tsv"

# Test Plan 1: a new finding fails.
printf 'echo e # FAKE SC2086\n' >> "$D/.claude/hooks/b.sh"
run_lint "$D"
check "a new finding in an existing file fails" 1 "::error file=.claude/hooks/b.sh::SC2086: 1 finding\(s\), baseline allows 0"
check "the new finding is annotated with its line" 1 "::error file=.claude/hooks/b.sh,line=3,"

# --update must not absorb it.
run_lint "$D" --update
check "--update refuses to add a new finding" 1 "--update never adds findings"
if grep -qF "$(printf '.claude/hooks/b.sh\tSC2086')" "$D/.github/shellcheck-baseline.tsv"; then
  bad "--update wrote the new finding into the baseline"
else
  ok "--update left the new finding out of the baseline"
fi

# Test Plan 2: fixing a baselined finding passes once the baseline shrinks.
new_case
cp "$TMP_ROOT/base1.tsv" "$D/.github/shellcheck-baseline.tsv"; git -C "$D" add -A
printf '#!/usr/bin/env bash\necho a # FAKE SC2086\necho b\n' > "$D/.github/scripts/a.sh"
BASE_FILE="$TMP_ROOT/base1.tsv" run_lint "$D"
check "a fixed finding left in the baseline fails as stale" 1 "stale row .github/scripts/a.sh SC2086: baseline 2, now 1"
BASE_FILE="$TMP_ROOT/base1.tsv" run_lint "$D" --update
check "--update shrinks the stale row" 0 "Baseline: 4 -> 3 finding"
BASE_FILE="$TMP_ROOT/base1.tsv" run_lint "$D"
check "the fix passes with the shrunk baseline and reports the change" 0 "base: 4, change: -1"

# A deleted file's rows are stale too.
git -C "$D" rm -q -f .claude/hooks/b.sh
BASE_FILE="$TMP_ROOT/base1.tsv" run_lint "$D"
check "a deleted file's rows fail as stale" 1 "stale row .claude/hooks/b.sh SC2034"

# Test Plan 3: adding to the baseline fails against the base branch, even when
# the added row matches a real finding.
new_case
cp "$TMP_ROOT/base1.tsv" "$D/.github/shellcheck-baseline.tsv"
printf 'echo e # FAKE SC2086\n' >> "$D/.claude/hooks/b.sh"
printf '.claude/hooks/b.sh\tSC2086\t1\n' >> "$D/.github/shellcheck-baseline.tsv"
git -C "$D" add -A
BASE_FILE="$TMP_ROOT/base1.tsv" run_lint "$D"
check "an added baseline row fails the growth check" 1 "baseline grew: .claude/hooks/b.sh SC2086 was 0 on the base branch, now 1"

new_case
cp "$TMP_ROOT/base1.tsv" "$D/.github/shellcheck-baseline.tsv"
sed -i.bak 's/^\(\.github\/scripts\/a\.sh.SC2086.\)2$/\13/' "$D/.github/shellcheck-baseline.tsv"
printf 'echo z # FAKE SC2086\n' >> "$D/.github/scripts/a.sh"
git -C "$D" add -A
BASE_FILE="$TMP_ROOT/base1.tsv" run_lint "$D"
check "a raised count fails the growth check" 1 "baseline grew: .github/scripts/a.sh SC2086 was 2 on the base branch, now 3"

# Malformed rows and the version pin.
new_case
printf 'just-a-path\n' > "$D/.github/shellcheck-baseline.tsv"; git -C "$D" add -A
run_lint "$D"
check "a malformed baseline row fails" 1 "malformed baseline rows"

new_case
OUT=$(env -u GITHUB_BASE_REF STUB_VERSION=0.9.0 SHELLCHECK_BIN="$STUB" SHELLCHECK_LINT_ROOT="$D" \
  SHELLCHECK_LINT_BASE_FILE=none bash "$LINT" 2>&1) && RC=0 || RC=$?
check "a shellcheck that is not the pinned version is refused" 3 "pinned is $PINNED"

new_case
git -C "$D" rm -q -r --cached . >/dev/null
run_lint "$D"
check "empty discovery fails loudly" 3 "discovery found no shell files"

echo
echo "=== Part 2: real ShellCheck $PINNED ==="
REAL=""
if command -v shellcheck >/dev/null 2>&1 &&
   [ "$(shellcheck --version | awk '/^version:/ {print $2}')" = "$PINNED" ]; then
  REAL="$(command -v shellcheck)"
else
  c="${SHELLCHECK_LINT_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/claude-code-config/shellcheck}/shellcheck-v$PINNED/shellcheck"
  [ -x "$c" ] && REAL="$c"
fi
if [ -z "$REAL" ]; then
  echo "skip — pinned shellcheck $PINNED not installed or cached (no download in tests)"
else
  new_case
  rm -f "$D"/.github/scripts/a.sh "$D"/.claude/hooks/b.sh "$D"/setup-x.sh
  cp "$REPO_ROOT/.shellcheckrc" "$D/.shellcheckrc"
  printf '#!/usr/bin/env bash\nset -euo pipefail\ndir="${1:?}"\nrm -rf -- "$dir/cache"\n' > "$D/.github/scripts/clean.sh"
  git -C "$D" add -A
  OUT=$(env -u GITHUB_BASE_REF SHELLCHECK_BIN="$REAL" SHELLCHECK_LINT_ROOT="$D" SHELLCHECK_LINT_BASE_FILE=none \
    bash "$LINT" 2>&1) && RC=0 || RC=$?
  check "real: a clean script passes" 0 "PASS: shellcheck-lint"
  printf '#!/usr/bin/env bash\nset -euo pipefail\ndir="${1:?}"\nrm -rf -- $dir/cache\n' > "$D/.github/scripts/clean.sh"
  OUT=$(env -u GITHUB_BASE_REF SHELLCHECK_BIN="$REAL" SHELLCHECK_LINT_ROOT="$D" SHELLCHECK_LINT_BASE_FILE=none \
    bash "$LINT" 2>&1) && RC=0 || RC=$?
  check "real: an unquoted variable fails the gate (SC2086)" 1 "clean.sh::SC2086: 1 finding"
fi

echo
if [ "$failures" -gt 0 ]; then
  echo "FAIL: ${failures} shellcheck-lint test(s) failed"
  exit 1
fi
echo "PASS: all shellcheck-lint tests passed"
