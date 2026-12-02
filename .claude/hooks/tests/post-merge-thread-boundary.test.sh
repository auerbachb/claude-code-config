#!/usr/bin/env bash
# post-merge-pull.sh records the merged issue for the thread boundary
# (issue #2605) without changing its warning output.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
HOOK="$REPO_ROOT/.claude/hooks/post-merge-pull.sh"
BOUNDARY="$REPO_ROOT/.claude/scripts/thread-boundary.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export THREAD_BOUNDARY_DIR="$TMP/state"
export GIT_TERMINAL_PROMPT=0
mkdir -p "$HOME/.claude" "$THREAD_BOUNDARY_DIR"
unset CLAUDE_SESSION_ID || true

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

BIN="$TMP/bin"
mkdir -p "$BIN"
cat >"$BIN/gh" <<'EOF'
#!/usr/bin/env bash
selector=""
repo=""
prev=""
for arg in "$@"; do
  if [[ -n "$prev" ]]; then
    if [[ "$prev" == "repo" ]]; then
      repo="$arg"
    fi
    prev=""
    continue
  fi
  case "$arg" in
    --repo|-R) prev=repo ;;
    --json|--jq) prev=ignore ;;
    pr|view) ;;
    --*) ;;
    *)
      if [[ -z "$selector" ]]; then
        selector="$arg"
      fi
      ;;
  esac
done
if [[ -n "${GH_CALLS:-}" ]]; then
  printf 'cwd=%s selector=%s repo=%s\n' "$PWD" "$selector" "$repo" >> "$GH_CALLS"
fi
case "$selector" in
  77)
    printf '{"state":"%s","number":77,"headRefName":"issue-2799-notcwd","closingIssuesReferences":[{"number":2700}]}\n' "${GH_PR_77_STATE:-MERGED}"
    exit 0
    ;;
  99|issue-4321-other)
    printf '%s\n' '{"state":"MERGED","number":99,"headRefName":"issue-4321-other","closingIssuesReferences":[]}'
    exit 0
    ;;
  98)
    printf '%s\n' '{"state":"MERGED","number":98,"headRefName":"cursor/x","closingIssuesReferences":[{"number":5150}]}'
    exit 0
    ;;
  61)
    printf '%s\n' '{"state":"MERGED","number":61,"headRefName":"issue-6100-url","closingIssuesReferences":[{"number":6100}]}'
    exit 0
    ;;
  _plus+lane)
    printf '%s\n' '{"state":"MERGED","number":63,"headRefName":"_plus+lane","closingIssuesReferences":[{"number":6300}]}'
    exit 0
    ;;
  https://github.com/other/repo/pull/61|https://github.com/other/repo/pull/61/files)
    printf '%s\n' '{"state":"MERGED","number":61,"headRefName":"issue-6100-url","closingIssuesReferences":[{"number":6100}]}'
    exit 0
    ;;
  https://github.com/other/repo/pull/62)
    printf '%s\n' '{"state":"MERGED","number":99,"headRefName":"issue-4321-other","closingIssuesReferences":[{"number":4321}]}'
    exit 0
    ;;
  bad)
    exit 1
    ;;
  nonum)
    printf '%s\n' '{"state":"MERGED","headRefName":"issue-1-x","closingIssuesReferences":[{"number":1}]}'
    exit 0
    ;;
  "")
    if [[ -n "${GH_IMPLICIT_JSON:-}" ]]; then
      printf '%s\n' "$GH_IMPLICIT_JSON"
      exit 0
    fi
    printf '%s\n' '{"state":"OPEN","number":1,"headRefName":"issue-2605-widget","closingIssuesReferences":[]}'
    exit 0
    ;;
  *)
    printf '%s\n' '{"state":"OPEN","number":1,"headRefName":"issue-2605-widget","closingIssuesReferences":[]}'
    exit 0
    ;;
esac
EOF
chmod +x "$BIN/gh"
export PATH="$BIN:$PATH"
export GH_CALLS="$TMP/gh-calls"
: >"$GH_CALLS"

repo="$TMP/repo"
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" checkout -q -b issue-2605-widget
git -C "$repo" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
git -C "$repo" remote add origin "$TMP/no-such-origin.git"

payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge 77 --squash" '{
  cwd: $cwd,
  session_id: "merge-session",
  tool_input: {command: $cmd},
  tool_response: {exitCode: 0}
}')
out=$(printf '%s' "$payload" | bash "$HOOK")
status=$?
[[ "$status" -eq 0 ]] || fail "hook exit $status"
printf '%s' "$out" | jq -e '.hookSpecificOutput.additionalContext | test("POST-MERGE")' >/dev/null \
  || fail "merge warning JSON missing: $out"

state="$THREAD_BOUNDARY_DIR/merge-session.json"
[[ -f "$state" ]] || fail "merge was not recorded"
# Checkout is issue-2605-widget. PR 77 closes 2700, so a cwd fallback cannot pass.
jq -e '.last_merged_issue == 2700 and .last_merged_pr == 77' "$state" >/dev/null \
  || fail "recorded state mismatch: $(cat "$state")"

# The recorded issue can produce the one close hint.
line=$("$BOUNDARY" close-hint --session merge-session --in-flight 0)
[[ "$line" == "Safe to close this thread — nothing else is in flight." ]] || fail "hint after recorded merge: $line"

# A failed merge records nothing.
rm -f "$state"
payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge 77 --squash" '{
  cwd: $cwd,
  session_id: "merge-session",
  tool_input: {command: $cmd},
  tool_response: {exitCode: 1}
}')
printf '%s' "$payload" | bash "$HOOK" >/dev/null
[[ ! -f "$state" ]] || fail "failed merge was recorded"

# The payload session_id wins over a different environment id, matching
# fresh-thread-nudge.sh. Otherwise the merge and the advisory use two files.
export CLAUDE_SESSION_ID="env-session"
payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge 77 --squash" '{
  cwd: $cwd,
  session_id: "payload-session",
  tool_input: {command: $cmd},
  tool_response: {exitCode: 0}
}')
printf '%s' "$payload" | bash "$HOOK" >/dev/null
[[ -f "$THREAD_BOUNDARY_DIR/payload-session.json" ]] || fail "payload session was not recorded"
[[ ! -f "$THREAD_BOUNDARY_DIR/env-session.json" ]] || fail "environment session was recorded instead"
unset CLAUDE_SESSION_ID

# A command that exits 0 without a merged pull request records nothing.
payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge 88 --squash || true" '{
  cwd: $cwd,
  session_id: "unmerged-session",
  tool_input: {command: $cmd},
  tool_response: {exitCode: 0}
}')
printf '%s' "$payload" | bash "$HOOK" >/dev/null
[[ ! -f "$THREAD_BOUNDARY_DIR/unmerged-session.json" ]] || fail "unmerged pull request was recorded"

# The issue comes from the merged pull request, not the cwd branch: this
# checkout is on issue-2605-widget, but PR 99 is issue 4321's (head branch)
# and PR 98 closes 5150 (closing reference wins over a branch with no number).
for case in "99 4321" "98 5150"; do
  read -r num want <<<"$case"
  payload=$(jq -n --arg cwd "$repo" --arg cmd "gh pr merge $num --squash" '{
    cwd: $cwd,
    session_id: "other-pr-session",
    tool_input: {command: $cmd},
    tool_response: {exitCode: 0}
  }')
  printf '%s' "$payload" | bash "$HOOK" >/dev/null
  jq -e --argjson i "$want" --argjson p "$num" '.last_merged_issue == $i and .last_merged_pr == $p' \
    "$THREAD_BOUNDARY_DIR/other-pr-session.json" >/dev/null \
    || fail "PR $num recorded the wrong issue: $(cat "$THREAD_BOUNDARY_DIR/other-pr-session.json")"
done

# Flags before the PR number (issue #2663). The checkout's issue is 2605;
# recording 2700 proves the selector was 77 and that it was MERGED.
merge_case() {
  local sid="$1" cmd="$2" issue="$3" prnum="$4"
  local file="$THREAD_BOUNDARY_DIR/$sid.json"
  rm -f "$file"
  : >"$GH_CALLS"
  payload=$(jq -n --arg cwd "$repo" --arg cmd "$cmd" --arg sid "$sid" '{
    cwd: $cwd,
    session_id: $sid,
    tool_input: {command: $cmd},
    tool_response: {exitCode: 0}
  }')
  printf '%s' "$payload" | bash "$HOOK" >/dev/null
  if [[ -z "$issue" ]]; then
    [[ ! -f "$file" ]] || fail "command recorded a merge it should have skipped ($cmd): $(cat "$file")"
    return 0
  fi
  [[ -f "$file" ]] || fail "command recorded nothing ($cmd)"
  jq -e --argjson i "$issue" --argjson p "$prnum" '.last_merged_issue == $i and .last_merged_pr == $p' "$file" >/dev/null \
    || fail "command recorded the wrong merge ($cmd): $(cat "$file")"
}

