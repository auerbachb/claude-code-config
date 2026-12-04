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

if [[ "${1:-}" == "--help" ]]; then
  cat <<'EOF'
Usage: post-merge-pull.sh

PostToolUse hook. After a successful gh pr merge, pull main in the root
repo and record the merged issue for the thread-boundary close hint.

Reads the Claude Bash tool payload on stdin. Pass --help to print this
text and exit 0.
EOF
  exit 0
fi

input=$(cat)

command=$(echo "$input" | jq -r '.tool_input.command')
exit_code=$(echo "$input" | jq -r '.tool_response.exitCode // 1' 2>/dev/null)

parse_merge_command() {
  python3 - "$1" <<'PY'
import os, re, shlex, sys

def skip():
    sys.stdout.write("status=skip\n")
    raise SystemExit(0)

# Keep quoted/escaped shell punctuation inside its word. Split only on real
# command boundaries; shlex then decodes each command's ordinary arguments.
# Unrecognized shell syntax is deliberately outside this advisory hook.
command = sys.argv[1]
segment_re = re.compile(r"""(?:'(?:[^']*)'|"(?:\\.|[^"\\])*"|\\.|[^;&|'"\\\n])+|[;&|\n]+""")
parts = segment_re.findall(command)
if "".join(parts) != command or chr(36) + "(" in command or chr(96) in command:
    skip()
found = []
scope_changed = False
for part in parts:
    if re.fullmatch(r"[;&|\n]+", part):
        continue
    try:
        words = shlex.split(part)
    except ValueError:
        skip()
    if not words:
        continue
    if words[0] in ("if", "then"):
        words = words[1:]
    prefix_repo = ""
    while words:
        word = words[0]
        if word in ("command", "env"):
            words = words[1:]
        elif re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*=.*", word):
            key, value = word.split("=", 1)
            if key == "GH_REPO":
                if not re.fullmatch(r"(?:[\w.-]+/)?[\w.-]+/[\w.-]+", value):
                    skip()
                prefix_repo = value
            elif key in ("GH_HOST", "GH_CONFIG_DIR"):
                skip()
            words = words[1:]
        elif (word in ("timeout", "gtimeout") and len(words) > 1
              and re.fullmatch(r"[0-9]+(?:\.[0-9]+)?[smhd]?", words[1])):
            words = words[2:]
        else:
            break
    if not words:
        scope_changed = True
        continue
    if words[0] in ("cd", "pushd", "popd", "export", "source", "."):
        scope_changed = True
    executable = words[0]
    if (executable == "gh" or (os.path.isabs(executable) and os.path.basename(executable) == "gh")) and words[1:3] == ["pr", "merge"]:
        if scope_changed:
            skip()
        found.append((words[3:], prefix_repo))
if len(found) != 1:
    skip()
tokens, repo = found[0]
redirect_re = re.compile(r"^[0-9]*[<>]")

def is_stop(tok):
    return redirect_re.match(tok) is not None

TAKES = {
    "--repo": "repo",
    "-R": "repo",
    "--author-email": "other",
    "-A": "other",
    "--body": "other",
    "-b": "other",
    "--body-file": "other",
    "-F": "other",
    "--subject": "other",
    "-t": "other",
    "--match-head-commit": "other",
}
BOOLS = {
    "--admin", "--auto", "--disable-auto", "--merge", "-m",
    "--rebase", "-r", "--squash", "-s", "--delete-branch", "-d", "--help",
}
NUMBER_RE = re.compile(r"^[1-9][0-9]*$")
URL_RE = re.compile(r"^https://[^/\s]+/.+/pull/([1-9][0-9]*)(?:[/?#].*)?$")
BRANCH_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/-]*$")
REPO_RE = re.compile(r"^(?:[A-Za-z0-9.-]+/)?[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")

def unsafe(tok):
    return ("$" in tok) or (chr(96) in tok) or ("\n" in tok)

