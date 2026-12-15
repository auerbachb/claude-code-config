#!/usr/bin/env bash
# catalog: tests — Proves the touched-tests stop gate blocks on a failing affected suite, stays bounded, defers to CI, caches per tree, and stays silent where it has nothing to do
# covers: .claude/hooks/touched-tests-gate.sh global-settings.json
#
# Issue #2808. Each case runs the real hook against a sandbox git repo whose
# selector and runners are small stubs, so the hook's own decisions (what to
# run, when to block, when to stand down, when to defer) are what is tested.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
HOOK="$ROOT/.claude/hooks/touched-tests-gate.sh"
[[ -f "$HOOK" ]] || { echo "FAIL: $HOOK not found" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"
export CLAUDE_TOUCHED_TESTS_STATE_DIR="$TMP/state"
export CLAUDE_TOUCHED_TESTS_LOG_DIR="$TMP/logs"
export CLAUDE_TOUCHED_TESTS_PAUSE_SH="$TMP/pause.sh"
LOG="$TMP/logs/touched-tests-gate.log"
unset CLAUDE_TOUCHED_TESTS_DISABLE CLAUDE_TOUCHED_TESTS_CAP_SECS CLAUDE_TOUCHED_TESTS_MAX_BLOCKS || true

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   — $*"; }

printf '#!/bin/bash\ncat "%s/pause-state" 2>/dev/null || echo inactive\n' "$TMP" > "$TMP/pause.sh"
chmod +x "$TMP/pause.sh"

# --- Sandbox repo -----------------------------------------------------------
R="$TMP/repo"
mkdir -p "$R/.github/scripts" "$R/tests" "$R/docs"
git -C "$R" init -q -b main
git -C "$R" config user.email t@example.com
git -C "$R" config user.name t
git -C "$R" config commit.gpgsign false

# Selector stub: counts calls; ALL when a path names all-trigger; foo.sh maps
# to tests/foo.test.sh, slow.sh to tests/slow.test.sh; every python module is
# always listed (as the real selector does).
cat > "$R/.github/scripts/select-hook-tests.sh" <<EOF
#!/bin/bash
echo x >> "$TMP/selector-calls"
changed=\$(cat)
if grep -q all-trigger <<<"\$changed"; then printf '# reason: stub all\nALL\n# end-of-selection\n'; exit 0; fi
echo '# reason: stub'
grep -qx foo.sh <<<"\$changed" && echo tests/foo.test.sh
grep -qx slow.sh <<<"\$changed" && echo tests/slow.test.sh
echo tests/test_mod.py
echo tests/test_other.py
echo '# end-of-selection'
EOF
# Hook runner stub: runs each listed *.test.sh, JSON on stdout, failing output
# on stderr; RUNNER_RC_OVERRIDE forces an infrastructure exit code.
cat > "$R/.github/scripts/run-hook-tests.sh" <<EOF
#!/bin/bash
echo x >> "$TMP/runner-calls"
[[ -n "\$(cat "$TMP/runner-rc" 2>/dev/null)" ]] && exit "\$(cat "$TMP/runner-rc")"
sel="\$3"; cd "\$(dirname "\$0")/../.."
failed=()
for s in \$(grep -E '\.test\.sh\$' "\$sel"); do
  if ! out=\$(bash "\$s" 2>&1); then failed+=("\$s"); printf 'FAIL %s\n%s\n' "\$s" "\$out" >&2; fi
done
if (( \${#failed[@]} )); then
  printf '{"ok":false,"failed_tests":['; printf '"%s"' "\${failed[0]}"; printf ']}\n'; exit 1
fi
echo '{"ok":true}'
EOF
cat > "$R/.github/scripts/run-python-tests.sh" <<EOF
#!/bin/bash
grep -v '^#' "\$3" > "$TMP/python-selection"
[[ -n "\$(cat "$TMP/py-rc" 2>/dev/null)" ]] && exit "\$(cat "$TMP/py-rc")"
echo '{"ok":true}'
EOF
chmod +x "$R/.github/scripts/"*.sh
printf 'echo ok\n' > "$R/foo.sh"
printf 'sleep 20\n' > "$R/slow.sh"
printf '[ "$(bash foo.sh)" = ok ] || { echo "foo.sh printed the wrong thing"; exit 1; }\n' > "$R/tests/foo.test.sh"
printf 'bash slow.sh\n' > "$R/tests/slow.test.sh"
printf '# exercises foo.sh\n' > "$R/tests/test_mod.py"
printf '# unrelated\n' > "$R/tests/test_other.py"
printf '# Docs\n' > "$R/docs/guide.md"
git -C "$R" add -A && git -C "$R" commit -qm base
git -C "$R" checkout -qb feature

reset_state() { rm -rf "$TMP/state" "$TMP/logs" "$TMP/selector-calls" "$TMP/runner-calls" "$TMP/python-selection" "$TMP/runner-rc" "$TMP/py-rc" "$TMP/pause-state"; }
calls() { if [[ -f "$TMP/$1" ]]; then wc -l < "$TMP/$1" | tr -d ' '; else echo 0; fi; }

# hook EVENT AGENT_TYPE [LAST_MSG] — sets RC, ERR, MS.
hook() {
  local payload s
  payload=$(jq -cn --arg e "$1" --arg t "${2:-}" --arg m "${3:-}" --arg cwd "$R" \
    '{hook_event_name:$e, session_id:"sess", cwd:$cwd, last_assistant_message:$m}
     + (if $e == "SubagentStop" then {agent_id:"agent-1", agent_type:$t} else {} end)')
  s=$(date +%s)
  set +e
  printf '%s' "$payload" | bash "$HOOK" > "$TMP/out" 2> "$TMP/err"
  RC=$?
  set -e
  MS=$(( $(date +%s) - s ))
  ERR=$(cat "$TMP/err")
}

# 1. Empty diff: silent, selector never asked.
reset_state
hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && -z "$ERR" && "$(calls selector-calls)" == 0 ]] || fail "empty diff (rc=$RC err=$ERR)"
ok "empty diff is a silent no-op"

# 2. Docs-only change: silent, fast, selector never asked.
printf 'more\n' >> "$R/docs/guide.md"
hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && -z "$ERR" && "$(calls selector-calls)" == 0 && $MS -le 1 ]] || fail "docs-only (rc=$RC ms=$MS err=$ERR)"
git -C "$R" checkout -q -- docs/guide.md
ok "docs-only change is silent and returns at once"

# 3. A broken script: blocked with the suite name and its output, exit 2.
printf 'echo broken\n' > "$R/foo.sh"
reset_state
hook SubagentStop phase-a-fixer
[[ $RC -eq 2 ]] || fail "broken suite should block with exit 2 (rc=$RC err=$ERR)"
grep -q 'block 1/2' <<<"$ERR" || fail "first block not numbered: $ERR"
grep -q 'tests/foo.test.sh' <<<"$ERR" || fail "failing suite not named: $ERR"
grep -q 'foo.sh printed the wrong thing' <<<"$ERR" || fail "suite output tail missing: $ERR"
grep -q 'TESTS_UNRESOLVED' <<<"$ERR" && fail "first block must not ask for TESTS_UNRESOLVED yet"
ok "failing affected suite blocks once with its name and output"

# 4. Python modules: only the one naming the changed path runs locally.
[[ "$(cat "$TMP/python-selection" 2>/dev/null)" == "tests/test_mod.py" ]] \
  || fail "python narrowing wrong: $(cat "$TMP/python-selection" 2>/dev/null)"
ok "only the python module that names the changed file runs locally"

# 5. Cache: the same tree does not run the selector or runner again.
sel_before=$(calls selector-calls); run_before=$(calls runner-calls)
hook SubagentStop phase-a-fixer
[[ $RC -eq 2 && "$(calls selector-calls)" == "$sel_before" && "$(calls runner-calls)" == "$run_before" ]] \
  || fail "repeat stop should reuse the cached result (rc=$RC)"
grep -q 'block 2/2' <<<"$ERR" || fail "second block not numbered: $ERR"
grep -q 'TESTS_UNRESOLVED: tests/foo.test.sh' <<<"$ERR" || fail "last block must name TESTS_UNRESOLVED: $ERR"
ok "repeat stop reuses the cached result; last block asks for TESTS_UNRESOLVED"

# 6. Bounded: the third stop is allowed, the stand-down logged once.
hook SubagentStop phase-a-fixer
[[ $RC -eq 0 ]] || fail "third stop must be allowed (rc=$RC)"
grep -q 'STOOD DOWN' <<<"$ERR" || fail "stand-down not reported: $ERR"
grep -q $'\tstood-down\t' "$LOG" || fail "stand-down not logged"
hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && -z "$ERR" ]] || fail "later stops on the same tree stay quiet (rc=$RC err=$ERR)"
[[ $(grep -c $'\tstood-down\t' "$LOG") -eq 1 ]] || fail "stand-down logged more than once"
ok "two blocks, then the stop is allowed and the failure recorded once"

