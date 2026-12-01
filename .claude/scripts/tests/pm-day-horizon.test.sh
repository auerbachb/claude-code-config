#!/usr/bin/env bash
# Tests for `/pm` day mode's usage-horizon reflex — issue #1428.
# catalog: tests — Tests `/pm` day mode's usage-horizon reflex against the real fenced bash in the skill
#
# WHAT IS UNDER TEST
#   The real fenced Bash in the PM day modules, pulled out at run time
#   by `lib/skill-bash.sh` through the `<!-- test-anchor: … -->` markers and
#   executed against a stubbed `usage-horizon.sh` and a real `session-state.sh`
#   driven by a throwaway $HOME. Nothing below is a transcription: edit the
#   skill and this suite runs the edit. Same principle as
#   `pmm-wake-step-4a.test.sh` and `pr-state-classify.test.sh`.
#
#   Six anchors, six jobs:
#     pm-day-d2-horizon-branch  D2's tick gate — verdict -> {refill, park, idle}
#     pm-day-2d6-park-claim     the REACTIVE compare-and-set park claim (#1622)
#     pm-day-2d7-park-claim     the compare-and-set single-park claim
#     pm-day-2d7-park-record    the park record, including the cause field
#     pm-day-2d7-wake-publish   the wake identity pair (armed / lost / failed / stranded)
#     pm-day-2d7-probe-fire     one bounded probe fire (resume / decrement / stop)
#
# WHY (issue #1428)
#   Day mode could only park AFTER a usage-limit kill. The pre-emptive leg fires
#   on the horizon verdict instead, which means three things have to be true and
#   none of them is visible from prose review: `unknown` must never park and must
#   never read as `clear`; exactly one park record may exist when a real kill
#   races the pre-emptive park; and the probe wake must be bounded by state, not
#   by the loop, so a restart cannot re-arm a fresh bound forever.
#
# NON-VACUITY
#   Every assertion here can fail. The verdict cases are driven through a stub
#   whose STATUS line and exit code are set per case (including a stub that does
#   not exist and one that prints garbage), and the state assertions read the
#   file back rather than trusting what a block printed — a park block that
#   printed "won" while writing nothing would pass a printed-output-only test.
#
# Requires: bash 3.2+ (macOS system bash), jq. Offline: no gh, no git, no network.
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/../../.." && pwd)"
PAUSE="$REPO_ROOT/.claude/skills/pause/SKILL.md"
PAUSE_RESUME="$REPO_ROOT/.claude/skills/pause-resume/SKILL.md"
SCHEMA="$REPO_ROOT/.claude/reference/session-state-schema.json"
DAY_MODE_DOC="$REPO_ROOT/.claude/reference/pm-day-mode.md"
WAKE_RECOVERY_DOC="$REPO_ROOT/.claude/reference/pm-day-wake-recovery.md"
SESSION_STATE_SH="$REPO_ROOT/.claude/scripts/session-state.sh"

# shellcheck source=lib/skill-bash.sh
source "$TEST_DIR/lib/skill-bash.sh"

TMP_HOME="$(mktemp -d)"
STUB_DIR="$(mktemp -d)"
# Set by the negative control at the end of the file; removed here so an early
# exit never leaves a registered worktree behind.
CTRL_ROOT=""
CTRL_DIR=""
cleanup() {
  if [[ -n "$CTRL_DIR" ]]; then
    git -C "$REPO_ROOT" worktree remove --force "$CTRL_DIR" >/dev/null 2>&1
    # `git worktree prune` takes no path — it is repository-wide, and this repo
    # routinely runs a dozen concurrent agent worktrees whose branch locks a
    # stray prune would release. `remove` above already drops our admin entry on
    # the normal path, so only reach for prune when it did not: that keeps the
    # safety net for a control directory that vanished under us without firing a
    # repo-wide sweep on every green run.
    if grep -qxF "worktree $CTRL_DIR" \
         <<<"$(git -C "$REPO_ROOT" worktree list --porcelain 2>/dev/null)"; then
      git -C "$REPO_ROOT" worktree prune >/dev/null 2>&1
    fi
  fi
  rm -rf "$TMP_HOME" "$STUB_DIR" ${CTRL_ROOT:+"$CTRL_ROOT"}
}
trap cleanup EXIT
export HOME="$TMP_HOME"
mkdir -p "$HOME/.claude/scripts"
# Fixtures install the same trusted helper locations as production.
ln -s "$REPO_ROOT/.claude/scripts/park-generation.sh" "$HOME/.claude/scripts/park-generation.sh"
ln -s "$REPO_ROOT/.claude/scripts/park-wake-publish.sh" "$HOME/.claude/scripts/park-wake-publish.sh"
ln -s "$REPO_ROOT/.claude/scripts/background-task-registry.sh" "$HOME/.claude/scripts/background-task-registry.sh"
ln -s "$REPO_ROOT/.claude/scripts/park-retire.sh" "$HOME/.claude/scripts/park-retire.sh"
STATE_FILE="$HOME/.claude/session-state.json"
REPO_KEY="auerbachb/claude-code-config"

PASS=0
FAIL=0
check_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1)); echo "ok   — $desc"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — $desc (expected '$expected', got '$actual')"
  fi
}
require_text() {
  local desc="$1" file="$2" pattern="$3"
  if grep -Eq -- "$pattern" "$file"; then
    PASS=$((PASS + 1)); echo "ok   — $desc"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — $desc (no match for /$pattern/ in $(basename "$file"))"
  fi
}
# Presence-only assertions cannot pin a value that must STOP being written; the
# #1595 deadlock is exactly that shape (the resume path restamping `-1`).
refute_text() {
  local desc="$1" file="$2" pattern="$3"
  if grep -Eq -- "$pattern" "$file"; then
    FAIL=$((FAIL + 1)); echo "FAIL — $desc (unexpected match for /$pattern/ in $(basename "$file"))"
  else
    PASS=$((PASS + 1)); echo "ok   — $desc"
  fi
}

# Extract every anchored block once; a failed extraction is fatal, never skipped
# (a suite that silently runs zero lines of skill bash passes green forever).
BLOCK_D2="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-tick.md" pm-day-d2-horizon-branch)" || exit 1
BLOCK_CLAIM="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" pm-day-2d7-park-claim)" || exit 1
BLOCK_RECORD="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" pm-day-2d7-park-record)" || exit 1
BLOCK_2D6="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" pm-day-2d6-park-claim)" || exit 1
BLOCK_RELEASE="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" pm-day-2d7-park-release)" || exit 1
BLOCK_WAKE="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" pm-day-2d7-wake-publish)" || exit 1
BLOCK_REC_SNAPSHOT="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" pm-day-park-snapshot)" || exit 1
BLOCK_REC_PREP="$(extract_skill_bash "$WAKE_RECOVERY_DOC" pm-day-wake-recovery-prepare)" || exit 1
BLOCK_REC_AUTH="$(extract_skill_bash "$WAKE_RECOVERY_DOC" pm-day-wake-recovery-authorize)" || exit 1
BLOCK_REC_PUBLISH="$(extract_skill_bash "$WAKE_RECOVERY_DOC" pm-day-wake-recovery-publish)" || exit 1
BLOCK_PROBE="$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" pm-day-2d7-probe-fire)" || exit 1

# `TaskStop` is a harness tool, not a binary, so the wake-publish block cannot
# run without a stand-in. Two shapes are needed: one that stops the Monitor
# (`lost` / `failed`) and one that cannot (`stranded`) — the block's own branch.
make_taskstop_stub() {   # make_taskstop_stub <exit-code>
  local rc="$1" stub_path="$STUB_DIR/TaskStop"
  printf '#!/usr/bin/env bash\nexit %s\n' "$rc" > "$stub_path"
  chmod +x "$stub_path"
}
make_taskstop_stub 0
export PATH="$STUB_DIR:$PATH"

# A stub standing in for usage-horizon.sh: --check prints the STATUS/REASON pair
# and exits on the documented code; --observe exits 0 whatever the verdict.
make_horizon_stub() {
  local status="$1" observe_rc="${2:-0}" path="$STUB_DIR/usage-horizon.sh"
  local rc
  case "$status" in
    clear) rc=0 ;; approaching) rc=1 ;; critical) rc=2 ;; *) rc=3 ;;
  esac
  cat > "$path" <<STUB
#!/usr/bin/env bash
case "\$1" in
  --observe) exit $observe_rc ;;
  --check)   printf 'STATUS=%s\nREASON=%s\n' "$status" "stub"; exit $rc ;;
esac
exit 4
STUB
  chmod +x "$path"
  echo "$path"
}

# Run the D2 gate with a given stub path and reading, return its printed fields.
run_d2() {
  local horizon_sh="$1" remaining="${2:-}" limit="${3:-}"
  USAGE_HORIZON_SH="$horizon_sh" HORIZON_REMAINING="$remaining" HORIZON_LIMIT="$limit" \
    bash -c "$BLOCK_D2" 2>/dev/null
}
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1; }

# Parse a `…Z` timestamp to epoch on both date flavours. The `-u` on the BSD
# fallback is load-bearing and was found by this suite: without it macOS reads
# the Z timestamp as LOCAL time, so on an ET machine every park measures four
# hours long — the failure mode is a wrong number, not an error, which is
# exactly the try-both trap `date`/`stat` chains keep setting.
iso_to_epoch() {
  date -u -d "$1" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" '+%s'
}

seed_day_state() {
  # A day block shaped like 2D.2's init write, with no park recorded.
  jq -n --arg k "$REPO_KEY" '{repos: {($k): {day: {
      active: true, parked_until: null, limit_kind: null, limit_cause: null,
      park_claim_token: null,
      limit_probe_fires_remaining: null, limit_resume_task_id: null,
      limit_resume_generation: null, consecutive_limit_hits: 0}}}}' > "$STATE_FILE"
}
day_get() { jq -r --arg k "$REPO_KEY" ".repos[\$k].day.$1" "$STATE_FILE"; }
seed_completed_park() {
  seed_day_state
  jq --arg k "$REPO_KEY" --arg cause "${1:-preemptive}" '
    .repos[$k].day.parked_until="2026-11-08T17:00:00Z" |
    .repos[$k].day.limit_cause=$cause |
    .repos[$k].day.limit_kind="rolling_window" |
    .repos[$k].day.limit_probe_fires_remaining=(if $cause=="preemptive" then 12 else null end)' "$STATE_FILE" > "$STATE_FILE.seed" && mv "$STATE_FILE.seed" "$STATE_FILE"
}


# ---------------------------------------------------------------------------
echo "== D2 tick-branch matrix (AC 1) =="
# ---------------------------------------------------------------------------

OUT=$(run_d2 "$(make_horizon_stub clear)" 900000 1000000)
check_eq "clear: verdict"        "clear" "$(field "$OUT" HORIZON_STATUS)"
check_eq "clear: refill allowed" "true"  "$(field "$OUT" HORIZON_REFILL_OK)"
check_eq "clear: no park"        "false" "$(field "$OUT" HORIZON_PARK)"
check_eq "clear: no idle reason" ""      "$(field "$OUT" HORIZON_IDLE_REASON)"

OUT=$(run_d2 "$(make_horizon_stub approaching)" 200000 1000000)
check_eq "approaching: verdict"      "approaching" "$(field "$OUT" HORIZON_STATUS)"
check_eq "approaching: refill stops" "false"       "$(field "$OUT" HORIZON_REFILL_OK)"
check_eq "approaching: never parks"  "false"       "$(field "$OUT" HORIZON_PARK)"
check_eq "approaching: idle reason"  "paused (horizon approaching)" "$(field "$OUT" HORIZON_IDLE_REASON)"

OUT=$(run_d2 "$(make_horizon_stub critical)" 50000 1000000)
check_eq "critical: verdict"      "critical" "$(field "$OUT" HORIZON_STATUS)"
check_eq "critical: refill stops" "false"    "$(field "$OUT" HORIZON_REFILL_OK)"
check_eq "critical: parks"        "true"     "$(field "$OUT" HORIZON_PARK)"

OUT=$(run_d2 "$(make_horizon_stub unknown)" 50000 1000000)
check_eq "unknown: verdict"      "unknown" "$(field "$OUT" HORIZON_STATUS)"
check_eq "unknown: refill stops" "false"   "$(field "$OUT" HORIZON_REFILL_OK)"
check_eq "unknown: NEVER parks"  "false"   "$(field "$OUT" HORIZON_PARK)"

# Degraded inputs all land on unknown, and unknown is never clear. Each of these
# would be a fail-open if the branch tested `!= critical` instead of matching
# the three known verdicts explicitly.
OUT=$(run_d2 "$STUB_DIR/does-not-exist.sh" 50000 1000000)
check_eq "missing script: unknown"    "unknown" "$(field "$OUT" HORIZON_STATUS)"
check_eq "missing script: no refill"  "false"   "$(field "$OUT" HORIZON_REFILL_OK)"
check_eq "missing script: no park"    "false"   "$(field "$OUT" HORIZON_PARK)"

OUT=$(run_d2 "" 50000 1000000)
check_eq "unresolved helper: unknown" "unknown" "$(field "$OUT" HORIZON_STATUS)"
check_eq "unresolved helper: no park" "false"   "$(field "$OUT" HORIZON_PARK)"

GARBAGE="$STUB_DIR/garbage.sh"
printf '#!/usr/bin/env bash\necho "Review limit reached"\nexit 0\n' > "$GARBAGE"; chmod +x "$GARBAGE"
OUT=$(run_d2 "$GARBAGE" 50000 1000000)
check_eq "garbage output: unknown"      "unknown" "$(field "$OUT" HORIZON_STATUS)"
check_eq "garbage output: not clear"    "false"   "$(field "$OUT" HORIZON_REFILL_OK)"

# A --check that prints STATUS=clear but exits 3 must still be read as clear:
# the verdict comes from the STATUS line, which is what the script documents.
# (--observe still succeeds here — the clamp above is about observe, not check.)
MIXED="$STUB_DIR/mixed.sh"
printf '#!/usr/bin/env bash\ncase "$1" in --observe) exit 0 ;; esac\nprintf "STATUS=clear\\nREASON=x\\n"\nexit 3\n' > "$MIXED"; chmod +x "$MIXED"
OUT=$(run_d2 "$MIXED" 900000 1000000)
check_eq "STATUS line drives the verdict" "clear" "$(field "$OUT" HORIZON_STATUS)"

# A failed observe (write/lock error) must clamp to unknown rather than trust a
# stored verdict this turn's reading never reached. The stub deliberately says
# `clear` on --check: the counter only falls during a session, so a stale reading
# is optimistic, and this is the one direction that can green-light a dying board.
OUT=$(run_d2 "$(make_horizon_stub clear 5)" 50000 1000000)
check_eq "failed observe clamps to unknown"   "unknown" "$(field "$OUT" HORIZON_STATUS)"
check_eq "failed observe does not refill"     "false"   "$(field "$OUT" HORIZON_REFILL_OK)"
check_eq "failed observe does not park"       "false"   "$(field "$OUT" HORIZON_PARK)"
# A lock timeout is the same story with a different code.
OUT=$(run_d2 "$(make_horizon_stub clear 6)" 50000 1000000)
check_eq "observe lock timeout clamps too"    "unknown" "$(field "$OUT" HORIZON_STATUS)"
# ...but a SUCCESSFUL observe still reads the verdict through.
OUT=$(run_d2 "$(make_horizon_stub clear 0)" 900000 1000000)
check_eq "successful observe reads through"   "clear"   "$(field "$OUT" HORIZON_STATUS)"

# No reading in context at all (empty HORIZON_REMAINING) must not invent one.
OUT=$(run_d2 "$(make_horizon_stub unknown)" "" "")
check_eq "no reading: unknown"  "unknown" "$(field "$OUT" HORIZON_STATUS)"
check_eq "no reading: no park"  "false"   "$(field "$OUT" HORIZON_PARK)"

# ---------------------------------------------------------------------------
echo "== 2D.7 park claim + park record (AC 2, AC 4) =="
# ---------------------------------------------------------------------------

run_claim() {
  local reset_epoch="${1:-}"
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    HORIZON_RESET_EPOCH="$reset_epoch" PROBE_CADENCE_MIN=30 PROBE_MAX_FIRES=12 \
    bash -c "$BLOCK_CLAIM" 2>/dev/null
}

