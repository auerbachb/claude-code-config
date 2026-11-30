#!/usr/bin/env bash
# catalog: tests — Runs the real Step 5b′ owning-bot re-trigger fence: a successful @coderabbitai full review logs record-request (coderabbit, pmm_retrigger), a failed post records nothing, and a recorder failure only warns (#2514)
# covers: .claude/skills/pr-monitor-and-manage/references/pmm-act.md
#
# The fence under test is the production block in pmm-act.md, extracted by its
# anchor. Nothing below re-implements the record call.

set -uo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$TEST_DIR/../../.." && pwd)
# shellcheck source=lib/skill-bash.sh
source "$TEST_DIR/lib/skill-bash.sh"

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

PASS=0
FAIL=0
check_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1))
    echo "ok   — $desc"
  else
    FAIL=$((FAIL + 1))
    echo "FAIL — $desc (expected '$expected', got '$actual')"
  fi
}

PMM_MD="$ROOT/.claude/skills/pr-monitor-and-manage/references/pmm-act.md"
FENCE="$TMP/fence.sh"
extract_skill_bash "$PMM_MD" pmm-act-owning-bot-retrigger > "$FENCE" || exit 1

HOME_DIR="$TMP/home"
WORK="$TMP/work"
BIN="$TMP/bin"
mkdir -p "$HOME_DIR/.claude/scripts" "$HOME_DIR/.claude/skills-worktree/.claude/scripts" "$WORK" "$BIN"
export HOME="$HOME_DIR"
export EVENTS="$TMP/events"
export HEAD_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
export N=2514
export OWNER_REPO="acme/one"
: > "$EVENTS"

cat > "$BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >> "$EVENTS"
case "$1 $2" in
  "pr comment")
    [[ "${FIXTURE_POST_FAIL:-}" == 1 ]] && exit 1
    exit 0
    ;;
  "pr view")
    [[ "${FIXTURE_HEAD_FAIL:-}" == 1 ]] && exit 1
    [[ "${FIXTURE_HEAD_EMPTY:-}" == 1 ]] && exit 0
    printf '%s\n' "$HEAD_SHA"
    exit 0
    ;;
  "repo view")
    [[ "${FIXTURE_REPO_FAIL:-}" == 1 ]] && exit 1
    printf '%s\n' "acme/from-gh"
    exit 0
    ;;
  *)
    echo "unexpected gh: $*" >&2
    exit 1
    ;;
esac
EOF

cat > "$BIN/cr-review-hourly.sh" <<'EOF'
#!/usr/bin/env bash
printf 'cr-hourly %s\n' "$*" >> "$EVENTS"
exit 0
EOF

cat > "$BIN/reviewer-of.sh" <<'EOF'
#!/usr/bin/env bash
printf 'cr\n'
EOF

cat > "$HOME_DIR/.claude/scripts/review-availability.sh" <<'EOF'
#!/usr/bin/env bash
printf 'record %s %s\n' "$0" "$*" >> "$EVENTS"
rc="${FIXTURE_RECORD_RC:-0}"
if [[ "$rc" != 0 ]]; then
  echo "state write refused" >&2
  exit "$rc"
fi
echo '{"recorded":true}'
EOF

# A decoy on the first candidate. The success case removes it so the
# $HOME/.claude/scripts stub is the one the fence must find. While it is
# executable it must win, which is how the lookup order is checked.
cat > "$HOME_DIR/.claude/skills-worktree/.claude/scripts/review-availability.sh" <<'EOF'
#!/usr/bin/env bash
printf 'record-worktree %s %s\n' "$0" "$*" >> "$EVENTS"
echo '{"recorded":true}'
EOF

chmod +x "$BIN/gh" "$BIN/cr-review-hourly.sh" "$BIN/reviewer-of.sh" \
  "$HOME_DIR/.claude/scripts/review-availability.sh" \
  "$HOME_DIR/.claude/skills-worktree/.claude/scripts/review-availability.sh"

export PATH="$BIN:$PATH"
export REVIEWER_OF_SH="$BIN/reviewer-of.sh"
export CR_HOURLY_SH="$BIN/cr-review-hourly.sh"
unset FIXTURE_POST_FAIL FIXTURE_RECORD_RC FIXTURE_HEAD_FAIL FIXTURE_HEAD_EMPTY FIXTURE_REPO_FAIL

cat > "$TMP/invoke.sh" <<'EOF'
#!/usr/bin/env bash
PF_SUMMARY_BY_PR=()
# shellcheck disable=SC1090
source "$1"
EOF
cat > "$TMP/invoke-e.sh" <<'EOF'
#!/usr/bin/env bash
set -e
PF_SUMMARY_BY_PR=()
# shellcheck disable=SC1090
source "$1"
echo SENTINEL
EOF
chmod +x "$TMP/invoke.sh" "$TMP/invoke-e.sh"

OUT=""
ERR=""
RC=0
events() { tr '\n' ';' < "$EVENTS"; }
warns() { grep -Ec 'WARNING|DEGRADED' "$TMP/err" || true; }
reset() {
  : > "$EVENTS"
  export FIXTURE_POST_FAIL="${1:-}" FIXTURE_RECORD_RC="${2:-}" \
    FIXTURE_HEAD_FAIL="${3:-}" FIXTURE_HEAD_EMPTY="${4:-}" FIXTURE_REPO_FAIL="${5:-}"
}
run() {
  RC=0
  OUT="$(cd "$WORK" && bash "$TMP/invoke.sh" "$FENCE" 2>"$TMP/err")" || RC=$?
  ERR="$(cat "$TMP/err")"
}
run_e() {
  RC=0
  OUT="$(cd "$WORK" && bash "$TMP/invoke-e.sh" "$FENCE" 2>"$TMP/err")" || RC=$?
  ERR="$(cat "$TMP/err")"
}
says() { [[ "$OUT" == *"$1"* ]] && echo yes || echo no; }

