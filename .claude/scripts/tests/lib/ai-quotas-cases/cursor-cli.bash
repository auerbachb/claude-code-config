#!/usr/bin/env bash
# Source-only quota fixture group: cursor-cli. Run ai-quotas.test.sh.
# shellcheck source=../ai-quotas-fixtures.bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ai-quotas-fixtures.bash"

# The CLI source borrows a synthetic JWT from the fake Keychain or an
# owner-only auth.json. The real CLI store is never touched.

CLI_TOKEN="$(b64url '{"alg":"none","typ":"JWT"}').$(b64url '{"sub":"cli-fixture"}').CLISIG"
CLI_REFRESH="REFRESH-SENTINEL-NOT-A-TOKEN"
CLI_LABEL="cursor-cli@example.com"

# Hide host Agent installations without losing tools used by shims (for
# example, python3 can need pyenv). Keep PATH order and the fakes in BIN.
# Only directories containing a Cursor executable need a filtered counterpart.
cursor_path=$(python3 - "$BIN" "$TMP" <<'PYTHON'
import os
from pathlib import Path
import shlex
import sys

fixture_bin, scratch = map(Path, sys.argv[1:])
names = {"agent", "cursor-agent"}
paths = [str(fixture_bin)]
for index, entry in enumerate(os.get_exec_path()):
    directory = Path(entry or ".").absolute()
    if directory == fixture_bin:
        continue
    if any(os.access(directory / name, os.X_OK) for name in names):
        filtered = scratch / ("cursor-path-" + str(index))
        filtered.mkdir()
        for tool in directory.iterdir():
            if tool.name in names or not tool.is_file() or not os.access(tool, os.X_OK):
                continue
            # Invoke the original path so launchers that locate adjacent files
            # relative to their own executable still see their installation.
            wrapper = filtered / tool.name
            wrapper.write_text('#!/bin/sh\nexec ' + shlex.quote(str(tool)) + ' "$@"\n')
            wrapper.chmod(0o700)
        directory = filtered
    paths.append(str(directory))
print(os.pathsep.join(paths))
PYTHON
) || exit 1
export PATH="$cursor_path"

# The signed-out cases below are about a machine that HAS the Agent CLI. A stub keeps
# them independent of whether the host does.
printf '#!/bin/sh\nexit 0\n' > "$BIN/agent"
chmod +x "$BIN/agent"

seed_cli_only() { # sources restricted to cli, so a failure is the final row
  reset_state
  write_config "$(account_json cursor "$CLI_LABEL" "$CUR" | jq '.sources=["cli"]')"
  CURSOR_DB_UNDER_TEST="$CURSOR_DB_SIGNED_OUT"
}

seed_cli_keychain() {
  printf '%s\t%s\t%s\n' "cursor-access-token" "cursor-user" "$CLI_TOKEN" >> "$STUB_KEYCHAIN_DB"
}

assert_no_cli_leak() { # <label>
  local blob
  blob="$(printf '%s\n%s\n' "$OUT" "$ERR"; cat "$STUB_CURL_LOG" "$CASE_HOME/.claude/ai-quotas-history.jsonl" "$CASE_HOME/.claude/ai-quotas-history.outcomes.jsonl" 2>/dev/null || true)"
  if grep -F -q -- "$CLI_TOKEN" <<<"$blob"; then
    bad "$1 (the synthetic CLI token reached an output or a store)"
  else
    ok "$1"
  fi
  if grep -F -q -- "$CLI_REFRESH" <<<"$blob$STUB_CURL_STDIN"; then
    bad "$1 refresh token was read"
  else
    ok "$1 leaves the refresh token unread"
  fi
}

assert_bearer_on_stdin() {
  if grep -F -q -- "Authorization: Bearer ${CLI_TOKEN}" "$STUB_CURL_STDIN" \
      && grep -F -q -- "Connect-Protocol-Version: 1" "$STUB_CURL_STDIN"; then
    ok "the bearer header and connect version were sent on stdin"
  else
    bad "the bearer header was not sent on stdin"
  fi
  if grep -F -q -- "Authorization:" "$STUB_CURL_LOG" || grep -F -q -- "Bearer" "$STUB_CURL_LOG"; then
    bad "the bearer header reached curl argv"
  else
    ok "the bearer header stayed off curl argv"
  fi
}