seed_day_state
OUT=$(run_claim)
check_eq "claim on a clean board wins" "PARK_CLAIM=won" "$(printf '%s\n' "$OUT" | tail -1)"
PARKED_UNTIL="$(day_get parked_until)"
if [[ "$PARKED_UNTIL" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
  PASS=$((PASS + 1)); echo "ok   — claim persisted an ISO parked_until ($PARKED_UNTIL)"
else
  FAIL=$((FAIL + 1)); echo "FAIL — claim did not persist an ISO parked_until (got '$PARKED_UNTIL')"
fi
# The unknown-reset bound is cadence x fires ahead — 6h at the defaults.
NOW_E=$(date -u +%s)
PARK_E=$(iso_to_epoch "$PARKED_UNTIL")
DELTA=$(( PARK_E - NOW_E ))
if (( DELTA > 21000 && DELTA <= 21600 )); then
  PASS=$((PASS + 1)); echo "ok   — unknown reset parks to the probe bound (~6h; ${DELTA}s)"
else
  FAIL=$((FAIL + 1)); echo "FAIL — probe bound out of range (${DELTA}s, expected ~21600)"
fi

# A reactive park already on the board: the pre-emptive claim must LOSE and
# must not overwrite the reactive timestamp. This is the double-park guard.
seed_day_state
jq --arg k "$REPO_KEY" '.repos[$k].day.parked_until="2026-08-28T04:00:00Z"
  | .repos[$k].day.limit_cause="reactive"' "$STATE_FILE" > "$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"
OUT=$(run_claim)
check_eq "claim loses to an existing park" "PARK_CLAIM=lost" "$(printf '%s\n' "$OUT" | tail -1)"
check_eq "reactive park survives the loss"  "2026-08-28T04:00:00Z" "$(day_get parked_until)"
check_eq "reactive cause survives the loss" "reactive" "$(day_get limit_cause)"

# A known reset time is used verbatim rather than the probe bound.
seed_day_state
KNOWN=$(( $(date -u +%s) + 3600 ))
OUT=$(run_claim "$KNOWN")
check_eq "known reset: claim wins" "PARK_CLAIM=won" "$(printf '%s\n' "$OUT" | tail -1)"
PARK_E=$(iso_to_epoch "$(day_get parked_until)")
check_eq "known reset used verbatim" "$KNOWN" "$PARK_E"

# A past/garbage reset epoch falls back to the probe bound rather than parking
# into the past (which would read as "not parked" everywhere downstream).
seed_day_state
OUT=$(run_claim "$(( $(date -u +%s) - 500 ))")
PARK_E=$(iso_to_epoch "$(day_get parked_until)")
if (( PARK_E > $(date -u +%s) + 21000 )); then
  PASS=$((PASS + 1)); echo "ok   — past reset epoch falls back to the probe bound"
else
  FAIL=$((FAIL + 1)); echo "FAIL — past reset epoch was used as the park time"
fi

# The claim now mints an identity for itself (#1596); everything downstream of
# Step 1 compares against it, so the suite has to carry it exactly as Steps 2
# and 3 do.
claim_token() { printf '%s\n' "$1" | sed -n 's/^PARK_CLAIM_TOKEN=//p' | head -1; }

# Win a claim and hand back its token — the precondition for record and release.
claim_and_token() {   # claim_and_token [reset_epoch]
  claim_token "$(run_claim "${1:-}")"
}

run_record() {
  local reset_known="$1" token="${2-}"
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    PARK_RESET_KNOWN="$reset_known" PROBE_MAX_FIRES=12 NEW_HITS=1 \
    PARK_CLAIM_TOKEN="$token" \
    bash -c "$BLOCK_RECORD" 2>/dev/null
}

run_release() {   # run_release <token>
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    PARK_CLAIM_TOKEN="${1-}" bash -c "$BLOCK_RELEASE" 2>/dev/null
}

seed_day_state
CLAIM_TOK="$(claim_and_token)"
if [[ "$CLAIM_TOK" =~ ^park-[0-9]{8}T[0-9]{6}Z-[0-9]+-[0-9a-f]+$ ]]; then
  PASS=$((PASS + 1)); echo "ok   — claim mints a unique claim token ($CLAIM_TOK)"
else
  FAIL=$((FAIL + 1)); echo "FAIL — claim minted no usable token (got '$CLAIM_TOK')"
fi
# Uniqueness is the property the token exists for, and neither of the first two
# halves can supply it: a reused PID inside the same second agrees on both, which
# is exactly the collision the nonce has to close (#1656 review). Mint a second
# claim and compare the NONCE halves — this harness runs each claim in its own
# `bash -c`, so `$$` differs here and comparing whole tokens would pass on the
# PID alone, proving nothing about the nonce.
UNIQ_TOK_A="$CLAIM_TOK"
seed_day_state
UNIQ_TOK_B="$(claim_and_token)"
if [[ -n "$UNIQ_TOK_B" && "${UNIQ_TOK_A##*-}" != "${UNIQ_TOK_B##*-}" ]]; then
  PASS=$((PASS + 1)); echo "ok   — same-second claims mint different nonces"
else
  FAIL=$((FAIL + 1))
  echo "FAIL — same-second nonces collided ('${UNIQ_TOK_A##*-}' vs '${UNIQ_TOK_B##*-}')"
fi
# Control: the nonce carries real entropy rather than one 15-bit `$RANDOM` draw.
# BOTH documented paths render 16 lowercase hex chars — 8 bytes of /dev/urandom,
# or the four `%04x`-formatted `$RANDOM` draws it falls back to — so this asserts
# the shape itself rather than a floor that only one path clears. A single
# `${RANDOM}` — the pre-#1656 shape — is at most 5 decimal digits and fails both
# the width and the hex class, so the check cannot pass vacuously against the
# old token.
UNIQ_NONCE_A="${UNIQ_TOK_A##*-}"
if [[ "$UNIQ_NONCE_A" =~ ^[0-9a-f]{16}$ ]]; then
  PASS=$((PASS + 1)); echo "ok   — control: the nonce is 16 hex chars, not a single \$RANDOM draw"
else
  FAIL=$((FAIL + 1))
  echo "FAIL — control: nonce '${UNIQ_TOK_A##*-}' is not the documented 16-hex-char shape"
fi
# The fallback is only reachable with an unreadable /dev/urandom, which this
# harness cannot produce — so assert the documented expression directly, and
# prove the assertion has teeth by running the pre-fix three-decimal shape
# through the same predicate.
FALLBACK_NONCE=$(printf '%04x%04x%04x%04x' "${RANDOM:-0}" "${RANDOM:-0}" "${RANDOM:-0}" "${RANDOM:-0}")
if [[ "$FALLBACK_NONCE" =~ ^[0-9a-f]{16}$ ]]; then
  PASS=$((PASS + 1)); echo "ok   — the \$RANDOM fallback matches the same 16-hex-char shape"
else
  FAIL=$((FAIL + 1))
  echo "FAIL — fallback nonce '$FALLBACK_NONCE' does not match the urandom shape"
fi
# The fallback branch is unreachable in this harness, so the line above models the
# skill's expression rather than running it. Anchor the model to the source, or a
# changed SKILL.md fallback leaves this suite green while asserting nothing.
require_text "the documented fallback is the four-draw %04x form this shape check models" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" \
  '%04x%04x%04x%04x'
OLD_FALLBACK_NONCE="${RANDOM:-0}${RANDOM:-0}${RANDOM:-0}"
if [[ ! "$OLD_FALLBACK_NONCE" =~ ^[0-9a-f]{16}$ ]]; then
  PASS=$((PASS + 1)); echo "ok   — control: the pre-fix three-decimal fallback fails that shape"
else
  FAIL=$((FAIL + 1))
  echo "FAIL — control: three-decimal fallback '$OLD_FALLBACK_NONCE' passed, so the shape check is vacuous"
fi
# Restore the state the rest of this section asserts against.
seed_day_state
CLAIM_TOK="$(claim_and_token)"
check_eq "claim persists its token"       "$CLAIM_TOK"     "$(day_get park_claim_token)"
check_eq "claim persists rolling_window"  "rolling_window" "$(day_get limit_kind)"
GEN_BEFORE_RECORD=$(day_get park_generation)
check_eq "record: writes on a park it still owns" "PARK_RECORD=written" "$(run_record false "$CLAIM_TOK" | tail -1)"
check_eq "record: retires the claim token" "null" "$(day_get park_claim_token)"
check_eq "record: durable generation survives completion" "$GEN_BEFORE_RECORD" "$(day_get park_generation)"
if [[ "$GEN_BEFORE_RECORD" =~ ^parkgen-[0-9a-f]{32}$ ]]; then
  PASS=$((PASS + 1)); echo "ok   — preemptive claim minted strong durable identity"
else FAIL=$((FAIL + 1)); echo "FAIL — preemptive claim durable identity"; fi
check_eq "record: rolling_window kind"   "rolling_window" "$(day_get limit_kind)"
check_eq "record: cause is preemptive"   "preemptive"     "$(day_get limit_cause)"
check_eq "record: probe bound persisted" "12"             "$(day_get limit_probe_fires_remaining)"
check_eq "record: thrash counter"        "1"              "$(day_get consecutive_limit_hits)"
check_eq "record: refill.paused untouched" "null" "$(jq -r --arg k "$REPO_KEY" '.repos[$k].refill // "null"' "$STATE_FILE")"

seed_day_state
run_record true "$(claim_and_token "$(( $(date -u +%s) + 3600 ))")" >/dev/null
check_eq "known reset: no probe bound" "null" "$(day_get limit_probe_fires_remaining)"
check_eq "known reset: still preemptive" "preemptive" "$(day_get limit_cause)"

# A lost token is a bug, not a supersession, and the two demand opposite
# handling — so it must NOT report `superseded` (which would end the sub-step
# silently, leaving Step 1's claim standing with nothing to finish or undo it).
seed_day_state
LIVE_TOK="$(claim_and_token)"
TOKENLESS_OUT="$(run_record false "")"
check_eq "record: an empty token fails closed" "PARK_RECORD=error rc=token" "$(printf '%s\n' "$TOKENLESS_OUT" | tail -1)"
check_eq "token guard: no cause written"  "null"       "$(day_get limit_cause)"
check_eq "token guard: the live claim survives" "$LIVE_TOK" "$(day_get park_claim_token)"
printf '%s\n' "$TOKENLESS_OUT" > "$STUB_DIR/tokenless.out"
refute_text "token guard: never reported as superseded" "$STUB_DIR/tokenless.out" 'PARK_RECORD=superseded'

# Winning the Step 1 claim is not a licence to finish: a real kill can take the
# park during the shutdown that sits between the two. The completion path must
# then write NOTHING — otherwise it overwrites the reactive winner's cause and
# probe bound, and goes on to arm a second wake over its identity.
# The reactive claim retires our token in the same write that takes the slot
# (#1596), so the record we come back to finish holds a null token, not ours.
jq -n --arg k "$REPO_KEY" '{repos: {($k): {day: {parked_until: "2026-08-28T04:00:00Z",
  limit_kind: "rolling_window", limit_cause: "reactive", limit_probe_fires_remaining: null,
  park_claim_token: null,
  limit_resume_task_id: "reactive-task", limit_resume_generation: "limit-gen-1",
  consecutive_limit_hits: 2}}}}' > "$STATE_FILE"
check_eq "record: stands down when superseded mid-shutdown" "PARK_RECORD=superseded" \
  "$(run_record false "park-20260828T033000Z-1234-5" | tail -1)"
check_eq "superseded: reactive cause survives"      "reactive"       "$(day_get limit_cause)"
check_eq "superseded: reactive wake survives"       "reactive-task"  "$(day_get limit_resume_task_id)"
check_eq "superseded: no probe bound written"       "null"           "$(day_get limit_probe_fires_remaining)"
check_eq "superseded: thrash counter not rewritten" "2"              "$(day_get consecutive_limit_hits)"

# Publication is itself a compare-and-set, so two paths arming at once cannot
# both own the wake slot — the loser stops its own Monitor instead of orphaning
# the winner's. (Read-before-arm would leave a window for exactly that.)
seed_day_state
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.limit_resume_task_id=\"reactive-task\"" >/dev/null
PUB_RC=0
"$SESSION_STATE_SH" --cas ".repos[\"$REPO_KEY\"].day.limit_resume_task_id=\"probe-task\"" \
  --expect null >/dev/null 2>&1 || PUB_RC=$?
check_eq "wake publish loses to an armed wake" "7" "$PUB_RC"
check_eq "armed wake identity survives" "reactive-task" "$(day_get limit_resume_task_id)"

# ---------------------------------------------------------------------------
echo "== 2D.6 reactive park claim (#1622) =="
# ---------------------------------------------------------------------------
# The reactive path used to write its record with a plain --set batch, guarded
# only by an application-level TaskStop-then-overwrite sequence. It now claims
# `limit_cause` by compare-and-set composed with the same writes, so the two
# directions of the race are symmetric: whoever claims the cause first owns the
# record, and the loser adopts rather than overwriting.

run_2d6() {   # run_2d6 [new_hits]
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    PARKED_UNTIL="2026-08-28T04:00:00Z" LIMIT_KIND="rolling_window" \
    NEW_HITS="${1-1}" bash -c "$BLOCK_2D6" 2>/dev/null
}

seed_day_state
check_eq "2D.6: claims a clean board" "PARK_CLAIM=won" "$(run_2d6 | tail -1)"
check_eq "2D.6: cause is reactive"        "reactive"             "$(day_get limit_cause)"
check_eq "2D.6: parked_until persisted"   "2026-08-28T04:00:00Z" "$(day_get parked_until)"
check_eq "2D.6: kind persisted"           "rolling_window"       "$(day_get limit_kind)"
check_eq "2D.6: no probe bound"           "null"                 "$(day_get limit_probe_fires_remaining)"
check_eq "2D.6: thrash counter written"   "1"                    "$(day_get consecutive_limit_hits)"
check_eq "2D.6: wake id starts null"      "null"                 "$(day_get limit_resume_task_id)"
check_eq "2D.6: claim token starts null"  "null"                 "$(day_get park_claim_token)"
check_eq "2D.6: refill.paused untouched"  "null" "$(jq -r --arg k "$REPO_KEY" '.repos[$k].refill // "null"' "$STATE_FILE")"

# A pre-emptive park already holds the slot AND has armed its wake. The reactive
# path must adopt it: no overwrite of the timestamp, the cause, the probe bound
# or the counter, and — the #1622 point — no nulling of the live wake identity.
jq -n --arg k "$REPO_KEY" '{repos: {($k): {day: {parked_until: "2026-08-28T09:00:00Z",
  limit_kind: "rolling_window", limit_cause: "preemptive", limit_probe_fires_remaining: 12,
  limit_resume_task_id: "probe-task", limit_resume_generation: "probe-gen-1",
  consecutive_limit_hits: 2}}}}' > "$STATE_FILE"
check_eq "2D.6: adopts an existing park" "PARK_CLAIM=adopted" "$(run_2d6 3 | tail -1)"
check_eq "adopted: cause survives"          "preemptive"           "$(day_get limit_cause)"
check_eq "adopted: parked_until survives"   "2026-08-28T09:00:00Z" "$(day_get parked_until)"
check_eq "adopted: probe bound survives"    "12"                   "$(day_get limit_probe_fires_remaining)"
check_eq "adopted: thrash counter survives" "2"                    "$(day_get consecutive_limit_hits)"
check_eq "adopted: the live wake is NOT stranded" "probe-task"     "$(day_get limit_resume_task_id)"
check_eq "adopted: its generation survives too"   "probe-gen-1"    "$(day_get limit_resume_generation)"

# An unset/garbage NEW_HITS is fail-closed, not a park with an empty counter:
# writing "" there would be coerced back to a reset streak on the next read, so
# MAX_LIMIT_HITS could never bite.
seed_day_state
check_eq "2D.6: a non-numeric NEW_HITS fails closed" "PARK_CLAIM=error rc=hits" "$(run_2d6 '' | tail -1)"
check_eq "hits guard: nothing was claimed" "null" "$(day_get limit_cause)"
check_eq "hits guard: nothing was parked"  "null" "$(day_get parked_until)"

# An I/O failure is reported as an error, never as a win. A state file that is
# not writable takes session-state.sh non-zero on something other than 7.
seed_day_state
BAD_2D6_OUT=$(SESSION_STATE_SH="$STUB_DIR/does-not-exist.sh" REPO_KEY="$REPO_KEY" \
  PARKED_UNTIL="2026-08-28T04:00:00Z" LIMIT_KIND="rolling_window" NEW_HITS=1 \
  bash -c "$BLOCK_2D6" 2>/dev/null | tail -1)
case "$BAD_2D6_OUT" in
  "PARK_CLAIM=error rc="*) PASS=$((PASS + 1)); echo "ok   — 2D.6: an unusable helper is an error, not a win ($BAD_2D6_OUT)" ;;
  *) FAIL=$((FAIL + 1)); echo "FAIL — 2D.6 reported '$BAD_2D6_OUT' when the helper could not run" ;;
esac
check_eq "helper failure: nothing was claimed" "null" "$(day_get limit_cause)"

# A 2D.7 claim caught mid-assembly is exactly the state the reactive path may
# land on, and the #1596 point is that winning the slot RETIRES that claim's
# token in the same atomic write — otherwise the claim goes on to finish over
# the record this write just created.
seed_day_state
INFLIGHT_TOK="$(claim_and_token)"
check_eq "2D.6: an in-flight claim loses the cause compare" "PARK_CLAIM=won" "$(run_2d6 | tail -1)"
check_eq "2D.6: the in-flight claim token is retired" "null" "$(day_get park_claim_token)"
check_eq "2D.6: the reactive record is the survivor"  "reactive" "$(day_get limit_cause)"
# ...and the retired claim can no longer finish or release over it.
check_eq "retired claim: its finalisation stands down" "PARK_RECORD=superseded" \
  "$(run_record false "$INFLIGHT_TOK" | tail -1)"
check_eq "retired claim: its release stands down"      "PARK_RELEASE=superseded" \
  "$(run_release "$INFLIGHT_TOK" | tail -1)"
