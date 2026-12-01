#!/usr/bin/env bash
# desk/tests/tasks.test.sh — live tests for human tasks as desk items (issue
# #2565), against the database in HUMAN_QUEUE_DATABASE_URL.
#
# ISOLATION: that database is the live queue both machines share, so nothing
# here touches its default schema. Every run creates a throwaway schema named
# hq_test_<pid>_<random>_tasks, points the CLI at it with HUMAN_QUEUE_SCHEMA,
# and drops it on exit; the number of tables in `public` is asserted unchanged.
# owner-task.sh is a stub under a throwaway HOME. Nothing is written to GitHub.
#
# Skips with a notice (exit 0) when HUMAN_QUEUE_DATABASE_URL is unset. With the
# URL set, an unreachable database FAILS the suite.
#
# Asserts:
#   - migrate applies 019; a task id inserts, and a task id on a Decision or
#     a Decision id on a task does not
#   - `tasks` stores each open task (newline folded, why and source kept) and
#     not a done one; the desk answer stays empty; the stub is never `done`
#   - mine, tag, and snooze work on the ht- id; my list hides the snooze
#   - a later `tasks` keeps those fields, updates the question, and closes a
#     task that left the open list, still without a proof
#   - tick and the sweep do not list the task
#   - answer and a snooze of a task that is not open are refused
set -uo pipefail

TESTS_DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/testlib.sh
. "$TESTS_DIR/lib/testlib.sh"

hq_t_require_db "tasks.test.sh"

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: tasks.test.sh — jq is not installed (the desk skill needs it)"
  exit 0
fi

HQ_BIN_DIR="$HQ_T_DESK_DIR/bin"
# shellcheck source=../bin/lib/common.sh
. "$HQ_BIN_DIR/lib/common.sh"
# shellcheck source=../bin/lib/db.sh
. "$HQ_BIN_DIR/lib/db.sh"
HUMAN_QUEUE_SCHEMA=public hq_db_connect

S="hq_test_$$_$(printf '%05d' "$RANDOM")_tasks"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/hq-tasks-test.XXXXXX")
HOME_STUB="$TMP/home"
mkdir -p "$HOME_STUB/.claude/skills-worktree/.claude/scripts"
STUB="$HOME_STUB/.claude/skills-worktree/.claude/scripts/owner-task.sh"
STUB_LOG="$TMP/stub-log"
export STUB_LOG

admin_sql() { hq_psql -At -c "$1"; }
cleanup() {
  admin_sql "DROP SCHEMA IF EXISTS $S CASCADE;" >/dev/null 2>&1 \
    || echo "WARN: could not drop scratch schema $S — drop it by hand" >&2
  rm -rf "$TMP"
  hq__cleanup_tmp
}
trap cleanup EXIT

sql_in() { hq_psql -At -c "SET search_path TO $S; $1" 2>&1; }

# hq ARGS... — the CLI in the scratch schema, with the stubbed task list.
hq() {
  RC=0
  env HOME="$HOME_STUB" STUB_MODE="${STUB_MODE:-two}" HUMAN_QUEUE_SCHEMA="$S" \
    bash "$HQ_T_CLI" "$@" >"$TMP/out" 2>"$TMP/err" </dev/null || RC=$?
  OUT=$(cat "$TMP/out")
  ERR=$(cat "$TMP/err")
}

cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
line=""
for a in "$@"; do line="$line[$a]"; done
printf '%s\n' "$line" >> "$STUB_LOG"
case "${STUB_MODE:-two}" in
  two)
    printf '%s\n' '[{"id":"ht-0000aaaa","repo":"acme/web","what":"Fill in .env\nfor staging","why":"needs your API key","source":"PR #12","created_at":"2026-11-18T10:00:00Z","state":"open","done_at":null,"proof":null},{"id":"ht-0000bbbb","repo":"acme/web","what":"Accept the hosting terms","why":"only a person can accept an agreement","source":"issue #3","created_at":"2026-11-17T09:00:00Z","state":"open","done_at":null,"proof":null},{"id":"ht-0000cccc","repo":"acme/api","what":"Sign in to the registry","why":"interactive login","source":"thread abc","created_at":"2026-11-10T10:00:00Z","state":"done","done_at":"2026-11-11T00:00:00Z","proof":"npm whoami prints the account"}]'
    ;;
  one)
    printf '%s\n' '[{"id":"ht-0000aaaa","repo":"acme/web","what":"Fill in .env for production","why":"needs your API key","source":"PR #12","created_at":"2026-11-18T10:00:00Z","state":"open","done_at":null,"proof":null}]'
    ;;
  skew)
    printf '%s\n' '[{"id":"ht-0000eeee","repo":"acme/web","what":"Future clock","why":"","source":"","created_at":"2099-01-01T00:00:00Z","state":"open","done_at":null,"proof":null},{"id":"ht-0000ffff","repo":"acme/web","what":"No created time","why":"","source":"","created_at":null,"state":"open","done_at":null,"proof":null}]'
    ;;
esac
EOF
chmod +x "$STUB"

PUBLIC_BEFORE=$(admin_sql "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'")

hq migrate
check "migrate the scratch schema" "$RC" "0"
check_contains "migrate applies 019" "$OUT" "applied 019_task_items.sql"
if [ "$RC" -ne 0 ]; then
  printf '%s\n' "$ERR"
  hq_t_finish "tasks.test.sh"
  exit 1
fi
echo "scratch schema: $S"

# The open question the mirror will not collide with.
hq add --kind decision --repo acme/web --key pr-1 --question "Ship the upload fix?"
D1="$OUT"
check "add a Decision beside the tasks" "$RC" "0"

STUB_MODE=two
: > "$STUB_LOG"
hq tasks
check "tasks: exit 0" "$RC" "0"
check "tasks: the mirror is quiet when the store works" "$ERR" ""
check_contains "tasks: still prints the GitHub list" "$OUT" "ht-0000bbbb"
check_absent "tasks: a done task is not listed" "$OUT" "ht-0000cccc"
check "tasks: owner-task.sh was listed, never done" \
  "$(grep -c '\\[done\\]' "$STUB_LOG" || true)" "0"

check "two open tasks stored" \
  "$(sql_in "SELECT count(*) FROM items WHERE kind = 'task' AND status = 'open'")" "2"
check "the done task is not stored" \
  "$(sql_in "SELECT count(*) FROM items WHERE id = 'ht-0000cccc'")" "0"
check "a newline in the task text is one space" \
  "$(sql_in "SELECT question FROM items WHERE id = 'ht-0000aaaa'")" "Fill in .env for staging"
check "why and source are the context" \
  "$(sql_in "SELECT array_to_string(context, '|') FROM items WHERE id = 'ht-0000aaaa'")" \
  "needs your API key|PR #12"
check "the task keeps its created time" \
  "$(sql_in "SELECT to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') FROM items WHERE id = 'ht-0000bbbb'")" \
  "2026-11-17T09:00:00Z"
check "no proof is stored on a task" \
  "$(sql_in "SELECT count(*) FROM items WHERE kind = 'task' AND answer IS NOT NULL")" "0"
check "storing a task records no event" \
  "$(sql_in "SELECT count(*) FROM events WHERE item_id LIKE 'ht-%'")" "0"

hq mine ht-0000aaaa 2
check "mine on a task" "$RC:$OUT" "0:ht-0000aaaa"
hq tag ht-0000aaaa prd
check "tag on a task" "$RC:$OUT" "0:ht-0000aaaa"
hq snooze ht-0000aaaa for 1h
check "snooze on a task" "$RC:$OUT" "0:ht-0000aaaa"
check "one event each" \
  "$(sql_in "SELECT string_agg(kind, ',' ORDER BY kind) FROM events WHERE item_id = 'ht-0000aaaa'")" \
  "prioritized,snoozed,tagged"

hq my list --json
check "my list hides the snoozed task and counts it" \
  "$RC:$(printf '%s' "$OUT" | jq -c '[.count, .snoozed, ([.items[].id] | index("ht-0000aaaa"))]')" \
  "0:[0,1,null]"

