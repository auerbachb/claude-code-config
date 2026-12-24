#!/usr/bin/env bash
# pr-snapshot-graphql.test.sh — Offline tests for the one-GraphQL-read prefetch of
# the per-PR snapshot (lib/pr-snapshot.sh pr_snap_prefetch, the adapter
# lib/pr-snapshot-graphql.jq) and the merge gate's one-query CODEOWNERS read
# (Issue #2868).
# catalog: tests — GraphQL prefetch of reviews, comments and HEAD commit: REST-shaped output, every refusal falls back to REST, switches off; CODEOWNERS in one query with REST fallback
#
# Both halves are asserted: on a clean answer the REST reads are gone and the
# stored lists equal what REST returns; on every doubt nothing is stored and the
# REST read runs. No test calls GitHub: `gh` is a stub.
# Run from repo root: bash .claude/scripts/tests/pr-snapshot-graphql.test.sh
# shellcheck source=/dev/null
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/merge-gate-test-fixtures.sh"

SCRIPTS_DIR="$REPO_ROOT/.claude/scripts"
ADAPTER="$SCRIPTS_DIR/lib/pr-snapshot-graphql.jq"
export SLOW_READ_CACHE_DIR="$TMP/slow-read-cache"
unset SLOW_READ_CACHE_TTL PR_SNAPSHOT_TTL PR_SNAPSHOT_GRAPHQL GH_HOST GH_REST_ONLY
CALLS="$TMP/calls"
export CALLS
H="deadbeefcafedeadbeefcafedeadbeefcafedead"
export H

# One GraphQL answer: a bot review and a human review (out of id order), a thread
# with a bot finding and a human reply, two conversation comments with reactions.
GOOD="$TMP/good.json"
cat > "$GOOD" <<EOF
{"data":{"repository":{
  "object":{"oid":"$H","committedDate":"2026-07-21T09:59:00Z"},
  "pullRequest":{"headRefOid":"$H",
    "reviews":{"pageInfo":{"hasNextPage":false},"nodes":[
      {"id":"PRR_kwBot","fullDatabaseId":"6499470844","authorAssociation":"NONE","body":"","state":"APPROVED","submittedAt":"2026-07-21T10:05:00Z","url":"https://github.com/solo/repo/pull/1#pullrequestreview-6499470844","commit":{"oid":"$H"},"author":{"__typename":"Bot","login":"codeant-ai","databaseId":151821869}},
      {"id":"PRR_kwAlice","fullDatabaseId":"12","authorAssociation":"COLLABORATOR","body":"looks fine","state":"COMMENTED","submittedAt":"2026-07-21T10:00:00Z","url":"https://github.com/solo/repo/pull/1#pullrequestreview-12","commit":null,"author":{"__typename":"User","login":"alice","databaseId":7}}]},
    "reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[
      {"diffSide":"RIGHT","startDiffSide":"RIGHT","comments":{"pageInfo":{"hasNextPage":false},"nodes":[
        {"id":"PRRC_kw3001","fullDatabaseId":"3001","authorAssociation":"NONE","pullRequestReview":{"fullDatabaseId":"6499470844"},"line":null,"originalLine":12,"startLine":null,"originalStartLine":10,"position":null,"originalPosition":12,"subjectType":"LINE","body":"finding","createdAt":"2026-07-21T10:01:00Z","updatedAt":"2026-07-21T10:02:00Z","path":"a.sh","url":"https://github.com/solo/repo/pull/1#discussion_r3001","commit":{"oid":"$H"},"originalCommit":{"oid":"$H"},"replyTo":null,"reactionGroups":[],"author":{"__typename":"Bot","login":"codeant-ai","databaseId":151821869}},
        {"id":"PRRC_kw3002","fullDatabaseId":"3002","authorAssociation":"OWNER","pullRequestReview":{"fullDatabaseId":"12"},"line":14,"originalLine":12,"startLine":12,"originalStartLine":10,"position":5,"originalPosition":12,"subjectType":"LINE","body":"fixed","createdAt":"2026-07-21T10:03:00Z","updatedAt":"2026-07-21T10:03:00Z","path":"a.sh","url":"https://github.com/solo/repo/pull/1#discussion_r3002","commit":{"oid":"$H"},"originalCommit":{"oid":"$H"},"replyTo":{"fullDatabaseId":"3001"},"reactionGroups":[{"content":"THUMBS_UP","reactors":{"totalCount":1}}],"author":{"__typename":"User","login":"solouser","databaseId":9}}]}}]},
    "comments":{"pageInfo":{"hasNextPage":false},"nodes":[
      {"id":"IC_kw8041650197","fullDatabaseId":"8041650197","authorAssociation":"OWNER","body":"@codeant-ai review","createdAt":"2026-07-21T09:58:00Z","updatedAt":"2026-07-21T09:58:00Z","url":"https://github.com/solo/repo/pull/1#issuecomment-8041650197","reactionGroups":[{"content":"THUMBS_UP","reactors":{"totalCount":2}},{"content":"EYES","reactors":{"totalCount":1}}],"author":{"__typename":"User","login":"solouser","databaseId":9}}]}
  }}}}
