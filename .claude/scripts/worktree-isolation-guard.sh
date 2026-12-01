#!/usr/bin/env bash
# catalog: trust-worktree-repo — Accept a Bash command whose paths stay inside a worktree and reject one that resolves outside it
# Test-only model of the command shape /wrap Step 2.5 runs; no skill runs it
# at runtime. The harness classifier is external and is not this script. This script fails closed:
# a command it cannot tokenize, or any path operand that resolves outside
# the worktree, is refused. A symlink is followed to its target, so a link
# whose own name stays inside does not count when the target does not. The
# executable itself (argv0) may live outside the worktree; that is the plain
# script call issue #1411 allows. git -C, --repo and --repo-path are path
# operands and are not. --bound-root (bound-main-sync.sh) is an identity
# value the helper compares with the root it resolves from --repo-path, so
# its operand may lie outside. A child body such as bash -c is not inspected; that
# is the harness limit, and bash <file> remains the allowed multi-command shape.
#
# USAGE
#   worktree-isolation-guard.sh --worktree ABSOLUTE_DIR --command COMMAND
#
# EXIT STATUS
#   0  Every path operand stays inside the worktree.
#   1  Refused: a path leaves the worktree, or the command is too complex
#      to verify that it stays inside the worktree.
#   2  Usage error.
set -uo pipefail

refuse() {
  printf 'worktree-isolation-guard: %s\n' "$1" >&2
  exit 1
}

usage_error() {
  printf 'worktree-isolation-guard: %s\n' "$1" >&2
  exit 2
}

worktree=""
command_text=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
        { printf '%s: --help header extraction produced no output\n' "worktree-isolation-guard.sh" >&2; exit 70; }
      exit 0
      ;;
    --worktree)
      [[ $# -ge 2 ]] || usage_error "--worktree requires a value"
      worktree="$2"
      shift 2
      ;;
    --worktree=*) worktree="${1#--worktree=}"; shift ;;
    --command)
      [[ $# -ge 2 ]] || usage_error "--command requires a value"
      command_text="$2"
      shift 2
      ;;
    --command=*) command_text="${1#--command=}"; shift ;;
    *) usage_error "unknown argument: $1" ;;
  esac
done

[[ -n "$worktree" && -d "$worktree" ]] || usage_error "--worktree must be an existing directory"
[[ -n "$command_text" ]] || usage_error "--command is required"
WORKTREE_PHYS=$(cd "$worktree" && pwd -P) || usage_error "--worktree is not readable"

# Globals shared with expand_var: i, command_text, token, quote_mode.
TOKENS=()
token=""
quote_mode="unquoted"
i=0