merge_case flags-squash "gh pr merge --squash 77" 2700 77
grep -F "selector=77" "$GH_CALLS" >/dev/null || fail "squash lookup did not view 77: $(cat "$GH_CALLS")"
grep -F "cwd=$repo" "$GH_CALLS" >/dev/null || fail "lookup did not run in the payload cwd: $(cat "$GH_CALLS")"

export GH_PR_77_STATE=OPEN
merge_case flags-auto-open "gh pr merge --auto 77" "" ""
unset GH_PR_77_STATE
merge_case flags-auto-merged "gh pr merge --auto 77" 2700 77

merge_case flags-repo "gh pr merge -R other/repo 77" 2700 77
grep -F "selector=77" "$GH_CALLS" >/dev/null || fail "-R lookup did not view 77: $(cat "$GH_CALLS")"
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "-R lookup did not forward the repo: $(cat "$GH_CALLS")"

merge_case flags-repo-attached "gh pr merge --repo=other/repo 61" 6100 61
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "attached --repo was not forwarded: $(cat "$GH_CALLS")"

merge_case flags-operand "gh pr merge --match-head-commit 12345 77" 2700 77
grep -F "selector=77" "$GH_CALLS" >/dev/null || fail "commit operand was viewed as the PR: $(cat "$GH_CALLS")"
if grep -F "selector=12345" "$GH_CALLS" >/dev/null; then
  fail "commit SHA was used as the PR selector"
fi

merge_case flags-body 'gh pr merge -b "say 77" 61' 6100 61
grep -F "selector=61" "$GH_CALLS" >/dev/null || fail "body text hid the PR number: $(cat "$GH_CALLS")"

merge_case flags-url "gh pr merge https://github.com/other/repo/pull/61" 6100 61
grep -F "selector=https://github.com/other/repo/pull/61" "$GH_CALLS" >/dev/null \
  || fail "PR URL was not viewed intact: $(cat "$GH_CALLS")"

merge_case flags-url-mismatch "gh pr merge https://github.com/other/repo/pull/62" "" ""

merge_case flags-branch "gh pr merge issue-4321-other" 4321 99
grep -F "selector=issue-4321-other" "$GH_CALLS" >/dev/null \
  || fail "branch selector was not viewed: $(cat "$GH_CALLS")"

