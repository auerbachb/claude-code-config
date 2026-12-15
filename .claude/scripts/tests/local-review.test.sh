#!/usr/bin/env bash
# local-review.test.sh — Offline unit tests for local-review.sh (issue #782).
# catalog: tests — Tests for `local-review.sh`; every CLI is a stub, so no network and no dependence on which CLIs are installed
#
# Fully offline: every CLI is a stub script driven through --bin, so no network, no
# real coderabbit/codeant invocation, and no dependence on which CLIs are installed
# on the runner. Stubs never forward through `command -v` (that self-recurses when a
# stub shadows the real name on PATH — memory: subagent-ops / test-stub recursion).
#
# Run from repo root: bash .claude/scripts/tests/local-review.test.sh
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
SUT="$REPO_ROOT/.claude/scripts/local-review.sh"

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# The script appends to $HOME/.claude/script-usage.log; point it at the sandbox.
export HOME="$TMP/home"; mkdir -p "$HOME/.claude"
# Hermetic: a cloud session exports these, which would send every stub CLI
# through the sign-in path. Only the sign-in tests below set them.
unset CODERABBIT_API_KEY CLAUDE_CODE_REMOTE
LOGS="$TMP/logs"; mkdir -p "$LOGS"
STUBS="$TMP/stubs"; mkdir -p "$STUBS"

PASS=0
FAIL=0
ok()  { echo "PASS: $1"; PASS=$((PASS + 1)); }
bad() { echo "FAIL: $1" >&2; FAIL=$((FAIL + 1)); }

check_eq() { # expected actual label
  if [[ "$1" == "$2" ]]; then ok "$3"; else bad "$3 (expected: $1, got: $2)"; fi
}

# make_stub <name> <stdout-heredoc-file-or-empty> <stderr-text> <exit-code>
make_stub() { # name stdout_payload stderr_payload exit_code
  local name="$1" out="$2" err="$3" rc="$4"
  local path="$STUBS/$name"
  {
    echo '#!/usr/bin/env bash'
    printf 'cat <<%s\n%s\n%s\n' "'STUB_STDOUT_EOF'" "$out" "STUB_STDOUT_EOF"
    printf 'cat >&2 <<%s\n%s\n%s\n' "'STUB_STDERR_EOF'" "$err" "STUB_STDERR_EOF"
    printf 'exit %s\n' "$rc"
  } > "$path"
  chmod +x "$path"
  echo "$path"
}

OUT=""
RC=0
run() { OUT="$("$SUT" "$@" --log-dir "$LOGS" 2>/dev/null)"; RC=$?; }
field() { printf '%s' "$OUT" | jq -r "$1"; }

# --------------------------------------------------------------------------
# 1. Usage errors — exit 2, nothing runs.
# --------------------------------------------------------------------------
"$SUT" >/dev/null 2>&1; check_eq 2 "$?" "no --tool exits 2"
"$SUT" --tool nope >/dev/null 2>&1; check_eq 2 "$?" "unknown tool exits 2"
"$SUT" --tool coderabbit --scope sideways >/dev/null 2>&1; check_eq 2 "$?" "unknown scope exits 2"
"$SUT" --tool coderabbit --format yaml >/dev/null 2>&1; check_eq 2 "$?" "unknown format exits 2"
"$SUT" --tool coderabbit --timeout abc >/dev/null 2>&1; check_eq 2 "$?" "non-integer timeout exits 2"
"$SUT" --tool coderabbit --max-duration abc >/dev/null 2>&1; check_eq 2 "$?" "non-integer max-duration exits 2"

# An unusable --log-dir is a usage error, not a run: the contract promises log_path and
# stderr_path are real persisted files, so the script must refuse before launching the
# CLI rather than emit a verdict naming files that were never created. A WORKING stub is
# used so the only possible cause of a non-zero exit is the log directory itself — with a
# missing binary the not-installed path (exit 5) could mask the check being absent, and
# the negative control below proves this same stub exits 0 when the dir is fine.
LOGDIR_STUB="$(make_stub codeant-logdir '{"issues":[]}' '' 0)"
run --tool codeant --bin "$LOGDIR_STUB"
check_eq 0 "$RC" "negative control: this stub + a writable --log-dir is a clean pass"

