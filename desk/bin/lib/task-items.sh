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
#   hq_tasks_reserve_generation
#                         take the next snapshot generation. On success it is
#                         in HQ_TASKS_GENERATION. On failure returns 1 with
#                         the reason in HQ_TASKS_STORE_ERROR. Call it before
#                         the GitHub read and drop the connection before that
#                         read. A failed read leaves the gap.
#   hq_tasks_store JSON CLOSE GENERATION
#                         upsert JSON (an array of open tasks) as kind=task
#                         items when GENERATION is newer than the committed
#                         watermark. CLOSE 1 also closes open task items whose
#                         ids are not in that array. An older generation
#                         changes nothing. Returns 0 with
#                         HQ_TASKS_STORE_STATUS=applied, or 1 with status
#                         superseded (nothing written) or failed (the reason
#                         is in HQ_TASKS_STORE_ERROR). Needs a connection.
#   hq_tasks_mirror_begin
#                         before the GitHub read: reserve a generation, or
#                         record why the copy will be skipped
#                         (HQ_TASKS_MIRROR_REASON). Prints nothing.
#   hq_tasks_mirror_finish JSON
#                         after the list is printed: store JSON, or print one
#                         stderr line and return 0. A superseded refresh is
#                         quiet. The GitHub list is already on stdout.
#   hq_task_ensure ID [clear]
#                         before a to-do write on an ht- id: refresh the copy
#                         from the open list, or refuse. With `clear`, a
#                         stored task that is no longer open is accepted, so
#                         unsnooze, untag, and mine --clear work on it. A
#                         refresh an older read lost to is judged from the
#                         stored row, not from that older list. Other ids
#                         return 0 immediately. Exits on failure.

# shellcheck source=owner-tasks.sh
. "$HQ_BIN_DIR/lib/owner-tasks.sh"

HQ_TASKS_STORE_ERROR=""
HQ_TASKS_STORE_STATUS=""
HQ_TASKS_GENERATION=""
HQ_TASKS_MIRROR_REASON=""

# The copy waits this long for a row lock, then the transaction rolls back.
# statement_timeout is the backstop when the wait is not a lock wait.
HQ_TASKS_LOCK_TIMEOUT="1s"
HQ_TASKS_STATEMENT_TIMEOUT="3s"

# hq__tasks_mirror_warn REASON — one stderr line, newlines flattened.
hq__tasks_mirror_warn() {
  local msg="$1"
  msg="${msg//$'\r'/ }"
  msg="${msg//$'\n'/ }"
  printf 'human-queue: tasks: the desk copy was not updated (%s)\n' "$msg" >&2
}

# hq__tasks_store_hint — append the migrate hint when the refresh objects or
# the task-item constraints are missing.
hq__tasks_store_hint() {
  case "$HQ_TASKS_STORE_ERROR" in
    *items_kind_check*|*items_id_format_check*|*items_id_kind_check*|*task_mirror_generation*|*task_mirror_refresh*)
      case "$HQ_TASKS_STORE_ERROR" in
        *'run human-queue.sh migrate'*) ;;
        *) HQ_TASKS_STORE_ERROR="$HQ_TASKS_STORE_ERROR; run human-queue.sh migrate" ;;
      esac
      ;;
  esac
}

# hq__tasks_reserve_sql — one generation. CACHE 1 on the sequence keeps the
# order of these calls. Timeouts match the write.
hq__tasks_reserve_sql() {
  cat <<SQL
SET LOCAL lock_timeout TO '${HQ_TASKS_LOCK_TIMEOUT}';
SET LOCAL statement_timeout TO '${HQ_TASKS_STATEMENT_TIMEOUT}';
SELECT nextval('task_mirror_generation');
SQL
}

