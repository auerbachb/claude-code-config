#!/usr/bin/env bash
# Pins the /pm round-table contract (issue #2343): the full "Running now"
# table is shown once at dispatch and again at least hourly while work is
# active, even when nothing changed. The 30-minute changed-board report stays
# a change gate. These checks read skill and script text; they do not launch
# a round.
# catalog: tests — Locks the /pm round table at dispatch and at least hourly, including the unchanged-board floor, against skill and script text
#
# Run from repo root: bash .claude/scripts/tests/pm-round-table-cadence.test.sh
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
PROGRESS="$REPO_ROOT/.claude/skills/pm/modules/flow/progress.md"
LAUNCH="$REPO_ROOT/.claude/skills/pm/modules/flow/launch.md"
DAY_TICK="$REPO_ROOT/.claude/skills/pm/modules/day-tick.md"
DECISION="$REPO_ROOT/.claude/reference/decision-only-output.md"
TEMPLATES="$REPO_ROOT/.claude/reference/pm-output-templates.md"
ESTIMATES="$REPO_ROOT/.claude/reference/time-estimates.md"
SUBAGENT="$REPO_ROOT/.claude/skills/subagent/SKILL.md"
REPORT="$REPO_ROOT/.claude/scripts/lib/pm-report.py"
FRESHNESS="$REPO_ROOT/.claude/scripts/table-freshness.sh"
SCHEDULING="$REPO_ROOT/.claude/rules/scheduling-reliability.md"

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   — $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL — $1"; }

has() { # has <desc> <file> <fixed-string>
  [[ -r "$2" ]] || { bad "$1 (unreadable ${2#"$REPO_ROOT"/})"; return; }
  if grep -qF -- "$3" "$2"; then
    ok "$1"
  else
    bad "$1 (missing in ${2#"$REPO_ROOT"/}: $3)"
  fi
}

lacks() { # lacks <desc> <file> <fixed-string>
  [[ -r "$2" ]] || { bad "$1 (unreadable ${2#"$REPO_ROOT"/})"; return; }
  if grep -qF -- "$3" "$2"; then
    bad "$1 (still present in ${2#"$REPO_ROOT"/}: $3)"
  else
    ok "$1"
  fi
}

for f in "$PROGRESS" "$LAUNCH" "$DAY_TICK" "$DECISION" "$TEMPLATES" \
         "$ESTIMATES" "$SUBAGENT" "$REPORT" "$FRESHNESS" "$SCHEDULING"; do
  [[ -r "$f" ]] || bad "readable: ${f#"$REPO_ROOT"/}"
done

# --- shown once at dispatch, running and queued together ---------------------
has "progress: table once at dispatch with running and queued rows" \
  "$PROGRESS" "shown once at dispatch, running and queued rows together"
has "progress: do not wait for the first scheduled report" \
  "$PROGRESS" "rather than waiting for the first scheduled report"
has "launch: same dispatch table, running and queued rows together" \
  "$LAUNCH" 'prints the full "Running now" table once, running and queued rows together'
has "launch: dispatch does not wait for the scheduled report" \
  "$LAUNCH" "rather than waiting for the first scheduled report"
has "decision-only: one sentence for the dispatch table" \
  "$DECISION" 'the full "Running now" table is shown once, running and queued rows together'
has "time-estimates: dispatch prints the table once" \
  "$ESTIMATES" "is printed once at dispatch"
has "subagent: launch step prints the table" \
  "$SUBAGENT" 'Immediately after the batch is filed/queued, print the "Running now" table'

# --- at least hourly, including an unchanged board ---------------------------
has "progress: hourly re-show even when nothing changed" \
  "$PROGRESS" "re-shown at least once an hour even when nothing changed"
has "progress: 30-minute changed-board report keeps its rule" \
  "$PROGRESS" "The 30-minute changed-board report keeps its rule"
has "progress: a recorded render restarts the hour" \
  "$PROGRESS" "which restarts the hour"
has "progress: day tick still renders an unchanged board" \
  "$PROGRESS" "still renders the full table even when nothing changed"
has "day tick: hourly table when the changed-board report is not due" \
  "$DAY_TICK" "even when nothing changed and the 30-minute changed-board report is not due"
has "day tick: recording the hourly render restarts the hour" \
  "$DAY_TICK" "Recording that render restarts the hour"
has "decision-only: hourly table even when nothing changed" \
  "$DECISION" "at least once an hour even when nothing changed"
