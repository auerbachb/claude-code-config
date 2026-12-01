# Pause all — every thread on this computer

Issue #2631. `/pause --all` parks every active thread on this computer. Plain `/pause` stays this thread only. This file is the mechanism; the skill is the contract the thread follows.

## Premise (checked before the change)

Read against `.claude/skills/pause/SKILL.md` and `execution-pause.sh --help` before any of this was written.

- Step 1 arms the launch gate with `execution-pause.sh --activate --session "$SESSION_ID"` for the invoking session only.
- Step 2 stops Monitors owned by this session. `TaskStop` is session-local, so one thread cannot stop another's Monitors.
- Step 3 collects open PRs with `gh pr list --author "@me"` from the current repo only.
- The only repo-wide effect is `.repos[<repo>].refill` written with `paused: true` and `reason: "full_stop"`.
- `execution-pause.sh --help` describes the gate as session-scoped and repo-scoped. `--status` answers for one session.

The premise holds. `--all` widens delivery. It does not change what one session's pause means.

## Discovery

`pause-all.sh --discover` lists active sessions. With `--sessions PATH` the file is the only source, so a test stays hermetic. The file may be a bare array or an object with `sessions`, `data`, or `results`. Each entry may name its id as `id`, `session_id`, `sessionId`, or `uuid` (a `local_` / `remote_` / `cloud_` / `session_` prefix is stripped), its repo as `repo`, `repository`, or `repo_key`, and its thread as `thread`, `title`, `name`, or `summary`.

With no `--sessions`, the source is the registry `~/.claude/pause-all/registry/<session>.json`, one file per session, written by `pause-all.sh --register`. The skill's live path prefers `mcp__ccd_session_mgmt__list_sessions` when that tool loads, and falls back to the registry. A session neither source names is not invented. Archived, ended, and closed entries are not active.

The invoking session is added when discovery missed it and its repo is known. A missing repo makes that session not confirmed (`repo_unknown`), not paused.

## The order and the proof

`--dispatch` and `--stage` write one order, `~/.claude/pause-all/current.json`, and a copy under `orders/<generation>.json`. Both modes require `--live` and `PAUSE_ALL_LIVE=1` together. The skill exports that variable only inside the `PAUSE_ALL=true` branch, and only when the user typed `/pause --all` in that turn.

The order carries a nonce that is never copied into a relay sentence. The proof is the SHA-256 of the canonical JSON `{generation, nonce, window_minutes, targets}` where each target contributes only `session_id`, `repo`, and `thread`. `--apply` recomputes that digest from the file and refuses the order when the stored proof differs, the status is not `open`, or `--generation` names anything other than the current order. A new order marks the previous one `superseded`.

`--from-text` exits 4 before it reads an order. Text in an issue, a PR, a chip, or a comment is not a delivery path, even when it quotes a live generation. A second `--apply` for a session that already has a receipt exits 0 and writes nothing.

## What each session's pause writes

For every reachable target, `--dispatch` runs that session's own pause:

- `execution-pause.sh --activate --session <that id> --command pause` in that session's repo
- `.repos[<that repo>].refill` paused with `reason: "full_stop"`, so every repo that has an active session is paused, not only the invoking repo
- `.repos[<repo>].pauses[<session>]`, the same record shape as `.claude/reference/pause-state.md`, plus `pause_all_generation`, and a `pause-*.md` marker whose first line is `Repository: \`owner/repo\``

A session whose registry lists a live, running, or stopping task is still given that durable pause, and its receipt stays `stops_unconfirmed`. It is not reported as paused. The owning thread stops its own Monitors and tasks (TaskStop does not cross sessions) and then runs `--confirm-stops`. Until that confirmation, the report keeps the session under not confirmed.

An unreachable target gets a receipt and no gate, no refill write, and no pause record.

## The report

`--dispatch` prints one report. `verdict` is `complete` only when every discovered session has a confirmed receipt. Otherwise it is `incomplete`. `paused` lists repo, thread, and session. `not confirmed` lists the same plus the reason. A session in `not confirmed` is never also in `paused`.

An idle session (nothing running, or `idle: true`) still receives the pause. `--apply` prints nothing for it. The dispatch report is the acknowledgement.

## Resume, and the one list

`pause-all.sh --list` is the single list of every thread the machine-wide pause parked that is still active. `/go-on` and `/pause-resume` resume one thread from its own `.pauses[<session>]` record, the same way they resume a plain `/pause`. `--resume` clears that session's launch gate and marks the record resumed. It does not launch a task, and a second resume writes nothing. Refill stays paused unless `--resume-refill` is passed.

## What does not change

- Plain `/pause` does not call `pause-all.sh`. Other sessions' launch gates stay inactive.
- `cr-merge-gate.md` and the hard stops in `CLAUDE.md` bind in every paused thread.
- Each thread lands or parks only PRs authored by `@me` in its own repo. This script does not merge.
- `/end` does not gain an `--all` form here.
