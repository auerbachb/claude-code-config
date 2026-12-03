#!/usr/bin/env bash
# catalog: tests — Verifies the Antigravity /usage parser, observation capture, the Google-backend source (against a loopback stub), the `antigravity` provider rows in /quotas and its /quotas-setup registration against a recorded sample and the visible-terminal fallback (Issues #2407, #2465, #2466, #2467)
set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PARSER="$SCRIPTS/lib/quotas-antigravity.py"
SAMPLE="$SCRIPTS/tests/fixtures/antigravity-usage-panel.txt"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

export HOME="$T/home"
# Hermetic: no case below opens a terminal unless it turns this back on (Issue #2466).
# Drop inherited quota overrides. A caller's stale threshold, refresh bound, source,
# or helper path changes row text or writes a warning onto stderr.
unset AI_QUOTAS_ANTIGRAVITY_STALE_SECONDS AI_QUOTAS_ANTIGRAVITY_REFRESH_SECONDS \
  AI_QUOTAS_CHEAPEST_BIN AI_QUOTAS_FORECAST_BIN AI_QUOTAS_LAST_KNOWN_BIN \
  AI_QUOTAS_SOURCE AI_QUOTAS_HTTP_TIMEOUT AI_QUOTAS_CODEX_TIMEOUT \
  AI_QUOTAS_PLATFORM AI_QUOTAS_TERMINAL_DEVICE AI_QUOTAS_NOTIFY_BIN \
  AI_QUOTAS_BROWSER_CLI AI_QUOTAS_CLAUDE_BIN AI_QUOTAS_CODEX_BIN \
  AI_QUOTAS_CURL_BIN AI_QUOTAS_SQLITE3_BIN AI_QUOTAS_CURSOR_STATE_DB \
  AI_QUOTAS_SECURITY_BIN AI_QUOTAS_ANTHROPIC_URL AI_QUOTAS_CHATGPT_URL \
  AI_QUOTAS_CHECK_INSTALL AI_QUOTAS_PROFILE_ROOT AI_QUOTAS_NOW
export AI_QUOTAS_TERMINAL=off
mkdir -p "$HOME"
CAP=1794389000
NOW=1794390000
# Fixed before the first capture, so a live sample cannot become the saved clock.
export AI_QUOTAS_NOW="$NOW"

# --- parser: the recorded sample -------------------------------------------------
parsed="$(python3 -I "$PARSER" parse "$SAMPLE" "$CAP")"
jq -e '.status == "ok" and .account == "<email>" and (.groups | length) == 3' <<<"$parsed" >/dev/null || fail "sample parses to three groups and an account"
jq -e '[.groups[] | .slug] == ["gemini","claude-gpt","gemini-4-argon"]' <<<"$parsed" >/dev/null || fail "group slugs"
jq -e '.groups[0].windows[0] | .name == "7-day" and .used_pct == 28.3 and .remaining_pct == 71.7 and .resets_at_epoch == '"$((CAP + 153*3600 + 32*60))"' and .full == false' <<<"$parsed" >/dev/null || fail "weekly window converts remaining to used and reset to an epoch"
jq -e '.groups[0].windows[1] | .name == "5-hour" and .used_pct == 0 and .resets_at_epoch == null and .full == true' <<<"$parsed" >/dev/null || fail "Quota available means full with no reset"
jq -e '.groups[2].windows | length == 1 and .[0].used_pct == 75 and .[0].resets_at_epoch == '"$((CAP + 153*3600 + 28*60))"'' <<<"$parsed" >/dev/null || fail "Argon weekly-only group"
jq -e '.groups[0].models == ["Gemini 4 Hydrogen","Gemini 3.8 Flash"]' <<<"$parsed" >/dev/null || fail "models list kept"
pass "recorded sample: groups, percent used, absolute resets, full windows"

# --- parser: tolerance ------------------------------------------------------------
messy="$T/messy.txt"
{ printf '\033[1m\033[36mGEMINI MODELS\033[0m\n\n\n\n'; printf '  Weekly Limit Remaining\n'; printf '    \033[32m████░░░░\033[0m 40.00%%\n\n\n'; printf '    Refreshes in 2d 3h\n'
  printf '\nBRAND NEW GROUP\n  Hourly Limit Remaining\n    50%%\n    Refreshes in 45m\n'; } > "$messy"
m="$(python3 -I "$PARSER" parse "$messy" "$CAP")"
jq -e '.status == "ok" and (.groups | map(.slug) == ["gemini","brand-new-group"])' <<<"$m" >/dev/null || fail "ANSI, blanks and an unseen group name are tolerated and kept"
jq -e '.groups[0].windows[0].resets_at_epoch == '"$((CAP + 2*86400 + 3*3600))"' and .groups[0].windows[0].used_pct == 60' <<<"$m" >/dev/null || fail "day/hour reset and ANSI-wrapped bar"
jq -e '.groups[1].windows[0] | .name == "hourly" and .used_pct == 50 and .resets_at_epoch == '"$((CAP + 45*60))"'' <<<"$m" >/dev/null || fail "unseen window name kept"
sed -n '/^CLAUDE AND GPT/,/^GEMINI 4/p' "$SAMPLE" | sed '$d' > "$T/one.txt"
python3 -I "$PARSER" parse "$T/one.txt" "$CAP" | jq -e '.status == "ok" and (.groups | length) == 1 and .account == null' >/dev/null || fail "a missing group and a missing account line"
pass "tolerates ANSI colour, blank lines, no bars, an unknown group, a missing group"

# --- parser: unreadable, never 0% ---------------------------------------------------
for garbage in "" "Sign in required" "limit 0%"; do
  r="$(printf '%s' "$garbage" | python3 -I "$PARSER" parse - "$CAP")"
  jq -e '.status == "unreadable" and (.groups | length) == 0' <<<"$r" >/dev/null || fail "unreadable for: $garbage"
done
r="$(printf 'GEMINI MODELS\n  Weekly Limit Remaining\n    150%%\n' | python3 -I "$PARSER" parse - "$CAP")"
jq -e '.status == "unreadable"' <<<"$r" >/dev/null || fail "an out-of-range percent is refused"
r="$(printf 'GEMINI MODELS\n  Weekly Limit Remaining\n    50%%\n  Five Hour Limit Remaining\n    150%%\n' | python3 -I "$PARSER" parse - "$CAP")"
jq -e '.status == "unreadable"' <<<"$r" >/dev/null || fail "a mixed valid and out-of-range panel is unreadable"
r="$(printf 'GEMINI MODELS\n  Weekly Limit Remaining\n    50%%\n  Five Hour Limit Remaining\n    -5%%\n' | python3 -I "$PARSER" parse - "$CAP")"
jq -e '.status == "unreadable"' <<<"$r" >/dev/null || fail "a negative percent beside a valid window is unreadable"
for bad in "Refreshes in -2h" "Refreshes in 1.5h" "Refreshes in" "Refreshes in 5m 2h" "Refreshes in soon"; do
  r="$(printf 'GEMINI MODELS\n  Weekly Limit Remaining\n    50%%\n    %s\n' "$bad" | python3 -I "$PARSER" parse - "$CAP")"
  jq -e '.status == "unreadable"' <<<"$r" >/dev/null || fail "malformed countdown is unreadable: $bad"
done
r="$(printf 'GEMINI MODELS\n  Weekly Limit Remaining\n    50%%\n    Refreshes in 1d 2h 5m\n' | python3 -I "$PARSER" parse - "$CAP")"
jq -e '.status == "ok" and .groups[0].windows[0].resets_at_epoch == '"$((CAP + 86400 + 7200 + 300))"'' <<<"$r" >/dev/null || fail "a well-formed d/h/m countdown still parses"
r="$(printf 'GEMINI MODELS\n  Weekly Limit Remaining\n    50%%\n  Five Hour Limit Remaining\n    N/A%%\n' | python3 -I "$PARSER" parse - "$CAP")"
jq -e '.status == "unreadable"' <<<"$r" >/dev/null || fail "an unrecognised percent beside a valid window is unreadable"
pass "unparseable input is unreadable, never 0%"

