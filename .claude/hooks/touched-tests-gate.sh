#!/bin/bash
# touched-tests-gate.sh — run the test suites a change affects before a worker
# may finish (issue #2808). Registered on SubagentStop only. It also handles a
# Stop payload, but is deliberately not registered there: a parent's Stop fires
# every chat turn, and the operator's priority is speed (2026-12-15).
#
# WHY
#   A worker could report done while a suite it had just broken was failing.
#   The failure surfaced after the push, about 13 minutes into CI, and cost a
#   fix round, a fresh review and another CI run. This hook runs the affected
#   suites locally at the stop boundary, from a hook rather than an
#   instruction, so it happens every time.
#
# WHAT IT DOES
#   1. Works out the changed paths: `git diff --name-only <merge-base>` (the
#      merge base with the default branch) plus untracked files, so committed,
#      staged and unstaged work all count.
#   2. Asks the repo's own .github/scripts/select-hook-tests.sh which suites
#      those paths affect (the paths go on stdin: `--base` alone would diff
#      <base>...HEAD and miss uncommitted edits).
#   3. Runs them with .github/scripts/run-hook-tests.sh --only-file and
#      .github/scripts/run-python-tests.sh --only-file.
#   4. A failing run exits 2 with the failing suite names and the tail of
#      their output on stderr, which Claude Code feeds back to the agent. The
#      runners' own exit codes are never passed through.
#
# BOUNDED — it can slow an agent down but never trap one
#   - At most CLAUDE_TOUCHED_TESTS_MAX_BLOCKS (default 2) consecutive blocks
#     per agent, the bgwork-ceiling-guard.sh pattern. The next stop is allowed;
#     the hook logs the unresolved failure, and the last block tells the agent
#     to put a `TESTS_UNRESOLVED:` line in its EXIT_REPORT. A passing run
#     resets the count.
#   - A wall-clock cap, CLAUDE_TOUCHED_TESTS_CAP_SECS (default 60), covers
#     selection and both runs. The hook never runs the full suite: when the
#     selector answers ALL, when the estimated run exceeds the cap, or when the
#     cap is reached mid-run, it records "deferred to CI" and allows the stop.
#     A single suite whose recorded weight exceeds the cap is left to CI.
#   - The selector runs every python module for every change (the whole python
#     run takes minutes). Locally only a module that IS a changed path, or
#     names a changed path's basename, runs; the rest are left to CI.
#   - A runner that errors (usage, discovery, internal) never blocks.
#
# SILENT NO-OP for: read-only agents (researcher, Explore, Plan,
#   silent-failure-hunter, claude-code-guide, statusline-setup; override with
#   CLAUDE_TOUCHED_TESTS_READONLY_AGENTS), an empty or docs-only diff, a paused
#   or ended session (.claude/scripts/execution-pause.sh reports active), a
#   token-exhaustion or usage-limit stop, a repo without the selector and
#   runners, a missing git/jq, and CLAUDE_TOUCHED_TESTS_DISABLE=1.
#
# CACHE — a result is stored under the HEAD + merge base + dirty-tree hash, so
#   a repeated stop on an unchanged tree reuses it instead of rerunning.
#
# STATE  ${CLAUDE_TOUCHED_TESTS_STATE_DIR:-$HOME/.claude/touched-tests}
#        cache/<key>        first line pass|fail|deferred, then the message
#        blocks-<scope>     consecutive block count for one agent
#        stooddown-<scope>  key of the failing tree the hook stood down on
# LOG    ${CLAUDE_TOUCHED_TESTS_LOG_DIR:-$HOME/.claude/logs}/touched-tests-gate.log
#        one TSV line per deferral and per stand-down.
#
# Compatible with macOS bash 3.2 (no mapfile, no associative arrays).
set -uo pipefail

INPUT=$(cat)

[[ "${CLAUDE_TOUCHED_TESTS_DISABLE:-}" == "1" ]] && exit 0
command -v jq >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0

field() { printf '%s' "$INPUT" | jq -r "$1 // empty" 2>/dev/null; }

EVENT=$(field '.hook_event_name')
AGENT_TYPE=$(field '.agent_type')
AGENT_ID=$(field '.agent_id')
SESSION_ID=$(field '.session_id')
SESSION_ID="${SESSION_ID:-${CLAUDE_SESSION_ID:-default}}"
CWD=$(field '.cwd')
CWD="${CWD:-$PWD}"

