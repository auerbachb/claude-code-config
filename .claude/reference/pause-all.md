# Pause scopes — this repo, one thread, or every thread on this computer

Issues #2631 and #2707. A pause reaches one of three scopes. This file is the mechanism; the skill is the contract the thread follows.

| Scope | How it is asked for | Reaches |
|---|---|---|
| repo (default) | plain `/pause`, `/pause --repo`, or a live chat message asking to pause | the invoking thread, every thread it started (all the way down), and every other active thread in the same repo |
| thread | `/pause --this-thread` | the invoking thread only |
| machine | `/pause --all`, or a live chat message plainly asking for every thread on the computer | every active thread in every repo on this computer |

Issue #2631 added the machine scope and kept plain `/pause` at one thread. Issue #2707 reversed that default: a thread supervising others was told to pause, stopped only itself, and its sub-threads' watchers kept running. One thread is now the opt-in form.

A bare `/pause` asks which scope and how long in one menu, after closing the invoking session's own launch gate; a flag or plain words that already answer a question skip it. With no way to ask, the scope is repo. The owner chose this (2026-12-02): a command asks for its options instead of making him remember flags.

## Premise (checked before the change)

Read against `.claude/skills/pause/SKILL.md` and `execution-pause.sh --help` before any of this was written.

- Step 1 arms the launch gate with `execution-pause.sh --activate --session "$SESSION_ID"` for the invoking session only.
- Step 2 stops Monitors owned by this session. `TaskStop` is session-local, so one thread cannot stop another's Monitors.
- Step 3 collects open PRs with `gh pr list --author "@me"` from the current repo only.
- The only repo-wide effect is `.repos[<repo>].refill` written with `paused: true` and `reason: "full_stop"`.
- `execution-pause.sh --help` describes the gate as session-scoped and repo-scoped. `--status` answers for one session.

The premise holds. `--all` widens delivery. It does not change what one session's pause means.

Checked again for Issue #2707, against the same skill, `pause-all.sh`, and `pause-all-relay.sh`, before the default changed: plain `/pause` armed the gate and stopped Monitors for the invoking session only; `--all` was honored only when typed; every other session acted only on its next prompt or tool call, so a thread idle between watcher ticks was not reached and its watchers kept ticking. All three held. The repo scope keeps the first premise (each session still runs its own pause) and changes the delivery.

## Repo scope and lineage

`--dispatch --scope repo` keeps only the targets whose repo is the invoking session's. A session in another repo gets no gate, no refill write, no record, and no receipt. When the invoking session's repo is unknown, the script exits 3 and writes nothing; the thread pauses alone and says so.

Lineage is the app's own record. The skill calls `list_sessions` with `linked: true` and passes the result as `--lineage PATH`; each row's `startedBy` is the session that started it. That listing names sessions by the app's id (`local_…`), while the registry is keyed by the hook-native id, so the two are joined on `host_session_id`: the relay hook records `CLAUDE_CODE_HOST_SESSION_ID` at registration when its environment carries it, and the invoking thread passes its own as `--host-session`. A registry row with no recorded host id takes the listing's only when exactly one listed session and exactly one registry row share that working directory. Nothing is inferred from a title, a PR number, or a worktree name. With no listing or no host id, `lineage` is `unavailable`: every target is an ordinary same-repo thread, and the report says sub-threads could not be marked.

Each target carries `relation` (`self`, `child`, or `repo`), `depth`, and for a child its `parent`. Targets are ordered sub-threads first, deepest first, then the rest of the scope, then the invoking session; dispatch and the wake list follow that order. A recorded sub-thread the order does not reach (working in another repo, or with no registry entry) is listed in `skipped` and printed under `not paused`. It is never dropped silently and never paused across the repo line.

## One order per repo

The machine-wide order is `current.json`. A repo order is `current.d/<owner-length>-<owner>-<name-length>-<name>.json`. A new order supersedes only the previous order in the same file, so pausing one repo never cancels a pause another repo's threads have not finished. Receipts, the proof, `--apply`, and `--confirm-stops` are the same for both. A call names its order with `--generation`; without it, `--apply` and `--pending` pick the open order where that session is still unconfirmed, and `--confirm-stops` confirms every open order that names the session.

## Waking a thread, and what counts as stopped

An armed gate blocks launches. It does not stop a watcher that is already running, and the relay hook only speaks on a prompt or a tool call. So the invoking thread wakes each target: `--wake-list` prints, in dispatch order, each target that is not yet confirmed, with its `host_session_id` and the exact text to send. The text tells the thread to run `--pending` and act only if that prints the generation. It authorises nothing: a copy of it pasted anywhere else changes nothing, because `--apply` reads only the order on disk. A woken thread that started threads of its own wakes them the same way. A target with no host id, or whose thread holds or refuses the message, stays not confirmed and is named.

