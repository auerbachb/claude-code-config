#!/usr/bin/env bash
# merge-gate-no-review-override.test.sh — Offline tests for the merge gate's
# no-reviewer override (issue #1899).
# catalog: tests — Tests the no-review override in `merge-gate.sh` — window elapsed/running, hard stops, bot verdicts, pending reviewer checks, anchor failures, config, ledger rows
#
# Covers (Test Plan of Issue #1899 first):
#   - green CI, no bot review, HEAD anchor 11 min ago → met via the override,
#     and unreviewed-merge-ledger.sh writes a row for the merged PR
#   - same at 9 min → not met, with the window-running reason
#   - 11 min + a human CHANGES_REQUESTED on HEAD → blocked
#   - bot APPROVED on HEAD 3 min after the anchor → normal path, no ledger row
# Plus boundaries: bot CHANGES_REQUESTED on HEAD (never waived); a PENDING
#   reviewer check-run does not extend the window; failing build CI, an
#   unresolved thread, CONFLICTING all still block; an old committer date with
#   a recent check start is anchored to the check start; draft PR, unreadable
#   timeline and no check-run start time are ineligible; NO_REVIEW_OVERRIDE_MINUTES
#   off / invalid / custom; ci-only tier has nothing to waive.
# Issue #1939: a CodeRabbit rate-limit refusal (neutral run titled "Review rate
#   limited" and/or a "Review limit reached" comment) is not a verdict; a
#   reviewed neutral run and a pre-push notice still leave a verdict on HEAD.
# Issue #2432: a met normal gate sent to the ledger's merge --gate-json exits 9
#   with the --sha route named and nothing merged; malformed input keeps exit 4.
# Issue #2482: a Refs body plus a Closes commit trailer exits 10 and merges nothing.
# covers: .claude/scripts/merge-closing-refs.sh .claude/scripts/lib/merge_closing_refs.py .claude/pm-config.md
#
# Built on tests/lib/merge-gate-test-fixtures.sh without editing it: its fake gh
# is kept as gh.base, and a wrapper answers the PR-metadata, timeline,
# pm-config, merge-confirmation and label calls, delegating everything else.
# Negative control: SUT=<origin/main checkout>/.claude/scripts/merge-gate.sh
# makes the override cases FAIL (there is no override on main).
# Run from repo root: bash .claude/scripts/tests/merge-gate-no-review-override.test.sh
# shellcheck source=tests/lib/merge-gate-test-fixtures.sh
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/merge-gate-test-fixtures.sh"
LEDGER_SUT="${LEDGER_SUT:-$REPO_ROOT/.claude/scripts/unreviewed-merge-ledger.sh}"

mv "$BIN/gh" "$BIN/gh.base"
cat > "$BIN/gh" <<'EOF'
#!/usr/bin/env bash
ARGS=" $* "
case "$ARGS" in
  *" api repos/solo/repo/pulls/1 "*)
    [[ "${FAKE_PULL_FAIL:-0}" == 1 ]] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    jq -cn --arg c "${FAKE_CREATED_AT:-2026-07-21T09:58:00Z}" --argjson d "${FAKE_DRAFT:-false}" \
      '{number:1, created_at:$c, draft:$d, user:{login:"solo"}, head:{ref:"feature", repo:{full_name:"solo/repo"}}}'
    exit 0 ;;
  *" repos/solo/repo/actions/runs?head_sha="*)
    if [[ -n "${FAKE_RUNS:-}" ]]; then
      printf '%s' "$FAKE_RUNS" | jq '.workflow_runs |= map(. + {id:1,workflow_id:1,run_attempt:1,pull_requests:[],check_suite_id:1,html_url:"https://github.com/solo/repo/actions/runs/1",status:"completed",conclusion:"success"})'
      exit 0
    fi
    jq -cn --arg t "${FAKE_PUSH_AT:-2026-07-21T09:58:00Z}" \
      '{total_count:1, workflow_runs:[{id:1,workflow_id:1,run_attempt:1,event:"pull_request",created_at:$t,head_branch:"feature",
         pull_requests:[{number:1,base:{ref:"main",repo:{id:1}}}],check_suite_id:1,html_url:"https://github.com/solo/repo/actions/runs/1",status:"completed",conclusion:"success",
         head_sha:"deadbeefcafedeadbeefcafedeadbeefcafedead",head_repository:{full_name:"solo/repo"}}]}'
    exit 0 ;;
  *" repos/solo/repo/issues/1/comments?per_page=100 "*)
    if [[ -n "${FAKE_COMMENT_SEQUENCE:-}" ]]; then
      if [[ -e "$FAKE_COMMENT_SEQUENCE" ]]; then
        printf '%s' "$FAKE_LATE_COMMENTS"
      else
        touch "$FAKE_COMMENT_SEQUENCE"
        printf '%s' '[]'
      fi
      exit 0
    fi ;;
  *" repos/solo/repo/issues/1/timeline"*)
    [[ "${FAKE_TIMELINE_FAIL:-0}" == 1 ]] && { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    printf '%s' "${FAKE_TIMELINE:-[]}"; exit 0 ;;
  *" repos/solo/repo/contents/.claude/pm-config.md "*)
    [[ -z "${FAKE_PM_CONFIG:-}" ]] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    jq -cn --arg c "$(printf '%s' "$FAKE_PM_CONFIG" | base64 | tr -d '\n')" \
      '{type:"file", encoding:"base64", content:$c}'
    exit 0 ;;
  *" pr view 1 --repo solo/repo --json labels,changedFiles "*)
    jq -cn --argjson files "${FAKE_PR_FILES_JSON:-[]}" '{labels: [], changedFiles: ($files | length)}'
    exit 0 ;;
  *" repos/solo/repo/pulls/1/files?per_page=100 "*)
    jq_arg() { local prev="" a; for a in "$@"; do [[ "$prev" == "--jq" ]] && { printf '%s' "$a"; return; }; prev="$a"; done; }
    jq -r "$(jq_arg "$@")" <<<"${FAKE_PR_FILES_JSON:-[]}"
    exit 0 ;;
  *" pr merge 1 --repo solo/repo --squash --match-head-commit "*)
    [[ -n "${FAKE_MERGE_LOG:-}" ]] && printf '%s\n' "$*" >>"$FAKE_MERGE_LOG"
    merged_head=""
    prev=""
    for a in "$@"; do
      [[ "$prev" == "--match-head-commit" ]] && merged_head="$a"
      prev="$a"
    done
    [[ -n "${FAKE_NRO_STATE_PATH:-}" && "$merged_head" == "${FAKE_MERGED_HEAD:-deadbeefcafedeadbeefcafedeadbeefcafedead}" ]] || exit 1
    [[ "$(cat "$FAKE_NRO_STATE_PATH")" == OPEN && "${FAKE_NRO_REFUSE:-0}" == 0 ]] || exit 1
    snapshot="$HOME/.claude/unreviewed-merge-snapshots/solo/repo/pr-1.json"
    if [[ "${FAKE_NRO_EXPECT_REVIEWED:-0}" == 1 ]]; then
      [[ ! -e "$snapshot" ]] || exit 1
    else
      [[ -s "$snapshot" ]] || exit 1
    fi
    if [[ -n "${FAKE_NRO_MERGE_READY:-}" ]]; then
      touch "$FAKE_NRO_MERGE_READY"
      sleep 1
    fi
    printf '%s\n' MERGED >"$FAKE_NRO_STATE_PATH"
    exit 0 ;;
  *" pr view 1 --repo solo/repo --json state,headRefOid,mergeStateStatus "*)
    jq -cn --arg state "$(cat "$FAKE_NRO_STATE_PATH")" --arg head "${FAKE_MERGED_HEAD:-deadbeefcafedeadbeefcafedeadbeefcafedead}"       --arg merge "${FAKE_NRO_MERGE_STATE:-CLEAN}" '{state:$state,headRefOid:$head,mergeStateStatus:$merge}'
    exit 0 ;;
  *" pr view 1 --repo solo/repo --json state --jq .state "*)
    if [[ "${FAKE_NRO_BREAK_LOCK:-0}" == 1 ]]; then
      mv "$CLAUDE_STATE_LOCK_HELD" "$CLAUDE_STATE_LOCK_HELD.changed" || exit 1
    fi
    cat "$FAKE_NRO_STATE_PATH"
    exit $? ;;
  *" pr view 1 --repo solo/repo --json state,headRefOid,mergeCommit,mergedAt,title,url "*)
    state="${FAKE_MERGED_STATE:-MERGED}"
    if [[ -n "${FAKE_NRO_STATE_PATH:-}" ]]; then state="$(cat "$FAKE_NRO_STATE_PATH")"; fi
    jq -cn --arg s "$state" --arg h "${FAKE_MERGED_HEAD:-deadbeefcafedeadbeefcafedeadbeefcafedead}" \
      '{state:$s, headRefOid:$h, mergeCommit:{oid:"feedface00000000000000000000000000000001"},
        mergedAt:"2026-11-06T06:00:00Z", title:"Fixture PR", url:"https://github.com/solo/repo/pull/1"}'
    exit 0 ;;
  *" pr view 1 --repo solo/repo --json title,body,headRefOid "*)
    jq -cn --arg head "${FAKE_MERGED_HEAD:-deadbeefcafedeadbeefcafedeadbeefcafedead}" \
      --arg title "${FAKE_LIVE_TITLE:-Fixture PR}" \
      --arg body "${FAKE_LIVE_BODY:-No closing keyword here.}" \
      '{title:$title, body:$body, headRefOid:$head}'
    exit 0 ;;
  *" label create "*) exit 0 ;;
  *" pr edit 1 --repo solo/repo --add-label merged-unreviewed "*)
    [[ "${FAKE_LABEL_FAIL:-0}" == 1 ]] && exit 1; exit 0 ;;
  *" pr view "*headRefOid*)
    if [[ -n "${FAKE_PR_OVERRIDE:-}" ]]; then printf '%s' "$FAKE_PR_OVERRIDE"; exit 0; fi ;;
  *closingIssuesReferences*)
    if [[ "${FAKE_CLOSING_QUERY_FAIL:-0}" == 1 ]]; then
      echo "gh: Server Error (HTTP 500)" >&2
      exit 1
    fi
    if [[ -n "${FAKE_CLOSING_RAW:-}" ]]; then
      printf '%s' "$FAKE_CLOSING_RAW"
      exit 0
    fi
    head="${FAKE_MERGED_HEAD:-deadbeefcafedeadbeefcafedeadbeefcafedead}"
    jq -cn --arg head "$head" \
      --arg title "${FAKE_CLOSING_TITLE:-Fixture PR}" \
      --arg body "${FAKE_CLOSING_BODY:-No closing keyword here.}" \
      --arg message "${FAKE_CLOSING_MESSAGE:-implement the change}" \
      --argjson links "${FAKE_CLOSING_LINKS:-[]}" \
      '{data:{repository:{nameWithOwner:"solo/repo",pullRequest:{number:1,headRefOid:$head,title:$title,body:$body,
         closingIssuesReferences:{pageInfo:{hasNextPage:false},nodes:$links},
         commits:{totalCount:1,pageInfo:{hasNextPage:false,endCursor:null},
           nodes:[{commit:{oid:$head,message:$message}}]}}}}}'
    exit 0 ;;
  *graphql*)
    if [[ -n "${FAKE_THREADS:-}" ]]; then
      jq -cn --argjson nodes "$FAKE_THREADS" \
        '{data:{repository:{pullRequest:{reviewThreads:{pageInfo:{hasNextPage:false, endCursor:null}, nodes:$nodes}}}}}'
      exit 0
    fi ;;