delete_branch = False
selector = ""
kind = ""
seen = False
ambiguous = False
j = 0

def take_selector(tok):
    global selector, kind, seen, ambiguous
    if seen:
        ambiguous = True
        return
    seen = True
    selector = tok
    if NUMBER_RE.match(tok):
        kind = "number"
    else:
        if URL_RE.match(tok):
            kind = "url"
        elif BRANCH_RE.match(tok) and ".." not in tok:
            kind = "branch"
        else:
            ambiguous = True

while j < len(tokens):
    tok = tokens[j]
    if is_stop(tok) or unsafe(tok):
        if unsafe(tok):
            ambiguous = True
        break
    if tok == "--":
        j += 1
        while j < len(tokens) and not is_stop(tokens[j]):
            if unsafe(tokens[j]):
                ambiguous = True
                break
            take_selector(tokens[j])
            j += 1
        break
    if tok.startswith("-") and tok != "-":
        name = tok
        attached = None
        if tok.startswith("--"):
            if "=" in tok:
                name, attached = tok.split("=", 1)
        else:
            # In a pflag cluster each boolean consumes one letter. An option
            # taking a value consumes the entire suffix, or the next word.
            for index, letter in enumerate(tok[1:], 1):
                name = "-" + letter
                if name in TAKES:
                    attached = tok[index + 1:].lstrip("=") or None
                    break
                if name not in BOOLS:
                    ambiguous = True
                    break
                if name == "-d":
                    delete_branch = True
            if ambiguous:
                break
        if name in ("--help", "--disable-auto"):
            # Successful read-only/help or cancellation commands did not merge a PR.
            skip()
        if name in ("--delete-branch", "-d"):
            delete_branch = True
        if name in TAKES:
            if attached is None:
                j += 1
                if j >= len(tokens) or is_stop(tokens[j]) or tokens[j].startswith("-"):
                    ambiguous = True
                    break
                attached = tokens[j]
                if unsafe(attached):
                    ambiguous = True
                    break
            if TAKES[name] == "repo":
                if not REPO_RE.match(attached or ""):
                    ambiguous = True
                    break
                repo = attached
        elif name not in BOOLS:
            ambiguous = True
            break
        j += 1
        continue
    take_selector(tok)
    j += 1

if ambiguous or (seen and not kind):
    sys.stdout.write("status=skip\n")
    raise SystemExit(0)

if not seen:
    kind = "implicit"
    selector = ""
    expect = ""
elif kind == "number":
    expect = selector
elif kind == "url":
    expect = URL_RE.match(selector).group(1)
else:
    expect = ""

sys.stdout.write(
    "status=ok\nkind=%s\nselector=%s\nexpect=%s\nrepo=%s\ndelete_branch=%s\n"
    % (kind, selector, expect, repo, "1" if delete_branch else "0")
)
PY
}