`--confirm-stops` needs two things to agree: the session says its stops succeeded, and `background-task-registry.sh --list --session <id> --live` shows nothing live for it. While the registry still lists a task, the call exits 6, prints each one, and the session stays not confirmed. An inventory that cannot be read is unknown, never empty: it blocks nothing here, and the report says the task list could not be read.

The order stores what each target owned when it was written (`owned`). The report prints, under each thread, `stopped:` lines for a confirmed thread and `still running:` lines read from the registry at report time for an unconfirmed one, each with its type, name, and id. That is where "which thread owns which watcher" comes from.

An installed registry that cannot be read is unknown, never empty: `--confirm-stops` exits 6 and the thread stays "not confirmed" until a read succeeds.

`/pause-resume` restores only records this thread owns. A record written for another thread still registered on this computer is left to that thread; a thread that has ended keeps the older behaviour, where any thread in the repo may restore its board.

## Discovery

`pause-all.sh --discover` lists active sessions. With `--sessions PATH` the file is the only source, so a test stays hermetic. The file may be a bare array or an object with `sessions`, `data`, or `results`. Each entry may name its id as `id`, `session_id`, `sessionId`, or `uuid` (a `local_` / `remote_` / `cloud_` / `session_` prefix is stripped), its repo as `repo`, `repository`, or `repo_key`, and its thread as `thread`, `title`, `name`, or `summary`.

With no `--sessions`, the source is the registry `~/.claude/pause-all/registry/<session>.json`, one file per session. The `pause-all-relay.sh` hook writes it (`--register --cwd <dir> --tasks-unknown`) at SessionStart, and on the first prompt or tool call of a session that started before the hook was installed; every later prompt and tool call refreshes its mtime, and SessionEnd removes it. The id is the hook payload's `session_id`, the same id `pause-launch-gate.sh` matches on, and the repo is the working directory's origin (`session-state.sh --repo-key`). The skill uses the registry. It does not use `list_sessions`, whose ids are not shown to be that hook-native id. A session the registry does not name is not invented. Archived, ended, and closed entries are not active.

SessionEnd does not run when a session crashes or is killed, so the registry cannot rely on it alone. An entry whose mtime is older than `PAUSE_ALL_STALE_HOURS` (default 12) is reported as unreachable with reason `stale`: it gets no gate, no refill write, and no pause record, and it does not hold the verdict `incomplete`. An entry older than `PAUSE_ALL_PRUNE_HOURS` (default 168) is deleted at discovery. The invoking session is never stale. A live thread that sat idle past the stale window is missed by that order; its next prompt refreshes it for the next one.

A `--sessions` row with no repo but a working directory (`cwd`, `workingDirectory`, `working_directory`, `worktree_path`, or `project_path`) is mapped to that directory's origin repo, the same way. The invoking session is added when discovery missed it and its repo is known. A missing repo makes that session not confirmed (`repo_unknown`), not paused.

## The order and the proof

