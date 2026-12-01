#!/usr/bin/env bash
# catalog: tests — Coherence pass after /subagent files a finished child set: record, report, fixes, recovery
# covers: .claude/skills/subagent/SKILL.md .claude/skills/issue-maker/modules/create/coherence.md .claude/skills/issue-maker/modules/update.md
# A crash between the printed report and the done receipt can print the report
# once more. This suite does not claim exactly-once delivery.
set -uo pipefail

ROOT=$(git rev-parse --show-toplevel) || exit 1
# shellcheck source=lib/skill-bash.sh
source "$ROOT/.claude/scripts/tests/lib/skill-bash.sh"
SKILL="$ROOT/.claude/skills/subagent/SKILL.md"
PREFLIGHT=$(extract_skill_bash "$SKILL" subagent-split-module-preflight) || exit 1
CREATE=$(extract_skill_bash "$SKILL" subagent-split-record-create) || exit 1
APPEND=$(extract_skill_bash "$SKILL" subagent-split-record-append) || exit 1
FILED=$(extract_skill_bash "$SKILL" subagent-split-record-filed) || exit 1
PASS=$(extract_skill_bash "$SKILL" subagent-split-coherence-pass) || exit 1
DELETE=$(extract_skill_bash "$SKILL" subagent-split-record-delete) || exit 1

TEST_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_DIR"' EXIT
mkdir -p "$TEST_DIR/home/.claude" "$TEST_DIR/repo" "$TEST_DIR/bin" "$TEST_DIR/issues" "$TEST_DIR/empty-home"
git -C "$TEST_DIR/repo" init -q || exit 1
git -C "$TEST_DIR/repo" remote add origin https://github.com/fixture/split-coherence.git || exit 1
: >"$TEST_DIR/gh.log"
: >"$TEST_DIR/gh.edits"
: >"$TEST_DIR/gh.unexpected"

cat >"$TEST_DIR/bin/issue-claim" <<'STUB'
#!/usr/bin/env bash
# CLAIM_VERDICT drives the verdict; issue-claim.sh exits 1 for claimed and 4 for unknown.
verdict=${CLAIM_VERDICT:-mine}
printf '%s\n' "$verdict"
case "$verdict" in
  claimed) exit 1 ;;
  unknown) exit 4 ;;
esac
exit 0
STUB
chmod +x "$TEST_DIR/bin/issue-claim"

cat >"$TEST_DIR/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$*" >>"$GH_LOG"
if [[ "${1:-}" != issue ]]; then
  printf '%s\n' "$*" >>"$GH_UNEXPECTED"
  exit 99
fi
sub=${2:-}
num=${3:-}
case "$sub" in
  view)
    if [[ -f "$GH_ISSUES/$num.fail" ]]; then
      printf 'read failed\n' >&2
      exit 1
    fi
    # GH_FAIL_VIEW_SPEC=number:nth fails that one view of that issue, then succeeds.
    if [[ -n "${GH_FAIL_VIEW_SPEC:-}" ]]; then
      spec_num=${GH_FAIL_VIEW_SPEC%%:*}
      spec_n=${GH_FAIL_VIEW_SPEC##*:}
      if [[ "$num" == "$spec_num" ]]; then
        count_file="$GH_ISSUES/.viewcount-$num"
        count=0
        [[ -f "$count_file" ]] && count=$(cat "$count_file")
        count=$((count + 1))
        printf '%s' "$count" >"$count_file"
        if [[ "$count" -eq "$spec_n" ]]; then
          printf 'read failed\n' >&2
          exit 1
        fi
      fi
    fi
    if [[ ! -f "$GH_ISSUES/$num.json" ]]; then
      printf 'missing issue %s\n' "$num" >&2
      exit 1
    fi
    fields=""
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
      if [[ "${args[$i]}" == --json ]]; then fields=${args[$((i + 1))]:-}; fi
    done
    [[ -n "$fields" ]] || { printf 'view missing --json\n' >>"$GH_UNEXPECTED"; exit 99; }
    jq -c --arg f "$fields" '. as $doc | reduce ($f | split(","))[] as $k ({}; .[$k] = $doc[$k])' "$GH_ISSUES/$num.json"
    ;;
  edit)
    printf '%s\n' "$*" >>"$GH_EDITS"
    title=""
    bodyfile=""
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
      case "${args[$i]}" in
        --title) title=${args[$((i + 1))]:-} ;;
        --body-file) bodyfile=${args[$((i + 1))]:-} ;;
        --body)
          printf 'inline body\n' >>"$GH_UNEXPECTED"
          exit 99
          ;;
      esac
    done
    [[ -n "$bodyfile" && -f "$bodyfile" ]] || { printf 'edit missing body file\n' >&2; exit 1; }
    body=$(cat "$bodyfile"; printf x)
    body=${body%x}
    if [[ "${GH_EDIT_MISMATCH:-}" == 1 ]]; then
      body="${body}"$'\nNOT-THE-PROPOSAL'
    fi
    tmp=$(mktemp)
    jq --arg t "$title" --arg b "$body" '.title = $t | .body = $b' "$GH_ISSUES/$num.json" >"$tmp" && mv "$tmp" "$GH_ISSUES/$num.json"
    if [[ "${GH_EDIT_RC:-0}" != 0 ]]; then
      exit "$GH_EDIT_RC"
    fi
    ;;
  *)
    printf '%s\n' "$*" >>"$GH_UNEXPECTED"
    exit 99
    ;;
esac
STUB
chmod +x "$TEST_DIR/bin/gh"

cat >"$TEST_DIR/bin/session-state-loss" <<STUB
#!/usr/bin/env bash
if [[ "\${SPLIT_FORCE_CAS_LOSS:-}" == begin ]]; then
  for arg in "\$@"; do
    if [[ "\$arg" == *reviewing* ]]; then
      exit 7
    fi
  done
fi
if [[ "\${SPLIT_FORCE_CAS_LOSS:-}" == receipt ]]; then
  for arg in "\$@"; do
    if [[ "\$arg" == *'"pending_fix":null'* && "\$arg" == *'"applied_fixes":[{'* ]]; then
      exit 7
    fi
  done
fi
exec "$ROOT/.claude/scripts/session-state.sh" "\$@"
STUB
chmod +x "$TEST_DIR/bin/session-state-loss"

