# Diagram: Hook lifecycle (this repo)

```mermaid
sequenceDiagram
  participant U as User
  participant CC as Claude Code
  participant H as Hooks
  CC->>H: SessionStart
  Note over H: session-start-sync.sh, spend-session-tracker.sh, pause-all-relay.sh, background-task-reap.sh (proven-dead pids and exit markers only), dev-server-sweep-hook.sh --report
  U->>CC: prompt
  CC->>H: UserPromptSubmit
  Note over H: timestamp-injector.sh, stale-worktree-warn.sh, issue-prefix-nudge.sh, skill-command-tracker.sh, pause-all-relay.sh, fresh-thread-nudge.sh, background-task-reap.sh (task notifications)
  CC->>H: PreToolUse
  Note over H: worktree-guard.sh, env-guard.py, config-protection.py, script-bypass-detector.sh, human-queue-capture.sh
  CC->>H: PostToolUse
  Note over H: edit-syntax-check.sh (Edit|Write|MultiEdit|NotebookEdit), post-merge-pull.sh, polling-backoff-warn.sh, skill-usage-tracker.sh, silence-detector.sh, bgwork-ceiling-arm.sh, babysit-tick-watchdog.sh, pause-all-relay.sh
  CC->>H: SubagentStop
  Note over H: checkpoint-handoff.sh, spend-subagent-tracker.sh (assistant metadata only), background-task-reap.sh (subagent in-flight list), dev-server-sweep-hook.sh --stop
  CC->>H: TaskCreated / TaskCompleted
  Note over H: spend-task-tracker.sh (IDs only)
  CC->>H: PreCompact
  Note over H: pre-compact-preserve.sh
  CC->>H: PostCompact
  Note over H: post-compact-reconcile.sh
  CC->>H: Stop
  Note over H: silence-detector-ack.sh, bgwork-ceiling-guard.sh, trust-flag-repair.sh, dirty-main-warn.sh, skill-usage-snapshot-hook.sh, question-leak-warn.sh, background-task-reap.sh (runtime in-flight list)
  CC->>H: StopFailure (matcher: rate_limit)
  Note over H: usage-limit-record.sh
  CC->>H: SessionEnd
  Note over H: spend-session-tracker.sh (assistant metadata only), pause-all-relay.sh, dev-server-sweep-hook.sh --stop
```

**`statusLine` is deliberately absent from this diagram.** It is a settings surface, not a hook event — Claude Code runs it from the interactive render loop on a timer, not from the event dispatcher — so it has no place in an event sequence. It is nonetheless *deployed* like a hook (same placeholder path, same `register-hooks.py` resolution). Give it its own box if this stub ever grows a config-surface diagram; do not add it as an event here. See ARCHITECTURE.md "Status Line" (#779).

The silence machinery straddles both events twice over (#803). `silence-detector.sh` / `silence-detector-ack.sh` cover silence *within* a turn; `bgwork-ceiling-arm.sh` / `bgwork-ceiling-guard.sh` cover silence *after* one ends, which is the case no PostToolUse hook can see — a thread waiting on a subagent makes no tool calls. The arm hook advises; only the Stop hook enforces, by returning `decision: block` so an unarmed turn cannot end. See `.claude/reference/bgwork-ceiling.md`.

`edit-syntax-check.sh` is the lint-on-edit layer (Issue #2807). After an Edit, Write, MultiEdit or NotebookEdit it checks the written file by type: `bash -n` (plus `shellcheck -x -S error` when installed) for shell, an in-memory `compile()` for Python, a parse for JSON. A failure exits 2, which is the PostToolUse exit code that feeds stderr back to the model; exit 1 would never reach it. It passes silently on clean files, other types, zsh/fish/ksh scripts, JSON-with-comments files named `.json` (`tsconfig*.json`, `jsconfig*.json`, `devcontainer.json`, `.devcontainer.json`, anything under `.vscode/`), and whenever a checker is missing, times out (`EDIT_SYNTAX_CHECK_TIMEOUT`, default 5 s), has no bounded runner (perl, `timeout` or `gtimeout`) or fails on its own (a shellcheck exit other than 1, an unexpected Python compile error). Silence therefore does not prove the file was checked. Edits made through Bash (`sed -i`, heredocs) are not seen.

Skill telemetry straddles two of these events (#584): `skill-command-tracker.sh` catches user-typed slash commands at UserPromptSubmit — they arrive pre-expanded and never produce a `Skill` tool call — while `skill-usage-tracker.sh` catches model-initiated calls at PostToolUse. Both write through `.claude/hooks/lib/skill-usage-recorder.sh`, which dedupes so an invocation seen by both paths still counts once. See `.claude/memory/skill_usage_telemetry.md`.