# 7. Fixing the script passes and resets the count.
printf 'echo ok\n' > "$R/foo.sh"
printf '\n' >> "$R/foo.sh"
hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && ! -f "$TMP/state/blocks-sess-agent-1" ]] || fail "fixed tree should pass and reset (rc=$RC err=$ERR)"
printf 'echo broken again\n' > "$R/foo.sh"
hook SubagentStop phase-a-fixer
[[ $RC -eq 2 ]] || fail "re-broken tree should block (rc=$RC err=$ERR)"
grep -q 'block 1/2' <<<"$ERR" || fail "count should restart after a pass (err=$ERR)"
ok "a passing run resets the block count"

# 8. A Stop payload (not registered by default) is gated the same way.
reset_state
hook Stop ""
[[ $RC -eq 2 ]] || fail "parent Stop with a failing suite should block (rc=$RC)"
ok "parent Stop is gated too"

# 9. Read-only agents, exhaustion and usage-limit stops, a paused session.
for t in researcher Explore Plan; do
  reset_state; hook SubagentStop "$t"
  [[ $RC -eq 0 && "$(calls selector-calls)" == 0 ]] || fail "$t should be skipped (rc=$RC)"
done
reset_state; hook SubagentStop phase-a-fixer $'done\nEXIT_REPORT\nOUTCOME: exhaustion'
[[ $RC -eq 0 && "$(calls selector-calls)" == 0 ]] || fail "exhaustion stop should be skipped (rc=$RC)"
reset_state; hook SubagentStop phase-a-fixer "Claude usage limit reached. Your limit will reset at 5pm"
[[ $RC -eq 0 && "$(calls selector-calls)" == 0 ]] || fail "usage-limit stop should be skipped (rc=$RC)"
reset_state; echo active > "$TMP/pause-state"; hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && "$(calls selector-calls)" == 0 ]] || fail "paused session should be skipped (rc=$RC)"
reset_state; CLAUDE_TOUCHED_TESTS_DISABLE=1 hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && "$(calls selector-calls)" == 0 ]] || fail "kill switch should skip (rc=$RC)"
ok "read-only agents, exhaustion, usage limit, paused session and kill switch skip"