`--dispatch` and `--stage` write one order, `~/.claude/pause-all/current.json` (or the repo's file under `current.d/`), and a copy under `orders/<generation>.json`. Both modes require `--live` and `PAUSE_ALL_LIVE=1` together. The skill exports that variable only inside the repo-or-machine branch, and only when the user asked for the pause in that turn: the slash command, or a live chat message in plain words.

What keeps relayed text out is that no text path writes an order. Only `--stage` and `--dispatch` write one, and both need `--live` with `PAUSE_ALL_LIVE=1`. `--from-text` exits 4 before it reads anything. Text in an issue, a PR, a chip, or a comment is not a delivery path, even when it quotes a live generation.

The proof is narrower than that. It is the SHA-256 of the canonical JSON `{generation, nonce, window_minutes, targets}`, each target contributing only `session_id`, `repo`, and `thread`, stored in the same file as the nonce. `--apply` recomputes it and refuses the order when the stored proof differs, the status is not `open`, or `--generation` names anything other than the current order. That catches a hand-edited, truncated, or half-written order and a stale generation. It does not stop a local process that can write `current.json` and recompute the digest; such a process could equally run `execution-pause.sh` itself. A new order marks the previous one `superseded`, under the state-lock on `current.json`, so two dispatches cannot interleave.

A second `--apply` for a session whose receipt is applied exits 0 and writes nothing. A receipt that was never applied (unreachable, repo unknown, a failed write) is retried when that session runs `--apply` itself, because running it shows the session is reachable; a missing repo falls back to `--repo` or the session's working directory.

## Delivery to the other threads

`pause-all-relay.sh` also runs on UserPromptSubmit and PostToolUse. With no `current.json`, or one that does not name this session, it exits at once and prints nothing. When `--pending` returns a generation (this session is a target, its pause is not confirmed, and it has not resumed), it tells the thread to run `--apply`, its own Steps 2–8, and `--confirm-stops`: on every prompt while pending, and once per order on PostToolUse. It fails open.

PostToolUse also fires for a subagent's tool calls, with the parent's `session_id` and the subagent's own `agent_id`. The hook skips any PostToolUse that carries an `agent_id`: a subagent cannot stop the parent's Monitors, so it must not take, consume, or confirm the parent's notice. The invoking thread's notice says it ran the pause itself and asks only for `--confirm-stops`; Step 3 of the skill already runs that.

The cost on every tool call stays a registry `touch` plus bash string tests. The hook runs `--pending` only while the open order names this session and its receipt is neither confirmed nor resumed, and on PostToolUse only until the once-per-order marker exists; if that marker cannot be written, the hook stays silent rather than repeat. Once every target is confirmed, resumed, or stale, the order is marked `closed`: the hook stops at the status check, `--apply` of a closed order exits 4 unless it is a replay, and `--report` still reads it.

A hook cannot reach a thread that takes no further turn and makes no tool call; the wake message described above is what reaches it. Until it confirms, that thread stays under not confirmed, and the launch gate `--dispatch` already armed for its session id still blocks its Agent, Workflow, Monitor, and background Bash launches. The invoking thread's own id comes from `CLAUDE_SESSION_ID`, else `CLAUDE_CODE_SESSION_ID` (a desktop shell sets only the second); when the id passed matches no registry row but `--host-session` matches exactly one, the script uses that row's id and says so on stderr (Issue #2857, seen in the live run of 2026-12-15, where the parent was listed twice and its child's parent read `default`); if that differs from its registered hook id, it is listed twice and the hook asks it to confirm the second row too.

## What each session's pause writes

For every reachable target, `--dispatch` runs that session's own pause:

- `execution-pause.sh --activate --session <that id> --command pause` in that session's repo
- `.repos[<that repo>].refill` paused with `reason: "full_stop"`, so every repo that has an active session is paused, not only the invoking repo
- `.repos[<repo>].pauses[<session>]`, the same record shape as `.claude/reference/pause-state.md`, plus `pause_all_generation`, and a `pause-*.md` marker whose first line is `Repository: \`owner/repo\``

A session whose registry lists a live, running, or stopping task is still given that durable pause, and its receipt stays `stops_unconfirmed`. It is not reported as paused. The owning thread stops its own Monitors and tasks (TaskStop does not cross sessions) and then runs `--confirm-stops`. Until that confirmation, the report keeps the session under not confirmed.

An unreachable target gets a receipt and no gate, no refill write, and no pause record.

## The report

`--dispatch` prints one report, and `--report --generation G` prints it again later; the invoking thread re-reads it until the verdict is `complete` or two minutes pass, inside the window, and prints the last one. `verdict` is `complete` only when every discovered session has a confirmed receipt, apart from stale ones, which are listed under not confirmed with reason `stale`. Otherwise it is `incomplete`. `paused` lists repo, thread, and session. `not confirmed` lists the same plus the reason. A session in `not confirmed` is never also in `paused`.

An idle session (nothing running, or `idle: true`) still receives the pause. `--apply` prints nothing for it. The dispatch report is the acknowledgement.

## Resume, and the one list

`/go-on --repo` is the one entry that brings back every thread a pause in a repo still holds parked. `--stage-resume --live --repo R` writes `resume.d/<repo>.json`, naming each such thread except the invoking one, with the same proof as a pause order, and prints the wake text for each. It clears no gate and launches nothing. The relay hook shows a named thread a `RESUME:` notice while `--resume-pending` prints the generation, which it does only while that thread's own pause record from the named order is still active and the order is under `PAUSE_ALL_RESUME_HOURS` (default 24) old. Each thread then runs its own `/go-on`, which owns the restore. A pending resume outranks a pending pause for the same thread, so a thread told to resume is not told to pause again. Like a pause, it needs `--live` with `PAUSE_ALL_LIVE=1`; text cannot write one.

`pause-all.sh --list` (with `--repo R` to narrow it) is the single list of every thread a repo-wide or machine-wide pause parked that is still active, each shown `paused` or `stops_unconfirmed`. A session whose gate was armed but whose stops are unconfirmed is listed and can be resumed. `/go-on` and `/pause-resume` resume one thread from its own `.pauses[<session>]` record, the same way they resume a plain `/pause`. `--resume` clears that session's launch gate, marks the record resumed, and marks the receipt resumed so the hook stops asking. `/go-on` and `/pause-resume` close only the record; `--pending` reads a record of this order already closed as resumed and marks the receipt then, so a resumed thread is never told to pause again. It does not launch a task, and a second resume writes nothing. Refill stays paused unless `--resume-refill` is passed.

## What does not change

- `/pause --this-thread` does not call `pause-all.sh`. Other sessions' launch gates stay inactive. A `/leave-by` check-in passes it, because every session in the repo runs its own check-in.
- A repo-wide pause leaves every session in another repo untouched. `/pause --all` keeps its machine-wide meaning.
- `cr-merge-gate.md` and the hard stops in `CLAUDE.md` bind in every paused thread.
- Each thread lands or parks only PRs authored by `@me` in its own repo. This script does not merge.
- `/end` does not gain an `--all` form here.
