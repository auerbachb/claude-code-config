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

# The text of the first simple command that could be gh, after assignments,
# reserved words, and earlier commands. Empty when nothing is left.
# Spaces and tabs only. A newline separates commands, so it is not trimmed.
_nopy_ltrim_blank() {
  local c="$1"
  while true; do
    case "$c" in
      " "*) c="${c# }" ;;
      $'\t'*) c="${c#$'\t'}" ;;
      *) break ;;
    esac
  done
  printf '%s' "$c"
}

nopy_repo=""
nopy_repo_skip=0

# One shell token. Quotes stay part of the token, so a ';' inside them is
# not a command separator. nopy_here is the text from this token forward.
_nopy_take() {
  local c="$1" i=0 n ch nxt tok="" in_s=0 in_d=0 j=0 digits=""
  c=$(_nopy_ltrim_blank "$c")
  nopy_here="$c"
  nopy_literal=0
  n=${#c}
  if [[ "$n" -eq 0 ]]; then
    nopy_tok=""
    nopy_after=""
    return 0
  fi
  case "$c" in
    "||"*|"&&"*)
      nopy_tok="${c:0:2}"
      nopy_after="${c:2}"
      return 0
      ;;
  esac
  ch="${c:0:1}"
  case "$ch" in
    ";"|"|"|"&"|$'\n')
      nopy_tok="$ch"
      nopy_after="${c:1}"
      return 0
      ;;
  esac
  # A word-initial # comments out the rest of the line. The newline stays a
  # command boundary so a later real command is still visible.
  if [[ "$ch" == "#" ]]; then
    while [[ "$j" -lt "$n" && "${c:j:1}" != $'\n' ]]; do
      j=$((j + 1))
    done
    if [[ "$j" -ge "$n" ]]; then
      nopy_tok=""
      nopy_after=""
      nopy_here=""
      return 0
    fi
    nopy_tok=$'\n'
    nopy_here="${c:j}"
    nopy_after="${c:$((j + 1))}"
    return 0
  fi
  while [[ "$i" -lt "$n" ]]; do
    ch="${c:i:1}"
    if [[ "$in_s" -eq 1 ]]; then
      nopy_literal=1
      tok+="$ch"
      if [[ "$ch" == "'" ]]; then
        in_s=0
      fi
      i=$((i + 1))
      continue
    fi
    if [[ "$in_d" -eq 1 ]]; then
      nopy_literal=1
      if [[ "$ch" == "\\" ]] && [[ $((i + 1)) -lt "$n" ]]; then
        nxt="${c:$((i + 1)):1}"
        tok+="$ch$nxt"
        i=$((i + 2))
        continue
      fi
      tok+="$ch"
      if [[ "$ch" == '"' ]]; then
        in_d=0
      fi
      i=$((i + 1))
      continue
    fi
    # <<'EOF' and <<EOF are an operator plus a delimiter, with no space.
    if [[ -n "$tok" ]]; then
      if [[ "$tok" == "<<" && "$ch" != "-" ]]; then
        break
      fi
      if [[ "$tok" == "<<-" ]]; then
        break
      fi
      digits="${tok%%<<}"
      if [[ "$digits" =~ ^[0-9]+$ && "$tok" == "${digits}<<" && "$ch" != "-" ]]; then
        break
      fi
      digits="${tok%%<<-}"
      if [[ "$digits" =~ ^[0-9]+$ && "$tok" == "${digits}<<-" ]]; then
        break
      fi
    fi
    case "$ch" in
      "'")
        in_s=1
        nopy_literal=1
        tok+="$ch"
        i=$((i + 1))
        ;;
      '"')
        in_d=1
        nopy_literal=1
        tok+="$ch"
        i=$((i + 1))
        ;;
      "\\")
        nopy_literal=1
        if [[ $((i + 1)) -lt "$n" ]]; then
          nxt="${c:$((i + 1)):1}"
          if [[ "$nxt" == $'\n' ]]; then
            i=$((i + 2))
          else
            tok+="$nxt"
            i=$((i + 2))
          fi
        else
          tok+="$ch"
          i=$((i + 1))
        fi
        ;;
      " "|"	"|$'\n'|"|"|"&"|";")
        break
        ;;
      *)
        tok+="$ch"
        i=$((i + 1))
        ;;
    esac
  done
  nopy_tok="$tok"
  nopy_after="${c:i}"
}