# --- Read-only agents never edit, so there is nothing to test. -------------
READONLY="${CLAUDE_TOUCHED_TESTS_READONLY_AGENTS:-researcher Explore Plan silent-failure-hunter claude-code-guide statusline-setup}"
if [[ -n "$AGENT_TYPE" ]]; then
  for t in $READONLY; do
    [[ "$AGENT_TYPE" == "$t" ]] && exit 0
  done
fi

# --- A token-exhaustion or usage-limit stop must not be held back. ---------
LAST_MSG=$(field '.last_assistant_message')
if [[ -n "$LAST_MSG" ]] && grep -Eqi \
  '^OUTCOME:[[:space:]]*exhaustion|usage limit (reached|hit)|rate_limit_error|hit your (usage )?limit|session limit reached' <<<"$LAST_MSG"; then
  exit 0
fi

ROOT=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || exit 0
[[ -n "$ROOT" ]] || exit 0
SELECTOR="$ROOT/.github/scripts/select-hook-tests.sh"
HOOK_RUNNER="$ROOT/.github/scripts/run-hook-tests.sh"
PY_RUNNER="$ROOT/.github/scripts/run-python-tests.sh"
[[ -f "$SELECTOR" && -f "$HOOK_RUNNER" ]] || exit 0

# --- A paused or ended session launches nothing and is winding down. -------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PAUSE_SH="${CLAUDE_TOUCHED_TESTS_PAUSE_SH:-${SCRIPT_DIR%/hooks}/scripts/execution-pause.sh}"
if [[ -x "$PAUSE_SH" ]]; then
  PAUSE_STATE=$(cd "$ROOT" && "$PAUSE_SH" --status --session "$SESSION_ID" 2>/dev/null | tail -n 1)
  [[ "$PAUSE_STATE" == "active" ]] && exit 0
fi

SAFE_SCOPE="${SESSION_ID}${AGENT_ID:+-$AGENT_ID}"
SAFE_SCOPE="${SAFE_SCOPE//[^[:alnum:]_.-]/_}"
STATE_DIR="${CLAUDE_TOUCHED_TESTS_STATE_DIR:-$HOME/.claude/touched-tests}"
LOG_DIR="${CLAUDE_TOUCHED_TESTS_LOG_DIR:-$HOME/.claude/logs}"
BLOCKS_FILE="$STATE_DIR/blocks-$SAFE_SCOPE"
STOOD_FILE="$STATE_DIR/stooddown-$SAFE_SCOPE"
MAX_BLOCKS="${CLAUDE_TOUCHED_TESTS_MAX_BLOCKS:-2}"
[[ "$MAX_BLOCKS" =~ ^[0-9]+$ ]] || MAX_BLOCKS=2
CAP="${CLAUDE_TOUCHED_TESTS_CAP_SECS:-60}"
[[ "$CAP" =~ ^[1-9][0-9]*$ ]] || CAP=60
TAIL_LINES="${CLAUDE_TOUCHED_TESTS_TAIL_LINES:-60}"
[[ "$TAIL_LINES" =~ ^[1-9][0-9]*$ ]] || TAIL_LINES=60

log_line() {
  mkdir -p "$LOG_DIR" 2>/dev/null || return 0
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$SAFE_SCOPE" "${EVENT:-?}" "$1" "$2" \
    >> "$LOG_DIR/touched-tests-gate.log" 2>/dev/null || true
}