merge_case flags-tail "gh pr merge --squash 61 || true" 6100 61
merge_case attached-or "gh pr merge 77||true" 2700 77
merge_case env-prefix "GH_PROMPT_DISABLED=1 gh pr merge 77" 2700 77
merge_case path-gh "/opt/homebrew/bin/gh pr merge 77" 2700 77
merge_case if-gh "if gh pr merge 77; then true; fi" 2700 77
merge_case timeout-gh "timeout 60 gh pr merge 77" 2700 77
merge_case echo-gh "echo gh pr merge 77" "" ""
merge_case quoted-semi "printf '%s\n' ';' gh pr merge 77" "" ""
merge_case body-pipe "gh pr merge --body '|' 77" 2700 77
merge_case body-attached 'gh pr merge --squash --body="Release notes" 77' 2700 77
merge_case body-hyphen 'gh pr merge --squash --body -draft 77' 2700 77
merge_case echo-if 'echo if gh pr merge 77' "" ""
: >"$GH_CALLS"
merge_case redirect-repo 'gh pr merge 77 2>merge.log --repo other/repo' 2700 77
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "redirect hid --repo: $(cat "$GH_CALLS")"
merge_case newline-later $'echo ready\ngh pr merge 77' 2700 77
merge_case newline-after $'gh pr merge 77\necho done' 2700 77
merge_case cd-relative $'cd /tmp && gh pr merge 77' "" ""
merge_case cd-command $'command cd /tmp && gh pr merge 77' "" ""
merge_case cd-builtin $'builtin cd /tmp && gh pr merge 77' "" ""
merge_case cd-command-repo $'command cd /tmp && gh pr merge -R other/repo 77' 2700 77
: >"$GH_CALLS"
merge_case cd-explicit $'cd /tmp && gh pr merge -R other/repo 77' 2700 77
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "cd hid an explicit repo: $(cat "$GH_CALLS")"
merge_case escaped-semi 'echo \; gh pr merge 77' "" ""
: >"$GH_CALLS"
merge_case heredoc-repo $'gh pr merge 77 <<\'EOF\' --repo other/repo\nnot a command\nEOF' 2700 77
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "heredoc hid --repo: $(cat "$GH_CALLS")"
merge_case heredoc-multi $'cat <<\'FIRST\' <<\'SECOND\'\nfirst body\nFIRST\ngh pr merge 77\nSECOND' "" ""
merge_case heredoc-multi-then $'cat <<\'FIRST\' <<\'SECOND\'\nfirst body\nFIRST\ngh pr merge 77\nSECOND\ngh pr merge 61' 6100 61
merge_case dup-fd 'gh pr merge 77 2>&1' 2700 77
: >"$GH_CALLS"
merge_case dup-fd-squash 'gh pr merge --squash 2>&1' "" ""
grep -F 'selector=2 repo=' "$GH_CALLS" >/dev/null && fail "2>&1 was viewed as PR 2: $(cat "$GH_CALLS")"
merge_case help-skips "gh pr merge 77 --help" "" ""
: >"$GH_CALLS"
merge_case gh-repo "GH_REPO=other/repo gh pr merge 77" 2700 77
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "GH_REPO was not forwarded: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case grouped-repo "gh pr merge -sRother/repo 77" 2700 77
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "grouped -R was not forwarded: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case trailing-repo "gh pr merge 77 --repo other/repo" 2700 77
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "trailing --repo was not forwarded: $(cat "$GH_CALLS")"
merge_case quoted-or 'gh pr merge -b "done||skip" 61' 6100 61
merge_case branch-plus "gh pr merge _plus+lane" 6300 63
grep -F "selector=_plus+lane" "$GH_CALLS" >/dev/null \
  || fail "plus branch was not viewed: $(cat "$GH_CALLS")"
merge_case quoted-fd "gh pr merge '77'>merge.log" 2700 77
merge_case partial-quoted-fd "gh pr merge 7'7'>merge.log" 2700 77
merge_case comment-tail $'echo done # ; gh pr merge 77' "" ""
merge_case comment-then-real $'echo done # ; gh pr merge 77\ngh pr merge 61' 6100 61
merge_case quoted-hash $'echo '\''#'\'' ; gh pr merge 77' 2700 77
merge_case heredoc $'cat <<\'EOF\'\ngh pr merge 77\nEOF' "" ""
merge_case heredoc-stdin $'gh pr merge 77 <<\'EOF\'\nnot a command\nEOF' 2700 77
merge_case heredoc-then-real $'cat <<\'EOF\'\ngh pr merge 77\nEOF\ngh pr merge 61' 6100 61
merge_case flags-ambiguous "gh pr merge 77 61" "" ""
merge_case flags-bad "gh pr merge bad" "" ""
merge_case flags-nonum "gh pr merge nonum" "" ""

export GH_IMPLICIT_JSON='{"state":"OPEN","number":55,"headRefName":"issue-5555-implicit","closingIssuesReferences":[{"number":5555}]}'
merge_case implicit-open "gh pr merge --squash" "" ""
export GH_IMPLICIT_JSON='{"state":"MERGED","number":55,"headRefName":"issue-5555-implicit","closingIssuesReferences":[{"number":5555}]}'
merge_case implicit-merged "gh pr merge --squash" 5555 55
grep -F "selector= repo=" "$GH_CALLS" >/dev/null || fail "implicit lookup invented a selector: $(cat "$GH_CALLS")"
merge_case implicit-delete "gh pr merge --squash --delete-branch" "" ""
merge_case implicit-delete-false "gh pr merge --squash --delete-branch=false" 5555 55
unset GH_IMPLICIT_JSON

# No Python: a URL that is only a flag operand must not be recorded as the PR.
nopy="$TMP/nopy"
mkdir -p "$nopy"
while IFS= read -r bin; do
  base="${bin##*/}"
  case "$base" in
    python|python[0-9]|python[0-9].*) continue ;;
  esac
  ln -s "$bin" "$nopy/$base" 2>/dev/null || true