EOF

adapt() { jq -c --arg head "$H" --arg repo_name solo/repo --arg api https://api.github.com -f "$ADAPTER" "$@"; }

echo "== adapter: REST-shaped output"
A="$(adapt "$GOOD")"; RC=$?
check_eq 0 "$RC" "clean answer is accepted"
check_eq '[12,6499470844]' "$(jq -c '."pr-reviews" | map(.id)' <<<"$A")" "reviews: numeric ids, sorted like REST (ids past 2^31 kept exactly)"
check_eq '{"login":"codeant-ai[bot]","type":"Bot","id":151821869}' "$(jq -c '."pr-reviews"[1].user' <<<"$A")" "bot author gets REST's [bot] login and type Bot"
check_eq '{"login":"alice","type":"User","id":7}' "$(jq -c '."pr-reviews"[0].user' <<<"$A")" "human author is type User"
check_eq "null|APPROVED|$H" "$(jq -r '."pr-reviews" | "\(.[0].commit_id)|\(.[1].state)|\(.[1].commit_id)"' <<<"$A")" "review state and commit_id (null when GitHub has none)"
check_eq '[false,true]' "$(jq -c '."pr-comments" | map(has("in_reply_to_id"))' <<<"$A")" "inline comments: in_reply_to_id only on replies, as REST"
check_eq 3001 "$(jq -r '."pr-comments"[1].in_reply_to_id' <<<"$A")" "reply points at its parent's REST id"
check_eq "https://api.github.com/repos/solo/repo/pulls/comments/3001" "$(jq -r '."pr-comments"[0].url' <<<"$A")" "inline comment url is the REST API url"
check_eq "2|1|3" "$(jq -r '."pr-issue-comments"[0].reactions | "\(.["+1"])|\(.eyes)|\(.total_count)"' <<<"$A")" "conversation comment reaction counts as REST"
check_eq 'PRR_kwAlice|COLLABORATOR|PRR_kwBot|NONE' "$(jq -r '."pr-reviews" | "\(.[0].node_id)|\(.[0].author_association)|\(.[1].node_id)|\(.[1].author_association)"' <<<"$A")" "reviews: node_id and author_association, as REST"
check_eq '[6499470844,12]' "$(jq -c '."pr-comments" | map(.pull_request_review_id)' <<<"$A")" "inline comments: pull_request_review_id of the review that posted each"
check_eq '{"node_id":"PRRC_kw3001","author_association":"NONE","line":null,"original_line":12,"start_line":null,"original_start_line":10,"side":"RIGHT","start_side":"RIGHT","position":null,"original_position":12,"subject_type":"line"}' \
  "$(jq -c '."pr-comments"[0] | {node_id, author_association, line, original_line, start_line, original_start_line, side, start_side, position, original_position, subject_type}' <<<"$A")" "outdated range: REST's location fields (side from the thread, subject_type lower case)"
check_eq '14|12|5' "$(jq -r '."pr-comments"[1] | "\(.line)|\(.start_line)|\(.position)"' <<<"$A")" "current range: line, start_line and position"
check_eq 'null' "$(adapt <(jq '.data.repository.pullRequest.reviewThreads.nodes[0].startDiffSide = null' "$GOOD") | jq -c '."pr-comments"[0].start_side')" "single-line thread: start_side null, as REST"
check_eq 'IC_kw8041650197|OWNER' "$(jq -r '."pr-issue-comments"[0] | "\(.node_id)|\(.author_association)"' <<<"$A")" "conversation comments: node_id and author_association"
check_eq "$H|2026-07-21T09:59:00Z" "$(jq -r '."pr-head-commit" | "\(.sha)|\(.committer.date)"' <<<"$A")" "HEAD commit sha and committer date"

echo "== adapter: every doubt is refused"
refuse() { # label jq-edit
  if adapt <(jq "$2" "$GOOD") >/dev/null 2>&1; then bad "$1 accepted"; else ok "$1 refused"; fi
}
refuse "a second page of reviews" '.data.repository.pullRequest.reviews.pageInfo.hasNextPage = true'
refuse "a second page of threads" '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage = true'
refuse "a second page of one thread's comments" '.data.repository.pullRequest.reviewThreads.nodes[0].comments.pageInfo.hasNextPage = true'
refuse "a second page of conversation comments" '.data.repository.pullRequest.comments.pageInfo.hasNextPage = true'
refuse "a moved HEAD" '.data.repository.pullRequest.headRefOid = "0000000000000000000000000000000000000000"'
refuse "a HEAD commit that is not the HEAD" '.data.repository.object.oid = "0000000000000000000000000000000000000000"'
refuse "a deleted author" '.data.repository.pullRequest.reviews.nodes[0].author = null'
refuse "an organization author" '.data.repository.pullRequest.comments.nodes[0].author.__typename = "Organization"'
refuse "a mannequin author" '.data.repository.pullRequest.reviewThreads.nodes[0].comments.nodes[0].author.__typename = "Mannequin"'
refuse "a missing id" '.data.repository.pullRequest.reviews.nodes[0].fullDatabaseId = null'
refuse "a missing node id" '.data.repository.pullRequest.reviewThreads.nodes[0].comments.nodes[1].id = null'
refuse "a missing author association" '.data.repository.pullRequest.comments.nodes[0].authorAssociation = null'
refuse "a non-numeric line" '.data.repository.pullRequest.reviewThreads.nodes[0].comments.nodes[1].line = "14"'
refuse "a GraphQL error beside data" '.errors = [{"message":"partial"}]'
refuse "a missing pull request" '.data.repository.pullRequest = null'
refuse "an unknown reaction" '.data.repository.pullRequest.comments.nodes[0].reactionGroups[0].content = "NEW"'

echo "== prefetch: one GraphQL read replaces the REST reads"
mv "$BIN/gh" "$BIN/gh.base"
cat > "$BIN/gh" <<'EOF'
#!/usr/bin/env bash
ARGS=" $* "
case "$ARGS" in
  " api user --jq .login ") echo user >> "$CALLS"; echo solouser; exit 0 ;;
  *" api graphql "*pr-snapshot-graphql.graphql*)
    echo prefetch >> "$CALLS"
    [[ "${FAKE_PREFETCH_FAIL:-0}" == 1 ]] && { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    cat "${FAKE_PREFETCH:?}"; exit 0 ;;
  *" api graphql "*headRefOid*) echo headnow >> "$CALLS"; printf '%s' "${FAKE_NOW_HEAD:-$H}"; exit 0 ;;
  *" api --paginate repos/solo/repo/pulls/1/reviews"*) echo reviews >> "$CALLS"; printf '%s' "${FAKE_REVIEWS:-[]}"; exit 0 ;;
