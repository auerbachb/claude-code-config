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

With no `--sessions`, the source is the registry `~/.claude/pause-all/registry/<session>.json`, one file per session. The `pause-all-relay.sh` hook writes it (`--register --cwd <dir> --tasks-unknown`) at SessionStart, and on the first prompt or tool call of a session that started before the hook was installed; every later prompt and tool call refreshes its mtime, and SessionEnd removes it. The id is the hook payload's `session_id`, the same id `pause-launch-gate.sh` matches on, and the repo is the working directory's origin (`session-state.sh --repo-key`). The skill uses the registry. It does not use `list_sessions`, whose ids are not shown to be that hook-native id. A session the registry does not name is not invented. Archived, ended, and closed entries are not active.

SessionEnd does not run when a session crashes or is killed, so the registry cannot rely on it alone. An entry whose mtime is older than `PAUSE_ALL_STALE_HOURS` (default 12) is reported as unreachable with reason `stale`: it gets no gate, no refill write, and no pause record, and it does not hold the verdict `incomplete`. An entry older than `PAUSE_ALL_PRUNE_HOURS` (default 168) is deleted at discovery. The invoking session is never stale. A live thread that sat idle past the stale window is missed by that order; its next prompt refreshes it for the next one.

A `--sessions` row with no repo but a working directory (`cwd`, `workingDirectory`, `working_directory`, `worktree_path`, or `project_path`) is mapped to that directory's origin repo, the same way. The invoking session is added when discovery missed it and its repo is known. A missing repo makes that session not confirmed (`repo_unknown`), not paused.

## The order and the proof

`--dispatch` and `--stage` write one order, `~/.claude/pause-all/current.json`, and a copy under `orders/<generation>.json`. Both modes require `--live` and `PAUSE_ALL_LIVE=1` together. The skill exports that variable only inside the `PAUSE_ALL=true` branch, and only when the user typed `/pause --all` in that turn.

What keeps relayed text out is that no text path writes an order. Only `--stage` and `--dispatch` write one, and both need `--live` with `PAUSE_ALL_LIVE=1`. `--from-text` exits 4 before it reads anything. Text in an issue, a PR, a chip, or a comment is not a delivery path, even when it quotes a live generation.

The proof is narrower than that. It is the SHA-256 of the canonical JSON `{generation, nonce, window_minutes, targets}`, each target contributing only `session_id`, `repo`, and `thread`, stored in the same file as the nonce. `--apply` recomputes it and refuses the order when the stored proof differs, the status is not `open`, or `--generation` names anything other than the current order. That catches a hand-edited, truncated, or half-written order and a stale generation. It does not stop a local process that can write `current.json` and recompute the digest; such a process could equally run `execution-pause.sh` itself. A new order marks the previous one `superseded`, under the state-lock on `current.json`, so two dispatches cannot interleave.

A second `--apply` for a session whose receipt is applied exits 0 and writes nothing. A receipt that was never applied (unreachable, repo unknown, a failed write) is retried when that session runs `--apply` itself, because running it shows the session is reachable; a missing repo falls back to `--repo` or the session's working directory.

## Delivery to the other threads

`pause-all-relay.sh` also runs on UserPromptSubmit and PostToolUse. With no `current.json`, or one that does not name this session, it exits at once and prints nothing. When `--pending` returns a generation (this session is a target, its pause is not confirmed, and it has not resumed), it tells the thread to run `--apply`, its own Steps 2–8, and `--confirm-stops`: on every prompt while pending, and once per order on PostToolUse. It fails open.

PostToolUse also fires for a subagent's tool calls, with the parent's `session_id` and the subagent's own `agent_id`. The hook skips any PostToolUse that carries an `agent_id`: a subagent cannot stop the parent's Monitors, so it must not take, consume, or confirm the parent's notice. The invoking thread's notice says it ran the pause itself and asks only for `--confirm-stops`; Step 3 of the skill already runs that.

The cost on every tool call stays a registry `touch` plus bash string tests. The hook runs `--pending` only while the open order names this session and its receipt is neither confirmed nor resumed, and on PostToolUse only until the once-per-order marker exists; if that marker cannot be written, the hook stays silent rather than repeat. Once every target is confirmed, resumed, or stale, the order is marked `closed`: the hook stops at the status check, `--apply` of a closed order exits 4 unless it is a replay, and `--report` still reads it.

A hook cannot reach a thread that takes no further turn and makes no tool call. That thread stays under not confirmed, and the launch gate `--dispatch` already armed for its session id still blocks its Agent, Workflow, Monitor, and background Bash launches. The invoking thread's own id comes from `CLAUDE_SESSION_ID`, as in plain `/pause`; if that differs from its registered hook id, it is listed twice and the hook asks it to confirm the second row too.

## What each session's pause writes

For every reachable target, `--dispatch` runs that session's own pause:

- `execution-pause.sh --activate --session <that id> --command pause` in that session's repo
- `.repos[<that repo>].refill` paused with `reason: "full_stop"`, so every repo that has an active session is paused, not only the invoking repo
- `.repos[<repo>].pauses[<session>]`, the same record shape as `.claude/reference/pause-state.md`, plus `pause_all_generation`, and a `pause-*.md` marker whose first line is `Repository: \`owner/repo\``

A session whose registry lists a live, running, or stopping task is still given that durable pause, and its receipt stays `stops_unconfirmed`. It is not reported as paused. The owning thread stops its own Monitors and tasks (TaskStop does not cross sessions) and then runs `--confirm-stops`. Until that confirmation, the report keeps the session under not confirmed.

An unreachable target gets a receipt and no gate, no refill write, and no pause record.

## The report

`--dispatch` prints one report. `verdict` is `complete` only when every discovered session has a confirmed receipt, apart from stale ones, which are listed under not confirmed with reason `stale`. Otherwise it is `incomplete`. `paused` lists repo, thread, and session. `not confirmed` lists the same plus the reason. A session in `not confirmed` is never also in `paused`.

An idle session (nothing running, or `idle: true`) still receives the pause. `--apply` prints nothing for it. The dispatch report is the acknowledgement.

## Resume, and the one list

`pause-all.sh --list` is the single list of every thread the machine-wide pause parked that is still active, each shown `paused` or `stops_unconfirmed`. A session whose gate was armed but whose stops are unconfirmed is listed and can be resumed. `/go-on` and `/pause-resume` resume one thread from its own `.pauses[<session>]` record, the same way they resume a plain `/pause`. `--resume` clears that session's launch gate, marks the record resumed, and marks the receipt resumed so the hook stops asking. `/go-on` and `/pause-resume` close only the record; `--pending` reads a record of this order already closed as resumed and marks the receipt then, so a resumed thread is never told to pause again. It does not launch a task, and a second resume writes nothing. Refill stays paused unless `--resume-refill` is passed.

## What does not change

- Plain `/pause` does not call `pause-all.sh`. Other sessions' launch gates stay inactive.
- `cr-merge-gate.md` and the hard stops in `CLAUDE.md` bind in every paused thread.
- Each thread lands or parks only PRs authored by `@me` in its own repo. This script does not merge.
- `/end` does not gain an `--all` form here.