# Shape 1 — uncreatable: the parent is a regular file, so mkdir -p fails for ANY uid
# (root included). This case is uid-independent by construction, never a vacuous pass.
touch "$TMP/not-a-dir"
"$SUT" --tool codeant --bin "$LOGDIR_STUB" --log-dir "$TMP/not-a-dir/sub" >/dev/null 2>&1
check_eq 2 "$?" "uncreatable --log-dir exits 2 before running the CLI"

# Shape 2 — exists but read-only. chmod is a no-op for root, so probe real unwritability
# first and SKIP loudly rather than assert something the environment cannot produce
# (a guard that passes by not running is not a passing guard).
RO="$TMP/readonly"; mkdir -p "$RO"; chmod 500 "$RO"
if { : > "$RO/.probe"; } 2>/dev/null; then
  rm -f "$RO/.probe"
  echo "SKIP: read-only --log-dir case (this uid can write to a 0500 dir; likely root)"
else
  "$SUT" --tool codeant --bin "$LOGDIR_STUB" --log-dir "$RO" >/dev/null 2>&1
  check_eq 2 "$?" "unwritable --log-dir exits 2 before running the CLI"
fi
chmod 700 "$RO"   # let the EXIT trap clean the sandbox up

# --------------------------------------------------------------------------
# 2. Command construction — the scope flags differ per CLI.
# --------------------------------------------------------------------------
check_eq "coderabbit review --agent --type all" \
  "$("$SUT" --tool coderabbit --print-cmd)" "CR default scope maps to --type all"
check_eq "coderabbit review --agent --type uncommitted --base develop" \
  "$("$SUT" --tool coderabbit --scope uncommitted --base develop --print-cmd)" "CR scope + base pass through"
check_eq "codeant review --all --headless" \
  "$("$SUT" --tool codeant --print-cmd)" "CodeAnt default scope maps to --all"
check_eq "codeant review --committed --headless" \
  "$("$SUT" --tool codeant --scope committed --print-cmd)" "CodeAnt committed scope"

# --------------------------------------------------------------------------
# 3. Binary absent — the #819 not-installed state.
# --------------------------------------------------------------------------
run --tool codeant --bin "$STUBS/definitely-not-here"
check_eq 5 "$RC" "missing binary exits 5"
check_eq "not_installed" "$(field .failure_mode)" "missing binary reports not_installed"
check_eq "false" "$(field .verified_run)" "missing binary is not a verified run"

# --------------------------------------------------------------------------
# 4. CodeAnt — the false-clean family. Every one of these exits 0 from the CLI
#    with a clean-looking stdout; none may be read as a clean pass.
# --------------------------------------------------------------------------
CA_CLEAN='{"issues": [], "meta": {"capped": false, "skipped": [], "reviewed_files": ["a.sh"]}, "error": null, "noFiles": false}'

# 4a. stderr API error, stdout says {"issues":[]} — the canonical #642 false-clean.
BIN="$(make_stub codeant-403 "$CA_CLEAN" 'API Error: Access denied (403). Please run `codeant logout`...' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "CodeAnt stderr API Error exits 3"
check_eq "stderr_error" "$(field .failure_mode)" "CodeAnt 403 reports stderr_error"
check_eq "false" "$(field .ok)" "CodeAnt 403 is not ok"
check_eq "false" "$(field .verified_run)" "CodeAnt 403 is not a verified run"
if printf '%s' "$OUT" | jq -e '.relevant_error | test("403")' >/dev/null; then
  ok "CodeAnt 403 relevant_error carries the decisive line"
else bad "CodeAnt 403 relevant_error missing the 403 text"; fi

# 4a-bis. The status matcher is digit-bounded: `401`/`403` inside a LONGER number is not
# an auth failure. A bare `40[13]` matched those, discarding a clean run and burning one
# of CodeAnt's ~10 daily agent reviews (issue #643) for nothing. Both directions pinned —
# the benign case must stay clean, and every real 403 shape from
# local-review-cli-failure-modes.md must still be caught, so tightening cannot have
# opened a false-clean hole (the one direction this script must never fail in).
BIN="$(make_stub codeant-bignum "$CA_CLEAN" 'progress: scanned 1403 files in 4031 ms' 0)"
run --tool codeant --bin "$BIN"
check_eq 0 "$RC" "digits inside a longer number are not a 401/403 failure"
check_eq "true" "$(field .ok)" "benign numeric stderr stays a clean pass"

