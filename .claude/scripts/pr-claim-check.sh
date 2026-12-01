#!/usr/bin/env bash
# pr-claim-check.sh — Compare a PR's claim-holder line with each linked issue's winning claim (issue #2288).
# catalog: merge-gate-sequencing — PR-side claim gate: flags a PR opened on an issue another agent holds, or a PR that names no claim (CI runs it via pr-claim-check.yml)
#
# PURPOSE
#   Every pull request passes through GitHub, whichever agent wrote it. This
#   script answers one question for a PR: does the holder it names match the
#   holder of each issue it closes? It prints ONE JSON object and exits 0 for
#   every verdict. Only a usage error exits 2.
#
# VERDICTS (worst per-issue outcome wins, in this order)
#   foreign > unverifiable > no_claim_line > match > pass_unclaimed > skipped
#
#   Per-issue outcome (from the real issue-claim.sh --check --json):
#     unclaimed | stale         -> pass_unclaimed
#     claimed, holder digest == the PR's claim-holder line -> match
#     claimed, PR has no claim-holder line                 -> no_claim_line
#     claimed, digests differ                              -> foreign
#     unknown, not_found, closed issue, unreadable claim or PR line -> unverifiable
#     two different claim-holder lines in the PR body -> unverifiable (fails closed)
#   A claim-holder line counts only when it stands alone on its line, outside
#   code; a mention inside a sentence is ignored. Code is a GFM fence or an
#   indented code block. A fence opens and closes at most three columns from
#   the current container (column 0 at the root, or the list item content
#   column), so a fence nested under a list can sit at four or more absolute
#   spaces and still be code. A backtick opener whose info string holds a
#   backtick is not a fence. Indented code is a line four or more columns, or
#   a tab, past that container, and not a paragraph continuation. A closing
#   keyword indented only 0-3 columns from its container stays prose.
#   Block quotes, HTML blocks, setext headings, and the rule that only an
#   ordered list starting at 1 interrupts a paragraph are not modeled.
#   Overall skipped: a PR that is not open (pr_not_open: merged or closed, so
#   finished work never draws a comment), a bot author (bot_author), no closing
#   keyword (no_linked_issue), or closing keywords that all name another
#   repository (cross_repo_issue).
#   PR state policy: closed -> skipped/pr_not_open; open -> continue; a missing
#   or unexpected state -> unverifiable/pr_read_failed (never a silent skip).
#
# CROSS-REPOSITORY KEYWORDS
#   A keyword such as `Closes owner/name#12` that names another repository is
#   NOT verified: the workflow token may not read that repository. It is listed
#   in `skipped_references` ({repo, issue, reason: cross_repo_issue}). It never
#   hides a local outcome: with local issues present the local verdict stands.
#
# NEVER PRINTS THE RAW HOLDER
#   A foreign result names the holder's provider, device and label only. The
#   raw holder token can carry a hostname and a path, so it never leaves this
#   script, not even on stderr.
#
# --report MODE (used by pr-claim-check.yml)
#   Also maps the verdict to CI: match, pass_unclaimed and skipped pass
#   silently; no_claim_line and unverifiable pass with a ::warning::; foreign
#   fails (exit 1) with a ::error::. no_claim_line, unverifiable and foreign
#   post one PR comment, and only when a comment with the same hidden marker
#   (<!-- pr-claim-check:<verdict>:<issues> -->) is not already on the PR.
#
# USAGE
#   pr-claim-check.sh <PR> [--repo OWNER/NAME] [--report]
#   pr-claim-check.sh --help | -h
#
# DEPENDENCIES
#   gh (authenticated), jq, issue-claim.sh (same directory), and shasum or
#   sha256sum. Reads only; --report also writes one PR comment per new outcome.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ISSUE_CLAIM="$SCRIPT_DIR/issue-claim.sh"

usage() {
  cat <<'USAGE'
Usage: pr-claim-check.sh <PR> [--repo OWNER/NAME] [--report]
       pr-claim-check.sh --help | -h

Prints one JSON object describing the PR's claim verdict. Exit 0 for every
verdict; exit 2 for a usage error.

--repo OWNER/NAME  Act on this repository (default: the current checkout).
--report           CI mode: map the verdict to annotations, a step summary,
                   one deduplicated PR comment, and an exit status (foreign
                   exits 1, every other verdict exits 0).
USAGE
}

