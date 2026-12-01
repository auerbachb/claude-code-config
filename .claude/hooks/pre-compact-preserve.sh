#!/usr/bin/env bash
# pre-compact-preserve.sh — standing preservation list for every compaction
#                           (issue #2605)
#
# PURPOSE
#   Manual /compact and automatic compaction both summarize the thread with
#   whatever the model happens to keep. This hook runs on PreCompact, whose
#   plain-text stdout becomes the compaction instructions, and names the
#   facts the summary has to keep: issue and PR numbers, branch and HEAD,
#   reviewed commit, acceptance-check status, gate state, active monitors
#   and sub-agents, and the next command.
#
#   Values come from the worktree and session-state when those are readable.
#   Anything still unknown stays on its own line so the summary cannot drop
#   the slot; the instruction tells the summarizer to fill it from the
#   transcript. Operator text passed to /compact is appended, not replaced.
#
#   The list is not in CLAUDE.md or .claude/rules/, so it costs no
#   always-loaded rule words. It introduces no percentage threshold.
#
# REGISTRATION
#   PreCompact in global-settings.json, no matcher (manual and auto), 10 s.
#
# EXIT STATUS
#   Always 0. Exit 2 would block compaction, which this hook must not do.

set -uo pipefail

INPUT=$(cat 2>/dev/null || true)

cwd=""
trigger=""
custom=""
if command -v jq >/dev/null 2>&1 && [[ -n "$INPUT" ]]; then
  cwd=$(jq -r '.cwd // empty' <<<"$INPUT" 2>/dev/null || true)
  trigger=$(jq -r '.trigger // empty' <<<"$INPUT" 2>/dev/null || true)
  custom=$(jq -r '.custom_instructions // empty' <<<"$INPUT" 2>/dev/null || true)
fi
case "$trigger" in
  manual|auto) ;;
  *) trigger="unspecified" ;;
esac

