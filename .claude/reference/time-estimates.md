# Time Estimate Vocabulary

> This document is the single source of truth for capture-time estimates. Both
> skills — `/issue-maker`, `/start-issue` — share this table and format.
> The tier table below is derived from measured merge history by the formula in
> "The Rounds-Based Estimate", and is re-tuned as history accumulates —
> see [`estimate-actuals.md`](estimate-actuals.md) for the current measured minutes
> and rounds per tier (regenerated via `estimate-log.sh --rollup`).

## Format

```
Est: {lo}–{hi} min · plan on {bound}
```

- `{lo}` and `{hi}` — expected wall-clock range in whole minutes.
- `plan on {bound}` — the planning bound: the single number a day-planner reserves.
  Always equals `{hi}`.
- Both values are plain integers separated by an en-dash (`–`, U+2013).

**Example:** `Est: 120–180 min · plan on 180`

**Machine-parse pattern:** `^Est:\s+(\d+)–(\d+)\s+min\s+·\s+plan\s+on\s+(\d+)$`

Group 1 = lo, Group 2 = hi, Group 3 = planning bound. A valid estimate requires Group 1 < Group 2 (lower bound < upper bound) and
Group 3 == Group 2 (planning bound must equal upper bound). Reject lines where either
constraint fails — e.g. `Est: 30–15 min · plan on 15` (inverted bounds) or
`Est: 60–90 min · plan on 180` (mismatched planning bound) are both malformed. Later increments
(dispatch makespan, actuals logging) read estimates from issue bodies using this pattern.

## Measurement Window

The estimate measures **wall-clock elapsed time from issue claim to PR merged** in a
single attended pipeline:

- **Start:** the moment the coding thread claims the issue (before any repo reads or
  planning).
- **End:** the GitHub merge timestamp on the squash-merged PR.
- **Scope:** implementation → local review → push → AI-review rounds (CodeRabbit /
  BugBot / Greptile) → CI → merge.
- **Attended** means the session is actively driving — a human is available to
  approve CI, respond to review escalations, and trigger the next phase. Idle wait
  time (CI queue, reviewer latency during a session) is included because it is real
  wall-clock time from a day-planner's perspective.
- **Out of scope:** overnight / unattended queuing, multi-agent parallel dispatch,
  cross-timezone handoffs. The unattended margin is increment 4's concern.

## The Rounds-Based Estimate

An estimate is **coding time plus review-and-CI rounds**, never coding time alone:

```text
est = coding + rounds × 30, rounded up to the nearest 30-minute multiple
```

A **round** is one push-to-push cycle: fix, push, wait for the AI reviewers and CI to
report on the new SHA. Its cost is roughly fixed and largely independent of how big
the change is, which is why a flat per-round unit prices a pipeline better than
scaling the coding guess. `{lo}` applies the tier's low coding figure and low round
count, `{hi}` applies both highs, and `{bound}` is `{hi}` as always. Both terms are
multiples of 30 and the result is rounded up to a 30-minute multiple, so every
published value is a whole number of half-hours.

The two terms divide the pipeline at PR open: `coding` prices claim → PR open, and
`rounds × 30` prices PR open → merge. That split is what makes the estimate
recalibratable — the measurement below sees only the second stretch, so it re-tunes
the round counts without touching the coding figures.

### Measured inputs

Measured **2026-09-07** over the **40 most recently merged PRs** in this repo, of
which **35 were attended** — open-to-merge under 10 hours (`gh pr list --state merged
--limit 40 --json number,createdAt,mergedAt,commits`; `--limit` above 40 trips the
GraphQL node cap). That 10-hour cut is an **attendance filter for this derivation
only — not the rollup's outlier rule**: `estimate-log.sh` flags at
`actual_min > bound × 3` and *keeps* flagged rows in its quantiles. The two are
computed over different populations and are not expected to agree; the
reconciliation below gives both figures side by side.

| Input | Measured (n=35) |
|-------|-----------------|
| Rounds per PR (PR total commit count, the round proxy) | median **3**, mean **4.3**, p75 **7** |
| Minutes per round (open-to-merge ÷ commits) | median **38.5** |
| Open-to-merge wall clock | median **122 min**, mean **185 min**, p75 **288 min** |

**The round count is a proxy, and the 30-minute unit is set to match it.** A PR's
total commit count includes the pre-open implementation commit, so it runs about one
high as a count of review-and-CI cycles; correspondingly, dividing total open-to-merge
time by that count gives 38.5 min per "round" only because it spreads the pre-open
work across them. Pricing the proxy's rounds at the stricter 30 min re-centres the
two errors against each other, and the coding term carries what is left. What makes
this safe rather than sloppy is that `estimate-log.sh` measures rounds the *same* way,
so the table and the rollup that re-tunes it never drift onto different yardsticks.

**Reconciliation with `estimate-log.jsonl`.** The log reports a much lower median —
164 rows for this repo spanning PRs 1256–1662, attended median **61.67 min** (140 rows
under the same 10-hour cut) and median **2** rounds against the 40-PR sample's 122 min
and 3. Applying the log's *own* rule instead of the attendance cut — flag at
`bound × 3`, keep the flagged rows — raises that to the **75.25 min** the published
rollup carries on its `Unknown` row over all 163 such rows. Both figures are correct
for their population; the gap is the excluded long tail, not a disagreement. That is a
window difference,
not a contradiction, and the direction is the tell: the log reaches back over four
times as far, so it is dominated by the older, smaller, one-commit PRs that the recent
window has largely stopped producing. Both samples start at `pr_created` (only 3 of
the 164 rows carry a claim comment), so they measure the same stretch of the pipeline.

