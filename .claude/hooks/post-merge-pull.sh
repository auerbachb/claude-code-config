#!/bin/bash
# Post-merge hook: pulls main in the root repo after a successful gh pr merge
# This keeps hardlinked rule files in ~/.claude/rules/ up to date
#
# Setup: Add this to ~/.claude/settings.json under "hooks":
#   {
#     "hooks": {
#       "PostToolUse": [{
#         "matcher": "Bash",
#         "hooks": [{
#           "type": "command",
#           "command": "/absolute/path/to/repo/.claude/hooks/post-merge-pull.sh",
#           "timeout": 15
#         }]
#       }]
#     }
#   }

input=$(cat)

command=$(echo "$input" | jq -r '.tool_input.command')
exit_code=$(echo "$input" | jq -r '.tool_response.exitCode // 1' 2>/dev/null)

# Issue #2605 — remember a verified merge for the one-time close hint and the
# fresh-thread advisory. Stdout is discarded: this hook's only stdout is the
# warning JSON below, and a second object would make that warning unreadable.
record_merged_issue() {
  local boundary="" candidate script_dir session issue pr branch sid
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  for candidate in \
    "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/thread-boundary.sh}" \
    "${HOME:+$HOME/.claude/scripts/thread-boundary.sh}" \
    "$script_dir/../scripts/thread-boundary.sh"; do
    [[ -n "$candidate" && -x "$candidate" ]] || continue
    boundary="$candidate"
    break
  done
  [[ -n "$boundary" ]] || return 0
  # Same precedence as fresh-thread-nudge.sh: the payload session wins, so a
  # merge and the later advisory read the same state file.
  session=""
  sid=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)
  if [[ -n "$sid" && "$sid" != "null" ]]; then
    session="$sid"
  else
    session="${CLAUDE_SESSION_ID:-}"
  fi
  [[ -n "$session" ]] || return 0
  issue=""
  pr=""
  if [[ "$command" =~ gh[[:space:]]+pr[[:space:]]+merge[[:space:]]+([0-9]+) ]]; then
    pr="${BASH_REMATCH[1]}"
  elif [[ "$command" =~ /pull/([0-9]+) ]]; then
    pr="${BASH_REMATCH[1]}"
  fi
  if [[ -n "$pr" ]]; then
    # `gh pr merge N || true` exits 0 even when the merge failed. Record only
    # a pull request GitHub reports as MERGED. The issue comes from that pull
    # request (closing reference, else its head branch), never from the cwd
    # branch — a thread can merge a PR other than the one it has checked out.
    local pr_json merged_state branch_ref
    pr_json=$(gh pr view "$pr" --json state,headRefName,closingIssuesReferences 2>/dev/null || true)
    merged_state=$(jq -r '.state // empty' <<<"$pr_json" 2>/dev/null || true)
    [[ "$merged_state" == "MERGED" ]] || return 0
    issue=$(jq -r '[.closingIssuesReferences[]?.number] | first // empty' <<<"$pr_json" 2>/dev/null || true)
    if [[ ! "$issue" =~ ^[0-9]+$ ]]; then
      issue=""
      branch_ref=$(jq -r '.headRefName // empty' <<<"$pr_json" 2>/dev/null || true)
      [[ "$branch_ref" =~ issue-([0-9]+) ]] && issue="${BASH_REMATCH[1]}"
    fi
    [[ -n "$issue" ]] || return 0
    "$boundary" note-merge --session "$session" --issue "$issue" --pr "$pr" >/dev/null 2>&1 || true
  else
    # No PR number: `gh pr merge` acted on the cwd branch's own pull request.
    if [[ -n "${cwd:-}" && "$cwd" != "null" && -d "$cwd" ]]; then
      branch=$(git -C "$cwd" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
      if [[ "$branch" =~ issue-([0-9]+) ]]; then
        issue="${BASH_REMATCH[1]}"
      fi
    fi
    [[ -n "$issue" ]] || return 0
    "$boundary" note-merge --session "$session" --issue "$issue" >/dev/null 2>&1 || true
  fi
  return 0
}