# 10. Selector answers ALL: deferred to CI, nothing runs.
reset_state
: > "$R/all-trigger.sh"
hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && "$(calls runner-calls)" == 0 ]] || fail "ALL should defer (rc=$RC)"
grep -q $'\tdeferred-to-ci\tselector answered ALL' "$LOG" || fail "ALL deferral not recorded"
rm -f "$R/all-trigger.sh"
ok "a change the selector maps to ALL is deferred to CI"

# 11. Wall-clock cap: a run that would pass the cap is cut and deferred.
git -C "$R" checkout -q -- foo.sh
printf 'sleep 30\n' > "$R/slow.sh"
printf '1\ttests/slow.test.sh\n' > "$R/.github/hook-test-weights.tsv"
reset_state
s=$(date +%s)
CLAUDE_TOUCHED_TESTS_CAP_SECS=3 hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && $(( $(date +%s) - s )) -lt 15 ]] || fail "cap should cut the run short (rc=$RC)"
grep -q $'\tdeferred-to-ci\tthe 3s cap was reached' "$LOG" || fail "cap deferral not recorded: $(cat "$LOG" 2>/dev/null)"
ok "the wall-clock cap defers instead of trapping"

# 12. A recorded weight over the cap: the slow suite is left to CI.
printf '500\ttests/slow.test.sh\n' > "$R/.github/hook-test-weights.tsv"
reset_state
CLAUDE_TOUCHED_TESTS_CAP_SECS=60 hook SubagentStop phase-a-fixer
[[ $RC -eq 0 && $MS -lt 15 ]] || fail "slow suite should be skipped, not run (rc=$RC ms=$MS)"
grep -q 'slow suites left to CI: tests/slow.test.sh' "$LOG" || fail "slow-suite deferral not recorded"
rm -f "$R/.github/hook-test-weights.tsv"
git -C "$R" checkout -q -- slow.sh
ok "a suite heavier than the cap is left to CI"

