# pr-snapshot-graphql.jq — turn ONE GraphQL read of a pull request (reviews,
# review-thread comments, conversation comments and the HEAD commit) into the
# REST-shaped lists lib/pr-snapshot.sh stores, so a REST read of each becomes a
# snapshot hit (Issue #2868).
#
# Input: the `gh api graphql` response for PR_SNAP_GRAPHQL_QUERY.
# Args:  --arg head <sha> --arg repo_name <owner/repo> --arg api <REST base URL>
# Output: {"pr-reviews": [...], "pr-comments": [...], "pr-issue-comments": [...],
#          "pr-head-commit": {...}}
#
# Fail-closed: any doubt is error(), and the caller then stores nothing, so the
# gate reads REST as before. Doubts: a GraphQL error, a missing PR, a HEAD that is
# not the caller's, any connection with another page (we never stitch pages here),
# an author that is not a User or a Bot (deleted accounts, mannequins,
# organizations: REST gives them shapes we do not rebuild), or an id that is not
# a plain integer.
#
# Only the fields the consumers read are rebuilt (merge-gate.sh, pr-state.sh and
# its jq libraries, reviewer-of.sh, escalate-review.sh, review-substance.sh,
# cycle-count.sh): ids, node_id, user {login, type, id}, author_association, body,
# state, submitted_at, commit_id, original_commit_id, in_reply_to_id,
# pull_request_review_id, path, the inline location fields (line, original_line,
# start_line, original_start_line, side, start_side, position, original_position,
# subject_type), created_at, updated_at, html_url, url and the reaction counts.
# Bot logins get REST's "[bot]" suffix; side and start_side come from the thread
# (GraphQL keeps them there; both are null-for-null with REST, an outdated range
# included). Lists are sorted by id, the order REST returns.

def fail(m): error("pr-snapshot-graphql: " + m);
def id_of: if (type == "string" and test("^[0-9]{1,15}$")) then tonumber else fail("bad id") end;
def user_of:
  if . == null then fail("no author")
  elif .__typename == "Bot" then {login: (.login + "[bot]"), type: "Bot", id: .databaseId}
  elif .__typename == "User" then {login: .login, type: "User", id: .databaseId}
  else fail("author type " + (.__typename | tostring)) end
  | if (.login | type) == "string" and (.id | type) == "number" then . else fail("author fields") end;
def str_or_null: if . == null or type == "string" then . else fail("not a string") end;
def int_or_null: if . == null or type == "number" then . else fail("not a number") end;
def node_id_of: if type == "string" and . != "" then . else fail("node id") end;
def assoc_of: if type == "string" and test("^[A-Z_]+$") then . else fail("author association") end;
def complete: if .pageInfo.hasNextPage == false then .nodes else fail("more than one page") end;
def reactions_of:
  (reduce (.reactionGroups // [])[] as $g ({};
     .[({THUMBS_UP: "+1", THUMBS_DOWN: "-1", LAUGH: "laugh", HOORAY: "hooray", CONFUSED: "confused",
         HEART: "heart", ROCKET: "rocket", EYES: "eyes"}[$g.content] // fail("reaction " + $g.content))]
       = $g.reactors.totalCount)) as $r
  | {"+1": 0, "-1": 0, laugh: 0, hooray: 0, confused: 0, heart: 0, rocket: 0, eyes: 0} + $r
  | .total_count = ([.[]] | add);

if (.errors // []) != [] then fail("graphql errors") else . end
| .data.repository as $repo
| ($repo.pullRequest // fail("no pull request")) as $pr
| if $pr.headRefOid != $head then fail("head moved") else . end
| if ($repo.object.oid // "") != $head or ($repo.object.committedDate | type) != "string" then fail("head commit") else . end
| {
    "pr-reviews": [$pr.reviews | complete | .[] | (.fullDatabaseId | id_of) as $id | {
        id: $id, node_id: (.id | node_id_of), user: (.author | user_of),
        author_association: (.authorAssociation | assoc_of), body: .body, state: .state,
        submitted_at: .submittedAt, commit_id: (.commit.oid // null), html_url: .url
      }] | sort_by(.id),
    "pr-comments": [$pr.reviewThreads | complete | .[] | . as $t | .comments | complete | .[] | (.fullDatabaseId | id_of) as $id | {
        id: $id, node_id: (.id | node_id_of), user: (.author | user_of),
        author_association: (.authorAssociation | assoc_of), body: .body, path: .path,
        pull_request_review_id: (if .pullRequestReview == null then null else (.pullRequestReview.fullDatabaseId | id_of) end),
        line: (.line | int_or_null), original_line: (.originalLine | int_or_null),
        start_line: (.startLine | int_or_null), original_start_line: (.originalStartLine | int_or_null),
        side: ($t.diffSide | str_or_null),
        start_side: ($t.startDiffSide | str_or_null),
        position: (.position | int_or_null), original_position: (.originalPosition | int_or_null),
        subject_type: (.subjectType | if . == null then null elif type == "string" then ascii_downcase else fail("subject type") end),
        commit_id: (.commit.oid // null), original_commit_id: (.originalCommit.oid // null),
        created_at: .createdAt, updated_at: .updatedAt, html_url: .url,
        url: ($api + "/repos/" + $repo_name + "/pulls/comments/" + ($id | tostring)),
        reactions: reactions_of
      } + (if .replyTo == null then {} else {in_reply_to_id: (.replyTo.fullDatabaseId | id_of)} end)
    ] | sort_by(.id),
    "pr-issue-comments": [$pr.comments | complete | .[] | (.fullDatabaseId | id_of) as $id | {
        id: $id, node_id: (.id | node_id_of), user: (.author | user_of),
        author_association: (.authorAssociation | assoc_of), body: .body,
        created_at: .createdAt, updated_at: .updatedAt, html_url: .url,
        url: ($api + "/repos/" + $repo_name + "/issues/comments/" + ($id | tostring)),
        reactions: reactions_of
      }] | sort_by(.id),
    "pr-head-commit": {sha: $repo.object.oid, committer: {date: $repo.object.committedDate}}
  }
