-- 020_task_mirror_refresh.sql — order task-list snapshots (issue #2666).
--
-- Applied by `human-queue.sh migrate` inside one transaction together with its
-- schema_migrations row; no BEGIN/COMMIT. Names are unqualified so
-- HUMAN_QUEUE_SCHEMA (search_path) picks the schema. Never edit this file after
-- it merges: add a new NNN_<name>.sql instead.
--
-- task_mirror_generation numbers each refresh attempt, one value at a time
-- (CACHE 1) so two sessions cannot take numbers out of call order.
-- task_mirror_refresh stores the newest generation that committed. A refresh
-- applies only when its generation is newer, so an older read cannot reopen a
-- task a newer refresh closed. A failed read leaves a gap and does not move
-- the row. Existing item rows are left as they are.

CREATE SEQUENCE task_mirror_generation AS bigint CACHE 1;

CREATE TABLE task_mirror_refresh (
  id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  generation bigint NOT NULL
);

INSERT INTO task_mirror_refresh (id, generation) VALUES (1, 0);