fail=0
ok() { printf 'ok — %s\n' "$1"; }
bad() { printf 'FAIL — %s\n' "$1" >&2; fail=1; }
reset_logs() {
  : >"$TEST_DIR/gh.log"
  : >"$TEST_DIR/gh.edits"
  : >"$TEST_DIR/gh.unexpected"
  rm -f "$TEST_DIR/issues"/.viewcount-*
}
# Unjudged pass: export the digest a judged call must hand back.
judge_setup() {
  unset SPLIT_JUDGED SPLIT_FINDINGS SPLIT_FIXES SPLIT_FETCH_DIGEST
  unset GH_EDIT_RC GH_EDIT_MISMATCH GH_FAIL_VIEW_SPEC
  run_script "$PASS"
  if [[ "$RUN_RC" -ne 0 || "$RUN_OUT" != SPLIT_FETCH=* ]]; then
    bad "fetch before judgment for #$PARENT (rc=$RUN_RC out=$(printf '%q' "$RUN_OUT"))"
    FETCH_DIGEST=""
    return 1
  fi
  FETCH_DIGEST=$(printf '%s' "${RUN_OUT#SPLIT_FETCH=}" | jq -r '.digest')
  if [[ -z "$FETCH_DIGEST" || "$FETCH_DIGEST" == null ]]; then
    bad "fetch before judgment for #$PARENT produced no digest"
    return 1
  fi
  export SPLIT_JUDGED=true SPLIT_FETCH_DIGEST="$FETCH_DIGEST"
}
edit_count() { wc -l <"$TEST_DIR/gh.edits" | tr -d '[:space:]'; }
assert_eq() {
  local title="$1" want="$2" got="$3"
  if [[ "$want" == "$got" ]]; then ok "$title"; else bad "$title (want=$(printf '%q' "$want") got=$(printf '%q' "$got"))"; fi
}
assert_rc() {
  local title="$1" want="$2"
  if [[ "$RUN_RC" -eq "$want" ]]; then ok "$title"; else bad "$title (rc=$RUN_RC out=$(printf '%q' "$RUN_OUT"))"; fi
}

run_script() {
  local script="$1" rc=0 out
  out=$(
    cd "$TEST_DIR/repo" || exit 1
    export HOME="$TEST_DIR/home"
    export PATH="$TEST_DIR/bin:$PATH"
    export GH_ISSUES="$TEST_DIR/issues"
    export GH_LOG="$TEST_DIR/gh.log"
    export GH_EDITS="$TEST_DIR/gh.edits"
    export GH_UNEXPECTED="$TEST_DIR/gh.unexpected"
    export CLAUDE_STATE_COMPACT_AUTO=0
    export CLAUDE_SCRIPT_USAGE_LOG=0
    export SESSION_STATE_SH="${SESSION_STATE_OVERRIDE:-$ROOT/.claude/scripts/session-state.sh}"
    export ISSUE_CLAIM="$TEST_DIR/bin/issue-claim"
    "$BASH" -u -c "$script"
  ) || rc=$?
  RUN_RC=$rc
  RUN_OUT=$out
}

split_get() {
  (
    cd "$TEST_DIR/repo" || exit 1
    HOME="$TEST_DIR/home" CLAUDE_STATE_COMPACT_AUTO=0 CLAUDE_SCRIPT_USAGE_LOG=0 \
      "$ROOT/.claude/scripts/session-state.sh" --get-json ".repos[\"fixture/split-coherence\"].splits[\"$1\"]"
  )
}

put_issue() {
  local n="$1" title="$2" body="$3" state="${4:-OPEN}"
  jq -n --argjson n "$n" --arg t "$title" --arg b "$body" --arg s "$state" \
    '{number:$n, title:$t, body:$b, state:$s}' >"$TEST_DIR/issues/$n.json"
}

file_chain() {
  local parent="$1" total="$2"
  shift 2
  export PARENT="$parent" SPLIT_ID="split-$parent" SPLIT_EXPECTED="$total" SPLIT_OWNER="holder-2571" CHAIN_ID="chain-$parent"
  unset CHILD_NUMBER CHILD_POSITION
  run_script "$CREATE"
  [[ "$RUN_RC" -eq 0 ]] || { bad "create #$parent (rc=$RUN_RC out=$RUN_OUT)"; return; }
  local pos=1 n
  for n in "$@"; do
    export CHILD_NUMBER="$n" CHILD_POSITION="$pos"
    run_script "$APPEND"
    [[ "$RUN_RC" -eq 0 ]] || { bad "append #$n (rc=$RUN_RC out=$RUN_OUT)"; return; }
    pos=$((pos + 1))
  done
  if [[ "$#" -eq "$total" ]]; then
    run_script "$FILED"
    [[ "$RUN_RC" -eq 0 ]] || bad "filed #$parent (rc=$RUN_RC out=$RUN_OUT)"
  fi
}

REPO_KEY=$(cd "$TEST_DIR/repo" && HOME="$TEST_DIR/home" CLAUDE_SCRIPT_USAGE_LOG=0 "$ROOT/.claude/scripts/session-state.sh" --repo-key)
assert_eq "repo key from the fixture origin" "fixture/split-coherence" "$REPO_KEY"

# --- preflight ----------------------------------------------------------------
pre_out=$(
  cd "$ROOT" || exit 1
  HOME="$TEST_DIR/empty-home" "$BASH" -u -c "$PREFLIGHT"$'\n''printf "%s\n" "$COHERENCE_MD"'
) || pre_rc=$?
pre_rc=${pre_rc:-0}
if [[ "$pre_rc" -eq 0 && "$pre_out" == *coherence.md && -f "$pre_out" ]]; then
  ok "preflight resolves create:coherence from the repo"
else
  bad "preflight resolves create:coherence (rc=$pre_rc out=$pre_out)"
fi
pre_rc=0
pre_out=$(
  cd "$TEST_DIR/repo" || exit 1
  HOME="$TEST_DIR/empty-home" "$BASH" -u -c "$PREFLIGHT" 2>&1
) || pre_rc=$?
if [[ "$pre_rc" -eq 4 && "$pre_out" == *'DEGRADED: /issue-maker not found'* ]]; then
  ok "missing dispatcher files nothing"
else
  bad "missing dispatcher (rc=$pre_rc out=$pre_out)"
fi

# --- clean split --------------------------------------------------------------
CLEAN_PARENT='The hero shows the product name.
The contact form posts a message.

## Increment chain

