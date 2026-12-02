#!/usr/bin/env bash
# dev-server-sweep.sh — stop a stray throwaway test database whose owner is gone (issue #2278).
# catalog: utilities — Stop a stray throwaway Postgres only when its data directory is a Claude test database, it has no clients, and its owner is gone. --session stops only that session, and still only when that owner is gone
#
# Never stops a Homebrew, system, or any other server outside a Claude
# scratchpad (/tmp/claude-<uid>/.../scratchpad or ~/.claude/scratch) or an
# agent worktree (.claude/worktrees). A server under those roots is still
# left alone unless it is clearly one of these test databases.
#
# Usage:
#   dev-server-sweep.sh --stop [--json] [--session ID]
#   dev-server-sweep.sh --report [--json] [--older-than SECONDS]
#   dev-server-sweep.sh --classify
#
# --stop without --session stops only ownerless test databases with no
# clients. --stop --session ID stops that session's own idle test databases
# only when their owner is already gone. A live wrapper or an unknown owner
# stays up. It does not touch any other session.
# --report and --classify never stop anything. Process-list failure stops
# nothing and exits 0. Exit 2 is a usage error.
#
# DEV_SERVER_SWEEP_PROCESSES_JSON replaces the process list (tests).
# THROWAWAY_PG_CTL overrides pg_ctl. THROWAWAY_PG_REGISTRY overrides the registry.

set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$DIR/lib/dev_server_sweep.py" "$@"