esac
echo "unexpected gh $*" >> "$CALLS"; exit 1
EOF
chmod +x "$BIN/gh"
export PATH="$BIN:$PATH"
calls() { local n; n="$( [[ -f "$CALLS" ]] && grep -c "^$1\$" "$CALLS" || true )"; echo "${n:-0}"; }
# run_prefetch: a fresh shell sources the library, inits, prefetches, then reads
# the reviews list the way merge-gate.sh does; prints the folded list.
run_prefetch() {
  rm -rf "$SLOW_READ_CACHE_DIR"; : > "$CALLS"
  bash -c '. "$1/lib/pr-snapshot.sh"; pr_snap_init solo/repo 1 "$H"; pr_snap_prefetch
    pr_snap_list reviews "repos/solo/repo/pulls/1/reviews?per_page=100" | jq -sc "add // []"' _ "$SCRIPTS_DIR"
}
export FAKE_PREFETCH="$GOOD"
export FAKE_REVIEWS='[{"id":99,"user":{"login":"rest","type":"User","id":1}}]'
OUTL="$(run_prefetch)"
check_eq 1 "$(calls prefetch)" "clean: one GraphQL prefetch"
check_eq 0 "$(calls reviews)" "clean: the REST reviews read is gone (served from the snapshot)"
check_eq "$(jq -c '."pr-reviews"' <<<"$A")" "$OUTL" "clean: the gate reads exactly the adapter's REST-shaped list"
check_eq 4 "$(find "$SLOW_READ_CACHE_DIR" -type f -name '*__pr-*.json' | wc -l | tr -d ' ')" "clean: reviews, comments, conversation comments and HEAD commit stored"
check_eq 1 "$(calls headnow)" "clean: HEAD re-read once after the fetch"
check_eq 0 "$(grep -c '^unexpected' "$CALLS")" "clean: no other gh call"