- [ ] #413
- [ ] #414
'
CLEAN_A='The hero shows the product name.'
CLEAN_B='The contact form posts a message.'
file_chain 412 2 413 414
put_issue 412 "Landing" "$CLEAN_PARENT"
put_issue 413 "Hero" "$CLEAN_A"
put_issue 414 "Contact" "$CLEAN_B"
if [[ "$CLEAN_PARENT" == *"The hero shows the product name."* && "$CLEAN_PARENT" == *"The contact form posts a message."* && "$CLEAN_A" == *"The hero shows the product name."* && "$CLEAN_B" == *"The contact form posts a message."* ]]; then
  ok "clean parent requirements are quoted by a child"
else
  bad "clean parent requirements are quoted by a child"
fi
unset SPLIT_JUDGED SPLIT_FINDINGS SPLIT_FIXES SPLIT_FETCH_DIGEST SPLIT_FORCE_CAS_LOSS SESSION_STATE_OVERRIDE
unset GH_EDIT_RC GH_EDIT_MISMATCH GH_FAIL_VIEW_SPEC
export PARENT=412
reset_logs
run_script "$PASS"
assert_rc "unjudged clean fetch exits 0" 0
fetch=${RUN_OUT#SPLIT_FETCH=}
if [[ "$RUN_OUT" == SPLIT_FETCH=* ]] && printf '%s' "$fetch" | jq -e '(.digest | test("^[0-9a-f]{40}$|^[0-9a-f]{64}$")) and (.source | contains("## Increment chain") | not) and (.source | contains("The hero shows the product name.")) and (.children | length == 2)' >/dev/null; then
  ok "fetch strips the increment chain and keeps both children"
else
  bad "fetch strips the increment chain (out=$(printf '%q' "$RUN_OUT"))"
fi
assert_eq "unjudged clean records reviewing" "reviewing" "$(split_get 412 | jq -r '.phase')"
assert_eq "unjudged clean edits nothing" "0" "$(edit_count)"
CLEAN_DIGEST=$(printf '%s' "$fetch" | jq -r '.digest')
reset_logs
export SPLIT_JUDGED=true SPLIT_FETCH_DIGEST="$CLEAN_DIGEST" SPLIT_FINDINGS="" SPLIT_FIXES='[]'
CLEAN_LINE='Coherence pass: read #413–#414 back against #412 — no gaps, overlaps, or order problems.'
run_script "$PASS"
assert_rc "judged clean pass exits 0" 0
assert_eq "clean split prints one line" "$CLEAN_LINE" "$RUN_OUT"
assert_eq "clean split stores that line" "$CLEAN_LINE" "$(split_get 412 | jq -r '.report[0]')"
assert_eq "clean split report is one line" "1" "$(split_get 412 | jq -r '.report | length')"
assert_eq "clean split edits nothing" "0" "$(edit_count)"
assert_eq "clean split is done" "done" "$(split_get 412 | jq -r '.phase')"
reset_logs
run_script "$PASS"
assert_rc "done recovery exits 0" 0
assert_eq "done recovery prints only the state line" "SPLIT_STATE=done" "$RUN_OUT"
assert_eq "done recovery calls no GitHub command" "0" "$(wc -l <"$TEST_DIR/gh.log" | tr -d '[:space:]')"
assert_eq "done recovery leaves the stored line" "$CLEAN_LINE" "$(split_get 412 | jq -r '.report[0]')"
run_script "$DELETE"
assert_rc "closing the parent deletes the split record" 0
assert_eq "deleted slot is null" "null" "$(split_get 412)"

# --- gap split ----------------------------------------------------------------
GAP_PARENT='The roster page must export a CSV of the roster.

## Acceptance Criteria
- [ ] The page lists the roster

## Increment chain

- [ ] #513
- [ ] #514
'
GAP_CHILD='The page lists the roster.'
file_chain 512 2 513 514
put_issue 512 "Roster" "$GAP_PARENT"
put_issue 513 "List" "$GAP_CHILD"
put_issue 514 "List again" "$GAP_CHILD"
if [[ "$GAP_PARENT" == *"export a CSV of the roster"* && "$GAP_CHILD" != *"export a CSV of the roster"* ]]; then
  ok "gap requirement is named by the parent and quoted by no child"
else
  bad "gap requirement is named by the parent and quoted by no child"
fi
GAP_LINE='Gap: the parent requires "export a CSV of the roster" and no child quotes it — /update a child or file it'
export PARENT=512
judge_setup
export SPLIT_FINDINGS="$GAP_LINE" SPLIT_FIXES='[]'
reset_logs
run_script "$PASS"
assert_rc "gap pass exits 0" 0
assert_eq "gap split prints the finding" "$GAP_LINE" "$RUN_OUT"
assert_eq "gap split stores the finding" "$GAP_LINE" "$(split_get 512 | jq -r '.report[0]')"
assert_eq "gap split edits nothing" "0" "$(edit_count)"

# --- mechanical fix and stale snapshot ---------------------------------------
put_issue 612 "Parent" "Parent body"
put_issue 613 "Head" $'Head body\n- Parent: #612'
MECH_BODY=$'Child body\n- Parent: #612'
put_issue 614 "Child" "$MECH_BODY"
file_chain 612 2 613 614
MECH_NEXT=$'Child body\n- Parent: #612\n- Depends on #613'
export PARENT=612
judge_setup
export SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc --arg body "$MECH_BODY" --arg next "$MECH_NEXT" \
  '[{number:614, fix:"depends", title:"Child", body:$next, snapshot:{title:"Child", body:$body}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "mechanical fix exits 0" 0
assert_eq "mechanical fix edits once" "1" "$(edit_count)"
assert_eq "mechanical fix stores one receipt" "depends" "$(split_get 612 | jq -r '.applied_fixes[0].fix')"
assert_eq "mechanical fix receipt is the child" "614" "$(split_get 612 | jq -r '.applied_fixes[0].number')"
assert_eq "mechanical fix report names the fix" "Fixed #614: depends" "$(split_get 612 | jq -r '.report[0]')"
assert_eq "mechanical fix body landed" "$MECH_NEXT" "$(jq -r '.body' "$TEST_DIR/issues/614.json")"

put_issue 712 "Parent" "Parent body"
put_issue 713 "Head" "Head body"
put_issue 714 "Child" $'Current body\n- Parent: #712'
file_chain 712 2 713 714
export PARENT=712
judge_setup
export SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc '[{number:714, fix:"boundary", title:"Child", body:"Proposed body", snapshot:{title:"Stale title", body:"Stale body"}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "stale snapshot exits 0" 0
assert_eq "stale snapshot edits nothing" "0" "$(edit_count)"
assert_eq "stale snapshot moves the fix into the report" "Freshness refused #714 (boundary) — reported, not applied" "$(split_get 712 | jq -r '.report[0]')"
assert_eq "stale snapshot records no receipt" "0" "$(split_get 712 | jq -r '.applied_fixes | length')"
assert_eq "stale snapshot leaves the body" $'Current body\n- Parent: #712' "$(jq -r '.body' "$TEST_DIR/issues/714.json")"

# --- reviewing recovery skips a recorded fix ---------------------------------
put_issue 822 "Parent" "Parent body"
put_issue 823 "Head" "Head body"
put_issue 824 "Child" $'Still old\n- Parent: #822'
file_chain 822 2 823 824
unset SPLIT_JUDGED SPLIT_FIXES SPLIT_FETCH_DIGEST
export PARENT=822
reset_logs
run_script "$PASS"
assert_eq "reviewing setup reaches reviewing" "reviewing" "$(split_get 822 | jq -r '.phase')"
REVIEW_DIGEST=$(printf '%s' "${RUN_OUT#SPLIT_FETCH=}" | jq -r '.digest')
state_file="$TEST_DIR/home/.claude/session-state.json"
tmp=$(mktemp)
jq '.repos["fixture/split-coherence"].splits["822"].applied_fixes = [{number:824, fix:"depends"}]' "$state_file" >"$tmp" && mv "$tmp" "$state_file"
export SPLIT_JUDGED=true SPLIT_FETCH_DIGEST="$REVIEW_DIGEST" SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc '[{number:824, fix:"depends", title:"Child", body:"Still old\n- Parent: #822\n- Depends on #823", snapshot:{title:"Child", body:"Still old\n- Parent: #822"}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "reviewing recovery exits 0" 0
assert_eq "reviewing recovery skips the recorded fix" "0" "$(edit_count)"
assert_eq "reviewing recovery does not duplicate the receipt" "1" "$(split_get 822 | jq -r '.applied_fixes | length')"
assert_eq "reviewing recovery leaves the body" $'Still old\n- Parent: #822' "$(jq -r '.body' "$TEST_DIR/issues/824.json")"

# --- read failures, filing, begin CAS loss -----------------------------------
put_issue 832 "Parent" "Parent body"
put_issue 833 "Head" "Head body"
: >"$TEST_DIR/issues/834.fail"
file_chain 832 2 833 834
unset SPLIT_JUDGED SPLIT_FIXES SPLIT_FINDINGS
export PARENT=832
reset_logs
run_script "$PASS"
assert_rc "child read failure exits 0" 0
assert_eq "child read failure is one line" "Coherence pass could not read #834 (read failed) — set not checked" "$RUN_OUT"
assert_eq "child read failure edits nothing" "0" "$(edit_count)"

: >"$TEST_DIR/issues/842.fail"
file_chain 842 2 843 844
export PARENT=842
reset_logs
run_script "$PASS"
assert_rc "parent read failure exits 0" 0
assert_eq "parent read failure is one line" "Coherence pass could not read #842 (read failed) — set not checked" "$RUN_OUT"
assert_eq "parent read failure edits nothing" "0" "$(edit_count)"
assert_eq "parent read failure calls no edit" "0" "$(edit_count)"

export PARENT=852 SPLIT_ID=split-852 SPLIT_EXPECTED=2 SPLIT_OWNER=holder-2571 CHAIN_ID=chain-852
unset CHILD_NUMBER CHILD_POSITION SPLIT_JUDGED
run_script "$CREATE"
export CHILD_NUMBER=853 CHILD_POSITION=1
run_script "$APPEND"
reset_logs
export PARENT=852
run_script "$PASS"
assert_rc "filing record exits 3 so the head does not launch" 3
assert_eq "filing record prints nothing" "" "$RUN_OUT"
assert_eq "filing record calls no GitHub command" "0" "$(wc -l <"$TEST_DIR/gh.log" | tr -d '[:space:]')"
assert_eq "filing record stays filing" "filing" "$(split_get 852 | jq -r '.phase')"

put_issue 862 "Parent" "Parent body"
put_issue 863 "Head" "Head body"
put_issue 864 "Next" "Next body"
file_chain 862 2 863 864
export PARENT=862 SESSION_STATE_OVERRIDE="$TEST_DIR/bin/session-state-loss" SPLIT_FORCE_CAS_LOSS=begin
unset SPLIT_JUDGED SPLIT_FIXES SPLIT_FINDINGS
reset_logs
run_script "$PASS"
assert_rc "begin CAS loss exits 6 so this run does not launch the head" 6
assert_eq "begin CAS loss is silent" "" "$RUN_OUT"
assert_eq "begin CAS loss calls no GitHub command" "0" "$(wc -l <"$TEST_DIR/gh.log" | tr -d '[:space:]')"
assert_eq "begin CAS loss leaves the record filed" "filed" "$(split_get 862 | jq -r '.phase')"
unset SESSION_STATE_OVERRIDE SPLIT_FORCE_CAS_LOSS

# --- head fix re-read reaches the caller -------------------------------------
put_issue 872 "Parent" "Parent body"
HEAD_OLD=$'Head body\n- Parent: #872'
HEAD_NEW=$'Head body\n- Parent: #872\n\n## Boundary\nFinal increment.'
put_issue 873 "Head 1/2" "$HEAD_OLD"
put_issue 874 "Next" $'Next body\n- Parent: #872'
file_chain 872 2 873 874
export PARENT=872
judge_setup
export SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc --arg old "$HEAD_OLD" --arg new "$HEAD_NEW" \
  '[{number:873, fix:"boundary", title:"Head 1/2", body:$new, snapshot:{title:"Head 1/2", body:$old}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "head fix exits 0" 0
head_line=$(printf '%s\n' "$RUN_OUT" | sed -n 's/^SPLIT_HEAD=//p')
assert_eq "head fix prints the verified head body" "$HEAD_NEW" "$(printf '%s' "$head_line" | jq -r '.body')"
assert_eq "head fix names the head" "873" "$(printf '%s' "$head_line" | jq -r '.number')"

# --- unclaimed parent (plain /subagent, /pm launch/refill, deadline split) ---
put_issue 912 "Parent" "Parent body"
put_issue 913 "Head" $'Head body\n- Parent: #912'
UNC_OLD=$'Child body\n- Parent: #912'
UNC_NEW=$'Child body\n- Parent: #912\n- Depends on #913'
put_issue 914 "Child" "$UNC_OLD"
export CLAIM_VERDICT=unclaimed
unset SPLIT_OWNER INHERITED_PARENT_HOLDER INHERITED_PARENT_NUMBER
export PARENT=912 SPLIT_ID=split-912 SPLIT_EXPECTED=2 CHAIN_ID=chain-912
unset CHILD_NUMBER CHILD_POSITION SPLIT_JUDGED SPLIT_FIXES SPLIT_FINDINGS
run_script "$CREATE"
assert_rc "unclaimed parent: record create needs no SPLIT_OWNER" 0
assert_eq "unclaimed parent: owner defaults to unclaimed" "unclaimed" "$(split_get 912 | jq -r '.owner')"
export CHILD_NUMBER=913 CHILD_POSITION=1; run_script "$APPEND"
export CHILD_NUMBER=914 CHILD_POSITION=2; run_script "$APPEND"
run_script "$FILED"
assert_eq "unclaimed parent: record reaches filed" "filed" "$(split_get 912 | jq -r '.phase')"
reset_logs
run_script "$PASS"
assert_rc "unclaimed parent: fetch begins the pass" 0
assert_eq "unclaimed parent: begin moves to reviewing" "reviewing" "$(split_get 912 | jq -r '.phase')"
UNC_DIGEST=$(printf '%s' "${RUN_OUT#SPLIT_FETCH=}" | jq -r '.digest')
export SPLIT_JUDGED=true SPLIT_FETCH_DIGEST="$UNC_DIGEST" SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc --arg old "$UNC_OLD" --arg new "$UNC_NEW" \
  '[{number:914, fix:"depends", title:"Child", body:$new, snapshot:{title:"Child", body:$old}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "unclaimed parent: judged pass exits 0" 0
assert_eq "unclaimed parent: fix applied" "1" "$(edit_count)"
assert_eq "unclaimed parent: record is done" "done" "$(split_get 912 | jq -r '.phase')"

export CLAIM_VERDICT=stale
put_issue 922 "Parent" "Parent body"
put_issue 923 "Head" $'Head body\n- Parent: #922'
put_issue 924 "Child" $'Child body\n- Parent: #922'
file_chain 922 2 923 924
unset SPLIT_JUDGED SPLIT_FIXES SPLIT_FINDINGS
export PARENT=922
reset_logs
run_script "$PASS"
assert_rc "stale parent claim begins the pass" 0
assert_eq "stale parent claim reaches reviewing" "reviewing" "$(split_get 922 | jq -r '.phase')"

export CLAIM_VERDICT=claimed
put_issue 932 "Parent" "Parent body"
put_issue 933 "Head" $'Head body\n- Parent: #932'
put_issue 934 "Child" $'Child body\n- Parent: #932'
file_chain 932 2 933 934
export PARENT=932
reset_logs
run_script "$PASS"
assert_rc "parent claimed by another holder refuses the pass" 5
assert_eq "claimed parent leaves the record filed" "filed" "$(split_get 932 | jq -r '.phase')"
assert_eq "claimed parent calls no GitHub command" "0" "$(wc -l <"$TEST_DIR/gh.log" | tr -d '[:space:]')"

export CLAIM_VERDICT=unclaimed INHERITED_PARENT_NUMBER=932 INHERITED_PARENT_HOLDER=holder-x
reset_logs
run_script "$PASS"
assert_rc "inherited holder requires mine, refuses unclaimed" 5
assert_eq "inherited refusal leaves the record filed" "filed" "$(split_get 932 | jq -r '.phase')"
unset INHERITED_PARENT_NUMBER INHERITED_PARENT_HOLDER

export CLAIM_VERDICT=unknown
reset_logs
run_script "$PASS"
assert_rc "undetermined claim stops the pass with exit 4" 4
export CLAIM_VERDICT=mine

# --- fix targets outside an open, marked child are rejected ------------------
put_issue 942 "Parent" $'Parent body\n\n## Increment chain\n\n- [ ] #943\n- [ ] #944\n- [ ] #945'
put_issue 943 "Head" $'Head body\n- Parent: #942'
put_issue 944 "Closed" $'Closed body\n- Parent: #942' CLOSED
put_issue 945 "Unmarked" 'No parent line here'
put_issue 946 "Stranger" $'Stranger body\n- Parent: #942'
file_chain 942 3 943 944 945
export PARENT=942
judge_setup
export SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc '[
  {number:942, fix:"marker", title:"Hijacked", body:"Hijacked body", snapshot:{title:"Parent", body:"Parent body"}},
  {number:944, fix:"depends", title:"Closed", body:"Closed body\n- Parent: #942\n- Depends on #943", snapshot:{title:"Closed", body:"Closed body\n- Parent: #942"}},
  {number:945, fix:"depends", title:"Unmarked", body:"No parent line here\n- Depends on #944", snapshot:{title:"Unmarked", body:"No parent line here"}},
  {number:946, fix:"depends", title:"Stranger", body:"x", snapshot:{title:"Stranger", body:"Stranger body\n- Parent: #942"}}
]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "rejected targets still finish the pass" 0
assert_eq "rejected targets edit nothing" "0" "$(edit_count)"
for n in 942 944 945 946; do
  if grep -qx "Rejected fix on #$n — reported, not applied" <<<"$RUN_OUT"; then
    ok "fix on #$n is rejected and reported"
  else
    bad "fix on #$n is rejected and reported (out=$(printf '%q' "$RUN_OUT"))"
  fi
