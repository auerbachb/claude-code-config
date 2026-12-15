#!/usr/bin/env bash
# env-names.sh — Print the variable NAMES in a .env file, never the values.
# catalog: utilities — Print the variable names (never values) a .env file defines, or check one name is set (Issue #2803)
#
# PURPOSE
#   Agents are denied reads of real .env files (global-settings.json
#   permissions.deny, Issue #2803), because a value read once sits in the
#   transcript for good. Some work still needs to know whether a variable is
#   defined, for example to prove an owner task done. This helper answers that
#   without the value ever reaching stdout or stderr.
#
# USAGE
#   env-names.sh [FILE]              # list names defined in FILE (default ./.env)
#   env-names.sh [FILE] --has NAME   # exit 0 when NAME has a non-empty value, else 1
#
# OUTPUT
#   One name per line, in file order, `export ` prefix stripped. Comments,
#   blank lines and malformed lines are skipped. Values are never printed.
#
# EXIT CODES
#   0  listed, or --has NAME is set to a non-empty value
#   1  --has NAME is absent or empty
#   2  usage error, or FILE missing/unreadable

set -euo pipefail

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; }

file=".env"
want=""
file_set=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --has)
      [[ $# -ge 2 && -n "$2" ]] || { echo "env-names.sh: --has needs a NAME" >&2; exit 2; }
      want="$2"; shift 2 ;;
    -*) echo "env-names.sh: unknown option: $1" >&2; exit 2 ;;
    *)
      (( file_set == 0 )) || { echo "env-names.sh: only one FILE" >&2; exit 2; }
      file="$1"; file_set=1; shift ;;
  esac
done

[[ -f "$file" && -r "$file" ]] || { echo "env-names.sh: cannot read $file" >&2; exit 2; }

# awk prints names only. With --has it prints nothing and sets the exit status.
awk -v want="$want" -v sq="'" '
  /^[[:space:]]*(#|$)/ { next }
  {
    line = $0
    sub(/^[[:space:]]*export[[:space:]]+/, "", line)
    eq = index(line, "=")
    if (eq == 0) next
    name = substr(line, 1, eq - 1)
    sub(/[[:space:]]+$/, "", name)
    if (name !~ /^[A-Za-z_][A-Za-z0-9_]*$/) next
    if (want == "") { print name; next }
    if (name == want) {
      value = substr(line, eq + 1)
      gsub(/^[[:space:]]+/, "", value)
      q = substr(value, 1, 1)
      if (q == "\"" || q == sq) {
        # Quoted: the value is what lies between the opening quote and its match.
        rest = substr(value, 2)
        close_at = index(rest, q)
        value = (close_at > 0) ? substr(rest, 1, close_at - 1) : rest
      } else {
        # Unquoted: a # at the start or after whitespace begins a comment.
        if (q == "#") value = ""
        else sub(/[[:space:]]+#.*$/, "", value)
        gsub(/[[:space:]]+$/, "", value)
      }
      found = (value != "")
    }
  }
  END { if (want != "") exit(found ? 0 : 1) }
' "$file"
