#!/usr/bin/env bash
# catalog: tests — Proves the away predicates answer "unknown" (exit 21), never "inactive", when the state cannot be evaluated, and that the menu guard denies on it
# Tests for issue #2706: `presence.sh is-away` and `unattended.sh is-active` used to read a corrupt or
# unreadable state file, a failed jq run or a missing decision library as "not away" (exit 1), so a
# caller that opens a menu could not tell "attended" from "could not evaluate". Asserts:
#   1. healthy controls: a confirmed absent file and readable states keep their 0/1 answers
#   2. corrupt JSON, a multi-document file, an empty file, a dangling link, an unreadable file and a
#      jq run that prints a plausible result and then fails: exit 21 with empty stdout from
#      presence.sh is-away and from unattended.sh is-active (delegated to presence.sh and local)
#   3. a missing lib/presence-decision.jq with a VALID state that says unattended mode is on: exit 21
#   4. unattended.sh status prints `unknown (...)` and exits 21, never `inactive`
#   5. presence.sh ask refuses (20) instead of granting the dialog
#   6. the PreToolUse guard denies AskUserQuestion and start_session on unknown and records nothing
#
# Every run uses a throwaway HOME; the live ~/.claude is never touched.
set -uo pipefail

REPO_ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
PRESENCE="$REPO_ROOT/.claude/scripts/presence.sh"
UNATT="$REPO_ROOT/.claude/scripts/unattended.sh"
GUARD="$REPO_ROOT/.claude/hooks/unattended-question-guard.sh"

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: away-state-unknown.test.sh — jq is not installed"
  exit 0
fi
REAL_JQ=$(command -v jq)

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok   — %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL — %s\n' "$1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing '$3' in: $2)" ;; esac; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/away-unknown-test.XXXXXX")
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME/.claude"
unset CLAUDE_SESSION_REPO UNATTENDED_DIR CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID UNATTENDED_PRESENCE_SH
SF="$HOME/.claude/session-state.json"

REPO_A="$TMP/repo-a"; git init -q "$REPO_A"; git -C "$REPO_A" remote add origin https://github.com/acme/widgets.git
NOW=$(date +%s)
ON_STATE=$(printf '{"unattended":{"active":true,"since_epoch":%s,"until_epoch":%s}}' "$((NOW - 60))" "$((NOW + 3600))")

# rc_out CMD... — "<exit>|<stdout>" so one check pins both the status and the silence on stdout.
rc_out() { local o rc=0; o=$("$@" 2>/dev/null) || rc=$?; printf '%s|%s' "$rc" "$o"; }
P() { (cd "$REPO_A" && "$PRESENCE" "$@"); }
U() { (cd "$REPO_A" && "$UNATT" "$@"); }
ULOCAL() { (cd "$REPO_A" && UNATTENDED_PRESENCE_SH="$TMP/no-such-presence.sh" "$UNATT" "$@"); }

# expect_unknown LABEL — every predicate path reads the current state as unknown (21, no stdout).
expect_unknown() {
  check "$1: presence.sh is-away" "$(rc_out P is-away)" "21|"
  check "$1: unattended.sh is-active (via presence.sh)" "$(rc_out U is-active)" "21|"
  check "$1: unattended.sh is-active (local decision)" "$(rc_out ULOCAL is-active)" "21|"
  has "$1: is-away names the reason on stderr" "$(P is-away 2>&1 >/dev/null)" "away state unknown"
}

reset_state() { rm -f "$SF"; }

# ============================================================================
printf '== 1. healthy controls keep their answers\n'
reset_state
check "absent file: is-away not away" "$(rc_out P is-away)" "1|"
check "absent file: is-active inactive" "$(rc_out U is-active)" "1|"
check "absent file: local is-active inactive" "$(rc_out ULOCAL is-active)" "1|"
check "absent file: status inactive" "$(rc_out U status)" "0|inactive"
printf '{}\n' >"$SF"
check "empty object: is-away not away" "$(rc_out P is-away)" "1|"
check "empty object: local is-active inactive" "$(rc_out ULOCAL is-active)" "1|"
printf '%s\n' "$ON_STATE" >"$SF"
check "unattended on: is-away away" "$(rc_out P is-away)" "0|"
check "unattended on: is-active away" "$(rc_out U is-active)" "0|"
check "unattended on: local is-active away" "$(rc_out ULOCAL is-active)" "0|"

