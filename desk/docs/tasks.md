## Open human tasks (issue #2542)

The desk shows the operator's open human tasks — what only a person can do,
such as filling in a `.env`, signing in, or accepting an agreement — beside
Decisions and Reviews, across every repo (`skill/tasks.md`). The tasks are
kept on GitHub, one list per repo, by `.claude/scripts/owner-task.sh` (issue
#2538; `.claude/reference/owner-tasks.md`). The desk only reads them.

| Subcommand | What it does |
|------------|--------------|
| `tasks [--json]` | Runs `owner-task.sh list --all-repos --json` and prints the open tasks by repo, oldest first, each with why it needs a person, where it came from, and since when. `--json`: `{"readable", "reason", "count", "repos", "tasks": [{id, repo, what, why, source, created_at, state, done_at, proof}]}`. When the store is reachable, also stores each open task as a desk item (below) |
| `checkin get --tasks [--json]` | The check-in (`docs/morning-check-in.md`) with the counts: the text line gains `· 3 open Decisions · 19 unreviewed Reviews · 2 open tasks`, the JSON a `tasks` object `{"readable", "open", "reason"}` (`open_decisions` is in `checkin get --json` either way). The card's "Waiting now" line shows all three |

- **A desk copy, not a second list.** Migration `019_task_items.sql` adds
  the item kind `task` and its id format `ht-` plus eight lowercase hex
  digits — the same id `owner-task.sh` already prints. When
  `HUMAN_QUEUE_DATABASE_URL` is set and the store is reachable, `tasks`
  upserts each open task (repo, the one-line "what" as the question, why
  and source as context) and closes a desk task that is no longer open.
  Tags, a note, the personal priority, and a snooze are kept. `snooze`,
  `tag`, `note`, and `mine` take that `ht-` id and refresh the copy first.
  Migration `020_task_mirror_refresh.sql` numbers each refresh before the
  GitHub read. Only a newer number changes the copy, so a task a newer
  refresh closed stays closed. The copy waits at most a second for a
  locked row. With no database URL, or when the store is unusable, the
  list is still printed (one stderr line says the copy was not updated)
  and nothing is stored.
- **GitHub owns done-with-proof.** Marking a task done stays on the GitHub
  list (`owner-task.sh done ID --proof TEXT`, or `--by operator`). The desk
  never writes a proof and never calls `done`. Closing the desk copy only
  means the task is not on the open list anymore.
- **Finding the script.** `owner-task.sh` is the first executable of
  `~/.claude/skills-worktree/.claude/scripts/`, `~/.claude/scripts/`, and
  `.claude/scripts/` (relative to the current directory); the two installed
  paths are skipped when `HOME` is unset (`bin/lib/owner-tasks.sh`).
- **A list that cannot be read is said, never shown as empty.** The script
  missing, a non-zero exit (offline, `gh` unavailable or signed out, a
  tracker that cannot be read: `owner-task.sh` exits 4), or output that is
  not a JSON array of task objects: `tasks` exits 1 with one line on stderr
  naming the reason (`--json` also prints `{"readable": false, ...}`), and
  `checkin get --tasks` still exits 0, with `task list could not be read`
  in place of the count, so Decisions and Reviews always show.
- **Only open tasks.** Entries whose `state` is not `open` are left out, so a
  list printed with done tasks never inflates the count.
- **One line each.** Control characters in task text become spaces in the
  text view.
- **Tests.** `tests/tasks-offline.test.sh` stubs `owner-task.sh` under a
  throwaway `HOME`: the list, the empty case, each read failure, the
  resolution order, the check-in's counts and card line, the skill block,
  and that a failed, unset, empty, or invalid-schema store does not hide
  the list and says so in one line. `tests/tasks.test.sh` (needs the
  database) checks the task kind and id format, the copy, snooze, tag,
  and personal priority on an open task, a locked row, and that an older
  refresh cannot reopen a task a newer one closed.