# Only act on successful gh pr merge commands
if [[ "$command" == *"gh pr merge"* ]] && [[ "$exit_code" == "0" ]]; then

  root_repo=""

  # Strategy 1: Use $cwd to find root repo via git worktree list
  cwd=$(echo "$input" | jq -r '.cwd')
  record_merged_issue || true
  if [[ -n "$cwd" && -d "$cwd" ]]; then
    root_repo=$(git -C "$cwd" worktree list --porcelain 2>/dev/null \
      | sed -n 's/^worktree //p' \
      | head -n 1)
  fi

  # Strategy 2: Resolve this script's location to find the repo it lives in
  if [[ -z "$root_repo" || ! -e "$root_repo/.git" ]]; then
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # Walk up from .claude/hooks/ to find the repo root
    candidate="${script_dir%/.claude/hooks}"
    if [[ "$candidate" != "$script_dir" && -e "$candidate/.git" ]]; then
      root_repo=$(git -C "$candidate" worktree list --porcelain 2>/dev/null \
        | sed -n 's/^worktree //p' \
        | head -n 1)
    fi
  fi

  # Strategy 3: Extract repo name from the gh command and search common locations
  if [[ -z "$root_repo" || ! -e "$root_repo/.git" ]]; then
    # gh pr merge often runs in a repo context — try to extract from git remote
    # in the cwd (even if the dir exists but worktree list failed)
    if [[ -n "$cwd" && -d "$cwd" ]]; then
      repo_name=$(git -C "$cwd" remote get-url origin 2>/dev/null \
        | sed 's|.*/||; s|\.git$||')
      if [[ -n "$repo_name" ]]; then
        for base in "$HOME/Documents/Develop" "$HOME/repos" "$HOME/projects" "$HOME/src"; do
          if [[ -e "$base/$repo_name/.git" ]]; then
            root_repo="$base/$repo_name"
            break
          fi
        done
      fi
    fi
  fi

  pull_errors=""

  # Pull if we found the root repo
  if [[ -n "$root_repo" && -e "$root_repo/.git" ]]; then
    if ! err=$(git -C "$root_repo" pull origin main --ff-only 2>&1); then
      pull_errors="root repo pull failed in $root_repo: $err"
    fi

    # --- Sync skills worktree (if it exists) ---
    skills_wt="$HOME/.claude/skills-worktree"
    sync_errors=""

    if [[ ! -d "$skills_wt" ]]; then
      sync_errors="skills worktree not found at $skills_wt"
    elif [[ ! -f "$skills_wt/.git" ]]; then
      sync_errors="skills worktree at $skills_wt is not a valid git directory"
    else
      # Verify it belongs to the same repo
      wt_root="$(git -C "$skills_wt" worktree list 2>/dev/null | head -1 | awk '{print $1}')"
      if [[ "$wt_root" == "$root_repo" ]]; then
        if ! err=$(git -C "$skills_wt" fetch origin main --quiet 2>&1); then
          sync_errors="skills worktree fetch failed: $err"
        elif ! err=$(git -C "$skills_wt" reset --hard origin/main --quiet 2>&1); then
          sync_errors="skills worktree reset failed: $err"
        fi

        # Re-symlink any new or stale skills
        skills_src="$skills_wt/.claude/skills"
        skills_dir="$HOME/.claude/skills"
        if [[ -d "$skills_src" && -d "$skills_dir" ]]; then
          for skill_dir in "$skills_src"/*/; do
            [[ -d "$skill_dir" ]] || continue
            name="$(basename "$skill_dir")"
            link="$skills_dir/$name"
            target="$skills_src/$name"
            if [[ -L "$link" ]]; then
              existing="$(readlink "$link")"
              [[ "$existing" == "$target" ]] && continue
              # Normalize the existing target (resolve ../ sequences) so traversal
              # paths cannot cause a link outside managed dirs to be misclassified.
              # Track whether normalization succeeded; fall back to preserving the
              # link when python3 is unavailable or normalization fails — safer
              # than applying an unchecked prefix test on an unnormalized path.
              norm_ok=true existing_norm=""
              if command -v python3 >/dev/null 2>&1; then
                if [[ "$existing" == /* ]]; then
                  existing_norm="$(python3 -c "import os,sys; print(os.path.normpath(sys.argv[1]))" \
                                  "$existing" 2>/dev/null)" || norm_ok=false
                else
                  existing_norm="$(python3 -c "import os,sys; print(os.path.normpath(os.path.join(sys.argv[1],sys.argv[2])))" \
                                  "$skills_dir" "$existing" 2>/dev/null)" || norm_ok=false
                fi
              else
                norm_ok=false
              fi
              if [[ "$norm_ok" != true ]]; then
                # Cannot normalize — cannot safely determine ownership; preserve link.
                continue
              fi
              # User-owned symlink (normalized target is outside the skills worktree
              # and the legacy root-repo path) — leave it alone rather than repointing.
              if [[ "$existing_norm" != "$skills_src/"* && "$existing_norm" != "$root_repo/.claude/skills/"* ]]; then
                echo "  $name — leaving user-owned symlink alone (-> $existing)"
                continue
              fi
              rm "$link" 2>/dev/null || true
            elif [[ -e "$link" ]]; then
              # Skip non-symlink entries (directories/copies) — setup script handles these
              continue
            fi
            ln -s "$target" "$link" 2>/dev/null || true
          done
        fi

        # Verify/refresh CLAUDE.md and rules symlinks
        claude_md_link="$HOME/.claude/CLAUDE.md"
        claude_md_target="$skills_wt/CLAUDE.md"
        if [[ -L "$claude_md_link" ]]; then
          if [[ "$(readlink "$claude_md_link")" != "$claude_md_target" && -f "$claude_md_target" ]]; then
            rm "$claude_md_link" 2>/dev/null || true
            ln -s "$claude_md_target" "$claude_md_link" 2>/dev/null || true
          fi
        elif [[ ! -e "$claude_md_link" && -f "$claude_md_target" ]]; then
          ln -s "$claude_md_target" "$claude_md_link" 2>/dev/null || true
        elif [[ -e "$claude_md_link" ]]; then
          sync_errors="${sync_errors:+$sync_errors; }$claude_md_link exists and is not a symlink (left unchanged)"
        fi

        rules_link="$HOME/.claude/rules"
        rules_target="$skills_wt/.claude/rules"
        if [[ -L "$rules_link" ]]; then
          if [[ "$(readlink "$rules_link")" != "$rules_target" && -d "$rules_target" ]]; then
            rm "$rules_link" 2>/dev/null || true
            ln -s "$rules_target" "$rules_link" 2>/dev/null || true
          fi
        elif [[ ! -e "$rules_link" && -d "$rules_target" ]]; then
          ln -s "$rules_target" "$rules_link" 2>/dev/null || true
        elif [[ -e "$rules_link" ]]; then
          sync_errors="${sync_errors:+$sync_errors; }$rules_link exists and is not a symlink (left unchanged)"
        fi
      else
        sync_errors="skills worktree belongs to different repo ($wt_root)"
      fi
    fi

    # Output JSON warning if sync had errors
    if [[ -n "$sync_errors" ]]; then
      jq -n --arg err "$sync_errors" '{
        hookSpecificOutput: {
          hookEventName: "PostToolUse",
          additionalContext: ("POST-MERGE SYNC WARNING: " + $err + ". Skills, rules, or CLAUDE.md may be stale after merge.")
        }
      }'
      exit 0
    fi
  else
    pull_errors="could not find root repo (cwd=$cwd). Local main may be stale."
  fi

  # Report pull-level errors via JSON additionalContext
  if [[ -n "$pull_errors" ]]; then
    jq -n --arg err "$pull_errors" '{
      hookSpecificOutput: {
        hookEventName: "PostToolUse",
        additionalContext: ("POST-MERGE PULL WARNING: " + $err)
      }
    }'
    exit 0
  fi
fi

exit 0
