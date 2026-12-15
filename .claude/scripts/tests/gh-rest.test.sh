#!/usr/bin/env bash
# gh-rest.test.sh — REST-only GitHub reads for cloud sessions (Issue #2816).
# catalog: tests — Tests for `lib/gh-rest.sh` and the REST paths of `pr-state.sh` and `ci-status.sh`
#
# Covers the mergeable_state -> mergeStateStatus map, owner/repo from the git
# remote, explicit per_page=100&page=N paging, and pr-state.sh / ci-status.sh run
# against a stubbed `gh` that refuses everything except `gh api` (as the cloud
# proxy does), including GraphQL.
#
# Run from repo root: bash .claude/scripts/tests/gh-rest.test.sh
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
SCRIPTS="$REPO_ROOT/.claude/scripts"
LIB="$SCRIPTS/lib/gh-rest.sh"
SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT
export HOME="$TMP/home"; mkdir -p "$HOME/.claude"
unset GH_REST_ONLY

PASS=0
FAIL=0
ok()  { echo "PASS: $1"; PASS=$((PASS + 1)); }
bad() { echo "FAIL: $1" >&2; FAIL=$((FAIL + 1)); }
check_eq() { if [[ "$1" == "$2" ]]; then ok "$3"; else bad "$3 (expected: $1, got: $2)"; fi; }

# shellcheck source=../lib/gh-rest.sh
. "$LIB"

# --- 1. mergeable_state map --------------------------------------------------
while read -r rest graphql; do
  check_eq "$graphql" "$(gh_rest_map_merge_state "$rest")" "merge state '$rest' -> $graphql"
done <<'EOF'
clean CLEAN
behind BEHIND
dirty DIRTY
blocked BLOCKED
unstable UNSTABLE
unknown UNKNOWN
has_hooks HAS_HOOKS
draft DRAFT
null UNKNOWN
CLEAN CLEAN
something_new UNKNOWN
EOF
check_eq UNKNOWN "$(gh_rest_map_merge_state "")" "empty merge state -> UNKNOWN"
check_eq MERGEABLE "$(gh_rest_map_mergeable true)" "mergeable true"
check_eq CONFLICTING "$(gh_rest_map_mergeable false)" "mergeable false"
check_eq UNKNOWN "$(gh_rest_map_mergeable null)" "mergeable null"

# The jq copy used by gh_rest_pr_view must agree with the shell map.
for s in clean behind dirty blocked unstable unknown has_hooks draft; do
  got=$(jq -nr --arg s "$s" "{number:1,head:{ref:\"b\",sha:\"x\"},state:\"open\",mergeable_state:\$s,mergeable:null} | $_GH_REST_PR_JQ | .mergeStateStatus")
  check_eq "$(gh_rest_map_merge_state "$s")" "$got" "pr_view jq map agrees for '$s'"
done

# --- 2. refusal detection ----------------------------------------------------
REFUSAL='HTTP 403: GitHub GraphQL is not available from Claude Code sessions; use the REST API (gh api repos/{owner}/{repo}/...). (https://api.github.com/graphql)'
if gh_rest_is_refusal "$REFUSAL"; then ok "proxy refusal recognised"; else bad "proxy refusal not recognised"; fi
if gh_rest_is_refusal "HTTP 403: Resource not accessible by integration (https://api.github.com/repos/o/r/pulls/1)"; then bad "plain REST 403 treated as a refusal"; else ok "plain REST 403 is not a refusal"; fi
if gh_rest_is_refusal "HTTP 404: Not Found"; then bad "404 treated as a refusal"; else ok "404 is not a refusal"; fi

# --- 3. owner/repo from the remote ------------------------------------------
G="$TMP/remote"; git init -q "$G"
for url in https://github.com/Org/Repo.git git@github.com:Org/Repo.git ssh://git@github.com/Org/Repo \
           http://local_proxy@127.0.0.1:1234/git/Org/Repo; do
  git -C "$G" remote remove origin 2>/dev/null; git -C "$G" remote add origin "$url"
  check_eq "Org/Repo" "$(gh_rest_owner_repo "$G")" "owner/repo from $url"
done
git -C "$G" remote set-url origin "https://example.com/nothing"
if gh_rest_owner_repo "$G" >/dev/null 2>&1; then bad "non-GitHub remote resolved"; else ok "non-GitHub remote rejected"; fi

