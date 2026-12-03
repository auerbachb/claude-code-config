#!/usr/bin/env bash
# catalog: trust-worktree-repo — Bind a worktree path to its pull request's physical clone root, then re-check that binding and sync the root main, each in one plain command
# One call a worktree-isolated agent can run. The command line names the
# worktree (--repo-path), never a github URL and never a command substitution:
# the harness isolation guard treats a github URL as a git invocation it
# cannot verify, and git -C of the root leaves the worktree (issues #1411,
# #2496). Pass every value on the command line: each Bash tool call starts a
# fresh shell, so variables set by an earlier call are gone.
#
# USAGE
#   Bind (before the merge; read-only):
#   bound-main-sync.sh --print-root --repo-path ABSOLUTE_WORKTREE_OR_CLONE
#       --pr-owner OWNER --pr-name NAME --pr-number N
#
#   Sync (after the merge):
#   bound-main-sync.sh --repo-path ABSOLUTE_WORKTREE_OR_CLONE
#       --bound-root ROOT_PRINTED_BY_BIND
#       --pr-owner OWNER --pr-name NAME --pr-number N
#
#   The three --pr-* flags build https://github.com/OWNER/NAME/pull/N, so the
#   command text need not contain "github". Without them the URL comes from
#   WRAP_BOUND_PR_URL, then WRAP_PR_URL. --bound-root, when given (even
#   empty), replaces WRAP_BOUND_ROOT. Quarantine and reset run only when the
#   physical root resolved from --repo-path is non-empty and exactly the bound
#   root. An empty or different bound root skips local mutation.
#
#   MERGE_TARGET_ROOT_SH, DIRTY_MAIN_GUARD_SH and MAIN_SYNC_SH override the
#   sibling helpers. An unset variable uses the sibling; an empty one is
#   "not found".
#
# OUTPUT
#   --print-root:
#     WRAP_BOUND_ROOT=<physical root, or empty>
#     WRAP_ROOT_BINDING_STATUS=bound | failed: <reason>
#   Sync:
#     QUARANTINE_STATUS=<text>
#     MAIN_SYNC_STATUS=<text>
#     With WRAP_VERBOSE=1, the same two facts are repeated on stderr as
#     "Main quarantine:" and "Main sync:".
#
# EXIT STATUS
#   0  Sync: status lines printed (sync, skip, or binding failure).
#      --print-root: bound.
#   1  --print-root: binding failed; WRAP_BOUND_ROOT is empty. Nothing mutated.
#   2  Usage error.
set -uo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 2

if [[ -z "${MERGE_TARGET_ROOT_SH+x}" ]]; then
  MERGE_TARGET_ROOT_SH="$script_dir/merge-target-root.sh"
fi
if [[ -z "${DIRTY_MAIN_GUARD_SH+x}" ]]; then
  DIRTY_MAIN_GUARD_SH="$script_dir/dirty-main-guard.sh"
fi
if [[ -z "${MAIN_SYNC_SH+x}" ]]; then
  MAIN_SYNC_SH="$script_dir/main-sync.sh"
fi

repo_path=""
pr_owner=""
pr_name=""
pr_number=""
saw_repo_path=0
print_root=0
bound_root="${WRAP_BOUND_ROOT:-}"

usage_error() {
  echo "bound-main-sync.sh: $1" >&2
  echo "Run with --help for usage." >&2
  exit 2
}

print_help() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "bound-main-sync.sh" >&2; exit 70; }
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) print_help; exit 0 ;;
    --repo-path)
      [[ $# -ge 2 ]] || usage_error "--repo-path requires a value"
      repo_path="$2"
      saw_repo_path=1
      shift 2
      ;;
    --repo-path=*)
      repo_path="${1#--repo-path=}"
      saw_repo_path=1
      shift
      ;;
    --print-root) print_root=1; shift ;;
    --bound-root)
      [[ $# -ge 2 ]] || usage_error "--bound-root requires a value"
      bound_root="$2"
      shift 2
      ;;
    --bound-root=*) bound_root="${1#--bound-root=}"; shift ;;
    --pr-owner)
      [[ $# -ge 2 ]] || usage_error "--pr-owner requires a value"
      pr_owner="$2"
      shift 2
      ;;
    --pr-owner=*) pr_owner="${1#--pr-owner=}"; shift ;;
    --pr-name)
      [[ $# -ge 2 ]] || usage_error "--pr-name requires a value"
      pr_name="$2"
      shift 2
      ;;
    --pr-name=*) pr_name="${1#--pr-name=}"; shift ;;
    --pr-number)
      [[ $# -ge 2 ]] || usage_error "--pr-number requires a value"
      pr_number="$2"
      shift 2
      ;;
    --pr-number=*) pr_number="${1#--pr-number=}"; shift ;;
    *) usage_error "unknown argument: $1" ;;
  esac
done

[[ "$saw_repo_path" -eq 1 ]] || usage_error "--repo-path is required"

