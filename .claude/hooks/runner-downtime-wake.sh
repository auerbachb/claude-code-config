#!/usr/bin/env bash
# SessionStart: clear only a recorded outage after this Mac actually wakes or reboots.
cat >/dev/null
[ -f "${HOME:-/nonexistent}/.claude/runner-downtime/receipt.json" ] || exit 0
hook_dir=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 0
"$hook_dir/../scripts/runner-downtime.py" wake || true
