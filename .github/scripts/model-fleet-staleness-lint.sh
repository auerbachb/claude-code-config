#!/usr/bin/env bash
# Model-fleet staleness warning (issue #2813).
#
# Warns when the `verified` date in `.claude/model-fleet.json` or
# `.claude/behaviour-tests/prices.json` is older than the agreed maximum age,
# so the next model generation bump does not depend on someone noticing it.
#
# Why a warning, not a failure:
#   A stale date is a maintenance task, not a defect in the PR that happens
#   to be open when the date ages out. Failing would block unrelated PRs
#   (the same fail-open reasoning as model-drift-lint.sh's deny-list). The
#   `::warning::` annotation shows on every PR's rule-lint check until the
#   files are re-verified against the provider's model list and price page.
#
# What still fails (exit 1):
#   A missing file, invalid JSON, or a `verified` value that is absent, not
#   an ISO date (YYYY-MM-DD), or in the future. Those are real defects.
#
# Re-verifying:
#   Check the ids at https://platform.claude.com/docs/en/about-claude/models/overview
#   and the prices at https://platform.claude.com/docs/en/about-claude/pricing,
#   update the files, and set `verified` to the day you checked.
#
# Settings (environment):
#   MODEL_FLEET_MAX_AGE_DAYS  Maximum age in days. Default 90.
#   MODEL_FLEET_TODAY         Override today's date (YYYY-MM-DD). Tests only.
#
# CI wiring:
#   Named *-lint.sh, so run-doc-lints.sh discovers it under the `rule-lint`
#   check with no workflow change.
#
# Companion: .github/scripts/tests/model-fleet-staleness-lint.test.sh
#
# Usage: bash .github/scripts/model-fleet-staleness-lint.sh   (from repo root)
# Exits 0 when the dates are valid (stale or not), 1 on a malformed file.

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: .github/scripts/model-fleet-staleness-lint.sh

  Warns when .claude/model-fleet.json or .claude/behaviour-tests/prices.json
  carries a `verified` date older than MODEL_FLEET_MAX_AGE_DAYS (default 90).
  Fails only on a missing file or a missing/malformed `verified` date.

  No options.  Run from the repo root.
EOF
}

while (( $# > 0 )); do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    *)
      echo "::error::model-fleet-staleness-lint.sh: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

MAX_AGE="${MODEL_FLEET_MAX_AGE_DAYS:-90}"
if ! [[ "$MAX_AGE" =~ ^[0-9]+$ ]]; then
  echo "::error::model-fleet-staleness-lint.sh: MODEL_FLEET_MAX_AGE_DAYS must be a whole number of days, got '${MAX_AGE}'" >&2
  exit 2
fi

MODEL_FLEET_MAX_AGE_DAYS="$MAX_AGE" python3 - \
  .claude/model-fleet.json \
  .claude/behaviour-tests/prices.json <<'PY'
import datetime
import json
import os
import sys

max_age = int(os.environ["MODEL_FLEET_MAX_AGE_DAYS"])
today_raw = os.environ.get("MODEL_FLEET_TODAY", "")
if today_raw:
    try:
        today = datetime.date.fromisoformat(today_raw)
    except ValueError:
        print("::error::MODEL_FLEET_TODAY is not an ISO date: %s" % today_raw)
        sys.exit(2)
else:
    today = datetime.datetime.now(datetime.timezone.utc).date()

errors = 0
stale = 0
for path in sys.argv[1:]:
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except FileNotFoundError:
        print("::error file=%s::file not found" % path)
        errors += 1
        continue
    except (OSError, json.JSONDecodeError) as exc:
        print("::error file=%s::cannot read JSON (%s)" % (path, exc))
        errors += 1
        continue
    raw = doc.get("verified") if isinstance(doc, dict) else None
    if not isinstance(raw, str) or not raw.strip():
        print("::error file=%s::no `verified` date" % path)
        errors += 1
        continue
    try:
        # strptime, not fromisoformat: fromisoformat also takes 20261215 and
        # week dates, and the files promise YYYY-MM-DD.
        verified = datetime.datetime.strptime(raw.strip(), "%Y-%m-%d").date()
    except ValueError:
        print("::error file=%s::`verified` is not an ISO date (YYYY-MM-DD): %s" % (path, raw))
        errors += 1
        continue
    age = (today - verified).days
    if age < 0:
        # A future date would otherwise silence the warning for months.
        print("::error file=%s::`verified` is in the future: %s" % (path, raw))
        errors += 1
        continue
    if age > max_age:
        print(
            "::warning file=%s::`verified` is %s, %d days old (limit %d). "
            "Re-check the model ids and prices against the provider's docs and update the file."
            % (path, raw, age, max_age)
        )
        stale += 1

if errors:
    print("model-fleet-staleness-lint: %d malformed file(s)" % errors)
    sys.exit(1)
if stale:
    print("model-fleet-staleness-lint: %d stale verification date(s) (warning only)" % stale)
else:
    print("model-fleet-staleness-lint: OK")
PY