# ============================================================================
printf '== 2. a state that cannot be evaluated is unknown, never inactive\n'
printf '{"unattended": {"active": tru\n' >"$SF"
expect_unknown "corrupt JSON"
printf '{}\n{}\n' >"$SF"
expect_unknown "two JSON documents"
: >"$SF"
expect_unknown "empty file"
printf '[1, 2]\n' >"$SF"
expect_unknown "a top-level array"
# A field the decision reads, holding a type no writer produces, is corruption: unknown, not "unset".
for bad_state in \
  '{"unattended":{"active":"true","since_epoch":1,"until_epoch":null}}' \
  '{"unattended":{"active":1}}' \
  '{"unattended":{"active":true,"since_epoch":"1"}}' \
  '{"unattended":{"active":true,"until_epoch":"9999999999"}}' \
  '{"unattended":"on"}' \
  '{"presence":"away"}' \
  '{"presence":{"state":"AWAY","declared_epoch":1}}' \
  '{"presence":{"state":"away","declared_epoch":"1"}}' \
  '{"presence":{"state":"away","until_epoch":"9999999999"}}'; do
  printf '%s\n' "$bad_state" >"$SF"
  expect_unknown "wrong type: $bad_state"
done
# Writer-produced shapes, nulls included, still evaluate (control).
printf '{"presence":{"state":null,"declared_epoch":1,"until_epoch":null},"unattended":{"active":false,"since_epoch":1,"until_epoch":2}}\n' >"$SF"
check "nulls and an off flag: is-away not away" "$(rc_out P is-away)" "1|"
check "nulls and an off flag: local is-active inactive" "$(rc_out ULOCAL is-active)" "1|"
reset_state
ln -s "$HOME/.claude/no-such-target.json" "$SF"
expect_unknown "dangling link"
reset_state

printf '%s\n' "$ON_STATE" >"$SF"
chmod 000 "$SF"
if [ -r "$SF" ]; then
  ok "unreadable file: skipped (this user can read a mode-000 file, e.g. root)"
else
  expect_unknown "unreadable file (unattended mode is on inside it)"
fi
chmod 600 "$SF"

# A non-searchable HOME hides the state file: that is not "absent".
reset_state
chmod 000 "$HOME"
if [ -x "$HOME" ]; then
  ok "non-searchable HOME: skipped (this user can search a mode-000 directory, e.g. root)"
else
  check "non-searchable HOME: presence.sh is-away" "$(rc_out P is-away)" "21|"
  check "non-searchable HOME: unattended.sh is-active" "$(rc_out U is-active)" "21|"
  check "non-searchable HOME: local is-active" "$(rc_out ULOCAL is-active)" "21|"
fi
chmod 700 "$HOME"
check "searchable HOME, no .claude dir: still inactive" "$(mv "$HOME/.claude" "$HOME/.claude.off"; rc_out U is-active; mv "$HOME/.claude.off" "$HOME/.claude")" "1|"

# A jq that prints a plausible answer and then fails: the status must decide, not the text.
mkdir -p "$TMP/shim"
cat >"$TMP/shim/jq" <<SHIM
#!/usr/bin/env bash
case "\$*" in *strict_away*) "$REAL_JQ" "\$@"; exit 3 ;; esac
exec "$REAL_JQ" "\$@"
SHIM
chmod +x "$TMP/shim/jq"
printf '{}\n' >"$SF"
check "jq prints false then fails: is-away unknown" "$(PATH="$TMP/shim:$PATH" rc_out P is-away)" "21|"
check "jq prints false then fails: local is-active unknown" "$(PATH="$TMP/shim:$PATH" rc_out ULOCAL is-active)" "21|"

# ============================================================================
printf '== 3. a missing decision library is unknown, even with a valid unattended-on state\n'
mkdir -p "$TMP/nolib"
cp "$PRESENCE" "$UNATT" "$TMP/nolib/"
printf '%s\n' "$ON_STATE" >"$SF"
check "no library: presence.sh is-away" "$(cd "$REPO_A" && rc_out "$TMP/nolib/presence.sh" is-away)" "21|"
check "no library: unattended.sh is-active (via presence.sh)" "$(cd "$REPO_A" && rc_out "$TMP/nolib/unattended.sh" is-active)" "21|"
check "no library: unattended.sh is-active (local decision)" \
  "$(cd "$REPO_A" && UNATTENDED_PRESENCE_SH="$TMP/no-such-presence.sh" rc_out "$TMP/nolib/unattended.sh" is-active)" "21|"