check_eq "retired claim: reactive park intact"  "2026-08-28T04:00:00Z" "$(day_get parked_until)"
check_eq "retired claim: reactive cause intact" "reactive"             "$(day_get limit_cause)"

# ---------------------------------------------------------------------------
echo "== Stale release vs. a REUSED slot (#1596) =="
# ---------------------------------------------------------------------------
# The interleaving the ticket describes: our claim opens, is released, and the
# slot is re-claimed pre-emptively — then OUR release finally fires. Under the
# old `--cas limit_cause=null --expect null` gate the cause is null in both
# claims' assembly windows, so the stale release matched and cleared a live
# park. The token has no such collision: it is a different VALUE, not a shared
# null.

seed_day_state
TOK_1="$(claim_and_token)"
check_eq "reuse: first claim released cleanly" "PARK_RELEASE=released" "$(run_release "$TOK_1" | tail -1)"
check_eq "reuse: release cleared parked_until" "null" "$(day_get parked_until)"
check_eq "reuse: release cleared the kind"     "null" "$(day_get limit_kind)"
check_eq "reuse: release retired the token"    "null" "$(day_get park_claim_token)"
check_eq "reuse: owned abort retired durable generation" "null" "$(day_get park_generation)"

TOK_2="$(claim_and_token)"
if [[ -n "$TOK_2" && "$TOK_2" != "$TOK_1" ]]; then
  PASS=$((PASS + 1)); echo "ok   — reuse: the second claim minted a DIFFERENT token"
else
  FAIL=$((FAIL + 1)); echo "FAIL — reuse: second claim token '$TOK_2' did not differ from '$TOK_1'"
fi
REUSED_UNTIL="$(day_get parked_until)"

# The stale release from claim 1 arrives late. Every assertion below is paired
# with a state read, per this file's non-vacuity rule: a status line alone
# cannot show that nothing was cleared.
check_eq "stale release: stands down on a reused slot" "PARK_RELEASE=superseded" \
  "$(run_release "$TOK_1" | tail -1)"
check_eq "stale release: reused claim token untouched" "$TOK_2"        "$(day_get park_claim_token)"
check_eq "stale release: reused parked_until untouched" "$REUSED_UNTIL" "$(day_get parked_until)"
check_eq "stale release: reused kind untouched"        "rolling_window" "$(day_get limit_kind)"
check_eq "stale release: reused probe sentinel untouched" "-1"          "$(day_get limit_probe_fires_remaining)"

# Stale FINALISATION on the same reused slot: it must write nothing either,
# otherwise the second claim's record is completed by the first claim's data.
check_eq "stale finalisation: stands down on a reused slot" "PARK_RECORD=superseded" \
  "$(run_record false "$TOK_1" | tail -1)"
check_eq "stale finalisation: no cause written"        "null"   "$(day_get limit_cause)"
check_eq "stale finalisation: no probe bound written"  "-1"     "$(day_get limit_probe_fires_remaining)"
check_eq "stale finalisation: thrash counter untouched" "0"     "$(day_get consecutive_limit_hits)"
check_eq "stale finalisation: reused claim token untouched" "$TOK_2" "$(day_get park_claim_token)"

# NEGATIVE CONTROL — the pre-fix release, keyed on `limit_cause=null`, run
# against the identical fixture. It must CLOBBER the reused slot; if it does
# not, the case above is proving nothing and the guard passes vacuously.
CONTROL_RC=0
"$SESSION_STATE_SH" --cas ".repos[\"$REPO_KEY\"].day.limit_cause=null" --expect null \
  --set ".repos[\"$REPO_KEY\"].day.parked_until=null" \
  --set ".repos[\"$REPO_KEY\"].day.limit_probe_fires_remaining=null" \
  >/dev/null 2>&1 || CONTROL_RC=$?
check_eq "control: the untokenized release MATCHES the reused slot" "0"    "$CONTROL_RC"
check_eq "control: and clears the live park it never owned"         "null" "$(day_get parked_until)"

# ---------------------------------------------------------------------------
echo "== Concurrent park race (AC 4) =="
# ---------------------------------------------------------------------------

# Two writers claim the same slot at once. Exactly one may win; the loser must
# get the distinct CAS-loss code rather than an I/O error, because the two
# demand opposite handling (stand down vs. fail closed and say so).
seed_day_state
RC_A_FILE="$STUB_DIR/rc_a"; RC_B_FILE="$STUB_DIR/rc_b"
( "$SESSION_STATE_SH" --cas ".repos[\"$REPO_KEY\"].day.parked_until=\"2026-08-28T04:00:00Z\"" \
    --expect null >/dev/null 2>&1; echo $? > "$RC_A_FILE" ) &
( "$SESSION_STATE_SH" --cas ".repos[\"$REPO_KEY\"].day.parked_until=\"2026-08-28T09:00:00Z\"" \
    --expect null >/dev/null 2>&1; echo $? > "$RC_B_FILE" ) &
wait
RC_A=$(cat "$RC_A_FILE"); RC_B=$(cat "$RC_B_FILE")
WINS=0; LOSSES=0
[[ "$RC_A" == "0" ]] && WINS=$((WINS+1)); [[ "$RC_A" == "7" ]] && LOSSES=$((LOSSES+1))
[[ "$RC_B" == "0" ]] && WINS=$((WINS+1)); [[ "$RC_B" == "7" ]] && LOSSES=$((LOSSES+1))
check_eq "concurrent claims: exactly one wins" "1" "$WINS"
check_eq "concurrent claims: loser gets CAS-loss 7" "1" "$LOSSES"
PARKED_NOW="$(day_get parked_until)"
if [[ "$PARKED_NOW" == "2026-08-28T04:00:00Z" || "$PARKED_NOW" == "2026-08-28T09:00:00Z" ]]; then
  PASS=$((PASS + 1)); echo "ok   — exactly one park record landed ($PARKED_NOW)"
else
  FAIL=$((FAIL + 1)); echo "FAIL — park slot holds neither claim ('$PARKED_NOW')"
fi

# ---------------------------------------------------------------------------
echo "== Probe fire: bound, resume, stale generation (AC 3, AC 4) =="
# ---------------------------------------------------------------------------

seed_probe_state() {
  local fires="$1" generation="${2:-probe-20260828T041500Z-1234-99}"
  jq -n --arg k "$REPO_KEY" --arg g "$generation" --argjson f "$fires" \
    '{repos: {($k): {day: {active: true, parked_until: "2026-08-28T09:00:00Z",
      limit_kind: "rolling_window", limit_cause: "preemptive",
      limit_probe_fires_remaining: $f, limit_resume_task_id: "task-abc",
      limit_resume_generation: $g, consecutive_limit_hits: 1}}}}' > "$STATE_FILE"
}
run_probe() {
  local generation="$1" status="$2"
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    TICK_GENERATION="$generation" HORIZON_STATUS="$status" \
    bash -c "$BLOCK_PROBE" 2>/dev/null
}
GEN="probe-20260828T041500Z-1234-99"

seed_probe_state 12
check_eq "probe: still-critical fire continues" "PROBE=continue" "$(run_probe "$GEN" critical | tail -1)"
check_eq "probe: bound decremented"             "11"             "$(day_get limit_probe_fires_remaining)"

seed_probe_state 12
CLEAR_OUT=$(run_probe "$GEN" clear)
check_eq "probe: replenished window reserves a resume" PROBE=resume "$(printf '%s\n' "$CLEAR_OUT" | tail -1)"
CLEAR_GENERATION=$(printf '%s\n' "$CLEAR_OUT" | sed -n 's/^PROBE_RESUME_GENERATION=//p')
check_eq "probe: resume publishes the fresh exact generation" \
  "$CLEAR_GENERATION" "$(day_get limit_resume_generation)"
[[ "$CLEAR_GENERATION" =~ ^probe-resume-[0-9a-f]{32}$ ]] ||
  { echo "FAIL — a clear probe did not mint a resume generation"; exit 1; }
check_eq "probe: resume spends no fire" 12 "$(day_get limit_probe_fires_remaining)"
check_eq "the previous wake cannot spend after resume is reserved" PROBE=stale \
  "$(run_probe "$GEN" critical | tail -1)"

# `approaching` is a partial refill, not a recovery — resuming there walks back
# into the wall the thrash guard exists to prevent.
seed_probe_state 12
check_eq "probe: approaching does NOT resume" "PROBE=continue" "$(run_probe "$GEN" approaching | tail -1)"

# `unknown` must not resume any more than it may park.
seed_probe_state 12
check_eq "probe: unknown does NOT resume" "PROBE=continue" "$(run_probe "$GEN" unknown | tail -1)"

seed_probe_state 1
check_eq "probe: last fire exhausts the bound" "PROBE=exhausted" "$(run_probe "$GEN" critical | tail -1)"
check_eq "probe: bound floors at zero"         "0"               "$(day_get limit_probe_fires_remaining)"

seed_probe_state 0
check_eq "probe: spent bound stays exhausted" "PROBE=exhausted" "$(run_probe "$GEN" critical | tail -1)"

# A stale generation (superseded Monitor) must change nothing and resume nothing.
seed_probe_state 12
check_eq "probe: stale generation rejected" "PROBE=stale" "$(run_probe "probe-OLD-0000-1" clear | tail -1)"
check_eq "probe: stale fire spends no bound" "12" "$(day_get limit_probe_fires_remaining)"
check_eq "probe: stale fire leaves the park" "2026-08-28T09:00:00Z" "$(day_get parked_until)"

# A stale fire must be rejected even when the verdict says clear — the whole
# point of the token is that a superseded wake cannot resume the board.
seed_probe_state 12 "probe-CURRENT-1"
check_eq "probe: clear verdict cannot rescue a stale token" "PROBE=stale" \
  "$(run_probe "probe-OTHER-2" clear | tail -1)"

# A probe fire arriving on a REACTIVE park must never resume it. This is the
# other half of the race: 2D.6 adopts by stopping the armed wake and nulling the
# identity pair, so if that TaskStop failed and the Monitor kept ticking, the
# surviving fire meets a null generation and is rejected — no double-wake.
jq -n --arg k "$REPO_KEY" '{repos: {($k): {day: {parked_until: "2026-08-28T04:00:00Z",
  limit_kind: "rolling_window", limit_cause: "reactive",
  limit_probe_fires_remaining: null, limit_resume_task_id: null,
  limit_resume_generation: null, consecutive_limit_hits: 1}}}}' > "$STATE_FILE"
check_eq "probe fire cannot resume a reactive park" "PROBE=stale" \
  "$(run_probe "$GEN" clear | tail -1)"
check_eq "reactive park survives a surviving probe" "2026-08-28T04:00:00Z" "$(day_get parked_until)"

# An unreadable bound must stop probing rather than guess a count.
jq -n --arg k "$REPO_KEY" '{repos: {($k): {day: {limit_probe_fires_remaining: "twelve",
  limit_resume_generation: "g1", limit_resume_task_id: "t1"}}}}' > "$STATE_FILE"
check_eq "probe: non-integer bound fails closed" "PROBE=fail-closed" "$(run_probe g1 clear | tail -1)"

seed_probe_state 3
PROBE_BARRIER="$TMP_HOME/probe-barrier"
mkdir -p "$PROBE_BARRIER"
PROBE_BARRIER_HELPER="$STUB_DIR/probe-barrier-state.sh"
cat > "$PROBE_BARRIER_HELPER" <<'BARRIER'
#!/usr/bin/env bash
[[ -x "${ACTUAL_STATE_HELPER:-}" && "$ACTUAL_STATE_HELPER" != "$0" ]] || exit 2
if [[ "$1" == --get-json && ! -e "$PROBE_BARRIER/$PROBE_SIDE" ]]; then
  snapshot=$("$ACTUAL_STATE_HELPER" "$@") || exit $?
  : > "$PROBE_BARRIER/$PROBE_SIDE"
  for ((i=0; i<200; i++)); do
    if [[ -e "$PROBE_BARRIER/first" && -e "$PROBE_BARRIER/second" ]]; then
      printf '%s\n' "$snapshot"
      exit 0
    fi
    sleep 0.05
  done
  exit 6
fi
exec "$ACTUAL_STATE_HELPER" "$@"
BARRIER
chmod +x "$PROBE_BARRIER_HELPER"
run_parallel_probe() {
  local state_helper="$SESSION_STATE_SH"
  ACTUAL_STATE_HELPER="$state_helper" SESSION_STATE_SH="$PROBE_BARRIER_HELPER" \
    PROBE_BARRIER="$PROBE_BARRIER" PROBE_SIDE="$1" REPO_KEY="$REPO_KEY" \
    TICK_GENERATION="$GEN" HORIZON_STATUS="${2:-critical}" bash -c "$BLOCK_PROBE" 2>/dev/null
}
run_parallel_probe first > "$TMP_HOME/probe-first.log" & FIRST_PROBE_PID=$!
run_parallel_probe second > "$TMP_HOME/probe-second.log" & SECOND_PROBE_PID=$!
wait "$FIRST_PROBE_PID" || exit 1
wait "$SECOND_PROBE_PID" || exit 1
check_eq "first concurrent probe continues" PROBE=continue "$(tail -1 "$TMP_HOME/probe-first.log")"
check_eq "second concurrent probe retries and continues" PROBE=continue "$(tail -1 "$TMP_HOME/probe-second.log")"
check_eq "both concurrent probes consume a fire" 1 "$(day_get limit_probe_fires_remaining)"

seed_probe_state 2
rm -f "$PROBE_BARRIER/first" "$PROBE_BARRIER/second"
run_parallel_probe first > "$TMP_HOME/probe-first.log" & FIRST_PROBE_PID=$!
run_parallel_probe second > "$TMP_HOME/probe-second.log" & SECOND_PROBE_PID=$!
wait "$FIRST_PROBE_PID" || exit 1
wait "$SECOND_PROBE_PID" || exit 1
check_eq "the final two fires produce one continue and one exhaustion" \
  $'PROBE=continue\nPROBE=exhausted' \
  "$(tail -q -n 1 "$TMP_HOME/probe-first.log" "$TMP_HOME/probe-second.log" | sort)"
check_eq "the final two fires leave no usable bound" 0 "$(day_get limit_probe_fires_remaining)"

seed_probe_state 3
rm -f "$PROBE_BARRIER/first" "$PROBE_BARRIER/second"
run_parallel_probe first > "$TMP_HOME/probe-first.log" & FIRST_PROBE_PID=$!
for ((probe_wait=0; probe_wait<100; probe_wait++)); do
  [ ! -e "$PROBE_BARRIER/first" ] || break
  kill -0 "$FIRST_PROBE_PID" 2>/dev/null || break
  sleep 0.05
done
check_eq "stale probe captured its first snapshot" 0 "$(test -e "$PROBE_BARRIER/first"; echo "$?")"
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.limit_resume_task_id=\"replacement-task\"" >/dev/null
PROBE_REPLACEMENT=$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day")
: > "$PROBE_BARRIER/second"
wait "$FIRST_PROBE_PID" || exit 1
check_eq "a changed task under the old generation makes the probe stale" \
  PROBE=stale "$(tail -1 "$TMP_HOME/probe-first.log")"
check_eq "stale probe leaves the full replacement unchanged" \
  "$PROBE_REPLACEMENT" "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day")"

seed_probe_state 1
rm -f "$PROBE_BARRIER/first" "$PROBE_BARRIER/second"
run_parallel_probe first clear > "$TMP_HOME/probe-first.log" & FIRST_PROBE_PID=$!
for ((probe_wait=0; probe_wait<100; probe_wait++)); do
  [ ! -e "$PROBE_BARRIER/first" ] || break
  kill -0 "$FIRST_PROBE_PID" 2>/dev/null || break
  sleep 0.05
done
check_eq "the clear probe captured the final positive count" 0 "$(test -e "$PROBE_BARRIER/first"; echo "$?")"
check_eq "a concurrent non-clear probe spends the final count" PROBE=exhausted \
  "$(run_probe "$GEN" critical | tail -1)"
: > "$PROBE_BARRIER/second"
wait "$FIRST_PROBE_PID" || exit 1
check_eq "the clear probe cannot reserve resume after exhaustion" PROBE=exhausted \
  "$(tail -1 "$TMP_HOME/probe-first.log")"
check_eq "exhaustion leaves the prior wake generation" "$GEN" "$(day_get limit_resume_generation)"

