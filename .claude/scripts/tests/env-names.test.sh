#!/usr/bin/env bash
# Tests for .claude/scripts/env-names.sh (Issue #2803): names only, never values,
# catalog: tests — Tests for `env-names.sh` — names never values, and `--has` treats empty, quoted-empty and comment-only values as unset
# and --has treats empty, quoted-empty and comment-only values as unset.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
SCRIPT="$REPO_ROOT/.claude/scripts/env-names.sh"
TMP=$(mktemp -d -t env-names.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

failures=0
check() { # name want-exit
  local rc=0
  bash "$SCRIPT" "$TMP/.env" --has "$1" >"$TMP/out" 2>&1 || rc=$?
  if [[ "$rc" != "$2" ]]; then echo "FAIL — --has $1: exit $rc, want $2"; failures=$((failures + 1)); fi
  if grep -q 'SECRETVALUE' "$TMP/out"; then echo "FAIL — --has $1 printed a value"; failures=$((failures + 1)); fi
}

cat > "$TMP/.env" <<'ENV'
# comment line
export SET=SECRETVALUE
SPACED = SECRETVALUE
EMPTY=
COMMENT_ONLY= # pending setup
HASH_ONLY=#
DQ_EMPTY=""
SQ_EMPTY=''
DQ_HASH="SECRETVALUE # kept"
TRAILING=SECRETVALUE # note
INNER=SECRET#VALUE
not a pair
1BAD=x
ENV

out=$(bash "$SCRIPT" "$TMP/.env")
want=$'SET\nSPACED\nEMPTY\nCOMMENT_ONLY\nHASH_ONLY\nDQ_EMPTY\nSQ_EMPTY\nDQ_HASH\nTRAILING\nINNER'
if [[ "$out" != "$want" ]]; then echo "FAIL — listing: got $(tr '\n' ' ' <<<"$out")"; failures=$((failures + 1)); fi
grep -q SECRETVALUE <<<"$out" && { echo "FAIL — listing printed a value"; failures=$((failures + 1)); }

for n in SET SPACED DQ_HASH TRAILING INNER; do check "$n" 0; done
for n in EMPTY COMMENT_ONLY HASH_ONLY DQ_EMPTY SQ_EMPTY MISSING; do check "$n" 1; done

rc=0; bash "$SCRIPT" "$TMP/nope" >/dev/null 2>&1 || rc=$?
[[ "$rc" == 2 ]] || { echo "FAIL — missing file exit $rc, want 2"; failures=$((failures + 1)); }

if (( failures > 0 )); then echo "env-names tests: $failures failure(s)"; exit 1; fi
echo "OK: env-names tests passed"