esac
exec "$(dirname "$0")/gh.base" "$@"
EOF
chmod +x "$BIN/gh"

ago() { jq -rn --argjson s "$1" '(now - $s) | floor | todateiso8601'; }
# A check-run with a real started_at (the fixture's cr() has none).
run() { # id name conclusion started_secs_ago [app_slug] [status]
  jq -cn --argjson id "$1" --arg name "$2" --arg concl "$3" --arg st "$(ago "$4")" \
         --arg slug "${5:-gha}" --arg status "${6:-completed}" \
    '{id:$id, name:$name, status:$status,
      conclusion:(if $status == "completed" then $concl else null end),
      started_at:$st, completed_at:(if $status == "completed" then $st else null end),
      check_suite:{id:($id * 10)}, app:{slug:$slug, id:15368}}'
}

OUT="" RC=0
run_gate() { # $1 = check-runs bundle
  OUT=$(PATH="$BIN:$PATH" FAKE_CHECK_RUNS="$1" \
        FAKE_REVIEWS="${FAKE_REVIEWS:-[]}" FAKE_PR_COMMENTS="${FAKE_PR_COMMENTS:-[]}" \
        FAKE_ISSUE_COMMENTS="${FAKE_ISSUE_COMMENTS:-[]}" \
        FAKE_COMMENT_SEQUENCE="${FAKE_COMMENT_SEQUENCE:-}" FAKE_LATE_COMMENTS="${FAKE_LATE_COMMENTS:-[]}" \
        "$SUT" 1 2>"$TMP/gate.err")
  RC=$?
}
j() { printf '%s' "$OUT" | jq -r "$1" 2>/dev/null; }
has_missing() { printf '%s' "$OUT" | jq -e --arg s "$1" '[.missing[]? | select(contains($s))] | length > 0' >/dev/null 2>&1 && echo yes || echo no; }
reset() { unset FAKE_REVIEWS FAKE_PR_COMMENTS FAKE_ISSUE_COMMENTS FAKE_PM_CONFIG FAKE_THREADS \
  FAKE_DRAFT FAKE_TIMELINE FAKE_TIMELINE_FAIL FAKE_PULL_FAIL FAKE_PR_OVERRIDE FAKE_PR_FILES_JSON \
  FAKE_MERGED_STATE FAKE_MERGED_HEAD FAKE_LABEL_FAIL FAKE_RUNS FAKE_PUSH_AT \
  FAKE_CREATED_AT FAKE_BRANCH_JSON FAKE_BRANCH_PROTECTED FAKE_REQUIRED_STATUS_CHECKS FAKE_COMMIT_STATUSES
  : >"$FAKE_MERGE_LOG"; }
# Every fake `gh pr merge` call lands here, so "nothing merged" is assertable.
export FAKE_MERGE_LOG="$TMP/merge-calls.log"
merge_calls() { [[ -s "$FAKE_MERGE_LOG" ]] && wc -l <"$FAKE_MERGE_LOG" | tr -d ' ' || echo 0; }
LEDGER_FILE="$HOME/.claude/unreviewed-merges.json"
ledger_rows() { [[ -s "$LEDGER_FILE" ]] && jq '.entries | length' "$LEDGER_FILE" || echo 0; }
record() { printf '%s' "$OUT" | PATH="$BIN:$PATH" "$LEDGER_SUT" record --pr 1 --repo solo/repo --gate-json - 2>"$TMP/ledger.err"; }

GREEN_11="$(bundle "$(run 1 build success 660)")"
NEED_APPROVAL="need 1 explicit CodeRabbit or CodeAnt APPROVED review"

echo "=== Issue #2225: a review request arrives after the gate's first comment read ==="
reset
FAKE_COMMENT_SEQUENCE="$TMP/comment-sequence"
FAKE_LATE_COMMENTS=$(jq -cn --arg t "$(ago 30)" \
  '[{user:{login:"solo"},created_at:$t,body:"@codeant-ai review"}]')
run_gate "$GREEN_11"
check_eq "false" "$(j .met)" "late request keeps gate closed"
check_eq "review_request" "$(j .no_review_override.anchor_source)" "late request replaces push anchor"
check_eq "window_running" "$(j .no_review_override.reason)" "late request starts its own wait"