seed_probe_state 0
check_eq "zero never resumes even with a clear window" PROBE=exhausted "$(run_probe "$GEN" clear | tail -1)"
seed_probe_state 2
ENTROPY_OUT=$(SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" TICK_GENERATION="$GEN" \
  HORIZON_STATUS=clear bash -c 'od() { return 1; }'$'\n'"$BLOCK_PROBE")
check_eq "entropy failure holds the clear probe" PROBE=fail-closed "$(printf '%s\n' "$ENTROPY_OUT" | tail -1)"
ENTROPY_BINDING=$(printf '%s\n' "$ENTROPY_OUT" | sed -n 's/^PROBE_BINDING=//p')
check_eq "entropy failure retains the exact wake for verified retirement" "task-abc $GEN" \
  "$(jq -r '[.limit_resume_task_id,.limit_resume_generation] | join(" ")' <<< "$ENTROPY_BINDING")"
check_eq "entropy failure does not spend a probe" 2 "$(day_get limit_probe_fires_remaining)"

# A confirmed stop of the previous wake cannot clear a replacement.
seed_probe_state 1
PROBE_OUT=$(run_probe "$GEN" critical)
PROBE_BINDING=$(printf '%s\n' "$PROBE_OUT" | sed -n 's/^PROBE_BINDING=//p')
BLOCK_PROBE_RETIRE=$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" pm-day-2d7-probe-retire-wake)
run_probe_retire() {
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" PROBE_BINDING="$PROBE_BINDING" \
    PROBE_STOP_RESPONSE="$1" bash -c "$BLOCK_PROBE_RETIRE" >/dev/null 2>&1
}
PROBE_RC=0
run_probe_retire '{"task_id":"other","task_type":"monitor"}' || PROBE_RC=$?
check_eq "wrong native stop proof cannot clear a wake" 4 "$PROBE_RC"
run_probe_retire '{"task_id":"task-abc","task_type":"monitor"}' || exit 1
check_eq "matching proof clears the wake identity" null "$(day_get limit_resume_generation)"
check_eq "matching proof retains the spent park" 0 "$(day_get limit_probe_fires_remaining)"
seed_probe_state 3 probe-replacement
PROBE_RC=0
run_probe_retire '{"task_id":"task-abc","task_type":"monitor"}' || PROBE_RC=$?
check_eq "old proof cannot clear a replacement" 7 "$PROBE_RC"
check_eq "replacement wake survives the old cleanup" probe-replacement "$(day_get limit_resume_generation)"
check_eq "replacement bound survives the old cleanup" 3 "$(day_get limit_probe_fires_remaining)"

BLOCK_PRIOR_HITS=$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" pm-day-2d6-prior-hits)
run_prior_hits() {
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" bash -c \
    "$BLOCK_PRIOR_HITS"$'\n''printf "NEW_HITS=%s\n" "$NEW_HITS"'
}
seed_probe_state 3
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.consecutive_limit_hits=null" >/dev/null
check_eq "absent hit count still starts at one" NEW_HITS=1 "$(run_prior_hits)"
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.consecutive_limit_hits=2" >/dev/null
check_eq "valid hit count still reaches the thrash threshold" NEW_HITS=3 "$(run_prior_hits)"
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.consecutive_limit_hits=\"2\"" >/dev/null
check_eq "legacy decimal hit count still reaches the threshold" NEW_HITS=3 "$(run_prior_hits)"
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.consecutive_limit_hits=\"\"" >/dev/null
check_eq "legacy empty hit count still starts at one" NEW_HITS=1 "$(run_prior_hits)"
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.consecutive_limit_hits=\"bad\"" >/dev/null
HITS_BEFORE=$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day")
HITS_TEST_RC=0
HITS_RESULT=$(run_prior_hits) || HITS_TEST_RC=$?
check_eq "an invalid hit count stops the top-level Bash block" 4 "$HITS_TEST_RC"
check_eq "the next command after the invalid read never runs" \
  'Parked (usage limit) — consecutive_limit_hits unreadable (rc=4); staying parked to avoid thrash. Resume manually.' "$HITS_RESULT"
check_eq "the failed count read leaves the park unchanged" \
  "$HITS_BEFORE" "$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day")"

# ---------------------------------------------------------------------------
echo "== Contract: teardown, recovery, schema, scope (AC 2, 5, 6, 7) =="
# ---------------------------------------------------------------------------

require_text "2D.7 exists as its own sub-step" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" '^### 2D\.7: Usage-horizon pre-emptive park'
require_text "2D.6 is still its own sub-step"  "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" '^### 2D\.6: Usage-limit park and wake'
require_text "critical is the only park trigger" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'Trigger:.*HORIZON_PARK=true.*critical'
require_text "park reuses the execution gate"  "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'execution-pause\.sh --activate --command pause --window-minutes'
require_text "park skips the refill.paused write" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'skipping only Step 1.s `\.refill\.paused` write'
require_text "wake never passes --resume-refill"  "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'Never pass `--resume-refill`'
require_text "probe monitor is persistent"        "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" '/pm day --probe-wake --day-generation'
require_text "probe defaults are 30m / 12 fires"  "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'CLAUDE_HORIZON_PROBE_CADENCE_MINUTES'
require_text "probe fire bound knob documented"   "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'CLAUDE_HORIZON_PROBE_MAX_FIRES'
# A zero cadence would make the Monitor's `sleep 0` a hot loop, and a zero bound
# arms a wake that can only ever stop itself; a zero WINDOW is legal and is how
# reactive parity is requested. The knobs therefore validate differently.
# These three assert the DOCUMENTATION only — the behaviour they describe is
# proven in the "Knob validation" and "rc propagation" sections below. A grep for
# a sentence is not coverage of the rule that sentence describes.
require_text "probe knobs documented as > 0" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'and `> 0`'
require_text "window knob documented as 0-legal" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" '`0` is legal.*reactive parity'
require_text "hot-loop rationale is stated"  "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'sleep 0.* hot loop'
# A wake whose TaskStop failed — or whose registry could not be read — must keep
# its identity: nulling it strands a ticking Monitor that nothing can name.
# #1622 replaced 2D.6's TaskStop-then-overwrite guard with the same cause CAS
# 2D.7 and the subagent leg use. Assert the NEW shape, and refute the old one —
# a presence-only check would still pass if the override sentence came back.
require_text "2D.6 claims the slot by compare-and-set" "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" \
  '\-\-cas .*day\.limit_cause=.*reactive.* \-\-expect null'
require_text "2D.6 adopts on a lost claim" "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" 'PARK_CLAIM=adopted'
require_text "2D.6 states why the identity nulls are safe" "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" 'safe no-op'
refute_text "the TaskStop-first override is gone" "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" 'ADOPT_ABORT'
require_text "known reset arms the one-shot instead" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" "arm 2D\.6's sleep-until-reset one-shot verbatim"
require_text "reactive path tags its cause"       "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" 'day\.limit_cause=..reactive'
refute_text "reactive path no longer stops the wake first" "$REPO_ROOT/.claude/skills/pm/modules/day-park-reactive.md" 'Stop it BEFORE the write nulls its ID'
# Restart recovery compares parked_until against `date -u +%s`, so its BSD
# fallback must parse the Z timestamp as UTC. A bare `date -j -f` there reads
# every park four hours long on an ET machine — silently, with no error.
require_text "restart recovery parses parked_until as UTC" "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" \
  "date -u -j -f '%Y-%m-%dT%H:%M:%SZ'"
require_text "weekly caps stay manual-resume"     "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'weekly caps remain the reactive path.s business and stay manual-resume'
require_text "credit budget still gates refill"   "$REPO_ROOT/.claude/skills/pm/modules/day-tick.md" 'credit-budget\.sh --check` exits 0'
# #1619 narrowed this boundary; #1444 closed it. The monitor-loop reflex is in
# scope (a subagent-running thread reads the same horizon and claims the same
# repo park slot), and /pr-monitor-and-manage and /babysit-pr now read the same
# verdict as readers only — they honour and adopt a park, never claim one.
# Assert BOTH halves, and refute the retired out-of-scope wording: dropping the
# assertion when the sentence changed would have retired the only check that the
# boundary is stated at all.
require_text "the monitor-loop reflex is now in scope (#1619)" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'Now in scope elsewhere'
require_text "  and names the shared compare-and-set that prevents double-parking" \
  "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'compare-and-set on `limit_cause`'
require_text "/pmm and /babysit-pr are named as readers only (#1444)" \
  "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'Also in scope, as readers only.*pr-monitor-and-manage'
refute_text "  and are no longer called out of scope" \
  "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'Still out of scope:.*pr-monitor-and-manage'
require_text "park surfaces at most two lines"    "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'Two lines on park, one on resume'

require_text "pause teardown covers the probe wake" "$PAUSE" 'both wake shapes'
# -1, not null: the field is three-valued since #1445, and `null` means "reset
# time known — re-arm the sleep-until-reset one-shot". Writing null after
# deliberately stopping the wake would order a later recovery to re-arm it.
require_text "pause teardown retires the probe bound to the sentinel" "$PAUSE" \
  'day\.limit_probe_fires_remaining=-1'
require_text "pause teardown does NOT null the probe bound" "$PAUSE" \
  '\*\*`-1`, not `null`\*\*'
require_text "pause-resume disarm covers the probe" "$PAUSE_RESUME" 'One registry covers both wake shapes'
# #1595: /pause writes `-1` because there the park is meant to stand, but
# /pause-resume is the RESUME path and must retire the park outright. 2D.1(b+)
# and 2D.5 stay parked on a `preemptive` cause with a `0`/`-1` bound *regardless
# of parked_until* and stop recovery before 2D.2's init write — the only other
# place the park is cleared — so a sentinel restamped here deadlocks the very
# manual-resume escape hatch those branches name in their own message.
refute_text  "pause-resume never restamps the -1 sentinel" "$PAUSE_RESUME" \
  'day\.limit_probe_fires_remaining=-1'
# Retirement now delegates to the shared helper. Its real state effects and
# metadata/replacement interleavings are exercised by park-retire-guard.test.sh.
require_text "pause-resume invokes guarded retirement" "$PAUSE_RESUME" \
  '"[$]PARK_RETIRE_SH" --repo "[$]REPO_KEY" --snapshot'
require_text "shared retire clears the probe bound" "$REPO_ROOT/.claude/scripts/park-retire.sh" \
  'for field in .*limit_probe_fires_remaining'
require_text "shared retire clears the cause and generation" "$REPO_ROOT/.claude/scripts/park-retire.sh" \
  'limit_cause limit_kind park_claim_token park_generation parked_until'
require_text "pause-resume states why it retires"   "$PAUSE_RESUME" 'never restamp the .-1. sentinel'
# The no-armed-wake branch matters on its own: /pause already nulled the task id,
# so only this path can lift the park it left standing.
require_text "pause-resume retires a park with no armed wake" "$PAUSE_RESUME" \
  'cleared standing usage-limit park'
# One bound read of the whole `.day` record replaced the three per-field `--get`s
# (#1663), so the two "could not read day.<field>" lines collapsed into one
# fail-closed message covering all of them. `park-retire-guard.test.sh` runs the
# block against an unreadable record and asserts nothing is cleared.
require_text "pause-resume fails closed on an unreadable park" "$PAUSE_RESUME" \
  'could not read the day park record'
# A weekly-cap park never arms a wake, so it reaches the no-armed-wake branch
# too — but it is not the -1 deadlock that branch exists for, and the account is
# still capped. Retiring it would re-arm the day loop into a live cap, which is
# exactly what /pm sends weekly parks to manual resume to avoid.
require_text "pause-resume retires only rolling_window parks" "$PAUSE_RESUME" \
  'PARK_KIND.*!=.*rolling_window|!= "rolling_window"'
require_text "pause-resume leaves a weekly park standing"     "$PAUSE_RESUME" \
  'park left standing'
require_text "pause-resume fails closed on an unreadable kind" "$PAUSE_RESUME" \
  'PARK_READ_RC.* -ne 0 .* -ne 3'
# A NULL kind is not a weekly cap: 2D.7 Step 1 writes parked_until and the `-1`
# sentinel while limit_kind only arrives with Step 3, so an incomplete claim
# reaches the retire branch with kind unset. Gating on "not rolling_window"
# alone would strand exactly the half-written park the retirement exists for.
require_text "weekly stand-down requires a NON-NULL kind" "$PAUSE_RESUME" \
  '\-n "\$PARK_KIND".*!= "null".*!= "rolling_window"'
require_text "pause-resume names the incomplete-claim case" "$PAUSE_RESUME" \
  'incomplete claim'
require_text "generation check is unchanged"        "$PAUSE_RESUME" 'day\.limit_resume_generation'

require_text "schema documents limit_cause"    "$SCHEMA" 'limit_cause'
require_text "schema documents the probe bound" "$SCHEMA" 'limit_probe_fires_remaining'
require_text "doc records the scope boundary"  "$DAY_MODE_DOC" 'pr-monitor-and-manage.*babysit-pr.*out of scope'
require_text "doc names the follow-up"         "$DAY_MODE_DOC" 'named follow-up'
require_text "doc explains the window deviation" "$DAY_MODE_DOC" 'Why the park window is 2 minutes'

# The schema example day block must carry both new fields, or a reader
# reconstructing state from the schema would drop them.
SCHEMA_FIELDS=$(jq -r '[paths|join(".")] | map(select(test("day\\.limit_(cause|probe_fires_remaining)$"))) | length' "$SCHEMA")
check_eq "schema example carries both new fields" "2" "$SCHEMA_FIELDS"

# ---------------------------------------------------------------------------
echo "== Knob validation: the range is enforced, not just documented (AC 3) =="
# ---------------------------------------------------------------------------
# The knobs resolve inside the claim block. Injecting PROBE_CADENCE_MIN /
# PROBE_MAX_FIRES (as the sections above do) is exactly what hides this: bash
# arithmetic turns an unset or zero knob into 0, so PARK_EPOCH == NOW_EPOCH and
# every reader treats a non-future parked_until as "not parked" — the board winds
# down while its own durable record says it did not. So run the block with the
# ENV knobs only, and never pre-seed the shell variables.
run_claim_env() {   # run_claim_env <cadence-env> <fires-env>
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" HORIZON_RESET_EPOCH="" \
    CLAUDE_HORIZON_PROBE_CADENCE_MINUTES="$1" CLAUDE_HORIZON_PROBE_MAX_FIRES="$2" \
    bash -c "$BLOCK_CLAIM" 2>/dev/null
}
park_delta() { local p; p="$(day_get parked_until)"; [ "$p" = null ] && { echo -1; return; }; echo $(( $(iso_to_epoch "$p") - $(date -u +%s) )); }

# Unset knobs must fall back to the shipped 30 x 12 = 6h, not collapse to now.
seed_day_state
check_eq "knobs unset: claim still wins" "PARK_CLAIM=won" "$(run_claim_env "" "" | tail -1)"
D=$(park_delta)
if (( D > 21000 && D <= 21600 )); then
  PASS=$((PASS + 1)); echo "ok   — knobs unset: defaults give a ~6h park (${D}s)"
else
  FAIL=$((FAIL + 1)); echo "FAIL — knobs unset: expected ~6h park, got ${D}s"
fi

# Zero and garbage are rejected in favour of the defaults — never accepted, and
# never allowed to produce a parked_until that is not in the future.
for BAD in 0 abc -5; do
  seed_day_state
  OUT="$(run_claim_env "$BAD" 12 | tail -1)"
  D=$(park_delta)
  if [[ "$OUT" == "PARK_CLAIM=won" ]] && (( D > 21000 && D <= 21600 )); then
    PASS=$((PASS + 1)); echo "ok   — cadence '$BAD' rejected, default 30 used (${D}s)"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — cadence '$BAD' not rejected (out='$OUT' delta=${D}s)"
  fi
  seed_day_state
  OUT="$(run_claim_env 30 "$BAD" | tail -1)"
  D=$(park_delta)
  if [[ "$OUT" == "PARK_CLAIM=won" ]] && (( D > 21000 && D <= 21600 )); then
    PASS=$((PASS + 1)); echo "ok   — fires '$BAD' rejected, default 12 used (${D}s)"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — fires '$BAD' not rejected (out='$OUT' delta=${D}s)"
  fi
done

# A valid override is still honoured, or the validation would be a no-op guard.
seed_day_state
run_claim_env 1 1 >/dev/null
D=$(park_delta)
if (( D > 0 && D <= 60 )); then
  PASS=$((PASS + 1)); echo "ok   — valid override honoured (1x1 = ${D}s)"
else
  FAIL=$((FAIL + 1)); echo "FAIL — valid override not honoured (got ${D}s)"
fi