SHA="$HEAD_SHA"
HOME_STUB="$HOME_DIR/.claude/scripts/review-availability.sh"
WT_STUB="$HOME_DIR/.claude/skills-worktree/.claude/scripts/review-availability.sh"
REC="record $HOME_STUB record-request --repo acme/one --pr $N --head $SHA --reviewer coderabbit --reason pmm_retrigger"
ORDER="cr-hourly --check;cr-hourly --peek-explicit $N;gh pr comment $N --body @coderabbitai full review;cr-hourly --record-explicit $N;gh pr view $N --repo acme/one --json headRefOid --jq .headRefOid // empty;$REC;"

echo "== successful post records the re-trigger =="
# The skills-worktree candidate is absent, so the second path must be chosen.
rm -f "$WT_STUB"
reset
run
check_eq "check, peek, exact post, hourly slot, HEAD read, then record-request" "$ORDER" "$(events)"
check_eq "success message" "yes" "$(says "[PMM] re-triggered owning bot (cr) on #$N")"
check_eq "no warning" "0" "$(warns)"
check_eq "exit 0" "0" "$RC"

echo "== the skills-worktree candidate wins when it is executable =="
cat > "$WT_STUB" <<'EOF'
#!/usr/bin/env bash
printf 'record-worktree %s %s\n' "$0" "$*" >> "$EVENTS"
echo '{"recorded":true}'
EOF
chmod +x "$WT_STUB"
reset
run
check_eq "first candidate records, the later stub does not" \
  "cr-hourly --check;cr-hourly --peek-explicit $N;gh pr comment $N --body @coderabbitai full review;cr-hourly --record-explicit $N;gh pr view $N --repo acme/one --json headRefOid --jq .headRefOid // empty;record-worktree $WT_STUB record-request --repo acme/one --pr $N --head $SHA --reviewer coderabbit --reason pmm_retrigger;" \
  "$(events)"
rm -f "$WT_STUB"

echo "== a failed post records nothing =="
reset 1
run
check_eq "post attempted, then nothing else" \
  "cr-hourly --check;cr-hourly --peek-explicit $N;gh pr comment $N --body @coderabbitai full review;" \
  "$(events)"
check_eq "no success message" "no" "$(says "re-triggered owning bot")"
check_eq "exit 0, the ta_release status" "0" "$RC"
check_eq "no warning" "0" "$(warns)"

echo "== a recorder failure only warns =="
reset "" 5
run
check_eq "one post, one record attempt, no repost" \
  "cr-hourly --check;cr-hourly --peek-explicit $N;gh pr comment $N --body @coderabbitai full review;cr-hourly --record-explicit $N;gh pr view $N --repo acme/one --json headRefOid --jq .headRefOid // empty;$REC;" \
  "$(events)"
check_eq "success message still prints" "yes" "$(says "[PMM] re-triggered owning bot (cr) on #$N")"
check_eq "exit 0" "0" "$RC"
check_eq "one warning, naming the PR and the recorder status" "1" \
  "$(grep -c "WARNING: posted the coderabbit re-trigger on #$N but could not log it in .review_requests (review-availability.sh exit 5)" "$TMP/err" | tr -d ' ')"

echo "== set -e does not stop the fence when the recorder fails =="
reset "" 5
run_e
check_eq "sentinel ran and the status stayed 0" "0:yes" "$RC:$(says SENTINEL)"
check_eq "success message still last among the PMM lines" "yes" \
  "$(says "[PMM] re-triggered owning bot (cr) on #$N")"

echo "== a missing helper degrades without changing the success status =="
rm -f "$HOME_STUB" "$WT_STUB"
reset
run
check_eq "posted and recorded the hourly slot, no HEAD read and no record-request" \
  "cr-hourly --check;cr-hourly --peek-explicit $N;gh pr comment $N --body @coderabbitai full review;cr-hourly --record-explicit $N;" \
  "$(events)"
check_eq "success message" "yes" "$(says "[PMM] re-triggered owning bot (cr) on #$N")"
check_eq "exit 0" "0" "$RC"
check_eq "one DEGRADED line naming the helper" "1" \
  "$(grep -c 'DEGRADED: review-availability.sh not found' "$TMP/err" | tr -d ' ')"

echo "== an invalid OWNER_REPO falls back to gh repo view =="
cat > "$HOME_STUB" <<'EOF'
#!/usr/bin/env bash
printf 'record %s %s\n' "$0" "$*" >> "$EVENTS"
echo '{"recorded":true}'
EOF
chmod +x "$HOME_STUB"
export OWNER_REPO="not a repo"
reset
run
check_eq "record uses the gh repo, not the invalid OWNER_REPO" \
  "record $HOME_STUB record-request --repo acme/from-gh --pr $N --head $SHA --reviewer coderabbit --reason pmm_retrigger" \
  "$(grep '^record ' "$EVENTS")"
check_eq "repo view ran" "yes" "$(grep -q '^gh repo view' "$EVENTS" && echo yes || echo no)"
check_eq "success message, exit 0" "yes:0" "$(says "[PMM] re-triggered owning bot (cr) on #$N"):$RC"
export OWNER_REPO="acme/one"

echo
echo "== summary: $PASS passed, $FAIL failed =="
[[ "$FAIL" -eq 0 ]] || exit 1
echo "OK: pmm-act CodeRabbit re-trigger record tests passed"