# hq__tasks_store_sql — the ordered upsert. :'hq_tasks' is the JSON array;
# :'hq_close' is 1 to close task items missing from it, 0 to leave them;
# :'hq_generation' is the generation reserved before the read. The watermark
# row is locked first. A generation that is not newer skips the item
# statements. Values reach SQL only as psql variables.
hq__tasks_store_sql() {
  cat <<SQL
SET LOCAL lock_timeout TO '${HQ_TASKS_LOCK_TIMEOUT}';
SET LOCAL statement_timeout TO '${HQ_TASKS_STATEMENT_TIMEOUT}';
SELECT (generation < :'hq_generation'::bigint) AS hq_apply
  FROM task_mirror_refresh
 WHERE id = 1
   FOR UPDATE
\\gset
\\if :hq_apply
UPDATE task_mirror_refresh
   SET generation = :'hq_generation'::bigint
 WHERE id = 1;
SQL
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
SELECT 'applied'
 WHERE (SELECT count(*) FROM upserted) >= 0
   AND (SELECT count(*) FROM closed) >= 0;
\else
SELECT 'superseded';
\endif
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

hq_tasks_reserve_generation() {
  local errf out rc=0
  HQ_TASKS_GENERATION=""
  HQ_TASKS_STORE_ERROR=""
  HQ_TASKS_STORE_STATUS=""
  if ! hq_db_try_connect; then
    HQ_TASKS_STORE_ERROR="$HQ_DB_CONNECT_ERROR"
    HQ_TASKS_STORE_STATUS=failed
    return 1
  fi
  hq_mktemp errf
  out=$(hq__tasks_reserve_sql | hq_db_script -At 2>"$errf") || rc=$?
  if [ "$rc" -ne 0 ]; then
    HQ_TASKS_STORE_ERROR=$(hq__tasks_store_reason "$errf" "$rc")
    hq__tasks_store_hint
    HQ_TASKS_STORE_STATUS=failed
    return 1
  fi
  out=$(printf '%s' "$out" | tr -d '[:space:]')
  case "$out" in
    ''|*[!0-9]*)
      HQ_TASKS_STORE_ERROR="the store returned nothing"
      HQ_TASKS_STORE_STATUS=failed
      return 1
      ;;
  esac
  HQ_TASKS_GENERATION="$out"
  return 0
}

hq_tasks_store() {
  local json="$1" close="$2" generation="${3:-}" errf out rc=0 status
  HQ_TASKS_STORE_ERROR=""
  HQ_TASKS_STORE_STATUS=""
  case "$json" in
    '['*) ;;
    *) HQ_TASKS_STORE_ERROR="the task list was not a JSON array"; HQ_TASKS_STORE_STATUS=failed; return 1 ;;
  esac
  case "$close" in
    0|1) ;;
    *) HQ_TASKS_STORE_ERROR="internal: close flag must be 0 or 1"; HQ_TASKS_STORE_STATUS=failed; return 1 ;;
  esac
  case "$generation" in
    ''|*[!0-9]*)
      HQ_TASKS_STORE_ERROR="internal: refresh generation is missing"
      HQ_TASKS_STORE_STATUS=failed
      return 1
      ;;
  esac
  hq_mktemp errf
  out=$(hq__tasks_store_sql | hq_db_script -At \
    -v "hq_tasks=$json" -v "hq_close=$close" -v "hq_generation=$generation" 2>"$errf") || rc=$?
  if [ "$rc" -ne 0 ]; then
    HQ_TASKS_STORE_ERROR=$(hq__tasks_store_reason "$errf" "$rc")
    hq__tasks_store_hint
    HQ_TASKS_STORE_STATUS=failed
    return 1
  fi
  status=${out%%$'\n'*}
  status=${status//$'\r'/}
  status=$(printf '%s' "$status" | tr -d '[:space:]')
  case "$status" in
    applied)
      HQ_TASKS_STORE_STATUS=$status
      return 0
      ;;
    # Not this caller's snapshot. Return failure so a to-do write consults
    # the winning row instead of treating the stale list as stored.
    superseded)
      HQ_TASKS_STORE_STATUS=$status
      return 1
      ;;
  esac
  HQ_TASKS_STORE_ERROR="the store returned nothing"
  HQ_TASKS_STORE_STATUS=failed
  return 1
}

# hq__tasks_can_read — jq and owner-task.sh are both present, so a read can
# be attempted. The generation is reserved only then: a missing script must
# not open a connection.
hq__tasks_can_read() {
  local path
  command -v jq >/dev/null 2>&1 || return 1
  hq_owner_tasks_script path || return 1
  [ -n "$path" ]
}

