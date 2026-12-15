#!/usr/bin/env bash
# Unit tests for model-fleet-staleness-lint.sh (issue #2813)
#
# Auto-discovered by run-hook-tests.sh — no workflow edit needed.
# Hermetic: each case builds a fixture tree with its own dated files.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
LINT="${REPO_ROOT}/.github/scripts/model-fleet-staleness-lint.sh"

TMP_ROOT=$(mktemp -d -t model-fleet-staleness-lint.XXXXXX)
trap 'rm -rf "$TMP_ROOT"' EXIT

failures=0
case_num=0

# make_fixture DIR FLEET_VERIFIED PRICES_VERIFIED
make_fixture() {
  local dir="$1" fleet_date="$2" prices_date="$3"
  mkdir -p "$dir/.claude/behaviour-tests"
  printf '{"verified": "%s", "top_tier": "m", "fleet": [{"id": "m"}]}\n' "$fleet_date" \
    > "$dir/.claude/model-fleet.json"
  printf '{"verified": "%s", "models": {"m": {"input_usd_per_mtok": 1, "output_usd_per_mtok": 1}}}\n' "$prices_date" \
    > "$dir/.claude/behaviour-tests/prices.json"
}

# expect NAME WANT_EXIT WANT_REGEX DIR [ENV...]
expect() {
  local name="$1" want_exit="$2" want_re="$3" dir="$4"
  shift 4
  case_num=$((case_num + 1))
  local out rc=0
  out=$(cd "$dir" && env MODEL_FLEET_TODAY=2026-12-15 "$@" bash "$LINT" 2>&1) || rc=$?
  if [[ "$rc" != "$want_exit" ]]; then
    echo "FAIL — $name: exit $rc, want $want_exit"
    printf '%s\n' "$out" | sed 's/^/    /'
    failures=$((failures + 1))
    return
  fi
  if ! grep -qE -- "$want_re" <<<"$out"; then
    echo "FAIL — $name: output does not match /$want_re/"
    printf '%s\n' "$out" | sed 's/^/    /'
    failures=$((failures + 1))
    return
  fi
  echo "ok   — $name"
}

d="$TMP_ROOT/fresh"; make_fixture "$d" 2026-12-15 2026-12-01
expect "fresh dates pass" 0 'model-fleet-staleness-lint: OK' "$d"

d="$TMP_ROOT/edge"; make_fixture "$d" 2026-09-16 2026-09-16
expect "exactly 90 days old is not stale" 0 'model-fleet-staleness-lint: OK' "$d"

d="$TMP_ROOT/stale-fleet"; make_fixture "$d" 2026-07-28 2026-12-01
expect "stale fleet date warns and exits 0" 0 '::warning file=\.claude/model-fleet\.json::.*140 days old' "$d"

d="$TMP_ROOT/stale-prices"; make_fixture "$d" 2026-12-15 2026-09-15
expect "stale price date warns" 0 '::warning file=\.claude/behaviour-tests/prices\.json' "$d"

d="$TMP_ROOT/custom-limit"; make_fixture "$d" 2026-12-01 2026-12-01
expect "a shorter limit makes a recent date stale" 0 '1 stale|2 stale' "$d" MODEL_FLEET_MAX_AGE_DAYS=7

d="$TMP_ROOT/bad-date"; make_fixture "$d" "last July" 2026-12-01
expect "malformed date fails" 1 'not an ISO date' "$d"

d="$TMP_ROOT/compact-date"; make_fixture "$d" 20261215 2026-12-01
expect "compact date form fails" 1 'not an ISO date' "$d"

d="$TMP_ROOT/future-date"; make_fixture "$d" 2027-03-01 2026-12-01
expect "future date fails" 1 'in the future' "$d"

d="$TMP_ROOT/no-date"; make_fixture "$d" "" 2026-12-01
expect "empty date fails" 1 'no `verified` date' "$d"

d="$TMP_ROOT/missing"; make_fixture "$d" 2026-12-15 2026-12-15
rm "$d/.claude/behaviour-tests/prices.json"
expect "missing file fails" 1 'file not found' "$d"

d="$TMP_ROOT/bad-limit"; make_fixture "$d" 2026-12-15 2026-12-15
expect "non-numeric limit is a usage error" 2 'whole number' "$d" MODEL_FLEET_MAX_AGE_DAYS=ninety

# The committed files must parse and carry ISO dates (staleness itself only warns).
case_num=$((case_num + 1))
if (cd "$REPO_ROOT" && bash "$LINT" >/dev/null 2>&1); then
  echo "ok   — committed files are well-formed"
else
  echo "FAIL — committed files are malformed"
  failures=$((failures + 1))
fi

echo ""
if (( failures > 0 )); then
  echo "FAIL: model-fleet-staleness-lint tests — ${failures} of ${case_num} failed"
  exit 1
fi
echo "OK: model-fleet-staleness-lint tests passed (${case_num} cases)"