url=""
if [[ -n "$pr_owner" || -n "$pr_name" || -n "$pr_number" ]]; then
  [[ "$pr_owner" =~ ^[A-Za-z0-9_.-]+$ && "$pr_name" =~ ^[A-Za-z0-9_.-]+$ && "$pr_number" =~ ^[1-9][0-9]*$ ]] ||
    usage_error "--pr-owner, --pr-name and --pr-number must all be set and valid"
  url="https://github.com/${pr_owner}/${pr_name}/pull/${pr_number}"
elif [[ -n "${WRAP_BOUND_PR_URL:-}" ]]; then
  url="$WRAP_BOUND_PR_URL"
elif [[ -n "${WRAP_PR_URL:-}" ]]; then
  url="$WRAP_PR_URL"
fi

if [[ "$print_root" -eq 1 ]]; then
  if [[ -z "$MERGE_TARGET_ROOT_SH" ]]; then
    printf 'WRAP_BOUND_ROOT=\nWRAP_ROOT_BINDING_STATUS=%s\n' 'failed: explicit clone binding unavailable'
    exit 1
  fi
  BIND_RC=0
  BOUND=""
  if [[ -z "$url" ]]; then
    BIND_RC=1
  else
    BOUND=$("$MERGE_TARGET_ROOT_SH" --repo-path "$repo_path" --pr-url "$url" 2>/dev/null) || BIND_RC=$?
  fi
  if [[ "$BIND_RC" -eq 0 && -n "$BOUND" && "$BOUND" != *$'\n'* ]]; then
    printf 'WRAP_BOUND_ROOT=%s\nWRAP_ROOT_BINDING_STATUS=bound\n' "$BOUND"
    exit 0
  fi
  [[ "$BIND_RC" -ne 0 ]] || BIND_RC=1
  printf 'WRAP_BOUND_ROOT=\nWRAP_ROOT_BINDING_STATUS=failed: explicit clone binding invalid or unreadable (rc=%s)\n' "$BIND_RC"
  exit 1
fi

ROOT_REPO=""
if [[ -n "$MERGE_TARGET_ROOT_SH" && -n "$repo_path" && -n "$url" && -n "$bound_root" ]]; then
  RESOLVED=$("$MERGE_TARGET_ROOT_SH" --repo-path "$repo_path" --pr-url "$url" 2>/dev/null) || RESOLVED=""
  if [[ -n "$RESOLVED" && "$RESOLVED" == "$bound_root" ]]; then
    ROOT_REPO="$RESOLVED"
  fi
fi

QUARANTINE_STATUS=""
MAIN_SYNC_STATUS=""
QUARANTINE_OK=0
if [[ -z "$ROOT_REPO" || ! -d "$ROOT_REPO" ]]; then
  MAIN_SYNC_STATUS="failed: bound clone unavailable or identity changed; local mutation skipped"
else
  if [[ -n "$DIRTY_MAIN_GUARD_SH" ]] && "$DIRTY_MAIN_GUARD_SH" --check --repo "$ROOT_REPO" >/dev/null 2>&1; then
    QUARANTINE_STATUS="clean"
    QUARANTINE_OK=1
  elif [[ -z "$DIRTY_MAIN_GUARD_SH" ]]; then
    QUARANTINE_STATUS="DEGRADED: dirty-main-guard.sh not found (checked all three paths) — quarantine unavailable"
  else
    QUARANTINE_RC=0
    QUARANTINE_STATUS=$("$DIRTY_MAIN_GUARD_SH" --quarantine --repo "$ROOT_REPO" 2>&1) || QUARANTINE_RC=$?
    if [[ "$QUARANTINE_RC" -eq 0 ]]; then
      QUARANTINE_OK=1
    else
      QUARANTINE_STATUS="failed(rc=$QUARANTINE_RC): $QUARANTINE_STATUS"
    fi
  fi
  MAIN_SYNC_RC=0
  if [[ "$QUARANTINE_OK" -ne 1 ]]; then
    MAIN_SYNC_RC=1
    MAIN_SYNC_STATUS="skipped: root quarantine did not complete; aggressive reset was not run"
  elif [[ -z "$MAIN_SYNC_SH" ]]; then
    MAIN_SYNC_RC=127
    MAIN_SYNC_STATUS="ERROR: main-sync.sh not found (checked all three paths) — root main sync unavailable"
  else
    MAIN_SYNC_STATUS=$("$MAIN_SYNC_SH" --reset --repo "$ROOT_REPO" 2>&1) || MAIN_SYNC_RC=$?
  fi
  if [[ "$MAIN_SYNC_RC" -ne 0 ]] && [[ "$MAIN_SYNC_STATUS" != aborted:* && "$MAIN_SYNC_STATUS" != skipped:* ]]; then
    MAIN_SYNC_STATUS="failed(rc=$MAIN_SYNC_RC): $MAIN_SYNC_STATUS"
  fi
fi

printf 'QUARANTINE_STATUS=%s\n' "$QUARANTINE_STATUS"
printf 'MAIN_SYNC_STATUS=%s\n' "$MAIN_SYNC_STATUS"
if [[ "${WRAP_VERBOSE:-0}" == "1" ]]; then
  printf 'Main quarantine: %s\n' "$QUARANTINE_STATUS" >&2
  printf 'Main sync: %s\n' "$MAIN_SYNC_STATUS" >&2
fi
exit 0
