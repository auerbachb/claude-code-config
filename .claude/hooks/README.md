# Claude Code Hooks

This directory contains Claude Code [hooks](https://docs.anthropic.com/en/docs/claude-code/hooks) that automate workflow tasks.

For the full per-event hook roster (canonical source of truth), see [`.claude/reference/diagrams/hook-lifecycle.md`](../reference/diagrams/hook-lifecycle.md).

## Hook Auto-Registration

Hooks are **automatically registered** in `~/.claude/settings.json` on every session start. The `session-start-sync.sh` hook (registered under `SessionStart`) reads `global-settings.json` (the hook manifest) and registers any missing hooks on each session start and resume. Existing hooks and user-customized timeouts are preserved.

**To add a new hook:**
1. Create the script in this directory (`.claude/hooks/`)
2. Add the hook entry to `global-settings.json` at the repo root (use `/path/to/claude-code-config` as the path placeholder)
3. Merge to `main` — the next session start registers it automatically

`session-start-sync.sh` schedules its lock-held git work, its symlink publishers and its root-repo sync leg against one deadline, `CLAUDE_CONFIG_SYNC_HOOK_TIMEOUT_SECS` (default `30`, mirroring the `timeout: 30` its `global-settings.json` entry registers). That override — and the per-call ceilings clamped inside it — exist for timing-sensitive tests on slow CI runners, not for production, where a longer deadline would only let the hook outlive the registered timeout. Because an environment variable is inherited whether or not it was meant for you, raising the deadline above `30` also requires `CLAUDE_CONFIG_SYNC_HOOK_TIMEOUT_RAISE_OK=1`; a raise without it keeps 30 and says so in the session notice. Full table and rationale: [`.claude/reference/skill-sync-hooks.md`](../reference/skill-sync-hooks.md).

After the config-sync lock is released, `session-start-sync.sh` also starts `session-state-compact.sh --apply` **detached**, for every `source`, when the compactor's stamp is missing or older than `CLAUDE_STATE_COMPACT_CADENCE_SECS` (default one day). It never waits for it, so it spends none of the 3-second tail reserve; a run that hits the state lock leaves the stamp alone and retries on the next trigger (Issue #2433, [`state-file-contracts.md` §Compaction](../reference/state-file-contracts.md)).

Shared code that hooks source (rather than run) lives in `lib/` and is deliberately absent from `global-settings.json` — registration matches by basename, so anything listed there would be executed as a hook in its own right.

**Initial setup** is handled by `setup-skills-worktree.sh` (see `SETUP.md`). The ongoing sync is a safety net that catches hooks added after initial setup.

`dev-server-sweep-hook.sh` is registered on SessionStart (`--report`, strays older than three hours, stops nothing), and on SessionEnd and SubagentStop (`--stop` for the servers that session started). With `--stop` it also runs `leftover-task-sweep.sh`: SubagentStop stops the background Bash tasks the ending subagent left running (found from its own transcript), SessionEnd those of the whole session. It always prints `{}` and exits 0, so a sweep failure cannot block a session ending or a subagent stop (issue #2278).

`register-hooks.py` — the helper `session-start-sync.sh` calls — also syncs the top-level **`statusLine`** key by the same rules (issue #779). That key is not a hook event, but its `command` carries the same path placeholder and must resolve to the skills worktree the same way. It is seeded when absent, path-repaired when it points at our own `statusline.sh`, and left completely alone when the user has pointed it at their own script. `--statusline-only` runs that sync without touching hooks; `setup-skills-worktree.sh` Step 6b uses it so install-time and session-start behavior share one implementation. See [ARCHITECTURE.md](../../ARCHITECTURE.md#status-line).


### Session-start test ownership (Issue #1834)

The former 1,172-line session-start suite mixed independent registration,
marker, resume and deadline contracts. Local commit diffs confirm the three
reported touches: PR #1709 added deadline controls, PR #1752 changed lock
eligibility, and PR #1817 added publisher-category coverage. Seven cumulative
cleanup traps also required each new fixture to edit earlier ownership lists.
This is evidence for separating test concerns, not measured conflict cost or
proof of faster CI.

| Suite | Original sections | Owns |
|---|---|---|
| [session-start-sync.test.sh](tests/session-start-sync.test.sh) | 1–10, 16–17 | Registration, migration and capture structure |
| [session-start-sync-marker.test.sh](tests/session-start-sync-marker.test.sh) | 11–13b | Restart marker and lock eligibility |
| [session-start-sync-resume.test.sh](tests/session-start-sync-resume.test.sh) | 14 | Fast-forward notices and publisher categories |
| [session-start-sync-publish-bounds.test.sh](tests/session-start-sync-publish-bounds.test.sh) | 15 | Publisher/root-sync bounds and healthy controls |
| [session-start-sync-compact.test.sh](tests/session-start-sync-compact.test.sh) | — (Issue #2433) | Detached, stamp-gated session-state compaction trigger |

The split preserves all **20 scenario headings and 81 assertion sites**. The
five moved scenario chunks remain byte-identical after excluding only cleanup
registration and the old cumulative traps. Timeouts, sleeps, environment knobs,
sentinels and child release/wait ordering are unchanged. Production hook logic, workflow configuration and the independent reconcile
suite are unchanged; hook/workflow comments and the timing reference point at
the concern suites.

Shared setup and the single EXIT trap live in
[the source-only fixture](tests/lib/session-start-sync-fixtures.sh). Register
only freshly allocated private directories through `ssync_register_tmp`;
suites retain their explicit process handoffs and teardown. `ctx_has`,
`marker_state`, `build_ok_home` and `wait_for` stay local to the marker suite;
`build_publish_fixture` stays local to publisher bounds. Add cases to their
concern suite, create another suite for a new concern, and keep scenario logic
out of the fixture. Do not add competing suite EXIT traps. The existing runner
discovers every `*.test.sh`; the source-only `.sh` fixture is not a suite.

No churn baseline or exemption is added. This changes test ownership while
preserving coverage; it makes no claim about future recurrence or saved time.

---

## post-merge-pull.sh

Automatically pulls `main` in the root repo after every successful `gh pr merge`. This keeps hardlinked rule files in `~/.claude/rules/` up to date without manual intervention.

**How it works:** When Claude Code runs a Bash command matching `gh pr merge`, this hook detects success and runs `git pull origin main --ff-only` in the root repo (not the worktree). It uses three fallback strategies to locate the root repo:

1. **`$cwd` from the hook input** — resolves the root via `git worktree list` (works when the worktree still exists)
2. **Script path** — walks up from `.claude/hooks/` to find the parent repo (works even if the worktree is gone)
3. **Repo name search** — extracts the repo name from `git remote` and searches common directories (`~/Documents/Develop`, `~/repos`, `~/projects`, `~/src`)

If all strategies fail, a visible warning is printed to stderr instead of exiting silently.

> **Note:** This hook is a safety net, not the primary mechanism. The primary mechanism is the session-start `git pull origin main --ff-only` rule in `CLAUDE.md`, which catches all missed pulls regardless of how a merge happened (web UI, other sessions, hook failures).

This hook is registered automatically — see [Hook Auto-Registration](#hook-auto-registration) above.

### Prerequisites

- `jq` must be installed (`brew install jq` on macOS)
- The repo must have a git remote named `origin` with a `main` branch
- The hook script must be executable: `chmod +x .claude/hooks/post-merge-pull.sh` (the repo tracks it as executable, but some systems may strip the bit on checkout)

## silence-detector.sh + silence-detector-ack.sh

Enforces the 5-minute heartbeat rule. If the agent goes >5 minutes without sending a visible message to the user, a warning is injected into the agent's context after every tool call until a message is sent.

**How it works:** Two hooks work together:
- **`silence-detector-ack.sh`** (Stop hook): Fires when Claude finishes a response. Touches a heartbeat file in `/tmp` to record the timestamp.
- **`silence-detector.sh`** (PostToolUse hook, all tools): After every tool call, checks the heartbeat file's mtime. If >5 min elapsed, injects a warning via `additionalContext` that the agent sees. Below the threshold it injects `Current system time` at most once per `SILENCE_TIME_INJECT_S` (default 60s; marker `/tmp/claude-time-injected-$SESSION_ID`) and emits `{}` otherwise, so tool-call bursts don't re-inject a near-identical timestamp on every call (issue #773).

The heartbeat file is session-scoped (`/tmp/claude-heartbeat-$CLAUDE_SESSION_ID`) and cleaned up automatically by the OS.

These hooks are registered automatically — see [Hook Auto-Registration](#hook-auto-registration) above.

### Prerequisites

- All hook scripts must be executable: `chmod +x .claude/hooks/silence-detector*.sh`

## bgwork-ceiling-arm.sh + bgwork-ceiling-guard.sh

Puts a hard ceiling on chat silence while background work runs (issue #803). The pair above enforces the 5-minute heartbeat *within* a turn; this pair covers what happens *after* one ends — a thread that spawns a subagent, ends its turn, and waits makes no tool calls, so no PostToolUse hook can ever fire for it.

**How it works:** the measurement is not re-implemented. `/tmp/claude-heartbeat-$SESSION_ID` already means "last user-visible message"; what these hooks add is an observer of it that can force a turn, plus a gate making that observer non-optional.

- **`bgwork-ceiling-arm.sh`** (PostToolUse, all tools): records background work — an `Agent` spawn, a `Workflow`, a `Monitor`, or a `Bash` call with `run_in_background: true` — and, while the ceiling is unarmed, injects the exact arming call into context. Arming is recognised by the `--tick` sentinel in the command text, so the ceiling watch is never miscounted as new background work. **Advisory only.**
- **`bgwork-ceiling-guard.sh`** (Stop): returns `decision: block` when background work is in flight and the ceiling is unarmed, so the turn cannot end silently. **This is the enforcement.** Blocking is bounded at 2 consecutive turns (`CLAUDE_BGWORK_MAX_BLOCKS`); past the bound it stands down loudly — stderr, `~/.claude/logs/bgwork-ceiling.log`, and an unguarded marker the arm hook resurfaces on every later tool call.

The armed watch is a `Monitor` running `bgwork-ceiling.sh --tick` on a loop. It prints nothing unless the heartbeat file is genuinely stale, so a thread sending normal heartbeats never sees a message from it. One live watch covers every later spawn, but it is **not** armed once per session: on runtimes that cap `timeout_ms` (the desktop app: 30 minutes, no `persistent` parameter) it expires and must be re-armed on its expiry notice, so both hooks word the arming call as "`timeout_ms` at the runtime maximum, `persistent: true` only if the schema lists it, re-arm on every expiry notice" (Issue #2201).

**Lapse detection (Issue #2201).** Every tick touches `claude-bgceiling-ticked-<id>`; `bgwork-ceiling.sh --check` exits 3 when an armed watch has not ticked within `CLAUDE_BGCEILING_TICK_STALE_SECONDS` (default 150). The guard turns that into one non-blocking Stop `additionalContext` notice per lapse (deduped by the `claude-bgceiling-lapsenotice-<id>` marker) carrying the re-arm command; the arm hook stays silent on it except on a call that starts new background work, which gets the arming advisory and reopens the lapse notice. The arm hook also names a tick loop pinned to another session ("targets session X; this session is Y") instead of silently not counting it.

**`babysit-tick-watchdog.sh`** is registered at Stop as well as PostToolUse: at Stop it emits a "no persisted tick observed" notice (Stop `additionalContext`, its own dedupe namespace, once per stale stretch) so an expired `/babysit-pr` watch surfaces at the end of the thread's next turn even when that turn makes no tool calls. Neither event fires on a timer: a thread that stays fully idle after a missed expiry notice is caught only by the optional launchd `silence-watchdog.sh` (ceiling lapses) or the next turn. **`session-start-sync.sh`** exports `CLAUDE_BGCEILING_SESSION_ID` through `CLAUDE_ENV_FILE` so a bare `--arm-command` names the right session. Detail: `.claude/reference/monitor-expiry.md`.

All state lives in `/tmp` markers (overridable as a set via `CLAUDE_BGWORK_MARKER_DIR`, which is what the test suites use) and in `.claude/scripts/bgwork-ceiling.sh`, which owns the ceiling duration — no rule file states it. Rationale, the `Monitor`-vs-`ScheduleWakeup`-vs-`CronCreate` call, and the derived-timing invariant: `.claude/reference/bgwork-ceiling.md`.

### Prerequisites

- `jq` must be installed
- `.claude/scripts/bgwork-ceiling.sh` must be present and executable — both hooks exit 0 silently without it, so a checkout missing it degrades rather than breaks

## pause-launch-gate.sh + background-task-complete.sh

These hooks make `/end` and `/pause` cost-quiescent (Issue #1308).

- **`pause-launch-gate.sh`** (PreToolUse): while the current repo/session has an
  active execution pause, rejects Agent, Workflow, Monitor, and background Bash
  starts. Foreground Bash remains available for checkpoint and teardown.
- **`bgwork-ceiling-arm.sh`** (PostToolUse): in addition to its silence-ceiling
  job, captures the exact runtime ID returned by every background-start tool
  and records successful `TaskStop` calls.
- **`background-task-complete.sh`** (SubagentStop): marks the exact agent runtime
  ID done, failed, or stopped. Logical agent names are never used for TaskStop.
- **`background-task-reap.sh`** (Stop, SubagentStop, UserPromptSubmit, SessionStart):
  closes registrations the completion hook never sees — an expired Monitor, a
  finished background Bash or Workflow, and a task whose writer died in a
  crash, usage-limit `StopFailure`, or killed session. A Stop or SubagentStop
  payload retires a live entry only when `background_tasks` is present as an
  array and does not list that task id. A missing or unreadable list changes
  nothing, including on `StopFailure`, which has no list. A task notification
  closes only the id it names. SessionStart retires an entry only when its
  recorded pid is confirmed gone or its output file ends in the runtime exit
  marker. Age never retires an entry. Pre-existing entries that carry neither
  proof stay `running` until a confirmed runtime list omits them. An entry
  registered or updated within `CLAUDE_BACKGROUND_TASK_REAP_GRACE_S` (default
  120 s) is never closed by a Stop list, which the runtime may have built
  before that registration. Verified vs assumed evidence:
  `.claude/reference/bgwork-ceiling.md` §Closing registry entries.

`--status` itself fails closed (`active`) when the snapshot is torn, missing,
or invalid, when the generation never settles, or when its millisecond clock
fails. If the helper is missing, crashes, or prints no verdict, the gate blocks
whenever this repo/session's pause marker exists. Other hook/dependency
failures stay fail-open so a malformed payload cannot brick all tool use.

`--status` does not take the state lock (Issue #2587). Each pause transition
sets a per-scope generation odd before its first write and even after its last;
status reads that generation around the state and marker snapshot, retries while
it is odd or changing, and fails closed (`active`) if it never settles. A
generation left odd by a crash is recovered once it is older than
`CLAUDE_EXECUTION_PAUSE_SEQ_STALE_S` (default 30s) and the state lock is free,
so a crashed transition cannot block launches forever. Exit 6 is still retried
(Issue #2433), with 100–290 ms jitter, each attempt waiting at most
`CLAUDE_PAUSE_GATE_ATTEMPT_TIMEOUT` seconds (default 1), all inside
`CLAUDE_PAUSE_GATE_BUDGET_MS` (default 3500) — below the 5 s host timeout. The
gate then reports one of three blocking outcomes, each exit 2:

- **paused** — `active`; never retried; names `/end-resume` or `/pause-resume`.
- **lock-busy** — the last lock diagnostic named a holder (`held by pid …`); the
  message carries that pid and host and says retrying is safe and it is not a pause.
- **unavailable** — the diagnostic says `not contention` (or there was none);
  the message carries the reason.

A registry write failure creates
`claude-background-registry-failed-<session>` in the configured background-work
marker directory (default `/tmp`), falling back to `$HOME/.claude` if that
directory is unwritable. If neither location accepts the marker, the hook exits
non-zero with a critical diagnostic. `/end` and `/pause` treat either
marker as an incomplete audit until runtime inspection proves no untracked task
remains.

**Tests:** `.claude/hooks/tests/pause-lifecycle-hooks.test.sh`, `.claude/scripts/tests/execution-pause-status.test.sh`

## skill-usage-tracker.sh + skill-command-tracker.sh

Records every skill invocation to `~/.claude/skill-usage.log` (and the aggregate `~/.claude/skill-usage.csv`), which `.claude/scripts/skill-usage-report.sh` rolls up.

Two hooks are needed because invocations arrive two different ways:
- **`skill-usage-tracker.sh`** (PostToolUse, matcher `Skill`): model- and agent-initiated calls, including chip threads.
- **`skill-command-tracker.sh`** (UserPromptSubmit): slash commands the user types. These reach the model already expanded into the prompt and produce no `Skill` tool call, so the PostToolUse hook never sees them — user-typed skills logged nothing at all before issue #584.

Both write through `lib/skill-usage-recorder.sh`, which owns the storage layout and a short-lived marker that keeps an invocation seen by both paths at exactly one line. Design notes and the audit trust boundary: `.claude/memory/skill_usage_telemetry.md`.

### Prerequisites

- `python3` (both hooks) and `jq` (PostToolUse tracker only)
- Registered automatically via `global-settings.json` — see **Hook Auto-Registration** above

## usage-limit-record.sh

Records a durable breadcrumb when a turn dies because the account hit an Anthropic usage limit, so the next session finds a pointer instead of silence (issue #824).

Registered on **`StopFailure`** with matcher **`rate_limit`** — the first use of that event in this repo. The runtime fires `StopFailure` instead of `Stop` when an API error ends a turn, and matches on the payload's `error` field.

**This is a recorder, not a wind-down.** `StopFailure` is documented by the runtime as *"Fire-and-forget — hook output and exit codes are ignored"*, and it fires only after the turn has already failed. The hook therefore cannot warn the session, inject context, or gate any decision — it writes to disk and exits 0.

Claude Code exposes **no** approaching-limit signal to any hook, skill, or session; the only surface carrying `rate_limits` is the status line, which is display-only and never executes in a headless desktop-app session. Full evidence: `.claude/reference/usage-limit-signal-audit-2026-07.md`.

**Safety.** Its sole input is the runtime's own `error` classification. It estimates nothing and gates nothing, so `.claude/rules/safety.md` §"Anthropic Quota & Spend Authority" is satisfied as written and was not amended.

**Outputs**

- `~/.claude/usage-limit-events.jsonl` — append-only history, rotated to `.1` past 256 KiB
- `~/.claude/usage-limit-last.json` — the most recent event, written atomically; read this first when resuming

Each record carries `recorded_at`, `session_id`, `cwd`, `transcript_path`, a truncated `last_assistant_message`, a `resume_hint`, and — since issue #1633 — `limit_kind` (`plan_window` | `overage` | `unclassified`) with `reset_at`.

**Which limit was hit.** `error == "rate_limit"` says a limit was hit but not which one, and the two are opposite facts: a plan-window wall (rolling 5-hour or weekly) means the account is on plan and spent nothing, while an overage means it spent. `credit-budget.sh` read every record here as the second and froze autonomous dispatch for a full ET day on four events that were all the first. Classification happens at write time through `.claude/scripts/lib/usage-limit-classify.sh` — the one place the vendor's prose is parsed, shared with that gate. The dependency is deliberately **optional**: with the library absent both fields are null and the record is otherwise unchanged, because a recorder must never become a new failure mode.

### Prerequisites

- `jq` must be installed — the hook exits 0 silently without it
- Override the output directory with `CLAUDE_USAGE_LIMIT_DIR` (used by the tests)

---

## pre-compact-preserve.sh

Gives every compaction, manual or automatic, a standing preservation list (issue #2605).

Registered on **`PreCompact`** with no matcher and a 10 s timeout. A PreCompact hook's plain-text stdout becomes the instructions for the compaction summary, so the list is applied while the summary is written. PostCompact cannot edit that summary.

**What it keeps.** Issue and PR numbers, branch and HEAD, reviewed commit, acceptance-check status, gate state, active monitors, active sub-agents, and the next command. Readable values come from the worktree and `session-state.json`. A missing value stays on its line as `unknown` so the slot cannot disappear; monitors and sub-agents use `none` when session-state was read and the live set is empty. Text the operator passed to `/compact` is appended.

**Word cost.** The list is not in `CLAUDE.md` or `.claude/rules/`, so it costs no always-loaded rule words. It sets no percentage threshold. Clearing still happens at task boundaries; this is only the mid-task contract. Post-compaction recovery in `monitor-mode.md` is unchanged.

**Tests:** `.claude/hooks/tests/pre-compact-preserve.test.sh`

---

## fresh-thread-nudge.sh

After this thread's last issue has merged, one prompt that starts an unrelated issue produces one fresh-thread advisory (issue #2605).

Registered on **`UserPromptSubmit`** with a 5 s timeout. It calls `thread-boundary.sh advise` and, when that prints a line, emits `additionalContext` telling the agent to print that line and continue. A prompt that opens with `/pm` or `/subagent` marks the thread as orchestration; that thread, and later prompts in it, get no line. The hook always exits 0.

**Tests:** `.claude/hooks/tests/fresh-thread-nudge.test.sh`

---

## post-compact-reconcile.sh

Emits a deterministic post-compaction reconciliation prompt after every context compaction (issue #813, follow-up from PR #811).

Registered on **`PostCompact`** with a 10 s timeout.

**Why it exists.** `monitor-mode.md` §"Post-Compaction Recovery" requires the agent to reconcile session state after compaction, but today that trigger depends on model judgment: the agent must notice an unfamiliar summary block and decide to run the recovery sequence. A missed or delayed judgment means stale state goes undetected. `PostCompact` fires deterministically after every compaction; this hook guarantees the reconciliation prompt reaches the agent regardless of how clearly the compact summary signals the prior state.

**What it does.** Drains stdin (the `PostCompact` payload, including `compact_summary`), and emits `hookSpecificOutput.additionalContext` with the full Post-Compaction Recovery sequence from `monitor-mode.md`:

1. Silently rerun session-start checks.
2. Read `session-state.json` + handoffs; silently reread the PM run mode (`run-mode.sh get`, never from the compact summary); reconcile each open PR on GitHub.
3. Per polled PR: `polling-state-gate.sh <N> --verify-state`, then `polling-state-gate.sh <N>`.
4. Reconcile state; verify stale agents and stalled transitions; launch as needed.
5. Resume monitoring silently — surface only a status request, requested report, blocker, failure, decision, safety event, stall or unknown health, stopped or exhausted recovery, or defined exception.

The hook script holds the exact emitted text; `monitor-mode.md` §"Post-Compaction Recovery" is the rule.

When `compact_summary` is present in the payload and `jq` is available, it is appended to the context so the agent has immediate visibility into what the compaction covered.

**It does not replace existing backstops.** On-disk `session-state.json`, per-PR handoff files in `~/.claude/handoffs/`, and `checkpoint-handoff.sh` on `SubagentStop` remain intact. This hook makes the model-judgment trigger in `monitor-mode.md` redundant rather than necessary.

**Evaluation:** `.claude/reference/hook-events-evaluation-2026-08.md` — full analysis of all candidate newer events and their adopt/defer verdicts.

**Tests:** `.claude/hooks/tests/post-compact-reconcile.test.sh`

---

## checkpoint-handoff.sh

Writes a portable handoff document automatically while work is in progress, so `usage-limit-record.sh` has something real to point at when a turn dies without warning (issue #941).

Registered on **`SubagentStop`** with a 15 s timeout.

**Why it exists.** The recorder above names the most recent portable handoff in its breadcrumb, but the only thing that wrote one was invoked by hand. On 2026-08-01 an account limit killed three concurrent sessions and every record came out with `"portable_handoff": null`, because no handoff existed — a limit that arrives without warning is exactly the case where nobody ran the command. This closes the gap from the other side: it produces the artifact and nothing else.

**It is document-only.** No wind-down, no stopping, no decision. The hand-invoked `/end` command keeps its contract — it runs when asked and for no other reason — because this is a different producer of the same artifact, not that command on a timer.

**Safety.** No token, spend, or quota arithmetic anywhere, and no output gates a decision. `.claude/rules/safety.md` §"Anthropic Quota & Spend Authority" is satisfied as written and was not amended, the same standing the recorder has.

### The degrade ladder

`portable-handoff-lint.sh` rejects relative `.claude/` paths, phase vocabulary, internal state-file names, slash-command names, missing repository/worktree/Git fields, and unsafe resume guidance. A mechanical renderer walks into several of these: run it in this repo and the changed-file list is full of `.claude/scripts/…`. A human rewrites the offending line; a script cannot.

So it renders, lints, and drops to a less specific rendering on failure, shipping the first tier that passes:

| Tier | Contents |
|---|---|
| 1 | changed-file paths listed, pull request titles quoted |
| 2 | paths replaced by a count and a `git status` instruction |
| 3 | titles dropped — pull requests by number and URL only |
| 4 | minimal: explicit repository/worktree/Git unknowns where necessary, absolute working directory, separate tracked/untracked counts, universal commands, and non-stop resume guidance |

If even tier 4 fails it writes **nothing** — a document that fails its own portability gate is the outcome the ladder exists to prevent. In this repository tier 2 is the normal result.

### Throttle

Writes at most once per `CLAUDE_CHECKPOINT_MIN_INTERVAL` (default 600 s), and additionally whenever the local state fingerprint changes inside that window. Time is the primary trigger: in an orchestration session the parent's own git state barely moves while subagents work in their own worktrees, so a purely fingerprint-gated checkpoint would go stale in the session that most needs a current one. The fingerprint lives in an HTML comment in the document, so this needs no sidecar state file and takes no lock.

### Outputs

- `~/.claude/handoffs/portable-handoff-<stamp>-<session>-checkpoint.md` — matches the glob the recorder already scans

Checkpoints older than 7 days are pruned. A canonical handoff written by `/end` is **never** a deletion candidate at any age — the `-checkpoint.md` suffix is what separates them.

### Prerequisites

- `git` — the hook exits 0 silently without it. `jq` is optional and affects only one line.
- `CLAUDE_HANDOFF_DIR` overrides the output directory (used by the tests)
- Run it by hand with `--stdout` to see what it would write without publishing

**Tests:** `.claude/scripts/tests/checkpoint-handoff.test.sh`, `portable-handoff-context.test.sh`, and `portable-handoff-publish.test.sh`

## spend-session-tracker.sh

Records the runtime model on a genuinely new Claude Code session start and metadata-only assistant-message usage at SessionEnd. Repeated provider-response snapshots and parent/child mirrors are merged by message ID in the report so usage is counted once; missing components remain unknown. Part of the spend telemetry pipeline (#710, repaired in #1877); pair with `spend-subagent-tracker.sh`.

Registered on **`SessionStart`** with a 5 s timeout and **`SessionEnd`** with a 30 s timeout. SessionEnd has a larger bounded window for incremental metadata-only transcript scanning.

**What it does:**

- Reads the `source` field from the `SessionStart` payload (`startup`, `resume`, `compact`, `clear`).
- **Only records on `startup` (or absent `source`)** — compact, resume, and clear fire inside an already-live session and must not inflate the thread count. An absent source is treated conservatively as startup for backward compatibility.
- Extracts `session_id` and the optional active `model` from SessionStart. The runtime model is recorded as actual with `session_start.model` provenance; an omitted model stays unknown.
- SessionEnd reads only assistant-message IDs, timestamps, model, and usage from the main transcript. A hashed per-session cursor checks file identity and boundary metadata, checkpoints incremental progress, and records the latest complete/pending scan status; message text, prompts, code, tool input, and credentials are ignored.
- Appends through the shared recorder. Legacy eight-column TSV rows remain readable; new rows carry `schema_version=3`, requested/actual model provenance, repo/session/worker/phase identifiers, per-field usage, and explicit unavailable cost/outcome fields. Explicit issue/PR correlation rows use the same writer.
- If the bounded log lock is busy, metadata rows are durably queued in a private pending directory instead of being silently dropped. The report displays queued writes and partial child cursors; `spend-telemetry-report.sh --resume-pending` explicitly drains the queue and resumes child cursors within a 20-second total budget.
- Always exits `0` and emits `{}` — never blocks the session.

**Observational-only.** Data produced here MUST NOT gate any agent decision or quota check (`safety.md` §"Anthropic Quota & Spend Authority").

**Shared library:** sources `.claude/hooks/lib/spend-telemetry-recorder.sh` for sanitization, session resolution, and the append write.

**Tests:** `.claude/hooks/tests/spend-telemetry-tracker.test.sh`

---

## pause-all-relay.sh

Carries a pause order to every thread it names: the repo-wide plain `/pause`, or the machine-wide `/pause --all` (Issues #2631, #2707).

- **SessionStart:** registers the session in `~/.claude/pause-all/registry/` under the hook-native `session_id` (the id `pause-launch-gate.sh` matches on), its working directory's origin repo, and the app's own id for the session (`CLAUDE_CODE_HOST_SESSION_ID`) when the hook's environment carries one; that id is how recorded lineage and a wake message find the session (Issue #2707). **SessionEnd** removes the entry.
- **UserPromptSubmit / PostToolUse:** registers a session that predates the hook, then, only when an open pause order (the machine-wide one, or the session's repo's own under `current.d/`) targets this session and its pause is not confirmed or resumed, tells the thread to run `pause-all.sh --apply`, its own `/pause` Steps 2–8, and `--confirm-stops` (every prompt while pending; once per order on PostToolUse).

Silent when no order is pending; fails open on any missing helper or bad payload. A thread with no further turn and no tool call is not reached — it stays not confirmed, and the gate `--dispatch` armed still blocks its launches. Mechanism: `.claude/reference/pause-all.md`. Tests: `.claude/scripts/tests/pause-all.test.sh`.
- **Repo-wide resume:** when a `/go-on --repo` resume order names this session and its pause from that order is still parked, tells the thread to run its own `/go-on`. A pending resume outranks a pending pause, so a thread told to resume is not told to pause again.

## spend-subagent-tracker.sh

Records assistant-message metadata from the `agent_transcript_path` on each `SubagentStop`. Part of the spend telemetry pipeline (#710, repaired in #1877); pair with `spend-session-tracker.sh`.

Registered on **`SubagentStop`** with a 5 s timeout.

**What it does:**

- Reads only `session_id`, `cwd`, `agent_id`, `agent_type`, and `agent_transcript_path` from the hook payload.
- Uses transcript `requestedModel` when available; otherwise treats an agent definition's frontmatter `model:` as a requested default with `agent_frontmatter_default` provenance. Actual model comes from each assistant transcript message's `model` field and is never filled from frontmatter.
- Reads assistant-message `id`, `timestamp`, `model`, and nested `usage` fields (`input_tokens`, `output_tokens`, `cache_read_input_tokens`, `cache_creation_input_tokens`). Missing fields remain blank and are reported against their own denominator.
- Appends one v3 metadata row per assistant message to `~/.claude/spend-telemetry.log`; replayed transcript reads are skipped by the cursor, and report-level event-key dedup remains a second guard. Missing transcript path creates an explicit unavailable event row.
- Cursor checkpoints keep private transcript-path/source metadata under `~/.claude/spend-telemetry-cursors/` (`0700` directory, `0600` files). Explicit refresh reuses the saved session/repository identity even if the recorded working directory is gone; it never borrows the report process session. A pending child scan can be resumed by the explicit bounded `spend-telemetry-report.sh --resume-pending` refresh; the normal report only shows the pending count.
- Always exits `0` and emits `{}` — never blocks the session.

**Observational-only.** Data produced here MUST NOT gate any agent decision or quota check (`safety.md` §"Anthropic Quota & Spend Authority").

**Shared library:** sources `.claude/hooks/lib/spend-telemetry-recorder.sh`.

**Reporting:** `bash .claude/scripts/spend-telemetry-report.sh [--days N]`

**Schema and caveats:** `.claude/reference/spend-telemetry-pipeline.md`

**Tests:** `.claude/hooks/tests/spend-telemetry-tracker.test.sh` and `.claude/hooks/tests/spend-telemetry-maintenance.test.sh`

## spend-task-tracker.sh

Records task IDs and creator/completer actor IDs from `TaskCreated` and `TaskCompleted` without storing task subjects or descriptions. Actor IDs do not imply worker assignment; only explicit correlation records establish that mapping. `TaskCompleted` is a lifecycle event only; it does not prove issue acceptance criteria or tests passed. The hook is non-blocking and shares the single recorder.

**Registration:** `global-settings.json` under `TaskCreated` and `TaskCompleted`.

**Tests:** `.claude/hooks/tests/spend-telemetry-tracker.test.sh`

---

## human-queue-capture.sh

Sends a thread's questions to the human queue instead of rendering them in the thread, while a live desk exists (Issue #1755). A **symlink** to `desk/hooks/capture.sh`; the code lives in `desk/` with the rest of the queue.

Registered on **`PreToolUse`** with matcher **`AskUserQuestion`** and a 15 s timeout.

**What it does:**

- Asks the store (`desk/bin/human-queue.sh control-status`) whether a live desk exists: a registered control session whose last tick is at most 15 minutes old (`live_desk_max_tick_age_min` in `desk/policy.json` overrides it).
- **No live desk:** does nothing; the menu renders as it always has. This is the state until the `/desk` session (#1779) registers and ticks, so the hook is inert at rollout.
- **Live desk:** writes each question as a Decision (`human-queue.sh add`, with the options, the recommended default, and the asking session as the return address). The desk's own session still sees its menu; any other session gets the call denied with `Queued as D-<n>. Print exactly: question D-<n> sent to human queue. Then proceed on your recommended default or park and wait for a wake-up.` followed by one sentence telling a parking thread to arm `phone-push-wait.sh` first (Issue #2291).
- Finds `HUMAN_QUEUE_DATABASE_URL` even when the app's environment lacks it: from an owner-only `~/.config/human-queue/database_url`, else a literal `export` line in the shell profile (read, never run). Never prints it.
- **Fails open:** any failure (no URL, store unreachable, CLI missing, timeout, bad input) allows the menu with one `human-queue-capture:` line on stderr. Always exits `0`.

**Contract:** [Capture hook](../../desk/docs/capture-hook.md). **Tests:** `desk/tests/capture-offline.test.sh` (offline, CI) and `desk/tests/capture.test.sh` (live, throwaway schema).

---

## question-leak-warn.sh

Nudges a thread that asked the operator a question in prose — the one leak `human-queue-capture.sh` cannot see (Issue #1778, `desk/DESIGN.md` 2.4). A **symlink** to `desk/hooks/question-leak-warn.sh`; it backs up the worker contract in `.claude/rules/human-queue.md`.

Registered on **`Stop`** with a 5 s timeout.

**What it does:**

- Reads the final assistant message: `last_assistant_message`, or, when the payload has none, the last assistant message in `transcript_path` (final 2 MiB, malformed lines skipped).
- A **question line** ends in `?` outside fenced code blocks (including one that opens a list item); headings, blockquotes, table rows (also nested in a list item), a bare URL, and punctuation-only lines never count. A **receipt line** contains `question D-<n> sent to human queue` (or the plural `questions D-<n>, D-<m> …`) outside a code fence or blockquote.
- When a question line has no receipt line after it, emits **one** `hookSpecificOutput.additionalContext` warning that quotes the line and names the fix: re-ask through `AskUserQuestion`; with a live desk, print the receipt and proceed on the default or park; with none, the menu renders.
- **Warn-only:** never `decision: "block"`. Stop context continues the conversation for one model request. A warning leaves a per-session marker directory in `$TMPDIR` that the turn's first Stop clears; a later Stop of the same turn (`stop_hook_active: true`) warns only if it can create that marker, so the hook warns at most once per turn and cannot loop — yet a turn another Stop hook continued is still checked.
- **Fails open:** no jq, bad input, an unreadable transcript — nothing printed. Always exits `0`. Needs no database.

**Contract:** `desk/hooks/README.md`, "The prose-question nudge". **Tests:** `desk/tests/question-leak-warn.test.sh`.

## stoppage-log.sh

Logs an unplanned work stoppage to the desk's private database (Issue #2292). A **symlink** to `desk/hooks/stoppage.sh`; contract and gates: `desk/docs/stoppages.md`.

Registered on **`Stop`** and **`UserPromptSubmit`** with a 10 s timeout each.

**What it does:**

- **Stop:** writes one entry (`human-queue.sh stoppage record`) only on an `issue-N-*` branch with no planned stop (`/pause`, `/end`, a declared leave time), nothing running or armed, and unfinished work. Any doubt means no entry.
- **Stop continued by another hook** (`stop_hook_active`): the entry the first Stop opened is withdrawn (`stoppage withdraw`, deleted rather than closed), then the real end is judged like any Stop.
- **UserPromptSubmit:** closes the thread's open entry with the idle time (`stoppage resume`); without an open marker it is one file test.
- **Fails open:** no jq, bad input, a database that is down or unmigrated — nothing printed, exit `0`. A down database keeps the entry under `~/.claude/desk-stoppages` and sends it later. Never writes to GitHub or to a repository file.

**Tests:** `desk/tests/stoppage-offline.test.sh`.

## unattended-question-guard.sh + unattended-digest.sh

Unattended mode (Issue #2283): while the operator has declared himself away (`unattended.sh on`), no menu opens and nothing waits on him.

- **`unattended-question-guard.sh`** (PreToolUse on `AskUserQuestion|mcp__ccd_session__start_session`, 15 s): while unattended, records each question of an `AskUserQuestion` call in the repo's questions file and denies the call with the receipt to print; denies `start_session` with a reason that says to use a sub-agent. Attended: prints nothing. When `unattended.sh is-active` cannot evaluate the away state (exit 21, issue #2706) it denies both tools with an `AWAY STATE UNKNOWN` reason, records nothing, and needs no `jq` to do so. Fails open only without `unattended.sh`. Tests also: `.claude/hooks/tests/away-state-unknown.test.sh`.
- **`unattended-digest.sh`** (UserPromptSubmit, 10 s): offers the local [saved-question menus](../reference/unattended-mode.md#saved-question-menus) once per eligible return. The text fallback injects every unresolved question on the operator's next message: a question stays listed until it is answered or dismissed (`unattended.sh answer|dismiss`, issue #2352), a question the session already saw in full this return is one summary line with a count, and the shown record is written only after the output was printed. Issue #2294: on an automated prompt it notices an expired presence window (`presence.sh expire`: one notice for all threads); on the operator's message after a window ran out it returns him (`presence.sh return`), lists every repo's unresolved questions first, and asks the presence dialog once after them. The guard also runs `expire` before deciding, and a window that ran out stays away handling until he speaks. A hook killed at any point before it prints loses nothing (`presence-windows.md` §Listing the saved questions); a failed return is reported to the model. Tests: `.claude/hooks/tests/presence-expiry.test.sh`, `.claude/hooks/tests/presence-delivery.test.sh`.

**Contract:** `.claude/reference/unattended-mode.md`. **Tests:** `.claude/hooks/tests/unattended-mode.test.sh`.

## quota-reserve-guard.sh + quota-reserve-turn.sh

Pause autonomous work on a Claude account that is nearly out of weekly allowance (issue #1863). Detail: `.claude/reference/quota-reserve.md`.

- **`quota-reserve-turn.sh`** (UserPromptSubmit, 5 s): records whether the turn was started by the owner or by an automated event. Writes a small per-session record; never blocks.
- **`quota-reserve-guard.sh`** (PreToolUse, no matcher, 5 s): when the account this session runs on is at or above the threshold (95% default, from the provider's own reading), blocks launches and any subagent or automated-turn tool call beyond reads and the harness's bookkeeping scripts. The owner's interactive turns keep working: only launches are blocked there. A fresh marker with nobody in reserve costs one `grep` and one `stat`.
- **Fails open:** no marker, a stale marker, an unknown reading, an unreadable account file, or a missing script all allow the call.

**Tests:** `.claude/hooks/tests/quota-reserve-hooks.test.sh`.

## issue-claim-guard.sh

Blocks starting work on an `issue-N-*` branch unless the claim verdict for issue N is `mine` (Issue #2287). It acts only on positive evidence: a creating command (`git worktree add -b|-B`, `git checkout -b|-B|--orphan`, `git switch -c|-C|--create|--orphan`, `gh pr create` on the current branch, `--head`, or a switched-to branch) whose literal branch name contains `issue-<digits>`. Command words are recognised by basename (`/usr/bin/git`, `/opt/homebrew/bin/gh`) behind `command`, `env`, `VAR=x`, `!`, `if`/`then`/`do`-style keywords or a `(`/`{` group; a `cd` inside `( … )` ends with the subshell, and the string given to `bash`/`sh`/`zsh -c` or `eval` is analysed too. Plain switching to an existing branch is not checked (outside the acceptance criterion). Heredoc bodies, comment lines and text that merely mentions git are ignored; dynamic names (`$X`, globs, `-` or `$(...)` in a cd or -C path) are allowed except that a literal `issue-N` branch behind an unresolvable directory fails closed (GUARD FAILED). Holder candidates, in order (Issue #2366): a literal `CLAUDE_CLAIM_HOLDER=VALUE` on the command itself (a prefix, after `env`, or an earlier `export` in the same command; values with `$`, backticks or `$(...)` are never candidates), the hook environment's `CLAUDE_CLAIM_HOLDER`, `CLAUDE_SESSION_ID` (else the hook payload's `session_id`), the holder recorded at claim time in session state (`.repos["<owner/name>"].pipelines["<N>"].claim_holder`, under the target repo's key and the checkout's own key), this worktree's Form A receipt (`chip-claim-receipt.sh read`), and the helper default. Any `mine` allows; a failed session-state read blocks with GUARD FAILED unless another candidate reads `mine`. One target repository per check: a literal `--repo`/`-R`/`--repo=`/`-ROWNER/REPO` on `gh pr create` (or gh's global `-R`), else a literal `GH_REPO` prefix or earlier `export` (`[HOST/]OWNER/REPO` or a URL), else the repo the helper reports; a target that is present but not a literal (a variable, a command substitution) blocks and never falls back to the checkout's repo, and so does any target on a host other than github.com (an `-R HOST/OWNER/REPO` or `GH_HOST`), because the helper reads github.com claims only; it is passed to every helper call, keys the 60-second positive cache and the override file, and recovery text omits `--repo` when it stays unknown. A `claimed` block is classified from the helper's claimant evidence: **not visible from this checkout** (the claim is this account's checkout-default holder of a sibling worktree: the message names that worktree, prints an `export CLAUDE_CLAIM_HOLDER='<derived token>' && ` retry prefix and a `session-state.sh --set` alternative, and says to stop if this worker did not claim from there), **holder not visible** (this account and device, no matching checkout: retry with your own captured holder, never the marker's), or **another worker holds it** (unchanged; only the user can allow). A supplied command-local holder that does not match says so. A claim in the same command as the guarded one does not count (the hook runs first); the unclaimed message says to run it separately. Helper missing, helper faults and unreadable output block with GUARD FAILED, and so does a missing helper for an identified issue (Claude threads stop: start nothing). Override: `~/.claude/issue-claim-overrides/<owner>__<repo>/<N>` contains the creation time in epoch seconds (`date +%s > FILE`, written only after the user names the issue in chat). It lets one CLAIMED issue through for that repo and number, expires after 4 hours, and any other content does not allow. Tests: `.claude/hooks/tests/issue-claim-guard.test.sh`. It is not visible to the session's EnterWorktree tool, which is not a Bash call.

## runner-downtime-wake.sh

At SessionStart, an outstanding private runner-downtime receipt triggers a check for a newer macOS wake or boot. The hook clears that machine’s signal after a return and retries at a later session when GitHub is unavailable. See [planned runner downtime](../reference/runner-downtime.md#return).

## touched-tests-gate.sh

Runs the test suites a change affects before a worker may finish (Issue #2808). Registered on **SubagentStop** only: a parent's Stop fires every chat turn, so it is left out to keep chat fast (the script still handles a Stop payload if you register it). The changed paths are `git diff --name-only <merge-base>` plus untracked files, so uncommitted work counts. The repo's own `.github/scripts/select-hook-tests.sh` picks the suites, and `run-hook-tests.sh` / `run-python-tests.sh --only-file` run them. A failing run exits 2 with the failing suite names and the tail of their output on stderr; the runners' exit codes never pass through, and a runner error (usage, discovery, internal) never blocks.

**Bounded.** At most 2 consecutive blocks per agent (`CLAUDE_TOUCHED_TESTS_MAX_BLOCKS`); the last block asks for a `TESTS_UNRESOLVED:` line in the exit report, and the next stop is allowed and logged. A wall-clock cap (`CLAUDE_TOUCHED_TESTS_CAP_SECS`, default 60) covers selection and both runs. The hook never runs the full suite: a selector answer of `ALL`, an estimate over the cap (from `.github/hook-test-weights.tsv`), or the cap being reached mid-run records "deferred to CI" and allows the stop. A suite whose recorded weight is over the cap is left to CI. The selector lists every python module for every change, so locally only a module that is a changed path or names a changed file's basename runs.

**Silent** for read-only agents (researcher, Explore, Plan, silent-failure-hunter, claude-code-guide, statusline-setup), an empty or docs-only diff, a session `execution-pause.sh` reports paused or ended, an `OUTCOME: exhaustion` or usage-limit stop, a repo without the selector, and `CLAUDE_TOUCHED_TESTS_DISABLE=1`. Results are cached under HEAD + merge base + dirty-tree hash in `~/.claude/touched-tests/`, so a repeated stop does not rerun; deferrals and stand-downs go to `~/.claude/logs/touched-tests-gate.log`. CI stays the full-suite backstop. Tests: `.claude/hooks/tests/touched-tests-gate.test.sh`.