done
assert_eq "parent title untouched" "Parent" "$(jq -r '.title' "$TEST_DIR/issues/942.json")"
if grep -q '^## Increment chain$' <<<"$(jq -r '.body' "$TEST_DIR/issues/942.json")"; then
  ok "parent keeps its increment chain"
else
  bad "parent keeps its increment chain"
fi
assert_eq "rejected targets record no receipt" "0" "$(split_get 942 | jq -r '.applied_fixes | length')"

UNCHECKED_SET='Coherence pass: fetched set changed before judgment — set not checked'

# --- checklist-only change does not invalidate the fetched source -----------
put_issue 1200 "Parent" $'The hero shows the product name.\n\n## Increment chain\n\n- [ ] #1201\n- [ ] #1202\n'
put_issue 1201 "Hero" "The hero shows the product name."
put_issue 1202 "Contact" "The contact form posts a message."
file_chain 1200 2 1201 1202
export PARENT=1200
judge_setup
put_issue 1200 "Parent" $'The hero shows the product name.\n\n## Increment chain\n\n- [x] #1201\n- [ ] #1202\n'
export SPLIT_FINDINGS="" SPLIT_FIXES='[]'
reset_logs
run_script "$PASS"
CHECKLIST_LINE='Coherence pass: read #1201–#1202 back against #1200 — no gaps, overlaps, or order problems.'
assert_rc "checklist-only change exits 0" 0
assert_eq "checklist-only change stays the same judgment" "$CHECKLIST_LINE" "$RUN_OUT"
assert_eq "checklist-only change edits nothing" "0" "$(edit_count)"