usage_err() {
  echo "pr-claim-check.sh: $1" >&2
  usage >&2
  exit 2
}

PR=""
REPO=""
REPORT=0
# Linked issues; set before any exit path so report_outcome never reads an
# unset (set -u abort) or an inherited environment value.
LINKED=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --repo)
      [[ $# -ge 2 ]] || usage_err "--repo needs a value"
      REPO="$2"; shift 2 ;;
    --repo=*) REPO="${1#--repo=}"; shift ;;
    --report) REPORT=1; shift ;;
    -*) usage_err "unknown flag: $1" ;;
    *)
      [[ -z "$PR" ]] || usage_err "unexpected extra argument: $1"
      PR="$1"; shift ;;
  esac
done

[[ -n "$PR" ]] || usage_err "missing PR number"
[[ "$PR" =~ ^[1-9][0-9]*$ ]] || usage_err "PR number must be a positive integer"
if [[ -n "$REPO" ]]; then
  [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || usage_err "--repo must be OWNER/NAME"
fi

TMPD="$(mktemp -d 2>/dev/null)" || {
  # Never a silent clean pass: in CI mode say ownership is unverified.
  if [[ "$REPORT" -eq 1 ]]; then
    echo "::warning::pr-claim-check: could not verify ownership (temporary directory unavailable); this check passes with a warning, not as a match"
  fi
  echo '{"verdict":"unverifiable","reason":"tempdir_unavailable","claim_line":false,"issues":[]}'
  exit 0
}
trap 'rm -rf "$TMPD"' EXIT

# digest_hex <text> <n>: first n hex chars of a SHA-256. Fails closed.
digest_hex() {
  local d=""
  if command -v shasum >/dev/null 2>&1; then
    d="$(printf '%s' "$1" | shasum -a 256 2>/dev/null | cut -c1-64)"
  elif command -v sha256sum >/dev/null 2>&1; then
    d="$(printf '%s' "$1" | sha256sum 2>/dev/null | cut -c1-64)"
  fi
  [[ -n "$d" ]] || return 1
  printf '%s' "${d:0:$2}"
}

# canonical_holder <raw>: the claim-holder value for a raw holder (see pr-claim-line.sh).
canonical_holder() {
  if [[ "$1" =~ ^h-[0-9a-f]{12}$ ]]; then
    printf '%s' "$1"
    return 0
  fi
  local d
  d="$(digest_hex "$1" 12)" || return 1
  printf 'h-%s' "$d"
}

# rank <verdict>: higher is worse. Used to pick the overall verdict.
rank() {
  case "$1" in
    foreign) echo 5 ;;
    unverifiable) echo 4 ;;
    no_claim_line) echo 3 ;;
    match) echo 2 ;;
    pass_unclaimed) echo 1 ;;
    *) echo 0 ;;
  esac
}

# finish <verdict> <reason> <claim_line true|false> <issues-json-array> : print the result object.
RESULT_REPO="${REPO:-unknown}"
finish() {
  OVERALL="$1"; OVERALL_REASON="$2"
  jq -cn \
    --argjson skipped "$(skipped_refs_json)" \
    --argjson pr "$PR" \
    --arg repo "$RESULT_REPO" \
    --arg verdict "$1" \
    --arg reason "$2" \
    --argjson claim_line "$3" \
    --argjson issues "$4" \
    '{pr: $pr, repo: $repo, verdict: $verdict, reason: $reason, claim_line: $claim_line, issues: $issues, skipped_references: $skipped}'
  # Every exit path (including unverifiable early exits) goes through the CI
  # mapping, so a failed read warns in --report mode instead of passing silently.
  if [[ "$REPORT" -eq 1 ]]; then
    report_outcome
  fi
  exit 0
}