# --- capture helper -----------------------------------------------------------------
OBS="$T/obs.json"
export AI_QUOTAS_ANTIGRAVITY_OBSERVATION="$OBS"
out="$(bash "$SCRIPTS/quotas-antigravity-capture.sh" --from-file "$SAMPLE" --captured-at "$CAP")"
grep -Fq 'saved: 5 windows in 3 groups' <<<"$out" || fail "capture from file saves"
[[ "$(stat -c %a "$OBS" 2>/dev/null || stat -f %Lp "$OBS")" == 600 ]] || fail "observation file is private (0600)"
jq -e '.schema == "antigravity-usage/1" and .captured_at_epoch == '"$CAP"'' "$OBS" >/dev/null || fail "observation carries schema and capture time"
cp "$OBS" "$T/good.json"
if printf 'nothing here' | bash "$SCRIPTS/quotas-antigravity-capture.sh" --stdin 2>"$T/err"; then fail "garbage must be refused"; fi
grep -Fq 'nothing saved' "$T/err" || fail "refusal names the outcome"
cmp "$OBS" "$T/good.json" || fail "a refused capture leaves the saved observation untouched"
cat > "$T/agy-good" <<EOF
#!/bin/sh
[ "\$1" = "-p" ] && [ "\$2" = "/usage" ] || exit 9
cat "$SAMPLE"
EOF
printf '#!/bin/sh\necho "I cannot help with that"\n' > "$T/agy-bad"
chmod +x "$T/agy-good" "$T/agy-bad"
rm -f "$OBS"
out="$(AI_QUOTAS_AGY_BIN="$T/agy-good" bash "$SCRIPTS/quotas-antigravity-capture.sh" --live)"
grep -Fq 'saved:' <<<"$out" || fail "--live saves a printed panel"
jq -e '.via == "agy-print"' "$OBS" >/dev/null || fail "--live records where the text came from"
cp "$OBS" "$T/good.json"
if AI_QUOTAS_AGY_BIN="$T/agy-bad" bash "$SCRIPTS/quotas-antigravity-capture.sh" --live 2>/dev/null; then fail "--live must refuse non-panel output"; fi
cmp "$OBS" "$T/good.json" || fail "--live leaves the saved observation untouched on refusal"
if bash "$SCRIPTS/quotas-antigravity-capture.sh" --from-file "$SAMPLE" --captured-at "$((CAP - 600))" 2>"$T/err"; then fail "an older capture must not replace a newer one"; fi
grep -Fq 'newer reading' "$T/err" || fail "older-capture refusal names the reason"
cmp "$OBS" "$T/good.json" || fail "the newer observation is kept"
if bash "$SCRIPTS/quotas-antigravity-capture.sh" --from-file "$SAMPLE" --captured-at "$((NOW + 9999))" 2>/dev/null; then fail "a future capture time is refused"; fi
jq --argjson c "$((CAP + 99999))" '.captured_at_epoch = $c' "$OBS" > "$T/future.json"
python3 -I "$PARSER" show "$T/future.json" "$CAP" | jq -e '.status == "unreadable" and (.reason | test("future"))' >/dev/null || fail "show refuses a future capture time"
helpout="$(bash "$SCRIPTS/quotas-antigravity-capture.sh" --help)"
grep -Fq 'Exit: 0 saved' <<<"$helpout" || fail "--help prints the whole header"
if grep -Eq 'set -euo|SELF_PATH' <<<"$helpout"; then fail "--help must stop at the end of the header comment"; fi
pass "capture: file, stdin refusal, --live with a fake agy, atomic and private"

# --- /quotas rows --------------------------------------------------------------------
export AI_QUOTAS_CONFIG="$T/accounts.json"
export AI_QUOTAS_HISTORY="$T/history.jsonl"
export AI_QUOTAS_LAST_KNOWN_DIR="$T/last-known"
# The backend source finds no sign-in until the Issue #2465 section below sets one up.
export AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/no-such-token"
export AI_QUOTAS_CLAUDE_VERSION=1.0.0
export AI_QUOTAS_AGY_BIN="$T/agy-good"
rm -f "$OBS"
bash "$SCRIPTS/quotas-antigravity-capture.sh" --from-file "$SAMPLE" --captured-at "$CAP" >/dev/null
printf '%s\n' '{"schema_version":"1.0","accounts":[]}' > "$AI_QUOTAS_CONFIG"
bash "$SCRIPTS/ai-quotas-setup.sh" add antigravity personal >/dev/null 2>&1 || fail "setup registers an antigravity account"
if bash "$SCRIPTS/ai-quotas-setup.sh" add antigravity second >/dev/null 2>&1; then fail "a second antigravity account must be refused"; fi
jq -e '[.accounts[] | select(.provider == "antigravity")] | length == 1' "$AI_QUOTAS_CONFIG" >/dev/null || fail "one antigravity account is held"
setup_refuses() { # <name> <setup args...>
  local name="$1" out
  shift
  if out="$(bash "$SCRIPTS/ai-quotas-setup.sh" "$@" 2>&1)"; then fail "setup $name must refuse antigravity"; fi
  # The refusal is on stderr, so the streams stay merged; bash's own load-time
  # "<file>: fork: retry: ..." warning is not the script's output and is not counted (#2524).
  [[ "$(printf '%s\n' "$out" | grep -v ': fork: retry: ' | wc -l | tr -d ' ')" == 1 ]] || { printf '%s\n' "$out" >&2; fail "setup $name refuses in one line"; }
  grep -Eiq 'antigravity' <<<"$out" || fail "setup $name refusal names antigravity"
}
list_out="$(bash "$SCRIPTS/ai-quotas-setup.sh" list 2>&1)"
grep -Fq 'agy is installed' <<<"$list_out" || { printf '%s\n' "$list_out" >&2; fail "list shows the CLI presence note"; }
[[ ! -e "$HOME/.claude/ai-quotas/profiles/personal/antigravity" ]] || fail "no profile directory is created"
setup_refuses report report personal 7-day 50 antigravity
setup_refuses relogin relogin personal antigravity
setup_refuses share-config share-config personal antigravity
setup_refuses "a repeated add" add antigravity personal
dup="$(bash "$SCRIPTS/ai-quotas-setup.sh" add antigravity personal 2>&1 || true)"
grep -Fq 'quotas-antigravity-capture.sh' <<<"$dup" || fail "a repeated add points at the capture command"
if grep -Fq relogin <<<"$dup"; then fail "a repeated add must not recommend relogin"; fi

rows="$(bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null)"
jq -e '[.rows[] | select(.provider == "antigravity")] | length == 5' <<<"$rows" >/dev/null || fail "one row per group and window"
jq -e '[.rows[] | select(.window == "gemini 7-day")] | .[0] | .status == "ok" and .used_pct == 28.3 and .group == "Gemini Models" and .source == "observation" and (.detail | test("pasted /usage text, observed 16m ago"))' <<<"$rows" >/dev/null || fail "weekly Gemini row"
jq -e '[.rows[] | select(.window == "gemini-4-argon 7-day")] | .[0] | .used_pct == 75 and .resets_at_epoch == '"$((CAP + 153*3600 + 28*60))"'' <<<"$rows" >/dev/null || fail "Argon row carries its reset"
jq -e '[.rows[] | select(.provider == "antigravity" and ((.detail // "") | test("not verified"))) ] | length == 5' <<<"$rows" >/dev/null || fail "rows say the account is not verified"
pass "/quotas rows: one per group and window, used percent, reset, source, not verified"