# ============================================================================
printf '== 4. status never prints inactive for an unknown state\n'
printf 'not json\n' >"$SF"
check "status: unknown, exit 21" "$(rc_out U status)" "21|unknown (the away state could not be read: open no menu)"

# ============================================================================
printf '== 5. presence.sh ask does not grant the dialog\n'
check "ask: cannot verify (20), no token" "$(rc_out P ask)" "20|"

# ============================================================================
printf '== 6. the menu guard denies on unknown and records nothing\n'
ask_payload() {
  jq -cn --arg cwd "$REPO_A" '{session_id: "s-1", cwd: $cwd, hook_event_name: "PreToolUse",
    tool_name: "AskUserQuestion",
    tool_input: {questions: [{question: "Merge now?", header: "Merge",
      options: [{label: "Yes (Recommended)", description: "x"}], multiSelect: false}]}}'
}
session_payload() {
  jq -cn --arg cwd "$REPO_A" '{session_id: "s-1", cwd: $cwd, hook_event_name: "PreToolUse",
    tool_name: "mcp__ccd_session__start_session", tool_input: {title: "x"}}'
}
OUT=$(ask_payload | "$GUARD"); GRC=$?
check "guard exits 0" "$GRC" 0
check "AskUserQuestion is denied" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision')" deny
has "and the reason says the away state is unknown" \
  "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason')" "AWAY STATE UNKNOWN"
OUT=$(session_payload | "$GUARD")
check "start_session is denied" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision')" deny
check "no question was recorded" "$(ls "$HOME/.claude/unattended" 2>/dev/null | wc -l | tr -d ' ')" 0
# The jq-free fallback deny is valid JSON on its own.
FALLBACK=$(sed -n "s/^    unknown_reason='\(.*\)'$/\1/p" "$GUARD")
[ -n "$FALLBACK" ] && ok "the fixed reason text is found" || bad "the fixed reason text is not found"
case "$FALLBACK" in *'"'*|*'\'*) bad "the fixed reason holds a quote or backslash (the jq-free deny would be invalid JSON)" ;;
  *) ok "the fixed reason needs no JSON escaping" ;; esac
AWAY_NOJQ=$(sed -n "s/^    away_nojq_reason='\(.*\)'$/\1/p" "$GUARD")
case "$AWAY_NOJQ" in ''|*'"'*|*'\'*) bad "the away-without-jq reason is missing or needs JSON escaping" ;;
  *) ok "the away-without-jq reason needs no JSON escaping" ;; esac

# Away, but the hook itself finds no jq (unattended.sh may still find one): the menu is denied anyway.
# A copy of the guard with its jq fallbacks pointed nowhere, a PATH without jq, and an is-active stub.
NOJQ="$TMP/nojq"; mkdir -p "$NOJQ/hooks" "$NOJQ/bin"
sed -e 's#/opt/homebrew/bin/jq#/nonexistent/jq#g; s#/usr/local/bin/jq#/nonexistent/jq#g; s#/usr/bin/jq#/nonexistent/jq#g' \
  "$GUARD" >"$NOJQ/hooks/guard.sh"
chmod +x "$NOJQ/hooks/guard.sh"
for t in cat dirname; do ln -s "$(command -v "$t")" "$NOJQ/bin/$t"; done
printf '#!/bin/sh\nexit "$STUB_RC"\n' >"$NOJQ/is-active-stub.sh"; chmod +x "$NOJQ/is-active-stub.sh"
nojq_guard() { # RC — the guard's stdout with is-active answering RC and no jq anywhere
  ask_payload | STUB_RC="$1" UNATTENDED_SH="$NOJQ/is-active-stub.sh" PRESENCE_SH="$TMP/no-such-presence.sh" \
    PATH="$NOJQ/bin" "$BASH" "$NOJQ/hooks/guard.sh"
}
OUT=$(nojq_guard 0)
check "no jq, away: AskUserQuestion is denied" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision')" deny
has "and the reason says away, nothing recorded" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason')" "jq was not found, so nothing was recorded"
OUT=$(nojq_guard 21)
check "no jq, unknown: denied" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision')" deny
check "no jq, attended: the menu goes through" "$(nojq_guard 1)" ""

# A readable attended state still lets the menu through (control).
printf '{}\n' >"$SF"
check "attended control: guard prints nothing" "$(ask_payload | "$GUARD")" ""

printf '\naway-state-unknown.test.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