rm -f "$FAKE_COMMENT_SEQUENCE"
FAKE_LATE_COMMENTS=$(jq -cn --arg sha "$HEAD_SHA" --arg t "$(ago 30)" '
  [{user:{login:"codeant-ai[bot]"},created_at:$t,
    body:("<!-- codeant-review-status:" + ([{done:true,headSha:$sha}] | tojson) + "-->")}]')
run_gate "$GREEN_11"
check_eq "false" "$(j .met)" "late exact reviewer verdict keeps gate closed"
check_eq "verdict_on_head" "$(j .no_review_override.reason)" "late exact reviewer verdict holds the waiver"

rm -f "$FAKE_COMMENT_SEQUENCE"
FAKE_LATE_COMMENTS=$(jq -cn --arg t "$(ago 30)" '
  [{user:{login:"codeant-ai[bot]"},created_at:$t,body:"The review is queued."}]')
run_gate "$GREEN_11"
check_eq "true" "$(j .no_review_override.applied)" "a fresh bot status without a verdict leaves the existing override available"
unset FAKE_COMMENT_SEQUENCE FAKE_LATE_COMMENTS

echo "=== TP1: green CI, no bot review, HEAD 11 min ago -> met via override + ledger row ==="
reset; rm -f "$LEDGER_FILE"
run_gate "$GREEN_11"
check_eq "0"                  "$RC"                                   "TP1 exit 0"
check_eq "true"               "$(j .met)"                             "TP1 met"
check_eq "no-review-override" "$(j .path)"                            "TP1 path is no-review-override"
check_eq "true"               "$(j .no_review_override.applied)"      "TP1 override applied"
check_eq "600"                "$(j .no_review_override.window_seconds)" "TP1 default window is 10 min"
check_eq "false"              "$(j .primary_review_met)"              "TP1 primary_review_met stays false"
check_eq "yes"                "$(printf '%s' "$OUT" | jq -r '[.no_review_override.waived_reasons[] | select(contains("APPROVED review"))] | if length > 0 then "yes" else "no" end')" "TP1 the approval reason is recorded as waived"
check_eq "earliest_head_check_start" "$(j .no_review_override.anchor_source)" "TP1 anchored to the HEAD check-run start (old committer date)"
check_eq "coderabbitai[bot]"  "$(j '.no_review_override.missing_reviewers[0].reviewer')" "TP1 missing reviewers are named"
check_eq "no_head_signal"     "$(j '.no_review_override.missing_reviewers[0].reason')" "TP1 ... with a reason"
check_eq "recorded"           "$(record)"                             "TP1 ledger records the merge"
check_eq "1"                  "$(ledger_rows)"                        "TP1 ledger has one row"
check_eq "solo/repo#1@deadbee pending true" "$(jq -r '.entries[0] | "\(.repo)#\(.pr)@\(.head_sha[0:7]) \(.backfill_status) \(.label_applied)"' "$LEDGER_FILE")" "TP1 row fields"
check_eq "feedface00000000000000000000000000000001" "$(jq -r '.entries[0].merge_commit_sha' "$LEDGER_FILE")" "TP1 merge commit recorded"
check_eq "already-recorded"   "$(record)"                             "TP1 re-record is idempotent"
check_eq "1"                  "$(ledger_rows)"                        "TP1 still one row"
check_eq "1" "$(PATH="$BIN:$PATH" "$LEDGER_SUT" list --repo SOLO/Repo --pending | jq length)" "TP1 list --repo --pending finds it"
check_eq "updated" "$(PATH="$BIN:$PATH" "$LEDGER_SUT" backfill --pr 1 --repo solo/repo --sha "$HEAD_SHA" --status reviewed-clean)" "TP1 backfill status update"
check_eq "0" "$(PATH="$BIN:$PATH" "$LEDGER_SUT" list --pending | jq length)" "TP1 no longer pending after backfill"

echo "=== TP2: same at 9 min -> not met ==="
reset; rm -f "$LEDGER_FILE"
# Sample this timestamp at the point of use; earlier cases must not age it.
run_gate "$(bundle "$(run 1 build success 540)")"
check_eq "1"     "$RC"                                  "TP2 exit 1"
check_eq "false" "$(j .met)"                            "TP2 not met"
check_eq "false" "$(j .no_review_override.applied)"     "TP2 not applied"
check_eq "yes"   "$(has_missing "override window not elapsed")" "TP2 window-running reason"
check_eq "yes"   "$(has_missing "$NEED_APPROVAL")"      "TP2 the normal reviewer reason still blocks"
record >/dev/null; check_eq "4" "$?" "TP2 ledger refuses an unmet gate"
check_eq "0"     "$(ledger_rows)"                       "TP2 no ledger row"

echo "=== Retired app signals do not enter the override or its anchor (#2192) ==="
reset
FAKE_REVIEWS="$(jq -cn --arg sha "$HEAD_SHA" --arg t "$(ago 300)" \
  '[{user:{login:"graphite-app[bot]",type:"Bot"}, commit_id:$sha, state:"APPROVED", body:"Graphite result", submitted_at:$t}]')"
FAKE_PR_COMMENTS="$(jq -cn --arg sha "$HEAD_SHA" '[{id:915,user:{login:"graphite-app[bot]"},commit_id:$sha,body:"Graphite finding"}]')"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 'Graphite / AI Reviews' success 900 graphite-app)")"
check_eq "window_elapsed" "$(j .no_review_override.reason)" "retired app cannot veto an elapsed override"
check_eq "true" "$(j .no_review_override.applied)" "green build with retired app signals still applies the override"
check_eq "0" "$(j '.no_review_override.verdicts_on_head | length')" "retired review, comment, and check are not verdicts"
check_eq "false" "$(j '[.no_review_override.missing_reviewers[]?.reviewer] | index("graphite-app[bot]") != null')" "retired app is absent from the reviewer inventory"
reset
run_gate "$(bundle "$(run 1 build success 540)" "$(run 2 'Graphite / AI Reviews' success 1200 graphite)")"
check_eq "window_running" "$(j .no_review_override.reason)" "an earlier retired check does not shorten the build-anchored window"
run_gate "$(bundle "$(run 2 'Graphite / AI Reviews' success 900 graphite-app)")"
check_eq "false" "$(j .met)" "retired checks alone do not satisfy the gate"
check_eq "anchor_unavailable: no HEAD check-run start time" "$(j .no_review_override.reason)" "retired check alone cannot anchor the override"
run_gate "$(bundle "$(run 1 build success 540)" "$(run 2 'Graphite / AI Reviews' success 1200 graphite-app | jq -c 'del(.app)')")"
check_eq "window_running" "$(j .no_review_override.reason)" "legacy Graphite without a publisher cannot anchor the override"

echo "=== TP3: 11 min + human CHANGES_REQUESTED on HEAD -> blocked ==="
reset
FAKE_REVIEWS="$(jq -cn --arg sha "$HEAD_SHA" --arg t "$(ago 300)" \
  '[{user:{login:"alice",type:"User"}, commit_id:$sha, state:"CHANGES_REQUESTED", body:"no", submitted_at:$t}]')"
FAKE_PR_OVERRIDE="$(jq -cn --arg h "$HEAD_SHA" '{number:1, state:"OPEN", headRefOid:$h, baseRefName:"main",
  mergeStateStatus:"BLOCKED", mergeable:"MERGEABLE", reviewDecision:"CHANGES_REQUESTED", author:{login:"solouser", type:"User"}}')"
export FAKE_PR_OVERRIDE
run_gate "$GREEN_11"
check_eq "false" "$(j .met)"                            "TP3 not met"
check_eq "yes"   "$(has_missing "human reviewer(s) requested changes")" "TP3 human block survives the override"
check_eq "no"    "$(has_missing "$NEED_APPROVAL")"      "TP3 only the reviewer-coverage reason was waived"

echo "=== TP4: bot APPROVED on HEAD at 3 min -> normal path, no ledger row ==="
reset; rm -f "$LEDGER_FILE"
FAKE_REVIEWS="$(jq -cn --arg sha "$HEAD_SHA" --arg t "$(ago 480)" \
  '[{user:{login:"coderabbitai[bot]",type:"Bot"}, commit_id:$sha, state:"APPROVED",
     body:"Actionable comments posted: 0. Reviewed 3 files; behaviour preserved.", submitted_at:$t}]')"
run_gate "$GREEN_11"
check_eq "true"  "$(j .met)"                            "TP4 met"
check_eq "cr"    "$(j .path)"                           "TP4 normal cr path"
check_eq "false" "$(j .no_review_override.applied)"     "TP4 override not applied"
check_eq "not_needed" "$(j .no_review_override.reason)" "TP4 reason: the normal path met, nothing to waive"
record >/dev/null; check_eq "4" "$?" "TP4 ledger refuses a normal-path merge"
check_eq "0"     "$(ledger_rows)"                       "TP4 no ledger row"