# --- parent source, child text, or open membership changed since the fetch --
put_issue 1210 "Parent" $'The hero shows the product name.\n\n## Increment chain\n\n- [ ] #1211\n'
put_issue 1211 "Head" $'Head body\n- Parent: #1210'
SRC_OLD=$'Child body\n- Parent: #1210'
SRC_NEW=$'Child body\n- Parent: #1210\n- Depends on #1211'
put_issue 1212 "Child" "$SRC_OLD"
file_chain 1210 2 1211 1212
export PARENT=1210
judge_setup
put_issue 1210 "Parent" $'The hero shows the price.\n\n## Increment chain\n\n- [ ] #1211\n'
export SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc --arg old "$SRC_OLD" --arg new "$SRC_NEW" \
  '[{number:1212, fix:"depends", title:"Child", body:$new, snapshot:{title:"Child", body:$old}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "parent source change exits 0" 0
assert_eq "parent source change is unchecked" "$UNCHECKED_SET" "$RUN_OUT"
assert_eq "parent source change edits nothing" "0" "$(edit_count)"

put_issue 1220 "Parent" "Parent source stays."
put_issue 1221 "Head" $'Head body\n- Parent: #1220'
TITLE_OLD=$'Child body\n- Parent: #1220'
TITLE_NEW=$'Child body\n- Parent: #1220\n- Depends on #1221'
put_issue 1222 "Child" "$TITLE_OLD"
file_chain 1220 2 1221 1222
export PARENT=1220
judge_setup
put_issue 1222 "Child renamed" "$TITLE_OLD"
export SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc --arg old "$TITLE_OLD" --arg new "$TITLE_NEW" \
  '[{number:1222, fix:"depends", title:"Child renamed", body:$new, snapshot:{title:"Child renamed", body:$old}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "child title change exits 0" 0
