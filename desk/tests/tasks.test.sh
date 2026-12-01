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
#   - the never-done pattern matches a logged [done] call
#   - a locked task row still prints the list, within 10 seconds, with one
#     timeout warning and no store change
#   - an older refresh cannot reopen a task a newer refresh closed, and a
#     to-do write from that older list is refused
#   - migrating 020 over a 019 store keeps the task rows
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
LOCK_TOKEN="hq_lock_hold_${S}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/hq-tasks-test.XXXXXX")
HOME_STUB="$TMP/home"
mkdir -p "$HOME_STUB/.claude/skills-worktree/.claude/scripts"
STUB="$HOME_STUB/.claude/skills-worktree/.claude/scripts/owner-task.sh"
STUB_LOG="$TMP/stub-log"
export STUB_LOG

admin_sql() { hq_psql -At -c "$1"; }
LOCK_PID=""
GATE_PID=""
GATE_DIR=""
cleanup() {
  if [ -n "${GATE_DIR:-}" ]; then touch "$GATE_DIR/release" 2>/dev/null || true; fi
  if [ -n "${GATE_PID:-}" ]; then
    kill "$GATE_PID" 2>/dev/null || true
    wait "$GATE_PID" 2>/dev/null || true
  fi
  if [ -n "${LOCK_PID:-}" ]; then
    kill "$LOCK_PID" 2>/dev/null || true
    wait "$LOCK_PID" 2>/dev/null || true
  fi
  admin_sql "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND strpos(query, '$LOCK_TOKEN') > 0;" >/dev/null 2>&1 || true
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
  drop-a)
    printf '%s\n' '[{"id":"ht-0000bbbb","repo":"acme/web","what":"Newer hosting terms","why":"only a person can accept an agreement","source":"issue #3","created_at":"2026-11-17T09:00:00Z","state":"open","done_at":null,"proof":null}]'
    ;;
  gate)
    touch "$STUB_GATE_DIR/selected"
    n=0
    while [ ! -f "$STUB_GATE_DIR/release" ]; do
      n=$((n + 1))
      if [ "$n" -gt 400 ]; then
        echo "owner-task: gate timed out" >&2
        exit 1
      fi
      sleep 0.05
    done
    cat "$STUB_GATE_DIR/payload"
    ;;
esac
EOF
chmod +x "$STUB"

PUBLIC_BEFORE=$(admin_sql "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'")

hq migrate
check "migrate the scratch schema" "$RC" "0"
check_contains "migrate applies 019" "$OUT" "applied 019_task_items.sql"
check_contains "migrate applies 020" "$OUT" "applied 020_task_mirror_refresh.sql"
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
  "$(grep -F -c '[done]' "$STUB_LOG" || true)" "0"
printf '%s\n' '[done][ht-0000aaaa]' > "$TMP/done-calls-1"
check "never-done pattern matches a logged done call" \
  "$(grep -F -c '[done]' "$TMP/done-calls-1" || true)" "1"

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
check "still never done" "$(grep -F -c '[done]' "$STUB_LOG" || true)" "0"
printf '%s\n' '[list][--all-repos][--json]' '[done][ht-0000aaaa]' > "$TMP/done-calls-2"
check "never-done pattern matches a done call beside a list call" \
  "$(grep -F -c '[done]' "$TMP/done-calls-2" || true)" "1"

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

# A held task-row lock must not hide the list or change the copy.
printf '== locked task row\n'
STUB_MODE=two
hq tasks
check "lock setup: tasks exit 0" "$RC" "0"
check "lock setup: the mirror is quiet" "$ERR" ""
Q_BEFORE=$(sql_in "SELECT question FROM items WHERE id = 'ht-0000aaaa'")
WM_BEFORE=$(sql_in "SELECT generation FROM task_mirror_refresh WHERE id = 1")
LOCK_READY="$TMP/lock-ready"
rm -f "$LOCK_READY"
cat > "$TMP/lock.sql" <<SQL
BEGIN;
SET search_path TO $S;
SELECT id FROM items WHERE id = 'ht-0000aaaa' FOR UPDATE;
\\! touch '$LOCK_READY'
SELECT pg_sleep(30) WHERE '$LOCK_TOKEN' <> '';
ROLLBACK;
SQL
(
  unset HUMAN_QUEUE_DATABASE_URL
  if [ -n "$HQ_CONN_HOST" ]; then export PGHOST="$HQ_CONN_HOST"; fi
  if [ -n "$HQ_CONN_PORT" ]; then export PGPORT="$HQ_CONN_PORT"; fi
  if [ -n "$HQ_CONN_USER" ]; then export PGUSER="$HQ_CONN_USER"; fi
  if [ -n "$HQ_CONN_PASSWORD" ]; then export PGPASSWORD="$HQ_CONN_PASSWORD"; fi
  if [ -n "$HQ_CONN_DBNAME" ]; then export PGDATABASE="$HQ_CONN_DBNAME"; fi
  export PGCONNECT_TIMEOUT=2
  exec "$HQ_PSQL" -X -w -v ON_ERROR_STOP=1 -f "$TMP/lock.sql"
) >"$TMP/lock.out" 2>"$TMP/lock.err" &
LOCK_PID=$!
i=0
while [ ! -f "$LOCK_READY" ] && [ "$i" -lt 50 ]; do
  if ! kill -0 "$LOCK_PID" 2>/dev/null; then break; fi
  sleep 0.1
  i=$((i + 1))
