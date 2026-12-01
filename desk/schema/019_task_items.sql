-- 019_task_items.sql — human tasks as desk items (issue #2565).
--
-- Applied by `human-queue.sh migrate` inside one transaction together with its
-- schema_migrations row; no BEGIN/COMMIT. Names are unqualified so
-- HUMAN_QUEUE_SCHEMA (search_path) picks the schema. Never edit this file after
-- it merges: add a new NNN_<name>.sql instead.
--
-- A task item is the desk's copy of one open human task. Its id is the
-- GitHub id, ht- and eight lowercase hex digits (owner-task.sh), so snooze,
-- tag, and mine take the id the task list already shows. Decisions stay
-- D-n and Reviews stay R-n.
--
-- GitHub stays the source of truth for done-with-proof. This migration does
-- not add a proof column, and the desk never writes one: `owner-task.sh done
-- ID --proof` is the only way a task is marked done. The desk copy is closed
-- when the task leaves the open list, and that close stores no proof.

ALTER TABLE items DROP CONSTRAINT items_kind_check;
ALTER TABLE items ADD CONSTRAINT items_kind_check
  CHECK (kind IN ('decision', 'review', 'task'));

ALTER TABLE items DROP CONSTRAINT items_id_format_check;
ALTER TABLE items ADD CONSTRAINT items_id_format_check
  CHECK (id ~ '^[DR]-[1-9][0-9]*$' OR id ~ '^ht-[0-9a-f]{8}$');

ALTER TABLE items DROP CONSTRAINT items_id_kind_check;
ALTER TABLE items ADD CONSTRAINT items_id_kind_check
  CHECK (
    (kind = 'decision' AND id LIKE 'D-%')
    OR (kind = 'review' AND id LIKE 'R-%')
    OR (kind = 'task' AND id ~ '^ht-[0-9a-f]{8}$')
  );

COMMENT ON TABLE items IS 'Human-queue items: Decisions (D-n), Reviews (R-n), and human tasks (ht-xxxxxxxx). Task ids are the GitHub ids. Done-with-proof for a task stays on the GitHub list.';