# Cross-repository closing keywords collect here as "repo#N" (lowercase repo).
SKIPPED_REFS=()
LINKED=""
skipped_refs_json() {
  if [[ "${#SKIPPED_REFS[@]}" -eq 0 ]]; then
    printf '[]'
    return 0
  fi
  printf '%s\n' "${SKIPPED_REFS[@]}" | jq -R -s -c \
    'split("\n") | map(select(length > 0) | capture("^(?<repo>.+)#(?<issue>[0-9]+)$")
       | {repo: .repo, issue: (.issue | tonumber), reason: "cross_repo_issue"})' 2>/dev/null || printf '[]'
}

# Issue objects accumulate here as JSON texts, joined into an array at the end.
ISSUE_OBJS=()
issues_json() {
  if [[ "${#ISSUE_OBJS[@]}" -eq 0 ]]; then
    printf '[]'
  else
    local IFS=','
    printf '[%s]' "${ISSUE_OBJS[*]}"
  fi
}

# add_issue <issue> <outcome> <reason> [provider device label]
add_issue() {
  local obj
  obj="$(jq -cn --argjson n "$1" --arg o "$2" --arg r "$3" \
    --arg p "${4:-}" --arg d "${5:-}" --arg l "${6:-}" \
    '{issue: $n, outcome: $o, reason: $r}
     + (if $o == "foreign" then {provider: (if $p == "" then null else $p end),
                                  device: (if $d == "" then null else $d end),
                                  label: (if $l == "" then null else $l end)} else {} end)')"
  ISSUE_OBJS+=("$obj")
}

main() {
# ---- 1. Resolve the repository ------------------------------------------------
if [[ -z "$REPO" ]]; then
  REPO="$(gh repo view --json nameWithOwner 2>/dev/null | jq -r '.nameWithOwner // ""' 2>/dev/null)" || REPO=""
  RESULT_REPO="${REPO:-unknown}"
  if [[ -z "$REPO" ]]; then
    finish unverifiable repo_unresolved false '[]'
    exit 0
  fi
fi
RESULT_REPO="$REPO"

# ---- 2. Read the PR -----------------------------------------------------------
if ! gh api "repos/$REPO/pulls/$PR" >"$TMPD/pr.json" 2>"$TMPD/err"; then
  finish unverifiable pr_read_failed false '[]'
  exit 0
fi
# A merged or closed PR is finished work: stop before anything else so an edit
# to its description can never post a comment. The API reports both merged and
# unmerged PRs as "closed". Anything but open/closed is an unreadable state.
PR_STATE="$(jq -r '.state // ""' "$TMPD/pr.json" 2>/dev/null)" || PR_STATE=""
case "$PR_STATE" in
  closed) finish skipped pr_not_open false '[]'; exit 0 ;;
  open) ;;
  *) finish unverifiable pr_read_failed false '[]'; exit 0 ;;
esac
AUTHOR="$(jq -r '.user.login // ""' "$TMPD/pr.json" 2>/dev/null)" || AUTHOR=""
AUTHOR_TYPE="$(jq -r '.user.type // ""' "$TMPD/pr.json" 2>/dev/null)" || AUTHOR_TYPE=""
if [[ -z "$AUTHOR" ]] || ! jq -e '.body == null or (.body | type == "string")' "$TMPD/pr.json" >/dev/null 2>&1; then
  finish unverifiable pr_read_failed false '[]'
  exit 0
fi
case "$AUTHOR" in
  *'[bot]') AUTHOR_TYPE="Bot" ;;
esac
if [[ "$AUTHOR_TYPE" == "Bot" ]]; then
  finish skipped bot_author false '[]'
  exit 0
fi

jq -r '.body // ""' "$TMPD/pr.json" >"$TMPD/body.md"