# FETCHED (#2406): the observation's capture time is when the figure was read, so a
# row shows that date; `now` only for a capture at or after the run began.
cap_date="$(python3 -c 'import sys,datetime,zoneinfo; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), zoneinfo.ZoneInfo("America/New_York")).strftime("%b %d"))' "$CAP")"
jq -e --arg d "$cap_date" '[.rows[] | select(.provider == "antigravity")] | all(.fetched == "saved" and .fetched_display == $d and .fetched_at_epoch == '"$CAP"')' <<<"$rows" >/dev/null || fail "figures read from a saved observation show its capture date, not now"
live_now="$(AI_QUOTAS_NOW="$CAP" bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null)"
jq -e '[.rows[] | select(.provider == "antigravity")] | all(.fetched == "live" and .fetched_display == "now")' <<<"$live_now" >/dev/null || fail "an observation captured at the start of the run is now"
pass "FETCHED on Antigravity rows: capture date, now only when captured during the run"

# Daily and monthly windows have known lengths too, so their rows are placed in the window.
cp "$OBS" "$T/obs-keep"
span_txt="$T/span-usage.txt"
printf 'GEMINI MODELS\n  Daily Limit Remaining\n    50%%\n    Refreshes in 10h\n  Monthly Limit Remaining\n    80%%\n    Refreshes in 10d\n' > "$span_txt"
rm -f "$OBS"
bash "$SCRIPTS/quotas-antigravity-capture.sh" --from-file "$span_txt" --captured-at "$CAP" >/dev/null
span_rows="$(bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null)"
jq -e '[.rows[] | select(.window == "gemini 1-day")] | .[0] | .window_start_epoch == (.resets_at_epoch - 86400)' <<<"$span_rows" >/dev/null || { printf '%s\n' "$span_rows" | jq -c '.rows[] | select(.provider == "antigravity")' >&2; fail "a daily window is placed from its 1-day length"; }
jq -e '[.rows[] | select(.window == "gemini 30-day")] | .[0] | .window_start_epoch == (.resets_at_epoch - 2592000)' <<<"$span_rows" >/dev/null || fail "a monthly window is placed from its 30-day length"
cp "$T/obs-keep" "$OBS"
pass "daily and monthly Antigravity windows carry a start for the forecast"

# Stale: shown with its age and the last known figure, not as a live one.
stale="$(AI_QUOTAS_NOW=$((CAP + 4*3600)) bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null)"
jq -e '[.rows[] | select(.provider == "antigravity")] | all(.status == "unreadable" and .used_pct == null and (.detail | test("stale: captured 4h 0m ago.*account not verified")) )' <<<"$stale" >/dev/null || fail "stale rows carry age and no live figure"
jq -e '[.rows[] | select(.window == "gemini 7-day")] | .[0].last_known_used_pct == 28.3' <<<"$stale" >/dev/null || fail "stale rows keep the last known figure"
# A reset that passed after the capture also makes that window stale.
expired="$(AI_QUOTAS_NOW=$((CAP + 154*3600)) AI_QUOTAS_ANTIGRAVITY_STALE_SECONDS=99999999 bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null)"
jq -e '([.rows[] | select(.window == "gemini 7-day")] | .[0].status == "unreadable") and ([.rows[] | select(.window == "claude-gpt 5-hour")] | .[0].status == "ok")' <<<"$expired" >/dev/null || fail "only the window whose reset passed goes stale"
jq -e --arg d "$cap_date" '[.rows[] | select(.provider == "antigravity")] | all(.fetched == "saved" and .fetched_display == $d)' <<<"$stale" >/dev/null || fail "stale rows show the capture date of their last-known figure"
pass "stale observations show age and last known; no figure invented"

# Missing observation: a clear unreadable row.
rm -f "$OBS"
none="$(bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null)"
jq -e '[.rows[] | select(.provider == "antigravity")] | length == 1 and .[0].status == "unreadable" and .[0].used_pct == null and (.[0].detail | test("no Antigravity reading yet"))' <<<"$none" >/dev/null || fail "no observation -> one unreadable row naming what is missing"
jq -e '[.rows[] | select(.provider == "antigravity")] | all(has("fetched_at") and .fetched == null and .fetched_display == null and .fetched_at == null)' <<<"$none" >/dev/null || fail "no figure: the new fields are present and null, never now"
printf 'not json' > "$OBS"
bad="$(bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null)"
jq -e '[.rows[] | select(.provider == "antigravity")] | .[0].status == "unreadable" and .[0].used_pct == null' <<<"$bad" >/dev/null || fail "a corrupt observation is unreadable, not 0%"
pass "missing or corrupt observation gives an unreadable row"

# --- backend source (Issue #2465) -----------------------------------------------------
FIX="$SCRIPTS/tests/fixtures"
bparsed="$(python3 -I "$PARSER" parse-backend "$FIX/antigravity-backend-summary.json" "$NOW")"
jq -e '.status == "ok" and (.groups | map(.slug)) == ["gemini","claude-gpt","gemini-4-argon"]' <<<"$bparsed" >/dev/null || fail "backend fixture parses to the same three groups"
jq -e '.groups[0].windows[0] | .name == "7-day" and .used_pct == 28.3 and .remaining_pct == 71.7 and .resets_at_epoch == 1795624826 and .full == false' <<<"$bparsed" >/dev/null || fail "backend weekly bucket: percent used and reset epoch"
jq -e '.groups[0].windows[1] | .name == "5-hour" and .used_pct == 0 and .resets_at_epoch == null and .full == true' <<<"$bparsed" >/dev/null || fail "backend bucket with no reset is full"
jq -e '.groups[0].models == ["Gemini 4 Hydrogen","Gemini 3.8 Flash"] and .groups[2].models == [] and .groups[2].windows[0].used_pct == 75' <<<"$bparsed" >/dev/null || fail "backend models list and the top-tier group"
for bad in '[]' '{"groups":"x"}' '{"groups":[]}' '{"groups":[{"buckets":[{"remainingFraction":1.5}]}]}' '{"groups":[{"buckets":[{"remainingFraction":"0.5"}]}]}' '{"groups":[{"buckets":[{"remainingFraction":true}]}]}' '{"groups":[{"buckets":[{"remainingFraction":0.5,"resetTime":"soon"}]}]}'; do
  printf '%s' "$bad" | python3 -I "$PARSER" parse-backend - "$NOW" | jq -e '.status == "unreadable" and (.groups | length) == 0' >/dev/null || fail "backend shape refused: $bad"
done
python3 -I "$PARSER" parse-backend "$FIX/antigravity-backend-bad-shape.json" "$NOW" | jq -e '.status == "unreadable" and (.reason | test("remainingFraction"))' >/dev/null || fail "a bucket with no remainingFraction is unreadable, never 0%"
pass "backend response: same rows as the panel parser, odd shapes unreadable"

