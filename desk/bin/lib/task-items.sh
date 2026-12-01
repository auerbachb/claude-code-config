# shellcheck shell=bash
# desk/bin/lib/task-items.sh — the desk's copy of open human tasks (issue
# #2565). Sourced after lib/common.sh and lib/db.sh; never executed. Bash
# 3.2 compatible.
#
# GitHub (owner-task.sh) stays the source of truth for which tasks are open
# and for done-with-proof. This file stores a desk item per open task so the
# to-do layer (snooze, tag, note, personal priority) can work on it. It never
# writes a proof and never calls `owner-task.sh done`.
#
# PUBLIC FUNCTIONS
#   hq_tasks_store JSON CLOSE
#                         upsert JSON (an array of open tasks) as kind=task
#                         items. CLOSE 1 also closes open task items whose
#                         ids are not in that array. Returns 0, or 1 with
#                         the reason in HQ_TASKS_STORE_ERROR. Needs a
#                         connection (hq_db_connect or hq_db_try_connect).
#   hq_tasks_mirror_best_effort JSON
#                         when HUMAN_QUEUE_DATABASE_URL is set, try to store
#                         JSON and close tasks that are no longer open. A
#                         store that cannot be reached prints one stderr line
#                         and returns 0, so the GitHub list can still be shown.
#   hq_task_ensure ID [clear]
#                         before a to-do write on an ht- id: refresh the copy
#                         from the open list, or refuse. With `clear`, a
#                         stored task that is no longer open is accepted, so
#                         unsnooze, untag, and mine --clear work on it. Other ids return 0
#                         immediately. Exits on failure.

# shellcheck source=owner-tasks.sh
. "$HQ_BIN_DIR/lib/owner-tasks.sh"

HQ_TASKS_STORE_ERROR=""

# hq__tasks_store_sql — the upsert. :'hq_tasks' is the JSON array; :'hq_close'
# is 1 to close task items missing from it, 0 to leave them. Values reach SQL
# only as psql variables.
hq__tasks_store_sql() {
  cat <<'SQL'
WITH incoming AS (
  SELECT lower(t.id) AS id,
         t.repo,
         btrim(regexp_replace(coalesce(t.what, ''), '[[:cntrl:]]', ' ', 'g')) AS what,
         btrim(regexp_replace(coalesce(t.why, ''), '[[:cntrl:]]', ' ', 'g')) AS why,
         btrim(regexp_replace(coalesce(t.source, ''), '[[:cntrl:]]', ' ', 'g')) AS source,
         t.created_at
    FROM jsonb_to_recordset(:'hq_tasks'::jsonb) AS t(
           id text, repo text, what text, why text, source text, created_at text)
), open_ids AS (
  SELECT DISTINCT id FROM incoming WHERE id ~ '^ht-[0-9a-f]{8}$'
), shaped AS (
  SELECT id, repo,
         left(what, 500) AS question,
         left(why, 600) AS why_line,
         left(source, 600) AS source_line,
         CASE WHEN created_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+]00:?00)$'
              THEN created_at::timestamptz
         END AS created_at
    FROM incoming
), clean AS (
  SELECT DISTINCT ON (id)
         id, repo, question,
         CASE
           WHEN why_line <> '' AND source_line <> ''
                AND char_length(why_line) + char_length(source_line) <= 600
             THEN ARRAY[why_line, source_line]
           WHEN why_line <> '' THEN ARRAY[left(why_line, 600)]
           WHEN source_line <> '' THEN ARRAY[left(source_line, 600)]
           ELSE '{}'::text[]
         END AS context,
         least(coalesce(created_at, now()), now()) AS created_at
    FROM shaped
   WHERE id ~ '^ht-[0-9a-f]{8}$'
     AND repo ~ '^[^/[:space:]]+/[^/[:space:]]+$'
     AND question ~ '[^[:space:]]'
     AND question !~ '[\r\n]'
   ORDER BY id
), upserted AS (
  INSERT INTO items (id, kind, repo, key, question, context, created_at, status)
  SELECT c.id, 'task', c.repo, c.id, c.question, c.context, c.created_at, 'open'
    FROM clean c
  ON CONFLICT (id) DO UPDATE
    SET question = EXCLUDED.question,
        context = EXCLUDED.context,
        repo = EXCLUDED.repo,
        key = EXCLUDED.key,
        status = 'open'
  WHERE items.kind = 'task'
    AND (items.question IS DISTINCT FROM EXCLUDED.question
         OR items.context IS DISTINCT FROM EXCLUDED.context
         OR items.repo IS DISTINCT FROM EXCLUDED.repo
         OR items.key IS DISTINCT FROM EXCLUDED.key
         OR items.status IS DISTINCT FROM 'open')
  RETURNING id
), closed AS (
  UPDATE items i
     SET status = 'closed'
   WHERE :'hq_close' = '1'
     AND i.kind = 'task'
     AND i.status = 'open'
     AND NOT EXISTS (SELECT 1 FROM open_ids o WHERE o.id = i.id)
  RETURNING i.id
)
SELECT (SELECT count(*) FROM upserted) + (SELECT count(*) FROM closed);
SQL
}