# --- The change set: merge base with the default branch, plus the tree. ---
default_ref() {
  local r
  r=$(git -C "$ROOT" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
  if [[ -n "$r" ]] && git -C "$ROOT" rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1; then
    printf '%s' "$r"; return 0
  fi
  for r in origin/main origin/master main master; do
    if git -C "$ROOT" rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1; then
      printf '%s' "$r"; return 0
    fi
  done
  return 1
}
BASE_REF=$(default_ref) || exit 0
MB=$(git -C "$ROOT" merge-base HEAD "$BASE_REF" 2>/dev/null) || exit 0
[[ -n "$MB" ]] || exit 0

CHANGED=$( { git -C "$ROOT" diff --name-only --no-renames "$MB" 2>/dev/null
             git -C "$ROOT" ls-files --others --exclude-standard 2>/dev/null; } | LC_ALL=C sort -u)

# Nothing changed, or only docs (the selector's own allow-list: *.md outside
# tests/ and fixtures/): nothing to run, and nothing failing to count.
is_docs() {
  case "$1" in */tests/*|tests/*|*/fixtures/*|fixtures/*) return 1 ;; esac
  case "$1" in *.md) return 0 ;; esac
  return 1
}
code_changed=0
while IFS= read -r p; do
  [[ -n "$p" ]] || continue
  if ! is_docs "$p"; then code_changed=1; break; fi
done <<<"$CHANGED"
if (( code_changed == 0 )); then
  rm -f "$BLOCKS_FILE" "$STOOD_FILE" 2>/dev/null || true
  exit 0
fi

mkdir -p "$STATE_DIR/cache" 2>/dev/null || exit 0

# --- Cache key: HEAD + merge base + every byte of the dirty tree. ----------
UNTRACKED=$(git -C "$ROOT" ls-files --others --exclude-standard 2>/dev/null)
KEY=$( {
  git -C "$ROOT" rev-parse HEAD 2>/dev/null
  printf '%s\n' "$MB"
  printf 'cap=%s\n' "$CAP"
  git -C "$ROOT" diff HEAD --binary 2>/dev/null
  if [[ -n "$UNTRACKED" ]]; then
    printf '%s\n' "$UNTRACKED"
    printf '%s\n' "$UNTRACKED" | (cd "$ROOT" && git hash-object --stdin-paths 2>/dev/null)
  fi
} | git hash-object --stdin 2>/dev/null)
[[ "$KEY" =~ ^[0-9a-f]+$ ]] || exit 0
CACHE_FILE="$STATE_DIR/cache/$KEY"

# --- Block / stand-down decision for a failing tree. ----------------------
block_or_stand_down() {
  local msg=$1 failing=$2 blocks=0
  if [[ -f "$BLOCKS_FILE" ]]; then
    blocks=$(cat "$BLOCKS_FILE" 2>/dev/null)
    [[ "$blocks" =~ ^[0-9]+$ ]] || blocks=0
  fi
  if (( blocks >= MAX_BLOCKS )); then
    # Stand down, once per failing tree: the stop is allowed and the failure
    # is recorded, not repeated on every later stop of the same tree.
    if [[ "$(cat "$STOOD_FILE" 2>/dev/null)" != "$KEY" ]]; then
      printf '%s' "$KEY" > "$STOOD_FILE" 2>/dev/null || true
      log_line "stood-down" "blocks=${blocks} failing=${failing}"
      printf 'touched-tests-gate: STOOD DOWN after %s blocked stops; affected suites still fail: %s. The failure must appear in the exit report (TESTS_UNRESOLVED) and CI will report it.\n' \
        "$blocks" "$failing" >&2
    fi
    exit 0
  fi
  blocks=$(( blocks + 1 ))
  if ! printf '%s' "$blocks" > "$BLOCKS_FILE" 2>/dev/null; then
    # Cannot count blocks, so cannot bound them: never start an unbounded loop.
    printf 'touched-tests-gate: cannot write %s; not blocking. Affected suites fail: %s\n' "$BLOCKS_FILE" "$failing" >&2
    log_line "unbounded-refused" "failing=${failing}"
    exit 0
  fi
  {
    printf 'touched-tests-gate: do not finish yet (block %s/%s). The test suites your change affects fail locally; CI would fail the same way about 13 minutes after the push.\n' "$blocks" "$MAX_BLOCKS"
    printf '%s\n' "$msg"
    printf 'Fix the code (never the test, never a skip), rerun the failing suites, then finish.\n'
    if (( blocks >= MAX_BLOCKS )); then
      printf 'This is the last block. If you cannot fix them now, say why in your final message and add this line to your EXIT_REPORT: TESTS_UNRESOLVED: %s\n' "$failing"
    fi
  } >&2
  exit 2
}

if [[ -f "$CACHE_FILE" ]]; then
  STATUS=$(head -n 1 "$CACHE_FILE" 2>/dev/null)
  case "$STATUS" in
    pass)
      rm -f "$BLOCKS_FILE" "$STOOD_FILE" 2>/dev/null || true
      exit 0 ;;
    deferred) exit 0 ;;
    fail)
      FAILING=$(sed -n '2p' "$CACHE_FILE" 2>/dev/null)
      block_or_stand_down "$(sed -n '3,$p' "$CACHE_FILE" 2>/dev/null)" "$FAILING" ;;
  esac
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/touched-tests-XXXXXX") || exit 0
trap 'rm -rf "$WORK"' EXIT
# Full runner logs outlive this run (the block message points at them); a day's worth is kept.
RUN_LOGS="$STATE_DIR/logs"
mkdir -p "$RUN_LOGS" 2>/dev/null || RUN_LOGS="$WORK"
find "$RUN_LOGS" -type f -name '*.log' -mtime +1 -exec rm -f {} + 2>/dev/null || true

defer() {
  printf 'deferred\n%s\n' "$1" > "$CACHE_FILE" 2>/dev/null || true
  log_line "deferred-to-ci" "$1"
  exit 0
}

START=$SECONDS
remaining() { echo $(( CAP - (SECONDS - START) )); }

# run_bounded SECS IN OUT ERR CMD...  — rc of CMD, or 124 when SECS ran out.
# IN is explicit: a background job in a non-interactive shell reads /dev/null.
# A TERM lets the runners kill their own suites; KILL follows a second later.
run_bounded() {
  local secs=$1 in=$2 out=$3 err=$4 pid ticks=0
  shift 4
  (( secs > 0 )) || return 124
  "$@" < "$in" > "$out" 2> "$err" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if (( ticks >= secs * 10 )); then
      kill -TERM "$pid" 2>/dev/null
      sleep 1
      kill -KILL "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 0.1
    ticks=$(( ticks + 1 ))
  done
  wait "$pid"
}

# --- Selection. ----------------------------------------------------------
printf '%s\n' "$CHANGED" > "$WORK/changed"
run_bounded "$(remaining)" "$WORK/changed" "$WORK/selection" "$WORK/selector.err" \
  bash "$SELECTOR"
SEL_RC=$?
(( SEL_RC == 124 )) && defer "selector reached the ${CAP}s cap"
(( SEL_RC == 0 )) || defer "selector exited ${SEL_RC}"
grep -Fxq '# end-of-selection' "$WORK/selection" || defer "selector output truncated"
grep -Fxq 'ALL' "$WORK/selection" && defer "selector answered ALL: $(sed -n 's/^# reason: //p' "$WORK/selection" | head -n 1)"

BASH_SEL=$(grep -E '\.test\.sh$' "$WORK/selection" | grep -v '^#')
PY_ALL=$(grep -E '(^|/)tests/test_[^/]*\.py$' "$WORK/selection" | grep -v '^#')

# Python: only modules the change names directly (see header).
PY_SEL=""
if [[ -n "$PY_ALL" ]] && command -v python3 >/dev/null 2>&1 && [[ -f "$PY_RUNNER" ]]; then
  while IFS= read -r m; do
    [[ -n "$m" ]] || continue
    hit=0
    while IFS= read -r p; do
      [[ -n "$p" ]] || continue
      is_docs "$p" && continue
      if [[ "$p" == "$m" ]] || grep -Fq -- "$(basename "$p")" "$ROOT/$m" 2>/dev/null; then
        hit=1; break
      fi
    done <<<"$CHANGED"
    (( hit == 1 )) && PY_SEL="${PY_SEL}${m}"$'\n'
  done <<<"$PY_ALL"
fi

# --- Estimate against the cap from the recorded weights. -----------------
WEIGHTS="$ROOT/.github/hook-test-weights.tsv"
JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || JOBS=2
PY_WEIGHT="${CLAUDE_TOUCHED_TESTS_PY_WEIGHT:-15}"
[[ "$PY_WEIGHT" =~ ^[0-9]+$ ]] || PY_WEIGHT=15
# Prints "<kept-bash-suites>" lines, then a "#slow <suite>" line per suite over
# the cap, then "#est <seconds>" (pool sum / jobs + python serially).
ESTIMATE=$(
  { printf '%s\n' "$BASH_SEL" | sed '/^$/d; s/^/B\t/'
    printf '%s' "$PY_SEL" | sed '/^$/d; s/^/P\t/'; } |
  LC_ALL=C awk -F'\t' -v W="$WEIGHTS" -v CAP="$CAP" -v JOBS="$JOBS" -v PYW="$PY_WEIGHT" '
    BEGIN {
      n = 0
      while ((getline line < W) > 0) {
        if (line ~ /^#/) continue
        split(line, f, "\t")
        if (f[1] ~ /^[0-9]+$/ && f[2] != "") { w[f[2]] = f[1]; vals[++n] = f[1] }
      }
      # median of the recorded weights (default for an unrecorded suite)
      for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (vals[j] + 0 < vals[i] + 0) { t = vals[i]; vals[i] = vals[j]; vals[j] = t }
      med = (n > 0) ? vals[int((n + 1) / 2)] : 10
    }
    {
      s = (($2 in w) ? w[$2] : ($1 == "P" ? PYW : med)) + 0
      if (s > CAP) { print "#slow " $2; next }
      print $1 "\t" $2
      if ($1 == "P") py += s; else pool += s
    }
    END { printf "#est %d\n", pool / JOBS + py + 0.5 }')
EST=$(printf '%s\n' "$ESTIMATE" | sed -n 's/^#est //p')
SLOW=$(printf '%s\n' "$ESTIMATE" | sed -n 's/^#slow //p' | tr '\n' ' ')
RUN_BASH=$(printf '%s\n' "$ESTIMATE" | sed -n 's/^B	//p')
RUN_PY=$(printf '%s\n' "$ESTIMATE" | sed -n 's/^P	//p')
[[ "$EST" =~ ^[0-9]+$ ]] || EST=0
(( EST > $(remaining) )) && defer "estimated ${EST}s exceeds the ${CAP}s cap"
[[ -n "$SLOW" ]] && log_line "deferred-to-ci" "slow suites left to CI: ${SLOW% }"

if [[ -z "$RUN_BASH" && -z "$RUN_PY" ]]; then
  printf 'pass\nno affected suite to run locally\n' > "$CACHE_FILE" 2>/dev/null || true
  rm -f "$BLOCKS_FILE" "$STOOD_FILE" 2>/dev/null || true
  exit 0
fi

write_sel() { { printf '# reason: touched-tests-gate\n'; printf '%s\n' "$1"; printf '# end-of-selection\n'; } > "$2"; }

FAILED=""
TAILS=""
# A runner that could not finish defers to CI, unless an earlier runner already
# reported failures: then block on those and leave only the unfinished part to CI.
stop_or_defer() {
  [[ -n "$FAILED" ]] || defer "$1"
  log_line "partial-defer" "$1"
  TAILS="${TAILS}--- not finished, left to CI: ${1} ---"$'\n'
}
run_one() { # NAME RUNNER LIST
  local name=$1 runner=$2 list=$3 rc secs
  [[ -n "$list" ]] || return 0
  write_sel "$list" "$WORK/$name.sel"
  secs=$(remaining)
  run_bounded "$secs" /dev/null "$WORK/$name.json" "$WORK/$name.err" \
    env HOOK_TEST_SUITE_TIMEOUT=$(( secs + 30 )) RUN_TESTS_LOG_DIR="$RUN_LOGS" \
    bash "$runner" --json --only-file "$WORK/$name.sel"
  rc=$?
  case "$rc" in
    0) return 0 ;;
    124) stop_or_defer "the ${CAP}s cap was reached while running ${name} suites"; return 0 ;;
    1) ;;
    *) stop_or_defer "${name} runner exited ${rc} (not a test failure)"; return 0 ;;
  esac
  local f
  f=$(jq -r '(.failed_tests // [])[]' "$WORK/$name.json" 2>/dev/null)
  [[ -n "$f" ]] || f="(${name} runner reported a failure; see output)"
  FAILED="${FAILED}${f}"$'\n'
  TAILS="${TAILS}--- ${name} output (last ${TAIL_LINES} lines) ---"$'\n'"$(tail -n "$TAIL_LINES" "$WORK/$name.err" 2>/dev/null)"$'\n'
}
run_one hook "$HOOK_RUNNER" "$RUN_BASH"
run_one python "$PY_RUNNER" "$RUN_PY"

if [[ -z "$FAILED" ]]; then
  printf 'pass\n' > "$CACHE_FILE" 2>/dev/null || true
  rm -f "$BLOCKS_FILE" "$STOOD_FILE" 2>/dev/null || true
  exit 0
fi

FAILING=$(printf '%s' "$FAILED" | sed '/^$/d' | tr '\n' ' ' | sed 's/ $//')
MSG=$(printf 'Failing suites:\n%s\nRerun one with: bash <suite> (python: python3 -m unittest <module>)\n%s' \
  "$(printf '%s' "$FAILED" | sed '/^$/d; s/^/  - /')" "$TAILS")
{ printf 'fail\n%s\n' "$FAILING"; printf '%s\n' "$MSG"; } > "$CACHE_FILE" 2>/dev/null || true
block_or_stand_down "$MSG" "$FAILING"
