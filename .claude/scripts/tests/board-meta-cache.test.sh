#!/usr/bin/env bash
# catalog: tests — Tests for board-meta-cache.sh and the board title fence: round scope, refused failures, a corrupt miss, a warm hit with no gh call, and an observer that stays live
# Run from anywhere: bash .claude/scripts/tests/board-meta-cache.test.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPT="$REPO_ROOT/.claude/scripts/board-meta-cache.sh"
# shellcheck source=lib/skill-bash.sh
source "$REPO_ROOT/.claude/scripts/tests/lib/skill-bash.sh"

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT
export HOME="$TMP/home"
export BOARD_META_DIR="$TMP/meta"
mkdir -p "$HOME/.claude"
AT_A="2026-09-02T15:00:00Z"
AT_B="2026-09-02T16:00:00Z"
REPO="acme/widgets"
FILE="$BOARD_META_DIR/acme-widgets.json"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "ok   — $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL — $1"; }
check_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

check_eq "path is the lowercased file" "$FILE" "$("$SCRIPT" path ACME/widgets)"

"$SCRIPT" put "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 1 --title 'alpha | beta'
check_eq "get returns the stored title" "alpha | beta" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 1 --field title)"
"$SCRIPT" put "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 1 --estimate-text 'Est: 60-90' --estimate-exit 0
check_eq "estimate is exit, tab, text and the title stays" $'0\tEst: 60-90' "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 1 --field estimate)"
check_eq "title survived the estimate write" "alpha | beta" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 1 --field title)"
check_eq "the file is private" "600" "$(stat -c %a "$FILE" 2>/dev/null || stat -f %Lp "$FILE")"

"$SCRIPT" put "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 9 --title ''
check_eq "an empty title is not stored" "" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 9 --field title)"
"$SCRIPT" put "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 9 --estimate-text 'nope' --estimate-exit 4
check_eq "estimate exit 4 is not stored" "" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 9 --field estimate)"
"$SCRIPT" put "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 9 --estimate-text 'nope' --estimate-exit 3
check_eq "estimate exit 3 is not stored" "" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 9 --field estimate)"

"$SCRIPT" put "$REPO" --session sess-a --dispatched-at "$AT_B" --issue 2 --title later
check_eq "a new dispatched_at drops the old round" "" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_A" --issue 1 --field title)"
check_eq "the new round is readable" "later" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_B" --issue 2 --field title)"

printf 'not json' > "$FILE"
check_eq "a corrupt file is a miss" "" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_B" --issue 2 --field title)"

# HTTP failure through the real title fence: gh exits 1, nothing is stored, the next call queries again.
GH_LOG="$TMP/gh.log"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$GH_LOG"
if [[ "${GH_FAIL:-}" == 1 ]]; then
  printf '%s\n' 'HTTP 500' >&2
  exit 1
fi
printf '%s\n' "$GH_TITLE"
EOF
chmod +x "$TMP/bin/gh"
: > "$GH_LOG"
export GH_LOG GH_FAIL=1 GH_TITLE='from gh'
TITLE_FENCE="$(extract_skill_bash "$REPO_ROOT/.claude/skills/board/SKILL.md" board-row-title)"
run_title() {
  ROW_ISSUE=4 ROW_REPO="$REPO" ROUND_SCOPE=own ROUND_SESSION=sess-a ROUND_DISPATCHED_AT="$AT_B" \
    BOARD_META_CACHE_SH="$SCRIPT" PATH="$TMP/bin:$PATH"   bash -u -c "$TITLE_FENCE"$'\nprintf "%s\\n" "$CELL_SCOPE"'
}
rm -f "$FILE"
OUT=$(run_title)
check_eq "a failed title lookup renders an em dash" "—" "$OUT"
check_eq "the failure stored nothing" "" "$("$SCRIPT" get "$REPO" --session sess-a --dispatched-at "$AT_B" --issue 4 --field title)"
BEFORE=$(wc -l < "$GH_LOG" | tr -d ' ')
GH_FAIL=0
OUT=$(run_title)
AFTER=$(wc -l < "$GH_LOG" | tr -d ' ')
check_eq "the retry queries gh again" "$((BEFORE + 1))" "$AFTER"
check_eq "the retry renders the title" "from gh" "$OUT"
BEFORE=$AFTER
OUT=$(run_title)
AFTER=$(wc -l < "$GH_LOG" | tr -d ' ')
check_eq "a warm hit makes no gh call" "$BEFORE" "$AFTER"
check_eq "the warm hit still renders the title" "from gh" "$OUT"

# An observer does not read the cache.
GH_TITLE='live observer'
OUT=$(ROW_ISSUE=4 ROW_REPO="$REPO" ROUND_SCOPE=observer ROUND_SESSION=sess-a ROUND_DISPATCHED_AT="$AT_B" \
  BOARD_META_CACHE_SH="$SCRIPT" GH_FAIL=0 GH_TITLE='live observer' GH_LOG="$GH_LOG" PATH="$TMP/bin:$PATH" \
  bash -u -c "$TITLE_FENCE"$'\nprintf "%s\\n" "$CELL_SCOPE"')
check_eq "an observer uses the live title" "live observer" "$OUT"

if [[ "$FAIL" -eq 0 ]]; then
  echo "board-meta-cache.test.sh: $PASS passed"
  exit 0
fi
echo "board-meta-cache.test.sh: $FAIL failed ($PASS passed)" >&2
exit 1
