#!/usr/bin/env bash
# /go-on review lane locks three behaviors from issue #2532.
# catalog: tests — Locks /go-on Step 2 committing local-review fixes, Step 6 reading BugBot and Greptile comments from pr-state.sh, and Step 7 keeping the Step 5 reviewer
# covers: .claude/skills/go-on/modules/review/publish.md .claude/skills/go-on/modules/review/respond.md
#
# The fenced blocks under go-on-step2-commit-fixes and go-on-step6-bundle-view
# are extracted at run time. Nothing here retypes the skill bash.
#
# Requires: bash 3.2+, git, jq. Offline.
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/../../.." && pwd)"
PUBLISH="$REPO_ROOT/.claude/skills/go-on/modules/review/publish.md"
RESPOND="$REPO_ROOT/.claude/skills/go-on/modules/review/respond.md"
# shellcheck source=lib/skill-bash.sh
source "$TEST_DIR/lib/skill-bash.sh"

PASS=0
FAIL=0
check_eq() {
  if [[ "$3" == "$2" ]]; then
    PASS=$((PASS + 1)); echo "ok   — $1"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — $1 (expected '$2', got '$3')"
  fi
}
check_ok() {
  if [[ "$2" == yes ]]; then
    PASS=$((PASS + 1)); echo "ok   — $1"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — $1"
  fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/go-on-review-lane.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

COMMIT_BLOCK="$(extract_skill_bash "$PUBLISH" go-on-step2-commit-fixes)" || exit 1
VIEW_BLOCK="$(extract_skill_bash "$RESPOND" go-on-step6-bundle-view)" || exit 1
bash -n <<<"$COMMIT_BLOCK" || { echo "FAIL — step 2 block does not parse"; exit 1; }
bash -n <<<"$VIEW_BLOCK" || { echo "FAIL — step 6 block does not parse"; exit 1; }

# --- Step 2: the commit block sits between the review loop and Step 3 -------
loop_line=$(grep -n 'Max 5 total iterations' "$PUBLISH" | head -1 | cut -d: -f1)
anchor_line=$(grep -n 'test-anchor: go-on-step2-commit-fixes' "$PUBLISH" | head -1 | cut -d: -f1)
step3_line=$(grep -n '^## Step 3:' "$PUBLISH" | head -1 | cut -d: -f1)
if [[ -n "$loop_line" && -n "$anchor_line" && -n "$step3_line" \
      && "$loop_line" -lt "$anchor_line" && "$anchor_line" -lt "$step3_line" ]]; then
  check_ok "step 2 commit block is between the review loop and Step 3" yes
else
  check_ok "step 2 commit block is between the review loop and Step 3" no
fi
grep -Fq 'clean tree is the unchanged no-change path' "$PUBLISH" \
  && check_ok "step 2 names the clean no-change path" yes \
  || check_ok "step 2 names the clean no-change path" no
grep -Fq 'five-run `[BLOCKED]` exit never reaches this commit' "$PUBLISH" \
  && check_ok "step 2 commit does not run on the five-run stop" yes \
  || check_ok "step 2 commit does not run on the five-run stop" no

seed_repo() {
  local repo="$1"
  mkdir -p "$repo"
  git -C "$repo" init -q
  git -C "$repo" config user.email 'review-lane@example.com'
  git -C "$repo" config user.name 'review-lane'
  git -C "$repo" config commit.gpgsign false
  printf '%s\n' 'seed' > "$repo/seed.txt"
  git -C "$repo" add seed.txt
  git -C "$repo" commit -q -m 'seed'
}

run_commit() {
  (cd "$1" && bash -c "$COMMIT_BLOCK")
}

REPO="$TMP/repo"
seed_repo "$REPO"
printf '%s\n' 'staged' > "$REPO/staged.txt"
git -C "$REPO" add staged.txt
printf '%s\n' 'edited' >> "$REPO/seed.txt"
printf '%s\n' 'new' > "$REPO/untracked.txt"
before=$(git -C "$REPO" rev-parse HEAD)
status=0
run_commit "$REPO" >"$TMP/commit-out" 2>"$TMP/commit-err" || status=$?
after=$(git -C "$REPO" rev-parse HEAD)
check_eq "dirty tree: commit block exits 0" 0 "$status"
check_eq "dirty tree: exactly one new commit" 1 "$(git -C "$REPO" rev-list --count "$before"..HEAD)"
check_eq "dirty tree: worktree is clean" "" "$(git -C "$REPO" status --porcelain)"
check_eq "dirty tree: message names the local-review fixes" "fix: address local review findings" \
  "$(git -C "$REPO" log -1 --format=%s)"
names=$(git -C "$REPO" diff-tree --no-commit-id --name-only -r HEAD | sort | tr '\n' ' ')
check_eq "dirty tree: staged, unstaged, and untracked files are in the commit" \
  "seed.txt staged.txt untracked.txt " "$names"
[[ "$after" != "$before" ]] && check_ok "dirty tree: HEAD moved" yes || check_ok "dirty tree: HEAD moved" no

clean_head=$(git -C "$REPO" rev-parse HEAD)
status=0
run_commit "$REPO" >"$TMP/clean-out" 2>"$TMP/clean-err" || status=$?
check_eq "clean tree: commit block exits 0" 0 "$status"
check_eq "clean tree: HEAD is unchanged" "$clean_head" "$(git -C "$REPO" rev-parse HEAD)"
check_eq "clean tree: no empty commit" 0 "$(git -C "$REPO" rev-list --count "$clean_head"..HEAD)"
check_eq "clean tree: still clean" "" "$(git -C "$REPO" status --porcelain)"

printf '%s\n' '#!/bin/sh' 'exit 1' > "$REPO/.git/hooks/pre-commit"
chmod +x "$REPO/.git/hooks/pre-commit"
printf '%s\n' 'more' >> "$REPO/seed.txt"
blocked_head=$(git -C "$REPO" rev-parse HEAD)
status=0
run_commit "$REPO" >"$TMP/block-out" 2>"$TMP/block-err" || status=$?
check_eq "commit failure: block exits non-zero" 1 "$status"
grep -Fq '[BLOCKED] — could not commit local-review fixes' "$TMP/block-out" \
  && check_ok "commit failure: prints BLOCKED" yes \
  || check_ok "commit failure: prints BLOCKED" no
check_eq "commit failure: HEAD stays put" "$blocked_head" "$(git -C "$REPO" rev-parse HEAD)"
[[ -n "$(git -C "$REPO" status --porcelain)" ]] \
  && check_ok "commit failure: fixes stay uncommitted" yes \
  || check_ok "commit failure: fixes stay uncommitted" no

# --- Step 6: bundle read -------------------------------------------------------
DIRECT_RE='gh api.*(pulls/[^"[:space:]]*/reviews|pulls/[^"[:space:]]*/comments|issues/[^"[:space:]]*/comments)'

slice() { # slice <start regex> <end regex>
  awk -v start="$1" -v end="$2" '
    $0 ~ start { on=1 }
    on && $0 ~ end { exit }
    on { print }
  ' "$RESPOND"
}

bugbot=$(slice '^### If PR is on BugBot:' '^### If PR is on Greptile:')
greptile=$(slice '^### If PR is on Greptile:' '^## Step 7:')

if grep -E -q "$DIRECT_RE" <<<"$bugbot"; then
  check_ok "BugBot branch has no direct review/comment endpoint read" no
else
  check_ok "BugBot branch has no direct review/comment endpoint read" yes
fi
if grep -E -q "$DIRECT_RE" <<<"$greptile"; then
  check_ok "Greptile branch has no direct review/comment endpoint read" no
else
  check_ok "Greptile branch has no direct review/comment endpoint read" yes
fi
grep -F -q 'commits/$SHA/check-runs' <<<"$bugbot" \
  && check_ok "BugBot check-runs call remains" yes \
  || check_ok "BugBot check-runs call remains" no
grep -E -q "$DIRECT_RE" <<< 'gh api --paginate "repos/{owner}/{repo}/pulls/$PR_NUM/reviews?per_page=100"' \
  && check_ok "negative control: matcher flags a direct reviews read" yes \
  || check_ok "negative control: matcher flags a direct reviews read" no
grep -E -q "$DIRECT_RE" <<< 'gh api "repos/{owner}/{repo}/commits/$SHA/check-runs"' \
  && check_ok "negative control: matcher ignores the commit-level check-runs call" no \
  || check_ok "negative control: matcher ignores the commit-level check-runs call" yes
grep -F -q '.new_since_baseline' <<<"$VIEW_BLOCK" \
  && check_ok "step 6 block does not read new_since_baseline" no \
  || check_ok "step 6 block does not read new_since_baseline" yes
# The anchor lives in the BugBot section; Greptile must name that same block.
grep -F -q 'test-anchor: go-on-step6-bundle-view' <<<"$bugbot" \
  && check_ok "BugBot branch holds the bundle block" yes \
  || check_ok "BugBot branch holds the bundle block" no
grep -F -q 'go-on-step6-bundle-view' <<<"$greptile" \
  && check_ok "Greptile branch runs the shared bundle block" yes \
  || check_ok "Greptile branch runs the shared bundle block" no

cat > "$TMP/pr-state.sh" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${CALL_LOG:?}"
if [[ "${STUB_RC:-0}" != 0 ]]; then
  exit "$STUB_RC"
fi
printf '%s\n' "${STUB_PATH:-}"
EOF
chmod +x "$TMP/pr-state.sh"

MIXED="$TMP/mixed.json"
cat > "$MIXED" << 'EOF'
{
  "pr": {"head_sha": "aaa111"},
  "comments": {
    "reviews": [
      {"id": 1, "user": {"login": "cursor[bot]"}, "commit_id": "aaa111"},
      {"id": 2, "user": {"login": "cursor[bot]"}, "commit_id": "oldsha"},
      {"id": 3, "user": {"login": "greptile-apps[bot]"}, "commit_id": "oldsha"},
      {"id": 4, "user": {"login": "coderabbitai[bot]"}, "commit_id": "aaa111"}
    ],
    "inline": [
      {"id": 11, "user": {"login": "cursor[bot]"}, "commit_id": "oldsha"},
      {"id": 12, "user": {"login": "greptile-apps[bot]"}, "commit_id": "aaa111"},
      {"id": 13, "user": {"login": "someone"}}
    ],
    "conversation": [
      {"id": 21, "user": {"login": "cursor[bot]"}},
      {"id": 22, "user": {"login": "greptile-apps[bot]"}},
      {"id": 23, "user": {"login": "coderabbitai[bot]"}}
    ]
  }
}
EOF
EMPTY="$TMP/empty.json"
printf '%s\n' '{"pr":{"head_sha":"bbb222"},"comments":{"reviews":[],"inline":[],"conversation":[]}}' > "$EMPTY"
NO_SHA="$TMP/no-sha.json"
printf '%s\n' '{"pr":{},"comments":{"reviews":[],"inline":[],"conversation":[]}}' > "$NO_SHA"
BAD_FIELD="$TMP/bad-field.json"
printf '%s\n' '{"pr":{"head_sha":"aaa111"},"comments":{"reviews":{},"inline":[],"conversation":[]}}' > "$BAD_FIELD"

export CALL_LOG="$TMP/calls"
export PR_STATE_SH="$TMP/pr-state.sh"
export PR_NUM=2532
: > "$CALL_LOG"

run_view() {
  bash -c "$VIEW_BLOCK"
}

export STUB_RC=0 STUB_PATH="$MIXED" BOT_LOGIN='cursor[bot]'
out=$(run_view)
check_eq "BugBot: current-HEAD review only, old inline kept, other authors dropped" \
  '{"status":"data","sha":"aaa111","reviews":[1],"inline":[11],"conversation":[21]}' \
  "$(jq -c '{status,sha,reviews,inline,conversation}' <<<"$out")"
check_eq "BugBot poll calls pr-state.sh once" 1 "$(wc -l < "$CALL_LOG" | tr -d ' ')"
grep -F -q -- '--pr 2532' "$CALL_LOG" \
  && check_ok "BugBot poll passes the PR number" yes \
  || check_ok "BugBot poll passes the PR number" no

export BOT_LOGIN='greptile-apps[bot]'
out=$(run_view)
check_eq "Greptile: author-only, including a review on an older HEAD" \
  '{"status":"data","sha":"aaa111","reviews":[3],"inline":[12],"conversation":[22]}' \
  "$(jq -c '{status,sha,reviews,inline,conversation}' <<<"$out")"

export STUB_PATH="$EMPTY" BOT_LOGIN='cursor[bot]'
out=$(run_view)
check_eq "empty arrays are data, not a missing bundle" \
  '{"status":"data","sha":"bbb222","reviews":[],"inline":[],"conversation":[]}' \
  "$(jq -c '{status,sha,reviews,inline,conversation}' <<<"$out")"
check_eq "second poll reads the new bundle SHA" "bbb222" "$(jq -r .sha <<<"$out")"

calls_before=$(wc -l < "$CALL_LOG" | tr -d ' ')
export STUB_RC=7
status=0
out=$(run_view) || status=$?
check_eq "helper failure: block stays retryable" 0 "$status"
check_eq "helper failure: NO_DATA" "NO_DATA" "$out"
export STUB_RC=0 STUB_PATH=""
out=$(run_view)
check_eq "empty bundle path: NO_DATA" "NO_DATA" "$out"
export STUB_PATH="$TMP/missing.json"
out=$(run_view)
check_eq "unreadable bundle path: NO_DATA" "NO_DATA" "$out"
export STUB_PATH="$NO_SHA"
out=$(run_view)
check_eq "missing head_sha: NO_DATA" "NO_DATA" "$out"
export STUB_PATH="$BAD_FIELD"
out=$(run_view)
check_eq "non-array comment field: NO_DATA" "NO_DATA" "$out"
calls_after=$(wc -l < "$CALL_LOG" | tr -d ' ')
check_eq "each failed poll still called the helper once" \
  "$((calls_before + 5))" "$calls_after"

status=0
out=$(env -u BOT_LOGIN bash -c "$VIEW_BLOCK") || status=$?
check_eq "missing BOT_LOGIN: NO_DATA" "NO_DATA" "$out"
check_eq "missing BOT_LOGIN: helper not called" "$calls_after" "$(wc -l < "$CALL_LOG" | tr -d ' ')"

# --- Step 7: reply reviewer is not the Step 5 owner --------------------------
step5=$(awk '/^## Step 5:/{on=1} /^## Step 6:/{if(on) exit} on{print}' "$RESPOND")
step7=$(awk '/^## Step 7:/{on=1} on{print}' "$RESPOND")
grep -F -q 'REVIEWER=$("$REVIEWER_OF_SH" "$PR_NUM")' <<<"$step5" \
  && check_ok "Step 5 still resolves the PR owner" yes \
  || check_ok "Step 5 still resolves the PR owner" no
if grep -E -q '(^|[^A-Za-z_])REVIEWER=' <<<"$step7"; then
  check_ok "Step 7 does not assign REVIEWER" no
else
  check_ok "Step 7 does not assign REVIEWER" yes
fi
grep -F -q -- '--reviewer "$REPLY_REVIEWER"' <<<"$step7" \
  && check_ok "reply uses REPLY_REVIEWER" yes \
  || check_ok "reply uses REPLY_REVIEWER" no
if grep -F -q -- '--reviewer "$REVIEWER"' <<<"$step7"; then
  check_ok "reply does not pass the Step 5 owner variable" no
else
  check_ok "reply does not pass the Step 5 owner variable" yes
fi
grep -F -q 'The return to Step 6 uses the Step 5 `REVIEWER`' <<<"$step7" \
  && check_ok "return to Step 6 keeps the Step 5 owner" yes \
  || check_ok "return to Step 6 keeps the Step 5 owner" no
grep -F -q '`unknown` routes as CR' <<<"$step7" \
  && check_ok "unknown owner still routes as CR" yes \
  || check_ok "unknown owner still routes as CR" no
grep -F -q 'Never pass `unknown` as a reply mode' <<<"$step7" \
  && check_ok "unknown is never a reply mode" yes \
  || check_ok "unknown is never a reply mode" no
grep -F -q 'A CodeAnt finding on a CR-owned PR replies with `--reviewer codeant`' <<<"$step7" \
  && check_ok "CodeAnt reply example stays on the CR branch" yes \
  || check_ok "CodeAnt reply example stays on the CR branch" no
grep -F -q '(.new_since_baseline.reviews // [])' <<<"$step7" \
  && grep -F -q '(.new_since_baseline.conversation // [])' <<<"$step7" \
  && grep -F -q '.classification.class == "finding"' <<<"$step7" \
  && check_ok "Step 7 reads review bodies and conversation findings" yes \
  || check_ok "Step 7 reads review bodies and conversation findings" no

echo
echo "== summary: $PASS passed, $FAIL failed =="
[[ "$FAIL" -eq 0 ]] || exit 1