# hq__tasks_store_reason ERRFILE RC — one line, the first SQL error.
hq__tasks_store_reason() {
  local line
  line=$(grep -m1 -E 'ERROR:|FATAL:' "$1" 2>/dev/null || true)
  line="${line#psql:*: }"
  line="${line//$'\r'/ }"
  line="${line//$'\n'/ }"
  if [ -z "$line" ]; then
    line=$(grep -m1 -v '^[[:space:]]*$' "$1" 2>/dev/null || true)
    line="${line//$'\r'/ }"
    line="${line//$'\n'/ }"
  fi
  printf '%s' "${line:-psql exited $2}"
}

hq_tasks_store() {
  local json="$1" close="$2" errf out rc=0
  HQ_TASKS_STORE_ERROR=""
  case "$json" in
    '['*) ;;
    *) HQ_TASKS_STORE_ERROR="the task list was not a JSON array"; return 1 ;;
  esac
  case "$close" in
    0|1) ;;
    *) HQ_TASKS_STORE_ERROR="internal: close flag must be 0 or 1"; return 1 ;;
  esac
  hq_mktemp errf
  out=$(hq__tasks_store_sql | hq_db_script -At -v "hq_tasks=$json" -v "hq_close=$close" 2>"$errf") || rc=$?
  if [ "$rc" -ne 0 ]; then
    HQ_TASKS_STORE_ERROR=$(hq__tasks_store_reason "$errf" "$rc")
    case "$HQ_TASKS_STORE_ERROR" in
      *items_kind_check*|*items_id_format_check*|*items_id_kind_check*)
        HQ_TASKS_STORE_ERROR="$HQ_TASKS_STORE_ERROR; run human-queue.sh migrate"
        ;;
    esac
    return 1
  fi
  if [ -z "$out" ]; then
    HQ_TASKS_STORE_ERROR="the store returned nothing"
    return 1
  fi
  return 0
}

hq_tasks_mirror_best_effort() {
  local json="$1"
  if [ -z "${HUMAN_QUEUE_DATABASE_URL:-}" ]; then
    return 0
  fi
  if ! hq_db_try_connect; then
    printf 'human-queue: tasks: the desk copy was not updated (%s)\n' "$HQ_DB_CONNECT_ERROR" >&2
    return 0
  fi
  if ! hq_tasks_store "$json" 1; then
    printf 'human-queue: tasks: the desk copy was not updated (%s)\n' "$HQ_TASKS_STORE_ERROR" >&2
  fi
  return 0
}

# hq__task_row_exists ID — true when a task item with that id is stored.
# Exits on a database failure. Needs a connection.
hq__task_row_exists() {
  local n rc=0 errf
  hq_mktemp errf
  n=$(printf '%s\n' "SELECT count(*) FROM items WHERE id = :'hq_id' AND kind = 'task';" \
      | hq_db_script -At -v "hq_id=$1" 2>"$errf") || rc=$?
  if [ "$rc" -ne 0 ]; then
    hq_db_fail "$rc" "$errf" "task"
  fi
  [ "$n" = 1 ]
}

hq_task_ensure() {
  local id="$1" clear="${2:-}" tasks reason jqrc=0
  case "$id" in
    ht-*) ;;
    *) return 0 ;;
  esac
  if hq_owner_tasks_read tasks reason; then
    hq_db_connect
    if ! hq_tasks_store "$tasks" 1; then
      hq_die_error "the desk copy of the task list could not be stored ($HQ_TASKS_STORE_ERROR); nothing was changed"
    fi
    jqrc=0
    printf '%s' "$tasks" | jq -e --arg id "$id" 'any(.[]; (.id | ascii_downcase) == $id)' >/dev/null || jqrc=$?
    if [ "$jqrc" -eq 1 ] && [ "$clear" = clear ] && hq__task_row_exists "$id"; then
      return 0
    fi
    if [ "$jqrc" -eq 1 ]; then
      hq_die_validation "$id is not an open human task; marking one done stays on the GitHub list (owner-task.sh done $id --proof TEXT)"
    fi
    if [ "$jqrc" -ne 0 ]; then
      hq_die_error "the task list could not be read; nothing was changed"
    fi
    if ! hq__task_row_exists "$id"; then
      hq_die_error "$id is an open human task but could not be stored (its repo or text does not fit an item); nothing was changed"
    fi
    return 0
  fi
  # The list cannot be read. A task already stored can still be organized;
  # one that is not stored cannot be invented from nothing.
  hq_db_connect
  if hq__task_row_exists "$id"; then
    return 0
  fi
  hq_die_error "the task list could not be read ($reason); nothing was changed"
}
