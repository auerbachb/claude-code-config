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

# owner/name from a git remote URL, lowercased — the same key
# session-state.sh scopes `.repos[...]` by (https, scp-like and ssh:// forms).
repo_key_from_url() {
  local url="${1%.git}"
  url="${url%/}"
  url="${url##*://}"
  url="${url##*@}"
  url="${url/:/\/}"
  local name="${url##*/}" owner_path="${url%/*}"
  local owner="${owner_path##*/}"
  if [[ -n "$owner" && -n "$name" && "$owner_path" != "$url" ]]; then
    printf '%s/%s\n' "$owner" "$name" | tr '[:upper:]' '[:lower:]'
  fi
}

branch="unknown"
head_sha="unknown"
branch_issue=""
repo_key=""
if [[ -n "$cwd" && "$cwd" != "null" && -d "$cwd" ]]; then
  got_branch=$(git -C "$cwd" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
  got_head=$(git -C "$cwd" rev-parse --short=12 HEAD 2>/dev/null || true)
  [[ -n "$got_branch" ]] && branch="$got_branch"
  [[ -n "$got_head" ]] && head_sha="$got_head"
  if [[ "$branch" =~ issue-([0-9]+) ]]; then
    branch_issue="${BASH_REMATCH[1]}"
  fi
  origin_url=$(git -C "$cwd" remote get-url origin 2>/dev/null || true)
  [[ -n "$origin_url" ]] && repo_key=$(repo_key_from_url "$origin_url")
  [[ "$repo_key" =~ ^[a-z0-9._-]+/[a-z0-9._-]+$ ]] || repo_key=""
fi

issues=""
prs=""
reviewed=""
ac_status=""
gate_state=""
monitors=""
agents=""
next_cmd=""

state_file="${CLAUDE_SESSION_STATE_FILE:-}"
if [[ -z "$state_file" && -n "${HOME:-}" ]]; then
  state_file="$HOME/.claude/session-state.json"
fi
# Only this thread's repo: session-state holds every repo's PRs, and the
# summarizer copies this block verbatim (handoff-files.md "Read scope"). No
# resolvable repo means no state read — every state slot stays "unknown".
if [[ -n "$repo_key" && -n "$state_file" && -f "$state_file" ]] && command -v jq >/dev/null 2>&1; then
  size=$(wc -c <"$state_file" | tr -d ' ')
  if [[ "$size" -le 5000000 ]]; then
    snapshot=$(jq -c --arg key "$repo_key" '
      def lc: if type == "string" then ascii_downcase else . end;
      def objmap: if type == "object" then to_entries[] else empty end;
      # Scoped .repos[key].prs, plus legacy flat .prs entries stamped with
      # this repo. An unstamped flat entry cannot be attributed: skipped.
      def pr_entries:
        [ (.repos // {} | if type == "object" then (.[$key].prs // {}) else {} end | objmap),
          (.prs // {} | objmap | select((.value | type) == "object" and (.value.owner_repo | lc) == $key)) ]
        | map(select(.value | type == "object") | {pr: .key, v: .value});
      # PR numbers tracked by any other repo, for agent attribution.
      def other_prs:
        [ .repos // {} | if type == "object" then to_entries[] else empty end
          | select(.key != $key) | .value.prs // {} | if type == "object" then keys[] else empty end ];
      # An agent belongs to this repo when a repo tag says so. .owner_repo wins
      # over a legacy .repo (session-state schema; the board reads them in that
      # order). Either tag is trimmed and compared lowercase. A tag that names
      # another repo is dropped even when its PR number is tracked here. With
      # neither tag, keep it only when its PR is tracked here and by no other repo.
      def nonblank:
        if type == "string" then gsub("^[[:space:]]+|[[:space:]]+$"; "") else "" end;
      def own_agent($mine; $others):
        (.owner_repo | nonblank) as $o
        | (.repo | nonblank) as $r
        | if $o != "" then ($o | ascii_downcase) == $key
          elif $r != "" then ($r | ascii_downcase) == $key
          else (.pr // null | if . == null then false else tostring end) as $p
            | $p != false and ($mine | index($p)) != null and ($others | index($p)) == null
          end;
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
        agents: ([pr_entries[].pr] as $mine | other_prs as $others | [
          (.active_agents // empty | if type == "object" then to_entries[] else empty end)
          | select(.value | type == "object")
          | select(.value | own_agent($mine; $others))
          | select(.value | running_agent)
          | .key as $id
          | .value
          | ([$id, (if .issue then ("issue " + (.issue | tostring)) else empty end), (if .phase then ("phase " + (.phase | tostring)) else empty end), (if .status then .status else empty end)] | join(" "))
        ] | join("; ")),
        next: ([pr_entries[].v | (.next_command // empty | tostring)] | join_uniq)
      }
    ' "$state_file" 2>/dev/null || true)
    if [[ -n "$snapshot" ]]; then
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
  local value="$1"
  if [[ -n "$value" && "$value" != "null" ]]; then
    printf '%s\n' "$value"
  else
    printf '%s\n' "unknown"
  fi
}

# Every slot stays "unknown" when we found nothing, even if session-state
# was readable: "none" would tell the summarizer to drop a fact the
# transcript may hold. Monitors and sub-agents included — not every
# monitor or sub-agent is recorded in session-state, so an empty set there
# is not proof that none is running.
issues=$(fill "$issues")
prs=$(fill "$prs")
reviewed=$(fill "$reviewed")
ac_status=$(fill "$ac_status")
gate_state=$(fill "$gate_state")
next_cmd=$(fill "$next_cmd")
monitors=$(fill "$monitors")
agents=$(fill "$agents")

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