# 13. A runner infrastructure error never blocks; the runner's exit code never passes through.
printf 'echo broken\n' > "$R/foo.sh"
reset_state; echo 3 > "$TMP/runner-rc"
hook SubagentStop phase-a-fixer
[[ $RC -eq 0 ]] || fail "runner exit 3 must not block (rc=$RC)"
grep -q 'runner exited 3' "$LOG" || fail "runner error not recorded"
ok "a runner error is deferred, never a block"

# 13b. A known failure still blocks when a later runner cannot finish.
reset_state; echo 3 > "$TMP/py-rc"
hook SubagentStop phase-a-fixer
[[ $RC -eq 2 ]] || fail "known hook failure must still block when python errors (rc=$RC err=$ERR)"
grep -q 'tests/foo.test.sh' <<<"$ERR" || fail "known failing suite not named: $ERR"
grep -q 'left to CI: python runner exited 3' <<<"$ERR" || fail "unfinished runner not noted: $ERR"
grep -q $'\tpartial-defer\t' "$LOG" || fail "partial deferral not logged"
ok "known failures block even when a later runner cannot finish"

# 13c. The cap is part of the cache key: a new cap reruns the tree.
git -C "$R" checkout -q -- foo.sh
printf '\n' >> "$R/foo.sh"
reset_state
CLAUDE_TOUCHED_TESTS_CAP_SECS=60 hook SubagentStop phase-a-fixer
[[ $RC -eq 0 ]] || fail "passing tree should pass (rc=$RC err=$ERR)"
CLAUDE_TOUCHED_TESTS_CAP_SECS=60 hook SubagentStop phase-a-fixer
[[ "$(calls selector-calls)" == 1 ]] || fail "same cap should hit the cache"
CLAUDE_TOUCHED_TESTS_CAP_SECS=30 hook SubagentStop phase-a-fixer
[[ "$(calls selector-calls)" == 2 ]] || fail "a different cap must not reuse the cached result"
ok "a changed cap does not reuse a cached result"

# 14. A repo without the selector: silent.
NR="$TMP/plain"
mkdir -p "$NR"; git -C "$NR" init -q -b main
git -C "$NR" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m x
printf 'x\n' > "$NR/a.sh"
reset_state
payload=$(jq -cn --arg cwd "$NR" '{hook_event_name:"Stop", session_id:"s", cwd:$cwd}')
set +e; printf '%s' "$payload" | bash "$HOOK" 2>"$TMP/err"; RC=$?; set -e
[[ $RC -eq 0 && ! -s "$TMP/err" ]] || fail "repo without selector should be silent (rc=$RC)"
ok "a repo without the selector is left alone"

# 15. Registered on SubagentStop only (a parent Stop fires every turn), with a timeout above the cap.
t=$(jq -r '[.hooks.SubagentStop[].hooks[] | select(.command | endswith("/touched-tests-gate.sh")) | .timeout] | first // empty' "$ROOT/global-settings.json")
[[ "$t" =~ ^[0-9]+$ && $t -gt 60 ]] || fail "SubagentStop registration missing or timeout not above the 60s cap (got '$t')"
[[ -z "$(jq -r '[.hooks.Stop[].hooks[] | select(.command | endswith("/touched-tests-gate.sh"))] | first // empty' "$ROOT/global-settings.json")" ]] \
  || fail "must not be registered on Stop"
ok "registered on SubagentStop only, with a timeout above the cap"

echo "All touched-tests-gate tests passed."