echo "=== bot CHANGES_REQUESTED on HEAD at 11 min -> blocked, never waived ==="
reset
FAKE_REVIEWS="$(jq -cn --arg sha "$HEAD_SHA" --arg t "$(ago 300)" \
  '[{user:{login:"codeant-ai[bot]",type:"Bot"}, commit_id:$sha, state:"CHANGES_REQUESTED", body:"Bug at line 3", submitted_at:$t}]')"
run_gate "$GREEN_11"
check_eq "false" "$(j .met)"                            "bot CR: not met"
check_eq "false" "$(j .no_review_override.applied)"     "bot CR: override not applied"

echo "=== bot inline comment on HEAD -> verdict ==="
reset
FAKE_PR_COMMENTS="$(jq -cn --arg sha "$HEAD_SHA" '[{id:9, user:{login:"cursor[bot]"}, commit_id:$sha, body:"bug"}]')"
run_gate "$GREEN_11"
check_eq "false" "$(j .no_review_override.applied)"     "inline bot comment on HEAD disables the override"

echo "=== pending reviewer check-run at 11 min -> met (does not extend the window) ==="
reset
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 CodeRabbit null 600 coderabbitai in_progress)")"
check_eq "true"  "$(j .met)"                            "pending reviewer check: met"
check_eq "CodeRabbit" "$(j '.no_review_override.excluded_reviewer_checks[0].name')" "pending reviewer check recorded as excluded"
check_eq "review_in_progress" "$(j '.no_review_override.missing_reviewers[] | select(.reviewer == "coderabbitai[bot]") | .reason')" "pending reviewer reason"

echo "=== completed reviewer check-run on HEAD -> verdict (normal path) ==="
reset
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 "Cursor Bugbot" neutral 600 cursor)")"
check_eq "false" "$(j .no_review_override.applied)"     "completed reviewer check disables the override"

echo "=== reviewer refusal (usage limit) + neutral check -> not a verdict ==="
reset
FAKE_ISSUE_COMMENTS="$(jq -cn --arg t "$(ago 500)" '[{id:5, user:{login:"cursor[bot]"}, created_at:$t, body:"Bugbot couldn'"'"'t run: usage limit reached"}]')"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 "Cursor Bugbot" neutral 600 cursor)")"
check_eq "true"  "$(j .no_review_override.applied)"     "refused run is not a verdict"

echo "=== #2680 author-license refusal is not a CodeAnt verdict ==="
reset
license_body=$(printf '%s\n' \
  "**CodeAnt couldn't review this PR because the latest commit's author email, \`cursoragent@cursor.com\`, doesn't have an assigned AI Code Review license.**" \
  "git show -s --format='%ae' $HEAD_SHA")
FAKE_ISSUE_COMMENTS="$(jq -cn --arg t "$(ago 500)" --arg body "$license_body" \
  '[{id:9, user:{login:"codeant-ai[bot]"}, created_at:$t, updated_at:$t, body:$body}]')"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 CodeAnt neutral 600 codeant-ai)")"
check_eq "true" "$(j .no_review_override.applied)" "#2680 license refusal is not a CodeAnt verdict"
check_eq "capability_failure" "$(j '.no_review_override.missing_reviewers[] | select(.reviewer == "codeant-ai[bot]") | .reason')" "#2680 license refusal is capability_failure"

echo "=== refusal older than the HEAD check-run never suppresses its verdict ==="
reset
FAKE_ISSUE_COMMENTS="$(jq -cn --arg t "$(ago 700)" '[{id:5, user:{login:"cursor[bot]"}, created_at:$t, body:"Bugbot couldn'"'"'t run: usage limit reached"}]')"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 "Cursor Bugbot" neutral 600 cursor)")"
check_eq "false" "$(j .no_review_override.applied)"     "pre-push refusal does not discount a current-HEAD check verdict"

# Issue #1939: CodeRabbit's rate-limit refusal is a neutral check-run whose
# output.title reads "Review rate limited", plus a "Review limit reached"
# summary comment created about a second BEFORE the run's started_at and
# rewritten in place (updated_at) on later pushes. None of that is a verdict.
titled() { printf '%s' "$1" | jq -c --arg t "$2" '.output = {title: $t, summary: ""}'; }
cr_notice() { # created_secs_ago updated_secs_ago [headCommitId, default HEAD]
  jq -cn --arg c "$(ago "$1")" --arg u "$(ago "$2")" --arg sha "${3:-$HEAD_SHA}" \
    '[{id:7, user:{login:"coderabbitai[bot]"}, created_at:$c, updated_at:$u,
       body:("<!-- This is an auto-generated comment: rate limited by coderabbit.ai -->\n> [!WARNING]\n> ## Review limit reached\n> - [ ] <!-- {\"checkboxId\":\"x\",\"headCommitId\":\"" + $sha + "\"} --> **Run on-demand review**")}]'
}
cr_limited() { titled "$(run 2 CodeRabbit neutral 600 coderabbitai)" "Review rate limited"; }
cr_reviewed() { titled "$(run 2 CodeRabbit neutral 600 coderabbitai)" "Review completed"; }

echo "=== #1939 AC1: CodeRabbit rate-limited on HEAD, 11 min -> override applies ==="
reset
FAKE_ISSUE_COMMENTS="$(cr_notice 601 601)"
run_gate "$(bundle "$(run 1 build success 660)" "$(cr_limited)")"
check_eq "true"  "$(j .met)"                            "AC1 met"
check_eq "no-review-override" "$(j .path)"              "AC1 path is no-review-override"
check_eq "true"  "$(j .no_review_override.applied)"     "AC1 rate-limited neutral run is not a verdict"
check_eq "0"     "$(j '.no_review_override.verdicts_on_head | length')" "AC1 no verdicts on HEAD"
check_eq "capability_failure" "$(j '.no_review_override.missing_reviewers[] | select(.reviewer == "coderabbitai[bot]") | .reason')" "AC1 CodeRabbit recorded as a capability failure"

echo "=== #1939: notice 1s before the run, run carries no output title -> still a refusal ==="
reset
FAKE_ISSUE_COMMENTS="$(cr_notice 601 601)"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 CodeRabbit neutral 600 coderabbitai)")"
check_eq "true"  "$(j .no_review_override.applied)"     "notice within the start skew discounts the run"

echo "=== #1939: notice rewritten in place after the run started -> refusal (updated_at) ==="
reset
FAKE_ISSUE_COMMENTS="$(cr_notice 3000 400)"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 CodeRabbit neutral 600 coderabbitai)")"
check_eq "true"  "$(j .no_review_override.applied)"     "an in-place rewrite dates the notice by updated_at"

echo "=== #1939: run titled as rate-limited, no comment at all -> refusal ==="
reset
run_gate "$(bundle "$(run 1 build success 660)" "$(cr_limited)")"
check_eq "true"  "$(j .no_review_override.applied)"     "the run's own rate-limited title discounts it"
check_eq "capability_failure" "$(j '.no_review_override.missing_reviewers[] | select(.reviewer == "coderabbitai[bot]") | .reason')" "a title-only refusal is reported as a capability failure"

echo "=== #1939 AC2: neutral check-run with real findings, no notice -> verdict ==="
reset
run_gate "$(bundle "$(run 1 build success 660)" "$(cr_reviewed)")"
check_eq "false" "$(j .no_review_override.applied)"     "AC2 a reviewed neutral run still disables the override"
check_eq "verdict_on_head" "$(j .no_review_override.reason)" "AC2 reason: verdict_on_head"
check_eq "check_neutral" "$(j '.no_review_override.verdicts_on_head[0].kind')" "AC2 the neutral check is the verdict"

echo "=== #1939 AC3: rate-limit notice from before the HEAD push never suppresses a later real verdict ==="
reset
FAKE_ISSUE_COMMENTS="$(cr_notice 900 900)"
run_gate "$(bundle "$(run 1 build success 660)" "$(cr_reviewed)")"
check_eq "false" "$(j .no_review_override.applied)"     "AC3 pre-push notice does not discount the current run"
check_eq "verdict_on_head" "$(j .no_review_override.reason)" "AC3 reason: verdict_on_head"
reset
FAKE_ISSUE_COMMENTS="$(cr_notice 665 665)"
run_gate "$(bundle "$(run 1 build success 660)" "$(cr_reviewed)")"
check_eq "false" "$(j .no_review_override.applied)"     "AC3 notice just outside the 60s skew does not discount the run"