# The window knob is the opposite case: 0 is legal and must survive validation.
WINDOW_OUT=$(SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" HORIZON_RESET_EPOCH="" \
  CLAUDE_HORIZON_PARK_WINDOW_MINUTES=0 bash -c "$BLOCK_CLAIM"'; echo "WINDOW=$PARK_WINDOW_MIN"' 2>/dev/null | sed -n 's/^WINDOW=//p')
check_eq "window knob 0 is accepted (reactive parity)" "0" "$WINDOW_OUT"
WINDOW_OUT=$(SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" HORIZON_RESET_EPOCH="" \
  CLAUDE_HORIZON_PARK_WINDOW_MINUTES=zzz bash -c "$BLOCK_CLAIM"'; echo "WINDOW=$PARK_WINDOW_MIN"' 2>/dev/null | sed -n 's/^WINDOW=//p')
check_eq "window knob garbage falls back to 2" "2" "$WINDOW_OUT"

# A 20-digit knob passes `^[0-9]+$` and then WRAPS silently through `10#`
# (rc 0, no error) into a garbage deadline — the `{1,6}` bound rejects it
# instead (#1619 review). Both copies of this block carry the same bound.
WINDOW_OUT=$(SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" HORIZON_RESET_EPOCH="" \
  CLAUDE_HORIZON_PARK_WINDOW_MINUTES=99999999999999999999 bash -c "$BLOCK_CLAIM"'; echo "WINDOW=$PARK_WINDOW_MIN"' 2>/dev/null | sed -n 's/^WINDOW=//p')
check_eq "a 20-digit window is rejected, not wrapped" "2" "$WINDOW_OUT"
WINDOW_OUT=$(SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" HORIZON_RESET_EPOCH="" \
  CLAUDE_HORIZON_PARK_WINDOW_MINUTES=999999 bash -c "$BLOCK_CLAIM"'; echo "WINDOW=$PARK_WINDOW_MIN"' 2>/dev/null | sed -n 's/^WINDOW=//p')
check_eq "  six digits is still accepted" "999999" "$WINDOW_OUT"

# ---------------------------------------------------------------------------
echo "== rc propagation: a failed write is never reported as success (AC 4) =="
# ---------------------------------------------------------------------------
# Every guard below arms something — a bound, an identity pair, a thrash counter.
# A swallowed rc on any of them reports a guard that was never armed, which is
# strictly worse than reporting the failure: the probe would run unbounded, or
# the board would park with a wake that can never resume it.
# A self-contained stand-in for session-state.sh: --get / --set / --cas against
# $STATE_FILE with jq, and a fault injected on whichever op $FAULT_ON names.
# Deliberately NOT a wrapper around the real script — what is under test here is
# whether the BLOCK propagates a non-zero rc, and delegating would drag the real
# script's locking and repo-scope resolution into a question that is neither.
# session-state.sh's own semantics are covered by its own suite.
#
# It understands the composed form (issue #1445): a --cas may arrive with --set
# writes riding along, and the compare gates all of them. A stub that took only
# the LAST flag it saw would silently reduce a composed park record to a blind
# --set of one field and never compare at all — a fault-injection harness that
# tests a shape the skill no longer emits.
FAULT_SH="$STUB_DIR/session-state-fault.sh"
cat > "$FAULT_SH" <<'FAULT'
#!/usr/bin/env bash
op=""; cas_arg=""; expect=""; get_arg=""
SET_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --get) op=get; get_arg="$2"; shift 2 ;;
    --get-json) op=getjson; get_arg="$2"; shift 2 ;;
    --repo-key) op=repokey; shift ;;
    --set) SET_ARGS+=("$2"); [ "$op" = cas ] || op=set; shift 2 ;;
    --cas) op=cas; cas_arg="$2"; shift 2 ;;
    --expect) expect="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[ "$op" = "${FAULT_ON:-}" ] && exit "${FAULT_RC:-6}"
[ -f "$STATE_FILE" ] || exit 3
apply_sets() {   # every --set in one pass, like the real single pipeline
  local a p v
  for a in ${SET_ARGS[@]+"${SET_ARGS[@]}"}; do
    p="${a%%=*}"; v="${a#*=}"
    jq "$p = $v" "$STATE_FILE" > "$STATE_FILE.t" && mv "$STATE_FILE.t" "$STATE_FILE"
  done
}
case "$op" in
  get) jq -r "$get_arg" "$STATE_FILE" ;;
  getjson) jq -c "$get_arg" "$STATE_FILE" ;;
  repokey) printf '%s\n' "$REPO_KEY" ;;
  set) apply_sets ;;
  cas)
    cas_path="${cas_arg%%=*}"; cas_value="${cas_arg#*=}"
    cur=$(jq -c "$cas_path" "$STATE_FILE")
    # A lost compare writes NOTHING — the composed --set values included.
    [ "$cur" = "$expect" ] || exit 7
    jq "$cas_path = $cas_value" "$STATE_FILE" > "$STATE_FILE.t" && mv "$STATE_FILE.t" "$STATE_FILE"
    apply_sets ;;
esac
FAULT
chmod +x "$FAULT_SH"

seed_probe_state 12
PROBE_OUT=$(SESSION_STATE_SH="$FAULT_SH" STATE_FILE="$STATE_FILE" REPO_KEY="$REPO_KEY" \
  TICK_GENERATION="$GEN" HORIZON_STATUS=critical FAULT_ON=cas FAULT_RC=6 \
  bash -c "$BLOCK_PROBE" 2>/dev/null | tail -1)
check_eq "probe: failed decrement fails closed, not 'continue'" "PROBE=fail-closed" "$PROBE_OUT"
check_eq "probe: failed decrement left the bound untouched" "12" "$(day_get limit_probe_fires_remaining)"

# A lock timeout on the generation read is contention, not supersession. Reading
# it as `stale` exits silently AND spends no fire, so the bound never advances.
seed_probe_state 12
PROBE_OUT=$(SESSION_STATE_SH="$FAULT_SH" STATE_FILE="$STATE_FILE" REPO_KEY="$REPO_KEY" \
  TICK_GENERATION="$GEN" HORIZON_STATUS=critical FAULT_ON=getjson FAULT_RC=6 \
  bash -c "$BLOCK_PROBE" 2>/dev/null | tail -1)
check_eq "probe: lock timeout on generation read fails closed, not 'stale'" "PROBE=fail-closed" "$PROBE_OUT"

# rc 3 (no state file has ever been written) IS legitimately "no generation".
seed_probe_state 12
PROBE_OUT=$(SESSION_STATE_SH="$FAULT_SH" STATE_FILE="$STATE_FILE" REPO_KEY="$REPO_KEY" \
  TICK_GENERATION="$GEN" HORIZON_STATUS=critical FAULT_ON=getjson FAULT_RC=3 \
  bash -c "$BLOCK_PROBE" 2>/dev/null | tail -1)
check_eq "probe: rc 3 on generation read is stale, not fail-closed" "PROBE=stale" "$PROBE_OUT"

# The thrash guard is only a guard if the counter is a number: an empty write is
# coerced back to 0 by 2D.6's own validation, so MAX_LIMIT_HITS could never bite.
seed_day_state
RECORD_OUT=$(SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
  PARK_RESET_KNOWN=false PROBE_MAX_FIRES=12 bash -c "$BLOCK_RECORD" 2>/dev/null | tail -1)
check_eq "record: unset NEW_HITS is refused" "PARK_RECORD=error rc=hits" "$RECORD_OUT"
check_eq "record: refused write claimed no cause" "null" "$(day_get limit_cause)"
check_eq "record: refused write left the counter alone" "0" "$(day_get consecutive_limit_hits)"

# A failed record write must report the failure, not a written record. The park
# record is now ONE composed call, so the fault is injected on that call (`cas`)
# rather than on a follow-up --set that no longer exists.
seed_day_state
RECORD_OUT=$(SESSION_STATE_SH="$FAULT_SH" STATE_FILE="$STATE_FILE" REPO_KEY="$REPO_KEY" \
  PARK_RESET_KNOWN=false PROBE_MAX_FIRES=12 NEW_HITS=1 FAULT_ON=cas FAULT_RC=6 \
  PARK_CLAIM_TOKEN="park-20260828T033000Z-1234-5" \
  bash -c "$BLOCK_RECORD" 2>/dev/null | tail -1)
check_eq "record: failed record write reports error" "PARK_RECORD=error rc=6" "$RECORD_OUT"
check_eq "record: failed record write claimed no cause" "null" "$(day_get limit_cause)"
check_eq "record: failed record write wrote no probe bound" "null" \
  "$(day_get limit_probe_fires_remaining)"

# ---------------------------------------------------------------------------
echo "== Greptile round: expired-but-unresolved park, and CAS interleaving =="
# ---------------------------------------------------------------------------
require_text "2D.1(b+) includes the shared route" "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" \
  'test-anchor: pm-day-park-route'
require_text "2D.5 runs the shared route" "$REPO_ROOT/.claude/skills/pm/modules/day-recovery.md" \
  'pm-day-park-route'

BLOCK_PARK_ROUTE=$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" pm-day-park-route) || exit 1
park_route() {
  "$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day=$1" >/dev/null || return
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" WEEKLY_FIXTURE="${2:-false}" \
    bash -c "$BLOCK_REC_SNAPSHOT"$'\n''date() {
      if [ "$#" -eq 2 ] && [ "$1" = -u ] && [ "$2" = +%s ]; then
        printf "%s\n" 1767225600
      else
        command date "$@"
      fi
    }
    case "$WEEKLY_FIXTURE" in
      true) PM_DAY_WEEKLY_RESUMED_SNAPSHOT="$DAY_SNAPSHOT" ;;
      stale) PM_DAY_WEEKLY_RESUMED_SNAPSHOT="{}" ;;
    esac'$'\n'"$BLOCK_PARK_ROUTE"
}
for day_deadline in 2025-12-31T23:59:59Z 2026-01-01T00:00:00Z 2026-01-01T00:00:01Z; do
  route_day=$(jq -nc --arg deadline "$day_deadline" '{
    parked_until:$deadline, limit_kind:"rolling_window", limit_cause:"preemptive",
    limit_probe_fires_remaining:2}')
  check_eq "old pre-emptive park with a probe bound is retired (#2416) at $day_deadline" PARK_ROUTE=retire:preemptive "$(park_route "$route_day")"
  route_day=$(jq -c '.limit_probe_fires_remaining = 0' <<< "$route_day")
  check_eq "old pre-emptive park with a spent bound is retired (#2416) at $day_deadline" PARK_ROUTE=retire:preemptive "$(park_route "$route_day")"
  route_day=$(jq -c '.limit_probe_fires_remaining = -1' <<< "$route_day")
  check_eq "old pre-emptive park with no bound is retired (#2416) at $day_deadline" PARK_ROUTE=retire:preemptive "$(park_route "$route_day")"
done
check_eq "an old pre-emptive park without a deadline is retired (#2416)" PARK_ROUTE=retire:preemptive \
  "$(park_route '{"limit_kind":"rolling_window","limit_cause":"preemptive","limit_probe_fires_remaining":2}')"
check_eq "positive bound on a weekly park needs manual recovery" PARK_ROUTE=manual:weekly \
  "$(park_route '{"parked_until":"2025-12-31T23:59:59Z","limit_kind":"weekly","limit_cause":"preemptive","limit_probe_fires_remaining":2}')"
check_eq "a REACTIVE park with a bound is not retired by the pre-emptive rule" PARK_ROUTE=recover:oneshot \
  "$(park_route '{"parked_until":"2026-01-01T00:00:01Z","limit_kind":"rolling_window","limit_cause":"reactive"}')"
check_eq "no cause field is not retired as pre-emptive (#2416)" PARK_ROUTE=recover:oneshot \
  "$(park_route '{"parked_until":"2026-01-01T00:00:01Z","limit_kind":"rolling_window"}')"
check_eq "a wrongly-cased cause is not retired as pre-emptive (#2416)" PARK_ROUTE=recover:oneshot \
  "$(park_route '{"parked_until":"2026-01-01T00:00:01Z","limit_kind":"rolling_window","limit_cause":"Preemptive"}')"
check_eq "a pre-emptive cause with no recognised kind is not retired (#2416)" PARK_ROUTE=manual:unverified \
  "$(park_route '{"parked_until":"2026-01-01T00:00:01Z","limit_cause":"preemptive"}')"
check_eq "a malformed cause fails closed, not retired (#2416)" PARK_ROUTE=manual:unreadable \
  "$(park_route '{"parked_until":"2026-01-01T00:00:01Z","limit_kind":"rolling_window","limit_cause":7}')"
check_eq "unfinished claim precedes bound and expiry" PARK_ROUTE=manual:unfinished \
  "$(park_route '{"parked_until":"2025-12-31T23:59:59Z","park_claim_token":"in-flight","limit_probe_fires_remaining":2}')"
check_eq "invalid deadline fails closed" PARK_ROUTE=manual:unreadable \
  "$(park_route '{"parked_until":"invalid"}')"
check_eq "expired reactive park without a bound allows ordinary arming" PARK_ROUTE=normal \
  "$(park_route '{"parked_until":"2025-12-31T23:59:59Z","limit_kind":"rolling_window","limit_cause":"reactive"}')"
check_eq "future rolling park without a bound selects one-shot recovery" PARK_ROUTE=recover:oneshot \
  "$(park_route '{"parked_until":"2026-01-01T00:00:01Z","limit_kind":"rolling_window","limit_cause":"reactive"}')"
check_eq "missing park allows ordinary arming" PARK_ROUTE=normal "$(park_route '{}')"
WEEKLY_EXPIRED='{"parked_until":"2025-12-31T23:59:59Z","limit_kind":"weekly","limit_cause":"reactive"}'
check_eq "expired weekly park requires explicit end resume" PARK_ROUTE=manual:weekly \
  "$(park_route "$WEEKLY_EXPIRED")"
check_eq "explicit end resume can release an expired weekly park for arming" PARK_ROUTE=normal \
  "$(park_route "$WEEKLY_EXPIRED" true)"
check_eq "manual resume proof cannot release a replacement weekly park" PARK_ROUTE=manual:weekly \
  "$(park_route "$WEEKLY_EXPIRED" stale)"
WEEKLY_FUTURE=$(jq -c '.parked_until="2026-01-01T00:00:01Z"' <<< "$WEEKLY_EXPIRED")
check_eq "explicit end resume does not bypass a future weekly deadline" PARK_ROUTE=manual:weekly \
  "$(park_route "$WEEKLY_FUTURE" true)"
check_eq "weekly park with missing deadline cannot be cleared by arming" PARK_ROUTE=manual:weekly \
  "$(park_route '{"limit_kind":"weekly"}' true)"

# #2667: lane startup swaps DAY_SNAPSHOT to the lane record after the park fields
# are copied. The weekly proof, retirement snapshot, and wake binding must stay
# the shared .day read. Capture that read before the blocks run, then execute
# snapshot, freshness, and the park route in one shell — the order arming uses.
BLOCK_START_FRESH=$(extract_skill_bash "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" pm-day-start-freshness) || exit 1
run_lane_startup() { # exact | missing | lane | replaced
  local mode="$1" day lane shared lane_json proof
  day=$(jq -nc '{
    active:true,
    last_tick_at:"2026-01-01T00:00:00Z",
    cadence_effective_minutes:5,
    monitor_task_id:"repo-monitor",
    monitor_generation:"day-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    parked_until:"2025-12-31T23:59:59Z",
    limit_kind:"weekly",
    limit_cause:"reactive",
    park_claim_token:null,
    park_generation:"park-shared"
  }')
  lane=$(jq -nc '{active:false,lane:"PM-C",goal:"lane-only"}')
  "$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day=$day" \
    --set ".repos[\"$REPO_KEY\"].day_lanes={\"PM-C\":$lane}" >/dev/null || return
  shared=$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day") || return
  lane_json=$("$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day_lanes[\"PM-C\"]") || return
  case "$mode" in
    exact) proof=$shared ;;
    lane) proof=$lane_json ;;
    replaced) proof=$(jq -c '.park_generation="park-replaced"' <<<"$shared") ;;
    missing) proof= ;;
    *) echo "bad mode $mode" >&2; return 2 ;;
  esac
  WEEKLY_PROOF_MODE="$mode" \
  PM_DAY_WEEKLY_RESUMED_SNAPSHOT="$proof" \
  WANT_PARK="$shared" \
  WANT_DAY="$lane_json" \
  PM_DAY_LANE=PM-C \
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    bash -c "$BLOCK_REC_SNAPSHOT"$'\n''date() {
      if [ "$#" -eq 2 ] && [ "$1" = -u ] && [ "$2" = +%s ]; then
        printf "%s\n" 1767225600
      else
        command date "$@"
      fi
    }
    if [ "$WEEKLY_PROOF_MODE" = missing ]; then unset PM_DAY_WEEKLY_RESUMED_SNAPSHOT; fi
    '"$BLOCK_START_FRESH"$'\n'"$BLOCK_PARK_ROUTE"$'\n''printf "HELD_PARK=%s\n" "${PARK_SNAPSHOT-}"
    printf "HELD_DAY=%s\n" "$DAY_SNAPSHOT"
    printf "WANT_PARK=%s\n" "$WANT_PARK"
    printf "WANT_DAY=%s\n" "$WANT_DAY"'
}
LANE_EXACT=$(run_lane_startup exact)
check_eq "lane weekly resume: the lane record and the shared park differ" differ \
  "$( [ "$(field "$LANE_EXACT" WANT_PARK)" != "$(field "$LANE_EXACT" WANT_DAY)" ] && echo differ || echo same )"
check_eq "lane weekly resume: start route reads the inactive lane" inactive \
  "$(field "$LANE_EXACT" DAY_START_ROUTE)"
check_eq "lane weekly resume: exact shared proof arms" normal \
  "$(field "$LANE_EXACT" PARK_ROUTE)"
check_eq "lane weekly resume: park route keeps the shared snapshot" "$(field "$LANE_EXACT" WANT_PARK)" \
  "$(field "$LANE_EXACT" HELD_PARK)"
check_eq "lane weekly resume: claim input stays the lane record" "$(field "$LANE_EXACT" WANT_DAY)" \
  "$(field "$LANE_EXACT" HELD_DAY)"
check_eq "lane weekly resume: missing proof stays manual" manual:weekly \
  "$(field "$(run_lane_startup missing)" PARK_ROUTE)"
check_eq "lane weekly resume: the lane record is not weekly proof" manual:weekly \
  "$(field "$(run_lane_startup lane)" PARK_ROUTE)"