# strip_body <keep_comments 0|1> <infile> <outfile>: drop fenced and indented
# code (and, when keep_comments is 0, HTML comments) so neither can carry a
# keyword or a claim line the author did not mean. Fences are relative to the
# current list-item content column, not only column 0. A keyword indented
# only 0-3 columns from that container, including paragraph continuation,
# stays visible. Block quotes, HTML blocks, setext headings, and the
# ordered-list paragraph-interruption rule are not modeled.
strip_body() {
  awk -v keep="$1" '
    # Columns are 0-based. Tabs advance to the next multiple of 4.
    # lcol[1..depth] is the content column of each open list item.
    BEGIN { fence = 0; fch = ""; flen = 0; fcol = 0; com = 0
            para = 0; icode = 0; depth = 0 }
    function is_blank_line(s,    i, n, c) {
      n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c != " " && c != "\t") return 0
      }
      return 1
    }
    # IND is the column of the first non-space; REST is the text from there.
    function measure_at(s, startcol,    i, n, col, ch) {
      n = length(s)
      col = startcol
      i = 1
      while (i <= n) {
        ch = substr(s, i, 1)
        if (ch == " ") { col++; i++ }
        else if (ch == "\t") { col += 4 - (col % 4); i++ }
        else break
      }
      IND = col
      if (i > n) { BLANK = 1; REST = "" }
      else { BLANK = 0; REST = substr(s, i) }
    }
    function is_thematic(rest,    i, n, ch, c, seen) {
      n = length(rest)
      if (n < 3) return 0
      ch = substr(rest, 1, 1)
      if (ch != "-" && ch != "_" && ch != "*") return 0
      seen = 0
      for (i = 1; i <= n; i++) {
        c = substr(rest, i, 1)
        if (c == ch) seen++
        else if (c != " " && c != "\t") return 0
      }
      return (seen >= 3)
    }
    function is_atx(rest,    i, n, c) {
      n = length(rest)
      i = 1
      while (i <= n && i <= 6 && substr(rest, i, 1) == "#") i++
      if (i == 1) return 0
      if (i <= n && substr(rest, i, 1) == "#") return 0
      if (i > n) return 1
      c = substr(rest, i, 1)
      return (c == " " || c == "\t")
    }
    function is_fence_opener(rest,    i, n, ch, fl, info) {
      n = length(rest)
      if (n < 3) return 0
      ch = substr(rest, 1, 1)
      if (ch != "`" && ch != "~") return 0
      i = 1
      while (i <= n && substr(rest, i, 1) == ch) i++
      fl = i - 1
      if (fl < 3) return 0
      info = substr(rest, i)
      if (ch == "`" && index(info, "`") > 0) return 0
      OFCH = ch
      OFLEN = fl
      return 1
    }
    function is_fence_closer(rest,    i, n, ch) {
      n = length(rest)
      i = 1
      while (i <= n && substr(rest, i, 1) == fch) i++
      if (i - 1 < flen) return 0
      while (i <= n) {
        ch = substr(rest, i, 1)
        if (ch != " " && ch != "\t") return 0
        i++
      }
      return 1
    }
    # A marker at text_col. Sets L_CONTENT, L_TEXT, L_REL. 1-4 columns of
    # padding belong to the marker; 5 or more leave the extra columns as content.
    function parse_list(text, text_col,    n, i, ch, width, col_after, sp, add, pos, c, wcol, exceeded) {
      n = length(text)
      if (n < 1) return 0
      ch = substr(text, 1, 1)
      if (ch == "-" || ch == "+" || ch == "*") {
        width = 1
        i = 2
      } else if (ch >= "0" && ch <= "9") {
        i = 1
        while (i <= n && i <= 9 && substr(text, i, 1) >= "0" && substr(text, i, 1) <= "9") i++
        if (i > n) return 0
        if (substr(text, i, 1) >= "0" && substr(text, i, 1) <= "9") return 0
        ch = substr(text, i, 1)
        if (ch != "." && ch != ")") return 0
        width = i
        i++
      } else return 0
      col_after = text_col + width
      if (i > n) {
        L_CONTENT = col_after + 1
        L_TEXT = ""
        L_REL = 0
        return 1
      }
      ch = substr(text, i, 1)
      if (ch != " " && ch != "\t") return 0
      sp = 0
      pos = i
      exceeded = 0
      while (pos <= n) {
        ch = substr(text, pos, 1)
        if (ch == " ") add = 1
        else if (ch == "\t") add = 4 - ((col_after + sp) % 4)
        else break
        if (sp + add > 4) { exceeded = 1; break }
        sp += add
        pos++
      }
      if (exceeded) {
        L_CONTENT = col_after + 1
        wcol = col_after
        pos = i
        while (pos <= n) {
          c = substr(text, pos, 1)
          if (c != " " && c != "\t") break
          if (c == " ") wcol++
          else wcol += 4 - (wcol % 4)
          pos++
        }
        if (pos > n) L_TEXT = ""
        else L_TEXT = substr(text, pos)
        L_REL = wcol - L_CONTENT
        return 1
      }
      L_CONTENT = col_after + sp
      if (pos > n) { L_TEXT = ""; L_REL = 0 }
      else { L_TEXT = substr(text, pos); L_REL = 0 }
      return 1
    }
    # Would this outdented line start a block after lists deeper than it close?
    function would_interrupt(abs, rest,    d, c, rel) {
      d = depth
      while (d > 0 && lcol[d] > abs) d--
      c = 0
      if (d > 0) c = lcol[d]
      rel = abs - c
      if (rel > 3) return 0
      if (is_thematic(rest)) return 1
      if (is_atx(rest)) return 1
      if (index(rest, "<!--") == 1) return 1
      if (is_fence_opener(rest)) return 1
      if (parse_list(rest, abs)) return 1
      return 0
    }
    # Classify text whose first character sits rel columns past container.
    function classify_content(text, rel, container,    nt, nr, nc) {
      if (rel >= 4) {
        if (para) return "keep"
        icode = 1
        para = 0
        return "drop"
      }
      if (text == "") return "keep"
      if (is_thematic(text)) { para = 0; return "keep" }
      if (is_atx(text)) { para = 0; return "keep" }
      if (index(text, "<!--") == 1) { para = 0; return "keep" }
      if (is_fence_opener(text)) {
        fence = 1; fch = OFCH; flen = OFLEN; fcol = container
        para = 0; icode = 0
        return "drop"
      }
      if (parse_list(text, container + rel)) {
        nt = L_TEXT; nr = L_REL; nc = L_CONTENT
        depth++; lcol[depth] = nc
        para = 0; icode = 0
        return classify_content(nt, nr, nc)
      }
      para = 1
      return "keep"
    }
    function emit(line,    out, p) {
      if (keep == "1" || keep == 1) { print line; return }
      out = ""
      while (length(line) > 0) {
        if (com) {
          p = index(line, "-->")
          if (p == 0) { line = "" } else { line = substr(line, p + 3); com = 0 }
        } else {
          p = index(line, "<!--")
          if (p == 0) { out = out line; line = "" }
          else { out = out substr(line, 1, p - 1); line = substr(line, p + 4); com = 1 }
        }
      }
      print out
    }
    # A CRLF body ends lines in "\r\n"; drop the CR so a closing fence still closes.
    { sub(/\r$/, "") }
    {
      if (fence) {
        if (is_blank_line($0)) next
        measure_at($0, 0)
        if (BLANK) next
        if (IND < fcol) fence = 0
        else {
          if ((IND - fcol) <= 3 && is_fence_closer(REST)) fence = 0
          next
        }
      }
      if (icode) {
        if (is_blank_line($0)) next
        measure_at($0, 0)
        if (BLANK) next
        ccol = 0
        if (depth > 0) ccol = lcol[depth]
        if (IND >= ccol && (IND - ccol) >= 4) next
        icode = 0
      }
      if (is_blank_line($0)) { para = 0; emit($0); next }
      measure_at($0, 0)
      if (BLANK) { para = 0; emit($0); next }
      ccol = 0
      if (depth > 0) ccol = lcol[depth]
      if (IND < ccol) {
        if (para && !would_interrupt(IND, REST)) { emit($0); next }
        while (depth > 0 && lcol[depth] > IND) depth--
        ccol = 0
        if (depth > 0) ccol = lcol[depth]
      }
      if (classify_content(REST, IND - ccol, ccol) == "keep") emit($0)
    }' "$2" >"$3"
}

