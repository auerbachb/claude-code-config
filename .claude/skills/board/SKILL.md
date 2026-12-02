---
name: board
description: Render the canonical "Running now" table on demand, in any thread that has dispatched or is monitoring pipelines — the round's running pipelines with their phase, recorded start, projected end and what is left, recomputed live from durable state. Exact from any thread for a round the dispatcher recorded, queued and delivered rows included; only a round dispatched before that record existed falls back to no queued rows and an approximate delivered count away from the dispatching thread, which alone can also confirm a pre-PR row from its live agent handle. Read-only; it never dispatches, merges, or changes a pipeline. Triggers on "/board", "show the board", "where is everything", "what's running right now", "current board".
triggers:
  - board
  - show the board
  - current board
  - where is everything
  - what's running right now
argument-hint: "[--all-repos]"
---

Answer "where is everything right now?" with one keystroke instead of one sentence.

The "Running now" table (`.claude/reference/time-estimates.md` §"Running now Table")
already renders at dispatch, on every heartbeat tick, and whenever the user asks a
progress question in plain language. What it lacked was a **name**: a short command
that summons the current board immediately, from any orchestration thread, without
composing a question. `/board` is that name. Natural-language asks keep working
exactly as before — this is an alias, not a replacement.

**Invocable from any orchestration thread**, including one resumed after a context
compaction: every clock it prints — starts above all — is read back from durable
session state rather than from the thread's memory of the round.

**It boards the repo it is invoked for**, resolved by the standard scoping every
other surface uses (Step 1) — not whichever repo happened to dispatch. Run from
another repo, it shows that repo's round; to span several, pass `--all-repos`. The
resolution is deliberately not special-cased here: the freshness record in Step 5 has
to land on the same key the armed floor watch polls, and a `/board` that resolved its
repo differently from `/subagent` would write a record nothing reads.

**Round membership is durable, and where it is missing `/board` says so rather than
implying it.** The dispatcher records the whole round — launched and queued alike —
at dispatch (`/subagent` Step 7.0 → `.repos["<key>"].rounds["<session>"].members`).
This dispatcher's board selects its own ordered queue and completed membership;
a separate observer reads the deduplicated recorded-round union. Running rows
retain their existing repo scope as capacity context. Row classes reconstruct from state: **Running** rows from
`pipelines`, **Queued** rows as members with no recorded `started_at`, and
**Completed this round** rows as members whose PR merged (Step 3). No queue in
memory, no timestamp inference, and a compaction costs nothing.