_nopy_is_sep() {
  # A quoted or escaped ';' is an argument. echo \; gh pr merge 77 does not merge.
  [[ "${nopy_literal:-0}" == 1 ]] && return 1
  case "$1" in
    "||"|"&&"|";"|"|"|"&"|$'\n') return 0 ;;
    *) return 1 ;;
  esac
}

_nopy_is_heredoc() {
  local digits
  case "$1" in
    "<<"|"<<-") return 0 ;;
  esac
  digits="${1%%<<-}"
  if [[ "$digits" =~ ^[0-9]+$ && "$1" == "${digits}<<-" ]]; then
    return 0
  fi
  digits="${1%%<<}"
  if [[ "$digits" =~ ^[0-9]+$ && "$1" == "${digits}<<" ]]; then
    return 0
  fi
  return 1
}

# Drop a here-document body. nopy_after then starts at the text after the
# closing delimiter. An unreadable body records nothing.
_nopy_skip_heredoc() {
  local op="$1" delim rest line
  _nopy_take "$nopy_after"
  delim="$nopy_tok"
  if [[ "$delim" == \'*\' && ${#delim} -ge 2 ]]; then
    delim="${delim:1:$((${#delim} - 2))}"
  elif [[ "$delim" == \"*\" && ${#delim} -ge 2 ]]; then
    delim="${delim:1:$((${#delim} - 2))}"
  fi
  [[ -n "$delim" && "$delim" != *'$'* && "$delim" != *'`'* ]] || return 1
  rest="$nopy_after"
  [[ "$rest" == *$'\n'* ]] || return 1
  rest="${rest#*$'\n'}"
  while true; do
    if [[ "$rest" == *$'\n'* ]]; then
      line="${rest%%$'\n'*}"
      rest="${rest#*$'\n'}"
    else
      line="$rest"
      rest=""
    fi
    if [[ "$op" == *'<<-'* ]]; then
      while [[ "$line" == $'\t'* ]]; do
        line="${line#$'\t'}"
      done
    fi
    if [[ "$line" == "$delim" ]]; then
      # The line after the closing delimiter starts a new command.
      nopy_after=$'\n'"$rest"
      return 0
    fi
    [[ -n "$rest" ]] || return 1
  done
}

# Remember a delimiter. Words after it on the same line are still arguments.
# The body is consumed when the command's newline arrives.
_nopy_queue_heredoc() {
  local op="$1" delim
  _nopy_take "$nopy_after"
  delim="$nopy_tok"
  if [[ "$delim" == \'*\' && ${#delim} -ge 2 ]]; then
    delim="${delim:1:$((${#delim} - 2))}"
  elif [[ "$delim" == \"*\" && ${#delim} -ge 2 ]]; then
    delim="${delim:1:$((${#delim} - 2))}"
  fi
  [[ -n "$delim" && "$delim" != *'$'* && "$delim" != *'`'* ]] || return 1
  nopy_heredoc_queue="${nopy_heredoc_queue}${delim}"$'\t'"${op}"$'\n'
  return 0
}

# Consume every queued body, in order, from the text after the command line.
_nopy_drain_heredocs() {
  local rest="$1" entry delim op line
  while [[ -n "$nopy_heredoc_queue" ]]; do
    entry="${nopy_heredoc_queue%%$'\n'*}"
    nopy_heredoc_queue="${nopy_heredoc_queue#*$'\n'}"
    delim="${entry%%$'\t'*}"
    op="${entry#*$'\t'}"
    while true; do
      if [[ "$rest" == *$'\n'* ]]; then
        line="${rest%%$'\n'*}"
        rest="${rest#*$'\n'}"
      else
        line="$rest"
        rest=""
      fi
      if [[ "$op" == *'<<-'* ]]; then
        while [[ "$line" == $'\t'* ]]; do
          line="${line#$'\t'}"
        done
      fi
      if [[ "$line" == "$delim" ]]; then
        break
      fi
      [[ -n "$rest" ]] || return 1
    done
  done
  nopy_after=$'\n'"$rest"
  return 0
}

_nopy_command_start() {
  local c="$1" name val
  nopy_repo=""
  nopy_repo_skip=0
  nopy_cwd_uncertain=0
  nopy_heredoc_queue=""
  while [[ -n "$c" ]]; do
    _nopy_take "$c"
    [[ -n "$nopy_tok" ]] || break
    c="$nopy_after"
    if _nopy_is_sep "$nopy_tok"; then
      # GH_REPO=other/repo true ; gh pr merge 77 — the assignment belongs to
      # true, not to the merge.
      nopy_repo=""
      nopy_repo_skip=0
      continue
    fi
    case "$nopy_tok" in
      if|then|elif|else|while|until|do|time|"!")
        continue
        ;;
    esac
    if [[ "$nopy_tok" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
      name="${nopy_tok%%=*}"
      val="${nopy_tok#*=}"
      if [[ "$name" == "GH_REPO" ]]; then
        if [[ "$val" == *'$'* || "$val" == *'`'* || "$val" == *"'"* || "$val" == *'"'* || ! "$val" =~ ^([A-Za-z0-9.-]+/)?[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
          nopy_repo=""
          nopy_repo_skip=1
        else
          nopy_repo="$val"
        fi
      fi
      continue
    fi
    if [[ "$nopy_tok" == "command" || "$nopy_tok" == "builtin" ]]; then
      # `command cd` and `builtin cd` are still directory changes.
      continue
    fi
    if [[ "$nopy_tok" == "cd" || "$nopy_tok" == "pushd" ]]; then
      # The payload directory is not the directory gh will use.
      nopy_cwd_uncertain=1
    fi
    if [[ "$nopy_tok" == "gh" || "$nopy_tok" == */gh ]]; then
      printf 'skip=%s\trepo=%s\tcwd=%s\n%s\n' "$nopy_repo_skip" "$nopy_repo" "$nopy_cwd_uncertain" "$nopy_here"
      return 0
    fi
    while [[ -n "$c" ]]; do
      _nopy_take "$c"
      if [[ -z "$nopy_tok" ]]; then
        c="$nopy_here"
        break
      fi
      if _nopy_is_sep "$nopy_tok"; then
        if [[ "$nopy_tok" == $'\n' && -n "$nopy_heredoc_queue" ]]; then
          if ! _nopy_drain_heredocs "$nopy_after"; then
            printf 'skip=1\trepo=\tcwd=0\n\n'
            return 0
          fi
          c="$nopy_after"
          break
        fi
        c="$nopy_here"
        break
      fi
      if _nopy_is_heredoc "$nopy_tok"; then
        if ! _nopy_queue_heredoc "$nopy_tok"; then
          printf 'skip=1\trepo=\tcwd=0\n\n'
          return 0
        fi
        c="$nopy_after"
        continue
      fi
      c="$nopy_after"
    done
  done
  printf 'skip=%s\trepo=%s\tcwd=%s\n\n' "$nopy_repo_skip" "$nopy_repo" "$nopy_cwd_uncertain"
}

# Command substitution cannot publish GH_REPO, so the metadata line is copied
# back into this shell before the caller reads it.
_nopy_load() {
  local out meta
  out=$(_nopy_command_start "$1")
  meta=${out%%$'\n'*}
  nopy_merge=${out#*$'\n'}
  nopy_repo_skip=${meta#skip=}
  nopy_repo_skip=${nopy_repo_skip%%$'\t'*}
  nopy_repo=${meta#*$'\trepo='}
  nopy_repo=${nopy_repo%%$'\t'*}
  nopy_cwd=${meta#*$'\tcwd='}
}

input=$(cat)

command=$(echo "$input" | jq -r '.tool_input.command')
exit_code=$(echo "$input" | jq -r '.tool_response.exitCode // 1' 2>/dev/null)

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
    parsed=$(python3 - "$command" 2>/dev/null <<'PY'
import re, sys

command = sys.argv[1] if len(sys.argv) > 1 else ""

def tokenize(text):
    """Words plus whether each word was entirely quoted.

    Adjacent quoted and unquoted fragments are one shell word, so
    --body="Release notes" stays one option. A quoted '|' is an argument.
    An unquoted | is a command boundary. A digit run glued to > is one
    redirection, so 2>file is not a second selector.
    """
    out = []
    i = 0
    n = len(text)
    buf = []
    buf_quoted = None
    buf_saw_quoted = False
    pending = []

    def flush():
        nonlocal buf_quoted, buf_saw_quoted
        if buf:
            out.append(("".join(buf), buf_quoted is True))
            del buf[:]
            buf_quoted = None
            buf_saw_quoted = False

    def read_heredoc_delim():
        """The delimiter word only. Later words on the line stay arguments."""
        nonlocal i
        while i < n and text[i] in " \t":
            i += 1
        if i >= n or text[i] == "\n" or text[i] in ";&|<>":
            return None
        delim = []
        while i < n and text[i] not in " \t\n;&|<>":
            c = text[i]
            if c in ("'", '"'):
                quote = c
                i += 1
                while i < n and text[i] != quote:
                    if text[i] == "\\" and quote != "'" and i + 1 < n:
                        delim.append(text[i + 1])
                        i += 2
                        continue
                    delim.append(text[i])
                    i += 1
                if i >= n or text[i] != quote:
                    return None
                i += 1
                continue
            if c == "\\" and i + 1 < n:
                delim.append(text[i + 1])
                i += 2
                continue
            delim.append(c)
            i += 1
        word = "".join(delim)
        if not word or "$" in word or "`" in word:
            return None
        return word

    def consume_heredoc_body(word, strip_tabs):
        """Skip one body. A second here-document is not shell text."""
        nonlocal i
        while i < n:
            end = text.find("\n", i)
            if end < 0:
                line = text[i:]
                i = n
            else:
                line = text[i:end]
                i = end + 1
            if strip_tabs:
                line = line.lstrip("\t")
            if line == word:
                return True
        return False

    def drain_heredocs():
        nonlocal pending
        for word, strip_tabs in pending:
            if not consume_heredoc_body(word, strip_tabs):
                return False
        pending = []
        return True

    def add(fragment, was_quoted):
        nonlocal buf_quoted, buf_saw_quoted
        buf.append(fragment)
        if was_quoted:
            buf_saw_quoted = True
        if buf_quoted is None:
            buf_quoted = was_quoted
        elif not was_quoted:
            buf_quoted = False

    while i < n:
        ch = text[i]
        if ch in ("'", '"'):
            quote = ch
            i += 1
            quoted_chars = []
            while i < n:
                c = text[i]
                if c == quote:
                    i += 1
                    break
                if c == "\\" and quote != "'" and i + 1 < n:
                    quoted_chars.append(text[i + 1])
                    i += 2
                    continue
                quoted_chars.append(c)
                i += 1
            add("".join(quoted_chars), True)
            continue
        if ch == "\\" and i + 1 < n and text[i + 1] == "\n":
            i += 2
            continue
        if ch == "\n":
            flush()
            i += 1
            if pending and not drain_heredocs():
                raise RuntimeError("unsupported here-document")
            out.append((";", False))
            continue
        if ch.isspace():
            flush()
            i += 1
            continue
        # A word-initial # comments out the rest of the line. Quoted # is
        # handled above, and # glued to a word is not a comment.
        if ch == "#" and not buf:
            while i < n and text[i] != "\n":
                i += 1
            continue
        if text.startswith("||", i) or text.startswith("&&", i):
            flush()
            out.append((text[i:i + 2], False))
            i += 2
            continue
        redir = None
        if text.startswith("<<-", i):
            redir = "<<-"
        elif text.startswith(">>", i) or text.startswith("<<", i) or text.startswith(">&", i) or text.startswith("<&", i) or text.startswith("&>", i):
            redir = text[i:i + 2]
        elif ch in "<>":
            redir = ch
        if redir is not None:
            # A quoted digit is an argument, not an IO number. '77'>file and
            # 7'7'>file both select 77. 2>&1 stays a redirection.
            if buf and buf_quoted is False and not buf_saw_quoted and all(c.isdigit() for c in buf):
                add(redir, False)
                i += len(redir)
                flush()
            else:
                flush()
                out.append((redir, False))
                i += len(redir)
            if "<<" in redir:
                word = read_heredoc_delim()
                if word is None:
                    raise RuntimeError("unsupported here-document")
                strip_tabs = redir.lstrip("0123456789").startswith("<<-")
                pending.append((word, strip_tabs))
            continue
        if ch in ";&|":
            flush()
            out.append((ch, False))
            i += 1
            continue
        if ch == "\\" and i + 1 < n:
            # An escaped separator is an argument. echo \; gh does not merge.
            add(text[i + 1], True)
            i += 2
            continue
        add(ch, False)
        i += 1
    flush()
    if pending and not drain_heredocs():
        raise RuntimeError("unsupported here-document")
    return out

try:
    lexed = tokenize(command)
except Exception:
    sys.stdout.write("status=skip\n")
    raise SystemExit(0)
tokens = [item[0] for item in lexed]
quoted = [item[1] for item in lexed]

separators = {"&&", "||", ";", "|", "&"}
# Words that begin a command, so `if gh pr merge` is still a merge.
introducers = separators | {
    "if", "then", "elif", "else", "while", "until", "do", "time", "!",
    "{", "}", "(", ")",
}
redirect_re = re.compile(r"^(?:[0-9]*(?:>>|<<|>&|<&|[<>])|&[<>])$")
duration_re = re.compile(r"^[0-9]+(?:\.[0-9]+)?[smhd]?$")

def is_stop(i):
    if quoted[i]:
        return False
    return tokens[i] in separators

def is_redirect(i):
    if quoted[i]:
        return False
    return redirect_re.match(tokens[i]) is not None

def unsafe_at(i):
    if quoted[i]:
        return False
    return unsafe(tokens[i])

def is_assignment(tok):
    return re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", tok) is not None

def is_gh(tok):
    return tok == "gh" or tok.endswith("/gh")

def command_boundary(i):
    """True when token i is where a command word can start.

    `if` and an assignment count only in that position, so `echo if gh pr
    merge 77` does not see a merge. `if gh pr merge 77; then` still does.
    """
    at = True
    reserved = {"if", "then", "elif", "else", "while", "until", "do", "time", "!", "{", "}", "(", ")"}
    for k in range(i):
        if not quoted[k] and tokens[k] in separators:
            at = True
            continue
        if at and not quoted[k] and (tokens[k] in reserved or is_assignment(tokens[k])):
            continue
        at = False
    return at

def wrapper_command(i):
    """True for `timeout 60 gh` and `timeout --foreground 60 gh`."""
    j = i - 1
    if j >= 0 and duration_re.match(tokens[j]):
        j -= 1
    while j >= 0 and tokens[j].startswith("-") and tokens[j] != "-":
        j -= 1
    return j >= 0 and tokens[j] == "timeout" and command_boundary(j)

start = None
gh_at = None
for i, tok in enumerate(tokens):
    if (
        is_gh(tok)
        and not quoted[i]
        and i + 2 < len(tokens)
        and tokens[i + 1] == "pr"
        and tokens[i + 2] == "merge"
        and (command_boundary(i) or wrapper_command(i))
    ):
        gh_at = i
        start = i + 3
        break
if start is None:
    sys.stdout.write("status=skip\n")
    raise SystemExit(0)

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
BRANCH_RE = re.compile(r"^[A-Za-z0-9_+][A-Za-z0-9._+/-]*$")
REPO_RE = re.compile(r"^(?:[A-Za-z0-9.-]+/)?[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")

def unsafe(tok):
    return ("$" in tok) or ("`" in tok) or ("\n" in tok)

# GH_REPO=other/repo gh pr merge 77 selects that repository. A value this
# parser cannot trust (empty, expanded, or not a repo) skips the record.
# Other assignments, such as GH_PROMPT_DISABLED=1, stay prefixes only.
repo_from_env = ""
k = gh_at - 1
while k >= 0:
    prev = tokens[k]
    if is_assignment(prev) and not quoted[k]:
        name, _, val = prev.partition("=")
        if name == "GH_REPO":
            if unsafe(val) or not REPO_RE.match(val or ""):
                sys.stdout.write("status=skip\n")
                raise SystemExit(0)
            repo_from_env = val
            break
        k -= 1
        continue
    if prev == "timeout" or duration_re.match(prev) or (prev.startswith("-") and prev != "-"):
        k -= 1
        continue
    break

repo = ""
delete_branch = False
help_flag = False
selector = ""
kind = ""
seen = False
ambiguous = False
j = start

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

def bool_value(attached):
    if attached is None or attached == "" or attached.lower() in ("true", "1"):
        return True
    if attached.lower() in ("false", "0"):
        return False
    return None

def apply_flag(name, attached, consume_next):
    """Record one flag. consume_next is true when the value is the next word."""
    global delete_branch, help_flag, repo, ambiguous, j
    if name in ("--delete-branch", "-d"):
        val = bool_value(attached)
        if val is None:
            ambiguous = True
            return
        delete_branch = val
    if name in ("--help", "-h"):
        val = True if attached is None else bool_value(attached)
        if val is None:
            ambiguous = True
            return
        help_flag = val
    if name in TAKES:
        if attached is None:
            j += 1
            if j >= len(tokens) or is_stop(j) or is_redirect(j):
                ambiguous = True
                return
            attached = tokens[j]
            if unsafe_at(j):
                ambiguous = True
                return
            consume_next = True
        if TAKES[name] == "repo":
            if not REPO_RE.match(attached or ""):
                ambiguous = True
                return
            repo = attached
    elif name not in BOOLS and name not in ("--help", "-h", "--delete-branch", "-d"):
        ambiguous = True
    if consume_next:
        return
    return

while j < len(tokens):
    tok = tokens[j]
    if is_redirect(j):
        # A here-document body was removed while tokenizing. It has no
        # target word left in the token list.
        if "<<" in tok:
            j += 1
            continue
        j += 1
        if j >= len(tokens) or is_stop(j) or is_redirect(j):
            ambiguous = True
            break
        j += 1
        continue
    if is_stop(j) or unsafe_at(j):
        if unsafe_at(j):
            ambiguous = True
        break
    if tok == "--" and not quoted[j]:
        j += 1
        while j < len(tokens) and not is_stop(j):
            if unsafe_at(j):
                ambiguous = True
                break
            take_selector(tokens[j])
            j += 1
        break
    if tok.startswith("-") and tok != "-" and not quoted[j]:
        if tok.startswith("--"):
            name, eq, val = tok.partition("=")
            attached = val if eq else None
            apply_flag(name, attached, False)
            if ambiguous:
                break
        else:
            cluster = tok[1:]
            while cluster and not ambiguous:
                name = "-" + cluster[0]
                cluster = cluster[1:]
                attached = None
                if cluster.startswith("="):
                    attached = cluster[1:]
                    cluster = ""
                elif name in TAKES and cluster:
                    attached = cluster
                    cluster = ""
                apply_flag(name, attached, False)
        j += 1
        continue
    take_selector(tok)
    j += 1

if ambiguous or (seen and not kind) or help_flag:
    sys.stdout.write("status=skip\n")
    raise SystemExit(0)
if not repo and repo_from_env:
    repo = repo_from_env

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

def cwd_uncertain():
    """True when a cd or pushd before gh makes the payload directory wrong."""
    at = True
    reserved = {"if", "then", "elif", "else", "while", "until", "do", "time", "!", "{", "}", "(", ")"}
    for k in range(gh_at):
        if not quoted[k] and tokens[k] in separators:
            at = True
            continue
        if at and not quoted[k] and tokens[k] in ("command", "builtin"):
            continue
        if at and not quoted[k] and tokens[k] in ("cd", "pushd"):
            return True
        if at and not quoted[k] and (tokens[k] in reserved or is_assignment(tokens[k])):
            continue
        at = False
    return False

if kind in ("number", "branch", "implicit") and not repo and cwd_uncertain():
    sys.stdout.write("status=skip\n")
    raise SystemExit(0)

sys.stdout.write(
    "status=ok\nkind=%s\nselector=%s\nexpect=%s\nrepo=%s\ndelete_branch=%s\n"
    % (kind, selector, expect, repo, "1" if delete_branch else "0")
)
PY
    ) || parsed="status=skip"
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
  elif _nopy_load "$command" && [[ "$nopy_repo_skip" == 0 ]] && [[ "${nopy_cwd:-0}" != 1 ]] && [[ "$nopy_merge" =~ ^([^[:space:]]*/)?gh[[:space:]]+pr[[:space:]]+merge[[:space:]]+([1-9][0-9]*)(.*) ]]; then
    # No Python: only a merge that starts a command. `echo gh pr merge 77`
    # does not. A bare number, or one that ends the command (`77||true`),
    # counts. `77-fix` is a branch. `77 --repo other/repo` belongs to that
    # repository, which this fallback cannot name, so it records nothing.
    # GH_REPO is forwarded when it is a plain owner/repo, and skipped when
    # it is not, so a checkout pull request is not recorded in its place.
    suffix="${BASH_REMATCH[3]}"
    # Spaces and tabs only. A newline is the next command, not more arguments.
    trimmed="${suffix#"${suffix%%[![:blank:]]*}"}"
    case "$trimmed" in
      ""|"||"*|"&&"*|";"*|"|"*|"&"*|$'\n'*)
        parse_status="ok"
        kind="number"
        selector="${BASH_REMATCH[2]}"
        expect="$selector"
        repo_arg="$nopy_repo"
        ;;
    esac
  elif _nopy_load "$command" && [[ "$nopy_repo_skip" == 0 ]] && [[ "$nopy_merge" =~ ^([^[:space:]]*/)?gh[[:space:]]+pr[[:space:]]+merge[[:space:]]+(https://[^[:space:]]+/pull/([1-9][0-9]*))($|[[:space:]]) ]]; then
    parse_status="ok"
    kind="url"
    selector="${BASH_REMATCH[2]}"
    expect="${BASH_REMATCH[3]}"
    repo_arg="$nopy_repo"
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