# ---- 3. Read the PR's claim-holder line ---------------------------------------
strip_body 1 "$TMPD/body.md" "$TMPD/body_fenced_only.md"
# Only a marker standing on its own line counts. A mention inside a sentence
# (for example a backticked example in the Decisions text) is prose, not a claim.
CLAIM_LINES="$(LC_ALL=C grep -E '^[[:space:]]*<!-- claim-holder:.*-->[[:space:]]*$' "$TMPD/body_fenced_only.md" 2>/dev/null || true)"
CLAIM_LINE_PRESENT=false
PR_HOLDER=""
MALFORMED=0
AMBIGUOUS=0
if [[ -n "$CLAIM_LINES" ]]; then
  CLAIM_LINE_PRESENT=true
  FIRST_LINE="$(printf '%s\n' "$CLAIM_LINES" | head -n 1)"
  if LC_ALL=C grep -qE '^[[:space:]]*<!-- claim-holder: h-[0-9a-f]{12} -->[[:space:]]*$' <<<"$FIRST_LINE"; then
    PR_HOLDER="$(printf '%s' "$FIRST_LINE" | LC_ALL=C grep -oE 'h-[0-9a-f]{12}')"
  else
    MALFORMED=1
  fi
  # Two different markers cannot say which holder this PR is for, so the check
  # fails closed (unverifiable) instead of guessing the first one.
  if [[ "$(printf '%s\n' "$CLAIM_LINES" | LC_ALL=C sort -u | wc -l | tr -d ' ')" -gt 1 ]]; then
    AMBIGUOUS=1
  fi