echo "=== #1939: a notice naming ANOTHER commit inside the skew never discounts this HEAD's run ==="
reset
FAKE_ISSUE_COMMENTS="$(cr_notice 601 601 1111111111111111111111111111111111111111)"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 CodeRabbit neutral 600 coderabbitai)")"
check_eq "false" "$(j .no_review_override.applied)"     "another HEAD's refusal does not discount the current run"
check_eq "verdict_on_head" "$(j .no_review_override.reason)" "... reason: verdict_on_head"

echo "=== #1939: an UNNAMED notice inside the pre-run skew never discounts the run ==="
reset
FAKE_ISSUE_COMMENTS="$(jq -cn --arg t "$(ago 601)" '[{id:7, user:{login:"coderabbitai[bot]"}, created_at:$t, updated_at:$t, body:"## Review limit reached"}]')"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 CodeRabbit neutral 600 coderabbitai)")"
check_eq "false" "$(j .no_review_override.applied)"     "the skew needs a notice that names HEAD"

echo "=== #1939: an UNNAMED notice earlier in the run's started_at second never discounts the run ==="
reset
SAME_SEC="$(ago 600)"
FAKE_ISSUE_COMMENTS="$(jq -cn --arg t "${SAME_SEC%Z}.200Z" '[{id:7, user:{login:"coderabbitai[bot]"}, created_at:$t, updated_at:$t, body:"## Review limit reached"}]')"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 CodeRabbit neutral 600 coderabbitai | jq -c --arg st "${SAME_SEC%Z}.900Z" '.started_at = $st')")"
check_eq "false" "$(j .no_review_override.applied)"     "a same-second unnamed notice (fractions truncated) stays a verdict"
check_eq "verdict_on_head" "$(j .no_review_override.reason)" "... reason: verdict_on_head"

echo "=== #1939: reviewer check-run with no started_at is never discounted by a notice ==="
reset
FAKE_ISSUE_COMMENTS="$(cr_notice 601 601)"
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 CodeRabbit neutral 600 coderabbitai | jq -c '.started_at = null')")"
check_eq "false" "$(j .no_review_override.applied)"     "unreadable run start keeps the run a verdict"

echo "=== hard stops at 11 min ==="
reset
run_gate "$(bundle "$(run 1 build failure 660)")"
check_eq "false" "$(j .met)"                            "failing build CI: not met"
check_eq "yes"   "$(has_missing "failing check-run")"   "failing build CI reason kept"
reset
run_gate "$(bundle "$(run 1 build success 660)" "$(run 2 tests null 600 gha in_progress)")"
check_eq "false" "$(j .met)"                            "incomplete build CI: not met"
reset
export FAKE_THREADS='[{"isResolved":false,"comments":{"nodes":[{"databaseId":1,"body":"x","author":{"login":"alice","__typename":"User"}}]}}]'
run_gate "$GREEN_11"
check_eq "false" "$(j .met)"                            "unresolved thread: not met"
check_eq "yes"   "$(has_missing "unresolved review thread")" "unresolved thread reason kept"
reset
FAKE_PR_OVERRIDE="$(jq -cn --arg h "$HEAD_SHA" '{number:1, state:"OPEN", headRefOid:$h, baseRefName:"main",
  mergeStateStatus:"DIRTY", mergeable:"CONFLICTING", reviewDecision:"", author:{login:"solouser", type:"User"}}')"
export FAKE_PR_OVERRIDE
run_gate "$GREEN_11"
check_eq "false" "$(j .met)"                            "CONFLICTING: not met"
check_eq "yes"   "$(has_missing "CONFLICTING")"         "CONFLICTING reason kept"

echo "=== anchor ==="
reset
FAKE_TIMELINE="$(jq -cn --arg t "$(ago 300)" '[{event:"head_ref_force_pushed", created_at:$t}]')"
export FAKE_TIMELINE
run_gate "$GREEN_11"
check_eq "false" "$(j .met)"                            "recent force-push event re-anchors the window"
check_eq "head_ref_force_pushed" "$(j .no_review_override.anchor_source)" "force-push anchor source"
reset; export FAKE_DRAFT=true
run_gate "$GREEN_11"
check_eq "draft_pr" "$(j .no_review_override.reason)"  "draft PR is ineligible"
check_eq "false" "$(j .met)"                            "draft PR: not met"
reset; export FAKE_TIMELINE_FAIL=1
run_gate "$GREEN_11"
check_eq "false" "$(j .met)"                            "unreadable timeline: not met"
check_eq "yes" "$(j '.no_review_override.reason | startswith("anchor_unavailable") | if . then "yes" else "no" end')" "unreadable timeline: anchor_unavailable"
reset
run_gate "$(bundle "$(cr 1 build success 100)")"
check_eq "false" "$(j .met)"                            "no check-run start time: not met"

echo "=== config ==="
policy() { printf '# PM Config\n\n## Review policy\n\n```ini\nNO_REVIEW_OVERRIDE_MINUTES=%s\n```\n' "$1"; }
reset; FAKE_PM_CONFIG="$(policy off)"; export FAKE_PM_CONFIG
run_gate "$GREEN_11"
check_eq "false" "$(j .met)"                            "off: not met"
check_eq "disabled" "$(j .no_review_override.reason)"  "off: disabled"
reset; FAKE_PM_CONFIG="$(policy soon)"; export FAKE_PM_CONFIG
run_gate "$GREEN_11"
check_eq "disabled" "$(j .no_review_override.reason)"  "invalid value: disabled"
reset; FAKE_PM_CONFIG="$(policy 30)"; export FAKE_PM_CONFIG
run_gate "$GREEN_11"
check_eq "1800" "$(j .no_review_override.window_seconds)" "custom 30 min window"
check_eq "false" "$(j .met)"                            "custom 30 min window not elapsed at 11 min"
reset
export FAKE_PM_CONFIG='# PM Config

## Review policy