SRV="$T/srv"
mkdir -p "$SRV"
SENT="TESTTOKEN-sentinel-4f9a7c21"
printf '%s' "$SENT" > "$SRV/token"
cp "$FIX/antigravity-backend-summary.json" "$SRV/good.json"
cp "$FIX/antigravity-backend-bad-shape.json" "$SRV/bad.json"
echo ok > "$SRV/mode"
python3 -I "$SCRIPTS/tests/lib/antigravity-backend-stub.py" "$SRV" &
STUB_PID=$!
trap 'kill "$STUB_PID" 2>/dev/null || true; rm -rf "$T"' EXIT
for _ in $(seq 1 50); do [[ -s "$SRV/port" ]] && break; sleep 0.1; done
[[ -s "$SRV/port" ]] || fail "stub backend did not start"
export AI_QUOTAS_ANTIGRAVITY_BACKEND_URL="http://127.0.0.1:$(cat "$SRV/port")/v1internal"
write_token() { # <expiry>
  printf 'go-keyring-base64:%s' "$(printf '{"token":{"access_token":"%s","expiry":"%s"},"auth_method":"consumer"}' "$SENT" "$1" | base64 | tr -d '\n')" > "$T/agy-token"
}
write_token "2099-01-01T00:00:00Z"
export AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/agy-token"
# JSON assertions read stdout only. Run 44506590134 failed with "jq: parse error: Invalid
# numeric literal at line 1, column 96" on stdout+stderr. 95 characters is the runner path
# of a sourced lib/ai-quotas-{report,layout,claude,cursor}.sh, and bash prefixes its own
# load-time "fork: retry: Resource temporarily unavailable" warning with the path of the
# sourced file that forked (#2524). Callers add QUOTAS_ERR to ALL_OUT so
# the token check still covers stderr; QUOTAS_RC and QUOTAS_ERR stay set for the failure dump.
run_quotas_json() {
  local out err rc
  out="$T/quotas-stdout.txt"
  err="$T/quotas-stderr.txt"
  rc=0
  bash "$SCRIPTS/ai-quotas.sh" --json >"$out" 2>"$err" || rc=$?
  # Callers capture stdout in a subshell, so the status lives in files.
  printf '%s\n' "$rc" >"$T/quotas-rc.txt"
  cat "$out"
}
load_quotas_status() {
  QUOTAS_RC="$(cat "$T/quotas-rc.txt" 2>/dev/null || echo 0)"
  QUOTAS_ERR="$(cat "$T/quotas-stderr.txt" 2>/dev/null || true)"
}
redact_quotas() { printf '%s' "$1" | sed "s/${SENT}/[token]/g"; }
explain_antigravity_rows() { # <json>
  local json="$1" count window status used source age age_flag backend_flag detail
  load_quotas_status
  printf 'reader_exit=%s\n' "${QUOTAS_RC:-}" >&2
  printf 'reader_stderr:\n%s\n' "$(redact_quotas "$QUOTAS_ERR")" >&2
  if printf '%s' "$json" | jq -e . >/dev/null 2>&1; then
    printf 'json_parse=ok\n' >&2
  else
    printf 'json_parse=fail\n' >&2
  fi
  count="$(printf '%s' "$json" | jq -r '[.rows[] | select(.provider == "antigravity")] | length' 2>/dev/null || echo '?')"
  printf 'antigravity_rows=%s\n' "$count" >&2
  while IFS=$'\t' read -r window status used source age age_flag backend_flag detail; do
    [ -n "$window$status$detail" ] || continue
    printf 'row window=%s status=%s used_pct=%s source=%s observed_age_seconds=%s %s %s detail=%s\n' \
      "$window" "$status" "$used" "$source" "$age" "$age_flag" "$backend_flag" "$(redact_quotas "$detail")" >&2
  done < <(printf '%s' "$json" | jq -r '
    .rows[] | select(.provider == "antigravity")
    | [ .window // "",
        .status // "",
        (if .used_pct == null then "null" else (.used_pct | tostring) end),
        .source // "",
        (if .observed_age_seconds == null then "null" else (.observed_age_seconds | tostring) end),
        (if (.detail | type) == "string" and test("stale: captured 4h 0m ago") then "age_match" else "age_miss" end),
        (if (.detail | type) == "string" and test("Google usage read failed") then "backend_match" else "backend_miss" end),
        (.detail // "") ] | @tsv' 2>/dev/null || true)
  printf 'stub_mode=%s\n' "$(cat "$SRV/mode" 2>/dev/null || echo missing)" >&2
  printf 'seen:\n%s\n' "$(cat "$SRV/seen" 2>/dev/null || true)" >&2
}
ALL_OUT=""

rm -f "$OBS" "$SRV/seen"
b="$(run_quotas_json)"; load_quotas_status; ALL_OUT+="$b$QUOTAS_ERR"
jq -e '[.rows[] | select(.provider == "antigravity")] | length == 4' <<<"$b" >/dev/null || fail "backend: one row per group and window"
jq -e '[.rows[] | select(.window == "gemini 7-day")] | .[0] | .status == "ok" and .used_pct == 28.3 and .resets_at_epoch == 1795624826 and (.detail | test("from Google backend, observed 0m ago"))' <<<"$b" >/dev/null || fail "backend row: figure, reset and the source in the detail"
jq -e '[.rows[] | select(.window == "gemini-4-argon 7-day")] | .[0] | .used_pct == 75' <<<"$b" >/dev/null || fail "backend Argon row"
jq -e '[.rows[] | select(.provider == "antigravity")] | all(.fetched == "live")' <<<"$b" >/dev/null || fail "a backend read counts as fetched now"
jq -e '.via == "backend" and (.response.groups | length) == 3 and (has("text") | not)' "$OBS" >/dev/null || fail "the saved reading records its source (backend) and the response"
[[ "$(stat -c %a "$OBS" 2>/dev/null || stat -f %Lp "$OBS")" == 600 ]] || fail "backend observation is private (0600)"
grep -Fq "/v1internal:loadCodeAssist token_ok=True" "$SRV/seen" && grep -Fq ":retrieveUserQuotaSummary token_ok=True project=aicode-consumers" "$SRV/seen" || fail "backend: both requests carry the token and the project"
leaks="$(grep -rlF --exclude=token --exclude=agy-token "$SENT" "$T" 2>/dev/null || true)"
[[ -z "$leaks" ]] || fail "the token value appears in: $leaks"
grep -Fq "$SENT" <<<"$ALL_OUT" && fail "the token value appears in /quotas output"
if [[ -r "$HOME/.claude/ai-quotas-history.jsonl" ]] && grep -Fq "$SENT" "$HOME/.claude/ai-quotas-history.jsonl"; then fail "the token value appears in the history"; fi
pass "backend: rows, source recorded, token absent from files and output"

# A reading younger than the refresh bound is reused; an older one is fetched again.
n1="$(wc -l < "$SRV/seen" | tr -d ' ')"
AI_QUOTAS_NOW=$((NOW + 60)) bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null | jq -e '[.rows[] | select(.provider == "antigravity")] | length == 4 and all(.status == "ok")' >/dev/null || fail "a young backend reading still shows"
[[ "$(wc -l < "$SRV/seen" | tr -d ' ')" == "$n1" ]] || fail "a reading younger than the refresh bound does not call Google again"
AI_QUOTAS_NOW=$((NOW + 3600)) bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null | jq -e '[.rows[] | select(.provider == "antigravity")] | length == 4 and all(.status == "ok" and (.detail | test("from Google backend, observed 0m ago")))' >/dev/null || fail "an older reading is refreshed from the backend"
[[ "$(wc -l < "$SRV/seen" | tr -d ' ')" -gt "$n1" ]] || fail "an older reading calls Google again"
pass "backend: refreshes when missing or older than the refresh bound, not on every run"

# Failures: unreadable with the reason and the next step, never a figure, never 0%.
check_unreadable() { # <name> <reason-regex> [env assignments are exported by the caller]
  local out
  rm -f "$OBS"
  out="$(run_quotas_json)"; load_quotas_status; ALL_OUT+="$out$QUOTAS_ERR"
  jq -e --arg re "$2" '[.rows[] | select(.provider == "antigravity")] | length == 1 and .[0].status == "unreadable" and .[0].used_pct == null and (.[0].detail | test($re))' <<<"$out" >/dev/null \
    || { printf '%s\n' "$out" | jq -c '.rows[] | select(.provider == "antigravity")' >&2; fail "$1"; }
  [[ ! -e "$OBS" ]] || fail "$1: nothing is saved on a failed read"
}
echo 401 > "$SRV/mode"
check_unreadable "a rejected token is unreadable with the next step" 'Google usage read failed: Google rejected the saved agy sign-in.*run agy and sign in'
echo ok > "$SRV/mode"
write_token "2020-01-01T00:00:00Z"
: > "$SRV/seen"
check_unreadable "an expired token is unreadable with the next step" 'sign-in has expired.*run agy and sign in'
[[ ! -s "$SRV/seen" ]] || fail "an expired token is never sent"
write_token "2099-01-01T00:00:00Z"
AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/no-such-token" check_unreadable "no saved sign-in is unreadable with the next step" 'no saved agy sign-in.*run agy and sign in'
echo shape > "$SRV/mode"
check_unreadable "an unexpected response shape is unreadable" 'remainingFraction'
echo notjson > "$SRV/mode"
check_unreadable "a non-JSON response is unreadable" 'not JSON'
echo redirect > "$SRV/mode"
check_unreadable "a redirect is refused, never followed with the token" 'HTTP 302'
echo ok > "$SRV/mode"
AI_QUOTAS_ANTIGRAVITY_BACKEND_URL="http://example.com/v1internal" check_unreadable "a non-loopback backend override is refused" 'loopback'
if grep -Fq "$SENT" <<<"$ALL_OUT"; then fail "the token value appears in failure output"; fi
# A stale pasted reading behind a failed backend keeps its stale row and names the backend reason.
# 14400 seconds is 4h 0m by integer division; the minute boundary is not in play.
# The paste replaces any leftover observation so an older-write refusal cannot keep another clock.
echo 401 > "$SRV/mode"
rm -f "$OBS"
bash "$SCRIPTS/quotas-antigravity-capture.sh" --from-file "$SAMPLE" --captured-at "$CAP" >/dev/null
stale_both='[.rows[] | select(.provider == "antigravity")] | length == 5 and all(.status == "unreadable" and .used_pct == null and (.detail | test("stale: captured 4h 0m ago.*Google usage read failed")))'
st="$(AI_QUOTAS_NOW=$((CAP + 4*3600)) run_quotas_json)"
jq -e "$stale_both" <<<"$st" >/dev/null || { explain_antigravity_rows "$st"; fail "a failed backend and a stale paste show both reasons, no live figure"; }
# A warning on stderr used to be merged into the JSON and fail the same jq. The predicate is unchanged.
st="$(AI_QUOTAS_SOURCE=not-a-source AI_QUOTAS_NOW=$((CAP + 4*3600)) run_quotas_json)"
load_quotas_status
jq -e "$stale_both" <<<"$st" >/dev/null || { explain_antigravity_rows "$st"; fail "a stderr warning does not hide a stale paste"; }
grep -Fq 'not-a-source' <<<"$QUOTAS_ERR" || fail "the stderr warning was produced for the stale-paste regression"
okfb="$(AI_QUOTAS_NOW=$((CAP + 3600)) run_quotas_json)"
jq -e '[.rows[] | select(.provider == "antigravity")] | length == 5 and all(.status == "ok" and (.detail | test("pasted /usage text, observed 1h 0m ago.*Google usage read failed")))' <<<"$okfb" >/dev/null || { explain_antigravity_rows "$okfb"; fail "a usable pasted reading behind a failed backend still names the backend reason"; }
echo ok > "$SRV/mode"
# A manual capture replacing the saved reading while the backend request is in flight must not be
# shown as backend data: the rows render the figures this run fetched (CodeRabbit).
rm -f "$OBS"
bash "$SCRIPTS/quotas-antigravity-capture.sh" --from-file "$SAMPLE" --captured-at "$((NOW - 7200))" >/dev/null
cp "$OBS" "$SRV/replace.json"; printf '%s' "$OBS" > "$SRV/replace_to"; rm -f "$OBS"
echo replace > "$SRV/mode"
rp="$(run_quotas_json)"
jq -e '[.rows[] | select(.provider == "antigravity")] | length == 4 and all(.status == "ok" and (.detail | test("from Google backend, observed 0m ago")))' <<<"$rp" >/dev/null \
  || { printf '%s\n' "$rp" | jq -c '.rows[] | select(.provider == "antigravity")' >&2; fail "rows show the fetched backend figures even if the saved reading is replaced mid-request"; }
echo ok > "$SRV/mode"
pass "backend failures: unreadable with reason and next step, nothing invented or saved"

# --- sign-in status and the daily snapshot (Issue #2467) -------------------------------
EMAIL="someone@example.test"
write_signin() { # <file> <expiry> <with-refresh yes|no> [email]
  local refresh='' mail=''
  [[ "$3" != yes ]] || refresh=',"refresh_token":"REFRESH-sentinel-77"'
  [[ -z "${4:-}" ]] || mail=",\"id_token_email\":\"$4\""
  printf 'go-keyring-base64:%s' "$(printf '{"token":{"access_token":"%s","expiry":"%s"%s},"auth_method":"consumer"%s}' "$SENT" "$2" "$refresh" "$mail" | base64 | tr -d '\n')" > "$1"
}
si() { AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$1" python3 -I "$PARSER" signin "$NOW"; }
write_signin "$T/si-ok" "2099-01-01T00:00:00Z" yes "$EMAIL"
jq -e --arg e "$EMAIL" '.status == "signed_in" and .account == $e and .token == "current"' <<<"$(si "$T/si-ok")" >/dev/null || fail "signin: a current sign-in reports the account"
write_signin "$T/si-lapsed" "2020-01-01T00:00:00Z" yes "$EMAIL"
jq -e '.status == "signed_in" and .token == "expired"' <<<"$(si "$T/si-lapsed")" >/dev/null || fail "signin: a lapsed access token with a refresh token is still signed in"
write_signin "$T/si-dead" "2020-01-01T00:00:00Z" no "$EMAIL"
jq -e '.status == "signed_out" and (.reason | test("expired"))' <<<"$(si "$T/si-dead")" >/dev/null || fail "signin: a lapsed token with nothing to renew it is signed out"
jq -e '.status == "signed_out" and .account == null' <<<"$(si "$T/no-such-token")" >/dev/null || fail "signin: no saved sign-in is signed out"
printf 'garbage' > "$T/si-bad"
jq -e '.status == "unknown"' <<<"$(si "$T/si-bad")" >/dev/null || fail "signin: an unknown shape is unknown, not signed out"
write_signin "$T/si-noemail" "2099-01-01T00:00:00Z" yes "not an address"
jq -e '.status == "signed_in" and .account == null' <<<"$(si "$T/si-noemail")" >/dev/null || fail "signin: an account that is not an email is dropped"
si_out="$(si "$T/si-ok")"
if grep -Fq "$SENT" <<<"$si_out" || grep -Fq REFRESH-sentinel <<<"$si_out"; then fail "signin output carries a credential"; fi
pass "signin: state and account only, never a credential"

# list and add report the state and the account instead of only "agy CLI found".
sl="$(AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/si-ok" bash "$SCRIPTS/ai-quotas-setup.sh" list 2>&1)"
grep -Fq "signed in as $EMAIL" <<<"$sl" || { printf '%s\n' "$sl" >&2; fail "list shows signed in and the account"; }
grep -Eq 'antigravity[[:space:]]+personal[[:space:]]+-[[:space:]]+ok' <<<"$sl" || fail "list status is ok when signed in"
if grep -Fq "$SENT" <<<"$sl"; then fail "list leaks the token"; fi
# JSON is read from stdout only: a load-time stderr line (bash's "fork: retry") is not JSON (#2524).
sj="$(AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/si-ok" bash "$SCRIPTS/ai-quotas-setup.sh" list --json 2>"$T/setup-list-err.txt")"
if grep -Fq "$SENT" "$T/setup-list-err.txt"; then fail "list --json leaks the token on stderr"; fi
jq -e --arg e "$EMAIL" '.[] | select(.provider == "antigravity") | .status == "ok" and (.detail | test("signed in as " + $e))' <<<"$sj" >/dev/null || fail "list --json carries the sign-in detail"
so="$(AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/no-such-token" bash "$SCRIPTS/ai-quotas-setup.sh" list 2>&1)"
grep -Fq "signed out" <<<"$so" && grep -Fq "run agy and sign in" <<<"$so" || fail "list says signed out with the sign-in step"
grep -Eq 'antigravity[[:space:]]+personal[[:space:]]+-[[:space:]]+needs-login' <<<"$so" || fail "list status is needs-login when signed out"
su="$(AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/si-bad" bash "$SCRIPTS/ai-quotas-setup.sh" list --json 2>/dev/null)"
jq -e '.[] | select(.provider == "antigravity") | .status == "unverified"' <<<"$su" >/dev/null || fail "list --json reports an unverifiable sign-in as unverified, never ok"
sx="$(AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/si-lapsed" bash "$SCRIPTS/ai-quotas-setup.sh" list 2>&1)"
grep -Fq "renews the next time agy runs" <<<"$sx" || fail "list notes a lapsed access token renews when agy runs"
SAVE_CFG="$AI_QUOTAS_CONFIG"
for variant in in out; do
  export AI_QUOTAS_CONFIG="$T/accounts-$variant.json"
  printf '%s\n' '{"schema_version":"1.0","accounts":[]}' > "$AI_QUOTAS_CONFIG"
  if [[ "$variant" == in ]]; then tf="$T/si-ok"; else tf="$T/no-such-token"; fi
  ad="$(AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$tf" bash "$SCRIPTS/ai-quotas-setup.sh" add antigravity personal 2>&1)" || fail "add antigravity ($variant) registers"
  jq -e '[.accounts[] | select(.provider == "antigravity")] | length == 1' "$AI_QUOTAS_CONFIG" >/dev/null || fail "add ($variant): the account is registered"
  if [[ "$variant" == in ]]; then
    grep -Fq "signed in as $EMAIL" <<<"$ad" || { printf '%s\n' "$ad" >&2; fail "add shows signed in and the account"; }
  else
    grep -Fq "signed out" <<<"$ad" && grep -Fq "run agy and sign in" <<<"$ad" || { printf '%s\n' "$ad" >&2; fail "add says signed out with the sign-in step"; }
  fi
  if grep -Fq "account not verified" <<<"$ad"; then fail "add no longer says the account is not verified"; fi
  if grep -Fq "$SENT" <<<"$ad"; then fail "add leaks the token"; fi