has "decision-only: any render, including /board, restarts the hour" \
  "$DECISION" "recording any render, including \`/board\`, restarts the hour"
has "templates: unchanged board does not make the 30-minute report due" \
  "$TEMPLATES" "an unchanged board does not make it due"
has "templates: hourly floor still renders when nothing changed" \
  "$TEMPLATES" 'at least once an hour even when nothing changed'
has "templates: a /board render restarts the hour" \
  "$TEMPLATES" "or a \`/board\` render, restarts the hour"
has "time-estimates: active work keeps the table under an hour old" \
  "$ESTIMATES" "never more than an hour old"

# The 30-minute report stays a change gate in the script, not only in prose.
has "pm-report: scheduled due still requires a changed digest" \
  "$REPORT" 'due = active and digest != previous["digest"] and now - previous["at"] >= minutes * 60'

# --- one answer on the floor line --------------------------------------------
has "progress: TABLE FLOOR means render the full table now" \
  "$PROGRESS" 'A `TABLE FLOOR:` line means render the full table now'
has "decision-only: TABLE FLOOR means render the full table now" \
  "$DECISION" "it means render the full table now"
has "subagent: TABLE FLOOR is an instruction to render" \
  "$SUBAGENT" 'A `TABLE FLOOR:` line from the armed watch is an instruction to render'
has "table-freshness: floor line tells the thread to re-render now" \
  "$FRESHNESS" 'TABLE FLOOR: the "Running now" table'
has "table-freshness: one-liner does not satisfy the floor" \
  "$FRESHNESS" "a one-liner does not satisfy this floor"
has "table-freshness: the floor is one hour" \
  "$FRESHNESS" "FLOOR_S_DEFAULT=3600"
has "scheduling: TABLE FLOOR lines do trigger output" \
  "$SCHEDULING" "TABLE FLOOR lines do"
lacks "decision-only: hourly floors are not called silent" \
  "$DECISION" "hourly board floors remain silent"
lacks "decision-only: floors remain silent is gone" \
  "$DECISION" "floors remain silent"
lacks "scheduling: table age alone no longer suppresses the floor" \
  "$SCHEDULING" "table age alone never"

# --- armed-floor check, and quiet when idle ----------------------------------
has "progress: dispatch checks table-freshness --status" \
  "$PROGRESS" 'table-freshness.sh --status'
has "progress: missing fresh render prints the dispatch DEGRADED line" \
  "$PROGRESS" 'DEGRADED: no fresh render recorded for this dispatch'
has "launch: dispatch runs the same --status floor check" \
  "$LAUNCH" 'table-freshness.sh --status'
has "day tick: dispatch runs the same --status floor check" \
  "$DAY_TICK" 'table-freshness.sh --status'
has "day tick: hourly path also consults --check" \
  "$DAY_TICK" 'table-freshness.sh --check'
has "progress: idle rounds stay quiet" \
  "$PROGRESS" "nothing is shown when nothing is running or queued"
has "day tick: idle rounds stay quiet" \
  "$DAY_TICK" "Idle rounds stay quiet"
has "decision-only: no always-on pulse" \
  "$DECISION" "no always-on pulse"
has "time-estimates: no always-on hourly pulse" \
  "$ESTIMATES" "no always-on hourly pulse"
has "templates: idle rounds stay quiet" \
  "$TEMPLATES" "Idle rounds stay quiet"

# The day-tick hourly rule belongs to D5, after the report gate and before
# the quiet-tick record, so a tick evaluates it on the same turn.
d5_line=$(grep -nF '**D5 — Persist status' "$DAY_TICK" | head -1 | cut -d: -f1)
hourly_line=$(grep -nF 'even when nothing changed and the 30-minute changed-board report is not due' "$DAY_TICK" | head -1 | cut -d: -f1)
quiet_line=$(grep -nF '**Record the quiet-tick contract**' "$DAY_TICK" | head -1 | cut -d: -f1)
if [[ -n "$d5_line" && -n "$hourly_line" && -n "$quiet_line" \
      && "$d5_line" -lt "$hourly_line" && "$hourly_line" -lt "$quiet_line" ]]; then
  ok "day tick: hourly table rule sits in D5 before the quiet-tick record"
else
  bad "day tick: hourly table rule is not between D5 and the quiet-tick record (d5=$d5_line hourly=$hourly_line quiet=$quiet_line)"
fi

echo
echo "pm-round-table-cadence: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