assert_eq "child title change is unchecked" "$UNCHECKED_SET" "$RUN_OUT"
assert_eq "child title change edits nothing" "0" "$(edit_count)"
assert_eq "child title change leaves the body" "$TITLE_OLD" "$(jq -r '.body' "$TEST_DIR/issues/1222.json")"

put_issue 1230 "Parent" "Parent source stays."
put_issue 1231 "Head" $'Head body\n- Parent: #1230'
MEM_OLD=$'Child body\n- Parent: #1230'
MEM_NEW=$'Child body\n- Parent: #1230\n- Depends on #1231'
put_issue 1232 "Child" "$MEM_OLD"
put_issue 1233 "Sibling" $'Sibling body\n- Parent: #1230'
file_chain 1230 3 1231 1232 1233
export PARENT=1230
judge_setup
put_issue 1233 "Sibling" $'Sibling body\n- Parent: #1230' CLOSED
export SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc --arg old "$MEM_OLD" --arg new "$MEM_NEW" \
  '[{number:1232, fix:"depends", title:"Child", body:$new, snapshot:{title:"Child", body:$old}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "open membership change exits 0" 0
assert_eq "open membership change is unchecked" "$UNCHECKED_SET" "$RUN_OUT"
assert_eq "open membership change edits nothing" "0" "$(edit_count)"