done
export AI_QUOTAS_CONFIG="$SAVE_CFG"
if grep -q "only checks that the .agy. CLI is installed" "$SCRIPTS/ai-quotas-setup.sh" "$SCRIPTS/../skills/quotas-setup/SKILL.md"; then fail "the old 'only checks the CLI' wording is gone"; fi
pass "setup: list and add show Antigravity signed-in state and account"

# The daily snapshot reads the backend only and records history that fills the forecast.
SNAP_HIST="$T/snap-history.jsonl"
WIN_START=$((1795624826 - 604800))
snap() { # <now> -> rows JSON, run as the scheduled snapshot
  AI_QUOTAS_SOURCE=scheduled AI_QUOTAS_NOW="$1" AI_QUOTAS_HISTORY="$SNAP_HIST" bash "$SCRIPTS/ai-quotas.sh" --json 2>/dev/null
}
rm -f "$OBS" "$SNAP_HIST" "$SRV/seen"
write_token "2099-01-01T00:00:00Z"
export AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/agy-token"
echo ok > "$SRV/mode"
s1="$(snap $((WIN_START + 86400)))"
jq -e '[.rows[] | select(.provider == "antigravity" and .status == "ok")] | length == 4 and all(.source == "backend")' <<<"$s1" >/dev/null || fail "snapshot: Antigravity is read through the backend"
jq -s -e '[.[] | select(.provider == "antigravity")] | length == 4 and all(.source == "scheduled" and (.resets_at_epoch == null or .window_start_epoch != null)) and any(.window == "gemini 7-day" and .window_start_epoch == '"$WIN_START"')' "$SNAP_HIST" >/dev/null || { cat "$SNAP_HIST" >&2; fail "snapshot: one history line per window, placed in its window"; }
s2="$(snap $((WIN_START + 3*86400)))"
jq -e '[.rows[] | select(.window == "gemini 7-day")] | .[0] | .usage_start_epoch != null and .pct_per_day != null' <<<"$s2" >/dev/null \
  || { printf '%s\n' "$s2" | jq -c '.rows[] | select(.provider == "antigravity")' >&2; fail "after two readings the forecast fills START and %/DAY for an Antigravity row"; }