done
if [ -f "$LOCK_READY" ]; then ok "lock ready"; else bad "lock ready ($(cat "$TMP/lock.err" 2>/dev/null))"; fi
LOCK_START=$(hq_t_now)
env HOME="$HOME_STUB" STUB_MODE=one HUMAN_QUEUE_SCHEMA="$S" \
  bash "$HQ_T_CLI" tasks >"$TMP/locked.out" 2>"$TMP/locked.err" </dev/null &
LOCK_TASKS=$!
i=0
while kill -0 "$LOCK_TASKS" 2>/dev/null && [ "$i" -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done
LOCK_END=$(hq_t_now)
if kill -0 "$LOCK_TASKS" 2>/dev/null; then
  kill "$LOCK_TASKS" 2>/dev/null || true
  wait "$LOCK_TASKS" 2>/dev/null || true
  RC=124
else
  wait "$LOCK_TASKS"
  RC=$?
fi
OUT=$(cat "$TMP/locked.out")
ERR=$(cat "$TMP/locked.err")
check "locked row: tasks exits 0" "$RC" "0"
if hq_t_elapsed_under "$LOCK_START" "$LOCK_END" 10; then
  ok "locked row: finished within 10s"
else
  bad "locked row: finished within 10s (took $(hq_t_elapsed "$LOCK_START" "$LOCK_END")s)"
fi
check "locked row: one warning" "$(hq_t_lines "$ERR")" "1"
check_contains "locked row: the warning names the timeout" "$ERR" "timeout"
check_contains "locked row: the list is printed" "$OUT" "Fill in .env for production"
check_absent "locked row: the task GitHub no longer lists is absent" "$OUT" "ht-0000bbbb"
check "locked row: the stored question is unchanged" \
  "$(sql_in "SELECT question FROM items WHERE id = 'ht-0000aaaa'")" "$Q_BEFORE"
check "locked row: the other task stays open" \
  "$(sql_in "SELECT status FROM items WHERE id = 'ht-0000bbbb'")" "open"
check "locked row: the watermark is unchanged" \
  "$(sql_in "SELECT generation FROM task_mirror_refresh WHERE id = 1")" "$WM_BEFORE"
# Killing the client leaves pg_sleep holding the row. Terminate the backend
# by the token in its query, and wait until that session is gone.
admin_sql "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND strpos(query, '$LOCK_TOKEN') > 0;" >/dev/null 2>&1 || true
if [ -n "${LOCK_PID:-}" ]; then
  kill "$LOCK_PID" 2>/dev/null || true
  wait "$LOCK_PID" 2>/dev/null || true
  LOCK_PID=""
fi
i=0
while [ "$i" -lt 30 ]; do
  left=$(admin_sql "SELECT count(*) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND strpos(query, '$LOCK_TOKEN') > 0;")
  [ "$left" = 0 ] && break
  sleep 0.1
  i=$((i + 1))
done
check "locked row: the lock session is gone" "$left" "0"
STUB_MODE=one
hq tasks
check "after the lock: tasks exit 0" "$RC" "0"
check "after the lock: the mirror is quiet" "$ERR" ""
check "after the lock: the new text is stored" \
  "$(sql_in "SELECT question FROM items WHERE id = 'ht-0000aaaa'")" "Fill in .env for production"
check "after the lock: the omitted task is closed" \
  "$(sql_in "SELECT status FROM items WHERE id = 'ht-0000bbbb'")" "closed"

# An older read, paused inside owner-task.sh, must not reopen a task a newer
# refresh closed, and must not authorize a to-do write from that stale list.
printf '== stale snapshot\n'
STUB_MODE=two
hq tasks
check "race setup: both tasks open" \
  "$(sql_in "SELECT count(*) FROM items WHERE id IN ('ht-0000aaaa','ht-0000bbbb') AND status = 'open'")" "2"
STUB_MODE=two STUB_LOG="$TMP/payload-log" "$STUB" list --all-repos --json > "$TMP/payload-stale"
start_gated() {
  GATE_DIR="$TMP/gate-$RANDOM"
  rm -rf "$GATE_DIR"
  mkdir -p "$GATE_DIR"
  cp "$TMP/payload-stale" "$GATE_DIR/payload"
  env HOME="$HOME_STUB" STUB_MODE=gate STUB_GATE_DIR="$GATE_DIR" STUB_LOG="$TMP/gate-log" \
    HUMAN_QUEUE_SCHEMA="$S" \
    bash "$HQ_T_CLI" "$@" >"$TMP/gate.out" 2>"$TMP/gate.err" </dev/null &
  GATE_PID=$!
}
wait_gate() {
  local i=0
  while [ ! -f "$GATE_DIR/selected" ] && [ "$i" -lt 100 ]; do
    if ! kill -0 "$GATE_PID" 2>/dev/null; then return 1; fi
    sleep 0.1
    i=$((i + 1))
  done
  [ -f "$GATE_DIR/selected" ]
}
finish_gate() {
  touch "$GATE_DIR/release"
  local i=0
  while kill -0 "$GATE_PID" 2>/dev/null && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$GATE_PID" 2>/dev/null; then
    kill "$GATE_PID" 2>/dev/null || true
    wait "$GATE_PID" 2>/dev/null || true
    GATE_RC=124
  else
    wait "$GATE_PID"
    GATE_RC=$?
  fi
  GATE_ERR=$(cat "$TMP/gate.err" 2>/dev/null || true)
  GATE_PID=""
}
start_gated tasks
if wait_gate; then ok "older tasks reached the list"; else bad "older tasks reached the list ($(cat "$TMP/gate.err" 2>/dev/null))"; fi
STUB_MODE=drop-a
hq tasks
check "newer refresh: exit 0" "$RC" "0"
check "newer refresh: quiet" "$ERR" ""
finish_gate
check "older tasks: exit 0" "$GATE_RC" "0"
check "older tasks: a superseded refresh is quiet" "$GATE_ERR" ""
check "stale snapshot: the task stays closed" \
  "$(sql_in "SELECT status FROM items WHERE id = 'ht-0000aaaa'")" "closed"
check "stale snapshot: the newer text remains" \
  "$(sql_in "SELECT question FROM items WHERE id = 'ht-0000bbbb'")" "Newer hosting terms"
hq my list
check "stale snapshot: my list omits the closed task" \
  "$RC:$(printf '%s\n' "$OUT" | grep -c 'ht-0000aaaa' || true)" "0:0"
check_contains "stale snapshot: my list keeps the newer task" "$OUT" "ht-0000bbbb"
start_gated snooze ht-0000aaaa for 1h
if wait_gate; then ok "older snooze reached the list"; else bad "older snooze reached the list ($(cat "$TMP/gate.err" 2>/dev/null))"; fi
STUB_MODE=drop-a
hq tasks
check "newer refresh during snooze: exit 0" "$RC" "0"
finish_gate
check "stale to-do: refused" "$GATE_RC" "4"
check_contains "stale to-do: the task is not open" "$GATE_ERR" "not an open human task"
check "stale to-do: the row stays closed" \
  "$(sql_in "SELECT status FROM items WHERE id = 'ht-0000aaaa'")" "closed"
STUB_MODE=two
hq tasks
check "a later refresh stores the id again" \
  "$RC:$(sql_in "SELECT status FROM items WHERE id = 'ht-0000aaaa'")" "0:open"

# 020 over a store that already has task rows: the rows survive, a missing
# watermark warns with migrate, and a second migrate is a no-op.
printf '== migrate 020 over existing tasks\n'
KEEP_Q=$(sql_in "SELECT question FROM items WHERE id = 'ht-0000aaaa'")
KEEP_N=$(sql_in "SELECT count(*) FROM items WHERE kind = 'task'")
sql_in "DELETE FROM schema_migrations WHERE filename = '020_task_mirror_refresh.sql'; DROP TABLE task_mirror_refresh; DROP SEQUENCE task_mirror_generation;" >/dev/null
STUB_MODE=two
hq tasks
check "missing watermark: the list still prints" "$RC" "0"
check "missing watermark: one warning" "$(hq_t_lines "$ERR")" "1"
check_contains "missing watermark: names migrate" "$ERR" "run human-queue.sh migrate"
check "missing watermark: the task text is unchanged" \
  "$(sql_in "SELECT question FROM items WHERE id = 'ht-0000aaaa'")" "$KEEP_Q"
check "missing watermark: no task row was dropped" \
  "$(sql_in "SELECT count(*) FROM items WHERE kind = 'task'")" "$KEEP_N"
hq migrate
check "migrate 020 over existing rows: exit 0" "$RC" "0"
check_contains "migrate 020 over existing rows: applied" "$OUT" "applied 020_task_mirror_refresh.sql"
check "migrate 020 keeps the task text" \
  "$(sql_in "SELECT question FROM items WHERE id = 'ht-0000aaaa'")" "$KEEP_Q"
check "migrate 020 starts the watermark at zero" \
  "$(sql_in "SELECT generation FROM task_mirror_refresh WHERE id = 1")" "0"
hq migrate
check "second migrate is a no-op" "$RC:$OUT" "0:nothing to apply"
STUB_MODE=two
hq tasks
check "refresh after 020: exit 0" "$RC" "0"
check "refresh after 020: quiet" "$ERR" ""
check "refresh after 020: the watermark moved" \
  "$(sql_in "SELECT generation > 0 FROM task_mirror_refresh WHERE id = 1")" "t"

check "public is unchanged" \
  "$(admin_sql "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'")" \
  "$PUBLIC_BEFORE"

hq_t_finish "tasks.test.sh"