check_eq "lane weekly resume: proof of a replaced park stays manual" manual:weekly \
  "$(field "$(run_lane_startup replaced)" PARK_ROUTE)"
require_text "retirement passes the classified shared snapshot" \
  "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" \
  '--snapshot "\$PARK_SNAPSHOT"'
refute_text "retirement does not pass the lane snapshot" \
  "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" \
  '--snapshot "\$DAY_SNAPSHOT"'
require_text "a changed park slot still reroutes on exit 7" \
  "$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md" \
  'Exit 7: the slot changed since'
require_text "wake recovery reuses the shared park snapshot" \
  "$REPO_ROOT/.claude/reference/pm-day-wake-recovery.md" \
  'original `PARK_SNAPSHOT`'
refute_text "wake recovery does not bind the lane snapshot" \
  "$REPO_ROOT/.claude/reference/pm-day-wake-recovery.md" \
  'original `DAY_SNAPSHOT`'
require_text "day recovery classifies the shared park" \
  "$REPO_ROOT/.claude/skills/pm/modules/day-recovery.md" \
  'against that `PARK_SNAPSHOT`'
refute_text "day recovery does not classify the lane record as the park" \
  "$REPO_ROOT/.claude/skills/pm/modules/day-recovery.md" \
  'against the same `DAY_SNAPSHOT`'

# P1: the cause CAS and the metadata write used to be two lock holds, so a
# reactive kill landing between them could leave a record mixing both paths'
# fields. Since #1445 they are ONE composed write, so the window is gone — but
# the outcome it guarded still has to hold.
seed_day_state
RECORD_OUT=$(SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
  PARK_RESET_KNOWN=false PROBE_MAX_FIRES=12 NEW_HITS=1 \
  PARK_CLAIM_TOKEN="$(claim_and_token)" bash -c "$BLOCK_RECORD" 2>/dev/null | tail -1)
check_eq "record: uncontended write still reports written" "PARK_RECORD=written" "$RECORD_OUT"

# ---------------------------------------------------------------------------
echo "== Atomic park record + wake identity (issue #1445) =="
# ---------------------------------------------------------------------------
# The mid-write steal this section used to simulate is no longer expressible:
# there is no gap between the cause CAS and the metadata write to land inside.
# What replaces it is the property that gap made impossible — under genuine
# contention exactly one path writes, and the surviving record is entirely that
# path's, never a blend. The two writers below carry DIFFERENT metadata, so a
# mixed record is detectable rather than merely improbable.
seed_day_state
RACE_TOK="$(claim_and_token)"
RC_P_FILE="$STUB_DIR/rc_preemptive"; RC_R_FILE="$STUB_DIR/rc_reactive"
( SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    PARK_RESET_KNOWN=false PROBE_MAX_FIRES=12 NEW_HITS=1 PARK_CLAIM_TOKEN="$RACE_TOK" \
    bash -c "$BLOCK_RECORD" >"$STUB_DIR/out_preemptive" 2>/dev/null
  tail -1 "$STUB_DIR/out_preemptive" > "$RC_P_FILE" ) &
# Shaped like the real reactive claim, `--set park_claim_token=null` included
# (#1596): retiring the in-flight token in the same write that takes the cause is
# what keeps the two writers mutually exclusive from BOTH directions.
( "$SESSION_STATE_SH" --cas ".repos[\"$REPO_KEY\"].day.limit_cause=\"reactive\"" \
    --expect null \
    --set ".repos[\"$REPO_KEY\"].day.limit_kind=\"rolling_window\"" \
    --set ".repos[\"$REPO_KEY\"].day.limit_probe_fires_remaining=null" \
    --set ".repos[\"$REPO_KEY\"].day.park_claim_token=null" \
    --set ".repos[\"$REPO_KEY\"].day.consecutive_limit_hits=99" >/dev/null 2>&1
  printf 'rc=%s' "$?" > "$RC_R_FILE" ) &
wait
RACE_RECORD_OUT="$(cat "$RC_P_FILE")"
RACE_REACTIVE_RC="$(sed -n 's/^rc=//p' "$RC_R_FILE")"
# Exactly one of the two may have written; the pre-emptive block reports which
# side it ended on, and the reactive claim reports 0 (won) or 7 (lost).
case "$RACE_RECORD_OUT:$RACE_REACTIVE_RC" in
  "PARK_RECORD=written:7"|"PARK_RECORD=superseded:0")
    PASS=$((PASS + 1)); echo "ok   — concurrent records: exactly one path won ($RACE_RECORD_OUT / reactive rc=$RACE_REACTIVE_RC)" ;;
  *)
    FAIL=$((FAIL + 1)); echo "FAIL — concurrent records: both or neither won ($RACE_RECORD_OUT / reactive rc=$RACE_REACTIVE_RC)" ;;
esac
# The surviving record must be entirely one writer's. A cause from one path
# beside the other path's bound or thrash counter is exactly the transiently
# mixed record #1445 exists to make unreachable.
RACE_TRIPLE="$(day_get limit_cause)|$(day_get limit_probe_fires_remaining)|$(day_get consecutive_limit_hits)"
case "$RACE_TRIPLE" in
  "preemptive|12|1"|"reactive|null|99")
    PASS=$((PASS + 1)); echo "ok   — concurrent records: the survivor is entirely one path's ($RACE_TRIPLE)" ;;
  *)
    FAIL=$((FAIL + 1)); echo "FAIL — concurrent records: mixed or partial record ($RACE_TRIPLE)" ;;
esac

# The wake identity pair is the same story: id and generation land together or
# not at all. `WAKE_PUBLISH=lost` is now exercised through the REAL skill block
# (extracted from the anchor), not only through a proxy CAS on the primitive.
run_wake() {   # run_wake <task-id> <generation>
  SESSION_STATE_SH="$SESSION_STATE_SH" STATE_FILE="$STATE_FILE" REPO_KEY="$REPO_KEY" \
    WAKE_TASK_ID="$1" WAKE_GENERATION="$2" \
    bash -c "$BLOCK_WAKE" 2>/dev/null | tail -1
}

make_taskstop_stub 0
seed_completed_park
check_eq "wake: publishes on a free slot" "WAKE_PUBLISH=armed" "$(run_wake probe-task probe-gen-1)"
check_eq "wake: task id written"   "probe-task"  "$(day_get limit_resume_task_id)"
check_eq "wake: generation written with it" "probe-gen-1" "$(day_get limit_resume_generation)"

# A wake already armed by the reactive path: our publish loses, our Monitor is
# stopped, and — the atomicity half — our generation never lands beside their id.
seed_completed_park reactive
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.limit_resume_task_id=\"reactive-task\"" \
  --set ".repos[\"$REPO_KEY\"].day.limit_resume_generation=\"limit-gen-1\"" >/dev/null
check_eq "wake: loses to an armed wake" "WAKE_PUBLISH=lost" "$(run_wake probe-task probe-gen-2)"
check_eq "wake: the armed identity survives" "reactive-task" "$(day_get limit_resume_task_id)"
check_eq "wake: the loser's generation was NOT written" "limit-gen-1" \
  "$(day_get limit_resume_generation)"

# A write failure is not a lost race: the board is parked with no wake at all,
# which the block must surface rather than report as armed.
seed_completed_park
check_eq "wake: a failed publish reports failed, not lost" "WAKE_PUBLISH=failed" \
  "$(SESSION_STATE_SH="$FAULT_SH" STATE_FILE="$STATE_FILE" REPO_KEY="$REPO_KEY" \
     WAKE_TASK_ID=probe-task WAKE_GENERATION=probe-gen-3 FAULT_ON=cas FAULT_RC=6 \
     bash -c "$BLOCK_WAKE" 2>/dev/null | tail -1)"
check_eq "wake: a failed publish wrote no generation" "null" "$(day_get limit_resume_generation)"

# ...and when the orphaned Monitor cannot be stopped, the ID has to be surfaced.
make_taskstop_stub 1
seed_completed_park
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.limit_resume_task_id=\"reactive-task\"" >/dev/null
check_eq "wake: an unstoppable orphan reports stranded" "WAKE_PUBLISH=stranded" \
  "$(run_wake probe-task probe-gen-4)"
make_taskstop_stub 0

# The native actions themselves are synthetic. Exercise the actual snapshot,
# ownership preparation, stop-response authorization and installed publisher.
echo "== PM wake recovery from the original park =="

seed_recovery() { # cause, probe fires JSON, old task JSON
  jq -n --arg repo "$REPO_KEY" --arg cause "$1" --argjson fires "$2" --argjson task "$3" '
    {repos:{($repo):{day:{parked_until:"2099-01-01T00:00:00Z",limit_kind:"rolling_window",
      limit_cause:$cause,park_claim_token:null,park_generation:"park-recovery",
      limit_probe_fires_remaining:$fires,limit_resume_task_id:$task,
      limit_resume_generation:(if $task==null then null else "old-wake" end)}}}}' > "$STATE_FILE"
}
recovery_read() {
  "$SESSION_STATE_SH" --get-json ".repos[\"$REPO_KEY\"].day"
}
recovery_prepare() { # native session, optional original snapshot
  if [ "$#" -eq 2 ]; then
    SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" PM_WAKE_NATIVE_SESSION="$1" \
      PARK_SNAPSHOT="$2" PARK_SNAPSHOT_RC=0 bash -c "$BLOCK_REC_PREP" 2>/dev/null
  else
    SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" PM_WAKE_NATIVE_SESSION="$1" \
      bash -c "$BLOCK_REC_SNAPSHOT"$'\n'"$BLOCK_REC_PREP" 2>/dev/null
  fi
}
recovery_authorize() { # prepared, stop session, native stop response JSON
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" PM_WAKE_PREPARED="$1" \
    PM_WAKE_STOP_SESSION="$2" PM_WAKE_STOP_RESPONSE="$3" bash -c "$BLOCK_REC_AUTH" 2>/dev/null
}
recovery_publish() { # authorized, new task, new generation
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" PM_WAKE_AUTHORIZED="$1" \
    PM_WAKE_NEW_TASK="$2" PM_WAKE_NEW_GENERATION="$3" bash -c "$BLOCK_REC_PUBLISH" 2>/dev/null
}
recovery_json() { printf '%s\n' "$1" | jq -r "$2"; }
record_recovery_candidate() { # exact string ID, native session
  "$REPO_ROOT/.claude/scripts/background-task-registry.sh" --repo "$REPO_KEY" \
    --register --task-id "$1" --session "$2" --type monitor >/dev/null
}

seed_recovery preemptive null null
REC_PREP=$(recovery_prepare "")
check_eq "empty slot needs no stop" empty "$(recovery_json "$REC_PREP" .route)"
REC_AUTH=$(recovery_authorize "$REC_PREP" "" null)
check_eq "known-reset preemptive park uses the one-shot shape" one-shot "$(recovery_json "$REC_AUTH" .shape)"
REC_PUB=$(recovery_publish "$REC_AUTH" '11' new-oneshot)
check_eq "one-shot registers with the captured preemptive owner" armed "$(recovery_json "$REC_PUB" .status)"
check_eq "successful publication needs no cleanup" null "$(recovery_json "$REC_PUB" .stop_new_task)"
check_eq "one-shot preserves an opaque Monitor ID and the captured cause" '["11","new-oneshot","preemptive"]' \
  "$(recovery_read | jq -c '[.limit_resume_task_id,.limit_resume_generation,.limit_cause]')"
record_recovery_candidate 11 native-owner || exit 1
check_eq "a subsequent recovery can find the published Monitor in its owning session" stop \
  "$(recovery_json "$(recovery_prepare native-owner)" .route)"

seed_recovery preemptive null null
REC_ORIGINAL=$(recovery_read)
REC_AUTH=$(recovery_authorize "$(recovery_prepare "")" "" null)
REC_PUB=$(recovery_publish "$REC_AUTH" null missing-id-wake)
check_eq "a missing Monitor ID cannot be published as an opaque string" failed "$(recovery_json "$REC_PUB" .status)"
check_eq "a missing Monitor ID leaves the empty park unchanged" "$REC_ORIGINAL" "$(recovery_read)"

seed_recovery preemptive 3 '"7"'
record_recovery_candidate 7 native-owner || exit 1
REC_ORIGINAL=$(recovery_read)
check_eq "restart alone cannot stop an occupied slot" manual "$(recovery_json "$(recovery_prepare "")" .route)"
check_eq "default session cannot own an occupied slot" manual "$(recovery_json "$(recovery_prepare default)" .route)"
check_eq "foreign native session cannot stop this wake" manual "$(recovery_json "$(recovery_prepare other-owner)" .route)"
REC_PREP=$(recovery_prepare native-owner)
check_eq "the exact same-session Monitor is a stop candidate" stop "$(recovery_json "$REC_PREP" .route)"
check_eq "a candidate without a stop response cannot arm" manual \
  "$(recovery_json "$(recovery_authorize "$REC_PREP" native-owner null)" .route)"
check_eq "a failing native stop cannot arm" manual \
  "$(recovery_json "$(recovery_authorize "$REC_PREP" native-owner '{"task_id":"7","task_type":"monitor","error":"not running"}')" .route)"
check_eq "a native result from the wrong session cannot arm" manual \
  "$(recovery_json "$(recovery_authorize "$REC_PREP" other-owner '{"task_id":"7","task_type":"monitor"}')" .route)"
check_eq "number 7 does not prove that string 7 stopped" manual \
  "$(recovery_json "$(recovery_authorize "$REC_PREP" native-owner '{"task_id":7,"task_type":"monitor"}')" .route)"
check_eq "conflicting native identity aliases cannot authorize" manual \
  "$(recovery_json "$(recovery_authorize "$REC_PREP" native-owner '{"task_id":"7","taskId":"other","task_type":"monitor"}')" .route)"
check_eq "wrong-task proof leaves the original park byte-for-byte" "$REC_ORIGINAL" "$(recovery_read)"
REC_AUTH=$(recovery_authorize "$REC_PREP" native-owner '{"task_id":"7","task_type":"monitor"}')
check_eq "confirmed stop retains the original typed proof" '["7","old-wake",3]' \
  "$(printf '%s\n' "$REC_AUTH" | jq -c '[.dead_task,.dead_generation,.binding.limit_probe_fires_remaining]')"
REC_PUB=$(recovery_publish "$REC_AUTH" new-probe old-wake)
check_eq "reusing the old generation refuses publication" failed "$(recovery_json "$REC_PUB" .status)"
check_eq "refusal identifies only our new Monitor for cleanup" new-probe "$(recovery_json "$REC_PUB" .stop_new_task)"
check_eq "a generation collision leaves the captured record intact" "$REC_ORIGINAL" "$(recovery_read)"
REC_PUB=$(recovery_publish "$REC_AUTH" new-probe fresh-probe)
check_eq "an exact stop permits publishing a fresh probe" armed "$(recovery_json "$REC_PUB" .status)"
check_eq "probe publishes only the pair, without resetting the budget" '["new-probe","fresh-probe",3]' \
  "$(recovery_read | jq -c '[.limit_resume_task_id,.limit_resume_generation,.limit_probe_fires_remaining]')"

seed_recovery preemptive 3 '7'
record_recovery_candidate 7 native-owner || exit 1
check_eq "string-only registry cannot authorize a numeric wake stop" manual \
  "$(recovery_json "$(recovery_prepare native-owner)" .route)"
seed_recovery reactive null '"old-task"'
record_recovery_candidate old-task native-owner || exit 1
REC_ORIGINAL=$(recovery_read)
REC_PREP=$(recovery_prepare native-owner)
REC_AUTH=$(recovery_authorize "$REC_PREP" native-owner '{"task_id":"old-task","task_type":"monitor"}')
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.limit_resume_task_id=\"another-owner\"" \
  --set ".repos[\"$REPO_KEY\"].day.limit_resume_generation=\"another-generation\"" >/dev/null
REC_REPLACED=$(recovery_read)
check_eq "changed snapshot cannot authorize the old stop" manual \
  "$(recovery_json "$(recovery_prepare native-owner "$REC_ORIGINAL")" .route)"
check_eq "changed wake after stop cannot authorize arming" manual \
  "$(recovery_json "$(recovery_authorize "$REC_PREP" native-owner '{"task_id":"old-task","task_type":"monitor"}')" .route)"
REC_PUB=$(recovery_publish "$REC_AUTH" new-racer fresh-racer)
check_eq "publication race reports lost with only the new cleanup target" '["lost","new-racer"]' \
  "$(printf '%s\n' "$REC_PUB" | jq -c '[.status,.stop_new_task]')"
check_eq "publication never adopts or overwrites the replacement" "$REC_REPLACED" "$(recovery_read)"

for REC_KIND in '"weekly"' null '"unrecognized"' 42; do
  seed_recovery reactive null null
  "$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.limit_kind=$REC_KIND" >/dev/null
  REC_ORIGINAL=$(recovery_read)
  check_eq "future park kind $REC_KIND refuses recovery" manual \
    "$(recovery_json "$(recovery_prepare "")" .route)"
  check_eq "future park kind $REC_KIND stays parked" "$REC_ORIGINAL" "$(recovery_read)"
done