jq -e '[.rows[] | select(.window == "gemini 7-day")] | .[0] | (.days_left != null or .days_left_note != null)' <<<"$s2" >/dev/null || fail "the LEFT column has a value or a note"
if grep -Fq "$SENT" "$SNAP_HIST"; then fail "the token value appears in the snapshot history"; fi
pass "snapshot: Antigravity recorded via the backend; two readings fill START, %/DAY and LEFT"

# A failed backend on a scheduled run: unreadable with the reason when nothing recent is saved, and a
# saved reading shown as a fallback is never appended to the history as the snapshot.
n_before="$(grep -c antigravity "$SNAP_HIST")"
echo 401 > "$SRV/mode"
s3="$(snap $((WIN_START + 4*86400)))"
jq -e '[.rows[] | select(.provider == "antigravity")] | length >= 1 and all(.status == "unreadable" and .used_pct == null)' <<<"$s3" >/dev/null || fail "snapshot: a failed backend is unreadable when the saved reading is stale"
jq -e '[.rows[] | select(.provider == "antigravity")] | map(.detail) | join(" ") | test("Google rejected the saved agy sign-in")' <<<"$s3" >/dev/null || fail "snapshot: the unreadable row names the backend reason"
[[ "$(grep -c antigravity "$SNAP_HIST")" == "$n_before" ]] || fail "snapshot: an unreadable Antigravity read appends nothing to the history"
s4="$(snap $((WIN_START + 3*86400 + 3600)))"
jq -e '[.rows[] | select(.provider == "antigravity")] | all(.detail | test("Google rejected the saved agy sign-in"))' <<<"$s4" >/dev/null || fail "snapshot: a saved fallback reading still names the backend reason"
[[ "$(grep -c antigravity "$SNAP_HIST")" == "$n_before" ]] || fail "snapshot: a saved reading shown as a fallback is not recorded as the snapshot"
jq -e 'any(.status == "unreadable" and .error_class != "")' "${SNAP_HIST%.jsonl}.outcomes.jsonl" >/dev/null 2>&1 \
  || jq -s -e 'any(.[]; .provider == "antigravity" and .status == "logged_out")' "${SNAP_HIST%.jsonl}.outcomes.jsonl" >/dev/null \
  || fail "snapshot: the failed backend read is in the outcomes ledger with its class"
echo ok > "$SRV/mode"
pass "snapshot: a failed backend is reported with the reason; a saved fallback is never recorded"

# quota-reserve never sees Antigravity rows, even with a history that holds them.
res="$(AI_QUOTAS_HISTORY="$SNAP_HIST" AI_QUOTAS_NOW="$((WIN_START + 3*86400))" bash "$SCRIPTS/quota-reserve.sh" 2>&1 || true)"
if grep -Fqi antigravity <<<"$res"; then fail "quota-reserve output contains an Antigravity row"; fi
pass "quota-reserve: no Antigravity rows"