# --- usable Keychain read ----------------------------------------------------

seed_cli_only
seed_cli_keychain
run --json
check_eq "$RC" "0" "a signed-in CLI reads cleanly"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models status)" "ok" "cursor-models reads ok from cli"
check_eq "$(cursor_field "$CLI_LABEL" other-models status)" "ok" "other-models reads ok from cli"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models used_pct)" "53" "autoPercentUsed is rounded once"
check_eq "$(cursor_field "$CLI_LABEL" other-models used_pct)" "100" "apiPercentUsed drives the other pool"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models plan_used_usd)" "2092.43" "totalSpend is cents"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models plan_included_usd)" "400" "the plan limit is cents"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models resets_at_epoch)" "1790611774" "billingCycleEnd is milliseconds"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models window_start_epoch)" "1787933374" "billingCycleStart is the window start"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models plan)" "Ultra" "GetPlanInfo supplies the plan name"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models source)" "cli" "the row names the cli source"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models reported_email)" "$CLI_LABEL" "identity is the configured label"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models login_hint)" "null" "a successful cli read has no login hint"
check_eq "$(grep -c 'api2.cursor.sh' "$STUB_CURL_LOG" | tr -d ' ')" "2" "usage and plan info are the only CLI calls"
check_eq "$(grep -c 'cursor.com/api/dashboard' "$STUB_CURL_LOG" | tr -d ' ')" "0" "the IDE cookie route is not called"
assert_bearer_on_stdin
assert_no_cli_leak "a usable cli read leaks nothing"

# --- signed out: no Keychain item, no curl, exact sign-in step ---------------

seed_cli_only
run --json
check_eq "$(rows_for "$CLI_LABEL")" "needs-login" "a missing CLI login is needs-login"
check_eq "$(field_of "$CLI_LABEL" billing-cycle action)" "Run \`agent login\` in a terminal, then rerun /quotas" \
  "the action is the exact agent login step"
check_eq "$(field_of "$CLI_LABEL" billing-cycle source)" "cli" "the signed-out row names cli"
check_eq "$(jq -r 'select(.source == "cli") | .error_class' "$CASE_HOME/.claude/ai-quotas-history.outcomes.jsonl")" "cli_not_signed_in" \
  "the signed-out class is fixed"
check_eq "$(wc -c < "$STUB_CURL_LOG" | tr -d ' ')" "0" "a missing login makes no curl call"
assert_no_cli_leak "a signed-out cli read leaks nothing"

# --- no Agent CLI installed, no Keychain item, no file: a standing condition --

rm -f "$BIN/agent"
seed_cli_only
run --json
check_eq "$(rows_for "$CLI_LABEL")" "needs-login" "no Agent CLI and no login is still needs-login"
check_eq "$(jq -r 'select(.source == "cli") | .error_class' "$CASE_HOME/.claude/ai-quotas-history.outcomes.jsonl")" "cli_not_installed"     "a machine without the Agent CLI records the standing class"
for _ in 1 2 3; do run --json; done
check_eq "$(printf '%s' "$DOC" | jq -r '[.recommendations[]? | select(.source == "cli")] | length')" "0"     "a standing not-installed condition never becomes a source-failed recommendation"
printf '#!/bin/sh\nexit 0\n' > "$BIN/agent"
chmod +x "$BIN/agent"

# --- 401 skips enrichment ----------------------------------------------------

seed_cli_only
seed_cli_keychain
echo "unauth" > "$STUB_CURSOR_CLI_MODE"
run --json
check_eq "$(rows_for "$CLI_LABEL")" "needs-login" "HTTP 401 from the CLI endpoint is needs-login"
check_eq "$(grep -c 'GetCurrentPeriodUsage' "$STUB_CURL_LOG" | tr -d ' ')" "1" "the usage RPC was called"
check_eq "$(grep -c 'GetPlanInfo' "$STUB_CURL_LOG" | tr -d ' ')" "0" "enrichment is skipped after a rejected login"
assert_bearer_on_stdin
assert_no_cli_leak "a rejected cli login leaks nothing"

# --- malformed token and malformed 200 ---------------------------------------