fi

# ---- 4. Linked issues from closing keywords -----------------------------------
strip_body 0 "$TMPD/body.md" "$TMPD/body_text.md"
KEYWORD_RE='(^|[^[:alnum:]_])(close[sd]?|fix(e[sd])?|resolve[sd]?)[[:space:]]*:?[[:space:]]*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[0-9]+'
REFS="$(LC_ALL=C grep -oiE "$KEYWORD_RE" "$TMPD/body_text.md" 2>/dev/null)" || REFS=""
REPO_LC="$(printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]')"
NUMS=""
while IFS= read -r REF; do
  [[ -n "$REF" ]] || continue
  # The reference is the last space- or colon-separated token: #N or owner/name#N.
  # The match ends in [owner/name]#N; whatever keyword or separator precedes it is ignored.
  [[ "$REF" =~ ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#([0-9]+)$ ]] || continue
  QUAL="${BASH_REMATCH[1]}"
  QUAL_LC="$(printf '%s' "$QUAL" | tr '[:upper:]' '[:lower:]')"
  # A reference qualified to another repository names an issue this check cannot
  # read: record it as skipped (cross_repo_issue) instead of dropping it silently.
  if [[ -n "$QUAL" && "$QUAL_LC" != "$REPO_LC" ]]; then
    XREF="$QUAL_LC#${BASH_REMATCH[2]}"
    case " ${SKIPPED_REFS[*]:-} " in
      *" $XREF "*) ;;
      *) SKIPPED_REFS+=("$XREF") ;;
    esac
    continue
  fi
  NUMS="$NUMS${BASH_REMATCH[2]}
"
done <<<"$REFS"
LINKED="$(printf '%s' "$NUMS" | LC_ALL=C grep -E '^[0-9]+$' | LC_ALL=C sort -n -u)" || LINKED=""

if [[ -z "$LINKED" && "${#SKIPPED_REFS[@]}" -gt 0 ]]; then
  finish skipped cross_repo_issue "$CLAIM_LINE_PRESENT" '[]'
  exit 0
fi
if [[ -z "$LINKED" ]]; then
  finish skipped no_linked_issue "$CLAIM_LINE_PRESENT" '[]'
  exit 0
fi