# The backend is the default source; setup accepts it; the pasted route stays.
list_out="$(bash "$SCRIPTS/ai-quotas-setup.sh" list 2>&1)"
grep -Fq 'sources: backend,terminal,observation' <<<"$list_out" || { printf '%s\n' "$list_out" >&2; fail "default Antigravity source order is backend,terminal,observation"; }
bash "$SCRIPTS/ai-quotas-setup.sh" sources personal observation,backend antigravity >/dev/null 2>&1 || fail "setup accepts the backend source in either order"
jq -e '.accounts[] | select(.provider == "antigravity") | .sources == ["observation","backend"]' "$AI_QUOTAS_CONFIG" >/dev/null || fail "the order is saved"
if bash "$SCRIPTS/ai-quotas-setup.sh" sources personal bogus antigravity >/dev/null 2>&1; then fail "an unknown Antigravity source is refused"; fi
bash "$SCRIPTS/ai-quotas-setup.sh" sources personal backend,observation,terminal antigravity >/dev/null 2>&1 || fail "setup accepts terminal as a source name, in any position"
jq -e '.accounts[] | select(.provider == "antigravity") | .sources == ["backend","observation","terminal"]' "$AI_QUOTAS_CONFIG" >/dev/null || fail "the order with terminal is saved"
bash "$SCRIPTS/ai-quotas-setup.sh" sources personal default antigravity >/dev/null 2>&1 || fail "setup restores the default order"
jq -e '.accounts[] | select(.provider == "antigravity") | has("sources") | not' "$AI_QUOTAS_CONFIG" >/dev/null || fail "default clears the saved order"
kill "$STUB_PID" 2>/dev/null || true; wait "$STUB_PID" 2>/dev/null || true
pass "sources: backend is the default, accepted by setup, with observation as the fallback"

# --- terminal source (Issue #2466) -----------------------------------------------------
# A stub `agy` runs on a pseudo-terminal that plays the visible tab; a driver plays the person.
AGY_TERM="$T/agy-term"
printf '#!/bin/sh\nexec python3 -I "%s/tests/lib/antigravity-agy-stub.py" "$@"\n' "$SCRIPTS" > "$AGY_TERM"
chmod +x "$AGY_TERM"
DRIVER="$SCRIPTS/tests/lib/antigravity-terminal-driver.py"
export AGY_STUB_PANEL="$SAMPLE" AGY_STUB_LOG="$T/agy-log"
tdrive() { # <none|signin> <command...>  (stub mode from AGY_STUB_MODE)
  AI_QUOTAS_AGY_BIN="$AGY_TERM" AI_QUOTAS_TERMINAL=on python3 -I "$DRIVER" "$@"
}
bash "$SCRIPTS/ai-quotas-setup.sh" sources personal default antigravity >/dev/null 2>&1
export AI_QUOTAS_ANTIGRAVITY_TOKEN_FILE="$T/no-such-token"   # the backend finds no sign-in: the fallback runs
unset AI_QUOTAS_ANTIGRAVITY_BACKEND_URL

# Signed in: agy opens in the visible tab, /usage is typed, the panel is saved with source terminal.
rm -f "$OBS" "$AGY_STUB_LOG"
r="$(AGY_STUB_MODE=ready tdrive none bash "$SCRIPTS/quotas-antigravity-capture.sh" --terminal)"
jq -e '.rc == 0 and (.stdout | test("saved: 5 windows in 3 groups"))' <<<"$r" >/dev/null || { printf '%s\n' "$r" >&2; fail "--terminal saves the panel"; }
jq -e '.tab | test("reading Antigravity usage in this terminal") and test("GEMINI MODELS")' <<<"$r" >/dev/null || fail "the person sees agy and its panel in the tab"
jq -e '.via == "terminal" and (.text | test("Weekly Limit Remaining")) and (has("response") | not)' "$OBS" >/dev/null || fail "the saved reading records source terminal and the panel text"
[[ "$(stat -c %a "$OBS" 2>/dev/null || stat -f %Lp "$OBS")" == 600 ]] || fail "terminal observation is private (0600)"
[[ "$(cat "$AGY_STUB_LOG")" == $'ARGS \nLINE /usage' ]] || { cat "$AGY_STUB_LOG" >&2; fail "agy started with no arguments and only /usage was typed"; }
jq -e 'keys | sort == ["captured_at_epoch","provider","schema","text","via"]' "$OBS" >/dev/null || fail "the saved terminal reading holds only the panel text and its metadata"
pass "terminal: interactive agy in the visible tab, /usage typed, saved as terminal"

# Through /quotas: backend fails, the terminal source fills the rows.
rm -f "$OBS" "$AGY_STUB_LOG" "$AI_QUOTAS_HISTORY"
q="$(AGY_STUB_MODE=ready tdrive none bash "$SCRIPTS/ai-quotas.sh" --json)"
rows="$(jq -r '.stdout' <<<"$q")"
# AI_QUOTAS_NOW is the whole run's clock. The terminal session takes real seconds; they must
# not be added to it, or the history ts and every countdown move with wall time (#2524).
frozen_ts="$(python3 -I -c 'import sys,datetime; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$AI_QUOTAS_NOW")"
jq -s -e --arg ts "$frozen_ts" 'length > 0 and all(.ts == $ts)' "$AI_QUOTAS_HISTORY" >/dev/null \
  || { jq -c '.ts' "$AI_QUOTAS_HISTORY" >&2 || true; fail "a terminal read keeps the frozen clock: history ts is AI_QUOTAS_NOW ($frozen_ts)"; }
jq -e '[.rows[] | select(.provider == "antigravity")] | length == 5 and all(.status == "ok" and .source == "terminal" and (.detail | test("from agy terminal /usage, observed 0m ago")))' <<<"$rows" >/dev/null \
  || { printf '%s\n' "$rows" | jq -c '.rows[] | select(.provider == "antigravity")' >&2; fail "/quotas rows come from the terminal when the backend fails"; }
jq -e '[.rows[] | select(.window == "gemini 7-day")] | .[0].used_pct == 28.3' <<<"$rows" >/dev/null || fail "terminal figure is the parsed percent used"
jq -e '.via == "terminal"' "$OBS" >/dev/null || fail "/quotas saves the terminal reading as source terminal"
pass "/quotas: a failed backend falls back to the visible terminal, rows say source terminal"

# The real path: a pseudo-terminal as stdin and controlling terminal, no device override (a person
# running /quotas in a terminal). The source loop must not take stdin away from the terminal source.
rm -f "$OBS" "$AGY_STUB_LOG"
q="$(AGY_STUB_MODE=ready tdrive tty bash "$SCRIPTS/ai-quotas.sh" --json)"
jq -e '[.stdout | fromjson | .rows[] | select(.provider == "antigravity")] | length == 5 and all(.status == "ok" and .source == "terminal")' <<<"$q" >/dev/null \
  || { printf '%s\n' "$q" | jq -c '.stdout | fromjson | .rows[] | select(.provider == "antigravity")' >&2; fail "from a real terminal /quotas reads through the terminal source"; }
pass "terminal: a person running /quotas in a terminal gets the terminal read (stdin preserved)"

# Sign-in state is the prompt on screen now: text before a clear-screen is history, and a
# "signed in" message that merely mentions authentication is not a prompt.
python3 -I - "$PARSER" <<'PYEOF' || fail "sign-in detection reads the current screen, not retained history"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("q", sys.argv[1])
q = importlib.util.module_from_spec(spec)
spec.loader.exec_module(q)
done = b"You must sign in to continue.\r\n\x1b[2J\x1b[HSigned in. Authentication successful.\r\nready >\r\n"
assert not q.SIGNIN.search(q.current_screen_text(done, 0)), "history after a clear counted as a prompt"
assert q.SIGNIN.search(q.current_screen_text(b"Welcome\r\nYou must sign in to continue.\r\n", 0)), "an active prompt was missed"
assert q.SIGNIN.search(q.current_screen_text(b"x\x1b[2Jopen accounts.google.com to sign in\r\n", 0)), "a prompt painted after a clear was missed"
PYEOF
pass "terminal: sign-in detection follows the screen, not retained history"