seed_cli_only
printf '%s\t%s\t%s\n' "cursor-access-token" "cursor-user" "not-a-jwt" >> "$STUB_KEYCHAIN_DB"
run --json
check_eq "$(rows_for "$CLI_LABEL")" "unreadable" "a malformed CLI token is unreadable"
check_eq "$(jq -r 'select(.source == "cli") | .error_class' "$CASE_HOME/.claude/ai-quotas-history.outcomes.jsonl")" "cli_token_malformed" \
  "the malformed-token class is fixed"
check_eq "$(wc -c < "$STUB_CURL_LOG" | tr -d ' ')" "0" "a malformed token is not sent"
check_eq "$(field_of "$CLI_LABEL" billing-cycle used_pct)" "null" "no figure is invented for a malformed token"

seed_cli_only
seed_cli_keychain
echo "shape" > "$STUB_CURSOR_CLI_MODE"
run --json
check_eq "$(rows_for "$CLI_LABEL")" "unreadable" "HTTP 200 with no pools is unreadable"
check_eq "$(field_of "$CLI_LABEL" billing-cycle used_pct)" "null" "no figure is invented for a shapeless body"

# --- store timeout and a failed plan lookup ----------------------------------

seed_cli_only
seed_cli_keychain
export STUB_SECURITY_HANG="cursor-access-token"
export AI_QUOTAS_CURSOR_CLI_STORE_TIMEOUT=1
run --json
unset STUB_SECURITY_HANG AI_QUOTAS_CURSOR_CLI_STORE_TIMEOUT
check_eq "$(rows_for "$CLI_LABEL")" "unreachable" "a Keychain read that does not answer is unreachable"
check_eq "$(jq -r 'select(.source == "cli") | .error_class' "$CASE_HOME/.claude/ai-quotas-history.outcomes.jsonl")" "cli_store_timeout" \
  "the timeout class is fixed"
check_eq "$(wc -c < "$STUB_CURL_LOG" | tr -d ' ')" "0" "a timed-out store read makes no curl call"

seed_cli_only
seed_cli_keychain
echo "plan500" > "$STUB_CURSOR_CLI_MODE"
run --json
check_eq "$(cursor_field "$CLI_LABEL" cursor-models status)" "ok" "a failed GetPlanInfo keeps the usage figures"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models used_pct)" "53" "the pool percentage survives the failed enrichment"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models plan)" "null" "the plan name is absent when enrichment fails"

# --- file store --------------------------------------------------------------

seed_cli_only
CLI_AUTH="$TMP/cursor-cli-auth.json"
jq -n --arg t "$CLI_TOKEN" --arg r "$CLI_REFRESH" '{accessToken:$t, refreshToken:$r}' > "$CLI_AUTH"
chmod 600 "$CLI_AUTH"
export AI_QUOTAS_CURSOR_CLI_AUTH_FILE="$CLI_AUTH"
run --json
unset AI_QUOTAS_CURSOR_CLI_AUTH_FILE
check_eq "$(cursor_field "$CLI_LABEL" cursor-models source)" "cli" "an owner-only auth.json supplies the cli source"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models used_pct)" "53" "the file store reads the same percentages"
assert_bearer_on_stdin
assert_no_cli_leak "the file store leaks nothing"

seed_cli_only
chmod 644 "$CLI_AUTH"
export AI_QUOTAS_CURSOR_CLI_AUTH_FILE="$CLI_AUTH"
run --json
unset AI_QUOTAS_CURSOR_CLI_AUTH_FILE
check_eq "$(rows_for "$CLI_LABEL")" "unreadable" "a group-readable auth.json is not read"
check_eq "$(jq -r 'select(.source == "cli") | .error_class' "$CASE_HOME/.claude/ai-quotas-history.outcomes.jsonl")" "cli_store_unavailable" \
  "a loose auth file uses the store-unavailable class"
check_eq "$(wc -c < "$STUB_CURL_LOG" | tr -d ' ')" "0" "a loose auth file makes no curl call"
chmod 600 "$CLI_AUTH"

seed_cli_only
mkdir -p "$CASE_HOME/.cursor" "$CASE_HOME/.config/cursor"
jq -n --arg t "$CLI_TOKEN" --arg r "$CLI_REFRESH" '{accessToken:$t, refreshToken:$r}' > "$CASE_HOME/.cursor/auth.json"
cp "$CASE_HOME/.cursor/auth.json" "$CASE_HOME/.config/cursor/auth.json"
chmod 644 "$CASE_HOME/.cursor/auth.json"
chmod 600 "$CASE_HOME/.config/cursor/auth.json"
run --json
check_eq "$(cursor_field "$CLI_LABEL" cursor-models source)" "cli" "a loose first auth file falls through to the owner-only second file"
assert_bearer_on_stdin
rm -rf "$CASE_HOME/.cursor" "$CASE_HOME/.config/cursor"