BIN="$(make_stub codeant-403-bare "$CA_CLEAN" 'Access denied (403).' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "a real bracketed 403 with no API Error prefix is still caught"

BIN="$(make_stub codeant-401-spaced "$CA_CLEAN" 'request failed with status 401 while reviewing' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "a real space-delimited 401 is still caught"

# 4b. noFiles — reviewed nothing. Usually a wrong-directory tell.
BIN="$(make_stub codeant-nofiles '{"issues": [], "meta": null, "error": null, "noFiles": true}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "CodeAnt noFiles exits 3"
check_eq "no_changes_reviewed" "$(field .failure_mode)" "CodeAnt noFiles reports no_changes_reviewed"

# 4c. 15-file cap — partial coverage is not coverage.
BIN="$(make_stub codeant-capped \
  '{"issues": [], "meta": {"capped": true, "skipped": ["x.sh","y.sh"], "max_files": 15}, "error": null, "noFiles": false}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "CodeAnt capped run exits 3"
check_eq "capped" "$(field .failure_mode)" "CodeAnt capped reports capped"

# 4d. The result object's own error field.
BIN="$(make_stub codeant-errfield '{"issues": [], "meta": null, "error": "socket hang up", "noFiles": false}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "CodeAnt error field exits 3"
check_eq "stderr_error" "$(field .failure_mode)" "CodeAnt error field reports stderr_error"

# 4e. Unparseable stdout — the run died before printing its result object.
BIN="$(make_stub codeant-garbage 'Segmentation fault' 'boom' 1)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "CodeAnt unparseable stdout exits 3"
check_eq "no_review_records" "$(field .failure_mode)" "CodeAnt unparseable stdout reports no_review_records"

# 4f. Genuinely clean.
BIN="$(make_stub codeant-clean "$CA_CLEAN" '[files] Reviewing 1 file(s)' 0)"
run --tool codeant --bin "$BIN"
check_eq 0 "$RC" "CodeAnt clean run exits 0"
check_eq "true" "$(field .ok)" "CodeAnt clean run is ok"
check_eq "true" "$(field .verified_run)" "CodeAnt clean run is verified"
check_eq "null" "$(field .failure_mode)" "CodeAnt clean run has no failure_mode"
check_eq "null" "$(field .relevant_error)" "CodeAnt clean run has null relevant_error"
check_eq "0" "$(field .findings)" "CodeAnt clean run reports 0 findings"
check_eq "[]" "$(field '.failed_tests | tojson')" "non-test pipeline reports empty failed_tests"

# 4g. Findings present — a verified run, but not a clean pass.
BIN="$(make_stub codeant-findings \
  '{"issues": [{"label":"MAJOR"},{"label":"MINOR"}], "meta": {"capped": false, "skipped": []}, "error": null, "noFiles": false}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq 1 "$RC" "CodeAnt findings exits 1"
check_eq "false" "$(field .ok)" "CodeAnt findings is not ok"
check_eq "true" "$(field .verified_run)" "CodeAnt findings is still a verified run"
check_eq "2" "$(field .findings)" "CodeAnt findings counts .issues"
check_eq "2" "$(field .contentless_findings)" "labels are not diagnostic text — label-only entries are contentless"

# 4h. Contentless findings (issue #1913) — a verified run whose entries carry only a
#     label and a line, no diagnostic text. Must stay distinct from BOTH a clean pass
#     (ok false, exit 1) and a failed run (verified true, failure_mode null — so the
#     caller's retry/drop policy never fires on it). Synthetic payloads only.
CA_META='"meta": {"capped": false, "skipped": []}, "error": null, "noFiles": false'
BIN="$(make_stub codeant-contentless \
  "{\"issues\": [{\"label\":\"MAJOR\",\"line\":12,\"issue_content\":\"\"}], $CA_META}" '' 0)"
run --tool codeant --bin "$BIN"
check_eq 1 "$RC" "contentless finding exits 1 (verified findings, not a failed run)"
check_eq "false" "$(field .ok)" "contentless finding is not a clean pass"
check_eq "true" "$(field .verified_run)" "contentless finding is still a verified run"
check_eq "null" "$(field .failure_mode)" "contentless finding has no failure_mode (no retry/drop)"
check_eq "1" "$(field .findings)" "contentless finding still counts as a finding"
check_eq "1" "$(field .contentless_findings)" "empty issue_content is contentless"
CONTENTLESS_LOG="$(field .log_path)"
CONTENTLESS_ERR="$(field .stderr_path)"
if [[ -f "$CONTENTLESS_LOG" && -f "$CONTENTLESS_ERR" ]]; then
  ok "contentless run keeps both raw captures"