**The residual case is a round with no such record** — one dispatched before this
field existed, or one whose write degraded. There the old behaviour stands and is
labelled: a non-dispatching thread renders no queued rows, and bounds completed rows
by timestamp, so it calls that delivered count approximate (Step 4's summary line).
The board is then honest but partial, never silently short a row. The dispatching
thread keeps one advantage in both cases — only it can confirm a **pre-PR** row from
the live agent handle it is holding (Step 3).

`/board` is symlinked globally, but its helper scripts are not, so Step 0 resolves
each one — never a bare `.claude/scripts/…` path
(`.claude/reference/portable-skill-resolution.md`).

**Scope boundary.** `/pr-status` is the PR-fleet dashboard — every open PR with its
review state, whether or not this session dispatched it. `/subagent` is the
dispatcher that owns this same table at launch and on heartbeats. `/board` neither
dispatches nor reviews nor merges: it reads state and prints one table. Its **only**
write is the shared table-render timestamp in Step 5, which is not a change to any
pipeline — it is how the hourly freshness floor learns the user has just seen a
current board (`time-estimates.md` §"Table freshness — the hourly floor").

---

## Step 0: Resolve shared tooling

```bash
resolve_script() {
  local name="$1" candidate
  for candidate in \
    "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/$name}" \
    "${HOME:+$HOME/.claude/scripts/$name}" \
    ".claude/scripts/$name"; do
    if [[ -x "$candidate" ]]; then echo "$candidate"; return 0; fi
  done
  return 1
}
SESSION_STATE_SH=$(resolve_script session-state.sh || true)
ESTIMATE_RESOLVE_SH=$(resolve_script estimate-resolve.sh || true)
OVERRUN_CHECK_SH=$(resolve_script overrun-check.sh || true)
TABLE_FRESHNESS_SH=$(resolve_script table-freshness.sh || true)
ROUND_MEMBERSHIP_SH=$(resolve_script round-membership.sh || true)
BOARD_META_CACHE_SH=$(resolve_script board-meta-cache.sh || true)
HANDOFF_STATE_SH=$(resolve_script handoff-state.sh || true)
RUN_MODE_SH=$(resolve_script run-mode.sh || true)
```

Read `time-estimates.md` through the matching `.claude/reference/` candidate order.

**When something does not resolve, say so in one line; never skip the contract
silently.**

- `SESSION_STATE_SH` empty → **required**. Print `ERROR: session-state.sh not found (checked all three paths) — /board cannot read round state` and stop. Every row on this board comes from that file; there is no degraded board without it, and inventing rows from the current clock is the one failure the recorded starts exist to prevent.
- `ROUND_MEMBERSHIP_SH` empty → **optional**. Print `DEGRADED: round-membership.sh not found — queued/completed membership uses the no-record fallbacks` and continue; never substitute another session's singleton as this session's own round.
- `ESTIMATE_RESOLVE_SH` empty → **optional**. Print `DEGRADED: estimate-resolve.sh not found (checked all three paths) — Est column renders as unestimated` and continue.
- `OVERRUN_CHECK_SH` empty → **optional**. Print `DEGRADED: overrun-check.sh not found (checked all three paths) — clock columns render as —` and continue. Still print the table: it carries the round's shape and run order even with three empty columns, and the line above already said why they are empty.
- `RUN_MODE_SH` empty → **optional**. Print nothing extra; the `Mode:` label reads `default`, the fail-open value, and the board renders unchanged.
- `HANDOFF_STATE_SH` empty → **optional**. Print `DEGRADED: handoff-state.sh not found (checked all three paths) — PR-backed rows render the Model cell as —; pre-PR rows read the session routing record` and continue.
- `TABLE_FRESHNESS_SH` empty → **optional**. Print `DEGRADED: table-freshness.sh not found (checked all three paths) — this render is not recorded against the hourly table-freshness floor` and continue. The board is still correct; only the clock in Step 5 is lost.
- `BOARD_META_CACHE_SH` empty → **optional**. Look titles and estimates up live. The cache is an optimization, not a source of truth, so its absence is not a degraded board.

---

## Step 1: Resolve repo and session — once

Resolve both **here** and reuse the same pair for every later call. Left to their
defaults, the repo derives from the working directory and the session from an
environment variable re-read at each call, so one call made from elsewhere reads or
writes a different record than the armed floor watch polls
(`time-estimates.md` §"Every call names the same repo and session").

```bash
REPO_KEY=$("$SESSION_STATE_SH" --repo-key 2>/dev/null) || REPO_KEY=""
# `--repo-key` NEVER returns empty: it prints `_unknown` and exits 0 when it cannot
# resolve a repo. Normalise that sentinel to empty once, here, so every `-n
# "$REPO_KEY"` guard below actually fires — otherwise Step 5 records this render
# against `_unknown`, a scope no floor watch ever polls.
[[ "$REPO_KEY" == "_unknown" ]] && REPO_KEY=""
# The `default` fallback is NOT this skill's choice to make: it is the session key
# every other render site already uses (`/subagent` 7.3 and 8.6, `/leave-by`,
# `/pause`). Substituting a unique id here, or failing closed on an unset
# CLAUDE_SESSION_ID, would write a record the armed watch never polls — the exact
# mismatched-clock failure `time-estimates.md` §"Every call names the same repo and
# session" describes. If sharing `default` across concurrent threads is worth
# fixing, it is a change to table-freshness.sh and all of its call sites at once.
TF_SESSION="${CLAUDE_SESSION_ID:-default}"
# This fallback belongs only to freshness. Membership requires an explicit valid
# session; default/null/unidentified reads degrade to no-record fallbacks, never
# to another session's observer union.
```

An empty `REPO_KEY` does not stop the board, but it cannot be left empty either.
`--session-view` resolves its own scope and stamps it on the view as a top-level
`.repo`, so Step 2 recovers the effective key from there before reading `pipelines` —
which is **not** in that view and so needs a key of its own. Without that recovery an
empty `REPO_KEY` would silently yield no `pipelines`, and since Step 3 draws every
row from `pipelines`, the board would print "no active round" over perfectly good
state. Only when both are empty is there genuinely no scope: Step 5's record is then
skipped and says so.

---

## Step 2: Gather round state, read-only

<!-- test-anchor: board-step2-round-state -->

```bash
# `--get` prints the literal string `null` and exits 0 for an absent path, so a
# bare `-n "$VALUE"` guard is TRUE on a miss and every fallback behind it is dead
# code. Normalise once, here, and read every value through this — the sibling
# render sites do the same.
sget() {  # sget <jq-path> -> value, or empty when absent/unreadable
  local v
  v=$("$SESSION_STATE_SH" --get "$1" 2>/dev/null) || return 0
  [[ "$v" == "null" ]] && return 0
  printf '%s' "$v"
}

# .prs and active_agents. A missing or unparseable file is "no round state", never
# an error — Step 4's one-line message is the correct output for it.
STATE=$("$SESSION_STATE_SH" --session-view 2>/dev/null) || STATE=""

# Recover the effective key before reading pipelines: --session-view stamps the scope
# it resolved as a top-level .repo, which is the answer Step 1 could not produce.
EFFECTIVE_REPO="$REPO_KEY"
if [[ -z "$EFFECTIVE_REPO" && -n "$STATE" ]]; then
  EFFECTIVE_REPO=$(printf '%s' "$STATE" | jq -r '.repo // empty' 2>/dev/null)
  [[ "$EFFECTIVE_REPO" == "_unknown" ]] && EFFECTIVE_REPO=""
fi

# The per-round launch record. `.repos["<key>"].pipelines` is INVISIBLE to
# --session-view (which lifts only .prs and .root_repo out of the repo block), so
# address it by its full path. Never `--get .` — that leaks every repo.
PIPELINES=""
ROUND_MEMBERS=""
ROUND_SCOPE=none
read_round_membership() {
  local repo="$1" result
  ROUND_READ_MEMBERS=""
  ROUND_READ_SCOPE=none
  ROUND_READ_PLANNED='[]'
  if [[ -z "$ROUND_MEMBERSHIP_SH" ]]; then return 0; fi
  if ! result=$("$ROUND_MEMBERSHIP_SH" --repo "$repo" --session "$TF_SESSION" --state-helper "$SESSION_STATE_SH" --include-pm-queue); then
    echo 'DEGRADED: round membership unavailable — using labelled no-record fallbacks'
    return 0
  fi
  ROUND_READ_MEMBERS=$(printf '%s' "$result" | jq -c '.members')
  ROUND_READ_SCOPE=$(printf '%s' "$result" | jq -r '.scope')
  [[ "$ROUND_READ_MEMBERS" != null ]] || ROUND_READ_MEMBERS=""
  if ! ROUND_READ_PLANNED=$(printf '%s' "$result" | jq -ce '.planned | select(type == "array")'); then
    echo 'DEGRADED: standing queue unavailable'
    ROUND_READ_PLANNED='[]'
  fi
}
if [[ -n "$EFFECTIVE_REPO" ]]; then
  PIPELINES=$(sget ".repos[\"$EFFECTIVE_REPO\"].pipelines")
  # One repo-scoped read selects our slot, or an explicitly labelled observer
  # union. Legacy singleton evidence is read-only and shadowed by owner slots.
  read_round_membership "$EFFECTIVE_REPO"
  ROUND_MEMBERS="$ROUND_READ_MEMBERS"
  ROUND_SCOPE="$ROUND_READ_SCOPE"
  ROUND_PLANNED="$ROUND_READ_PLANNED"
fi
```

`--all-repos` is the **explicit** cross-repo opt-in, used only when the user asks for
a board spanning repos. It replaces both reads above with a loop, and every repo key
it yields is carried with its rows from here on:

```bash
STATE=$("$SESSION_STATE_SH" --session-view --all-repos 2>/dev/null) || STATE=""
# One pipelines block per repo, each addressed by its OWN key — and that key stays
# attached to every row it produced, because Steps 3-5 need it per row, not per
# board. Never `--get .`.
BOARD_REPOS=$(printf '%s' "$STATE" | jq -r '.repos // {} | keys[]' 2>/dev/null)
for RK in $BOARD_REPOS; do
  RK_PIPELINES=$(sget ".repos[\"$RK\"].pipelines")
  # Select membership independently for each repo; retain its own scope label.
  read_round_membership "$RK"
  RK_ROUND_MEMBERS="$ROUND_READ_MEMBERS"
  RK_ROUND_SCOPE="$ROUND_READ_SCOPE"
  RK_ROUND_PLANNED="$ROUND_READ_PLANNED"
  # Accumulate (RK, RK_PIPELINES, RK_ROUND_MEMBERS, RK_ROUND_SCOPE, RK_ROUND_PLANNED); `_unknown` carries no
  # usable repo for the `gh` and estimate lookups below, so skip it rather than
  # guessing one.
done
```

**Membership scope must be visible.** With `ROUND_SCOPE=own`, label queue and
delivery as this session's recorded round. With `observer`, label them `Recorded
rounds (observer view)`: the union is durable membership, never proof that each
record's owner is still alive, and its queued rows are `Recorded queue (liveness
unconfirmed)`. Do not present union counts or elapsed time as one dispatch. `legacy`
uses the old singleton with a legacy label; `none` uses the existing approximate
fallbacks. Under `--all-repos`, apply each repo's scope separately. Keep the running
and pre-PR evidence checks below: a recorded queue alone still cannot open a round.

**Under `--all-repos`, every repo-scoped value becomes per-row, not per-board.**
Carry each pipeline's own repo key alongside it and use *that* key — never the
invoking repo's — for its `gh` lookups (Step 3), its `estimate-resolve.sh --repo`
and Issue cell (Step 4), its round membership (Step 3), and its freshness record
(Step 5). Membership especially: one repo's recorded round says nothing about
another's, so a repo with a record renders exact rows on the same board where a
repo without one renders the fallback. One board spanning three repos is three repos' worth of
scope, and a single `EFFECTIVE_REPO` applied across it is wrong in three different places
at once.

**`--all-repos` also changes the shape `.prs` is read at, and Step 3 depends on it.**
Default `--session-view` **lifts** the invoking repo's `prs` to the top level, so
`.prs["<N>"]` addresses it. `--all-repos` does not lift anything: it emits
`.repos["<key>"].prs` per repo and no top-level `.prs` at all. A Step 3 that keeps
reading `.prs["<N>"]` therefore matches nothing under `--all-repos` and silently
loses the phase of every pipeline waiting on review — the rows most worth boarding.
Read the per-mode path, and read the per-repo agent list beside it:

```bash
# Default mode: PRS_PATH='.prs'
# --all-repos:  PRS_PATH=".repos[\"$RK\"].prs"
# BOTH modes:   AGENTS='.active_agents'   <- top level, always
```

**`active_agents` is top-level in both modes — do not reach for a per-repo copy.**
The field-type contract in `session-state-schema.json` lists `active_agents` under
`top_level` as an object — a map keyed by agent id since issue #1631 — and that is
what the spawn path writes. Some repo blocks do carry an
`active_agents` key, but it is scoping drift rather than a contract, so reading it as
a second source would make the board depend on a field nothing promises to maintain.

**The agent list never introduces a row — it only says whether an existing row is
live.** Rows come from the repo's own `pipelines` block, which is repo-scoped by
construction: `/subagent` writes `pipelines["<issue>"].started_at` at spawn, before
Phase A has a PR, so every genuine row of this repo is already there. `active_agents`
is then consulted only to answer "is this row live, and in which phase" for an issue
that repo already claims. Inverting that — letting an agent entry create a row —
is what admits another repo's work.

That matters because a scoped `--session-view` is **not** repo-pure. Its attribution
rule (issue #687, in `session-state.sh`) is: honour `.owner_repo` when present, else
**keep an entry that has no `.pr`**, else drop it if that PR belongs to another repo.
The middle branch is deliberate — an unattributable entry is kept rather than hidden —
so another repo's **Phase A** agent, which has no `.pr` yet, is still in the list you
read. Matching it on issue number alone would print a phase here for work running
somewhere else, and that row would then seed the round bound and the freshness record
too.

So attribute **only** by a repo-scoped identity — a field that names a repo, or a
number that is unique across the board — in this order:

1. The entry's **`.owner_repo`**, when present. This is the field the scoped
   projection filters on, and the spawn paths write it: `/subagent` 7.1 from
   `REPO_KEY`, PMM from `OWNER_REPO`, normalized to lowercase `owner/name`.
   Null or absent means the owning repo is unknown. Honouring it keeps this
   reader aligned with the projection.
2. The entry's **`.repo`**, when present. A legacy or secondary tag holding the
   full `owner/name` key, so an exact match is as sound an identity as
   `.owner_repo`. **This is the branch that carries a Phase A entry written
   before `owner_repo` existed**, whose entries have no `.pr` to fall back to.
3. Otherwise its **`.pr`**, appearing in that repo's own `prs` — **and only when
   exactly one repo on the board tracks that PR number.** A collision means the
   number is ambiguous, which is the same reason the scoped projection drops an entry
   whose PR another real repo also tracks.

There is no issue-number fallback, and adding one would undo the fix: an issue number
is not an identity, so the same number in two repos' `pipelines` would let one entry
mark both repos' rows live. A repo **key** is different in kind — it names the repo
outright, with nothing to collide with. An entry matching none of the three stays
**unattributed** — visible in the list, attached to no row, and therefore unable to
move a phase, a round bound, or a freshness record.

**A row is keyed by its issue; half its lookups take a PR number. Name the
crossing.** `pipelines` is **issue-keyed** and carries the PR in `.pr`, written when
Phase A completes. `prs` is **PR-keyed**, and its `issue` back-reference exists only
on newer entries — so `.pipelines["<issue>"].pr` is the mapping to use, and inverting
`prs` is not a substitute. Per row, then:

```bash
# Three per-row values, carried together from here to Step 5. ROW_REPO is the key of
# the repo this row came from (Step 2's EFFECTIVE_REPO in default mode, that block's own
# key under --all-repos); ROW_PIPELINES is that repo's pipelines block (PIPELINES or
# its RK_PIPELINES). Naming them per row keeps every lookup bound to the row's own
# repo, which is what Step 2 requires and what Step 5 records against.
ROW_REPO="<the key of the repo this row came from>"
ROW_PIPELINES="<that repo's pipelines block>"
ROW_ISSUE="<the pipelines key>"                 # Issue cell, estimate-resolve.sh
ROW_PR=$(printf '%s' "$ROW_PIPELINES" | jq -r --arg i "$ROW_ISSUE" '.[$i].pr // empty')
```

Everything PR-numbered — `gh pr view` for merge state, the `prs["<N>"]` phase read —
takes `ROW_PR`; everything issue-numbered — the `Issue` cell, `estimate-resolve.sh`,
which reads the **issue** body — takes `ROW_ISSUE`. Passing one where the other
belongs does not error: it resolves to a real but unrelated GitHub object and answers
confidently about it. A pipeline with **no `.pr` yet** has not reached Phase A
completion, so there is no merge state to read; it is a **pre-PR row**, and Step 3
decides what may be claimed about it.

**Start times are read, never derived.** Per pipeline, in order:
`<PRS_PATH>["<ROW_PR>"].pipeline_started_at` — the same per-mode path above, so a
cross-repo board does not lose every recorded start to a `.prs` that is not there —
then that repo's `pipelines["<ROW_ISSUE>"].started_at`. Read both through `sget`, so
an absent first value falls through instead of returning the string `null`.
`gh pr view <ROW_PR> --repo "<that pipeline's key>" --json createdAt` is a
**last-resort** fallback for pipelines that predate the record — never a refresh of
one that exists, and never unqualified: an unqualified lookup resolves the number
against the working directory's repo, so the one path that exists to recover a
missing start is also the one most able to invent a wrong one. Re-deriving a start
moves the Start column on every rebuild after a compaction, which is precisely what
the recorded value prevents (`time-estimates.md` §"Start times come from state").
`RECORDED_START` is the start **only** when it was read from state (either field above);
it is empty when the start came from the `createdAt` fallback. A fallback start feeds the
Start column alone, labelled approximate, and never the Remaining cell: the actual is a
duration from a recorded launch, so an empty `RECORDED_START` renders `—`.

---

## Step 3: Decide which rows are the current round

`.repos["<key>"].pipelines` is **append-only** — it accumulates every issue this repo
ever dispatched, across sessions. Rendering all of it would print a history, not a
board. Three row classes make up the round:

- **Running** — a `pipelines` entry of **this repo** that also has a live phase, from
  any one of three sources: an `active_agents` value attributed to it by Step 2's
  rule, a `prs["<N>"]` entry with a recorded `phase` — read at the per-mode path
  above — or, on the dispatching thread only, a **live agent handle it is holding**
  for a pre-PR row (the sub-bullet below). In every case the PR must not be closed.
  Candidacy comes from `pipelines`, liveness from those three; none of them promotes
  an issue this repo never dispatched. `Status` is the phase: `Phase A`, `Phase B`,
  `Phase C` — or `Phase A (unconfirmed)` for the pre-PR case below, which is a round
  member and a rendered row but not a confirmed running one.

  **The open-state qualifier applies to the agent list too, not only to `prs`.**
  `active_agents` is cleaned up by the parent after Phase C
  (`phase-protocols.md`), so a crash, a compaction, or an interrupted transition
  leaves entries behind; `/pause` already treats the list as possibly stale. An
  unqualified agent entry therefore renders a landed pipeline as `Phase C` — and
  since Step 3 reads `state,mergedAt` live for every PR in the round anyway, the
  same read settles it at no extra cost. A pipeline whose PR is **merged** is a
  completed row, never a running one; one whose PR is **closed unmerged** is
  neither, and drops off the board. Without that qualifier the same pipeline can
  render twice — once as `Phase C`, once as `merged` — or, worse, set the round
  bound below from a start that is no longer in flight.

  **A pre-PR row has no PR to cross-check, so it renders only on positive evidence.**
  Its `pipelines` entry proves this repo dispatched it once — nothing more. That
  entry is append-only and carries no cancellation or completion state, so an
  abandoned Phase A dispatch from weeks ago looks exactly like one launched a minute
  ago. Two signals can tell them apart, and only these two:

  - **A live handle → `Phase A`, a full row.** Only the dispatching thread has one:
    it launched this pipeline and the handle is in front of it. That is the single
    signal that actually proves the agent is alive, so only it yields a confirmed
    phase, counts in the running total, and sets the round bound.
  - **An `active_agents` entry attributed to it by Step 2's rule →
    `Phase A (unconfirmed)`, a rendered row that is a round member but not a
    confirmed running one.** In practice this is Step 2's `.repo` branch: a Phase A
    entry has no `.pr` to match on, so the repo key it carries is the whole of its
    identity, and dropping that branch is what would make a live Phase-A-only round
    render as no round at all. Attribution proves the entry is *ours*; it does not
    prove the agent is *alive*, because that list goes stale after a crash, a
    compaction, or an interrupted transition and a pre-PR row has no PR state to
    catch it. So the row shows with its recorded Start, and the status says exactly
    how much is known. It is excluded from the confirmed running count and does not
    set the round bound.

  **With neither signal, the pipeline is not a row and not a round member.** It is
  named instead in Step 4's summary line — and in the no-round line when it is all
  there is — so the work is never silently dropped, but a long-abandoned dispatch
  cannot hold a round open forever or keep resetting the freshness floor.

  **The round record does not settle this one, and must not be read as if it did.**
  It records *membership*, which is a fact about the dispatch; liveness is a fact
  about right now, and an abandoned Phase A is a member of its round for as long as
  the record stands. A pre-PR member with neither signal is therefore still not a
  confirmed row — it is a member with unknown liveness, named rather than counted.
  What the record does fix is the other half: the member is now known to belong to
  *this* round, so naming it is a statement about the current board rather than about
  anything `pipelines` ever held.

  There is no timeout anywhere in this rule, deliberately: staleness would need an age
  threshold, and a magic constant is what this spec avoids everywhere else. Evidence
  decides, not elapsed time.
- **Queued** — issues accepted for this round that have not launched. **Read them
  from the durable round record** (`ROUND_MEMBERS`, Step 2): a member with **no
  recorded `started_at`** in that repo's `pipelines` has not launched, and is a
  queued row. Append the selected dispatcher's unclaimed PM standing plan from
  the same repo snapshot, in its saved rank order. Bind `ROW_ROUND_PLANNED`
  to this repo’s `ROUND_PLANNED` or `RK_ROUND_PLANNED` from Step 2.
  Use this repo's already rendered running and evidenced pre-PR issue IDs as
  `ROW_RUNNING_IDS`, a JSON array of issue-number strings. A verified running
  row takes precedence over a plan entry for the same issue. Only the launched
  round membership feeds completed counts.

  <!-- test-anchor: board-step3-queued-from-round -->

  ```bash
  # Claimed successors lead in execution order, then standing plans in rank order.
  QUEUED_ISSUES=$(jq -rn \
    --argjson m "$ROW_ROUND_MEMBERS" \
    --argjson p "${ROW_PIPELINES:-null}" \
    --argjson planned "${ROW_ROUND_PLANNED:-[]}" \
    --argjson running "${ROW_RUNNING_IDS:-[]}" \
    '([$m[] | select((($p // {})[.] // {}) | has("started_at") | not)] + ($planned - $running))
     | reduce .[] as $issue ([]; if index($issue) == null then . + [$issue] else . end)
     | .[]' 2>/dev/null)
  ```

  **This path is exact for any thread**, not only the dispatcher: the record is on
  disk, so a sibling thread and a post-compaction rebuild read the same queue.
  Nothing about it needs the live agent handles — those decide *liveness* of a
  pre-PR row (above), never *membership*.

  **A recorded queue does not, by itself, open a round.** The record is durable, so
  a thread that died mid-round leaves its own slot behind until its owner
  re-enters or tears it down — and queued members alone would then render a dead
  round as the current one forever. Same answer as the abandoned pre-PR dispatch
  above, and for the same reason: evidence decides. Queued rows render only when
  that repo also shows **at least one running row or evidenced pre-PR row**; with
  none, nothing in that repo is alive and the no-round path (below) is the honest
  answer — naming the recorded members rather than printing a queue nobody is
  working. Deliberately "in that repo" and not "in this round": a dispatch that
  queues everything because the ceiling is full of a previous round's pipelines is
  a live queue, and those pipelines are the evidence. No timeout is involved, here
  as everywhere else in this step: a stale record is caught by what it fails to
  show, not by its age.

  **Only when that repo has no round record** (empty `ROUND_MEMBERS` — a round
  dispatched before this field existed, or one whose write degraded) does the old
  behaviour apply: queued rows come from the dispatching thread's own in-memory
  queue, and a thread that did not dispatch the round prints none and says so in
  Step 4's summary line rather than implying the round has none. `table-freshness.sh`
  still takes its active count as an argument for a different reason — excluding
  terminal rows needs live merge reads, which the freshness clock avoids.
- **Completed this round** — a `.pipelines` entry whose PR is merged **and** which
  belongs to this round. Membership has a durable answer and an approximate one, and
  the board uses whichever it actually has:

  **When that repo has a round record, membership is not a guess — for any
  thread.** `ROUND_MEMBERS` (Step 2) *is* the round's issue list, the same list the
  queued rows come from. Completed rows are then simply *those members whose PR is
  merged*: no timestamp bound, no inference, and no dependence on which thread
  dispatched it. This is the ordinary case now; the two fallbacks below are what a
  round dispatched before that record existed still gets.

  **With no record, but this thread dispatched the round, membership is still not a
  guess.** The dispatching thread holds the round's issue list in memory, and
  completed rows are those members whose PR is merged, exactly as above.

  **With no record and no dispatch, fall back to a timestamp bound: `mergedAt` at or after the earliest
  `started_at` among the running rows *of that pipeline's own repo*.** Under
  `--all-repos` the bound is per repo, like every other repo-scoped value in Step 2:
  a single board-wide bound lets one repo with a running row define a round for every
  other repo on the board, so an idle repo's historical merges that happen to postdate
  that start are rendered as delivered this round. A repo with no running row of its
  own has no bound and therefore no completed rows, whatever its neighbours are doing.
  Note this is a test on `mergedAt` alone.
  Adding an `or started_at >= bound` half admits nothing further — a merged pipeline
  with `started_at >= bound` necessarily has `mergedAt > started_at >= bound`, so the
  `mergedAt` half already caught it — and stating the pair implies a reach the bound
  does not have.

  **The fallback is approximate in both directions — label it, do not launder it.**
  It **misses** a member that both started *and* merged before the earliest running
  start: that pipeline sits entirely below the bound and cannot be recovered from
  `started_at`/`mergedAt` alone. Not a corner case — it is ordinary sequential
  dispatch, where one pipeline lands and its successor launches on the freed slot, so
  the predecessor finished before the survivor began. It equally **over-includes** a
  pipeline from an *earlier* round that sat in review and happened to merge after the
  bound: `mergedAt` cannot tell a late landing from a current one. So a
  non-dispatching thread calls its delivered count **approximate** in Step 4's
  summary line — not a lower bound, which would claim a floor the test does not have
  — the same way it names the queued gap. Widening the window to "everything merged"
  would print the repo's history under a round's heading. That was the fix, and it
  landed on the dispatcher's write path rather than on this reader: the recorded
  round now settles both ends — queued membership and the completed set — for every
  round dispatched since, which is why this bound survives only where no record does.

  **Membership needs no bound at all.** Whoever can see the queue — any thread with a
  round record, or the dispatching thread without one — has membership as a list, so
  its completed rows are exact however few rows are running. What it still needs is a
  *round*: a repo with nothing running and nothing evidenced takes the no-round path
  below whatever its record says, so "queued-only" never reaches this section. The
  timestamp fallback, for its part, reads running rows only because **queued rows have
  no `started_at`** — that is what their em-dash clocks mean, and it is the same
  absence the queued test above reads as "not launched yet".

  Merge state is read live and **always `--repo`-qualified**:
  `gh pr view <ROW_PR> --repo "$ROW_REPO" --json state,mergedAt` per PR in the round —
  under `--all-repos`, the key of the repo whose block that pipeline came from.
  `/board` runs from any working directory, so a bare `gh pr view <N>` would resolve
  the number against the cwd's repo and confidently answer for a different PR.
  (`state`, never a `merged` field: `--json merged` is not a field on any `gh`.)

**If there is no running row and no evidenced pre-PR row, there is no current
round** — the lower bound above is undefined, so completed rows are not computed at
all and Step 4 prints its one-line message. **Recorded queued members do not open a
round on their own** (the Queued rule above): a repo whose every row is a queued
member has nothing running and nothing evidenced, which is exactly what an abandoned
record looks like on disk — and a durable record, unlike an in-memory queue, would
otherwise keep a dead round current forever. A dispatching thread's own unlaunched
queue is treated the same way, so one rule covers both. Evidenced pre-PR rows count
here even though they are not confirmed running: they are exactly what a Phase-A-only
round consists of, and excluding them is how a live round renders as "no active
round". Unevidenced ones do not count — that is what keeps an abandoned dispatch from
holding a round open — but the no-round line names them rather than implying the
state is empty. Under `--all-repos` that gate is **per repo** for the same
reason the bound is: a repo contributing no running row, no evidenced pre-PR row and
no queued row contributes no completed rows either, rather than borrowing another
repo's round to justify printing its history. A repo whose only contribution is a
`Phase A (unconfirmed)` row still has a round of its own and keeps it. When no repo on
the board has one, the board as a whole
takes the no-round line. A landed round's terminal board is `/subagent`'s to print at
round end; `/board` does not resurrect one from history.

Row order is execution order: running rows by `started_at` ascending, then queued
rows in queue order. Completed rows sort with the running rows by `started_at`, so a
pipeline keeps its place in the round as it finishes.

---

## Step 4: Render

### No round

One plain line, no table, no error:

```text
No active round — nothing running or queued in <EFFECTIVE_REPO>.
```

When `pipelines` holds pre-PR entries that no evidence could confirm (Step 3), say so
on the same line instead of implying the state is empty — the work exists, its
liveness does not:

```text
No active round — nothing running or queued in <EFFECTIVE_REPO>; 2 pre-PR pipeline(s) in
state could not be confirmed live: #1604, #1607.
```

A **recorded round with nothing running** reaches this path too (Step 3), and it is
named the same way rather than printed as a queue nobody is working:

```text
No active round — nothing running in <EFFECTIVE_REPO>; a recorded round has 3 unlaunched member(s) and nothing live: #1604, #1607, #1612.
```

Those issue numbers follow the same qualification rule as the `Issue` cell: bare `#N`
on a single-repo board, `owner/name#N` under `--all-repos`, where a bare number names
nothing in particular.

Substitute `EFFECTIVE_REPO` from Step 2 — the key actually used to read `pipelines`,
not Step 1's before recovery — and never a literal repo name. Drop the scope clause
entirely — `No active round — nothing running or queued.` — in the two cases where
naming one repo would be wrong or empty: under `--all-repos`, and whenever
`EFFECTIVE_REPO` is empty.

When Step 2 read nothing at all, keep it to the same single line and stay honest
about why: `No active round — session state unreadable, treating as no round.`

**"nothing queued" is a claim, and only a round record earns it.** With one, an empty
queue is a fact read off disk — the plain line above is correct as written. **Without
one, on a thread that did not dispatch**, the line must not assert an empty queue it
never had access to; say what is actually known:

```text
No active round — nothing running in <EFFECTIVE_REPO>; no round on record here, so any queue is unknown from this thread.
```

The dispatching thread keeps the plain line in both cases: its own queue is the
answer when the record is missing. Under `--all-repos` the whole board takes the
qualified line when **any** repo that reached this path lacked a record.

### The board

**No row cap (issue #2396).** Render every selected running, merged, and queued row. A round of 15 or more is normal. Do not drop rows to shorten the table.

**One source line per row.** Each row is exactly one physical Markdown line. Before the 40-character Scope truncation, collapse CR, LF, and tab in the title to single spaces, then escape `\` and `|`. A terminal may still wrap that source line visually; the wrap is not a second row.

Print the ET render timestamp, then one line `Mode: <mode>` (the repo's PM run mode,
read with `run-mode.sh get --repo "$repo"`; a missing helper or failed read shows
`default`, per `.claude/reference/run-modes.md`), then the canonical table — the same
columns and the same cell semantics as every other surface, per `time-estimates.md`
§"Running now Table". Do not invent columns and do not reshape it into a list. The mode
line is a label only: it changes no row, column, order, freshness, floor arming or
read-only status. On the no-active-round single line, append the mode to that same line
without implying a round exists.

```bash
# Same guard as the clock cells, for the same reason: `TZ='America/New_York' date`
# does NOT fail on a host without tzdata — libc falls back to UTC and exits 0, so an
# unguarded call stamps a four- or five-hour error with an "ET" suffix (#1529).
# Eastern is -0500 or -0400 and never +0000, so probe the resolved offset once and
# let it name the zone for the whole board.
if [[ "$(TZ='America/New_York' date +%z 2>/dev/null)" == -0[45]00 ]]; then
  ZONE="ET"; STAMP=$(TZ='America/New_York' date +'%a %b %-d %I:%M %p ET')
else
  ZONE="UTC"; STAMP=$(date -u +'%a %b %-d %H:%M UTC')
fi
```

**`ZONE` labels the two clock columns as well** — `Start (<ZONE>)` and
`Projected end (<ZONE>)` — because it is the same probe `overrun-check.sh` runs
internally, so when it says `UTC` the cells fell back too. A UTC-labelled board is
correct and readable; a board whose header says UTC over columns headed `(ET)` is
the mislabelling this guard exists to prevent.

```markdown
**Running now**

| Issue | Scope | Status | Model | Est | Start (ET) | Projected end (ET) | Remaining |
|-------|-------|--------|-------|-----|-----------|--------------------|-----------|
| #1512 | Universal dispatch + progress table | Phase B | Sonnet | Est: 90–180 min · plan on 180 | 12:18 PM | 3:18 PM | 1.4 h |
| #1489 | Rebuild the escalation retry window | Phase A | Opus | Est: 45–90 min · plan on 90 | 12:41 PM | 2:03 PM | +22 min over plan |
| #1480 | Key catalog entries on normalized path | merged | Haiku | Est: 15–30 min · plan on 30 | 12:18 PM | 12:44 PM | 24 min vs plan 30 |
| #1504 | Re-anchor the scripts README gate | queued | — | Est: 15–30 min · plan on 30 | — | — | — |
```

Per row:

- **Issue** — `#N`. Under `--all-repos` only, qualify it as `owner/name#N`: the same
  issue number exists in every repo, so a bare `#1512` on a cross-repo board names
  nothing in particular. Single-repo boards keep the plain `#N` the canonical spec
  and every other surface use.
- **Scope** — the issue title, truncated so each row stays one line. It is **not** in
  state: `pipelines` entries carry only `started_at` and `pr`, so after a compaction
  or from a non-dispatching thread the title has to be fetched, and — like every
  other lookup here — `--repo`-qualified, or a shared issue number answers from the
  working directory's repo.

  <!-- test-anchor: board-row-title -->

  ```bash
  ISSUE_SCOPE=""
  TITLE_FROM_CACHE=false
  if [[ "${ROUND_SCOPE:-}" == own && -n "${BOARD_META_CACHE_SH:-}" && -n "${ROUND_SESSION:-}" && -n "${ROUND_DISPATCHED_AT:-}" ]]; then
    ISSUE_SCOPE=$("$BOARD_META_CACHE_SH" get "$ROW_REPO" --session "$ROUND_SESSION" --dispatched-at "$ROUND_DISPATCHED_AT" --issue "$ROW_ISSUE" --field title 2>/dev/null) || ISSUE_SCOPE=""
    [[ -n "$ISSUE_SCOPE" ]] && TITLE_FROM_CACHE=true
  fi
  if [[ "$TITLE_FROM_CACHE" != true ]]; then
    ISSUE_SCOPE=$(gh issue view "$ROW_ISSUE" --repo "$ROW_REPO" \
      --json title --jq .title 2>/dev/null) || ISSUE_SCOPE=""
    if [[ -n "$ISSUE_SCOPE" && "${ROUND_SCOPE:-}" == own && -n "${BOARD_META_CACHE_SH:-}" && -n "${ROUND_SESSION:-}" && -n "${ROUND_DISPATCHED_AT:-}" ]]; then
      "$BOARD_META_CACHE_SH" put "$ROW_REPO" --session "$ROUND_SESSION" --dispatched-at "$ROUND_DISPATCHED_AT" --issue "$ROW_ISSUE" --title "$ISSUE_SCOPE" >/dev/null 2>&1 || true
    fi
  fi
  # Collapse CR, LF, and tab before the 40-character cut, then escape.
  # Truncate the RAW title first, then escape — never the reverse. A title carrying
  # `|` would otherwise open a phantom column and shift every cell after it, and
  # cutting an already-escaped string can sever a `\|` pair, leaving a trailing `\`
  # that escapes the column delimiter itself. Backslash is escaped before pipe, or
  # the escape gets escaped. The escaped result may exceed 40 characters; only the
  # visible title is bounded, which is what keeps the row on one line.
  ISSUE_SCOPE=$(printf '%s' "${ISSUE_SCOPE:-—}" | tr '\r\n\t' '   ')
  CELL_SCOPE=$(printf '%s' "$ISSUE_SCOPE" | cut -c1-40 \
    | sed -e 's/\\/\\\\/g' -e 's/|/\\|/g')
  ```

  A failed lookup renders `—`, never a blank cell and never the invoking repo's
  answer for that number.
- **Est** — `estimate-resolve.sh <N> --repo "<that pipeline's key>"`; `unestimated`
  when it exits 2. Exits 3 and 4 are not `unestimated` and are not cached; the cell
  stays `—` and the next render looks them up again. A rendering session with its
  own recorded round reads `board-meta-cache.sh` first and stores a successful
  exit 0, 1, or 2. An observer with no own round always looks the estimate up live.
  `--repo` for the same reason the `gh` calls carry it: the helper
  reads the issue body through `gh`, so an unqualified call reads issue `N` in the
  working directory's repo.

  <!-- test-anchor: board-row-estimate -->

  ```bash
  EST_EXIT=4
  EST_STR=""
  EST_CACHED=""
  if [[ "${ROUND_SCOPE:-}" == own && -n "${BOARD_META_CACHE_SH:-}" && -n "${ROUND_SESSION:-}" && -n "${ROUND_DISPATCHED_AT:-}" ]]; then
    EST_CACHED=$("$BOARD_META_CACHE_SH" get "$ROW_REPO" --session "$ROUND_SESSION" --dispatched-at "$ROUND_DISPATCHED_AT" --issue "$ROW_ISSUE" --field estimate 2>/dev/null) || EST_CACHED=""
  fi
  if [[ "$EST_CACHED" == *$'\t'* ]]; then
    EST_EXIT=${EST_CACHED%%$'\t'*}
    EST_STR=${EST_CACHED#*$'\t'}
  elif [[ -n "${ESTIMATE_RESOLVE_SH:-}" ]]; then
    EST_EXIT=0
    EST_STR=$("$ESTIMATE_RESOLVE_SH" "$ROW_ISSUE" --repo "$ROW_REPO" 2>/dev/null) || EST_EXIT=$?
    case "$EST_EXIT" in
      0|1|2)
        if [[ -n "$EST_STR" && "${ROUND_SCOPE:-}" == own && -n "${BOARD_META_CACHE_SH:-}" && -n "${ROUND_SESSION:-}" && -n "${ROUND_DISPATCHED_AT:-}" ]]; then
          "$BOARD_META_CACHE_SH" put "$ROW_REPO" --session "$ROUND_SESSION" --dispatched-at "$ROUND_DISPATCHED_AT" --issue "$ROW_ISSUE" --estimate-text "$EST_STR" --estimate-exit "$EST_EXIT" >/dev/null 2>&1 || true
        fi
        ;;
    esac
  fi
  case "$EST_EXIT" in
    2) EST_CELL=unestimated ;;
    0|1) EST_CELL=$EST_STR ;;
    *) EST_CELL="—" ;;
  esac
  ```
- **Clock columns, started rows** — `overrun-check.sh --readout-cells --bound-min M
  --started-at ISO`, using the start read in Step 2. Never re-implement the time math.
  An **unestimated** started row has no `M`, so it gets no projection — but it keeps
  its recorded Start, which is a fact rather than a forecast.
- **Model** — the family name from the routing record, computed by the block below.
  A queued row is `—` with no lookup; so is a missing or unreadable record.
- **Queued rows** — `—` in all three clock columns.
- **Completed rows** — `merged`, with the delivered clock time in `Projected end` and
  the actual against the plan in `Remaining` (`74 min vs plan 90`, or `+22 min over
  plan`; `—` when the start or the bound cannot be read). Initialise `DELIVERED_CELLS=()`,
  `DELIVERED_REPOS=()` and `DELIVERED_APPROX=()` once before the rows, so each merged row
  appends its cell, its repo key and its approximate flag for the roll-up
  (`time-estimates.md` §"Running now Table"). They never reach
  `overrun-check.sh`'s **projection** cells; the branch below is what keeps them out.
  Both of their clocks are still **formatted** by that script, because it is the only
  ET formatter in this repo that is safe to call (below).

**Formatting a bare instant — never with a hand-rolled `date`.** Both of a merged
row's clocks arrive as ISO-8601 (`STARTED_AT` from Step 2, `mergedAt` from Step 3's
live read), and so does the Start of a running row the projection helper could not
compute. `overrun-check.sh --readout-cells` prints its **first** cell as the ET
wall-clock of whatever `--started-at` it was given, in the table's `%-I:%M %p` form,
and that cell is **independent of `--bound-min`**, which moves only cells 2 and 3.
It is not independent of everything: a start in the future suppresses the whole line,
and the zone rendered depends on whether ET resolves — both of which are the
degradations this skill already renders as `—`. So one call per instant, first cell
taken, is the conversion. Compute
`STARTED_AT_ET` for **every** row, not only merged ones; the branches below decide
which of them use it:

<!-- test-anchor: board-row-et-clock -->

```bash
et_clock() {  # ISO-8601 -> "12:18 PM", or empty if it will not parse
  [[ -n "$OVERRUN_CHECK_SH" && -n "$1" ]] || return 0
  if [[ -n "${BOARD_NOW:-}" ]]; then
    "$OVERRUN_CHECK_SH" --readout-cells --bound-min 1 --started-at "$1" --now "$BOARD_NOW" 2>/dev/null | cut -f1
  else
    "$OVERRUN_CHECK_SH" --readout-cells --bound-min 1 --started-at "$1" 2>/dev/null | cut -f1
  fi
}
STARTED_AT_ET=$(et_clock "$STARTED_AT")
MERGED_AT_ET=$(et_clock "$MERGED_AT")
```

`--bound-min 1` is a placeholder, not a claim about the row: only cell 1 is read, and
cell 1 does not depend on it. Reaching for `TZ='America/New_York' date` directly
instead is the one thing to avoid — on a host without tzdata that call does not fail,
it silently returns UTC, printing a four- or five-hour error as a plausible clock
(issue #1529). `overrun-check.sh` probes the resolved offset before trusting the zone
and falls back to an explicitly labelled UTC string; that guard is the reason these
two cells route through it rather than around it. It prints nothing when a timestamp
will not parse, which is exactly the empty the guards below already handle.

<!-- test-anchor: board-row-clock -->

```bash
BOUND_MIN=$(printf '%s' "$EST_STR" | sed 's/.*plan on \([0-9]*\).*/\1/' | grep -E '^[0-9]+$' || true)
# EST_STR is the row's Est cell source: the estimate-resolve.sh output. Empty or
# unparseable leaves BOUND_MIN empty, and every bound-dependent cell then renders —.
CELLS=""
if [[ "$ROW_STATUS" != merged && -n "$OVERRUN_CHECK_SH" && -n "$BOUND_MIN" && -n "$STARTED_AT" ]]; then
  # --pr is optional in cell mode and omitted here: a Phase A row has a start but no
  # PR yet, and the computation needs neither.
  if [[ -n "${BOARD_NOW:-}" ]]; then
    CELLS=$("$OVERRUN_CHECK_SH" --readout-cells \
      --bound-min "$BOUND_MIN" --started-at "$STARTED_AT" --now "$BOARD_NOW" 2>/dev/null) || CELLS=""
  else
    CELLS=$("$OVERRUN_CHECK_SH" --readout-cells \
      --bound-min "$BOUND_MIN" --started-at "$STARTED_AT" 2>/dev/null) || CELLS=""
  fi
fi
CELL_START="—"; CELL_END="—"; CELL_REMAINING="—"
# Three cells, ALWAYS non-empty when CELLS is non-empty. Use cut -f, never
# `IFS=$'\t' read` — that idiom collapses empty fields and shifts the rest.
if [[ "$ROW_STATUS" == merged ]]; then
  # A landed row is an ACTUAL, never a forecast, so it does not touch the
  # projection helper at all — both of its remaining cells are facts. Formatting
  # STARTED_AT directly also keeps the recorded Start on an UNESTIMATED merged row:
  # routing it through the helper would drop Start whenever BOUND_MIN is empty,
  # losing a value that is right there in state.
  # Guarded, not assigned outright: a pipeline with no start at all (no recorded start
  # and no createdAt fallback) has no STARTED_AT_ET, and an unguarded assignment would
  # blank the cell instead of leaving the `—` that every other unknown clock renders.
  # A pipeline that predates the start record may still have one from the createdAt
  # fallback: its Start column shows that value, labelled approximate. The Remaining
  # cell never uses it (RECORDED_START only).
  [[ -n "$STARTED_AT_ET" ]] && CELL_START="$STARTED_AT_ET"  # et_clock "$STARTED_AT"
  [[ -n "$MERGED_AT_ET" ]] && CELL_END="$MERGED_AT_ET"      # et_clock "$MERGED_AT"
  # Remaining carries the actual against the plan: a fact, measured from the recorded
  # launch to mergedAt (time-estimates.md §"Completed rows"). "—" when the start or
  # the bound cannot be read.
  CELL_REMAINING=$(actual_cell "$BOUND_MIN" "$RECORDED_START" "$MERGED_AT")
  DELIVERED_CELLS+=("$CELL_REMAINING")
  DELIVERED_REPOS+=("$ROW_REPO")
  DELIVERED_APPROX+=("${DELIVERED_APPROX_FLAG:-false}")  # Step 4's per-repo approximate qualifier
elif [[ -n "$CELLS" ]]; then
  CELL_START=$(printf '%s' "$CELLS" | cut -f1)
  CELL_END=$(printf '%s' "$CELLS" | cut -f2)
  CELL_REMAINING=$(printf '%s' "$CELLS" | cut -f3)
elif [[ -n "$STARTED_AT_ET" ]]; then
  # A running row with no bound: `Est` is `unestimated`, so BOUND_MIN is empty and
  # the projection above never ran. Projected end and Remaining are genuinely
  # unknowable without a bound — but Start is not a projection, it is the recorded
  # launch time, and it is already in state. Keep it for the same reason the merged
  # branch does: an unestimated row loses its forecast, not its history.
  CELL_START="$STARTED_AT_ET"
fi
```

**Actual cell (finished rows).** `actual_cell` is the one place a delivered row's
duration is computed. It calls `overrun-check.sh --actual-cell`, so the minute
arithmetic is the same as every other clock here, and it measures from the **recorded
launch** (`RECORDED_START`, Step 2; a `createdAt` fallback never qualifies) to `MERGED_AT` (Step 3's live `mergedAt`). The rule is
the same as the clock cells: an empty result renders `—`, never a guess.

<!-- test-anchor: board-row-actual-cell -->

```bash
actual_cell() {  # actual_cell <bound-min> <started-at> <merged-at> -> "74 min vs plan 90", "+22 min over plan", or —
  local out=""
  if [[ -n "$OVERRUN_CHECK_SH" && -n "$1" && -n "$2" && -n "$3" ]]; then
    out=$("$OVERRUN_CHECK_SH" --actual-cell --bound-min "$1" --started-at "$2" --ended-at "$3" 2>/dev/null) || out=""
  fi
  printf '%s' "${out:-—}"
}
rollup_line() {  # rollup_line <cell>... -> "3 delivered: 2 under plan, 1 over by 22 min", or nothing
  local n=0 under=0 over=0 sub=0 over_min=0 unknown=0 c m
  for c in "$@"; do
    n=$((n + 1))
    case "$c" in
      *" vs plan "*) under=$((under + 1)) ;;
      "+<1 min over plan") over=$((over + 1)); sub=$((sub + 1)) ;;
      +*" min over plan") m=${c#+}; m=${m% min over plan}; over=$((over + 1)); over_min=$((over_min + m)) ;;
      *) unknown=$((unknown + 1)) ;;
    esac
  done
  (( n == 0 )) && return 0
  printf '%d delivered: %d under plan, ' "$n" "$under"
  if (( over == 0 )); then
    printf '0 over'
  elif (( sub == over )); then
    # Every overrun is under a minute: the cells carry no seconds, so never sum them.
    printf '%d over, each by <1 min' "$over"
  elif (( sub == 0 )); then
    printf '%d over by %d min' "$over" "$over_min"
  else
    # Whole-minute overruns are summed; sub-minute ones are counted, never added to the total.
    printf '%d over by %d min plus %d under a minute each' "$over" "$over_min" "$sub"
  fi
  (( unknown > 0 )) && printf ', %d without a readable plan or start' "$unknown"
  printf '\n'
}
```

**Model cell.** Read the saved routing record for the phase the row shows, pre-PR from
session state and post-PR from the handoff (`time-estimates.md` §"Model cell"). A
merged row takes the latest phase with a readable record. Anything other than the four
known aliases renders `—`, never a guess.

```bash
model_raw() {  # model_raw <A|B|C> -> stored alias, "unrecognised" for a record that is not an
  # object with a non-empty string model (a string, a null decision, ...), or empty when
  # the phase has no record. A PR-backed row reads its handoff only; the session record is
  # the source only before a PR exists (its Phase A record never describes a later route)
  local phase="$1" raw="" hf rec=""
  if [[ -n "$ROW_PR" ]]; then
    if [[ -n "$HANDOFF_STATE_SH" ]]; then
      hf=$("$HANDOFF_STATE_SH" --owner-repo "$ROW_REPO" --path "$ROW_PR" 2>/dev/null) \
        && [[ -r "$hf" ]] \
        && raw=$(jq -r --arg t "issue-$ROW_ISSUE" --arg p "$phase" \
          '(.model_routing | if type == "object" then . else {} end) | (.[$t] | if type == "object" then . else {} end) | .[$p]
           | if . == null then empty
             elif type != "object" or (.decision | type) != "object" or (.decision.model | type) != "string" or .decision.model == "" then "unrecognised"
             else .decision.model end' "$hf" 2>/dev/null)
    fi
  else
    rec=$(sget ".repos[\"$ROW_REPO\"].tasks[\"issue-$ROW_ISSUE\"].model_routing[\"$phase\"]")
    [[ -n "$rec" ]] && raw=$(printf '%s' "$rec" | jq -r 'if type != "object" or (.decision | type) != "object" or (.decision.model | type) != "string" or .decision.model == "" then "unrecognised" else .decision.model end' 2>/dev/null)
  fi
  printf '%s' "$raw"
}
model_family() {  # model_family <stored alias> -> Opus|Sonnet|Haiku|Fable, or —
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    haiku) printf 'Haiku' ;; sonnet) printf 'Sonnet' ;; opus) printf 'Opus' ;; fable) printf 'Fable' ;;
    *) printf '—' ;;   # includes "unrecognised": a record with no usable model
  esac
}
CELL_MODEL="—"
case "$ROW_STATUS" in
  queued) ;;
  merged)
    # The latest phase that HAS a record decides, read from the handoff: after the merge
    # the handoff is deleted, so no record is left and the cell is —. A record that is
    # unusable (malformed, or an unknown model) still stops the walk and renders —; it
    # never falls back to an earlier phase's model.
    for MP in C B A; do
      MRAW=$(model_raw "$MP")
      if [[ -n "$MRAW" ]]; then CELL_MODEL=$(model_family "$MRAW"); break; fi
    done ;;
  Phase?*) CELL_MODEL=$(model_family "$(model_raw "${ROW_STATUS:6:1}")") ;;   # "Phase A", "Phase A (unconfirmed)"
esac
```

### One summary line after the table

Prose, not new columns — the same place `/subagent` reports blockers. Cover what the
rows cannot say for themselves: anything **blocked** (`blocker`, read at the same
per-mode `prs` path Step 3 used — `.repos["<key>"].prs["<N>"]` under `--all-repos`), and a
count of what is running, queued, and delivered this round.

**Qualify a count only when this board actually lacked the answer.** Each of the
three is qualified on its own terms, and the qualification is conditional — a
qualifier stated over an exact count is as misleading as an unqualified guess:

- **Running is exact** for every **PR-backed** row whose liveness was established —
  an attributed agent entry or a `prs` entry with a phase, in either case for a row
  that has a PR whose open state confirms it. Pre-PR rows are excluded whatever their
  evidence: an `.owner_repo`-attributed one renders `Phase A (unconfirmed)` and is
  named here rather than counted, and an unevidenced one is named here by issue with
  no row at all. Only the dispatching thread's live handle turns a pre-PR row into a
  counted one (Step 3) — the one asymmetry the round record does not close, because
  it records membership and not liveness.
- **Queued is exact** whenever that repo had a round record: the queue came off disk
  (Step 3), so it is the round's real queue whoever is rendering it. **It is unknown
  — not zero — only with no record and no dispatch by this thread:** there is then no
  queue to read, so no queued row renders at all, and the line says so.
- **Delivered is exact** on the same condition, for the same reason: membership came
  off disk, so the merged members *are* the round's deliveries. **It is approximate
  only where the timestamp fallback ran**, which both misses pipelines that landed
  before the earliest running start and can absorb a late merge from an earlier round.

Under `--all-repos` the condition is per repo, like the record itself: a board can
carry one repo's exact counts beside another's qualified ones, and it says which is
which rather than qualifying the whole line. An unknown must never render as a
"none", and neither an approximate nor an incomplete count as a total — and equally,
an exact count must never be hedged into either.

```text
2 running, 1 queued, 1 delivered. #1489 is over plan by 22 min; nothing blocked.
```

**Round roll-up.** One line per repo, printed only for a repo with at least one delivered
row. It tallies that repo's entries of `DELIVERED_CELLS`, selected by `DELIVERED_REPOS`,
so its count is the same delivered count the summary line states for that repo: under
plan + over plan + unreadable always equals that repo's delivered rows. A single-repo
board has one repo key and so one line. Under `--all-repos` each line is prefixed with
its repo's key, and each repo's delivered count is qualified on its own terms. A
repo whose delivered count is approximate (the timestamp fallback in Step 3) gets the
word `approximately` in front, the same qualifier the summary uses.

```bash
# DELIVERED_APPROX_FLAG (set by Step 4 per repo) is "true" where that repo's delivered
# count came from the timestamp fallback. BOARD_ALL_REPOS is the mode flag from Step 2.
ROLLUP_KEYS=()
for k in "${DELIVERED_REPOS[@]+"${DELIVERED_REPOS[@]}"}"; do
  case " ${ROLLUP_KEYS[*]+"${ROLLUP_KEYS[*]}"} " in *" $k "*) ;; *) ROLLUP_KEYS+=("$k") ;; esac
done
for k in "${ROLLUP_KEYS[@]+"${ROLLUP_KEYS[@]}"}"; do
  REPO_CELLS=(); REPO_APPROX=false
  for i in "${!DELIVERED_REPOS[@]}"; do
    if [[ "${DELIVERED_REPOS[$i]}" == "$k" ]]; then
      REPO_CELLS+=("${DELIVERED_CELLS[$i]}")
      [[ "${DELIVERED_APPROX[$i]}" == true ]] && REPO_APPROX=true
    fi
  done
  ROLLUP_PREFIX=""
  [[ "$BOARD_ALL_REPOS" == true ]] && ROLLUP_PREFIX="$k: "
  [[ "$REPO_APPROX" == true ]] && ROLLUP_PREFIX="${ROLLUP_PREFIX}approximately "
  ROLLUP=$(rollup_line "${REPO_CELLS[@]+"${REPO_CELLS[@]}"}")
  [[ -n "$ROLLUP" ]] && printf '%s%s\n' "$ROLLUP_PREFIX" "$ROLLUP"
done
```

```text
3 delivered: 2 under plan, 1 over by 22 min
```

### Refill slot census

Print the latest recorded census below the table, or after the no-round line. Read the exact repo and prefer this session’s record. The helper labels an observed session when the current thread has no census. Set `BOARD_ALL_REPOS=true` for the explicit `--all-repos` mode, otherwise `false`. Under `--all-repos`, label each line with its own repo. An absent or full-board record adds no line. Do not re-evaluate refill or mark a census notified during a board render.

<!-- test-anchor: board-slot-census -->
```bash
CENSUS_TOOL="${SESSION_STATE_SH%/*}/lib/pm-slot-census.py"
CENSUS_REPOS="${EFFECTIVE_REPO:-}"
if [ "${BOARD_ALL_REPOS:-false}" = true ]; then
  CENSUS_REPOS="${BOARD_REPOS:-}"
fi
if [ -r "$CENSUS_TOOL" ]; then
  while IFS= read -r CENSUS_REPO; do
    case "$CENSUS_REPO" in */*) ;; *) continue ;; esac
    CENSUS_ARGS=(--render --repo "$CENSUS_REPO" --state-helper "$SESSION_STATE_SH")
    if [ -n "${CLAUDE_SESSION_ID:-}" ]; then
      CENSUS_ARGS+=(--session "$CLAUDE_SESSION_ID")
    fi
    if CENSUS_LINE=$(python3 "$CENSUS_TOOL" "${CENSUS_ARGS[@]}") && [ -n "$CENSUS_LINE" ]; then
      if [ "${BOARD_ALL_REPOS:-false}" = true ]; then
        printf '%s · %s\n' "$CENSUS_REPO" "$CENSUS_LINE"
      else
        printf '%s\n' "$CENSUS_LINE"
      fi
    fi
  done <<< "$CENSUS_REPOS"
fi
```

---

## Step 5: Record the render against the freshness floor

`/board` is a table-render site like dispatch, the heartbeat, and the `/leave-by`
check-in, and it shares **the same** durable clock rather than keeping a second one —
`.repos["<key>"].table_render["<session>"]`. Recording here is what lets an on-demand
board reset the hour: a user who just asked for the board does not also need the
floor to volunteer one.

The record is keyed **per repo**, so the loop below is the shape in both modes: one
iteration over the single invoking repo by default, one per repo the board carried
under `--all-repos`. `ROW_REPO` and `ROW_ACTIVE` are that repo's own key and its own
rendered non-completed count — never the invoking `EFFECTIVE_REPO` and never a combined total.

```bash
# ROW_ACTIVE = rows rendered FOR THIS REPO whose liveness is PROVEN: confirmed
# running rows (PR-backed, or a pre-PR row the dispatching thread holds a handle for)
# plus queued rows. `Phase A (unconfirmed)` rows are deliberately NOT counted — this
# number arms or disarms a floor, and an unproven row must do neither. Completed rows
# are excluded, and so are pipelines named only in the summary line.
# ROW_UNCONFIRMED = the `Phase A (unconfirmed)` rows rendered for this repo. It is not
# added to ROW_ACTIVE; it only distinguishes the two ways a 0 can arise (below).
# Both stay caller-declared. The round record makes MEMBERSHIP derivable, but not
# these: proven liveness comes from the agent list, the `prs` phase, and a live merge
# read per PR — none of which the freshness clock may do — and .pipelines is
# append-only. Substitute the integers per repo; the
# guard below catches an unsubstituted placeholder. Default mode: ROW_REPO is Step 2's
# EFFECTIVE_REPO and the loop runs once.
for ROW_REPO in <each repo whose rows this board carried>; do
  ROW_ACTIVE=<proven-live non-completed rows rendered for ROW_REPO in the table above>
  ROW_UNCONFIRMED=<`Phase A (unconfirmed)` rows rendered for ROW_REPO>

  if [[ -z "$TABLE_FRESHNESS_SH" ]]; then
    : # Step 0 already printed the DEGRADED line for an unresolved helper.
  elif [[ -z "$ROW_REPO" ]]; then
    echo 'DEGRADED: repo key unresolved — this board is not recorded against the table-freshness floor'
  elif [[ ! "${ROW_ACTIVE:-}" =~ ^[0-9]+$ ]]; then
    echo "DEGRADED: active count for $ROW_REPO is not an integer — that repo's board is not recorded against the table-freshness floor"
  elif [[ "$ROW_ACTIVE" -eq 0 && "${ROW_UNCONFIRMED:-0}" -gt 0 ]]; then
    # ROW_ACTIVE is 0 while ROW_UNCONFIRMED is not: this repo's only non-completed
    # rows are `Phase A (unconfirmed)` (completed rows may still be on the board).
    # Neither answer is available: a positive count would ARM the floor on liveness
    # nothing proved, letting a crashed dispatch hold it open forever, and a 0 would
    # DISARM a round that may well be running. So record nothing and say which it
    # was — the floor keeps whatever it already had, the only claim the evidence
    # supports.
    echo "DEGRADED: $ROW_REPO has no proven-live rows, only $ROW_UNCONFIRMED unconfirmed pre-PR row(s) — not recorded, since neither arming nor disarming the freshness floor is supported by that evidence"
  elif [[ "$ROW_ACTIVE" -eq 0 ]]; then
    # No proven rows AND no unconfirmed ones, yet a table was printed — Step 3 forms
    # a round only from a running, unconfirmed pre-PR, or queued row, so this is a
    # miscount rather than a terminal board, and passing it through would DISARM a
    # floor whose round is still live. Refuse it loudly instead.
    echo "DEGRADED: active count for $ROW_REPO is 0 on a rendered board — rows miscounted; not recorded, since a 0 here would disarm a live floor"
  else
    "$TABLE_FRESHNESS_SH" --note-rendered --active "$ROW_ACTIVE" \
      --repo "$ROW_REPO" --session "$TF_SESSION" --surface board \
      || echo "DEGRADED: table-freshness clock not recorded for $ROW_REPO — the floor may fire again shortly"
  fi
done
```

**Why per repo and not one call.** The clock is keyed
`.repos["<key>"].table_render["<session>"]`, so a single call records one repo and
leaves every other repo's floor firing at a user who is looking at those rows right
now — and the combined count it wrote would be wrong in the one record it did reach.
Repos with no rows on this board are not touched: nothing was rendered for them.

**Only ever call this when a table was actually printed.** The no-round path of
Step 4 prints none, so it records nothing: stamping `last_rendered_at` without a
table restarts the hour and hides a board that has already gone stale, which is the
exact failure the floor exists to prevent. A render that did not happen is worse
recorded than not recorded.

**`/board` never records a terminal board.** Step 3 forms a round only when something
is running, an evidenced pre-PR row exists, or something is queued. `ROW_ACTIVE` is
therefore ≥ 1 on every board except the all-unconfirmed one, which records nothing at
all rather than guessing — which is why the remaining computed `0` is refused above
as a
miscount rather than passed through. The `--active 0` disarm belongs to the flows
that actually end a round: `/subagent`'s round-end render, `/pause`, and `/end`
(`time-estimates.md` §"Teardown is by data"). A reader does not end a round by
looking at it.

**`/board` records; it does not arm.** Arming the floor watch is `/subagent`
Step 7.3's job once per session, with `/pause-resume` and `/end-resume` re-arming a
resumed round. `/board` in a thread with no armed watch still records correctly — the
record is what the watch reads, so an arm that comes later finds a current clock.

A `TABLE FLOOR:` line from that watch is an instruction to render, and `/board`
satisfies it: run it, and Step 5 clears the line for the next hour.

---

## Boundaries

- **Read-only apart from Step 5.** No dispatch, no launch, no merge, no phase
  transition, no PR write. A board that is out of date is answered by running
  `/board` again, never by nudging a pipeline.
- **Never re-derive a start.** Step 2's order is the whole contract; a start that
  moves between two `/board` calls is a bug, not a refresh.
- **Never widen the round to fill the table.** An empty board is a real answer
  (Step 4), and history is not a substitute for it.