hq_tasks_mirror_begin() {
  HQ_TASKS_GENERATION=""
  HQ_TASKS_MIRROR_REASON=""
  if [ -z "${HUMAN_QUEUE_DATABASE_URL:-}" ]; then
    HQ_TASKS_MIRROR_REASON="HUMAN_QUEUE_DATABASE_URL is not set — database unavailable"
    return 0
  fi
  if ! hq_tasks_reserve_generation; then
    HQ_TASKS_MIRROR_REASON="$HQ_TASKS_STORE_ERROR"
  fi
  return 0
}

hq_tasks_mirror_finish() {
  local json="$1"
  if [ -n "$HQ_TASKS_MIRROR_REASON" ]; then
    hq__tasks_mirror_warn "$HQ_TASKS_MIRROR_REASON"
    return 0
  fi
  if [ -z "$HQ_TASKS_GENERATION" ]; then
    return 0
  fi
  if ! hq_tasks_store "$json" 1 "$HQ_TASKS_GENERATION"; then
    if [ "$HQ_TASKS_STORE_STATUS" = superseded ]; then
      return 0
    fi
    hq__tasks_mirror_warn "$HQ_TASKS_STORE_ERROR"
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

# hq__task_row_status ID — open, closed, or empty. Exits on a database
# failure. Needs a connection. Used when a newer refresh already won: the
# stored row is that refresh's result.
hq__task_row_status() {
  local n rc=0 errf
  hq_mktemp errf
  n=$(printf '%s\n' "SELECT status FROM items WHERE id = :'hq_id' AND kind = 'task';" \
      | hq_db_script -At -v "hq_id=$1" 2>"$errf") || rc=$?
  if [ "$rc" -ne 0 ]; then
    hq_db_fail "$rc" "$errf" "task"
  fi
  printf '%s' "$n"
}

# hq__task_refuse_closed ID — the validation a to-do write gets when the
# winning refresh does not have the task open.
hq__task_refuse_closed() {
  hq_die_validation "$1 is not an open human task; marking one done stays on the GitHub list (owner-task.sh done $1 --proof TEXT)"
}

# hq__task_apply_stored ID CLEAR — a superseded refresh. The stored row is
# the one the newer generation committed. clear accepts a closed row so
# unsnooze, untag, and mine --clear still work.
hq__task_apply_stored() {
  local id="$1" clear="$2" status
  status=$(hq__task_row_status "$id")
  case "$status" in
    open) return 0 ;;
    closed)
      if [ "$clear" = clear ]; then return 0; fi
      ;;
  esac
  hq__task_refuse_closed "$id"
}

hq_task_ensure() {
  local id="$1" clear="${2:-}" tasks reason jqrc=0 reserved=0
  case "$id" in
    ht-*) ;;
    *) return 0 ;;
  esac
  # Reserve before the read, and only when the read can start. The
  # connection ends with the reservation statement, before owner-task.sh.
  if hq__tasks_can_read; then
    if hq_tasks_reserve_generation; then
      reserved=1
    fi
  fi
  if hq_owner_tasks_read tasks reason; then
    if [ "$reserved" -ne 1 ]; then
      # The list is readable and the copy was not reserved. A connect
      # failure keeps its exit (4 for a bad schema, 7 when the store is
      # down). A reservation that connected and then failed is a storage
      # error, and this list is not given a generation after the fact.
      if [ -z "$HQ_CONN_MARKER" ]; then
        hq_db_connect
      fi
      hq_die_error "the desk copy of the task list could not be stored ($HQ_TASKS_STORE_ERROR); nothing was changed"
    fi
    hq_db_connect
    if ! hq_tasks_store "$tasks" 1 "$HQ_TASKS_GENERATION"; then
      if [ "$HQ_TASKS_STORE_STATUS" != superseded ]; then
        hq_die_error "the desk copy of the task list could not be stored ($HQ_TASKS_STORE_ERROR); nothing was changed"
      fi
      hq__task_apply_stored "$id" "$clear"
      return 0
    fi
    jqrc=0
    printf '%s' "$tasks" | jq -e --arg id "$id" 'any(.[]; (.id | ascii_downcase) == $id)' >/dev/null || jqrc=$?
    if [ "$jqrc" -eq 1 ] && [ "$clear" = clear ] && hq__task_row_exists "$id"; then
      return 0
    fi
    if [ "$jqrc" -eq 1 ]; then
      hq__task_refuse_closed "$id"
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
