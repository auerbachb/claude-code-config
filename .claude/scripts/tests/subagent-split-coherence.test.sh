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
    body=$(cat "$bodyfile")
    tmp=$(mktemp)
    jq --arg t "$title" --arg b "$body" '.title = $t | .body = $b' "$GH_ISSUES/$num.json" >"$tmp" && mv "$tmp" "$GH_ISSUES/$num.json"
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
exec "$ROOT/.claude/scripts/session-state.sh" "\$@"
STUB
chmod +x "$TEST_DIR/bin/session-state-loss"

fail=0
ok() { printf 'ok — %s\n' "$1"; }
bad() { printf 'FAIL — %s\n' "$1" >&2; fail=1; }
reset_logs() { : >"$TEST_DIR/gh.log"; : >"$TEST_DIR/gh.edits"; : >"$TEST_DIR/gh.unexpected"; }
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
unset SPLIT_JUDGED SPLIT_FINDINGS SPLIT_FIXES SPLIT_FORCE_CAS_LOSS SESSION_STATE_OVERRIDE
export PARENT=412
reset_logs
run_script "$PASS"
assert_rc "unjudged clean fetch exits 0" 0
fetch=${RUN_OUT#SPLIT_FETCH=}
if [[ "$RUN_OUT" == SPLIT_FETCH=* ]] && printf '%s' "$fetch" | jq -e '(.source | contains("## Increment chain") | not) and (.source | contains("The hero shows the product name.")) and (.children | length == 2)' >/dev/null; then
  ok "fetch strips the increment chain and keeps both children"
else
  bad "fetch strips the increment chain (out=$(printf '%q' "$RUN_OUT"))"
fi
assert_eq "unjudged clean records reviewing" "reviewing" "$(split_get 412 | jq -r '.phase')"
assert_eq "unjudged clean edits nothing" "0" "$(edit_count)"
reset_logs
export SPLIT_JUDGED=true SPLIT_FINDINGS="" SPLIT_FIXES='[]'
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
unset SPLIT_JUDGED
export PARENT=512 SPLIT_JUDGED=true SPLIT_FINDINGS="$GAP_LINE" SPLIT_FIXES='[]'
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
export PARENT=612 SPLIT_JUDGED=true SPLIT_FINDINGS=""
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
export PARENT=712 SPLIT_FINDINGS=""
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
unset SPLIT_JUDGED SPLIT_FIXES
export PARENT=822
reset_logs
run_script "$PASS"
assert_eq "reviewing setup reaches reviewing" "reviewing" "$(split_get 822 | jq -r '.phase')"
state_file="$TEST_DIR/home/.claude/session-state.json"
tmp=$(mktemp)
jq '.repos["fixture/split-coherence"].splits["822"].applied_fixes = [{number:824, fix:"depends"}]' "$state_file" >"$tmp" && mv "$tmp" "$state_file"
export SPLIT_JUDGED=true SPLIT_FINDINGS=""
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
export PARENT=872 SPLIT_JUDGED=true SPLIT_FINDINGS=""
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
export SPLIT_JUDGED=true SPLIT_FINDINGS=""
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
export PARENT=942 SPLIT_JUDGED=true SPLIT_FINDINGS=""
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
  if printf '%s\n' "$RUN_OUT" | grep -qx "Rejected fix on #$n — reported, not applied"; then
    ok "fix on #$n is rejected and reported"
  else
    bad "fix on #$n is rejected and reported (out=$(printf '%q' "$RUN_OUT"))"
  fi
done
assert_eq "parent title untouched" "Parent" "$(jq -r '.title' "$TEST_DIR/issues/942.json")"
if jq -r '.body' "$TEST_DIR/issues/942.json" | grep -q '^## Increment chain$'; then
  ok "parent keeps its increment chain"
else
  bad "parent keeps its increment chain"
fi
assert_eq "rejected targets record no receipt" "0" "$(split_get 942 | jq -r '.applied_fixes | length')"

if [[ -s "$TEST_DIR/gh.unexpected" ]]; then
  bad "unexpected gh command: $(cat "$TEST_DIR/gh.unexpected")"
else
  ok "no unexpected gh write"
fi
[[ "$fail" -eq 0 ]]