expand_var() {
  local name="" c value
  i=$((i + 1))
  [[ $i -lt ${#command_text} ]] || return 1
  c=${command_text:i:1}
  if [[ "$c" == "{" ]]; then
    i=$((i + 1))
    while [[ $i -lt ${#command_text} ]]; do
      c=${command_text:i:1}
      [[ "$c" == "}" ]] && break
      name+="$c"
      i=$((i + 1))
    done
    [[ "$c" == "}" && "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  else
    [[ "$c" =~ [A-Za-z_] ]] || return 1
    name="$c"
    i=$((i + 1))
    while [[ $i -lt ${#command_text} ]]; do
      c=${command_text:i:1}
      [[ "$c" =~ [A-Za-z0-9_] ]] || break
      name+="$c"
      i=$((i + 1))
    done
    i=$((i - 1))
  fi
  value="${!name-}"
  case "$value" in
    *';'*|*'&'*|*'|'*|*'`'*|*'$('*|*$'\n'*) return 1 ;;
  esac
  if [[ "$quote_mode" == unquoted && "$value" == *[[:space:]]* ]]; then
    return 1
  fi
  token+="$value"
  return 0
}

tokenize() {
  local c len started=0
  TOKENS=()
  token=""
  quote_mode="unquoted"
  while [[ "$command_text" == *$'\n' ]]; do
    command_text=${command_text%$'\n'}
  done
  len=${#command_text}
  i=0
  while [[ $i -lt $len ]]; do
    c=${command_text:i:1}
    case "$quote_mode" in
      unquoted)
        case "$c" in
          ' '|$'\t'|$'\r')
            if [[ "$started" -eq 1 ]]; then
              TOKENS+=("$token")
              token=""
              started=0
            fi
            ;;
          "'") quote_mode=single; started=1 ;;
          '"') quote_mode=double; started=1 ;;
          '$')
            started=1
            expand_var || return 1
            ;;
          \\)
            i=$((i + 1))
            [[ $i -lt $len ]] || return 1
            token+="${command_text:i:1}"
            started=1
            ;;
          '`'|'('|')'|';'|'|'|'&'|'<'|'>'|'*'|'?'|'['|']'|'{'|'}'|$'\n')
            return 1
            ;;
          *) token+="$c"; started=1 ;;
        esac
        ;;
      single)
        if [[ "$c" == "'" ]]; then quote_mode=unquoted
        else token+="$c"; fi
        ;;
      double)
        case "$c" in
          '"') quote_mode=unquoted ;;
          '$') expand_var || return 1 ;;
          \\)
            i=$((i + 1))
            [[ $i -lt $len ]] || return 1
            c=${command_text:i:1}
            case "$c" in
              '$'|'"'|\\|'`') token+="$c" ;;
              *) return 1 ;;
            esac
            ;;
          '`') return 1 ;;
          *) token+="$c" ;;
        esac
        ;;
    esac
    i=$((i + 1))
  done
  [[ "$quote_mode" == unquoted ]] || return 1
  if [[ "$started" -eq 1 ]]; then
    TOKENS+=("$token")
  fi
  [[ ${#TOKENS[@]} -gt 0 ]]
}

path_inside() {
  local path="$1" physical="" parent base target hops=0
  [[ -n "$path" && "$path" != *$'\n'* ]] || return 1
  if [[ "$path" != /* ]]; then
    path="$WORKTREE_PHYS/$path"
  fi
  while [[ -L "$path" ]]; do
    hops=$((hops + 1))
    [[ "$hops" -le 40 ]] || return 1
    target=$(readlink "$path") || return 1
    [[ -n "$target" && "$target" != *$'\n'* ]] || return 1
    if [[ "$target" == /* ]]; then
      path="$target"
    else
      path="$(dirname "$path")/$target"
    fi
  done
  if [[ -d "$path" ]]; then
    physical=$(cd "$path" && pwd -P) || return 1
  elif [[ -e "$path" ]]; then
    parent=$(cd "$(dirname "$path")" && pwd -P) || return 1
    base=$(basename "$path")
    physical="$parent/$base"
  else
    return 1
  fi
  [[ "$physical" == "$WORKTREE_PHYS" || "$physical" == "$WORKTREE_PHYS"/* ]]
}

require_inside() {
  path_inside "$1" || refuse "path leaves the worktree: $1"
}

if ! tokenize; then
  refuse "too complex to verify that it stays inside the worktree"
fi

n=${#TOKENS[@]}
idx=0
while [[ $idx -lt $n ]]; do
  t=${TOKENS[$idx]}
  [[ "$t" == *=* && "$t" != -* ]] || break
  key=${t%%=*}
  val=${t#*=}
  if [[ "$key" == GIT_DIR || "$key" == GIT_WORK_TREE ]]; then
    require_inside "$val"
  fi
  idx=$((idx + 1))
done
[[ $idx -lt $n ]] || refuse "too complex to verify that it stays inside the worktree"

cmd=${TOKENS[$idx]}
idx=$((idx + 1))
if [[ "$cmd" == "cd" || "$cmd" == */cd ]]; then
  [[ $idx -lt $n ]] || refuse "too complex to verify that it stays inside the worktree"
  require_inside "${TOKENS[$idx]}"
  idx=$((idx + 1))
fi

while [[ $idx -lt $n ]]; do
  t=${TOKENS[$idx]}
  case "$t" in
    --bound-root)
      # Compared with the root resolved from --repo-path; never a target on
      # its own, so it may name the physical root outside the worktree.
      idx=$((idx + 1))
      [[ $idx -lt $n ]] || refuse "too complex to verify that it stays inside the worktree"
      ;;
    --bound-root=*) ;;
    -C|--git-dir|--work-tree|--repo|--repo-path)
      idx=$((idx + 1))
      [[ $idx -lt $n ]] || refuse "too complex to verify that it stays inside the worktree"
      require_inside "${TOKENS[$idx]}"
      ;;
    --git-dir=*|--work-tree=*|--repo=*|--repo-path=*)
      require_inside "${t#*=}"
      ;;
    -C?*)
      require_inside "${t#-C}"
      ;;
    *://*) ;;
    /*|.|..|./*|../*|*/*)
      [[ "$t" == -* ]] || require_inside "$t"
      ;;
  esac
  idx=$((idx + 1))
done

exit 0
