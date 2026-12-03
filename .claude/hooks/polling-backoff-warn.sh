#!/bin/bash
# PostToolUse hook: warn when polling keeps reporting an unchanged PR digest.
#
# The scheduling rule owns the behavior; this hook is a non-blocking safety net
# for compaction drift. It only inspects Bash calls that look like polling work
# or poll-lifecycle writes. It cannot see commands inside a Monitor. It
# injects additionalContext when the PR state has
# stayed stable long enough to require backoff or pause.
# Backoff thresholds and formula: .claude/rules/scheduling-reliability.md §Stable-State Backoff

input=$(cat)

emit_context() {
  local message="$1"
  jq -n --arg message "$message" '{
    hookSpecificOutput: {
      hookEventName: "PostToolUse",
      additionalContext: $message
    }
  }'
}

json_field() {
  local field="$1"
  printf '%s' "$input" | jq -r "$field // empty" 2>/dev/null
}

command=$(json_field '.tool_input.command')

[[ -n "$command" ]] || exit 0

case "$command" in
  *CronUpdate*|*CronDelete*|*CronCreate*)
    exit 0
    ;;
esac

is_polling_command=0
if [[ "$command" == *"gh pr view"* ]]; then
  is_polling_command=1
elif [[ "$command" == *"gh api"* ]] && [[ "$command" == *"/pulls/"* || "$command" == *"/check-runs"* ]]; then
  is_polling_command=1
elif [[ "$command" == *"session-state.sh"* && "$command" == *"--set"* ]]; then
  if [[ "$command" == *".digest"* || "$command" == *".digest_streak"* || \
        "$command" == *".blocker"* || "$command" == *".blocker_kind"* || \
        "$command" == *".last_cron_action"* || "$command" == *".polling_failures"* || \
        "$command" == *".polling_backoffs"* ]]; then
    is_polling_command=1
  fi
fi

(( is_polling_command == 1 )) || exit 0

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
state_helper="${script_dir%/.claude/hooks}/.claude/scripts/session-state.sh"
state_file="${HOME}/.claude/session-state.json"

if [[ ! -x "$state_helper" || ! -f "$state_file" ]]; then
  exit 0
fi

pr_number=""
if [[ "$command" =~ gh[[:space:]]+pr[[:space:]]+view[[:space:]]+([0-9]+) ]]; then
  pr_number="${BASH_REMATCH[1]}"
elif [[ "$command" =~ /pulls/([0-9]+) ]]; then
  pr_number="${BASH_REMATCH[1]}"
elif [[ "$command" =~ \.prs\[[\"\']?([0-9]+)[\"\']?\] ]]; then
  pr_number="${BASH_REMATCH[1]}"
fi

[[ -n "$pr_number" ]] || exit 0

pr_jq=".prs[\"${pr_number}\"]"
streak=$("$state_helper" --get "${pr_jq}.digest_streak // 0" 2>/dev/null || printf '0')
blocker=$("$state_helper" --get "${pr_jq}.blocker // empty" 2>/dev/null || true)
blocker_kind=$("$state_helper" --get "${pr_jq}.blocker_kind // empty" 2>/dev/null || true)
# An active legacy watcher owns the observation even before it writes a class.
# Do not inherit an older PR-level blocker in that case.
watch_kind=$("$state_helper" --get "${pr_jq}.babysit | select(.active == true) | .classification // \"unknown\"" 2>/dev/null || true)
effective_kind="${watch_kind:-$blocker_kind}"
last_cron_type=$("$state_helper" --get "${pr_jq}.last_cron_action.type // empty" 2>/dev/null || true)
last_cron_interval=$("$state_helper" --get "${pr_jq}.last_cron_action.interval // empty" 2>/dev/null || true)
base_min=$("$state_helper" --get "${pr_jq}.babysit.cadence_base_minutes // 5" 2>/dev/null || printf '5')

if ! [[ "$streak" =~ ^[0-9]+$ ]]; then
  streak=0
fi
if ! [[ "$base_min" =~ ^[0-9]+$ ]]; then
  base_min=5
fi

# Widened cadence: max(15m, 3 × base). A result of 60–75m is at or past the
# one-hour in-plan prompt cache, so pull it back to 45m (prompt-cache-expiry.md).
# 51–59m is still inside the hour and keeps the computed cadence.
WIDE_MIN=$(( base_min * 3 ))
(( WIDE_MIN < 15 )) && WIDE_MIN=15
(( WIDE_MIN >= 60 && WIDE_MIN <= 75 )) && WIDE_MIN=45

user_blocker=0
if [[ "$blocker_kind" == "user_input" ]]; then
  user_blocker=1
else
  shopt -s nocasematch
  [[ "$blocker" =~ awaiting[[:space:]]+(your[[:space:]]+)?direction|awaiting[[:space:]]+user|user[[:space:]]+input|user[[:space:]]+decision ]] && user_blocker=1
  shopt -u nocasematch
fi

if (( streak < 3 )) && (( user_blocker == 0 )); then
  exit 0
fi

# An absent marker cannot distinguish a legacy gate wait from a frozen state.
if (( user_blocker == 1 )) ||
   { (( streak >= 9 )) && [[ -n "$effective_kind" && "$effective_kind" != waiting-on-bots && "$effective_kind" != unknown ]]; }; then
  [[ "$last_cron_type" == "delete" ]] && exit 0
  emit_context "STOP - PR #${pr_number} is stable-blocked (digest_streak=${streak}, blocker_kind=${blocker_kind:-null}). Stop the poll before exiting this turn - stop this poll's recorded Monitor task with TaskStop, atomically clear its monitor_task_id + monitor_generation only after success, and leave unrelated Monitor tasks alone. Do not heartbeat again until the user nudges or the digest changes."
  exit 0
fi

if (( streak >= 3 )); then
  [[ "$last_cron_type" == "delete" ]] && exit 0
  if [[ "$last_cron_type" == "update" && "$last_cron_interval" == "${WIDE_MIN}m" ]]; then
    exit 0
  fi
  emit_context "WIDEN (do NOT stop the poll) - PR #${pr_number} has ${streak} identical polling ticks. The poll must KEEP RUNNING at a slower cadence: stop its recorded Monitor task with TaskStop, generate a fresh monitor_generation, arm the replacement at ${WIDE_MIN}m with that generation in every emitted tick, atomically persist the new monitor_task_id + monitor_generation + effective cadence, then update prs.${pr_number}.last_cron_action and suppress duplicate heartbeat noise. A pending gate keeps its poll after widening. Carry any current no-review deadline into the replacement Monitor."
fi

exit 0