branch="unknown"
head_sha="unknown"
branch_issue=""
if [[ -n "$cwd" && "$cwd" != "null" && -d "$cwd" ]]; then
  got_branch=$(git -C "$cwd" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
  got_head=$(git -C "$cwd" rev-parse --short=12 HEAD 2>/dev/null || true)
  [[ -n "$got_branch" ]] && branch="$got_branch"
  [[ -n "$got_head" ]] && head_sha="$got_head"
  if [[ "$branch" =~ issue-([0-9]+) ]]; then
    branch_issue="${BASH_REMATCH[1]}"
  fi
fi

issues=""
prs=""
reviewed=""
ac_status=""
gate_state=""
monitors=""
agents=""
next_cmd=""
state_read=0

state_file="${CLAUDE_SESSION_STATE_FILE:-}"
if [[ -z "$state_file" && -n "${HOME:-}" ]]; then
  state_file="$HOME/.claude/session-state.json"
fi
if [[ -n "$state_file" && -f "$state_file" ]] && command -v jq >/dev/null 2>&1; then
  size=$(wc -c <"$state_file" | tr -d ' ')
  if [[ "$size" -le 5000000 ]]; then
    snapshot=$(jq -c '
      def pr_entries:
        [ (.prs // empty | if type == "object" then to_entries[] else empty end),
          (.repos // empty | if type == "object" then .[]? | .prs // empty | if type == "object" then to_entries[] else empty end else empty end) ]
        | map(select(.value | type == "object") | {pr: .key, v: .value});
      def running_agent:
        (.status // "running") as $s
        | $s != "complete" and $s != "failed" and $s != "abandoned" and $s != "done" and $s != "stopped";
      def join_uniq:
        map(select(. != null and . != "")) | unique | join(", ");
      {
        issues: ([pr_entries[].v | (.issue // .issue_number // empty | tostring)] | join_uniq),
        prs: ([pr_entries[].pr] | join_uniq),
        reviewed: ([pr_entries[].v | (.reviewed_sha // .reviewed_commit // .review_sha // empty | tostring)] | join_uniq),
        ac: ([pr_entries[].v | (.ac_status // .acceptance_status // .acceptance // empty | tostring)] | join_uniq),
        gate: ([pr_entries[].v | (.gate_state // .merge_gate // (if (.gate | type) == "string" then .gate else empty end) // empty | tostring)] | join_uniq),
        monitors: ([
          pr_entries[]
          | select((.v.babysit.active // false) == true or (((.v.babysit.monitor_task_id // null) != null) and .v.babysit.active != false))
          | "PR " + .pr
        ] | join_uniq),
        agents: ([
          (.active_agents // empty | if type == "object" then to_entries[] else empty end)
          | select(.value | type == "object")
          | select(.value | running_agent)
          | .key as $id
          | .value
          | ([$id, (if .issue then ("issue " + (.issue | tostring)) else empty end), (if .phase then ("phase " + (.phase | tostring)) else empty end), (if .status then .status else empty end)] | join(" "))
        ] | join("; ")),
        next: ([pr_entries[].v | (.next_command // empty | tostring)] | join_uniq)
      }
    ' "$state_file" 2>/dev/null || true)
    if [[ -n "$snapshot" ]]; then
      state_read=1
      issues=$(jq -r '.issues' <<<"$snapshot")
      prs=$(jq -r '.prs' <<<"$snapshot")
      reviewed=$(jq -r '.reviewed' <<<"$snapshot")
      ac_status=$(jq -r '.ac' <<<"$snapshot")
      gate_state=$(jq -r '.gate' <<<"$snapshot")
      monitors=$(jq -r '.monitors' <<<"$snapshot")
      agents=$(jq -r '.agents' <<<"$snapshot")
      next_cmd=$(jq -r '.next' <<<"$snapshot")
    fi
  fi
fi

if [[ -n "$branch_issue" ]]; then
  # join_uniq separates with ", ", so strip spaces before the membership test.
  compact_issues="${issues// /}"
  case ",$compact_issues," in
    *,"$branch_issue",*) ;;
    *)
      if [[ -n "$issues" ]]; then
        issues="$issues, $branch_issue"
      else
        issues="$branch_issue"
      fi
      ;;
  esac
fi

fill() {
  local value="$1" known="$2"
  if [[ -n "$value" && "$value" != "null" ]]; then
    printf '%s\n' "$value"
  elif [[ "$known" -eq 1 ]]; then
    printf '%s\n' "none"
  else
    printf '%s\n' "unknown"
  fi
}

# Slots the transcript may still hold stay "unknown" when we found nothing,
# even if session-state was readable: "none" would tell the summarizer to
# drop a fact it might have. Monitors and sub-agents are the exception —
# an empty live set is a fact.
issues=$(fill "$issues" 0)
prs=$(fill "$prs" 0)
reviewed=$(fill "$reviewed" 0)
ac_status=$(fill "$ac_status" 0)
gate_state=$(fill "$gate_state" 0)
next_cmd=$(fill "$next_cmd" 0)
monitors=$(fill "$monitors" "$state_read")
agents=$(fill "$agents" "$state_read")

# Cap each slot so a huge state file cannot blow the 10k instruction limit.
clip() {
  local text="$1" mark=" (clipped)"
  if [[ ${#text} -gt 400 ]]; then
    printf '%s\n' "${text:0:$((400 - ${#mark}))}$mark"
  else
    printf '%s\n' "$text"
  fi
}
issues=$(clip "$issues")
prs=$(clip "$prs")
reviewed=$(clip "$reviewed")
ac_status=$(clip "$ac_status")
gate_state=$(clip "$gate_state")
monitors=$(clip "$monitors")
agents=$(clip "$agents")
next_cmd=$(clip "$next_cmd")

cat <<EOF
Standing preservation contract. Copy the PRESERVE block into the compaction summary verbatim, including every line. Fill a value of "unknown" from the transcript when the transcript has it. A value marked "(clipped)" is incomplete: recover the full list from the transcript or the saved snapshot, and do not treat the clipped text as the whole inventory. Do not drop a line. Do not add a percentage threshold. This is the mid-task contract; clear only at a task boundary.

PRESERVE
Issues: $issues
PRs: $prs
Branch: $branch
HEAD: $head_sha
Reviewed commit: $reviewed
Acceptance-check status: $ac_status
Gate state: $gate_state
Active monitors: $monitors
Active sub-agents: $agents
Next command: $next_cmd
Trigger: $trigger
EOF

if [[ -n "$custom" ]]; then
  if [[ ${#custom} -gt 2000 ]]; then
    custom="${custom:0:2000}"
  fi
  printf '\nOperator instructions:\n%s\n' "$custom"
fi

exit 0