**The recent 40-PR window is therefore the calibration base**, because it reflects the
review stack we actually run today rather than an average over the one we used to. The
log is the instrument for re-tuning, not for the initial derivation: as claim-comment
starts accumulate and the rows age out, `estimate-log.sh --rollup` reports measured
rounds beside measured minutes per tier, and the round counts below are re-tuned from
that table rather than re-derived by hand.

**Re-tune from the rounds column, not by dividing the minutes column.** The rollup's
minutes span **claim → merge** (`pr_created` fallback, which is what all but 3 of the
current rows use), so they price the whole pipeline and are the right comparison for
`{bound}` — which is also claim → merge. They are *not* the open → merge stretch the
30-minute per-round unit was derived from, so `minutes ÷ rounds` off that table
overstates the per-round cost by roughly the coding term. The gap is invisible today,
because `pr_created` starts make the two spans identical; it opens exactly as claim
comments accumulate. Re-tune the **round counts** from the rounds column; re-derive
the per-round unit only from an open → merge measurement like the one above. When the log's attended round median rises
to meet the recent window's, the two samples have converged and the log alone suffices.

## Tier → Time Table

| Tier | Coding | Rounds | Range | Planning bound | Estimate line |
|------|--------|--------|-------|---------------|---------------|
| **Light** | 30 min | 1–2 | 60–90 min | 90 min | `Est: 60–90 min · plan on 90` |
| **Standard** | 30–60 min | 3–4 | 120–180 min | 180 min | `Est: 120–180 min · plan on 180` |
| **Heavy** | 60–90 min | 5–7 | 210–300 min | 300 min | `Est: 210–300 min · plan on 300` |
| **XL** | — | — | 180–360 min | 360 min | `Est: 180–360 min · plan on 360` |

Worked, so the arithmetic is checkable rather than asserted — Standard: `{lo}` =
30 + 3×30 = 120, `{hi}` = 60 + 4×30 = 180. Heavy: `{lo}` = 60 + 5×30 = 210,
`{hi}` = 90 + 7×30 = 300.

The round counts track the measured distribution rather than being picked: the
3-round median sits inside Standard, the 7-round p75 is Heavy's ceiling, and Light's
1–2 covers the 16 of 35 attended PRs that merged in two commits or fewer. Standard's
`{hi}` of 180 min likewise clears the measured 122-min median and sits 5 min under
the 185-min mean, where the retired seed value of 90 sat well below both.

**Tier vocabulary** is identical to `tier-inference.md` (issue-maker): Heavy / Standard / Light, evaluated using the same signals. **XL is not one of
them** — see below.

### The XL row — a bound marker, not a rounds row (issue #1680)

Light, Standard and Heavy are derived from `coding + rounds × 30`. **XL is not**, which
is why its Coding and Rounds cells are empty rather than filled with a guess. It exists
for one job: letting a body *say* that its planning bound is above three hours, so the
time trigger can be read off the issue rather than inferred. `180–360` is the honest
shape of "we know this is over three hours and we do not know by how much".

**The row is fixed, and does not track `SPLIT_OVER_MIN`.** Its numbers coincide with that
knob's default (`pm-config.md` `## Budget`) because both were chosen against the same
three-hour line — not because one is computed from the other. Retuning the knob does not
move this row, and must not: a published `Est:` line is a historical record that
`estimate-log.sh` classifies by exact `{lo}/{hi}` pair, so a row that floated with a
config value would silently re-tier every issue filed under a previous setting and make
the rollup uninterpretable. The threshold decides *when the trigger fires*; the
vocabulary decides *what a body can say*. Keeping them independent is what lets a repo
raise the threshold to 300 without invalidating a single estimate already written down.

It is a normal estimate line and needs no parser exception: `180 < 360` and
`bound == 360`, so the machine-parse pattern above is unchanged. `estimate-resolve.sh`
echoes it verbatim, `estimate-log.sh` maps `180/360` to tier `XL`, and `makespan.sh`
sums it like any other pair of finite integers.

**Two consequences worth stating plainly:**

- **XL is never inferred from a description.** Description-based classification tops out
  at Heavy (`tier-inference.md`), so a big-sounding ask stays Heavy. XL is set only by an
  explicit upward adjustment (with the one-sentence reason the Default paragraph above
  already requires), a `size:XL` / `size:XXL` label, or a recalibrated actual
  (`estimate-actuals.md`). Keyword-inferring it would force splits on single-seam issues
  whose slices are not independently mergeable.
- **XL is not the only row that trips the split trigger.** The trigger is `bound >
  SPLIT_OVER_MIN`, strictly — so Heavy's 300 fires it too, and Standard's 180 does not
  (that is the boundary case: exactly 180 is not "over 180"). XL widens what the
  vocabulary can *express*; it is not the definition of "too long".

