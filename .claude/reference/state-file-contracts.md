# State File Contracts — Scoping, Locking, Migration, Types

Expanded mechanism and rationale for `~/.claude/session-state.json` and `~/.claude/handoffs/`. The binding rules live in `.claude/rules/handoff-files.md`; this file carries the "why it works this way" detail that does not need to be in the auto-loaded corpus.

Canonical contracts are the script headers themselves — `session-state.sh --help`, `handoff-state.sh --help`, `state-lock.sh` header. When this file and a script header disagree, the header wins.

## Epic binding (issue #2584)

`/pm epic #N` stores one slot per session at `.repos["<owner>/<name>"].epics["<session>"]`. The session id is `CLAUDE_SESSION_ID`, else `CLAUDE_CODE_SESSION_ID`. Empty, `default`, `null`, a character outside `[A-Za-z0-9_.:-]`, or both variables set to different values is no usable id, and that call writes nothing.

Writers use `session-state.sh --cas` on the slot plus `--expect-at` on the `epics` map and on the legacy `.epic` value, so a lost race retries the read and never overwrites a slot it did not observe. A compare-and-set that still loses after the retries is exit 7. A second session that already holds the same number is exit 8, before any parent-body edit.

`unbind` writes `{number:null, cleared_at}`. `takeover` writes `{number:null, released_at, released_to}` on the foreign slot and the active slot on the caller, in one compare-and-set of the exact JSON the operator was shown. Age never authorizes a takeover. If that JSON is no longer the live slot, the call writes nothing.

The legacy `.epic` value is read-only evidence. A claim of the same number migrates it in that same compare-and-set (`migrated_from:"legacy"`, legacy set to null). Any other claim leaves the bytes as they were. A continuation path with no slot of its own pauses on an active legacy value (`legacy-pending`) instead of widening to the backlog.

`refill.scope` stays per repository. It is a human narrowing and is intersected with each session's own open children.

## Repo scoping (issue #638)

Session state lives at `.repos["<owner>/<name>"].prs["<N>"]` rather than a flat `prs` map. For the full resolution-priority narrative and migration behavior, see the `session-state.sh --help` header (REPO SCOPING section). The short form:

1. an explicit `--repo owner/name`
2. `$CLAUDE_SESSION_REPO`
3. the origin remote of the current working directory

Entries that predate scoping and cannot be attributed land under `_unknown`. Account-level fields (Greptile daily budget, CodeRabbit hourly consumption) stay global — they are per-account quotas, not per-repo state.

### Polling-gate scope resolver boundary (issue #971)

`.claude/scripts/lib/pr-scope-resolver.sh` is the single home for the repo-identity
and per-PR scope-resolution seam used by `polling-state-gate.sh`. The entry point
still owns argument parsing, mode dispatch, and the `--repo` / `--root-repo` /
inherited `$CLAUDE_SESSION_REPO` precedence override; it hard-fails if the library
cannot be sourced so the correctness-sensitive logic cannot drift into a fallback
copy.

The library preserves two mechanisms because they answer different questions:

- `resolve_pr_scope()` decides **which state lane to read**: the active repo's
  `.repos["<owner>/<name>"]` lane, then legacy `_unknown`, never another named
  repo that happens to hold the same PR number (issue #638).
- `repo_identity()` and `validate_root_match()` decide **whether the invoking
  checkout may act on that lane** by comparing normalized repo identity and the
  per-PR `owner_repo` / `root_repo` fields (issue #647).

All state reads in this library go through `session-state.sh`; it never opens or
writes `session-state.json` or handoff JSON directly. State mutation remains with
`session-state.sh`, handoff mutation with `handoff-state.sh`, and polling watermark
mutation with `poll-watermarks.sh`, preserving each helper's lock and path
contract.

### Polling-gate protection against inherited scope leakage (issue #967)

`polling-state-gate.sh` resolves the invoking checkout before applying that
general helper precedence. Without an explicit `--repo`, a checkout whose
`origin` yields a real `owner/repo` replaces any inherited
`$CLAUDE_SESSION_REPO`, then re-exports the resolved identity so
`session-state.sh`, `poll-watermarks.sh`, and later child helpers all agree. An
inherited value is retained only as a supply-only fallback for an origin-less
checkout (or another checkout that cannot identify itself). An explicit
`--repo` remains a declaration and is refused when it contradicts the invoking
checkout. `statusline.sh` established the earlier instance of defending reads
from stale inherited repo scope; the gate keeps the fallback because it also
supports origin-less checkout operation.

This prevents new writes from landing in the wrong scope; it does not migrate
old entries. `session-state-audit.sh --apply --reattribute` remains the
downstream housekeeping command for entries that can be identified under
`_unknown`; `--apply --prune` handles old closed entries once they meet its
retention and notes safeguards. Neither operation moves an active entry out of
an already named but incorrect scope, so that case still requires targeted
correction rather than being part of this gate fix.

Issue #655 addressed a distinct, earlier occurrence of the "resolve by PR
number before scoping" anti-pattern by moving handoffs into per-repo
directories. No handoff change is required for issue #967. This repository,
`auerbachb/claude-code-config`, is the source of the gate scripts, so the fix
belongs here even though the faulty behavior was first observed from another
repository.

## Scope-key case normalization (issue #704)

The `.repos["<owner>/<name>"]` key is **always lowercase**, and handoff directories `~/.claude/handoffs/{owner}/{repo}/` follow the same contract.

Three independent code paths derive this key:

- `session-state.sh` — `repo_key_from_remote_url()` and `resolve_repo_key()`
- `polling-state-gate.sh` via `lib/pr-scope-resolver.sh` — `repo_identity()`
- `handoff-state.sh` — the path resolver

Before #704 each normalized differently, so a mixed-case remote URL (`AuerbachB/Skingod`) and its lowercase form (`auerbachb/skingod`) mapped to two different scopes — the same PR appeared to be two PRs depending on which script wrote last. All three now share one normalizer, `lib/repo-normalizer.sh`.

Every live key was already lowercase when the normalizer landed, so the change is backward-compatible with no migration step.

## Invoking-repo scope (issue #687)

Orchestration skills read repo-scoped projections via `session-state.sh --session-view`. Using `--get .` instead aggregates every repo in the state file, which leaks other projects' PRs into a status table or, worse, into a merge decision.

Cross-repo reporting is opt-in: `--session-view --all-repos`. Write operations (merge, rebase, close) against a PR outside the invoking repo are never permitted, regardless of projection.

This is the repo-dimension analog of the authorship guard (`.claude/reference/authorship-guard.md`, issue #733): scope by *where*, scope by *whose*.

## Write locks (issues #639, #682)

`state-lock.sh` implements mutual exclusion with a portable `mkdir`-based lockdir. For the full rationale, see the `state-lock.sh` header (WHY mkdir AND NOT flock(1) section).

- **#639** — `session-state.sh` serializes all reads and writes through it. `greptile-budget.sh` and `cr-review-hourly.sh` share the same library, so budget accounting cannot race an orchestration write.
- **#682** — handoff writes go through `handoff-state.sh`, using the same lock library.

Both exit **6** on lock timeout; the caller retries. Locks whose holder process has died self-heal on the next acquisition attempt rather than wedging the session.

The reason inline `jq … > tmp && mv tmp` is banned is that it is atomic with respect to the *file* but not with respect to the *lock* — it will happily clobber a concurrent writer's siblings.

**Timeout diagnostics and the bounded deadline (issue #2433).** `CLAUDE_STATE_LOCK_TIMEOUT` is a real upper bound — it is checked after a failed parent-directory creation and after every failed stale-break attempt, not only after a lost `mkdir`. The exit-6 message is one line and always names a holder: `held by pid <pid> on <host> (cmd …, held Ns)`, `last observed held by pid … on … (Ns ago)`, or `held by pid unknown on unknown (<reason>)`. Forms whose reason ends `not contention` mean the lock could not be created at all (unwritable directory, missing parent) rather than that someone holds it. The waiter's own identity is never reported. Forms and wording: the `state-lock.sh` header (BOUNDED DEADLINE AND TIMEOUT DIAGNOSTICS). `pause-launch-gate.sh` classifies on these forms to report *lock-busy* separately from *paused* and *unavailable* (`.claude/hooks/README.md`).

**`--migrate` is locked (issue #2433).** `session-state.sh --migrate` reads, migrates and compares under the state lock, and rewrites only when the migrated document differs (ignoring `last_updated`). A no-op migration — the normal case for the call `session-scheduling-reconcile.sh` makes on every startup — leaves the file's bytes and mtime alone. `--dry-run` stays lock-free and read-only.

**Lock asides (issue #2402).** Release and stale-break rename the lock to `<state>.lock.rel.<pid>-<n>` / `<state>.lock.stale.<pid>-<n>` and then delete it; a process killed in between leaves the aside forever. `state-lock-sweep.sh` (inventory by default, `--apply` to remove, `--state-file` repeatable for other lock scopes such as handoffs) removes only exact-name, same-user, non-symlink directories older than an hour that hold nothing but regular `owner` / `.owner.*` files — file by file from inside the directory, then `rmdir`, re-validated just before deletion (same physical path, same inode, still old enough, so a name swapped for a symlink or a replacement directory is refused) and never removed by its own name: the emptied directory is renamed into a fresh private `<state>.lock.sweep.*` tombstone and `rmdir`'d only if the tombstone entry is still the validated inode, so a same-name replacement created at any moment is left in place (a mismatch is renamed back and reported; a sweeper killed mid-removal can leave an empty tombstone, which is harmless); everything else is retained with a reason. Safe without proving the fleet quiet: an aside is no longer a lock and nothing reads it, and a releaser deleting the same aside concurrently is benign. `session-start-sync.sh` runs it detached with `--apply --quiet` on every session start (output to `<state>.sweep.log`; `CLAUDE_STATE_LOCK_SWEEP_AUTO=0` disables it). It never touches acquire or release.

## Compaction (issue #2433)

Every locked writer rewrites the whole file, so size is lock-hold time. `session-state-compact.sh` keeps the file small by moving provably old entries into a local archive, in one jq pass under the shared lock. It is offline (local evidence only); the GitHub-backed `session-state-audit.sh --prune` remains the separate, explicit tool.

| Category | Eligible when (defaults) | Always retained |
|---|---|---|
| `.repos[R].prs[N]` | newest valid ISO-8601 timestamp anywhere in the entry (offsets applied) is older than 30 days (`--pr-age-days`) | `babysit.active == true`; non-empty `wrap_sweep.needs_decision`; PRs named by the `.pr` of an agent the age rule keeps (the session view attributes agents through them); no valid timestamp at all |
| `.repos[R].background_tasks[i]` | terminal status (`done`, `abandoned`, `rearmed`) and `updated_at`/`started_at` older than 3 days (`--task-age-days`); `stopped`/`failed` only past the 30-day PR window (`/end-resume` lists them as recoverable work) | every non-terminal status (`running`, `stopping`, `stop_failed`, `rearming`) — age never converts a possibly-billable task; `stopped`/`failed` younger than 30 days; no timestamp |
| `.active_agents[ID]` | `last_seen_at`/`launched` older than 7 days (`--agent-age-days`) | agents whose `.pr` names a PR entry the age pass kept; no timestamp |
| `.polling_failures`, `.polling_backoffs` | beyond the newest 100 items (`--history`) | the newest 100 |
| `.repos[R]` | only once compaction left nothing but an empty `prs`/`background_tasks` | anything else in it |

Everything else — `execution_pauses`, `.pauses`, legacy `.pause`/`.suspend`, `tasks`, `pipelines`, `rounds`, unknown keys — is never touched. `_unknown` and legacy scopes get the same age rules; compaction never re-attributes or migrates. Thresholds also read `CLAUDE_STATE_COMPACT_{PR,AGENT,TASK}_AGE_DAYS` and `CLAUDE_STATE_COMPACT_HISTORY`.

**Size cap.** After the age pass, if the estimated file size is still above `CLAUDE_STATE_COMPACT_SIZE_CAP` (default 2 MiB, `--size-cap`), further eligible-category items (unprotected PRs, terminal tasks) are archived oldest first until it fits. Agents are never size-archived: one the age pass kept may still be live. Sizes are UTF-8 bytes, and the candidate's real pretty-printed size is re-measured; while it is still over the cap the size pass re-plans against a cap lowered by the overshoot (bounded). Protected and undated items are never archived; `--check` and `--apply` report what remains.

**Apply contract.** Lock → validate one top-level object → one jq pass producing the candidate and every removed item with its JSON path → nothing eligible: release, no rewrite, `last_updated` untouched → validate (one object; everything outside the touched categories byte-equal; field-type contract) → archive → `state_lock_commit`. A failed validation writes no archive; a failed commit removes the archive it just wrote (nothing was committed), so repeated failures cannot grow the archive. Failures are reported, never retried silently. Exit codes: 0, 2 usage, 3 missing, 4 invalid, 5 write failure, 6 lock.

**Archive.** `~/.claude/session-state-archive/` (mode `0700`), one `compact-<state-file-name>-<cksum of its full path>-<id>.json` per run (mode `0600`): `{compaction_id, compacted_at, state_file, trigger, items:[{cat, path, container, ts, value}]}`. The newest 30 files per state file are kept (`CLAUDE_STATE_COMPACT_ARCHIVE_KEEP`); retention never touches another state file's archives (it deletes only archives whose `state_file` names this exact path; `<id>` leads with a microsecond UTC stamp, so name order is age order). There is no restore command. To restore by hand, hold no session open, then for an `object` item set `getpath(path)` back to `value`; for an `array` item append `value` to the array at `path[:-1]` — for example with `jq --slurpfile a <archive> 'reduce $a[0].items[] as $i (.; if $i.container == "array" then setpath($i.path[:-1]; (getpath($i.path[:-1]) // []) + [$i.value]) else setpath($i.path; $i.value) end)'`, writing the result through a temp file while no writer runs.

**Triggers.** Both are detached and never wait; neither touches a launch-critical path.

- *Post-write size check* — `session-state.sh` `--set`/`--cas`/`--migrate`, after a successful commit **and** after releasing the lock: if the file is larger than the size cap, no compaction is running (a `<state>.compact.run/` guard younger than 10 minutes; an older one is left for the compactor to reclaim), the last successful run (`<state>.compact.stamp`) is older than `CLAUDE_STATE_COMPACT_MIN_INTERVAL` (600 s) and the last attempt (`<state>.compact.attempt`) older than `CLAUDE_STATE_COMPACT_ATTEMPT_INTERVAL` (60 s), it starts `session-state-compact.sh --apply --lock-timeout 5` with output to `<state>.compact.log`. Never inside an inherited lock (`CLAUDE_STATE_LOCK_HELD`) and never from the compactor (`CLAUDE_STATE_COMPACT_RUNNING`).
- *Session-start cadence* — `session-start-sync.sh`, after the config-sync lock is released, for every `source`: when the stamp is absent or older than `CLAUDE_STATE_COMPACT_CADENCE_SECS` (86400), it starts `--apply --if-due <cadence>`.

A run that cannot take the lock exits 6 and leaves the stamp alone, so the next trigger retries. `CLAUDE_STATE_COMPACT_AUTO=0` disables both triggers. The stamp, guard, attempt and log files live next to the state file, never inside it.

## `HOME` unset — exit 8 (issue #1434)

`session-state.sh` and `reviewer-of.sh` resolve their state file from `$HOME`. When `HOME` is unset there is no state file to resolve, so both exit **8** with a single named stderr line (`HOME is unset; cannot resolve ~/.claude/session-state.json`) instead of aborting with bash's `HOME: unbound variable` under `set -u`. `silence-watchdog.sh` and `script-usage-report.sh` use the same code for the same condition on their own `~/.claude` paths.

Like the lock-timeout **6** above, 8 is a fresh number rather than an overload of the existing 2–7 vocabulary, so a caller can tell "no HOME in this environment" from a usage error (2) or a genuine I/O failure (5).

Two properties callers can rely on:

- **Cheap paths never require `HOME`.** `--help`, every usage error, and `session-state.sh --repo-key` answer before the guard — none of them open the state file. Exit 8 means a mode that genuinely needed `~/.claude` was reached.
- **No fabricated paths.** There is deliberately no `${HOME:-}` fallback anywhere on a load-bearing path: an empty default would produce root-anchored `/.claude/...` paths and strew state at the filesystem root — the stray-file hazard issue #1430 removed. The guard fails fast instead. The non-load-bearing usage-telemetry append is separate: it is skipped entirely when `HOME` is unset, and never changes any script's exit contract.

Pinned by `.claude/scripts/tests/unset-home-contract.test.sh` (all four scripts) and the unset-`HOME` block in `session-state.test.sh` (per-mode).

## Scoping is not retroactive (issue #651)

Adding scoping did not rewrite entries already on disk. Legacy entries lacking `owner_repo` / `root_repo` stay in `_unknown`, where they still collide in `infer-pr.sh` and `pr-state.sh` candidate lists.

Repair with `session-state-audit.sh --apply --reattribute`, which moves entries into their correct scope by matching HEAD SHA. `--prune` additionally drops entries whose PRs are merged. The audit backs the file up first, holds the write lock for the duration, and re-checks integrity afterward.

## Field-type contract (issues #625, #1283)

`session-state.sh` enforces JSON types on known fields:

- a `--set` **or `--cas`** carrying the wrong type exits **4** and leaves the file unmodified
- a `--get` against a corrupted field warns and returns a type-appropriate safe default

Both write paths run the identical check, through one shared
`enforce_field_type_contract()`, against the candidate document and before the
atomic `mv` — so no value is acceptable through one path and rejected through
the other (issue #1283 closed that gap; `--cas` previously skipped the check
entirely). For `--cas` the check runs only after the compare succeeds, so a
type violation (**4**) stays distinct from a lost race (**7**).

Since issue #1445 one invocation may carry a `--cas` **and** `--set` writes
together; they land in one jq pipeline under the one lock hold, and the compare
gates all of them — a mismatch writes nothing, the accompanying `--set` values
included, and still exits **7**. The two codes stay ordered: the compare runs
first, so a lost race exits **7** before the companion assignments are built or
type-checked at all. Once it succeeds, every assignment (the CAS target and each
composed `--set`) is built by the same `add_write_assignment()` helper, so the
type contract reaches all of them: one wrong-typed companion rejects the whole
invocation with **4** and leaves the file unmodified.

The most common way to corrupt a field is passing a raw jq filter as a `--set` value — the string is stored literally instead of being evaluated. Evaluate first, then pass the resulting scalar.

`handoff-state.sh` has no field-type schema, so it cannot run the check above. It does refuse the clearest form of that same mistake (issue #1357): a `--set` value that starts like a jq path expression, carries a jq operator, **and** compiles as a jq program exits **4** with the file unmodified, rather than silently clobbering the field with the expression's source text. A value that misses any one of those three signals is still stored verbatim as a string — prose, SHAs, paths and URLs keep working. A value containing `#` or `;` skips the compile probe outright and stores as a string: either character can carry the value past the probe's terminator and get its tail executed during what is meant to be a compile-only check (a `#` comment swallowing the terminator, or a trailing unterminated `def` absorbing it), so the guard declines to judge those rather than risk running them. `--append` is deliberately outside that guard: its values are array elements and cannot overwrite a prior value. The script header stays the canonical contract.

### Update-only writes — `--require-existing` (issue #1603)

`--set` and `--append` seed a record from `{}` when the target is absent. That is deliberate and stays the default: it is what makes a genuinely new record cheap to build. It is also the wrong behaviour for an *update*, because a handoff has a legitimate terminal state — Phase C merges, the parent deletes the record, and there is no next phase to read one. A write that arrives after that deletion does not fail; it recreates the file holding only the key it wrote. The result is a plausible-looking lie: a record for a merged PR with a null `phase_completed`, which a resumed parent, `/go-on`, `/pm-clean`, or a post-compaction sweep reads as "Phase A never completed" rather than "this PR is done" (observed 2026-09-02, auerbachb/skingod PR #3818).

So every caller whose write is an update passes `--require-existing`, and only a creation may seed. The check runs **under the lock**, which is why a caller's own `[[ -f … ]]` test is not a substitute — `polling-state-gate.sh`'s `head_sha` refresh chooses its branch outside the lock and can be overtaken by the deleter between the test and the write. The refusal is exit **3**, nothing written.

Exit 3 is not an error to route around. It says the record is gone, which after a merge is correct — the caller confirms the PR's state (`gh pr view <N> --json state`) and reports the outcome rather than recreating the record. Current update call sites: the Phase B block in `.claude/agents/phase-b-reviewer.md` and its twin in `.claude/skills/subagent/SKILL.md`, `dismiss-stale-bot-changes.sh`'s `stale_bot_reviews_dismissed` append (PR #1423), and the `head_sha` refresh above. Phase A's `--create`, `polling-state-gate.sh`'s checkpoint `--create`/`--repair`, and `handoff-migrate.sh` are creations and stay flagless. `.claude/scripts/tests/handoff-scoping.test.sh` §19 pins that split.

The `_field_types.top_level` and `_field_types.pr_nested` maps in
`session-state-schema.json` are the single source of truth for which fields are typed and what
each type is. `session-state.sh` and `session-state-audit.sh` load those maps at runtime; their
headers describe the mechanism without carrying a second field inventory.

The remainder of `session-state-schema.json` is the canonical representative state document. It
keeps field shapes, compatibility examples, and lifecycle vocabulary next to the type contract.
Focused tests may assert important values in that representative document—for example, Monitor
identity and teardown semantics in `scheduling-primitive-alignment.test.sh`. It is intentionally
not a disposable sample.

### Adding or changing a session-state field

1. Add the field to `_field_types` only when `session-state.sh` must enforce a specific JSON type.
   Untyped fields need no schema-map edit and remain forward-compatible.
2. Update the representative document when the field's shape is part of the cross-agent contract.
3. Add or update a focused alignment test when a lifecycle term, identity pair, or related group
   of fields must change together.
4. Document rationale and migration detail here. Do not copy the complete typed-field list into a
   script header, rule, skill, or another reference file.

`usage_horizon.reading.anchors` (issue #2376) is an additive, untyped sub-field. A reader that
does not know it ignores it, and the next `--observe` replaces the whole `usage_horizon` object,
so there is nothing to migrate. A reading written without it is matched on `session_id` alone.

Sub-shape documents may explain their own state machines without becoming schema owners.
`merge-sequencing.md` owns merge-hold behavior, and `/babysit-pr` owns its Monitor lifecycle; the
JSON field names and enforced types remain authoritative in `session-state-schema.json`.

#### Worked example: `.repos["<key>"].leave` (issue #1525)

The declared-leave-time block exercises every branch of the procedure above, including the one that
is most often got wrong — step 1's *only when*:

1. **No `_field_types` entry.** The runtime contract loads `top_level` and `pr_nested` only, and
   `pr_nested` applies to entries under a repo's `prs` map. A repo-scoped sibling like `leave` (or
   `day`, or `pause`) is therefore **unvalidatable today**, so adding keys for it would be inert
   decoration that reads like a guard. Widening enforcement to repo-scoped blocks is a change to
   `session-state.sh`'s contract, not a schema edit.
2. **Representative document updated**, because the shape is a cross-agent contract: `/leave-by`
   writes it, `/pause` Step 2 and `/pause-resume` Step 5 tear it down, and `/subagent` Step 7 reads
   its sibling `.window`. The `_leave_comment` carries writer, lifecycle, and the staleness rule.
3. **Alignment test added** (`leave-time.test.sh`), because the identity pair
   `winddown_task_id` + `winddown_generation` must change together — the same reason
   `_auto_wake_comment` pins its pair.
4. **Rationale here and in `leave-time.md`.** Notably `leave.deadline_epoch` is present and
   permanently `null`: the deadline lives once, in `.window.deadline_epoch`, and the null field is
   the signpost that says so. A reader who finds a number there is looking at corruption, not at a
   second source of truth.

#### PM run receipts

`pm-run-receipt.sh` owns `.repos["<key>"].pm_receipts["<session>"]`.
It keeps up to 20 recent receipts per repo, with one latest invocation per
known dispatcher. A start compares and updates the repo's receipt map under
the state lock.
A step write compares the exact `run_id` and an absent finish stamp in the
same transaction, preserving marks for other steps. An invocation with no
session ID uses its run ID as the slot key and prints a diagnostic at start.
Readers use the explicit repo path outside `--session-view`.
Reasons are bounded and single-line. Keep secrets out of reasons because the
state helper logs writes. A missing mark means the outcome was unrecorded.
The common exit seals the run before rendering it.

#### Round membership: `.repos["<key>"].rounds["<session>"]` (issues #1604, #1712)

The old repo-level singleton prevented write races but still let a second
session replace an unchanged, active foreign round. New dispatchers own separate
session slots; no stale or absent heartbeat authorizes a foreign overwrite.

1. No inert `_field_types` entry: enforcement covers `top_level` and `pr_nested`,
   not these repo siblings. The writer and reader validate the records they use.
2. `/subagent` Step 7.0 self-compares its whole slot before writing; same-set
   re-entry keeps `dispatched_at`, and reordering updates members without moving
   that clock. A missing/ambiguous session identity records nothing, visibly.
3. Step 8 clears only the matching ended membership and session through a whole
   slot CAS. It stores null as a tombstone and never clears another slot.
4. `round-membership.sh` reads one repo snapshot. `/board` selects its invoking
   session's own ordered queue/completed membership, or an explicitly labelled,
   deterministic recorded-round union for an observer. Running rows keep their
   existing repo scope. Membership never proves liveness; queued-only and pre-PR
   evidence rules remain. Unreadable/malformed state degrades, never invents an
   empty successful round. `--all-repos` selects independently for each repo.
5. Legacy `.round` remains read-only compatibility evidence. A new slot key,
   including a null tombstone, shadows a legacy record attributed to that owner;
   otherwise it remains visible. There is no destructive migration or stale-age
   cleanup. Unknown ownership is retained.

The representative schema carries both forms. Native controls execute the real
writer/clear fences and locked state writer with two sessions, and verify own,
observer, legacy, tombstone and repo-isolation reads. Generic CAS is unchanged.

#### Split membership: `.repos["<key>"].splits["<parent>"]` (issue #2571)

`/subagent` Step 5.1 owns this slot. One record per tracking parent, in the
repo that filed the children. There is no `_field_types` entry: enforcement
covers `top_level` and `pr_nested`, not these repo siblings. The writer and
every reader validate the shape they use. A malformed record stops the pass
and does not launch the head.

Fields: `split_id` (string), `parent` (number), `expected_total` (number),
`phase` (`filing`, `filed`, `reviewing`, `done`), `children` (ordered array of
`{number, position, chain_id, total}`), `applied_fixes` (array of
`{number, fix}` with `fix` one of `depends`, `parent`, `boundary`, `marker`),
`pending_fix` (null, or one `{number, fix, digest}` while a write's receipt is
not recorded yet; absent on older records, which readers treat as null),
`report` (array of strings), `owner` (the handed-over parent claim holder, or
`unclaimed` when no claim was handed over), `chain_id`
(string), `completed_at` (null until `done`, then an ISO-8601 UTC stamp).
`pending_fix.digest` is `git hash-object --stdin` of the sorted-key compact
`{title, body}` that was proposed. A `done` record does not keep a pending fix.
Existing `done` records without a receipt are not backfilled.

Phases: `filing` from the create until the checklist write marks `filed`. A
stopped or partial chain stays `filing`, and the coherence pass does not run.
`reviewing` is the in-flight pass. It reruns its reads, skips recorded fixes,
and reconciles `pending_fix` before fetching: a matching remote title and body
records the receipt without another write; a conclusive mismatch clears the
entry and stops; an unreadable child leaves the entry and stops. `done` stores
the report. A `done` pass is not rerun and its report is not reprinted. When
the first child has a receipt, both the completing pass and the next `done`
recovery re-read that child into `SPLIT_HEAD`; a failed re-read exits 5 and
the next run retries it. The pass does not finish while `pending_fix` is set.

Every write is one `session-state.sh --cas` of the whole slot. The create
compares against an absent slot. Later writes compare against the object just
read. There is no separate get-then-set. A lost compare, a lock timeout or a
type error stops the filing or the pass; remote creates are not retried.
Phase C deletes the slot with a compare to null after the parent issue is
closed, and reports a lost compare once.

The pass begins, and each fix is written, only while the parent passes the
same ownership check as filing: `mine` when a caller handed over the parent
claim, otherwise `unclaimed`, `mine` or `stale`. A fix may edit only an open
child listed on the record whose body carries `- Parent: #<parent>`. Exit
codes: 0 lets the head launch, 3 is a `filing` record, 6 a lost begin compare;
4 and 5 stop the pass. None but 0 launches the head. Readers that do not
validate the fields above must not treat the slot as membership.


Membership selection requires an explicit valid session ID. An empty, default,
null or malformed identity is a usage error; `/board` labels the degradation and
uses its no-record fallbacks. A distinct identified observer can still read the
recorded-round union. The table-freshness default clock remains unchanged.

#### PM standing refill queue

`.repos["<key>"].pm_standing_queues["<session>"]` is the ranked unclaimed
plan used by `/pm` Step 3.4. The writer compares the prior generation and
the repo map before publishing. Retirement retains an empty generation
so a delayed writer cannot recreate a plan from an older absent read.
`/board` projects the plan from the same snapshot as round membership.
Claims, pipeline state, and active-work counts still come from their
existing records.


## Handoff file migration

The legacy flat layout `~/.claude/handoffs/pr-{N}-handoff.json` is preserved for compatibility. `handoff-migrate.sh --apply` moves flat files into the scoped `{owner}/{repo}/` layout.

Per-repo scoping (issue #655) is what makes "one file per PR" true in the presence of multiple repos — two repos at PR #42 previously fought over one path.

Resolve the canonical path for any PR with:

```bash
.claude/scripts/handoff-state.sh --owner-repo <owner>/<repo> --path <N>
```

`handoff-state.sh --owner-repo <owner>/<repo> --create` calls `mkdir -p` on the subdirectory automatically, so callers never need to pre-create it.

## Backoff schema fields consumed by `polling-backoff-warn.sh` (issue #794)

The hook reads three groups of fields from `.prs["<N>"]` to enforce the stable-state backoff ladder without re-emitting a widen/stop that was already applied.

**`last_cron_action`** — object, written by the agent after each CronCreate/CronUpdate/CronDelete:

| Sub-field | Type | Values |
|-----------|------|--------|
| `.type` | string | `"create"` / `"update"` / `"delete"` |
| `.interval` | string | e.g. `"1m"` / `"5m"` / `"15m"` / `"paused"` |
| `.at` | string | ISO-8601 UTC timestamp of the action |

The hook skips re-emitting a widen instruction when `.type == "update"` and `.interval` already equals the computed widened value (`${WIDE_MIN}m`). It skips the stop instruction when `.type == "delete"`. Field names `action`/`to_minutes` (written before this schema was documented) caused the hook to keep firing — always use the names above.

**`babysit.cadence_base_minutes`** — number, set by `/babysit-pr` arm mode from the `--cadence` argument (default `5`). The hook reads this to compute `WIDE_MIN = max(15, 3 × base)`, then pulls a result of 60–75 back to 45 so a widened gap that is at or past the one-hour prompt cache stays inside it. 51–59 stays as computed. When absent or unparseable the hook defaults to `5`, matching the skill default.

**`babysit.cadence_effective_minutes`** — number, updated by `/babysit-pr` T5 whenever the effective cadence crosses a tier boundary. Informational; the hook does not read it (it derives the widened value from `cadence_base_minutes` directly).

## Diff-survival snapshot — deliberately outside these mechanisms (issue #757)

`diff-survival-check.sh` persists one file at `git rev-parse --git-path claude-diff-survival.json` — `.git/claude-diff-survival.json` in the main worktree, `.git/worktrees/<name>/claude-diff-survival.json` in a linked one. It is **not** session state and **not** a handoff file: it is written and read only by `diff-survival-check.sh`, scoped to a single worktree's in-flight rebase/merge rather than to a PR or a session, untracked, and transient — deleting it (or running `diff-survival-check.sh clear`) costs nothing but the ability to verify the current resolution. It lives in the git dir precisely so it survives a session being killed mid-rebase, which is the scenario it exists for. Full rationale: `.claude/reference/diff-survival-guard.md`.

## Operator priority file — per repo, outside session state (issue #1767)

`<main-root>/.claude/pm-priority.json` holds the operator's backlog order for `/pm`: an ordered `order` array of issue numbers and a `parked` map (`"<issue>": {"until": "YYYY-MM-DD", "parked_at": …}`), plus `version` and `updated_at`. `/desk` writes it (`top`, `bump`, `park`, `drop`) and `/pm` overlays it on its ranking (1B.1a, 1B.4 item 7, 3.4); `pm-priority.sh` is the only reader and writer, and its `--help` is the canonical contract.

- **Where, and why not session state.** It sits next to `pm-config.md`, per repo, because that is where `/pm` reads its repo config (#1767 §6.1, `desk/DESIGN.md` 7.6). It is resolved to the **main** checkout's root (`repo-root.sh`), so every linked worktree of one repo reads one file. It is not in `~/.claude/session-state.json`: the order belongs to the repo, not to a session, and it must not move when a session's `root_repo` does.
- **Untracked.** It is runtime state and never committed — a tracked copy would dirty `main` on every desk write and trip the dirty-main guard (`main-hygiene.md`). This repo ignores `.claude/pm-priority.json*`; elsewhere it is an untracked file, which the guard ignores.
- **Optional, and fail-closed when broken.** Absent means no override. A file that does not match the shape (bad JSON, wrong types, an issue listed twice, an issue both ordered and parked) is unreadable: the helper exits 4 and never overwrites it, and `/pm` ranks without it but launches nothing autonomously until it reads again, because it may be hiding a park.
- **Dates.** A park is in force while today in America/New_York is earlier than `until`; the issue returns on that date. Expired parks are ignored on read and pruned on the next write.
- **Writes** take the `state-lock.sh` lock on the file (`pm-priority.json.lock/`), re-read under the lock, and commit through a same-directory temp file and `state_lock_commit`.

## Unreviewed-merge ledger — cross-repo, outside session state (issue #1899)

`~/.claude/unreviewed-merges.json` (`{schema_version: 1, entries: [...]}`) records every merge made through the no-review override, one entry per `(repo, pr, head_sha)`. It is deliberately not in `session-state.json`: it must survive sessions and span repos, and Issue #1900's backfill reads it. Only `unreviewed-merge-ledger.sh` writes it — `state-lock.sh` lock across the read-modify-write, temp + rename commit, exit codes as `session-state.sh`. Contract and fields: `.claude/reference/no-review-override.md` §The ledger.

## Paid review grants (issue #1898)

`.prs["<N>"].paid_review_grants["<vendor>"]` has exactly one writer: `.claude/scripts/paid-review-grant.sh`. A grant is written only after the owner's live approval and spent with a `session-state.sh --cas` on the exact record read, so of two racing triggers exactly one posts. An unparseable or mistyped slot is `grant_unreadable`, which refuses. Field list: `session-state-schema.json` `_paid_review_grants_comment`. Ask contract: `paid-review-approval.md`.

## PM run mode (issue #2428)

Path: `.repos["<key>"].run_mode`, a JSON string enum (`default`, `speed`, `cheap`). Writer: `run-mode.sh set <mode>`. Reader: `run-mode.sh get`, the only supported read path. Fail-open: absent, invalid, unreadable or unresolved-repo state reads as `default` with exit 0 and never blocks a launch. Full contract: `.claude/reference/run-modes.md`.