done < <(find /usr/bin /bin -maxdepth 1 \( -type f -o -type l \) 2>/dev/null)
saved_path="$PATH"
jq_bin=$(command -v jq || true)
if [[ -n "$jq_bin" ]]; then
  ln -sfn "$jq_bin" "$nopy/jq"
fi
PATH="$BIN:$nopy"
merge_case nopy-body-url 'gh pr merge --body https://github.com/other/repo/pull/61 77' "" ""
merge_case nopy-url "gh pr merge https://github.com/other/repo/pull/61" 6100 61
merge_case nopy-or "gh pr merge 77||true" 2700 77
merge_case nopy-branch-suffix "gh pr merge 77-fix" "" ""
merge_case nopy-trailing-repo "gh pr merge 77 --repo other/repo" "" ""
: >"$GH_CALLS"
merge_case nopy-echo "echo gh pr merge 77" "" ""
[[ ! -s "$GH_CALLS" ]] || fail "echo gh pr merge called gh: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case nopy-printf-quoted "printf '%s\n' 'hello ; gh pr merge 77 ; bye'" "" ""
[[ ! -s "$GH_CALLS" ]] || fail "quoted printf called gh: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case nopy-quoted-sep "echo 'ignored ; gh pr merge 77 ; ignored'" "" ""
[[ ! -s "$GH_CALLS" ]] || fail "quoted semicolon called gh: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case nopy-quoted-sep-dq 'echo "ignored ; gh pr merge 77 ; ignored"' "" ""
[[ ! -s "$GH_CALLS" ]] || fail "double-quoted semicolon called gh: $(cat "$GH_CALLS")"
merge_case nopy-unquoted-semi "echo skipped; gh pr merge 77" 2700 77
merge_case nopy-newline $'echo skipped\ngh pr merge 77' 2700 77
: >"$GH_CALLS"
merge_case nopy-escaped-semi 'echo \; gh pr merge 77' "" ""
[[ ! -s "$GH_CALLS" ]] || fail "escaped semicolon called gh: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case nopy-quoted-semi "printf '%s\n' ';' gh pr merge 77" "" ""
[[ ! -s "$GH_CALLS" ]] || fail "nopy printf called gh: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case nopy-gh-repo "GH_REPO=other/repo gh pr merge 77" 2700 77
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null || fail "nopy GH_REPO was not forwarded: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case nopy-gh-repo-stale "GH_REPO=other/repo true ; gh pr merge 77" 2700 77
grep -F "repo=other/repo" "$GH_CALLS" >/dev/null && fail "GH_REPO leaked past a semicolon: $(cat "$GH_CALLS")"
grep -F "selector=77" "$GH_CALLS" >/dev/null || fail "merge after a semicolon was not viewed: $(cat "$GH_CALLS")"
: >"$GH_CALLS"
merge_case nopy-gh-repo-bad "GH_REPO=not-a-repo gh pr merge 77" "" ""
[[ ! -s "$GH_CALLS" ]] || fail "nopy bad GH_REPO called gh: $(cat "$GH_CALLS")"
merge_case nopy-comment $'echo done # ; gh pr merge 77' "" ""
merge_case nopy-heredoc $'cat <<\'EOF\'\ngh pr merge 77\nEOF' "" ""
merge_case nopy-heredoc-then $'cat <<\'EOF\'\ngh pr merge 77\nEOF\ngh pr merge 61' 6100 61
merge_case nopy-heredoc-multi $'cat <<\'FIRST\' <<\'SECOND\'\nfirst body\nFIRST\ngh pr merge 77\nSECOND' "" ""
merge_case nopy-heredoc-multi-then $'cat <<\'FIRST\' <<\'SECOND\'\nfirst body\nFIRST\ngh pr merge 77\nSECOND\ngh pr merge 61' 6100 61
merge_case nopy-newline-after $'gh pr merge 77\necho done' 2700 77
merge_case nopy-cd $'cd /tmp && gh pr merge 77' "" ""
merge_case nopy-command-cd $'command cd /tmp && gh pr merge 77' "" ""
merge_case nopy-builtin-cd $'builtin cd /tmp && gh pr merge 77' "" ""
PATH="$saved_path"

printf '%s\n' "ok   — post-merge thread boundary"
