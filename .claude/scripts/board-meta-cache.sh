#!/usr/bin/env bash
# board-meta-cache.sh — Round-scoped cache of issue titles and estimates for /board.
# catalog: backlog-pm — Round-scoped title and estimate cache for /board (`~/.claude/board-meta/<owner>-<repo>.json`): one round per file, keyed by session and dispatched_at; failed lookups and live PR status are never stored
#
# PURPOSE
#   A cold /board render looks up every row's title and estimate. This cache
#   keeps the successful lookups for the life of one round so a later render
#   of the same dispatched_at does not repeat them. A new round (a new
#   dispatched_at) drops the previous entries. The cache is never
#   authoritative: a miss, a corrupt file, or an I/O failure means the caller
#   does the live lookup.
#
# FILE
#   ${BOARD_META_DIR:-$HOME/.claude/board-meta}/<owner>-<repo>.json
#   {"version":1,"repo":"<owner>/<repo>","session":"<id>","dispatched_at":"<ISO>",
#    "issues":{"<n>":{"title":"...","estimate":{"text":"...","exit":0}}}}
#   `exit` is 0 (body), 1 (tier fallback), or 2 (unestimated). Empty titles
#   and estimate exits 3 and 4 are not stored. PR state, mergedAt, start
#   times, and freshness are not stored.
#
# USAGE
#   board-meta-cache.sh get  <owner/repo> --session S --dispatched-at ISO --issue N --field title|estimate
#   board-meta-cache.sh put  <owner/repo> --session S --dispatched-at ISO --issue N --title TEXT
#   board-meta-cache.sh put  <owner/repo> --session S --dispatched-at ISO --issue N --estimate-text TEXT --estimate-exit N
#   board-meta-cache.sh path <owner/repo>
#   board-meta-cache.sh --help | -h
#
# GET
#   title: the stored title, or no stdout on a miss.
#   estimate: "<exit><TAB><text>", or no stdout on a miss.
#   A missing, unreadable, corrupt, or other-repo file is a miss (exit 0).
#
# PUT
#   Stores one successful field and drops every other round in the file.
#   An empty title, an empty estimate, or an estimate exit outside 0..2
#   stores nothing and leaves the file unchanged (exit 0).
#
# EXIT STATUS
#   0  get (hit or miss) or put (stored or refused as not cacheable)
#   2  usage error
#   5  put could not create the directory, temp file, or replacement
#
# ENVIRONMENT
#   BOARD_META_DIR  directory holding the files (tests). Default
#                   $HOME/.claude/board-meta
#
set -uo pipefail
printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(basename "$0")" "${*//$'\n'/ }" \
  2>/dev/null >> "${HOME:-/tmp}/.claude/script-usage.log" || true

ME="board-meta-cache.sh"

print_help() {
  sed -n '/^# PURPOSE$/,/^$/{/^$/d;p;}' "$0" | sed 's/^# \{0,1\}//'
}

die() { local code="$1"; shift; printf '%s: %s\n' "$ME" "$*" >&2; exit "$code"; }
usage_err() { die 2 "$* (run with --help)"; }

cache_dir() {
  if [[ -n "${BOARD_META_DIR:-}" ]]; then
    printf '%s' "${BOARD_META_DIR%/}"
  elif [[ -n "${HOME:-}" ]]; then
    printf '%s/.claude/board-meta' "${HOME%/}"
  fi
}

repo_key() {
  [[ "$1" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage_err "expected <owner/repo>, got '$1'"
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

command -v jq >/dev/null 2>&1 || die 1 "jq not found"

case "${1:-}" in
  -h|--help) print_help; exit 0 ;;
  '') usage_err "missing verb (get, put, or path)" ;;
esac
verb="$1"
shift

repo=""
session=""
dispatched=""
issue=""
field=""
title=""
est_text=""
est_exit=""
have_title=false
have_est=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) print_help; exit 0 ;;
    --session)
      [[ $# -ge 2 ]] || usage_err "--session needs a value"
      session="$2"; shift 2 ;;
    --dispatched-at)
      [[ $# -ge 2 ]] || usage_err "--dispatched-at needs an ISO-8601 UTC timestamp"
      dispatched="$2"; shift 2 ;;
    --issue)
      [[ $# -ge 2 ]] || usage_err "--issue needs an issue number"
      issue="${2#\#}"; shift 2 ;;
    --field)
      [[ $# -ge 2 ]] || usage_err "--field needs title or estimate"
      field="$2"; shift 2 ;;
    --title)
      [[ $# -ge 2 ]] || usage_err "--title needs a value"
      title="$2"; have_title=true; shift 2 ;;
    --estimate-text)
      [[ $# -ge 2 ]] || usage_err "--estimate-text needs a value"
      est_text="$2"; have_est=true; shift 2 ;;
    --estimate-exit)
      [[ $# -ge 2 ]] || usage_err "--estimate-exit needs a number"
      est_exit="$2"; shift 2 ;;
    -*) usage_err "unknown flag $1" ;;
    *)
      [[ -z "$repo" ]] || usage_err "unexpected argument $1"
      repo=$(repo_key "$1") || exit 2
      shift ;;
  esac
done

[[ -n "$repo" ]] || usage_err "$verb needs <owner/repo>"

DIR=$(cache_dir)
FILE=""
if [[ -n "$DIR" ]]; then
  FILE="$DIR/${repo%%/*}-${repo#*/}.json"
fi

iso_ok() {
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

session_ok() {
  [[ "$1" =~ ^[A-Za-z0-9_.:-]+$ && "$1" != default && "$1" != null ]]
}

require_round() {
  session_ok "$session" || usage_err "--session must be a dispatch session id"
  iso_ok "$dispatched" || usage_err "--dispatched-at must be YYYY-MM-DDTHH:MM:SSZ"
  [[ "$issue" =~ ^[1-9][0-9]{0,9}$ ]] || usage_err "--issue must be an issue number"
}

# load_doc — prints JSON or the literal word miss. Never fails the caller.
load_doc() {
  local content
  if [[ -z "$FILE" || ! -f "$FILE" || ! -r "$FILE" ]]; then
    printf '%s' miss
    return 0
  fi
  content=$(jq -c '
    if type == "object" and (.repo | type) == "string"
       and (.session | type) == "string"
       and (.dispatched_at | type) == "string"
       and (.issues | type) == "object"
    then . else error("shape") end' "$FILE" 2>/dev/null) || { printf '%s' miss; return 0; }
  if [[ "$(printf '%s' "$content" | jq -r '.repo' | tr '[:upper:]' '[:lower:]')" != "$repo" ]]; then
    printf '%s' miss
    return 0
  fi
  printf '%s' "$content"
}

case "$verb" in
  path)
    [[ -n "$FILE" ]] || die 5 "neither BOARD_META_DIR nor HOME is set — no cache location"
    printf '%s\n' "$FILE"
    ;;

  get)
    require_round
    [[ "$field" == title || "$field" == estimate ]] || usage_err "--field must be title or estimate"
    doc=$(load_doc)
    if [[ "$doc" == miss ]]; then
      exit 0
    fi
    if [[ "$(printf '%s' "$doc" | jq -r '.session')" != "$session" || "$(printf '%s' "$doc" | jq -r '.dispatched_at')" != "$dispatched" ]]; then
      exit 0
    fi
    if [[ "$field" == title ]]; then
      printf '%s' "$doc" | jq -r --arg n "$issue" '.issues[$n].title // empty | select(type == "string" and length > 0)'
    else
      printf '%s' "$doc" | jq -r --arg n "$issue" '
        (.issues[$n].estimate) as $e
        | if ($e | type) == "object" and ($e.exit == 0 or $e.exit == 1 or $e.exit == 2)
             and ($e.text | type) == "string" and ($e.text | length) > 0
          then "\($e.exit)\t\($e.text)" else empty end'
    fi
    ;;

  put)
    require_round
    [[ -n "$FILE" ]] || die 5 "neither BOARD_META_DIR nor HOME is set — the lookup was not cached"
    if [[ "$have_title" == true && "$have_est" == true ]]; then
      usage_err "put stores one field per call"
    fi
    if [[ "$have_title" == false && "$have_est" == false ]]; then
      usage_err "put needs --title or --estimate-text with --estimate-exit"
    fi
    if [[ "$have_est" == true && ! "$est_exit" =~ ^[0-9]+$ ]]; then
      usage_err "--estimate-exit needs a whole number"
    fi
    # Not cacheable: say nothing and leave the file alone.
    if [[ "$have_title" == true && -z "$title" ]]; then
      exit 0
    fi
    if [[ "$have_est" == true ]]; then
      case "$est_exit" in
        0|1|2) ;;
        *) exit 0 ;;
      esac
      [[ -n "$est_text" ]] || exit 0
    fi
    doc=$(load_doc)
    if [[ "$doc" == miss ]]; then
      doc='{"version":1,"repo":"'"$repo"'","session":"'"$session"'","dispatched_at":"'"$dispatched"'","issues":{}}'
    fi
    if [[ "$have_title" == true ]]; then
      next=$(printf '%s' "$doc" | jq -c --arg repo "$repo" --arg session "$session" --arg at "$dispatched" --arg n "$issue" --arg title "$title" '
        if .session == $session and .dispatched_at == $at then . else {version:1, repo:$repo, session:$session, dispatched_at:$at, issues:{}} end
        | .repo = $repo
        | .issues[$n].title = $title') || die 5 "cannot build the cache record"
    else
      next=$(printf '%s' "$doc" | jq -c --arg repo "$repo" --arg session "$session" --arg at "$dispatched" --arg n "$issue" --arg text "$est_text" --argjson code "$est_exit" '
        if .session == $session and .dispatched_at == $at then . else {version:1, repo:$repo, session:$session, dispatched_at:$at, issues:{}} end
        | .repo = $repo
        | .issues[$n].estimate = {text:$text, exit:$code}') || die 5 "cannot build the cache record"
    fi
    mkdir -p "$DIR" 2>/dev/null || die 5 "cannot create $DIR"
    TMP=$(mktemp "$DIR/.board-meta.XXXXXX" 2>/dev/null) || die 5 "cannot create a temp file in $DIR"
    trap 'rm -f "$TMP"' EXIT
    printf '%s\n' "$next" > "$TMP" || die 5 "cannot write the temp file"
    chmod 600 "$TMP" 2>/dev/null || true
    mv -f "$TMP" "$FILE" || die 5 "cannot replace $FILE"
    trap - EXIT
    ;;

  *) usage_err "unknown verb '$verb'" ;;
esac