hq tick
check "tick: exit 0" "$RC" "0"
check_contains "tick lists the Decision" "$OUT" "$D1"
check_absent "tick does not list the task" "$OUT" "ht-0000aaaa"

hq sweep list
check "sweep: exit 0" "$RC" "0"
check_contains "sweep lists the Decision" "$OUT" "$D1"
check_absent "sweep does not list the task" "$OUT" "ht-0000aaaa"

# The second task has a priority, then leaves the open list: my list drops
# it until --all, and the priority is still stored.
hq mine ht-0000bbbb 4
check "mine on the task that will close" "$RC:$OUT" "0:ht-0000bbbb"
STUB_MODE=one
hq tasks
check "tasks again: exit 0" "$RC" "0"
check "the changed text is stored" \
  "$(sql_in "SELECT question FROM items WHERE id = 'ht-0000aaaa'")" "Fill in .env for production"
check "the tag survived the refresh" \
  "$(sql_in "SELECT array_to_string(my_tags, ',') FROM items WHERE id = 'ht-0000aaaa'")" "prd"
check "the priority survived the refresh" \
  "$(sql_in "SELECT my_priority FROM items WHERE id = 'ht-0000aaaa'")" "2"
check "the snooze survived the refresh" \
  "$(sql_in "SELECT count(*) FROM items WHERE id = 'ht-0000aaaa' AND snoozed_until IS NOT NULL")" "1"
check "a task that left the open list is closed" \
  "$(sql_in "SELECT status FROM items WHERE id = 'ht-0000bbbb'")" "closed"
check "closing stores no proof" \
  "$(sql_in "SELECT answer IS NULL FROM items WHERE id = 'ht-0000bbbb'")" "t"
check "still never done" "$(grep -c '\\[done\\]' "$STUB_LOG" || true)" "0"

hq my list
check "my list drops the closed task and the snoozed one" \
  "$RC:$(printf '%s\n' "$OUT" | grep -c 'ht-0000bbbb' || true):$(printf '%s\n' "$OUT" | grep -c 'ht-0000aaaa' || true)" \
  "0:0:0"
hq my list --all
check "my list --all keeps the closed task and its priority" \
  "$RC:$(printf '%s\n' "$OUT" | grep -c 'ht-0000bbbb' || true):$(printf '%s\n' "$OUT" | grep -c 'P4' || true)" \
  "0:1:1"

hq answer ht-0000aaaa yes
check "answer on a task is refused" "$RC" "4"
check_contains "answer names the GitHub list" "$ERR" "owner-task.sh done ht-0000aaaa --proof"
check "answer wrote nothing" \
  "$(sql_in "SELECT status FROM items WHERE id = 'ht-0000aaaa'")" "open"

hq snooze ht-0000bbbb for 1h
check "snooze of a task that is not open is refused" "$RC" "4"
check_contains "snooze says it is not open" "$ERR" "not an open human task"
check "the closed task stays closed" \
  "$(sql_in "SELECT status FROM items WHERE id = 'ht-0000bbbb'")" "closed"

# A created_at in the future or missing must clamp to the transaction's now(),
# never past it, or items_updated_after_created_check rejects the whole upsert.
STUB_MODE=skew
hq tasks
check "skewed created_at: tasks exit 0" "$RC" "0"
check "skewed created_at: no store warning" "$ERR" ""
check "skewed created_at: both tasks stored" \
  "$(sql_in "SELECT count(*) FROM items WHERE id IN ('ht-0000eeee','ht-0000ffff') AND status = 'open'")" "2"
check "skewed created_at: never after updated_at" \
  "$(sql_in "SELECT count(*) FROM items WHERE id IN ('ht-0000eeee','ht-0000ffff') AND created_at > updated_at")" "0"
hq snooze ht-0000eeee for 1h
check "skewed created_at: snooze works on the task" "$RC:$OUT" "0:ht-0000eeee"
STUB_MODE=one
hq tasks
hq unsnooze ht-0000eeee
check "unsnooze on a task that left the list is allowed" "$RC:$OUT" "0:ht-0000eeee"

check "public is unchanged" \
  "$(admin_sql "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'")" \
  "$PUBLIC_BEFORE"

hq_t_finish "tasks.test.sh"
