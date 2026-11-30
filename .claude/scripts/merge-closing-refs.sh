#!/usr/bin/env bash
# merge-closing-refs.sh — fail closed when merge text closes an issue that is
# not a native closingIssuesReferences link (issue #2482).
# catalog: merge-gate-sequencing — Refuse a merge when commit messages, the title, or the body close an issue that is not a native closing link
#
# USAGE
#   merge-closing-refs.sh --repo OWNER/REPO --pr N --head <40-hex SHA>
#   merge-closing-refs.sh --help
#
# Reads the PR title, body, closingIssuesReferences, and every commit message
# at that HEAD. Exit 0 prints a JSON report. Exit 1 is unverified-closing-reference
# (stderr names each owner/repo#N and its source). Exit 4 is indeterminate
# evidence. Exit 2 is usage.
#
# The ledger and admin-merge helpers call this before gh pr merge. A non-zero
# exit merges nothing.

set -euo pipefail
exec python3 "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/merge_closing_refs.py" "$@"