seed_cli_only
ln -s "$CLI_AUTH" "$TMP/cursor-cli-auth-link.json"
export AI_QUOTAS_CURSOR_CLI_AUTH_FILE="$TMP/cursor-cli-auth-link.json"
run --json
unset AI_QUOTAS_CURSOR_CLI_AUTH_FILE
check_eq "$(rows_for "$CLI_LABEL")" "needs-login" "a symlinked auth file is not followed"
check_eq "$(wc -c < "$STUB_CURL_LOG" | tr -d ' ')" "0" "a symlinked auth file makes no curl call"
assert_no_cli_leak "a symlinked auth file leaks nothing"

# --- fallback hints and a scheduled cli read ---------------------------------

reset_state
write_config "$(account_json cursor "$CLI_LABEL" "$CUR")"
run --json
check_eq "$(cursor_field "$CLI_LABEL" cursor-models source)" "ide-token" "cli signed out falls through to the IDE token"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models login_hint)" "Run \`agent login\` in a terminal, then rerun /quotas" \
  "the IDE rows keep the CLI sign-in hint"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models status)" "ok" "the IDE figures are unchanged"
check_eq "$(grep -c 'api2.cursor.sh' "$STUB_CURL_LOG" | tr -d ' ')" "0" "a signed-out CLI does not call api2 before the IDE"

reset_state
write_config "$(account_json cursor "$CLI_LABEL" "$CUR")"
CURSOR_DB_UNDER_TEST="$TMP/cursor-cli-encrypted.vscdb"
build_cursor_db "$CURSOR_DB_UNDER_TEST" 'cursor-safe-storage:v1:CLI_CIPHER'
run --json
check_eq "$(field_of "$CLI_LABEL" billing-cycle status)" "unreadable" "an encrypted IDE token stays unreadable after a signed-out CLI"
check_eq "$(field_of "$CLI_LABEL" billing-cycle source)" "ide-token" "the final row is still the IDE token"
check_eq "$(field_of "$CLI_LABEL" billing-cycle login_hint)" "Run \`agent login\` in a terminal, then rerun /quotas" \
  "the sign-in hint survives when the browser source is skipped"
check_eq "$(printf '%s' "$OUT" | grep -c -E 'FIXTURE|CLI_CIPHER' || true)" "0" "the ciphertext does not reach the report"

seed_cli_only
seed_cli_keychain
run --quiet --json
check_eq "$(cursor_field "$CLI_LABEL" cursor-models source)" "cli" "a scheduled run reads the CLI source"
check_eq "$(grep -c 'cursor.com' "$STUB_CURL_LOG" | tr -d ' ')" "0" "a scheduled CLI read does not open a browser or the cookie route"
assert_bearer_on_stdin
assert_no_cli_leak "a scheduled cli read leaks nothing"

# --- alias, and an explicit source list that omits cli -----------------------

seed_cli_only
rm -f "$BIN/agent"
printf '#!/bin/sh\nexit 0\n' > "$BIN/cursor-agent"
chmod +x "$BIN/cursor-agent"
run --json
rm -f "$BIN/cursor-agent"
printf '#!/bin/sh\nexit 0\n' > "$BIN/agent"
chmod +x "$BIN/agent"
check_eq "$(field_of "$CLI_LABEL" billing-cycle action)" "Run \`cursor-agent login\` in a terminal, then rerun /quotas" \
  "only the alias on PATH changes the sign-in step"

reset_state
write_config "$(account_json cursor "$CLI_LABEL" "$CUR" | jq '.sources=["ide-token","browser"]')"
: > "$STUB_SECURITY_LOG"
run --json
check_eq "$(cursor_field "$CLI_LABEL" cursor-models source)" "ide-token" "an explicit source list keeps its order"
check_eq "$(grep -c 'cursor-access-token' "$STUB_SECURITY_LOG" || true)" "0" "cli is not probed when the account did not select it"
check_eq "$(cursor_field "$CLI_LABEL" cursor-models login_hint)" "null" "no earlier CLI attempt means no hint"