# #2667: after lane freshness, wake preparation must bind the shared .day park,
# not the lane record that replaced DAY_SNAPSHOT. The lane fixture is itself a
# future reactive park so a swapped snapshot would publish a different generation.
run_lane_wake() {
  local day lane
  day=$(jq -nc '{
    active:false,
    parked_until:"2099-01-01T00:00:00Z",
    limit_kind:"rolling_window",
    limit_cause:"reactive",
    park_claim_token:null,
    park_generation:"park-shared-wake",
    limit_probe_fires_remaining:null,
    limit_resume_task_id:null,
    limit_resume_generation:null
  }')
  lane=$(jq -nc '{
    active:false,
    lane:"PM-C",
    parked_until:"2099-01-01T00:00:00Z",
    limit_kind:"rolling_window",
    limit_cause:"reactive",
    park_claim_token:null,
    park_generation:"park-lane-wake",
    limit_probe_fires_remaining:null,
    limit_resume_task_id:null,
    limit_resume_generation:null
  }')
  "$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day=$day" \
    --set ".repos[\"$REPO_KEY\"].day_lanes={\"PM-C\":$lane}" >/dev/null || return
  PM_DAY_LANE=PM-C SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    bash -c "$BLOCK_REC_SNAPSHOT"$'\n'"$BLOCK_START_FRESH"$'\n'"$BLOCK_PARK_ROUTE"$'\n'"$BLOCK_REC_PREP"
}
LANE_WAKE=$(run_lane_wake)
check_eq "lane wake: startup selects the shared rolling park" recover:oneshot \
  "$(field "$LANE_WAKE" PARK_ROUTE)"
LANE_WAKE_JSON=$(printf '%s\n' "$LANE_WAKE" | sed -n '/^{/{p;q;}')
check_eq "lane wake: empty slot needs no stop" empty \
  "$(printf '%s\n' "$LANE_WAKE_JSON" | jq -r '.route')"
check_eq "lane wake: binding is the shared park generation" park-shared-wake \
  "$(printf '%s\n' "$LANE_WAKE_JSON" | jq -r '.binding.park_generation')"

seed_recovery preemptive 2 null
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.parked_until=\"2020-01-01T00:00:00Z\"" >/dev/null
REC_PREP=$(recovery_prepare "")
check_eq "delayed positive probe can recover past the nominal deadline" empty "$(recovery_json "$REC_PREP" .route)"
REC_AUTH=$(recovery_authorize "$REC_PREP" "" null)
check_eq "delayed recovery retains its positive count" 2 "$(recovery_json "$REC_AUTH" .binding.limit_probe_fires_remaining)"
REC_PUB=$(recovery_publish "$REC_AUTH" delayed-task delayed-generation)
check_eq "delayed bounded probe publishes its new wake" armed "$(recovery_json "$REC_PUB" .status)"
seed_recovery preemptive null null
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.parked_until=\"2020-01-01T00:00:00Z\"" >/dev/null
check_eq "an expired known reset still refuses replacement" manual "$(recovery_json "$(recovery_prepare "")" .route)"

seed_recovery preemptive 0 null
check_eq "spent probe stays parked" manual "$(recovery_json "$(recovery_prepare "")" .route)"
seed_recovery preemptive null null
"$SESSION_STATE_SH" --set ".repos[\"$REPO_KEY\"].day.limit_cause=null" \
  --set ".repos[\"$REPO_KEY\"].day.park_claim_token=\"incomplete\"" >/dev/null
check_eq "unfinished claim cannot authorize a wake" manual "$(recovery_json "$(recovery_prepare "")" .route)"


# The abort release must be keyed on the claim's own token (#1596), never on the
# claim's timestamp (#1445's finding) and no longer on `limit_cause` alone. With
# a KNOWN reset, 2D.7's PARK_EPOCH *is* the vendor reset epoch, and a reactive
# kill parking off the same signal computes the same instant — so
# `--expect "<our timestamp>"` matches a park that is not ours and clears a real
# one while its wake stays armed. The collision is constructed exactly here: both
# paths carry the identical parked_until. The token is unaffected by it, because
# a reactive claim retires the token rather than reproducing it.
COLLIDING_TS="2026-08-28T09:00:00Z"
seed_day_state
COLLIDING_TOK="$(claim_and_token "$(iso_to_epoch "$COLLIDING_TS")")"
jq --arg k "$REPO_KEY" --arg ts "$COLLIDING_TS" '.repos[$k].day.parked_until=$ts
  | .repos[$k].day.limit_cause="reactive" | .repos[$k].day.park_claim_token=null
  | .repos[$k].day.limit_resume_task_id="reactive-task"
  | .repos[$k].day.limit_resume_generation="limit-gen-1"
  | .repos[$k].day.consecutive_limit_hits=2' "$STATE_FILE" > "$STATE_FILE.tmp" \
  && mv "$STATE_FILE.tmp" "$STATE_FILE"
check_eq "release: loses to a reactive park sharing the same timestamp" "PARK_RELEASE=superseded" \
  "$(run_release "$COLLIDING_TOK" | tail -1)"
check_eq "release: the reactive park survives" "$COLLIDING_TS" "$(day_get parked_until)"
check_eq "release: the reactive wake survives"  "reactive-task" "$(day_get limit_resume_task_id)"
# Non-vacuity: the old timestamp-keyed shape would have cleared that same park,
# which is the bug the gate change fixes — so it must NOT be what we ship.
STALE_RC=0
"$SESSION_STATE_SH" --cas ".repos[\"$REPO_KEY\"].day.parked_until=null" \
  --expect "\"$COLLIDING_TS\"" >/dev/null 2>&1 || STALE_RC=$?
check_eq "control: the timestamp-keyed release WOULD have cleared it" "0" "$STALE_RC"
check_eq "control: ...leaving a wake armed over no park" "null" "$(day_get parked_until)"
# Positive control: an abort with no competing park still clears its own claim.
seed_day_state
OWN_TOK="$(claim_and_token)"
check_eq "release: an uncontended abort clears its own claim" "PARK_RELEASE=released" \
  "$(run_release "$OWN_TOK" | tail -1)"
check_eq "release: parked_until cleared" "null" "$(day_get parked_until)"
check_eq "release: the claim's kind retired with it" "null" "$(day_get limit_kind)"
check_eq "release: the -1 sentinel retired with it" "null" "$(day_get limit_probe_fires_remaining)"
check_eq "release: the token retired with it" "null" "$(day_get park_claim_token)"
# A release with no token in hand cannot prove ownership, so it must clear
# nothing rather than fall through to a match-anything compare.
seed_day_state
NOTOK_TOK="$(claim_and_token)"
check_eq "release: an empty token fails closed" "PARK_RELEASE=error rc=token" "$(run_release "" | tail -1)"
check_eq "release token guard: the claim survives" "$NOTOK_TOK" "$(day_get park_claim_token)"
require_text "the release is keyed on the claim token, not the timestamp or the cause" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" \
  'Gate the release on your claim token, not on your own timestamp and not on `limit_cause`'

# Exit 6 is a lock timeout and documented as retryable, so the release retries it
# once instead of abandoning its own claim. Stub `session-state.sh` to fail the
# first write with 6 and delegate every later call to the real script: a release
# that retries reports `released` and leaves the record cleared, one that does not
# reports `error rc=6` and leaves its token standing.
RETRY_STUB_DIR="$(mktemp -d)"
cat >"$RETRY_STUB_DIR/session-state.sh" <<STUB
#!/usr/bin/env bash
if [ ! -e "$RETRY_STUB_DIR/fired" ]; then : >"$RETRY_STUB_DIR/fired"; exit 6; fi
exec "$SESSION_STATE_SH" "\$@"
STUB
chmod +x "$RETRY_STUB_DIR/session-state.sh"
seed_day_state
RETRY_TOK="$(claim_and_token)"
RETRY_OUT="$(SESSION_STATE_SH="$RETRY_STUB_DIR/session-state.sh" REPO_KEY="$REPO_KEY" \
  PARK_CLAIM_TOKEN="$RETRY_TOK" bash -c "$BLOCK_RELEASE" 2>/dev/null | tail -1)"
check_eq "release: a lock timeout is retried, not abandoned" "PARK_RELEASE=released" "$RETRY_OUT"
check_eq "release retry: the record really cleared" "null" "$(day_get park_claim_token)"
check_eq "release retry: parked_until cleared with it" "null" "$(day_get parked_until)"
# Control: the stub fires only once, so a release that never retried would have
# stopped at the timeout. Re-arm it against a release that cannot win anyway and
# confirm the first call is what the stub consumed.
rm -f "$RETRY_STUB_DIR/fired"
seed_day_state
NORETRY_TOK="$(claim_and_token)"
NORETRY_OUT="$(SESSION_STATE_SH="$RETRY_STUB_DIR/session-state.sh" REPO_KEY="$REPO_KEY" \
  PARK_CLAIM_TOKEN="not-$NORETRY_TOK" bash -c "$BLOCK_RELEASE" 2>/dev/null | tail -1)"
check_eq "release retry: a retried non-owner still stands down" "PARK_RELEASE=superseded" "$NORETRY_OUT"
check_eq "release retry control: the real claim survives it" "$NORETRY_TOK" "$(day_get park_claim_token)"
rm -rf "$RETRY_STUB_DIR"
require_text "the release retries a documented-retryable lock timeout" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" \
  'Exit 6 is a lock timeout and documented as retryable'

# ---------------------------------------------------------------------------
echo "== Three-valued limit_probe_fires_remaining (issue #1445) =="
# ---------------------------------------------------------------------------
# `null` used to mean two incompatible things: "reset time known — re-arm the
# sleep-until-reset one-shot" and "reset unknown, bound not written yet". The
# claim now stamps `-1` for the second, so the minutes-long window between the
# claim and the record reads honestly instead of ordering the wrong wake.
seed_day_state
run_claim >/dev/null
check_eq "claim: unknown reset stamps the -1 sentinel" "-1" \
  "$(day_get limit_probe_fires_remaining)"

seed_day_state
run_claim "$(( $(date -u +%s) + 3600 ))" >/dev/null
check_eq "claim: known reset keeps null (legacy meaning preserved)" "null" \
  "$(day_get limit_probe_fires_remaining)"

# The record replaces the sentinel with the real bound, in its own single write.
seed_day_state
run_claim >/dev/null
run_record false "$(day_get park_claim_token)" >/dev/null
check_eq "record: the real bound replaces the sentinel" "12" \
  "$(day_get limit_probe_fires_remaining)"

# A probe fire arriving against the sentinel has no bound to spend: the
# non-negative-integer guard must reject it rather than treat -1 as a count.
seed_probe_state -1
check_eq "probe: the -1 sentinel fails closed, never decrements" "PROBE=fail-closed" \
  "$(run_probe "$GEN" critical | tail -1)"
check_eq "probe: the sentinel is left untouched" "-1" "$(day_get limit_probe_fires_remaining)"

# Recovery and teardown must know the third value, or -1 silently falls into the
# null branch and re-arms the very wake the teardown stopped.
require_text "the bound is documented three-valued" "$REPO_ROOT/.claude/skills/pm/modules/day-park-preemptive.md" 'bound field is three-valued'
require_text "schema documents the three-valued bound" "$SCHEMA" 'THREE-VALUED'
require_text "day-mode doc records the sentinel"  "$DAY_MODE_DOC" 'probe bound is three-valued'

# ---------------------------------------------------------------------------
echo "== Negative control: the 2D.7 blocks require the composed primitive =="
# ---------------------------------------------------------------------------
# Non-vacuity for the whole atomicity section above. Those blocks are only
# meaningful if they genuinely depend on #1445's composed --cas, so run them
# against a session-state.sh WITHOUT the composition: they must FAIL there, not
# quietly succeed by some other route.
#
# The control is materialised inside a real detached git worktree rather than a
# flat copy in a temp dir. session-state.sh resolves state-lock.sh,
# lib/repo-normalizer.sh and ../reference/session-state-schema.json relative to
# its OWN location, so a lone copy aborts on a missing sibling and "fails" for
# the wrong reason — a control that proves nothing about the composition.
#
# The composition is removed by re-narrowing the two parser guards, literally
# (awk index/substr, no regex — the guard text is full of regex metacharacters).
# The substitution is idempotent: against a tree that never had the composition
# it is a no-op and the checkout is already the control, so this cannot go
# vacuous once origin/main carries the fix.
CTRL_ROOT="$(mktemp -d)"
CTRL_DIR="$CTRL_ROOT/base"        # must not exist — `git worktree add` creates it
if git -C "$REPO_ROOT" worktree add --detach --quiet "$CTRL_DIR" HEAD >/dev/null 2>&1; then
  PASS=$((PASS + 1)); echo "ok   — control worktree created (detached, siblings intact)"
else
  # Fail closed: a control that could not be built is not a control that passed.
  CTRL_DIR=""
  FAIL=$((FAIL + 1)); echo "FAIL — could not create the control worktree; the atomicity section is unverified"
fi

if [[ -n "$CTRL_DIR" ]]; then
  CTRL_SS="$CTRL_DIR/.claude/scripts/session-state.sh"
  awk '
  BEGIN {
    set_new = "if [[ -n \"$MODE\" && \"$MODE\" != \"set\" && \"$MODE\" != \"cas\" ]]; then"
    set_old = "if [[ -n \"$MODE\" && \"$MODE\" != \"set\" ]]; then"
    cas_new = "if [[ -n \"$MODE\" && \"$MODE\" != \"cas\" && \"$MODE\" != \"set\" ]]; then"
    cas_old = "if [[ -n \"$MODE\" && \"$MODE\" != \"cas\" ]]; then"
  }
  {
    i = index($0, set_new)
    if (i > 0) { print substr($0, 1, i - 1) set_old; next }
    i = index($0, cas_new)
    if (i > 0) { print substr($0, 1, i - 1) cas_old; next }
    print
  }' "$CTRL_SS" > "$CTRL_SS.stripped" && mv "$CTRL_SS.stripped" "$CTRL_SS"
  chmod +x "$CTRL_SS"

  if bash -n "$CTRL_SS" 2>/dev/null; then
    PASS=$((PASS + 1)); echo "ok   — control script still parses after the strip"
  else
    FAIL=$((FAIL + 1)); echo "FAIL — the strip broke the control script (it would fail for the wrong reason)"
  fi

  # Read the control RUN, not just its verdict: prove the control is a WORKING
  # script that refuses only the composition, never a broken one that refuses
  # everything. Both single-flag modes must still behave.
  CTRL_HOME="$(mktemp -d)"
  CTRL_SET_RC=0
  HOME="$CTRL_HOME" bash "$CTRL_SS" --raw-path --set '.probe=ok' >/dev/null 2>&1 || CTRL_SET_RC=$?
  check_eq "control: a plain --set still works" "0" "$CTRL_SET_RC"
  CTRL_CAS_RC=0
  HOME="$CTRL_HOME" bash "$CTRL_SS" --raw-path --cas '.slot="claimed"' --expect null >/dev/null 2>&1 || CTRL_CAS_RC=$?
  check_eq "control: a plain --cas still works" "0" "$CTRL_CAS_RC"
  CTRL_COMPOSED_RC=0
  HOME="$CTRL_HOME" bash "$CTRL_SS" --raw-path --cas '.other="x"' --expect null \
    --set '.extra=1' >/dev/null 2>&1 || CTRL_COMPOSED_RC=$?
  check_eq "control: the composition is refused as a usage error (exit 2)" "2" "$CTRL_COMPOSED_RC"
  rm -rf "$CTRL_HOME"

  # The blocks themselves, against that control. `written` / `armed` here would
  # mean the sections above pass without the primitive — i.e. prove nothing.
  seed_day_state
  # Claim through the REAL helper first: an assignment prefix is visible to the
  # expansions of the assignments after it, so inlining this beside
  # SESSION_STATE_SH="$CTRL_SS" would claim through the control and hand the
  # block an empty token — failing on the token guard instead of on the
  # composition, which is the one thing this control exists to prove.
  CTRL_CLAIM_TOKEN="$(claim_and_token)"
  CTRL_RECORD_OUT=$(SESSION_STATE_SH="$CTRL_SS" REPO_KEY="$REPO_KEY" \
    PARK_RESET_KNOWN=false PROBE_MAX_FIRES=12 NEW_HITS=1 \
    PARK_CLAIM_TOKEN="$CTRL_CLAIM_TOKEN" \
    bash -c "$BLOCK_RECORD" 2>/dev/null | tail -1)
  check_eq "control: the park record cannot be written without composition" \
    "PARK_RECORD=error rc=2" "$CTRL_RECORD_OUT"
  check_eq "control: and it claimed no cause" "null" "$(day_get limit_cause)"

  seed_day_state
  CTRL_2D6_OUT=$(SESSION_STATE_SH="$CTRL_SS" REPO_KEY="$REPO_KEY" \
    PARKED_UNTIL="2026-08-28T04:00:00Z" LIMIT_KIND="rolling_window" NEW_HITS=1 \
    bash -c "$BLOCK_2D6" 2>/dev/null | tail -1)
  check_eq "control: the reactive claim cannot be written without composition" \
    "PARK_CLAIM=error rc=2" "$CTRL_2D6_OUT"
  check_eq "control: and it claimed no reactive cause" "null" "$(day_get limit_cause)"

  seed_completed_park
  CTRL_WAKE_OUT=$(SESSION_STATE_SH="$CTRL_SS" STATE_FILE="$STATE_FILE" REPO_KEY="$REPO_KEY" \
    WAKE_TASK_ID=probe-task WAKE_GENERATION=probe-gen-ctl \
    bash -c "$BLOCK_WAKE" 2>/dev/null | tail -1)
  check_eq "control: the wake identity cannot be published without composition" \
    "WAKE_PUBLISH=failed" "$CTRL_WAKE_OUT"
  check_eq "control: and no task id was published" "null" "$(day_get limit_resume_task_id)"