# --- 4. stub gh: refuses all but `gh api`, serves a small fixture -----------
BIN="$TMP/bin"; mkdir -p "$BIN"
export CALLS="$TMP/calls"; : > "$CALLS"
cat > "$BIN/gh" <<'PY'
#!/usr/bin/env python3
import json, os, re, sys
a = sys.argv[1:]
with open(os.environ['CALLS'], 'a') as f: f.write(json.dumps(a) + '\n')
SHA = 'a' * 40
REFUSAL = ('GitHub GraphQL is not available from Claude Code sessions; use the REST API '
           '(gh api repos/{owner}/{repo}/...). (HTTP 403)')
if not a or a[0] != 'api' or (len(a) > 1 and a[1] == 'graphql'):
    sys.stderr.write('HTTP 403: ' + REFUSAL + ' (https://api.github.com/graphql)\n'); sys.exit(1)
if '--paginate' in a:
    sys.stderr.write('stub: --paginate must not be used in REST-only mode\n'); sys.exit(9)
ep = next(x for x in a[1:] if not x.startswith('-') and x not in ('GET',))
jq = a[a.index('--jq') + 1] if '--jq' in a else None
page = int((re.search(r'[?&]page=(\d+)', ep) or [0, 1])[1])
def out(obj):
    if jq == '.login': print(obj['login'])
    elif jq == '.head.sha': print(obj['head']['sha'])
    elif jq == '.sha': print(obj['sha'])
    else: print(json.dumps(obj))
    sys.exit(0)
if ep == 'user': out({'login': 'me'})
if re.fullmatch(r'repos/org/repo/pulls/7', ep):
    out({'number': 7, 'head': {'ref': 'fixture', 'sha': SHA}, 'state': 'open', 'merged_at': None,
         'html_url': 'https://github.com/org/repo/pull/7', 'mergeable_state': 'behind', 'mergeable': True})
if re.fullmatch(r'repos/org/repo/pulls/404', ep):
    sys.stderr.write('gh: Not Found (HTTP 404)\n'); sys.exit(1)
if ep.startswith('repos/org/repo/pulls') and 'head=' in ' '.join(a):
    out([{'number': 7}])
if ep.startswith('repos/org/repo/commits/%s/check-runs' % SHA):
    runs = [{'id': 1, 'name': 'ci', 'status': 'completed', 'conclusion': 'success', 'head_sha': SHA,
             'app': {'slug': 'fixture-ci'}, 'check_suite': {'id': 1},
             'started_at': '2026-12-15T00:00:00Z', 'completed_at': '2026-12-15T00:01:00Z'}]
    out({'total_count': 1, 'check_runs': runs if page == 1 else []})
if ep.startswith('repos/org/repo/actions/runs'): out({'total_count': 0, 'workflow_runs': []})
if ep.startswith('repos/org/repo/pulls/7/ccr/review_threads'):
    out([{'resolved': False, 'outdated': False, 'path': 'a.sh', 'line': 3, 'comment_ids': [11, 12]},
         {'resolved': True, 'outdated': True, 'path': 'b.sh', 'line': None, 'comment_ids': [13]}])
if ep.startswith('repos/org/repo/pulls/7/comments'):
    if page > 1: out([])
    out([{'id': i, 'node_id': 'N%d' % i, 'body': 'finding %d' % i, 'user': {'login': 'coderabbitai[bot]', 'type': 'Bot', 'id': 1},
          'path': 'a.sh', 'line': 3, 'original_line': 3, 'html_url': 'u%d' % i, 'created_at': '2026-12-15T00:00:00Z',
          'updated_at': '2026-12-15T00:00:00Z', 'commit_id': SHA, 'original_commit_id': SHA} for i in (11, 12, 13)])
if re.search(r'/(reviews|statuses|issues/7/comments)', ep): out([])
# Paging fixture: 250 items over pages of 100.
if ep.startswith('repos/org/repo/things'):
    n = max(0, min(100, 250 - (page - 1) * 100))
    out([{'id': (page - 1) * 100 + i} for i in range(n)])
sys.stderr.write('stub: unhandled ' + ep + '\n'); sys.exit(3)
PY
chmod +x "$BIN/gh"
export PATH="$BIN:$PATH"

# --- 5. explicit paging -------------------------------------------------------
: > "$CALLS"
COUNT=$(gh_rest_paginate "repos/org/repo/things?per_page=30&state=all" | jq -s 'add | length')
check_eq 250 "$COUNT" "gh_rest_paginate reads every page"
PAGES=$(jq -r '.[1]' "$CALLS" | tr '\n' ' ')
check_eq "repos/org/repo/things?state=all&per_page=100&page=1 repos/org/repo/things?state=all&per_page=100&page=2 repos/org/repo/things?state=all&per_page=100&page=3 " \
  "$PAGES" "pages requested as per_page=100&page=N, caller's per_page replaced"