# --- gh edit exits nonzero after the matching body landed -------------------
put_issue 1300 "Parent" "Parent body"
put_issue 1301 "Head" $'Head body\n- Parent: #1300'
NZ_OLD=$'Child body\n- Parent: #1300\n'
NZ_NEW=$'Child body\n- Parent: #1300\n- Depends on #1301\n'
put_issue 1302 "Child" "$NZ_OLD"
file_chain 1300 2 1301 1302
export PARENT=1300
judge_setup
export SPLIT_FINDINGS="" GH_EDIT_RC=1
unset GH_EDIT_MISMATCH
SPLIT_FIXES=$(jq -nc --arg old "$NZ_OLD" --arg new "$NZ_NEW" \
  '[{number:1302, fix:"depends", title:"Child", body:$new, snapshot:{title:"Child", body:$old}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "nonzero edit with a matching body exits 0" 0
assert_eq "nonzero edit writes once" "1" "$(edit_count)"
assert_eq "nonzero edit records the receipt" "depends" "$(split_get 1300 | jq -r '.applied_fixes[0].fix')"
nz_body=$(jq -j '.body' "$TEST_DIR/issues/1302.json"; printf x)
nz_body=${nz_body%x}
assert_eq "nonzero edit keeps the body, including its trailing newline" "$NZ_NEW" "$nz_body"
unset GH_EDIT_RC

put_issue 1310 "Parent" "Parent body"
put_issue 1311 "Head" $'Head body\n- Parent: #1310'
BAD_OLD=$'Child body\n- Parent: #1310'
BAD_NEW=$'Child body\n- Parent: #1310\n- Depends on #1311'
put_issue 1312 "Child" "$BAD_OLD"
file_chain 1310 2 1311 1312
export PARENT=1310
judge_setup
export SPLIT_FINDINGS="" GH_EDIT_MISMATCH=1
SPLIT_FIXES=$(jq -nc --arg old "$BAD_OLD" --arg new "$BAD_NEW" \
  '[{number:1312, fix:"depends", title:"Child", body:$new, snapshot:{title:"Child", body:$old}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "nonmatching read finishes the pass" 0
assert_eq "nonmatching read edits once" "1" "$(edit_count)"
assert_eq "nonmatching read records no receipt" "0" "$(split_get 1310 | jq -r '.applied_fixes | length')"
assert_eq "nonmatching read clears pending" "null" "$(split_get 1310 | jq -r '.pending_fix')"
if grep -qx 'Fix #1312 (depends) did not verify — reported, not applied' <<<"$RUN_OUT"; then
  ok "nonmatching read is reported"
else
  bad "nonmatching read is reported (out=$(printf '%q' "$RUN_OUT"))"
fi
unset GH_EDIT_MISMATCH

# --- a failed head refresh is retried from the done record -------------------
put_issue 1400 "Parent" "Parent body"
RETRY_OLD=$'Head body\n- Parent: #1400'
RETRY_NEW=$'Head body\n- Parent: #1400\n\n## Boundary\nFinal increment.'
put_issue 1401 "Head 1/2" "$RETRY_OLD"
put_issue 1402 "Next" $'Next body\n- Parent: #1400'
file_chain 1400 2 1401 1402
export PARENT=1400
judge_setup
export SPLIT_FINDINGS="" GH_FAIL_VIEW_SPEC=1401:4
SPLIT_FIXES=$(jq -nc --arg old "$RETRY_OLD" --arg new "$RETRY_NEW" \
  '[{number:1401, fix:"boundary", title:"Head 1/2", body:$new, snapshot:{title:"Head 1/2", body:$old}}]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "failed head refresh exits 5" 5
assert_eq "failed head refresh leaves the pass done" "done" "$(split_get 1400 | jq -r '.phase')"
assert_eq "failed head refresh keeps the receipt" "boundary" "$(split_get 1400 | jq -r '.applied_fixes[0].fix')"
assert_eq "failed head refresh edited once" "1" "$(edit_count)"
if grep -q '^SPLIT_HEAD=' <<<"$RUN_OUT"; then
  bad "failed head refresh prints SPLIT_HEAD (out=$(printf '%q' "$RUN_OUT"))"
else
  ok "failed head refresh prints no SPLIT_HEAD"
fi
unset GH_FAIL_VIEW_SPEC
reset_logs
run_script "$PASS"
assert_rc "done recovery retries the head read" 0
assert_eq "done recovery edits nothing more" "0" "$(edit_count)"
assert_eq "done recovery calls one GitHub command" "1" "$(wc -l <"$TEST_DIR/gh.log" | tr -d '[:space:]')"
if grep -q 'issue view 1401' "$TEST_DIR/gh.log"; then
  ok "done recovery reads the head"
else
  bad "done recovery reads the head ($(cat "$TEST_DIR/gh.log"))"
fi
retry_head=$(printf '%s\n' "$RUN_OUT" | sed -n 's/^SPLIT_HEAD=//p')
assert_eq "done recovery prints the current head" "$RETRY_NEW" "$(printf '%s' "$retry_head" | jq -r '.body')"
first_line=${RUN_OUT%%$'\n'*}
if [[ "$first_line" == 'SPLIT_STATE=done' ]]; then
  ok "done recovery leads with the state line"
else
  bad "done recovery leads with the state line (out=$(printf '%q' "$RUN_OUT"))"
fi
if grep -q 'Fixed #' <<<"$RUN_OUT" || grep -q 'Coherence pass' <<<"$RUN_OUT"; then
  bad "done recovery repeats the assessment (out=$(printf '%q' "$RUN_OUT"))"
else
  ok "done recovery does not repeat the assessment"
fi

# --- receipt compare fails after the edit; recovery records it without rewriting
put_issue 1500 "Parent" "Parent body"
RCPT_OLD=$'Head body\n- Parent: #1500'
RCPT_NEW=$'Head body\n- Parent: #1500\n\n## Boundary\nFinal increment.'
put_issue 1501 "Head 1/2" "$RCPT_OLD"
put_issue 1502 "Next" $'Next body\n- Parent: #1500'
file_chain 1500 2 1501 1502
export PARENT=1500
judge_setup
export SPLIT_FINDINGS=""
SPLIT_FIXES=$(jq -nc --arg old "$RCPT_OLD" --arg new "$RCPT_NEW" \
  '[{number:1501, fix:"boundary", title:"Head 1/2", body:$new, snapshot:{title:"Head 1/2", body:$old}}]')
export SPLIT_FIXES
export SESSION_STATE_OVERRIDE="$TEST_DIR/bin/session-state-loss" SPLIT_FORCE_CAS_LOSS=receipt
reset_logs
run_script "$PASS"
assert_rc "receipt CAS loss exits 5" 5
assert_eq "receipt CAS loss stays reviewing" "reviewing" "$(split_get 1500 | jq -r '.phase')"
assert_eq "receipt CAS loss keeps no receipt" "0" "$(split_get 1500 | jq -r '.applied_fixes | length')"
assert_eq "receipt CAS loss records the child" "1501" "$(split_get 1500 | jq -r '.pending_fix.number')"
assert_eq "receipt CAS loss records the kind" "boundary" "$(split_get 1500 | jq -r '.pending_fix.fix')"
if [[ "$(split_get 1500 | jq -r '.pending_fix.digest')" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
  ok "receipt CAS loss records a digest"
else
  bad "receipt CAS loss records a digest ($(split_get 1500 | jq -c '.pending_fix'))"
fi
assert_eq "receipt CAS loss edited once" "1" "$(edit_count)"
if grep -q 'SPLIT_HEAD=\|SPLIT_STATE=\|Coherence pass:\|Fixed #' <<<"$RUN_OUT"; then
  bad "receipt CAS loss prints a completed report (out=$(printf '%q' "$RUN_OUT"))"
else
  ok "receipt CAS loss prints no completed report"
fi
unset SESSION_STATE_OVERRIDE SPLIT_FORCE_CAS_LOSS SPLIT_JUDGED SPLIT_FIXES SPLIT_FINDINGS SPLIT_FETCH_DIGEST
: >"$TEST_DIR/gh.log"
: >"$TEST_DIR/gh.unexpected"
run_script "$PASS"
assert_rc "pending recovery fetches without another edit" 0
assert_eq "pending recovery still has one edit" "1" "$(edit_count)"
assert_eq "pending recovery records the receipt" "boundary" "$(split_get 1500 | jq -r '.applied_fixes[0].fix')"
assert_eq "pending recovery clears pending" "null" "$(split_get 1500 | jq -r '.pending_fix')"
assert_eq "pending recovery stays reviewing" "reviewing" "$(split_get 1500 | jq -r '.phase')"
if [[ "$RUN_OUT" == SPLIT_FETCH=* && "$RUN_OUT" != *SPLIT_HEAD* ]]; then
  ok "pending recovery asks for judgment and does not launch"
else
  bad "pending recovery asks for judgment (out=$(printf '%q' "$RUN_OUT"))"
fi
RECOVER_DIGEST=$(printf '%s' "${RUN_OUT#SPLIT_FETCH=}" | jq -r '.digest')
export SPLIT_JUDGED=true SPLIT_FETCH_DIGEST="$RECOVER_DIGEST" SPLIT_FINDINGS="" SPLIT_FIXES='[]'
run_script "$PASS"
assert_rc "recovered judgment exits 0" 0
assert_eq "recovered judgment does not edit again" "1" "$(edit_count)"
recover_head=$(printf '%s\n' "$RUN_OUT" | sed -n 's/^SPLIT_HEAD=//p')
assert_eq "recovered judgment refreshes the head" "$RCPT_NEW" "$(printf '%s' "$recover_head" | jq -r '.body')"
if grep -qx 'Fixed #1501: boundary' <<<"$RUN_OUT"; then
  ok "recovered judgment names the receipt"
else
  bad "recovered judgment names the receipt (out=$(printf '%q' "$RUN_OUT"))"
fi

# --- five receipts plus a gap, and more than five mixed decision lines -------
put_issue 1000 "Parent" $'Need a CSV export.\n\n## Increment chain\n\n- [ ] #1001\n'
for n in 1001 1002 1003 1004 1005 1006; do
  put_issue "$n" "Child $n" "$(printf 'Body %s\n- Parent: #1000' "$n")"
done
file_chain 1000 6 1001 1002 1003 1004 1005 1006
export PARENT=1000
judge_setup
GAP1000='Gap: the parent requires a CSV export and no child quotes it'
SPLIT_FIXES=$(jq -n '
  [1002,1003,1004,1005,1006] | map(
    . as $n
    | ("Body " + ($n | tostring) + "\n- Parent: #1000") as $old
    | ("Child " + ($n | tostring)) as $title
    | {number:$n, fix:"depends", title:$title, body:($old + "\n- Depends on #1001"), snapshot:{title:$title, body:$old}}
  )')
export SPLIT_FINDINGS="$GAP1000" SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "five fixes plus a gap exits 0" 0
assert_eq "five fixes plus a gap edits five times" "5" "$(edit_count)"
printed=$(printf '%s\n' "$RUN_OUT" | grep -v '^SPLIT_' || true)
stored=$(split_get 1000 | jq -r '.report[]')
assert_eq "five fixes plus a gap stores the printed report" "$stored" "$printed"
line_count=$(printf '%s\n' "$printed" | grep -c .)
if [[ "$line_count" -le 5 ]]; then
  ok "five fixes plus a gap stays within five lines"
else
  bad "five fixes plus a gap stays within five lines ($line_count)"
fi
if grep -q 'Gap: the parent requires a CSV export' <<<"$printed" \
  && grep -q 'Fixed #1002: depends' <<<"$printed" \
  && grep -q 'Fixed #1003: depends' <<<"$printed" \
  && grep -q 'Fixed #1004: depends' <<<"$printed" \
  && grep -q 'Fixed #1005: depends' <<<"$printed" \
  && grep -q 'Fixed #1006: depends' <<<"$printed"; then
  ok "five fixes plus a gap keeps the gap and every receipt"
else
  bad "five fixes plus a gap keeps the gap and every receipt (out=$(printf '%q' "$printed"))"
fi

put_issue 1100 "Parent" $'Parent body\n\n## Increment chain\n\n- [ ] #1101\n'
put_issue 1101 "Head" $'Head body\n- Parent: #1100'
MIX_OLD=$'Child body\n- Parent: #1100'
MIX_NEW=$'Child body\n- Parent: #1100\n- Depends on #1101'
put_issue 1102 "Child" "$MIX_OLD"
put_issue 1103 "Closed" $'Closed body\n- Parent: #1100' CLOSED
file_chain 1100 3 1101 1102 1103
export PARENT=1100
judge_setup
export SPLIT_FINDINGS=$'Gap: missing alpha\nGap: missing beta\nOverlap: #1101 and #1102 both claim alpha\nOverlap: #1102 and #1101 both claim beta\nOrder: #1102 is filed before its dependency\nOrder: #1101 depends on a later child\nBoundary: #1101 defers work nobody delivers\nBoundary: #1102 uses the final form too early'
SPLIT_FIXES=$(jq -nc --arg old "$MIX_OLD" --arg new "$MIX_NEW" '[
  {number:1100, fix:"marker", title:"Hijacked", body:"Hijacked", snapshot:{title:"Parent", body:"Parent body"}},
  {number:1102, fix:"depends", title:"Child", body:$new, snapshot:{title:"Child", body:$old}}
]')
export SPLIT_FIXES
reset_logs
run_script "$PASS"
assert_rc "mixed findings exit 0" 0
printed=$(printf '%s\n' "$RUN_OUT" | grep -v '^SPLIT_' || true)
stored=$(split_get 1100 | jq -r '.report[]')
assert_eq "mixed findings store the printed report" "$stored" "$printed"
line_count=$(printf '%s\n' "$printed" | grep -c .)
assert_eq "mixed findings use five lines" "5" "$line_count"
for piece in \
  "Gap: missing alpha" \
  "Gap: missing beta" \
  "Overlap: #1101 and #1102 both claim alpha" \
  "Overlap: #1102 and #1101 both claim beta" \
  "Order: #1102 is filed before its dependency" \
  "Order: #1101 depends on a later child" \
  "Boundary: #1101 defers work nobody delivers" \
  "Boundary: #1102 uses the final form too early" \
  "Rejected fix on #1100 — reported, not applied" \
  "Closed #1103 left out of the checks." \
  "Fixed #1102: depends"
do
  if grep -F -q "$piece" <<<"$printed"; then
    ok "mixed findings keep: $piece"
  else
    bad "mixed findings keep: $piece (out=$(printf '%q' "$printed"))"
  fi
done

if [[ -s "$TEST_DIR/gh.unexpected" ]]; then
  bad "unexpected gh command: $(cat "$TEST_DIR/gh.unexpected")"
else
  ok "no unexpected gh write"
fi
[[ "$fail" -eq 0 ]]