else bad "contentless run capture missing: $CONTENTLESS_LOG / $CONTENTLESS_ERR"; fi
if grep -q '"label":"MAJOR"' "$CONTENTLESS_LOG" 2>/dev/null; then
  ok "contentless run preserves the raw payload at log_path"
else bad "contentless payload did not reach log_path"; fi
if printf '%s' "$OUT" | jq -e 'tostring | test("MAJOR") | not' >/dev/null; then
  ok "verdict never echoes issue labels or content"
else bad "verdict leaked issue labels into the compact result"; fi

BIN="$(make_stub codeant-ws-missing \
  "{\"issues\": [{\"label\":\"MINOR\",\"issue_content\":\"  \\n\\t \"},{\"label\":\"MINOR\",\"line\":3},{\"issue_content\":null},{\"issue_content\":7},\"bare-string\",{\"issue_content\":\"Real diagnostic.\"}], $CA_META}" '' 0)"
run --tool codeant --bin "$BIN"
check_eq 1 "$RC" "whitespace/missing/null/non-string/non-object entries exit 1"
check_eq "6" "$(field .findings)" "every entry counts as a finding"
check_eq "5" "$(field .contentless_findings)" "whitespace, missing, null, non-string and non-object are all contentless"

# 4i. Usable finding — real diagnostic text.
BIN="$(make_stub codeant-usable \
  "{\"issues\": [{\"label\":\"MAJOR\",\"issue_content\":\"Unquoted variable expansion splits on spaces.\"}], $CA_META}" '' 0)"
run --tool codeant --bin "$BIN"
check_eq 1 "$RC" "usable finding exits 1"
check_eq "1" "$(field .findings)" "usable finding counts as a finding"
check_eq "0" "$(field .contentless_findings)" "usable finding is not contentless"

# 4j. Mixed — contentless entries must not hide a real one, nor vice versa.
BIN="$(make_stub codeant-mixed \
  "{\"issues\": [{\"issue_content\":\"Missing error check on jq.\"},{\"label\":\"MINOR\",\"issue_content\":\"\"},42], $CA_META}" '' 0)"
run --tool codeant --bin "$BIN"
check_eq 1 "$RC" "mixed findings exit 1"
check_eq "3" "$(field .findings)" "mixed findings count every entry"
check_eq "2" "$(field .contentless_findings)" "mixed findings count only the contentless entry"

# 4k. True clean, failed invocations, and the capped path keep their own shapes.
BIN="$(make_stub codeant-bare-clean '{"issues":[]}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq 0 "$RC" "bare issues-empty object is a clean pass"
check_eq "true" "$(field .ok)" "true clean run is ok"
check_eq "0" "$(field .contentless_findings)" "true clean run reports contentless_findings 0 (assessed)"