# Issue #2605 — remember a verified merge for the one-time close hint and the
# fresh-thread advisory. Stdout is discarded: this hook's only stdout is the
# warning JSON below, and a second object would make that warning unreadable.
record_merged_issue() {
  local boundary="" candidate script_dir session issue pr sid
  local parsed="" parse_status="skip" kind="" selector="" expect="" repo_arg=""
  local delete_branch=0 line="" target="" pr_json="" merged_state="" got="" branch_ref=""
  local -a view_args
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
  # The PR selector is the first positional after flags, wherever it sits.
  # `gh pr merge --squash 77` and `-R owner/repo 77` are the same merge as
  # `gh pr merge 77`. A number that belongs to a flag (--match-head-commit,
  # --body, --repo) is not a selector. With no selector, the cwd branch's
  # pull request is used, and only after GitHub says it is MERGED — the
  # branch name alone is not a merge. --delete-branch can switch HEAD before
  # this hook runs, so that implicit path records nothing.
  if command -v python3 >/dev/null 2>&1; then
    parsed=$(parse_merge_command "$command" 2>/dev/null) || parsed="status=skip"
    while IFS= read -r line || [[ -n "$line" ]]; do
      case "$line" in
        status=*) parse_status="${line#status=}" ;;
        kind=*) kind="${line#kind=}" ;;
        selector=*) selector="${line#selector=}" ;;
        expect=*) expect="${line#expect=}" ;;
        repo=*) repo_arg="${line#repo=}" ;;
        delete_branch=*) delete_branch="${line#delete_branch=}" ;;
      esac
    done <<<"$parsed"
  else
    # Without Python, recognize only a complete simple invocation. An
    # unrelated URL inside an argument or a second command is not a selector.
    local simple='^[[:space:]]*([^[:space:];|&]*/)?gh[[:space:]]+pr[[:space:]]+merge[[:space:]]+([^[:space:]]+)([[:space:]]+--(squash|merge|rebase|delete-branch|auto|admin))*[[:space:]]*$'
    local pr_url='^https://[A-Za-z0-9.-]+/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pull/([1-9][0-9]*)(/files)?$'
    if [[ "$command" =~ $simple ]]; then
      selector="${BASH_REMATCH[2]}"
      if [[ "$selector" =~ ^[1-9][0-9]*$ ]]; then
        parse_status="ok"; kind="number"; expect="$selector"
      elif [[ "$selector" =~ $pr_url ]]; then
        parse_status="ok"; kind="url"; expect="${BASH_REMATCH[1]}"
      fi
    fi
  fi
  [[ "$parse_status" == "ok" ]] || return 0
  if [[ "$kind" == "implicit" && "$delete_branch" == "1" ]]; then
    return 0
  fi
  case "$kind" in
    number|url|branch) target="$selector" ;;
    implicit) target="" ;;
    *) return 0 ;;
  esac

  view_args=(pr view)
  if [[ -n "$target" ]]; then
    view_args+=("$target")
  fi
  view_args+=(--json state,number,headRefName,closingIssuesReferences)
  if [[ -n "$repo_arg" ]]; then
    view_args+=(--repo "$repo_arg")
  fi
  if [[ -n "${cwd:-}" && "${cwd:-}" != "null" && -d "${cwd:-}" ]]; then
    pr_json=$(cd "$cwd" && gh "${view_args[@]}" 2>/dev/null) || pr_json=""
  elif [[ -n "$target" ]]; then
    pr_json=$(gh "${view_args[@]}" 2>/dev/null) || pr_json=""
  else
    return 0
  fi
  [[ -n "$pr_json" ]] || return 0
  # `gh pr merge N || true` exits 0 even when the merge failed. Record only
  # a pull request GitHub reports as MERGED. An explicit number or URL must
  # be the pull request the response describes. The issue comes from that
  # pull request (closing reference, else its head branch).
  merged_state=$(jq -r '.state // empty' <<<"$pr_json" 2>/dev/null || true)
  [[ "$merged_state" == "MERGED" ]] || return 0
  got=$(jq -r '.number // empty' <<<"$pr_json" 2>/dev/null || true)
  [[ "$got" =~ ^[1-9][0-9]*$ ]] || return 0
  if [[ -n "$expect" && "$got" != "$expect" ]]; then
    return 0
  fi
  pr="$got"
  issue=$(jq -r '[.closingIssuesReferences[]?.number] | first // empty' <<<"$pr_json" 2>/dev/null || true)
  if [[ ! "$issue" =~ ^[0-9]+$ ]]; then
    issue=""
    branch_ref=$(jq -r '.headRefName // empty' <<<"$pr_json" 2>/dev/null || true)
    [[ "$branch_ref" =~ issue-([0-9]+) ]] && issue="${BASH_REMATCH[1]}"
  fi
  [[ -n "$issue" ]] || return 0
  "$boundary" note-merge --session "$session" --issue "$issue" --pr "$pr" >/dev/null 2>&1 || true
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