# ---- 5. Compare each linked issue ---------------------------------------------
for N in $LINKED; do
  # The issue must exist and be open; anything else cannot be verified.
  if ! gh api "repos/$REPO/issues/$N" >"$TMPD/issue.json" 2>/dev/null; then
    add_issue "$N" unverifiable issue_read_failed
    continue
  fi
  ISSUE_STATE="$(jq -r '.state // ""' "$TMPD/issue.json" 2>/dev/null)" || ISSUE_STATE=""
  if [[ "$ISSUE_STATE" != "open" ]]; then
    add_issue "$N" unverifiable issue_not_open
    continue
  fi
  if [[ "$MALFORMED" -eq 1 ]]; then
    add_issue "$N" unverifiable pr_claim_line_malformed
    continue
  fi
  if [[ "$AMBIGUOUS" -eq 1 ]]; then
    add_issue "$N" unverifiable pr_claim_line_ambiguous
    continue
  fi
  if [[ ! -f "$ISSUE_CLAIM" ]]; then
    add_issue "$N" unverifiable claim_helper_missing
    continue
  fi

  # The throwaway holder is unguessable per run, so it can never equal a real
  # claim holder. Even so, `mine` and `claimed` both carry the winning holder
  # and are compared by digest below; only unclaimed/stale skip the comparison.
  # --no-viewer: the Actions installation token cannot call GET /user, and the
  # comparison below needs only the winning holder (issue #2412). An older
  # installed helper rejects the flag and prints no JSON, which lands in the
  # unverifiable/claim_state_unreadable arm: a warning and exit 0, never a match.
  CLAIM_OUT="$(bash "$ISSUE_CLAIM" "$N" --check --json --no-viewer --repo "$REPO" --holder "pr-claim-check-$$-$RANDOM" 2>/dev/null)" || true
  VERDICT="$(printf '%s' "$CLAIM_OUT" | jq -r '.verdict // ""' 2>/dev/null)" || VERDICT=""
  case "$VERDICT" in
    unclaimed|stale)
      add_issue "$N" pass_unclaimed "$VERDICT" ;;
    claimed|mine)
      RAW_HOLDER="$(printf '%s' "$CLAIM_OUT" | jq -r '.claimant_holder // ""' 2>/dev/null)" || RAW_HOLDER=""
      if [[ -z "$RAW_HOLDER" ]]; then
        add_issue "$N" unverifiable claim_holder_unreadable
        continue
      fi
      WANT="$(canonical_holder "$RAW_HOLDER")" || { add_issue "$N" unverifiable digest_unavailable; continue; }
      if [[ "$CLAIM_LINE_PRESENT" != "true" ]]; then
        add_issue "$N" no_claim_line claimed_pr_has_no_claim_line
      elif [[ "$WANT" == "$PR_HOLDER" ]]; then
        add_issue "$N" match holder_matches
      else
        P="$(printf '%s' "$CLAIM_OUT" | jq -r '.provider // ""' 2>/dev/null)" || P=""
        D="$(printf '%s' "$CLAIM_OUT" | jq -r '.device // ""' 2>/dev/null)" || D=""
        L="$(printf '%s' "$CLAIM_OUT" | jq -r '.label // ""' 2>/dev/null)" || L=""
        add_issue "$N" foreign other_holder "$P" "$D" "$L"
      fi ;;
    *)
      add_issue "$N" unverifiable "claim_state_${VERDICT:-unreadable}" ;;
  esac
done

# ---- 6. Overall verdict -------------------------------------------------------
OVERALL="skipped"
OVERALL_REASON="no_decision"
for OBJ in ${ISSUE_OBJS[@]+"${ISSUE_OBJS[@]}"}; do
  O="$(printf '%s' "$OBJ" | jq -r '.outcome')"
  if [[ "$(rank "$O")" -gt "$(rank "$OVERALL")" ]]; then
    OVERALL="$O"
    OVERALL_REASON="$(printf '%s' "$OBJ" | jq -r '.reason')"
  fi
done
[[ "${#ISSUE_OBJS[@]}" -gt 0 ]] || { OVERALL="skipped"; OVERALL_REASON="no_linked_issue"; }

finish "$OVERALL" "$OVERALL_REASON" "$CLAIM_LINE_PRESENT" "$(issues_json)"

}