if GH_REST_MAX_PAGES=2 gh_rest_paginate "repos/org/repo/things" >/dev/null 2>&1; then bad "page cap passed silently"; else ok "page cap is an error, not a truncation"; fi

# --- 6. the helpers against the refusing stub -------------------------------
W="$TMP/work"; git init -q "$W"; git -C "$W" remote add origin https://github.com/org/repo.git
git -C "$W" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$W" checkout -q -b fixture

: > "$CALLS"
OUT=$(cd "$W" && "$SCRIPTS/ci-status.sh" 7 --format summary 2>"$TMP/err"); RC=$?
check_eq 0 "$RC" "ci-status.sh exits 0 when convenience commands are refused"
check_eq "CI: 1/1 passed" "$OUT" "ci-status.sh summary over REST"
if grep -q -- '--paginate' "$CALLS"; then bad "ci-status used --paginate after a refusal"; else ok "ci-status pages explicitly after a refusal"; fi

: > "$CALLS"
JSON=$(cd "$W" && "$SCRIPTS/pr-state.sh" --pr 7 --stdout 2>"$TMP/err"); RC=$?
check_eq 0 "$RC" "pr-state.sh exits 0 when convenience commands and GraphQL are refused ($(head -c 200 "$TMP/err"))"
check_eq "BEHIND MERGEABLE fixture $SHA OPEN" \
  "$(jq -r '[.merge_state.mergeStateStatus, .merge_state.mergeable, .pr.branch, .pr.head_sha, .pr.state] | join(" ")' <<<"$JSON" 2>/dev/null)" \
  "pr-state.sh PR snapshot over REST"
check_eq "2 1 1" "$(jq -r '[.threads.total, .threads.unresolved_count, .threads.resolved_count] | join(" ")' <<<"$JSON" 2>/dev/null)" \
  "pr-state.sh thread counts from the ccr route"
check_eq "ccr:11 11 finding 11 coderabbitai[bot] finding 12" \
  "$(jq -r '.threads.unresolved[0] | [.id, .ccr_comment_id, .comments.nodes[0].body, .comments.nodes[0].author.login, .comments.nodes[1].body] | join(" ")' <<<"$JSON" 2>/dev/null)" \
  "pr-state.sh thread nodes carry comment bodies"
check_eq "1" "$(jq -r '.check_runs | [.. | objects | select(.name? == "ci")] | length | if . > 0 then 1 else 0 end' <<<"$JSON" 2>/dev/null)" \
  "pr-state.sh check-runs over REST"
if grep -q -- '--paginate' "$CALLS"; then bad "pr-state used --paginate after a refusal"; else ok "pr-state pages explicitly after a refusal"; fi
check_eq 1 "$(grep -c '"pr", "view"' "$CALLS")" "pr-state tries gh pr view once, then stays on REST"

: > "$CALLS"
JSON=$(cd "$W" && "$SCRIPTS/pr-state.sh" --stdout 2>"$TMP/err"); RC=$?
check_eq "0 7" "$RC $(jq -r '.pr.number' <<<"$JSON" 2>/dev/null)" "pr-state.sh finds the branch's PR over REST"

# --- 7. a refusal is named as a refusal --------------------------------------
N="$TMP/noremote"; git init -q "$N"
ERR=$(cd "$N" && "$SCRIPTS/ci-status.sh" 7 --format summary 2>&1); RC=$?
check_eq 5 "$RC" "ci-status.sh exits 5 when refused with no usable remote"
if grep -q 'refused by the GitHub proxy' <<<"$ERR"; then ok "ci-status error names the proxy refusal"; else bad "ci-status error: $ERR"; fi
if grep -q 'not in a git repo' <<<"$ERR"; then bad "ci-status blamed the git repo for a refusal"; else ok "ci-status does not report 'not in a git repo' for a refusal"; fi
ERR=$(cd "$N" && "$SCRIPTS/pr-state.sh" --pr 7 --stdout 2>&1); RC=$?
check_eq 5 "$RC" "pr-state.sh exits 5 when refused with no usable remote"
if grep -q 'refused by the GitHub proxy' <<<"$ERR"; then ok "pr-state error names the proxy refusal"; else bad "pr-state error: $ERR"; fi

echo
echo "gh-rest: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