fi


echo "== Saved day goal and digest streak =="

DAY_ARM="$REPO_ROOT/.claude/skills/pm/modules/day-arm.md"
DAY_TICK="$REPO_ROOT/.claude/skills/pm/modules/day-tick.md"
BLOCK_SAVED_GOAL=$(extract_skill_bash "$DAY_ARM" pm-day-arm-prior-goal)
BLOCK_GOAL_INIT=$(extract_skill_bash "$DAY_ARM" pm-day-arm-init)
BLOCK_DIGEST_STREAK=$(extract_skill_bash "$DAY_TICK" pm-day-tick-digest-streak)
BLOCK_DIGEST_CADENCE=$(extract_skill_bash "$DAY_TICK" pm-day-tick-effective-cadence)
DAY_PATH=".repos[\"$REPO_KEY\"].day"
run_goal_arm() {
  local state_helper="${2:-$SESSION_STATE_SH}" reservation
  reservation=$("$SESSION_STATE_SH" --get-json "$DAY_PATH") || return
  DAY_ARM_GENERATION=goal-test DAY_RESERVATION="$reservation" PMM_EXPECTED=false \
  SESSION_STATE_SH="$state_helper" REPO_KEY="$REPO_KEY" BUSINESS_GOAL="$1" \
    COMPETING_GOAL="${3:-}" NOW=2026-11-11T19:30:00Z DAY_CADENCE_MIN=5 \
    MAX_PIPELINE_FAILURES=3 PRIOR_HITS=0 bash -u -c \
    "$BLOCK_SAVED_GOAL"$'\n''if [ -n "$COMPETING_GOAL" ]; then
      "$SESSION_STATE_SH" --set "$DAY_STATE_PATH.goal=$COMPETING_GOAL" || exit 99
    fi'$'\n'"$BLOCK_GOAL_INIT"$'\n''exit "$INIT_RC"'
}
read_goal() { "$SESSION_STATE_SH" --get-json "$DAY_PATH.goal"; }
write_goal() { "$SESSION_STATE_SH" --set "$DAY_PATH.goal=$1" >/dev/null; }

seed_day_state
"$SESSION_STATE_SH" --set '.pmm_active=false' --set "$DAY_PATH.active=true" \
  --set "$DAY_PATH.stop_requested=false" --set "$DAY_PATH.monitor_generation=\"goal-test\"" \
  --set "$DAY_PATH.monitor_task_id=null" >/dev/null
run_goal_arm "" || exit 1
check_eq "an absent saved goal remains JSON null" null "$(read_goal)"
write_goal '"stabilize incoming work"'
run_goal_arm "" || exit 1
check_eq "plain saved goal survives resume" '"stabilize incoming work"' "$(read_goal)"
SAVED_GOAL=$(jq -cn --arg goal $'  quotes " and backslash \\; line\nUTF-8 π\n\n' '$goal')
write_goal "$SAVED_GOAL"
run_goal_arm "" || exit 1
check_eq "resume preserves whitespace, escapes and trailing newlines" "$SAVED_GOAL" "$(read_goal)"
write_goal '"null"'
run_goal_arm "" || exit 1
check_eq "literal null remains a string" '"null"' "$(read_goal)"
run_goal_arm $'override\n' || exit 1
check_eq "an explicit goal wins without losing trailing whitespace" '"override\n"' "$(read_goal)"
write_goal '"older saved goal"'
GOAL_RC=0
run_goal_arm "" "$SESSION_STATE_SH" '"newer explicit goal"' >/dev/null 2>&1 || GOAL_RC=$?
check_eq "a newer state write defeats stale resume initialization" 7 "$GOAL_RC"
check_eq "the stale resume leaves the newer explicit goal" '"newer explicit goal"' "$(read_goal)"
write_goal '{"wrong":"type"}'
GOAL_RC=0
GOAL_BEFORE=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
run_goal_arm 'new goal' || GOAL_RC=$?
check_eq "an unreadable saved goal holds initialization" 4 "$GOAL_RC"
check_eq "unreadable goal leaves the original state intact" "$GOAL_BEFORE" "$("$SESSION_STATE_SH" --get-json "$DAY_PATH")"

GOAL_RETRY_WRAPPER="$STUB_DIR/goal-retry-state.sh"
cat > "$GOAL_RETRY_WRAPPER" <<'GOAL_RETRY'
#!/usr/bin/env bash
[[ -x "${ACTUAL_STATE_HELPER:-}" && "$ACTUAL_STATE_HELPER" != "$0" ]] || exit 2
if [[ "$1" == --get-json ]]; then
  first=false
  [[ -e "$GOAL_READ_LOG" ]] || first=true
  printf '%s\n' read >> "$GOAL_READ_LOG"
  [[ "$first" != true && "$GOAL_LOCK_PERSISTS" != true ]] || exit 6
fi
exec "$ACTUAL_STATE_HELPER" "$@"
GOAL_RETRY
chmod +x "$GOAL_RETRY_WRAPPER"
write_goal '"keep on retry"'
ACTUAL_STATE_HELPER="$SESSION_STATE_SH" GOAL_READ_LOG="$STUB_DIR/goal-read-retry" \
  GOAL_LOCK_PERSISTS=false run_goal_arm "" "$GOAL_RETRY_WRAPPER" || exit 1
check_eq "a transient lock timeout triggers one retry" 2 "$(grep -c '^read$' "$STUB_DIR/goal-read-retry")"
check_eq "successful retry preserves the goal" '"keep on retry"' "$(read_goal)"
GOAL_BEFORE=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
GOAL_RC=0
ACTUAL_STATE_HELPER="$SESSION_STATE_SH" GOAL_READ_LOG="$STUB_DIR/goal-read-timeout" \
  GOAL_LOCK_PERSISTS=true run_goal_arm "override" "$GOAL_RETRY_WRAPPER" || GOAL_RC=$?
check_eq "a persistent read timeout stops after one retry" 2 "$(grep -c '^read$' "$STUB_DIR/goal-read-timeout")"
check_eq "persistent timeout remains the original read error" 6 "$GOAL_RC"
check_eq "persistent timeout leaves state intact" "$GOAL_BEFORE" "$("$SESSION_STATE_SH" --get-json "$DAY_PATH")"

echo "== Atomic day startup reservation =="

DAY_PRE="$REPO_ROOT/.claude/skills/pm/modules/day-preconditions.md"
BLOCK_START_FRESH=$(extract_skill_bash "$DAY_PRE" pm-day-start-freshness) || exit 1
BLOCK_START_OWNER=$(extract_skill_bash "$DAY_PRE" pm-day-start-ownership) || exit 1
BLOCK_START_PUBLISH=$(extract_skill_bash "$DAY_ARM" pm-day-start-publish) || exit 1
run_start() {
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" \
    DAY_SNAPSHOT="$1" DAY_SNAPSHOT_RC=0 PMM_EXPECTED=false DAY_CADENCE_MIN=5 \
    NOW=2026-01-01T00:00:00Z MAX_PIPELINE_FAILURES=3 PRIOR_HITS=0 \
    bash -u -c "$BLOCK_START_OWNER"$'\n'"$2"
}
start_route() {
  DAY_SNAPSHOT="$1" DAY_SNAPSHOT_RC=0 bash -u -c \
    'date() { printf "%s\n" 1767225600; }'$'\n'"$BLOCK_START_FRESH"
}

START_INACTIVE='{"active":false,"goal":"retained"}'
"$SESSION_STATE_SH" --set ".pmm_active=false" --set "$DAY_PATH=$START_INACTIVE" >/dev/null
START_SNAPSHOT=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
START_ATTEMPT='rc=0; pm_day_claim_start || rc=$?; printf "%s %s\n" "$rc" "$DAY_ARM_GENERATION"'
run_start "$START_SNAPSHOT" "$START_ATTEMPT" > "$TMP_HOME/start-first.log" & START_FIRST_PID=$!
run_start "$START_SNAPSHOT" "$START_ATTEMPT" > "$TMP_HOME/start-second.log" & START_SECOND_PID=$!
wait "$START_FIRST_PID" || exit 1
wait "$START_SECOND_PID" || exit 1
check_eq "exactly one simultaneous day reservation wins" $'0\n7' \
  "$(cut -d ' ' -f1 "$TMP_HOME/start-first.log" "$TMP_HOME/start-second.log" | sort)"
START_WINNER=$(awk '$1 == 0 {print $2}' "$TMP_HOME/start-first.log" "$TMP_HOME/start-second.log")
START_WINNER_DAY=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
check_eq "the loser leaves the winner and its empty task slot intact" \
  "$START_WINNER null retained" \
  "$(jq -r '[.monitor_generation, (.monitor_task_id | tostring), .goal] | join(" ")' <<< "$START_WINNER_DAY")"

# A park can arrive after the normal route and before the startup claim.
"$SESSION_STATE_SH" --set "$DAY_PATH=$START_INACTIVE" >/dev/null
START_SNAPSHOT=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
"$SESSION_STATE_SH" --set "$DAY_PATH.parked_until=\"2026-01-01T00:10:00Z\"" \
  --set "$DAY_PATH.limit_kind=\"rolling_window\"" >/dev/null
PARK_AFTER_ROUTE=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
START_LOST=$(run_start "$START_SNAPSHOT" "$START_ATTEMPT" | cut -d ' ' -f1)
check_eq "a park created after normal routing defeats the claim" 7 "$START_LOST"
check_eq "failed claim preserves the new park" "$PARK_AFTER_ROUTE" \
  "$("$SESSION_STATE_SH" --get-json "$DAY_PATH")"

START_STALE='{"active":true,"last_tick_at":"2025-12-31T23:40:00Z","cadence_effective_minutes":5,"goal":"retained"}'
check_eq "a stale day is reclaimable" DAY_START_ROUTE=stale "$(start_route "$START_STALE")"
START_AGED=$(jq -c '.monitor_generation="day-0123456789abcdef0123456789abcdef" |
  .monitor_task_id=null' <<< "$START_STALE")
check_eq "an aged unpublished startup still owns dispatch" DAY_START_ROUTE=reserved \
  "$(start_route "$START_AGED")"
START_PUBLISHED=$(jq -c '.monitor_task_id="native-monitor"' <<< "$START_AGED")
check_eq "a stale published loop keeps the usual recovery route" DAY_START_ROUTE=stale \
  "$(start_route "$START_PUBLISHED")"
FLEET_RESERVE=$(extract_skill_bash "$REPO_ROOT/.claude/skills/pr-monitor-and-manage/SKILL.md" \
  pm-fleet-day-reservation) || exit 1
fleet_reservation() {
  "$SESSION_STATE_SH" --set "$DAY_PATH=$1" >/dev/null || return
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" bash -u -c "$FLEET_RESERVE"
}
check_eq "the fleet also holds on an aged day startup" DAY_RESERVATION_STATE=reserved \
  "$(fleet_reservation "$START_AGED")"
check_eq "the fleet keeps ordinary stale published-loop checks" DAY_RESERVATION_STATE=ordinary \
  "$(fleet_reservation "$START_PUBLISHED")"
check_eq "the fleet holds on unreadable reservation evidence" DAY_RESERVATION_STATE=unreadable \
  "$(fleet_reservation '[]')"
check_eq "a widened cadence preserves a live day" DAY_START_ROUTE=live \
  "$(start_route "$(jq -c '.cadence_effective_minutes=30' <<< "$START_STALE")")"
"$SESSION_STATE_SH" --set "$DAY_PATH=$START_STALE" >/dev/null
START_SNAPSHOT=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
START_RACE=$(run_start "$START_SNAPSHOT" 'pm_day_claim_start || exit $?
  "$SESSION_STATE_SH" --set ".pmm_active=true" || exit $?
  renewed=0; pm_day_renew_start || renewed=$?
  pm_day_release_start || exit $?
  printf "%s\n" "$renewed"')
check_eq "stale recovery claims but a fleet conflict stops dispatch" 7 "$START_RACE"
check_eq "fleet-conflict release keeps the saved goal" '[false,null,"retained"]' \
  "$("$SESSION_STATE_SH" --get-json "$DAY_PATH" | jq -c '[.active,.monitor_generation,.goal]')"

"$SESSION_STATE_SH" --set '.pmm_active=false' --set "$DAY_PATH=$START_INACTIVE" >/dev/null
START_SNAPSHOT=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
START_REPLACED=$(run_start "$START_SNAPSHOT" 'pm_day_claim_start || exit $?
  "$SESSION_STATE_SH" --set "$DAY_STATE_PATH.monitor_generation=\"new-owner\"" \
    --set "$DAY_STATE_PATH.monitor_task_id=\"new-task\"" || exit $?
  renew_rc=0; pm_day_renew_start || renew_rc=$?
  release_rc=0; pm_day_release_start || release_rc=$?
  printf "%s %s\n" "$renew_rc" "$release_rc"')
check_eq "a replacement defeats both renewal and cleanup" "7 7" "$START_REPLACED"
check_eq "replacement identity is preserved" '["new-owner","new-task"]' \
  "$("$SESSION_STATE_SH" --get-json "$DAY_PATH" | jq -c '[.monitor_generation,.monitor_task_id]')"

"$SESSION_STATE_SH" --set "$DAY_PATH=$START_INACTIVE" >/dev/null
START_SNAPSHOT=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
START_INIT='pm_day_claim_start || exit $?
  pm_day_renew_start || exit $?'$'\n'"$BLOCK_SAVED_GOAL"$'\n'"$BLOCK_GOAL_INIT"$'\n''[ "$INIT_RC" -eq 0 ] || exit "$INIT_RC"'
START_PUBLISH=$(run_start "$START_SNAPSHOT" "$START_INIT"$'\n''MONITOR_TASK_ID=own-task'$'\n'"$BLOCK_START_PUBLISH"$'\n''printf "%s %s\n" "$PUBLISH_RC" "$DAY_GENERATION"')
check_eq "the owned initialization publishes exactly its task and generation" \
  "0 $("$SESSION_STATE_SH" --get "$DAY_PATH.monitor_generation")" "$START_PUBLISH"
check_eq "the task and goal remain bound to the published day" '["own-task","retained"]' \
  "$("$SESSION_STATE_SH" --get-json "$DAY_PATH" | jq -c '[.monitor_task_id,.goal]')"

"$SESSION_STATE_SH" --set "$DAY_PATH=$START_INACTIVE" >/dev/null
START_SNAPSHOT=$("$SESSION_STATE_SH" --get-json "$DAY_PATH")
START_AFTER_INIT=$(run_start "$START_SNAPSHOT" "$START_INIT"$'\n''
  "$SESSION_STATE_SH" --set "$DAY_STATE_PATH.monitor_generation=\"new-owner\"" \
    --set "$DAY_STATE_PATH.monitor_task_id=\"new-task\"" || exit $?
  MONITOR_TASK_ID=own-task'$'\n'"$BLOCK_START_PUBLISH"$'\n''
  release_rc=0; pm_day_release_start || release_rc=$?
  printf "%s %s\n" "$PUBLISH_RC" "$release_rc"')
check_eq "replacement between initialization and publication wins" '7 7' "$START_AFTER_INIT"
check_eq "failed publication leaves the replacement wake untouched" '["new-owner","new-task"]' \
  "$("$SESSION_STATE_SH" --get-json "$DAY_PATH" | jq -c '[.monitor_generation,.monitor_task_id]')"

run_digest_case() {
  local prior_streak="$1" new_digest="$2" base="$3"
  "$SESSION_STATE_SH" --set "$DAY_PATH.digest=\"sha256:same\"" \
    --set "$DAY_PATH.digest_streak=$prior_streak" --set "$DAY_PATH.cadence_base_minutes=$base" >/dev/null
  SESSION_STATE_SH="$SESSION_STATE_SH" REPO_KEY="$REPO_KEY" DAY_DIGEST="$new_digest" \
    bash -u -c "$BLOCK_DIGEST_STREAK"$'\n'"$BLOCK_DIGEST_CADENCE"$'\n''printf "%s %s\n" "$DAY_STREAK" "$DAY_EFF_MIN"'
}
check_eq "same digest advances at base cadence" '2 4' "$(run_digest_case 1 sha256:same 4)"
check_eq "third equal digest widens cadence to its floor" '3 15' "$(run_digest_case 2 sha256:same 4)"
check_eq "ninth equal digest reaches the freeze threshold" '9 18' "$(run_digest_case 8 sha256:same 6)"
check_eq "different digest resets streak and cadence" '0 6' "$(run_digest_case 8 sha256:different 6)"

echo
echo "passed: $PASS   failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