# ---- 7. --report: CI mapping, deduplicated comment ----------------------------
# Called only from finish(), so it always sees the final OVERALL and issue list.
report_outcome() {
  # Cross-repository keywords are never verified: say so, whatever the verdict.
  SKIP_TEXT="$(skipped_refs_json | jq -r 'map("\(.repo)#\(.issue) (\(.reason))") | join(", ")' 2>/dev/null)" || SKIP_TEXT=""
  if [[ -n "$SKIP_TEXT" ]]; then
    echo "::notice::pr-claim-check: not verified, closing keyword names another repository: $SKIP_TEXT"
    if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
      printf 'pr-claim-check: not verified, closing keyword names another repository: %s\n' "$SKIP_TEXT" >>"$GITHUB_STEP_SUMMARY"
    fi
  fi
  if [[ "$OVERALL" == "skipped" || "$OVERALL" == "match" || "$OVERALL" == "pass_unclaimed" ]]; then
    LINE="pr-claim-check: $OVERALL ($OVERALL_REASON) on PR #$PR"
    echo "$LINE"
    if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then printf '%s\n' "$LINE" >>"$GITHUB_STEP_SUMMARY"; fi
    exit 0
  fi

  # The marker lists the issues that drove the verdict, so a changed set posts anew.
  ISSUE_LIST="$(printf '%s\n' "$LINKED" | LC_ALL=C sort -n -u | paste -sd, -)"
  MARKER="<!-- pr-claim-check:$OVERALL:$ISSUE_LIST -->"

  case "$OVERALL" in
    foreign)
      SEV="error"
      BODY_TEXT="**Claim check failed.** This PR closes an issue that another agent holds."
      for OBJ in ${ISSUE_OBJS[@]+"${ISSUE_OBJS[@]}"}; do
        O="$(printf '%s' "$OBJ" | jq -r '.outcome')"
        [[ "$O" == "foreign" ]] || continue
        N="$(printf '%s' "$OBJ" | jq -r '.issue')"
        P="$(printf '%s' "$OBJ" | jq -r '.provider // "unknown"')"
        D="$(printf '%s' "$OBJ" | jq -r '.device // "unknown"')"
        L="$(printf '%s' "$OBJ" | jq -r '.label // "none"')"
        BODY_TEXT="$BODY_TEXT
- Issue #$N is claimed by provider \`$P\` on device \`$D\` (label: \`$L\`)."
      done
      BODY_TEXT="$BODY_TEXT

Stop this work, or if that claim is stale, take it over first with \`issue-claim.sh <N> --claim\`, then update this PR body's \`claim-holder\` line to match." ;;
    no_claim_line)
      SEV="warning"
      BODY_TEXT="**Claim check: no claim line.** This PR closes a claimed issue but its body has no \`claim-holder\` line. Add the line that \`.claude/scripts/pr-claim-line.sh <ISSUE>\` prints. This is a warning, not a failure." ;;
    unverifiable)
      SEV="warning"
      BODY_TEXT="**Claim check: could not verify ownership.** The issue claim or this PR's claim line could not be read, so this check passes with a warning, not as a match. Confirm the claim by hand, or re-run the check once the cause clears." ;;
  esac

  echo "::$SEV::pr-claim-check $OVERALL on PR #$PR (issues: $ISSUE_LIST): $OVERALL_REASON"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf 'pr-claim-check: %s on PR #%s\n' "$OVERALL" "$PR" >>"$GITHUB_STEP_SUMMARY"
  fi

  # Dedupe: one comment per PR per outcome and issue set. Best effort: GitHub
  # has no compare-and-set, so two writers can still race between the list and
  # the POST; pr-claim-check.yml serializes its own runs per PR.
  # With no resolved repository there is nowhere to read or post; the warning,
  # the step summary and the JSON above still stand.
  if [[ -z "$REPO" || -z "$PR" ]]; then
    echo "pr-claim-check: repository or PR unresolved; not posting" >&2
  elif ! gh api --paginate "repos/$REPO/issues/$PR/comments?per_page=100" >"$TMPD/comments.json" 2>/dev/null; then
    echo "pr-claim-check: could not list PR comments; not posting" >&2
  else
    EXISTING="$(jq -s --arg m "$MARKER" '[ (add // [])[] | select(((.body // "") | startswith($m))) ] | length' "$TMPD/comments.json" 2>/dev/null)" || EXISTING=""
    if [[ "$EXISTING" == "0" ]]; then
      FULL_BODY="$MARKER
$BODY_TEXT"
      if ! gh api -X POST "repos/$REPO/issues/$PR/comments" -f body="$FULL_BODY" >/dev/null 2>"$TMPD/post.err"; then
        echo "pr-claim-check: could not post the PR comment" >&2
      fi
    elif [[ -n "$EXISTING" ]]; then
      echo "pr-claim-check: comment for this outcome already on the PR; not posting again" >&2
    fi
  fi

  [[ "$OVERALL" == "foreign" ]] && exit 1
  exit 0
}

main "$@"