| Tier | Gate | Paths | Labels |
|------|------|-------|--------|
| docs | ci-only | docs/** | |
'
export FAKE_PR_FILES_JSON='[{"filename":"docs/a.md"}]'
run_gate "$GREEN_11"
check_eq "true"  "$(j .met)"                            "ci-only tier: met"
check_eq "false" "$(j .no_review_override.applied)"     "ci-only tier: override not applied (nothing to waive)"

echo "=== ledger refusals ==="
reset; rm -f "$LEDGER_FILE"
run_gate "$GREEN_11"
FAKE_MERGED_STATE=OPEN; export FAKE_MERGED_STATE
record >/dev/null; check_eq "4" "$?" "ledger refuses an unmerged PR"
unset FAKE_MERGED_STATE; export FAKE_MERGED_HEAD=1111111111111111111111111111111111111111
record >/dev/null; check_eq "4" "$?" "ledger refuses a head mismatch"
unset FAKE_MERGED_HEAD; export FAKE_LABEL_FAIL=1
check_eq "recorded" "$(record)" "label failure still records"
check_eq "false" "$(jq -r '.entries[0].label_applied' "$LEDGER_FILE")" "label failure recorded as label_applied:false"

echo "=== anchor never predates the PR adopting HEAD (pull_request run) ==="
reset; export FAKE_PUSH_AT; FAKE_PUSH_AT="$(ago 300)"
run_gate "$GREEN_11"
check_eq "false" "$(j .no_review_override.applied)" "checks older than the push do not start the window"
check_eq "pr_head_adoption" "$(j .no_review_override.anchor_source)" "anchored to the PR adopting HEAD"
unset FAKE_PUSH_AT
reset; export FAKE_RUNS='{"total_count":1,"workflow_runs":[{"event":"push","created_at":"2026-07-21T09:58:00Z","head_branch":"other","head_sha":"deadbeefcafedeadbeefcafedeadbeefcafedead","head_repository":{"full_name":"solo/repo"}}]}'
run_gate "$GREEN_11"
check_eq "false" "$(j .no_review_override.applied)" "only another branch push run: override ineligible"
check_eq "anchor_unavailable: no pull_request workflow run for HEAD on feature" "$(j .no_review_override.reason)" "ineligible reason names the missing pull_request run"
unset FAKE_RUNS

echo "=== issue #1932: hollow vs substantive HEAD approval on every reviewer path ==="
# A hollow approval (empty body, no footprint) is no verdict, so the override
# still applies; a substantive one is a verdict and disables it — on cr, bugbot
# AND greptile (where the gate itself computes no review_evidence).
run_gate_on() { # $1 = reviewer path, $2 = check-runs bundle, [$3 = gate script, default the SUT]
  OUT=$(PATH="$BIN:$PATH" FAKE_CHECK_RUNS="$2" \
        FAKE_REVIEWS="${FAKE_REVIEWS:-[]}" FAKE_PR_COMMENTS="${FAKE_PR_COMMENTS:-[]}" \
        FAKE_ISSUE_COMMENTS="${FAKE_ISSUE_COMMENTS:-[]}" \
        "${3:-$SUT}" 1 --reviewer "$1" 2>"$TMP/gate.err")
  RC=$?
}
head_approval() { # $1 = body, [$2 = approving bot, default CodeRabbit]
  jq -cn --arg sha "$HEAD_SHA" --arg t "$(ago 480)" --arg b "$1" --arg l "${2:-coderabbitai[bot]}" \
    '[{user:{login:$l,type:"Bot"}, commit_id:$sha, state:"APPROVED", body:$b, submitted_at:$t}]'
}
SUBSTANTIVE_BODY="Actionable comments posted: 0. Reviewed 3 files; behaviour preserved."
for bot in "coderabbitai[bot]" "codeant-ai[bot]"; do
  for path in cr bugbot greptile; do
    reset; FAKE_REVIEWS="$(head_approval "" "$bot")"
    run_gate_on "$path" "$GREEN_11"
    check_eq "$path" "$(j .reviewer)" "#1932 $bot $path: gate ran on the $path path"
    check_eq "true"  "$(j .no_review_override.applied)" "#1932 $bot $path: hollow HEAD approval is no verdict -> override applied"
    check_eq "true"  "$(j .met)" "#1932 $bot $path: hollow HEAD approval -> met via the override"
    reset; FAKE_REVIEWS="$(head_approval "$SUBSTANTIVE_BODY" "$bot")"
    run_gate_on "$path" "$GREEN_11"
    check_eq "false" "$(j .no_review_override.applied)" "#1932 $bot $path: substantive HEAD approval disables the override"
  done
done
# Fail closed: with the evaluator unusable the Greptile path discounts nothing,
# so the hollow approval is still a verdict and the override stays off.
reset; FAKE_REVIEWS="$(head_approval "")"
mkdir -p "$TMP/nro-sut/lib"
cp "$(dirname "$SUT")"/*.sh "$TMP/nro-sut/"; cp "$(dirname "$SUT")"/lib/*.sh "$(dirname "$SUT")"/lib/*.jq "$TMP/nro-sut/lib/"
if [[ -f "$(dirname "$SUT")/lib/check_run_workflows.py" ]]; then cp "$(dirname "$SUT")/lib/check_run_workflows.py" "$TMP/nro-sut/lib/"; fi
printf '#!/usr/bin/env bash\necho "not json"\n' > "$TMP/nro-sut/review-substance.sh"; chmod +x "$TMP/nro-sut/review-substance.sh"
run_gate_on greptile "$GREEN_11" "$TMP/nro-sut/merge-gate.sh"
check_eq "false" "$(j .no_review_override.applied)" "#1932 greptile: broken evaluator -> hollow approval still a verdict, override off"

echo "=== merge-site contracts: refresh the gate right before an override merge ==="
SKILLS_DIR="$SCRIPT_DIR/../../skills"
prose_has() { grep -qF "$2" "$1" && echo yes || echo no; }
check_eq "yes" "$(prose_has "$SKILLS_DIR/merge/SKILL.md" 'First **re-run `merge-gate.sh` into the gate JSON** after AC verification')" \
  "/merge re-runs merge-gate.sh after AC verification before an override merge"
check_eq "yes" "$(prose_has "$SKILLS_DIR/wrap/SKILL.md" 'its refreshed `merge_state` still passes this same test')" \
  "/wrap re-checks the allowed merge state on the refreshed gate"

echo "=== Issue #2143: wrap replays the complete gate after the merge ==="
source "$SCRIPT_DIR/lib/skill-bash.sh"
MERGE_BLOCK=$(extract_skill_bash "$SKILLS_DIR/wrap/SKILL.md" wrap-no-review-override-merge) || exit 1
RECORD_BLOCK=$(extract_skill_bash "$SKILLS_DIR/wrap/SKILL.md" wrap-record-no-review-merge) || exit 1
reset
rm -f "$LEDGER_FILE"
run_gate "$GREEN_11"
check_eq "0" "$RC" "fresh gate authorizes the override"
export FAKE_NRO_STATE_PATH="$TMP/pr-state"
printf '%s\n' OPEN >"$FAKE_NRO_STATE_PATH"
run_wrap_fence() (
  export PATH="$BIN:$PATH"
  PR_NUM=1 CURRENT_REPO=solo/repo GATE_JSON="${2:-}" AC_VERIFIED_HEAD="${3:-$HEAD_SHA}"
  resolve_script() { printf '%s\n' "$LEDGER_SUT"; }
  eval "$1"
  result=$?
  printf '%s' "${NRO_SUFFIX:-}"
  return "$result"
)
SNAPSHOT_PATH="$HOME/.claude/unreviewed-merge-snapshots/solo/repo/pr-1.json"
run_wrap_fence "$MERGE_BLOCK" "$(j '{met,head_sha,no_review_override}')" >/dev/null 2>"$TMP/snapshot.err"
check_eq "4" "$?" "a projected gate cannot authorize the merge"
check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "invalid input leaves the PR open"
run_wrap_fence "$MERGE_BLOCK" "$OUT" 1111111111111111111111111111111111111111 >/dev/null 2>"$TMP/snapshot.err"
check_eq "4" "$?" "a new HEAD requires acceptance verification"
check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "changed acceptance HEAD leaves the PR open"
for mismatch in '.pr_number=2' '.owner_repo="other/repo"'; do
  run_wrap_fence "$MERGE_BLOCK" "$(j "$mismatch")" >/dev/null 2>"$TMP/snapshot.err"
  check_eq "4" "$?" "same HEAD cannot authorize a different repository or PR"
done
export FAKE_NRO_MERGE_STATE=BEHIND
run_wrap_fence "$MERGE_BLOCK" "$OUT" >/dev/null 2>"$TMP/snapshot.err"
check_eq "4" "$?" "the same HEAD cannot merge after the base advances"
check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "a newly behind PR stays open"
unset FAKE_NRO_MERGE_STATE
export FAKE_NRO_MERGE_READY="$TMP/override-merge-started"
run_wrap_fence "$MERGE_BLOCK" "$OUT" >/dev/null &
merge_pid=$!
for (( spin=0; spin<100; spin++ )); do
  [[ -e "$FAKE_NRO_MERGE_READY" ]] && break
  sleep 0.02
done
test -e "$FAKE_NRO_MERGE_READY"; check_eq "0" "$?" "override reached the merge request"
PATH="$BIN:$PATH" "$LEDGER_SUT" snapshot --pr 1 --repo solo/repo --discard 2>"$TMP/snapshot.err"
check_eq "4" "$?" "concurrent discard waits for the merge and preserves merged evidence"
wait "$merge_pid"
check_eq "0" "$?" "the anchored override fence merges with the saved HEAD"
unset FAKE_NRO_MERGE_READY
check_eq "MERGED" "$(cat "$FAKE_NRO_STATE_PATH")" "native merge succeeded"
check_eq "$OUT" "$(cat "$SNAPSHOT_PATH")" "the snapshot has the full gate"
FAKE_PR_OVERRIDE=$(jq -cn --arg head "$HEAD_SHA" '{state:"MERGED",headRefOid:$head}')
export FAKE_PR_OVERRIDE
run_gate "$GREEN_11"
check_eq "3" "$RC" "a fresh gate after merge cannot authorize recording"
export FAKE_MERGED_HEAD=1111111111111111111111111111111111111111
check_eq " (no AI review — ledger write failed)" "$(run_wrap_fence "$RECORD_BLOCK" 2>"$TMP/snapshot.err")" "a mismatched merged HEAD blocks recording"
test -s "$SNAPSHOT_PATH"; check_eq "0" "$?" "a failed record retains the snapshot"
check_eq "0" "$(ledger_rows)" "a failed record adds no ledger row"
unset FAKE_MERGED_HEAD
check_eq " (no AI review — logged)" "$(run_wrap_fence "$RECORD_BLOCK")" "a separate wrap call replays and records"
check_eq "1" "$(ledger_rows)" "exactly one ledger row after replay"
check_eq "" "$(run_wrap_fence "$RECORD_BLOCK")" "no snapshot is a no-op on ordinary recovery"
check_eq "1" "$(ledger_rows)" "repeated recovery does not duplicate the row"
unset FAKE_PR_OVERRIDE

printf '%s\n' OPEN >"$FAKE_NRO_STATE_PATH"
run_gate "$GREEN_11"
export FAKE_MERGED_HEAD=1111111111111111111111111111111111111111
run_wrap_fence "$MERGE_BLOCK" "$OUT" >/dev/null 2>"$TMP/snapshot.err"
check_eq "4" "$?" "head mismatch refuses the snapshot before the merge"
check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "head mismatch leaves the PR open"
unset FAKE_MERGED_HEAD
export FAKE_NRO_REFUSE=1
run_wrap_fence "$MERGE_BLOCK" "$OUT" >/dev/null 2>"$TMP/snapshot.err"
check_eq "1" "$?" "merge refusal is reported"
test -s "$SNAPSHOT_PATH"; check_eq "0" "$?" "failed merge retains the snapshot"
export FAKE_NRO_BREAK_LOCK=1
PATH="$BIN:$PATH" "$LEDGER_SUT" snapshot --pr 1 --repo solo/repo --discard 2>"$TMP/snapshot.err"
check_eq "6" "$?" "a writer that loses its lock cannot discard the snapshot"
test -s "$SNAPSHOT_PATH"; check_eq "0" "$?" "lost lock retains the snapshot"
unset FAKE_NRO_BREAK_LOCK
unset FAKE_NRO_REFUSE
export FAKE_NRO_EXPECT_REVIEWED=1
MERGE_REPO_BLOCK=$(extract_skill_bash "$SKILLS_DIR/merge/SKILL.md" merge-ledger-repo-binding) || exit 1
(
  export PATH="$BIN:$PATH"
  PR_NUM=1 MERGE_PR_URL="https://github.com/solo/repo/pull/1"
  unset CURRENT_REPO
  resolve_script() { printf '%s\n' "$LEDGER_SUT"; }
  eval "$MERGE_REPO_BLOCK"
  "$LEDGER_SH" merge --pr "$PR_NUM" --repo "$CURRENT_REPO" --sha "$HEAD_SHA"
)
check_eq "0" "$?" "reviewed merge binds its repo and clears unused evidence"
test ! -e "$SNAPSHOT_PATH"; check_eq "0" "$?" "reviewed merge leaves no override snapshot"
unset FAKE_NRO_STATE_PATH FAKE_MERGED_HEAD FAKE_NRO_EXPECT_REVIEWED

echo "=== Issue #2432: a met normal gate sent to merge --gate-json exits 9, merges nothing ==="
reset; rm -f "$LEDGER_FILE" "$SNAPSHOT_PATH"
export FAKE_NRO_STATE_PATH="$TMP/pr-state"
printf '%s\n' OPEN >"$FAKE_NRO_STATE_PATH"
FAKE_REVIEWS="$(jq -cn --arg sha "$HEAD_SHA" --arg t "$(ago 480)" \
  '[{user:{login:"coderabbitai[bot]",type:"Bot"}, commit_id:$sha, state:"APPROVED",
     body:"Actionable comments posted: 0. Reviewed 3 files; behaviour preserved.", submitted_at:$t}]')"
run_gate "$GREEN_11"
check_eq "true cr false" "$(j '"\(.met) \(.path) \(.no_review_override.applied)"')" "#2432 control: a real approval gives a met normal gate"
NORMAL_GATE_FILE="$TMP/normal-gate.json"
printf '%s' "$OUT" >"$NORMAL_GATE_FILE"
ledger_merge_gate() { # $1 = gate JSON on stdin ("-") or a file path; stdin from $2 when "-"
  if [[ "$1" == - ]]; then
    printf '%s' "$2" | PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --gate-json - 2>"$TMP/ledger.err"
  else
    PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --gate-json "$1" 2>"$TMP/ledger.err"
  fi
}
assert_nothing_merged() { # $1 = case label
  check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "$1: PR stays open"
  check_eq "0" "$(merge_calls)" "$1: no gh pr merge call"
  check_eq "no" "$([[ -e "$SNAPSHOT_PATH" ]] && echo yes || echo no)" "$1: no snapshot written"
  check_eq "0" "$(ledger_rows)" "$1: no ledger row"
}
for src in file stdin; do
  : >"$FAKE_MERGE_LOG"
  if [[ "$src" == file ]]; then ledger_merge_gate "$NORMAL_GATE_FILE"; else ledger_merge_gate - "$OUT"; fi
  check_eq "9" "$?" "#2432 $src: a met normal gate exits 9"
  check_eq "yes" "$(grep -qF -- "--sha $HEAD_SHA" "$TMP/ledger.err" && echo yes || echo no)" "#2432 $src: message names the --sha route with the gate HEAD"
  assert_nothing_merged "#2432 $src"
done
: >"$FAKE_MERGE_LOG"
ledger_merge_gate - "$(j '.no_review_override = null')"
check_eq "9" "$?" "#2432 null override (helper failure) is still a normal gate"
assert_nothing_merged "#2432 null override"
for neg in 'del(.no_review_override)' '.met = false' '.missing = ["x"]' 'del(.path)' '.path = null'; do
  : >"$FAKE_MERGE_LOG"
  ledger_merge_gate - "$(j "$neg")"
  check_eq "4" "$?" "#2432 $neg keeps the generic refusal"
  check_eq "yes" "$(grep -qF 'snapshot requires the full authorizing override gate JSON' "$TMP/ledger.err" && echo yes || echo no)" "#2432 $neg: generic message"
  assert_nothing_merged "#2432 $neg"
done
: >"$FAKE_MERGE_LOG"
ledger_merge_gate - "$(printf '%s\n%s\n' "$OUT" "$OUT")"
check_eq "4" "$?" "#2432 two concatenated gate documents keep exit 4"
assert_nothing_merged "#2432 two documents"
for mismatch in '.pr_number = 2' '.owner_repo = "other/repo"'; do
  : >"$FAKE_MERGE_LOG"
  ledger_merge_gate - "$(j "$mismatch")"
  check_eq "4" "$?" "#2432 $mismatch: identity mismatch keeps exit 4"
  check_eq "yes" "$(grep -qF 'gate JSON does not match solo/repo PR #1' "$TMP/ledger.err" && echo yes || echo no)" "#2432 $mismatch: identity-mismatch message"
  assert_nothing_merged "#2432 $mismatch"
done
: >"$FAKE_MERGE_LOG"
export FAKE_NRO_EXPECT_REVIEWED=1
PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --sha "$(j .head_sha)" 2>"$TMP/ledger.err"
check_eq "0" "$?" "#2432 follow-through: the named --sha route merges"
check_eq "MERGED" "$(cat "$FAKE_NRO_STATE_PATH")" "#2432 follow-through: PR merged"
check_eq "1" "$(merge_calls)" "#2432 follow-through: exactly one merge call"
check_eq "0" "$(ledger_rows)" "#2432 follow-through: a reviewed merge writes no ledger row"
unset FAKE_NRO_STATE_PATH FAKE_NRO_EXPECT_REVIEWED

echo "=== #2256: a request skip on HEAD never makes a failing-CI HEAD merge-ready ==="
reset
SKIP_NOW=$(date +%s)
mkdir -p "$HOME/.claude"
jq -cn --arg h "$HEAD_SHA" --argjson n "$((SKIP_NOW + 3600))" --argjson t "$((SKIP_NOW - 300))" '
  def rec: {next_available_epoch: $n, next_available: ($n | todateiso8601), notice_epoch: $t,
    notice_at: ($t | todateiso8601), window_seconds: 3600, notice_excerpt: "review limit reached",
    source_repo: "solo/repo", source_pr: 2, read_at: ($t | todateiso8601)};
  {schema_version: 1,
   review_availability: {coderabbit: rec, codeant: rec},
   repos: {"solo/repo": {prs: {"1": {review_request_skips: {($h):
     {head_sha: $h, reason: "no_reviewer_available_until x", recorded_at: "2026-11-11T00:00:00Z"}}}}}}}' \
  > "$HOME/.claude/session-state.json"
run_gate "$(bundle "$(run 1 build success 660)")"
check_eq "true" "$(j .met)" "control: green CI with the same skip on HEAD: met"
check_eq "true" "$(j '(.no_review_override.skip_reason // "") | startswith("no_reviewer_available_until")')" "control: the skip is the reason the override applied"
reset
run_gate "$(bundle "$(run 1 build failure 660)")"
check_eq "false" "$(j .met)" "failing CI with the same skip on HEAD: not met"
check_eq "yes" "$(has_missing "failing check-run")" "failing CI reason still blocks the gate"
check_eq "false" "$(j '(.path == "no-review-override")')" "a failing HEAD is not met through the override path"
rm -f "$HOME/.claude/session-state.json"

echo "=== Issue #2482: a Closes commit trailer blocks the merge when the body is Refs ==="
reset
unset FAKE_CLOSING_QUERY_FAIL FAKE_CLOSING_RAW FAKE_CLOSING_TITLE FAKE_CLOSING_LINKS
export FAKE_NRO_STATE_PATH="$TMP/pr-state-2482"
printf '%s\n' OPEN >"$FAKE_NRO_STATE_PATH"
export FAKE_MERGED_HEAD="$HEAD_SHA"
export FAKE_CLOSING_BODY='Refs #2363'
export FAKE_CLOSING_MESSAGE=$'slice\n\nCloses #2363\n'
mkdir -p "$(dirname "$SNAPSHOT_PATH")"
printf '%s\n' 'sentinel-2482' >"$SNAPSHOT_PATH"
: >"$FAKE_MERGE_LOG"
PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --sha "$HEAD_SHA" >"$TMP/ledger-2482.out" 2>"$TMP/ledger.err"
check_eq "10" "$?" "#2482 reviewed: Refs body plus Closes commit exits 10"
check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "#2482 reviewed: PR stays open"
check_eq "0" "$(merge_calls)" "#2482 reviewed: no gh pr merge call"
check_eq "sentinel-2482" "$(cat "$SNAPSHOT_PATH")" "#2482 reviewed: the snapshot is left untouched"
check_eq "yes" "$(grep -q 'unverified-closing-reference' "$TMP/ledger.err" && grep -q 'solo/repo#2363' "$TMP/ledger.err" && echo yes || echo no)" "#2482 reviewed: stderr names the retained issue"

OVERRIDE_GATE="$TMP/override-2482.json"
jq -n --arg head "$HEAD_SHA" '{met:true, pr_number:1, owner_repo:"solo/repo", head_sha:$head, missing:[],
  required_contexts:[], merge_state:"CLEAN", path:"no-review-override", no_review_override:{applied:true}}' >"$OVERRIDE_GATE"
printf '%s\n' 'sentinel-override' >"$SNAPSHOT_PATH"
: >"$FAKE_MERGE_LOG"
PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --gate-json "$OVERRIDE_GATE" >"$TMP/ledger-2482.out" 2>"$TMP/ledger.err"
check_eq "10" "$?" "#2482 override: Refs body plus Closes commit exits 10"
check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "#2482 override: PR stays open"
check_eq "0" "$(merge_calls)" "#2482 override: no gh pr merge call"
check_eq "sentinel-override" "$(cat "$SNAPSHOT_PATH")" "#2482 override: the snapshot is left untouched"

export FAKE_CLOSING_MESSAGE='implement the change'
export FAKE_CLOSING_BODY='No closing keyword here.'
export FAKE_NRO_EXPECT_REVIEWED=1
rm -f "$SNAPSHOT_PATH"
: >"$FAKE_MERGE_LOG"
PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --sha "$HEAD_SHA" >"$TMP/ledger-2482.out" 2>"$TMP/ledger.err"
check_eq "0" "$?" "#2482 safe commit set merges"
check_eq "1" "$(merge_calls)" "#2482 safe commit set: one merge call"
check_eq "yes" "$(grep -q -- "--match-head-commit $HEAD_SHA" "$FAKE_MERGE_LOG" && echo yes || echo no)" "#2482 safe commit set stays pinned to the inspected HEAD"
check_eq "yes" "$(grep -q -- "--subject Fixture PR" "$FAKE_MERGE_LOG" && grep -q -- "--body No closing keyword here." "$FAKE_MERGE_LOG" && echo yes || echo no)" "#2482 squash message is the checked title and body"
check_eq "MERGED" "$(cat "$FAKE_NRO_STATE_PATH")" "#2482 safe commit set: PR merged"
unset FAKE_NRO_EXPECT_REVIEWED

printf '%s\n' OPEN >"$FAKE_NRO_STATE_PATH"
export FAKE_CLOSING_QUERY_FAIL=1
printf '%s\n' 'sentinel-fail' >"$SNAPSHOT_PATH"
: >"$FAKE_MERGE_LOG"
PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --sha "$HEAD_SHA" >"$TMP/ledger-2482.out" 2>"$TMP/ledger.err"
check_eq "10" "$?" "#2482 an unreadable guard query blocks the merge"
check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "#2482 query failure leaves the PR open"
check_eq "0" "$(merge_calls)" "#2482 query failure: no gh pr merge call"
check_eq "sentinel-fail" "$(cat "$SNAPSHOT_PATH")" "#2482 query failure leaves the snapshot untouched"
unset FAKE_CLOSING_QUERY_FAIL

printf '%s\n' OPEN >"$FAKE_NRO_STATE_PATH"
export FAKE_CLOSING_BODY='No closing keyword here.'
export FAKE_CLOSING_MESSAGE='implement the change'
export FAKE_LIVE_BODY='Closes #2363'
printf '%s\n' 'sentinel-race' >"$SNAPSHOT_PATH"
: >"$FAKE_MERGE_LOG"
PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --sha "$HEAD_SHA" >"$TMP/ledger-2482.out" 2>"$TMP/ledger.err"
check_eq "10" "$?" "#2482 a title or body edit after the check blocks the merge"
check_eq "OPEN" "$(cat "$FAKE_NRO_STATE_PATH")" "#2482 body edit leaves the PR open"
check_eq "0" "$(merge_calls)" "#2482 body edit: no gh pr merge call"
check_eq "sentinel-race" "$(cat "$SNAPSHOT_PATH")" "#2482 body edit leaves the snapshot untouched"
check_eq "yes" "$(grep -q 'title or body changed' "$TMP/ledger.err" && echo yes || echo no)" "#2482 body edit names the changed text"
unset FAKE_LIVE_BODY FAKE_CLOSING_BODY FAKE_CLOSING_MESSAGE

printf '%s\n' OPEN >"$FAKE_NRO_STATE_PATH"
export FAKE_CLOSING_BODY='No closing keyword here.'
export FAKE_CLOSING_MESSAGE='implement the change'
export FAKE_LIVE_BODY=$'No closing keyword here.\n'
export FAKE_NRO_EXPECT_REVIEWED=1
rm -f "$SNAPSHOT_PATH"
: >"$FAKE_MERGE_LOG"
PATH="$BIN:$PATH" "$LEDGER_SUT" merge --pr 1 --repo solo/repo --sha "$HEAD_SHA" >"$TMP/ledger-2482.out" 2>"$TMP/ledger.err"
check_eq "0" "$?" "#2482 a trailing newline on the live body still merges"
check_eq "MERGED" "$(cat "$FAKE_NRO_STATE_PATH")" "#2482 trailing newline: PR merged"
check_eq "1" "$(merge_calls)" "#2482 trailing newline: one merge call"
unset FAKE_LIVE_BODY FAKE_CLOSING_BODY FAKE_CLOSING_MESSAGE FAKE_NRO_EXPECT_REVIEWED FAKE_NRO_STATE_PATH FAKE_MERGED_HEAD

echo
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