**Default:** use the table row for the issue's tier. Do not adjust unless scope
clearly warrants it — e.g., a Standard-tier issue touching a single well-understood
file may be closer to Light (60–90 min). State the reason in one sentence when
adjusting; never adjust silently.

**Estimate lines inside the rendering examples** further down this file — and the
matching examples in `/board`, `/leave-by`, and `/subagent` — are illustrative inputs
chosen to exercise the on-track, overrun, merged and queued branches. They are not
tier-table rows and are deliberately not maintained against the table above; changing
them would break the arithmetic each example teaches.

## Usage by Skill

| Skill | Behavior |
|-------|----------|
| `/issue-maker` | Infer tier from the issue signals, look up the estimate line, add `## Estimate` section to the issue body before filing. |
| `/start-issue` | Surface the estimate in the ready-to-code summary. Same fallback logic as `/issue-maker`. |
| `/pm` | Show `Est:` line under each suggested issue. Resolved via `estimate-resolve.sh`. |
| `/subagent` | Show `Est:` line in the launch report and completion summary. Resolved via `estimate-resolve.sh`. |
| `/wave` | Show batch makespan after the wave block. Computed via `makespan.sh`. |

Read this file through the standard candidate order (`portable-skill-resolution.md`):
`$HOME/.claude/skills-worktree/.claude/reference/time-estimates.md` first, then
`$HOME/.claude/reference/`, then `.claude/reference/`. If unavailable, print
`DEGRADED: time-estimates.md not found (checked all three paths) — using inline fallback`
and use the inline values from the table above; never silently omit the estimate.

---

## Batch Makespan Model (increment 3)

The batch makespan answers "when will this batch finish?" — a number per-issue estimates alone cannot give because pipelines overlap, chains serialize, and a shared reviewer cap throttles throughput.

**Helper:** `makespan.sh` (same resolution order as other scripts). Input: JSON object `{"issues":[{"num":N,"est_lo":lo,"est_hi":hi,"deps":[...]},...]}` where `est_lo`/`est_hi` are minutes or `null` for unestimated issues. Output: one line — `lo–hi [h|min] · binding: <bound> · plan on ~HH:MM AM/PM ET`.

### Three bounds; makespan = max of all three

| Bound | Formula | When binding |
|-------|---------|--------------|
| **parallel-work** | `max(max(est_hi), sum(est_hi) / ceiling)` | Most batches — implementation time dominates |
| **critical-chain** | Longest `Depends on` path (sum of `est_hi` along that path) | Any batch with a serialized increment chain |
| **reviewer-throughput** | `n_issues × (60 / 5)` = `n × 12 min` | Large batches of fast issues (Light tier or faster) |

The reviewer-throughput floor uses **5 reviews/hour** — the CodeRabbit Pro cap from `cr-github-review.md` "Rate Limits". When this bound is binding, the report says so: adding more parallel agents stops helping because CR is the bottleneck.

**Concurrency ceiling:** 4 (from `subagent-orchestration.md`; configurable via `--ceiling`).

### Unestimated issues

An issue with no `## Estimate` section and no complexity tier label resolves to `unestimated`. `makespan.sh` uses the Standard-tier fallback (120/180 min) for unestimated issues so the batch always has a result; the count of fallbacks is noted in the output line. `estimate-resolve.sh` exits 2 and prints `unestimated` for fully unresolved issues — never a blocker for dispatch.

### Output format

```
45 min–1.5 h · binding: parallel-work · plan on ~10:30 PM ET
2.5 h–4.5 h · binding: critical-chain · plan on ~1:30 AM ET
1.5 h (1 unestimated → Standard fallback) · binding: reviewer-throughput (6 issue(s) × 12 min/review at 5/hr) · plan on ~7:00 PM ET
```

The finish clock time is `now + makespan_hi` in Eastern Time.

---

## Progress Readout Format (increment 5)

The readout answers "how far along is this pipeline?" using elapsed wall-clock time and the planning bound. One format, used everywhere progress comes up: in-flight heartbeats, on-demand answers, and chip-launched thread status messages.

```
Est {bound} · {elapsed} elapsed · on track — likely done in ~{remaining}
Est {bound} · {elapsed} elapsed · running slow — revised finish ~{revised_total} total
```

### Field definitions

| Field | Value |
|-------|-------|
| `{bound}` | Planning bound from the issue's `## Estimate` section (e.g. `90 min`, `1.5 h`) |
| `{elapsed}` | Wall-clock time since the issue was claimed (claim-comment timestamp → PR `createdAt` fallback) |
| `{verdict}` | `on track` when elapsed ≤ bound; `running slow` when elapsed > bound |
| `{remaining}` | `bound − elapsed` (on-track path only) |
| `{revised_total}` | `elapsed × (elapsed / bound)` — pace-scaled: a pipeline 2× over budget projects 4× total (running-slow path only) |

**Duration formatting:** values < 60 min use `N min`; values ≥ 60 min use `N h` or `N.N h` (tenths, dropping trailing zeros).

**Examples:**
- Bound 90 min, elapsed 45 min → `Est 90 min · 45 min elapsed · on track — likely done in ~45 min`
- Bound 90 min, elapsed 2 h (120 min) → `Est 90 min · 2 h elapsed · running slow — revised finish ~2.7 h total`

### Pace model