# Signed out: the instruction shows in the tab, the person signs in there, the read completes.
rm -f "$OBS" "$AGY_STUB_LOG"
r="$(AGY_STUB_MODE=signedout tdrive signin bash "$SCRIPTS/quotas-antigravity-capture.sh" --terminal)"
jq -e '.rc == 0 and (.stdout | test("saved: 5 windows"))' <<<"$r" >/dev/null || { printf '%s\n' "$r" >&2; fail "the read completes after the person signs in"; }
jq -e '.tab | test("sign in to Antigravity in this terminal, then wait")' <<<"$r" >/dev/null || fail "the tab shows the plain sign-in instruction"
[[ "$(cat "$AGY_STUB_LOG")" == $'ARGS \nHUMAN human-signed-in\nLINE /usage' ]] || { cat "$AGY_STUB_LOG" >&2; fail "only the person typed the sign-in; the tool typed /usage only after it"; }
pass "terminal: signed out shows the instruction, the person signs in, the read finishes"

# A panel the TUI painted twice is refused, never saved as duplicate rows.
rm -f "$OBS" "$AGY_STUB_LOG"
r="$(AGY_STUB_MODE=repaint tdrive none bash "$SCRIPTS/quotas-antigravity-capture.sh" --terminal)"
jq -e '.rc == 3 and (.stderr | test("repeats windows"))' <<<"$r" >/dev/null || { printf '%s\n' "$r" >&2; fail "a repainted panel is refused"; }
[[ ! -e "$OBS" ]] || fail "a refused repaint saves nothing"
pass "terminal: a repainted (duplicated) panel is refused, nothing saved"

# No sign-in before the timeout: unreadable with the reason and the manual paste command; /usage never typed.
rm -f "$OBS" "$AGY_STUB_LOG"
r="$(AI_QUOTAS_TERMINAL_TIMEOUT=8 AGY_STUB_MODE=nosignin tdrive none bash "$SCRIPTS/quotas-antigravity-capture.sh" --terminal)"
jq -e '.rc == 3 and (.stderr | test("no sign-in to Antigravity within 8s")) and (.stderr | test("pbpaste"))' <<<"$r" >/dev/null || { printf '%s\n' "$r" >&2; fail "a missing sign-in times out with the reason and the paste command"; }
[[ ! -e "$OBS" ]] || fail "a timed-out read saves nothing"
grep -Fq 'LINE' "$AGY_STUB_LOG" && fail "nothing is typed into a sign-in prompt"
rm -f "$AGY_STUB_LOG"
q="$(AI_QUOTAS_TERMINAL_TIMEOUT=8 AGY_STUB_MODE=nosignin tdrive none bash "$SCRIPTS/ai-quotas.sh" --json)"
jq -e '[.stdout | fromjson | .rows[] | select(.provider == "antigravity")] | length == 1 and .[0].status == "unreadable" and .[0].used_pct == null and (.[0].detail | test("terminal read failed: no sign-in to Antigravity within 8s.*pbpaste"))' <<<"$q" >/dev/null \
  || { printf '%s\n' "$q" | jq -c '.stdout | fromjson | .rows[] | select(.provider == "antigravity")' >&2; fail "/quotas row is unreadable with the timeout reason and the paste command"; }
pass "terminal: no sign-in before the timeout is unreadable with reason and manual command"
# A spinner redrawn after an output pause must not hide the sign-in prompt still on screen.
: > "$AGY_STUB_LOG"
r="$(AI_QUOTAS_TERMINAL_TIMEOUT=14 AGY_STUB_MODE=spinner tdrive none bash "$SCRIPTS/quotas-antigravity-capture.sh" --terminal)"
jq -e '.rc == 3 and (.stderr | test("no sign-in to Antigravity within 14s"))' <<<"$r" >/dev/null || { printf '%s\n' "$r" >&2; fail "a spinner after a pause keeps the sign-in prompt on screen"; }
grep -Fq 'LINE' "$AGY_STUB_LOG" && fail "/usage was typed into a sign-in prompt after a spinner redraw"
pass "terminal: a spinner after an output pause keeps the sign-in prompt"


# Unattended: no terminal opened, even with a terminal available; the reason is recorded.
rm -f "$OBS" "$AGY_STUB_LOG"
q="$(AGY_STUB_MODE=ready tdrive none bash "$SCRIPTS/ai-quotas.sh" --json --quiet)"
jq -e '.tab == ""' <<<"$q" >/dev/null || fail "an unattended run shows nothing in any terminal"
[[ ! -e "$AGY_STUB_LOG" ]] || fail "an unattended run never starts agy"
jq -e '[.stdout | fromjson | .rows[] | select(.provider == "antigravity")] | length == 1 and .[0].status == "unreadable" and (.[0].detail | test("no terminal is opened on an unattended run"))' <<<"$q" >/dev/null || fail "unattended: unreadable with the reason"
rm -f "$OBS" "$AGY_STUB_LOG"
q="$(AGY_STUB_MODE=ready tdrive none env AI_QUOTAS_TERMINAL=off bash "$SCRIPTS/ai-quotas.sh" --json)"
jq -e '.tab == ""' <<<"$q" >/dev/null || fail "AI_QUOTAS_TERMINAL=off opens nothing"
jq -e '[.stdout | fromjson | .rows[] | select(.provider == "antigravity")] | .[0].detail | test("AI_QUOTAS_TERMINAL=off") and (test("unattended") | not)' <<<"$q" >/dev/null || fail "the off switch gives its own reason, not the unattended one"
rm -f "$AGY_STUB_LOG"
q="$(AI_QUOTAS_SOURCE=scheduled AGY_STUB_MODE=ready tdrive none bash "$SCRIPTS/ai-quotas.sh" --json)"
jq -e '.tab == ""' <<<"$q" >/dev/null || fail "a scheduled snapshot shows nothing in any terminal"
[[ ! -e "$AGY_STUB_LOG" ]] || fail "a scheduled snapshot never starts agy"
jq -e '[.stdout | fromjson | .rows[] | select(.provider == "antigravity")] | length == 1 and .[0].status == "unreadable" and (.[0].detail | test("no terminal is opened on an unattended run"))' <<<"$q" >/dev/null || fail "a scheduled snapshot records unreadable with the reason"
pass "terminal: unattended runs never open a terminal and record unreadable with the reason"

# Attended but no terminal on the shell (an agent's pipe-backed shell): refuses at once, names the command.
rm -f "$OBS" "$AGY_STUB_LOG"
u="$(AI_QUOTAS_AGY_BIN="$AGY_TERM" AI_QUOTAS_TERMINAL=on bash "$SCRIPTS/ai-quotas.sh" --json </dev/null 2>/dev/null)"
jq -e '[.rows[] | select(.provider == "antigravity")] | length == 1 and .[0].status == "unreadable" and (.[0].detail | test("no visible terminal here.*quotas-antigravity-capture.sh --terminal"))' <<<"$u" >/dev/null || fail "no terminal: unreadable, naming the command to run in a visible tab"
[[ ! -e "$AGY_STUB_LOG" ]] || fail "no terminal: agy is never started"
pass "terminal: a shell with no terminal fails fast and says what to run"

# The terminal source is display-only and keeps no session output but a parsed panel.
if grep -n 'antigravity' "$SCRIPTS/quota-reserve.sh" >/dev/null; then fail "quota-reserve must not mention antigravity"; fi
unset AGY_STUB_PANEL AGY_STUB_LOG

# --- display only ---------------------------------------------------------------------
grep -Fq 'select(.provider == "claude" or .provider == "codex")' "$SCRIPTS/quota-reserve.sh" || fail "quota-reserve keeps only Claude and Codex rows"
if grep -n 'antigravity' "$SCRIPTS/quota-reserve.sh" >/dev/null; then fail "quota-reserve must not mention antigravity"; fi
pass "Antigravity is display-only (the reserve gate reads Claude and Codex rows only)"