for scenario in fail moved refused off restonly; do
  unset FAKE_PREFETCH_FAIL FAKE_NOW_HEAD PR_SNAPSHOT_GRAPHQL GH_REST_ONLY
  export FAKE_PREFETCH="$GOOD"
  case "$scenario" in
    fail) export FAKE_PREFETCH_FAIL=1 ;;
    moved) export FAKE_NOW_HEAD="0000000000000000000000000000000000000000" ;;
    refused) jq '.data.repository.pullRequest.reviews.pageInfo.hasNextPage = true' "$GOOD" > "$TMP/paged.json"; export FAKE_PREFETCH="$TMP/paged.json" ;;
    off) export PR_SNAPSHOT_GRAPHQL=0 ;;
    restonly) export GH_REST_ONLY=1 ;;
  esac
  OUTL="$(run_prefetch)"
  if [[ "$scenario" != restonly ]]; then # REST-only pages through gh-rest.sh, covered by its own suite
    check_eq 1 "$(calls reviews)" "$scenario: the REST reviews read runs as before"
    check_eq '[99]' "$(jq -c 'map(.id)' <<<"$OUTL" 2>/dev/null)" "$scenario: the gate reads the REST answer"
  fi
  case "$scenario" in off | restonly) check_eq 0 "$(calls prefetch)" "$scenario: no GraphQL prefetch at all" ;; esac
done
unset FAKE_PREFETCH_FAIL FAKE_NOW_HEAD PR_SNAPSHOT_GRAPHQL GH_REST_ONLY

echo "== prefetch: sharing off means no call"
rm -rf "$SLOW_READ_CACHE_DIR"; : > "$CALLS"
SLOW_READ_CACHE_TTL=0 bash -c '. "$1/lib/pr-snapshot.sh"; pr_snap_init solo/repo 1 "$H"; pr_snap_prefetch' _ "$SCRIPTS_DIR"
check_eq 0 "$(calls prefetch)" "SLOW_READ_CACHE_TTL=0 (--live): no prefetch"

echo "== merge-gate.sh: CODEOWNERS in one GraphQL query"
# The query text and the decision must be in the gate, with the REST loop kept.
if grep -q 'a:object(expression:$a)' "$SCRIPTS_DIR/merge-gate.sh"; then ok "gate reads the three CODEOWNERS paths in one query"; else bad "no batched CODEOWNERS query"; fi
if grep -q 'for codeowners_path in CODEOWNERS .github/CODEOWNERS docs/CODEOWNERS' "$SCRIPTS_DIR/merge-gate.sh"; then ok "REST fallback loop kept"; else bad "REST fallback loop removed"; fi
CO_JQ="$(awk '/CO_GQL_OUT=\$\(gh api graphql/{f=1} f&&/jq -ce/{s=1} s{print} s&&/2>\/dev\/null\) \|\| CO_GQL_OUT=""/{exit}' "$SCRIPTS_DIR/merge-gate.sh" \
  | sed -e "1s/.*jq -ce '//" -e "\$s/' 2>\/dev\/null) || CO_GQL_OUT=\"\"//")"
co() { jq -ce "$CO_JQ" <<<"$1" 2>/dev/null || echo FALLBACK; }
check_eq '{"text":""}' "$(co '{"data":{"repository":{"a":null,"b":null,"c":null}}}')" "all three absent: no CODEOWNERS (REST: three 404s)"
check_eq '{"text":"* @x"}' "$(co '{"data":{"repository":{"a":null,"b":{"__typename":"Blob","text":"* @x","isBinary":false,"isTruncated":false},"c":{"__typename":"Blob","text":"* @y","isBinary":false,"isTruncated":false}}}}')" "first present path wins, as REST"
check_eq FALLBACK "$(co '{"data":{"repository":{"a":{"__typename":"Blob","text":"","isBinary":false,"isTruncated":false},"b":null,"c":null}}}')" "empty first file: REST loop"
check_eq FALLBACK "$(co '{"data":{"repository":{"a":{"__typename":"Blob","text":"\n\n","isBinary":false,"isTruncated":false},"b":null,"c":null}}}')" "newline-only first file: REST loop (REST skips it once command substitution strips the newlines)"
check_eq FALLBACK "$(co '{"data":{"repository":{"a":{"__typename":"Blob","text":"x","isBinary":false,"isTruncated":true},"b":null,"c":null}}}')" "truncated file: REST loop"
check_eq FALLBACK "$(co '{"data":{"repository":{"a":{"__typename":"Tree"},"b":null,"c":null}}}')" "a directory named CODEOWNERS: REST loop"
check_eq FALLBACK "$(co '{"errors":[{"message":"x"}],"data":{"repository":{"a":null,"b":null,"c":null}}}')" "GraphQL error: REST loop"
check_eq FALLBACK "$(co '{"data":{"repository":null}}')" "no repository: REST loop"
check_eq FALLBACK "$(co '{"data":{"repository":{"ref":{"target":{"oid":"x"}}}}}')" "an answer without the three paths (not this query): REST loop"

echo
echo "pr-snapshot-graphql.test.sh: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