Simple elapsed/bound ratio — no phase weighting. When elapsed ≤ bound the pipeline is on track regardless of which phase it is in; the first calibration rows are too sparse to weight A/B/C differently. Revisit once actuals accumulate in `estimate-actuals.md`.

### Helper: `overrun-check.sh --readout`

`overrun-check.sh --readout --pr N --bound-min M --started-at ISO8601` computes and prints the readout line to stdout (exit 0 always). No window, no state marker — safe to call on every heartbeat tick. When the helper is unavailable, compute inline using the formulas above.

### Usage by surface

| Surface | When to emit |
|---------|-------------|
| `/subagent` heartbeat (Step 8.5) | Superseded by the "Running now" table below — the readout's verdict now lives in that table's Remaining column |
| `/subagent` on-demand | When the user asks "how far along?" — answer with the table below, so single- and multi-pipeline answers share one shape |
| `/pm day` D5 heartbeat | Superseded by the "Running now" table below (issue #1527) — the readout's verdict now lives in that table's Remaining column, for the whole round rather than one pipeline at a time |
| Chip-launched thread | Lead the **first status message** with the readout; repeat whenever the user asks for a progress update |

---

## "Running now" Table (increment 6)

The readout answers "how far along?"; it does not answer "when will this land?". A
reader juggling several sub-threads — testing between rounds, filing the next batch
as results arrive — has to plan against a clock, and prose bullets carrying only a
duration force them to remember launch times and do the arithmetic themselves.

**One table, everywhere a round is dispatched.** The moment a batch is filed or
queued, and on every later multi-pipeline progress update, the thread renders one
table covering **every issue in the round, in execution order** — queued rows
included. It replaces the bulleted-list shape, not just augments it.

### Columns

| Column | Value |
|--------|-------|
| **Issue** | `#N` |
| **Scope** | Short description, truncated to 40 chars (`cut -c1-40`) so each row stays one line |
| **Status** | `queued` for a not-yet-launched row; `merged` for one that has landed; otherwise the phase — `Phase A`, `Phase B`, `Phase C` |
| **Model** | Family name on the issue — `Opus`, `Sonnet`, `Haiku` or `Fable` — for the phase the row shows (see "Model cell" below). `—` when queued or when no readable record exists |
| **Est** | `Est: {lo}–{hi} min · plan on {bound}` from `estimate-resolve.sh`, or `unestimated` |
| **Start (ET)** | Wall-clock launch time, e.g. `12:18 PM` |
| **Projected end (ET)** | On-track: start + planning bound. Over the bound: the pace-scaled revised finish |
| **Remaining** | On-track: `bound − elapsed`. Over the bound: the overrun marker `+{over} over plan`. On a `merged` row: the actual against the plan, `{actual} min vs plan {bound}` or `+{over} min over plan` (see "Completed rows") |

**Queued rows carry `—` in all three clock columns** — Start, Projected end, and
Remaining. Nothing has started, so there is nothing honest to print; the row exists
to show run order and the estimate.

**A started row never shows an ETA in the past.** Once elapsed exceeds the planning
bound, the row switches to the revised finish plus the overrun marker, keeping the
same on-track / running-slow semantics the readout above already has.

**Completed rows carry `merged` in Status, and an actual rather than a projection.**
A row whose PR has landed keeps its recorded Start, shows the delivered clock time in
`Projected end`, and carries the actual against the plan in `Remaining`. The `merged`
status is what marks those cells as facts instead of forecasts: a landed PR must never
read as a future-tense claim, and re-labelling the column per row would give one table
two column meanings. Delivered time is the PR's own `mergedAt`, read back like every
other timestamp here and never taken from the render-time clock.

- **Which start it measures from.** The board's recorded launch time: the
  `pipeline_started_at` on the PR's `prs` entry, else the issue's `pipelines` `started_at`
  (`/board` Step 2). It is **not** `estimate-log.sh`'s start, which runs from the issue
  claim and so reads longer. The two numbers differ; do not compare them.
- **Actual against plan.** `overrun-check.sh --actual-cell --bound-min M --started-at S
  --ended-at E` prints `{minutes} min vs plan {M}` when the row landed within its
  planning bound (floored minutes), or `+{over} min over plan` past it (`+<1 min over
  plan` under a minute). It reuses the same ISO parse and minute arithmetic as the
  clock cells; there is no second estimator.
- **Em dash, never a guess.** An unestimated row (no bound), or a row whose start or
  `mergedAt` cannot be read, renders `—` in `Remaining`. The Start and Projected-end
  cells follow their own rules above.
- **Round roll-up.** One line after the summary, when at least one row is delivered:
  `3 delivered: 2 under plan, 1 over by 22 min`. Under plan, over plan and unreadable
  rows partition the delivered count, so the three always sum to it. Several overruns
  sum their minutes; an unreadable row adds `, N without a readable plan or start`.
  When the delivered count is approximate (the timestamp fallback), the line says
  `approximately` in front.

### Example

```markdown
**Running now**

| Issue | Scope | Status | Model | Est | Start (ET) | Projected end (ET) | Remaining |
|-------|-------|--------|-------|-----|-----------|--------------------|-----------|
| #1512 | Universal dispatch + progress table | Phase B | Sonnet | Est: 90–180 min · plan on 180 | 12:18 PM | 3:18 PM | 1.4 h |
| #1489 | Rebuild the escalation retry window | Phase A | Opus | Est: 45–90 min · plan on 90 | 12:41 PM | 2:03 PM | +22 min over plan |
| #1480 | Key catalog entries on normalized path | merged | Haiku | Est: 15–30 min · plan on 30 | 12:18 PM | 12:44 PM | 24 min vs plan 30 |
| #1504 | Re-anchor the scripts README gate | queued | — | Est: 15–30 min · plan on 30 | — | — | — |
```

### Model cell

The Model cell is read from the routing record `model-route.sh` saved for the issue
before its launch (`task-model-routing.md` §"State and dispatch integration"), never
from the chat or from a guess:

- **Pre-PR (no PR yet):** `.repos["<key>"].tasks["issue-N"].model_routing["<phase>"].decision.model`
  in the session state. This is the only time the session record is read.
- **Once a PR exists:** `.model_routing["issue-N"]["<phase>"].decision.model` in that
  PR's handoff only. A missing or unreadable handoff, or a missing phase record, renders
  `—`; the session record is never a fallback here.
- **`<phase>`** is the letter of the row's Status (`A`, `B`, `C`). A `merged` row shows
  the latest phase that has a record (`C`, then `B`, then `A`), read from the handoff only.
  The parent deletes the handoff after the merge, and the session record holds Phase A
  alone, so a merged row whose handoff is gone renders `—` rather than the Phase A model
  presented as the latest route. A record that is malformed (not an object with a string
  model, for example the string `bad`) or holds an unknown model also renders `—` and stops
  the walk, rather than falling back to an earlier phase.
- The stored value is a lowercase alias (`haiku`, `sonnet`, `opus`, `fable`); the cell
  renders its family name. Anything else, a missing field or an unreadable file renders
  `—`. A queued row renders `—` without a lookup.

`/board` is the renderer that reads this; `/subagent` Steps 7.2 and 8 and `/pm` (which
renders through `/board`) carry the same column set.

### Helper: `overrun-check.sh --readout-cells`

`overrun-check.sh --readout-cells [--pr N] --bound-min M --started-at ISO8601 [--now ISO8601]`
prints ONE tab-separated line — `{Start}\t{Projected end}\t{Remaining}` — for a single
started row (exit 0 always). Same inputs, same pace model, and the same
no-window/no-state-marker guarantee as `--readout`, whose output it leaves untouched.

- **`--pr` is optional here** (and in `--readout`), required only on the breach path
  that keys session state by PR. A Phase A pipeline has a `started_at` but no PR yet,
  so callers must be able to omit it — demanding one turned a launch table with real
  clocks into em dashes on the next heartbeat tick. Supply it and it is still validated.

- Both clock cells are ET `%-I:%M %p` with **no** `ET` suffix; the column headers carry
  the zone.
- On track: `Projected end = start + bound`, `Remaining = bound − elapsed`.
- Over the bound: `Projected end` is the pace-scaled revised finish, **floored at
  `--now`** so it is never a clock time in the past; `Remaining` becomes
  `+{over} over plan` (e.g. `+22 min over plan`) — rendered `+<1 min over plan`
  for the first 59 s past the bound, so a row in the overrun branch never reads
  as on-plan.
- Consume with `cut -f1`/`-f2`/`-f3`, **not** `IFS=$'\t' read` — that idiom collapses
  empty fields and shifts the rest.
- Prints nothing (still exit 0) when a timestamp will not parse or the start is in the
  future; render `—` in that case, exactly as for a queued row.

When the helper is unavailable, leave the three clock columns blank or `unestimated`
per the caller's degraded-mode rule — never omit the table.

### Deadline variant: the `By {H:MM} ET` column (issue #1525)

When a deadline is armed — `/pm --window`, or a leave time declared through `/leave-by` — the
leave-time check-in renders **this same table plus one trailing column**, headed `By {H:MM} ET` and
holding `finishes by deadline` or `parks` per row. It is an added column, never a different table:
the reader comparing "what is running" against "what survives the deadline" should not have to
reconcile two shapes.

**One case short-circuits the comparison: a row the user chose to launch anyway.** When
`.window.launch_decisions[<issue>].decision` is `launch_anyway` **and** that record's
`deadline_epoch` equals the armed one, the verdict is `parks` regardless of the row's projected
finish (issue #1679). The user answered `/subagent` Step 7's overrun menu by taking a pipeline that
will be parked resumably rather than one that lands — reading it back as `finishes by deadline`
would launder a deliberate park into a promise. The deadline equality is load-bearing: a record
naming a *previous* `deadline_epoch` was an answer about a different clock and is ignored, so a
re-declared later time lets the row be judged normally again.

For every other row the verdict is computed, not judged, and it reads the **same projected finish
the row already displays** — the on-track `start + bound` while a row is inside its bound, and the pace-scaled
revised finish once it is over (the `Projected end` rules above). `finishes by deadline` when that
effective projected finish is at or before `deadline_epoch`. Comparing the original bound instead
would let an overrun row claim `finishes by deadline` while its own `Projected end` cell shows a
clock time past the deadline — the row contradicting itself, in the one direction that costs the
user the guarantee. **Every other case is `parks`** —
a queued row, an unestimated row, an overrun row whose revised finish will not resolve, and any row
whose start or bound would not read. Fail closed: a
wrong `parks` costs one pipeline a resumable delay, while a wrong `finishes by deadline` costs the
user the guarantee the deadline existed to buy (`leave-time.md` §"Why every unknown resolves to
`parks`").

### Start times come from state, never from the clock at read time

Each pipeline's launch timestamp is recorded **once, at spawn**, into
`.repos["<key>"].pipelines["<issue>"].started_at` (issue-keyed — no PR exists yet) and
copied verbatim into `.prs["<pr>"].pipeline_started_at` once Phase A creates the PR.
Every later render reads it back. Re-deriving it — from `gh pr view --json createdAt`,
or from "when this tick noticed the pipeline" — would move Start on every rebuild
after a context compaction, which is precisely what the recorded value prevents.
`createdAt` stays a last-resort fallback for pipelines that predate the record.

### Round membership comes from state too (issues #1604, #1712)

`pipelines` records launches, not queued members or round boundaries. Dispatch
records the ordered whole round in `.repos["<key>"].rounds["<session>"]`:

| Field | Value |
|-------|-------|
| `members` | Issue-number strings in execution order, including queued members |
| `dispatched_at` | ISO-8601 UTC, retained on same-round re-entry and reordering |
| `session` | The stable dispatch owner, matching the slot key |

`/subagent` Step 7.0 writes only its own slot before the first spawn; `/wave`
writes nothing. Whole-record CAS protects the read/write gap. The caller
declares `ROUND_MODE`. `new` (the initial `/pm` batch) replaces a different
member set and stamps a fresh `dispatched_at`. `extend` (a refill, and a launch
after `/pm resume`) keeps the recorded order, appends issue numbers that are
not already members, and preserves `dispatched_at` plus any unknown fields.
A supplied set that is already contained does not shrink the record. When
`ROUND_MODE` is unset, a live record is treated as `extend` and a missing
record is a fresh write. The same-set rules are unchanged: identical order
writes nothing; a reorder updates `members` only and keeps `dispatched_at`.

A failed teardown leaves that record in place. The next initial batch has to
declare `new`, or the default `extend` unions the new picks onto the finished
round. Step 8 teardown clears the slot only when `ENDED_ROUND_ISSUES` is the
full recorded membership shown on the terminal board, including finished
members from earlier refills. The order is: emit that board, record
`--note-rendered --active 0`, then store null. A list of only the latest picks
does not match, and the slot stays. Teardown never clears a sibling.
Unidentified sessions degrade without writing a shared default slot.
No heartbeat age supplies permission to overwrite another owner.

`/board` renders every selected running, merged, and queued row. There is no
row cap; a 15-row round is normal. Each row is one physical Markdown source
line. Titles collapse CR, LF, and tab to spaces before the 40-character Scope
cut, then escape `\` and `|`. Terminal visual wrapping is not a second row.

A cold row costs a title lookup and an estimate lookup, and a PR-backed row
also reads live PR status. Titles and estimates for the rendering session's
own round are cached by `board-meta-cache.sh`, keyed by session, then
`dispatched_at`, then issue. Stored estimate exits are 0 (body), 1 (tier
fallback), and 2 (`unestimated`). Empty titles and exits 3 and 4 are not
stored, so the next render looks them up again. A new `dispatched_at` drops
the previous round's entries. A corrupt file or a failed write is a miss;
the live lookup still runs. Observers with no own round do not read the cache.
Live PR `state`, `mergedAt`, start times, and freshness are never cached.

`round-membership.sh` selects the invoking session's own ordered queue/completed
membership. A separate observer reads a deterministic, deduplicated union labelled
`Recorded rounds (observer view)`, with queued liveness unconfirmed; union counts
are not one dispatch clock. Running rows keep their repo scope as capacity
context, and the existing running/pre-PR evidence rule still opens the board.
Membership alone never proves a live round. `--all-repos` retains each repo's own
selection and scope label.

Old `.round` records are read-only compatibility evidence. An attributed legacy
record is shadowed whenever its owner has a new slot key, including a null
teardown tombstone; unattributed legacy evidence is retained. Known absent records
use the labelled no-record fallbacks. Unknown or malformed state degrades rather
than becoming a fabricated empty round. These repo siblings are not lifted by
`--session-view`; no migration or new generic CAS interface is needed.


Membership selection requires an explicit valid session ID. An empty, default,
null or malformed identity is a usage error; `/board` labels the degradation and
uses its no-record fallbacks. A distinct identified observer can still read the
recorded-round union. The table-freshness default clock remains unchanged.

### Usage by surface

| Surface | When to emit |
|---------|-------------|
| `/subagent` launch (Step 7) | Immediately after the batch is filed/queued — the whole round, launched rows and queued rows alike |
| `/subagent` heartbeat (Step 8 item 6) | Re-render every tick: Start unchanged, Remaining recomputed, queued rows flipping to started as they launch |
| `/subagent` on-demand | Same table when the user asks "how far along?" |
| `/board` | The same table on demand, in any orchestration thread — the named command for the question `/subagent`'s on-demand answer handles in prose (issue #1581). **Complete from any thread for a recorded round** (issue #1604): queued rows are the members with no `started_at` and delivered rows the members whose PR merged, both exact and neither qualified. **Partial only for a round with no record** — one dispatched before that field existed, or whose write degraded: a thread that did not dispatch it then renders no queued rows and reports its delivered count as approximate (the timestamp fallback misses anything that merged before the earliest running start, and can absorb a late merge from an earlier round), saying so both times. Running rows rebuild fully from durable state either way, with merge state read live per PR (`gh pr view --json state,mergedAt`) — the one field the board does not take from disk. The dispatching thread keeps one advantage in both cases: only a live agent handle confirms a **pre-PR** row, which is liveness, not membership |
| `/pm` | **Adopted** (issue #1527). The round's progress view is this table, rendered by running `/board` rather than by a second copy of the mechanics: `/subagent` Step 7.2's launch table serves a dispatch turn whose batch *is* the round (a refill landing beside still-running pipelines renders `/board` instead, so the heading is not read against a subset), the day-mode D5 heartbeat carries it on the freshness trigger below (one line otherwise), and any progress question answers with it. `/pm` is the dispatching thread, so the board renders **complete** — its own queued rows, no `Phase A (unconfirmed)` row for a pipeline it holds a handle for, and neither count qualified. `/pm`'s Active Work table (3.2) is a separate assignment ledger, not a rival shape: it carries rows that are not pipelines (`Chip offered`, `Prompt generated`, `Active`, `Tracking`, `Deferred (cap)`) and chip handles, for which the Status vocabulary here has no cell |
| `/pr-monitor-and-manage` | **Documented divergence** for its per-tick fleet table (below), which answers a different question; the round-progress question routes to `/board` and renders this table unaltered (issue #1527) |
| `/leave-by` check-in | At `deadline − lead`, unprompted — this table plus the `By {H:MM} ET` column above |

Ad-hoc orchestration threads — a feedback round that files issues then dispatches
agents — emit the same shape by reading this section; the table is venue-independent
by construction.

### Documented divergence: `/pr-monitor-and-manage` (issue #1527)

One venue keeps its own columns, and this is where that is granted rather than left
unreconciled. `/pr-monitor-and-manage`'s per-tick fleet table stays
**Issue | PR | State | Reviews | CI | Unresolved Threads | Verdict | Subagent**
(`pr-monitor-and-manage/references/pmm-classify.md` §"Table format"). Three reasons,
none of which is "the columns happen to differ":

- **It answers a different question.** This table answers *when will this round land*;
  the fleet table answers *what does each PR need next*. A reader deciding whether to
  wait needs clocks; a fleet manager deciding what to dispatch needs gate state.
- **Six of those eight columns are load-bearing, not presentational.** `State`,
  `Reviews`, `CI`, `Unresolved Threads`, `Verdict` and `Subagent` are read back by
  PMM's Step 5 dispatch. Replacing them with `Est` and the clock cells would remove
  the inputs the skill acts on; adding the clock cells beside them makes an
  eleven-column row that no longer fits a line.
- **PMM dispatches no round.** It discovers open PRs by author every tick, so it has
  no execution order to render, no queue, and no `started_at` of its own for a PR it
  did not launch. Rows would carry em dashes in the columns that justify the shape.

**The divergence is bounded, not a licence.** PMM still owes the canonical table for
the canonical question: a progress ask, or a `TABLE FLOOR:` line, routes to `/board`,
which renders this shape unaltered — including its own honesty about a non-dispatching
thread's missing queued rows and approximate delivered count. And PMM re-derives no
Start: `/board` Step 2's read-back order is the only source, `createdAt` only for
pipelines predating the record. A future PMM that dispatches rounds of its own should
revisit this entry rather than widen it.

### Table freshness — the hourly floor (issue #1580)

The silence ceiling (`bgwork-ceiling.sh`) bounds how long a thread can go without
**saying** anything while background work runs. It measures *messages*, so a bare
"still running, nothing new" one-liner satisfies it — and a thread can stay
technically live for hours while the last full board the user saw goes stale. The
user plans testing rounds around that board.

**These are two complementary bounds, not one.** Message-freshness is the ceiling's
job; **table**-freshness is the floor's. A future consolidation that keeps only one
drops a guarantee — say so before merging them.

**The guarantee:** while at least one pipeline is running or queued, a full "Running
now" table is never more than an hour old, whatever mix of one-liners, notifications
and merge lines the thread emits in between. That holds while wake-ups keep arriving or the floor watch is re-armed; with
neither, rule 3 bounds the delay by the gap between wake-ups instead of the hour.

Four rules, all owned by `table-freshness.sh` — it holds the floor number and the
stale/fresh arithmetic, so no caller re-derives either:

1. **Record every render.** Every site that emits the table — dispatch, heartbeat,
   on-demand, `/leave-by` check-in, `/board` — calls
   `table-freshness.sh --note-rendered --active <N>` immediately after printing it,
   where `N` is the number of pipelines running **or queued** at that moment. The
   timestamp goes to durable session state
   (`.repos["<key>"].table_render["<session>"]`), so a context compaction cannot
   reset the clock: the freshness check reads the file, never the thread's memory.
2. **A stale status message carries the table.** Before emitting any
   liveness/heartbeat/status output, run `table-freshness.sh --check --active <N>`.
   Exit 1 (`stale`) means **this message must include the full re-rendered table**,
   not a one-liner. Exit 0 (`fresh`, `idle`, `unrecorded`) leaves the one-liner
   available. Pass `--active` whenever the count is known — with no recorded render
   it is what makes the verdict fail closed rather than guess.
   **Consult the gate on every wake-up, not only before a message.** An orchestrating
   thread that gets a wake-up of any kind — a sub-agent completion, a CI event, a
   floor-watch or ceiling-watch expiry notice, or a tick — runs `--check` first. A
   `stale` verdict renders the full table on that wake-up even when the thread has
   nothing else to say. This is what keeps the hour honest when the watch itself has
   died (below).
3. **A hard floor fires unprompted.** Arm `table-freshness.sh --arm-command` as a
   **persistent `Monitor`** in the same step as the round's first dispatch — the same
   primitive and the same reasoning as the ceiling watch (`scheduling-reliability.md`;
   never `CronCreate`, never chained one-shot wake-ups). The tick prints one line when
   the hour elapses with work still active, deduped per recorded render, so a thread
   re-rendering on its own cadence never sees a floor message at all.
   **The desktop Monitor expires after 30 minutes** (Issue #2201). A floor watch
   therefore cannot be relied on for an hour by itself. Each expiry notice is a
   wake-up: re-arm the watch at once with the same repo and session pair while work
   is still active (`--status` reports `active_pipelines` above zero), then run the
   gate in rule 2. Two kinds of wake-up exist. An expiry notice re-arms the watch and
   runs the gate. Any other wake-up runs the gate only. The bound follows from that:
   while the watch is re-armed on each expiry notice, the tick announces a stale hour
   inside an armed window, so the table is re-rendered about an hour after its last
   render plus one re-arm delay. If the watch is missing and only other wake-ups
   arrive, the table renders at the first wake-up after the hour mark, so the bound is
   the gap between wake-ups, not the hour. Nothing in this mechanism renders without a
   recorded render, and nothing fires for an idle thread.
4. **Dispatch renders once.** When `/pm` or `/subagent` launches a round, the full
   table (running and queued rows together) is printed once at dispatch and recorded
   with `--note-rendered --active <N>`. That render starts the hour; no separate
   status message is needed to start it.

**Idle threads are exempt, explicitly.** When nothing is running or queued, the
round-end summary is the terminal board and the thread stays quiet. The exemption is
mechanical, not a matter of judgment: the round-end render is recorded with
`--active 0`, which disarms the floor until the next dispatch. There is deliberately
**no always-on hourly pulse** — that would fight the stable-state backoff design in
`scheduling-reliability.md`, which exists to make a quiet thread quieter.

**Teardown is by data, not by killing the watch.** Every flow that ends a round —
the round's own completion, `/pause`, `/end`, a `/leave-by` wind-down — records the
terminal board (`--note-rendered --active 0`) or calls `--clear`. That is what
disarms the floor, and it is deliberately independent of the Monitor's fate: the
tick reads `active_pipelines` and exits silently at `0`, so a watch whose `TaskStop`
failed, or that no step held an ID for, goes quiet anyway. A teardown that only
stopped the task would leave the opposite failure — a stale `active_pipelines > 0`
waiting to fire the moment anything re-armed.

**Resuming a stopped round.** After at least one pipeline resumes, record the board first, then re-arm the persistent Monitor. Each caller supplies its helper, resolved repo key, session, surface and the proven count of running plus queued pipelines. With an empty board, unknown repo or unavailable helper, leave the watch disarmed.

```bash
if [[ -n "$TABLE_FRESHNESS_SH" && -n "$REPO_KEY" && "${ACTIVE_COUNT:-}" =~ ^[0-9]+$ ]] && (( ACTIVE_COUNT > 0 )); then
  if "$TABLE_FRESHNESS_SH" --note-rendered --active "$ACTIVE_COUNT" \
       --repo "$REPO_KEY" --session "$TF_SESSION" --surface "$TF_SURFACE"; then
    # Hand the returned command to the Monitor tool with persistent: true.
    "$TABLE_FRESHNESS_SH" --arm-command --repo "$REPO_KEY" --session "$TF_SESSION"
  else
    echo 'DEGRADED: table-freshness clock not recorded on resume — floor not re-armed; re-render the "Running now" table on every heartbeat'
  fi
fi
```

**Every call names the same repo and session.** Pass `--repo <owner/name>` and
`--session <id>` explicitly on `--note-rendered`, `--check`, and `--arm-command`
alike, resolving both **once** and reusing them. Left out, the repo derives from the
current working directory and the session from an environment variable read at each
call — so one call made from a different directory, or after that variable changed,
reads and writes a different record than the armed watch polls, which is a floor
firing forever against a board the thread is faithfully re-rendering. An unresolved
repo key arms nothing: report it in one `DEGRADED:` line rather than arming a watch
on `_unknown`, which no render would ever reach.

Because the rules hang off the table spec rather than off any one skill, a venue that
adopts the table (issue #1527) inherits the freshness guarantee by adopting this
section — nothing to restate. Full contract: `table-freshness.sh --help`; field
contract: `.claude/reference/session-state-schema.json`.