BIN="$(make_stub codeant-contentless-403 \
  "{\"issues\": [{\"label\":\"MAJOR\",\"issue_content\":\"\"}], $CA_META}" 'API Error: Access denied (403).' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "contentless stdout + stderr 403 is a failed run"
check_eq "stderr_error" "$(field .failure_mode)" "stderr 403 outranks contentless issues"
check_eq "false" "$(field .verified_run)" "failed run with contentless issues is not verified"
check_eq "0" "$(field .findings)" "failed run reports 0 findings"
check_eq "null" "$(field .contentless_findings)" "failed run never assessed contentless (null, not 0)"

BIN="$(make_stub codeant-garbage-2 'not json at all' '' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "unparseable stdout exits 3"
check_eq "no_review_records" "$(field .failure_mode)" "unparseable stdout stays no_review_records"
check_eq "null" "$(field .contentless_findings)" "unparseable stdout reports null contentless"

BIN="$(make_stub codeant-capped-contentless \
  '{"issues": [{"label":"MAJOR","issue_content":""},{"issue_content":"real text"}], "meta": {"capped": true, "skipped": ["x.sh"]}, "error": null, "noFiles": false}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq 3 "$RC" "capped run with contentless entries still exits 3"
check_eq "capped" "$(field .failure_mode)" "capped run with contentless entries reports capped"
check_eq "1" "$(field .contentless_findings)" "capped run still assesses contentless (integer)"

BIN="$(make_stub codeant-capped-uncountable \
  '{"issues": true, "meta": {"capped": true, "skipped": ["x.sh"]}, "error": null, "noFiles": false}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq "capped" "$(field .failure_mode)" "capped run with uncountable issues still reports capped"
check_eq "null" "$(field .contentless_findings)" "uncountable issues leave contentless null, never 0"

# Non-array .issues shapes: a string is countable but not iterable, so the contentless
# query faults and falls back to the full count; an object's values are iterated as entries.
BIN="$(make_stub codeant-issues-string '{"issues": "abc", "error": null, "noFiles": false}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq "3" "$(field .findings)" "string .issues keeps its existing length-based count"
check_eq "3" "$(field .contentless_findings)" "string .issues falls back to all-contentless"
BIN="$(make_stub codeant-issues-object \
  '{"issues": {"a": {"issue_content": "Real diagnostic."}, "b": 1}, "error": null, "noFiles": false}' '' 0)"
run --tool codeant --bin "$BIN"
check_eq "2" "$(field .findings)" "object .issues counts its values"
check_eq "1" "$(field .contentless_findings)" "object .issues treats a non-object value as contentless"

# --------------------------------------------------------------------------
# 5. CodeRabbit — failure hides in the stdout NDJSON stream, stderr stays clean.
# --------------------------------------------------------------------------
CR_CTX='{"type":"review_context","reviewType":"all"}'
CR_DONE='{"type":"complete","status":"review_completed","findings":0,"reviewedFiles":["a.sh"]}'

# 5a. Rate-limit error record with exit 0 and clean stderr.
BIN="$(make_stub coderabbit-rl "$CR_CTX
{\"type\":\"error\",\"errorType\":\"rate_limit\",\"message\":\"Rate limit exceeded\"}" '' 0)"
run --tool coderabbit --bin "$BIN"
check_eq 3 "$RC" "CR error record exits 3"
check_eq "error_record" "$(field .failure_mode)" "CR error record reports error_record"
if printf '%s' "$OUT" | jq -e '.relevant_error | test("rate_limit")' >/dev/null; then
  ok "CR relevant_error names the errorType"
else bad "CR relevant_error missing errorType"; fi

# 5b. No terminal complete record — the run died mid-flight. Not "no findings".
BIN="$(make_stub coderabbit-truncated "$CR_CTX
{\"type\":\"status\",\"phase\":\"analyzing\",\"status\":\"analyzing_files\"}" '' 0)"
run --tool coderabbit --bin "$BIN"
check_eq 3 "$RC" "CR missing complete record exits 3"
check_eq "no_review_records" "$(field .failure_mode)" "CR missing complete record reports no_review_records"

# 5c. review_skipped — nothing to review. A wrong-directory tell, not a pass.
BIN="$(make_stub coderabbit-skipped "$CR_CTX
{\"type\":\"complete\",\"status\":\"review_skipped\",\"findings\":0,\"message\":\"No changes detected\"}" '' 0)"
run --tool coderabbit --bin "$BIN"
check_eq 3 "$RC" "CR review_skipped exits 3"
check_eq "no_changes_reviewed" "$(field .failure_mode)" "CR review_skipped reports no_changes_reviewed"

# 5d. Genuinely clean.
BIN="$(make_stub coderabbit-clean "$CR_CTX
$CR_DONE" '' 0)"
run --tool coderabbit --bin "$BIN"
check_eq 0 "$RC" "CR clean run exits 0"
check_eq "true" "$(field .ok)" "CR clean run is ok"
check_eq "coderabbit" "$(field .tool)" "contract names the tool"
check_eq "null" "$(field .contentless_findings)" "CR clean run reports null contentless (CodeAnt-only field)"

# 5e. Findings.
BIN="$(make_stub coderabbit-findings "$CR_CTX
{\"type\":\"complete\",\"status\":\"review_completed\",\"findings\":3,\"reviewedFiles\":[\"a.sh\"]}" '' 0)"
run --tool coderabbit --bin "$BIN"
check_eq 1 "$RC" "CR findings exits 1"
check_eq "3" "$(field .findings)" "CR findings count comes from the complete record"
check_eq "true" "$(field .verified_run)" "CR findings is a verified run"
check_eq "null" "$(field .contentless_findings)" "CR findings run reports null contentless"

# 5f. An error record outranks a later clean complete record — an explicit failure
#     always beats an empty result, because an empty result IS what failure looks like.
BIN="$(make_stub coderabbit-err-then-done "$CR_CTX
{\"type\":\"error\",\"errorType\":\"auth\",\"message\":\"not logged in\"}
$CR_DONE" '' 0)"
run --tool coderabbit --bin "$BIN"
check_eq 3 "$RC" "CR error record wins over a later complete record"

# --------------------------------------------------------------------------
# 6. Raw output always persists — compaction moves bulk out of context, never
#    destroys it. log_path and stderr_path must both exist on every path.
# --------------------------------------------------------------------------
BIN="$(make_stub codeant-persist "$CA_CLEAN" 'some stderr noise' 0)"
run --tool codeant --bin "$BIN"
LOG_PATH="$(field .log_path)"
ERR_PATH="$(field .stderr_path)"
[[ -f "$LOG_PATH" ]] && ok "log_path exists on a clean run" || bad "log_path missing: $LOG_PATH"
[[ -f "$ERR_PATH" ]] && ok "stderr_path exists on a clean run" || bad "stderr_path missing: $ERR_PATH"
if grep -q 'some stderr noise' "$ERR_PATH" 2>/dev/null; then
  ok "raw stderr is preserved verbatim at stderr_path"
else bad "stderr capture did not reach stderr_path"; fi
case "$LOG_PATH" in *//*) bad "log_path contains a doubled slash: $LOG_PATH" ;; *) ok "log_path has no doubled slash" ;; esac

# --------------------------------------------------------------------------
# 7. --format summary — one human line, and NOT JSON.
# --------------------------------------------------------------------------
BIN="$(make_stub codeant-summary "$CA_CLEAN" '' 0)"
SUMMARY="$("$SUT" --tool codeant --bin "$BIN" --log-dir "$LOGS" --format summary 2>/dev/null)"
if grep -q '^codeant: ok=true findings=0 verified=true' <<<"$SUMMARY"; then
  ok "--format summary emits the one-line human shape"
else bad "--format summary shape wrong: $SUMMARY"; fi
check_eq 1 "$(printf '%s\n' "$SUMMARY" | wc -l | tr -d ' ')" "--format summary is a single line"
if grep -q ' contentless=0 log=' <<<"$SUMMARY"; then
  ok "--format summary carries contentless= immediately before log="
else bad "--format summary missing contentless= before log=: $SUMMARY"; fi
BIN="$(make_stub coderabbit-summary "$CR_CTX
$CR_DONE" '' 0)"
SUMMARY="$("$SUT" --tool coderabbit --bin "$BIN" --log-dir "$LOGS" --format summary 2>/dev/null)"
if grep -q ' contentless=- log=' <<<"$SUMMARY"; then
  ok "--format summary renders a null contentless as -"
else bad "CR summary should show contentless=-: $SUMMARY"; fi

# --------------------------------------------------------------------------
# 8. The bound is IDLE time, not elapsed time (issue #1220).
#
#    A silent CLI is still killed (CodeAnt v0.5.1 can hang with ZERO output, so
#    silence is not progress), but a CLI that keeps writing — CodeRabbit streams
#    `heartbeat` records — must survive a total runtime well past the bound.
#    These stubs are raw heredocs, not make_stub: make_stub cannot interleave sleeps.
# --------------------------------------------------------------------------
HANG="$STUBS/codeant-hang"
{ echo '#!/usr/bin/env bash'; echo 'sleep 60'; } > "$HANG"
chmod +x "$HANG"
START="$(date -u +%s)"
run --tool codeant --bin "$HANG" --timeout 1
ELAPSED=$(( $(date -u +%s) - START ))
check_eq 4 "$RC" "hung CLI exits 4"
check_eq "timeout" "$(field .failure_mode)" "hung CLI reports timeout"
if (( ELAPSED < 20 )); then ok "hung CLI is killed promptly (${ELAPSED}s)"; else bad "timeout took ${ELAPSED}s"; fi

# A live CodeRabbit run: heartbeats every 1s for ~6s. Total runtime is double the 3s
# idle bound, but no single gap reaches it — the pre-#1220 wall-clock loop killed this
# at 3s and reported a hang that never happened.
BEAT="$STUBS/coderabbit-heartbeat"
cat > "$BEAT" <<'STUB_EOF'
#!/usr/bin/env bash
echo '{"type":"review_context","files":["a.md"]}'
for _ in 1 2 3 4 5 6; do
  sleep 1
  echo '{"type":"heartbeat","status":"reviewing"}'
done
echo '{"type":"complete","status":"review_completed","findings":0}'
exit 0
STUB_EOF
chmod +x "$BEAT"
START="$(date -u +%s)"
run --tool coderabbit --bin "$BEAT" --timeout 3 --max-duration 60
ELAPSED=$(( $(date -u +%s) - START ))
check_eq 0 "$RC" "heartbeating CLI past the idle bound still exits 0"
check_eq "null" "$(field .failure_mode)" "heartbeating CLI is not classified as a hang"
check_eq "true" "$(field .verified_run)" "heartbeating CLI counts as a verified run"
if (( ELAPSED >= 5 )); then ok "heartbeating CLI ran past the idle bound (${ELAPSED}s vs 3s)"
else bad "stub finished too fast (${ELAPSED}s) — it never outlived the bound, so the test proves nothing"; fi

# The shape an idle bound cannot catch: output forever, never finishing. --max-duration
# is the backstop, and it reports the same failure_mode with its own relevant_error.
CHATTY="$STUBS/coderabbit-chatty-forever"
cat > "$CHATTY" <<'STUB_EOF'
#!/usr/bin/env bash
while :; do
  echo '{"type":"heartbeat","status":"reviewing"}'
  sleep 1
done
STUB_EOF
chmod +x "$CHATTY"
START="$(date -u +%s)"
run --tool coderabbit --bin "$CHATTY" --timeout 30 --max-duration 3
ELAPSED=$(( $(date -u +%s) - START ))
check_eq 4 "$RC" "never-finishing chatty CLI exits 4"
check_eq "timeout" "$(field .failure_mode)" "ceiling reports failure_mode timeout"
if grep -q -- '--max-duration' <<<"$(field .relevant_error)"; then
  ok "ceiling names --max-duration in relevant_error"
else bad "ceiling error text does not name --max-duration: $(field .relevant_error)"; fi
if (( ELAPSED < 20 )); then ok "ceiling kills promptly (${ELAPSED}s)"; else bad "ceiling took ${ELAPSED}s"; fi

# The ceiling is derived from --timeout, not a second literal, so retuning one moves the
# other. Asserted through behaviour (killed at ~2x the idle bound) rather than by pinning
# the default value, which must stay owned solely by the script.
START="$(date -u +%s)"
run --tool coderabbit --bin "$CHATTY" --timeout 2
ELAPSED=$(( $(date -u +%s) - START ))
check_eq 4 "$RC" "derived ceiling bounds a chatty CLI with no --max-duration"
if (( ELAPSED < 20 )); then ok "derived ceiling kills promptly (${ELAPSED}s)"; else bad "derived ceiling took ${ELAPSED}s"; fi

# A leading-zero bound must mean what it says. `^[0-9]+$` accepts `08`, which bash
# arithmetic reads as an invalid octal literal — every (( )) on it then errors and the
# bound stops being enforced, which is the one failure this wrapper must never have.
START="$(date -u +%s)"
STDERR_CAP="$TMP/leading-zero.err"
OUT="$("$SUT" --tool codeant --bin "$HANG" --timeout 08 --max-duration 09 --log-dir "$LOGS" 2>"$STDERR_CAP")"; RC=$?
ELAPSED=$(( $(date -u +%s) - START ))
check_eq 4 "$RC" "leading-zero bounds still enforce the timeout (exit 4)"
check_eq "timeout" "$(field .failure_mode)" "leading-zero bounds report timeout"
if grep -q 'value too great for base' "$STDERR_CAP" 2>/dev/null; then
  bad "leading-zero bound produced a bash octal arithmetic error"
else ok "leading-zero bound produces no octal arithmetic error"; fi
if (( ELAPSED < 20 )); then ok "leading-zero bound is treated as base 10 (killed in ${ELAPSED}s, not 0 or never)"
else bad "leading-zero bound took ${ELAPSED}s"; fi

# A CLI that spawns workers must not outlive its own timeout. Only the direct PID gets
# the signal unless the child is in its own process group, and an orphan keeps calling
# the API and keeps writing to the capture this script is about to parse.
SPAWNER="$STUBS/coderabbit-spawner"
MARKER="$TMP/descendant-alive"
cat > "$SPAWNER" <<STUB_EOF
#!/usr/bin/env bash
( while :; do touch "$MARKER"; sleep 1; done ) &
sleep 60
STUB_EOF
chmod +x "$SPAWNER"
run --tool coderabbit --bin "$SPAWNER" --timeout 2
check_eq 4 "$RC" "spawning CLI hits the idle bound"
rm -f "$MARKER"; sleep 3
if [[ -e "$MARKER" ]]; then bad "descendant survived the timeout kill and is still running"
else ok "descendant process is killed with the CLI (process-group kill)"; fi

# --------------------------------------------------------------------------
# 9. stdout carries ONLY the contract — the whole point of the compact shape is
#    that `$(local-review.sh ...)` is directly parseable.
# --------------------------------------------------------------------------
BIN="$(make_stub codeant-chatty "$CA_CLEAN" 'lots
of
stderr
chatter' 0)"
RAW="$("$SUT" --tool codeant --bin "$BIN" --log-dir "$LOGS" 2>/dev/null)"
check_eq 1 "$(printf '%s\n' "$RAW" | wc -l | tr -d ' ')" "json mode emits exactly one line on stdout"
if printf '%s' "$RAW" | jq -e 'has("ok") and has("failed_tests") and has("relevant_error") and has("log_path")' >/dev/null; then
  ok "contract carries all four required fields"
else bad "contract is missing a required field"; fi

# --------------------------------------------------------------------------
# Cloud sign-in: in a cloud session with CODERABBIT_API_KEY set and the CLI signed
# out, the key is stored once via `auth login --api-key`; signed in, or with no key, it is not.
AUTHLOG="$TMP/cr-auth.log"
CR_AUTH="$STUBS/coderabbit-auth"
cat > "$CR_AUTH" <<STUB
#!/usr/bin/env bash
if [ "\$1" = auth ] && [ "\$2" = status ]; then
  if [ -f "$TMP/cr-signed-in" ]; then echo '{"authenticated":true}'; else echo '{"authenticated":false}'; fi
  exit 0
fi
if [ "\$1" = auth ] && [ "\$2" = login ]; then
  echo "login \$3 \$4" >> "$AUTHLOG"
  [ "\$3" = --api-key ] && [ "\$4" = stub-key ] || exit 1
  touch "$TMP/cr-signed-in"; exit 0
fi
echo '{"type":"complete","status":"review_completed","findings":[]}'
STUB
chmod +x "$CR_AUTH"
rm -f "$AUTHLOG" "$TMP/cr-signed-in"
CLAUDE_CODE_REMOTE=true CODERABBIT_API_KEY=stub-key "$SUT" --tool coderabbit --bin "$CR_AUTH" --log-dir "$LOGS" >/dev/null 2>&1
check_eq "login --api-key stub-key" "$(cat "$AUTHLOG" 2>/dev/null)" "signed-out CLI with key in env signs in once"
CLAUDE_CODE_REMOTE=true CODERABBIT_API_KEY=stub-key "$SUT" --tool coderabbit --bin "$CR_AUTH" --log-dir "$LOGS" >/dev/null 2>&1
check_eq 1 "$(wc -l < "$AUTHLOG" | tr -d ' ')" "signed-in CLI is not signed in again"
rm -f "$AUTHLOG" "$TMP/cr-signed-in"
env -u CODERABBIT_API_KEY CLAUDE_CODE_REMOTE=true "$SUT" --tool coderabbit --bin "$CR_AUTH" --log-dir "$LOGS" >/dev/null 2>&1
check_eq "" "$(cat "$AUTHLOG" 2>/dev/null)" "no key in env means no sign-in attempt"
rm -f "$AUTHLOG" "$TMP/cr-signed-in"
env -u CLAUDE_CODE_REMOTE CODERABBIT_API_KEY=stub-key "$SUT" --tool coderabbit --bin "$CR_AUTH" --log-dir "$LOGS" >/dev/null 2>&1
check_eq "" "$(cat "$AUTHLOG" 2>/dev/null)" "outside a cloud session the key is never passed on a command line"

# --------------------------------------------------------------------------
echo "----"
echo "local-review.test.sh: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
