# Repo-Wide Active-Work Cap — Derivation & Mechanism

> Reference material for `.claude/rules/subagent-orchestration.md` ("Ceiling") and `.claude/reference/chip-launching.md` ("Repo-wide active-work cap"). Not auto-loaded. Issue #1191.
>
> Resolver: `.claude/scripts/active-work-cap.sh` — sole owner of the default and the counting rules. Full contract: `active-work-cap.sh --help`.

## The hole this closes

Inside one orchestration thread, concurrency was already bounded: 3–4 active pipelines (`subagent-orchestration.md`). That ceiling is **per thread**. Once work fans out across separate coding threads nothing counted the total, and a chip emitter with no PM context had, in `chip-launching.md`'s own words, no in-flight figure to gate on — so it offered one chip per issue with nothing to count against.

The 2026-08-18 consulting-websites session ended with roughly twenty threads simultaneously active on one repo. Twenty was observably too many; ten was tolerable; **no number existed anywhere in the system**.

This document derives that number and records why it is what it is, so the next person to move the knob moves it against evidence rather than instinct.

## The input everyone had was wrong

Every prior statement of the ceiling — this repo's rules, `/wave` Step 6's comment, and the original #1191 issue body — rests on **~8 CodeRabbit reviews/hour**. The 2026-08-21 review-stack realignment retracted it. Per `pricing-matrix.md` §CodeRabbit and `cr-rate-limits.md`, dashboard-confirmed in #1204:

- CodeRabbit Pro is **5 PR reviews per developer per hour** — not ~8, and not account-wide.
- That allowance is degraded further by a **Fair Usage table keyed to trailing-7-day volume, per developer identity**: 0–29 → 5/hr, 30–39 → 4/hr, 40–49 → 3/hr, 50–59 → 2/hr, 60–69 → 1/hr one-at-a-time, 70–79 → 1/hr, 80–89 → 1/hr, 90+ → 1/hr one-at-a-time.
- The `~8` that survives in `cr-review-hourly.sh` is **our local pacing proxy and nothing else** — deliberately kept, explicitly not CodeRabbit's meter.

Measured over 2026-07-22 → 2026-08-21 (244 PRs): **196 of 290 reviews rate-limited (68%)**, average wait **87.4 hours**, **36% of blocked PRs merged unreviewed**, and CodeRabbit substantively reviewed **53 of 244 PRs (22%)**.

The matrix names the cause, and it is exactly the failure this cap exists to prevent: **burst concurrency** — many PRs opened by one author inside one hour, with a queue that then backs up for days. The measurement invalidates the old number while endorsing the premise.

Because the count is author-scoped (#732) and CodeRabbit's limit is per-developer, **one developer's 5/hr is the budget the cap is sized against**.

## Three cost terms

Let `k` be the number of simultaneously active units of work on one repo.

### Term 1 — each PR's share of the hourly allowance

At `k` concurrent PRs each receives `5/k` reviews per hour.

| k | 3 | 4 | **5** | 6 | 8 | 10 | 20 |
|---|---|---|---|---|---|---|---|
| review rounds/hour/PR | 1.67 | 1.25 | **1.00** | 0.83 | 0.63 | 0.50 | 0.25 |
| interval between rounds | 36m | 48m | **60m** | 72m | 96m | 2h | 4h |

The original test — "beyond ~8 active PRs a PR cannot even get one review round per hour" — is just `k > reviews/hour`. Run against the measured 5/hr it fires at **k = 6**: at k = 5 a PR still gets exactly one round per hour, and k = 6 is the first value where it gets less.

### Term 2 — rebase churn grows with k²

Under branch protection requiring up-to-date branches, every squash-merge flips the other `k−1` PRs to `BEHIND`. Turning over all `k` costs `k(k−1)/2` rebases worst case:

| k | 4 | 5 | 6 | 8 | 10 | 20 |
|---|---|---|---|---|---|---|
| worst-case rebases per full turnover | 6 | 10 | 15 | 28 | 45 | **190** |

The churn is not merely wall-clock. **Each rebase force-push consumes a CodeRabbit review of its own**, so churn competes directly with productive review for the same scarce budget. At `r = 2` productive rounds per PR, total consumption to turn over `k` PRs is `2k + k(k−1)/2`, of which rebases are `(k−1)/(k+3)`:

| k | 4 | **5** | 6 | 8 | 10 | 20 |
|---|---|---|---|---|---|---|
| share of CR budget spent re-reviewing rebases | 43% | **50%** | 56% | 64% | 69% | 83% |

**k = 5 is parity** — half the budget goes to re-reviewing rebases rather than reviewing new work. The k=20 figure of 83% sits close to the 68% block rate measured at roughly that concurrency; the two are independent, so the agreement is corroboration rather than coincidence.

### Term 3 — Fair Usage turns the cost into a feedback loop

This term did not exist in the old derivation, because the old derivation modelled a flat 8/hr with no volume degradation. It is the decisive one.

Reviews consumed per PR is `2 + (k−1)/2`. Concurrency therefore inflates *total weekly volume*, and the Fair Usage table responds by **cutting the hourly allowance itself**. Staying inside the top band (under 30 reviews per trailing 7 days, where the allowance is a full 5/hr):

| k | 3 | 4 | 5 | 6 | 8 | 10 | 20 |
|---|---|---|---|---|---|---|---|
| CR reviews consumed per PR | 3.0 | 3.5 | 4.0 | 4.5 | 5.5 | 6.5 | 11.5 |
| **sustainable PRs/week at full allowance** | 10.0 | 8.6 | 7.5 | 6.7 | 5.5 | 4.6 | **2.6** |

**Past the working set, concurrency lowers sustainable throughput monotonically.** k=4 sustains 8.6 PRs/week; k=20 sustains 2.6 — roughly a third. Raising `k` does not buy parallelism. It buys rebases, which consume the budget that would have reviewed new work, after which the Fair Usage table cuts the budget in response.

This is the arithmetic behind the posture that throughput comes from **refill**, not simultaneity (`continuous-work-posture.md`, #823): a full board that replenishes as PRs merge reaches twenty issues a day; twenty parallel threads do not. Overlap-aware anchor/follower batching (`merge-sequencing.md`, #756) attacks the same k² term from the other side, by removing rebases rather than by removing concurrency — the two are complements.

### Term 4 — monitoring load

Not quantified as precisely, and it does not need to be. Every active pipeline emits a user-visible message at least every 5 minutes (`CLAUDE.md` #3). At k=20 that is a message every 15 seconds, across twenty tabs. The 2026-08-18 session is the evidence: twenty was observably too many, ten tolerable.

## Landing the number

Two independent tests land one step apart, and they bracket the answer:

- **k = 5** is where rebase re-review reaches parity with productive review — half the budget spent standing still (Term 2). At k = 5 a PR still gets exactly one review round per hour.
- **k = 6** is the first value where a PR gets *less* than one round per hour (Term 1) — 0.83, a round every 72 minutes.

The **working set stays 3–4**, unchanged and still CodeRabbit-throughput-bound — that is the target concurrency, not the limit.

So the cap belongs at 5 or 6, and the tie is broken by what a cap is *for*. A hard cap of 5 leaves a single slot above a 4-pipeline working set, so ordinary operation would sit against it constantly — and a backstop that fires during normal work is a nuisance rather than a backstop, which is how caps get raised for the wrong reason. 6 leaves two slots of transient headroom while staying within one step of parity.

> **Default `ACTIVE_WORK_CAP=6`** — one step past the rebase-parity point, at 56% churn and 0.83 review rounds/hour/PR. **Configurable range [1, 20]** — originally [1, 10], the operator's stated tolerance from the 2026-08-18 session, widened by the 2026-11-05 owner decision below.

**6 is a ceiling, not a target.** It deliberately sits one step into the degraded band: at k = 6 a PR waits 72 minutes between review rounds and a majority of the review budget goes to rebases. That is the *worst* acceptable state, not the intended one. The intended state is the 3–4 working set, where a PR gets a round every 36–48 minutes and churn is still a minority of the budget.

**Why 8 is not carried forward.** The originally proposed 8 had exactly one derivation: `8 reviews/hour ÷ 1 round per PR`. The 8 has been retracted. Re-running that same test on the measured 5/hr puts the starvation threshold at 6, not 8 — and at 8 a PR would wait 96 minutes per round with 64% of the budget going to rebases. Keeping 8 would mean keeping a number whose sole justification no longer exists.

## Owner decision (2026-11-05) — this repo ran 12, then 18 after Issue #1899

**Decision.** The owner raised this repo's cap in two steps (Issue #1920): `ACTIVE_WORK_CAP=12` and `PIPELINE_CEILING=6` in `.claude/pm-config.md` first, then `ACTIVE_WORK_CAP=18` once Issue #1899 merged (done 2026-11-06 — see Step two below). The resolver's accepted range for both knobs widened from [1, 10] to [1, 20] to allow it. The built-in defaults (cap 6, ceiling 4) are unchanged, so other repos keep the CodeRabbit-derived numbers above.

**Trigger.** On 2026-11-05 the cap read 7 of 6 with several threads active, so `/pm` could start nothing while 127 unowned issues sat in the backlog. The cap was throttling the whole repo for a constraint the owner has decided to stop waiting on.

**Why review-waiting stops bounding the cap.** Every term in the derivation above prices concurrency in CodeRabbit reviews: each PR's hourly share (Term 1), each rebase force-push costing a review (Term 2), and the Fair Usage feedback loop (Term 3). Issue #1899 changed the merge rule: a PR with green CI and verified AC that has had no AI review for 10 minutes merges anyway and is logged for later review (overnight backfill in Issue #1900; paid-review gates in Issues #1897 and #1898). Now that it has landed, a PR that draws no AI verdict no longer *waits* on review supply, so the 5/hr budget stops bounding the cap. The override is narrow: a non-approving AI verdict on HEAD disables it, and a PR missing the override's anchor data is ineligible, so those PRs still need a normal review and review supply can still slow them at 18. A rebase force-push still triggers a CodeRabbit re-review and spends that budget, but the merge no longer waits on the review it triggers, so churn costs review coverage rather than merge latency. The "coverage, not liveness" trade below is now made explicitly by the backfill instead of implicitly by merging unreviewed under load.

**Why 12 first, not 18.** Until Issue #1899 merged, every extra concurrent PR still queued behind the 5/hr review supply. Worst-case rebase churn grows with k² (Term 2): 66 rebases to turn over 12 PRs, against 153 for 18. Twelve was the step the old merge rule could absorb; 18 was the owner's target once rebases no longer blocked merges. `PIPELINE_CEILING=6` let one orchestrating thread use half of the 12 cap without one thread taking all of it.

**Step two — done (2026-11-06).** Issue #1899 merged in PR #1930, and Issue #1923 set `ACTIVE_WORK_CAP=18` in this repo's `## Active work` block. `PIPELINE_CEILING` stays 6, so one orchestrating thread now uses a third of the cap rather than half.

## What the cap protects — coverage, not liveness

Exceeding the cap does **not** deadlock merges. A merge of a PR already in the count is not a new occupant, so forgotten-PR merge dispatch may run when `--free` is 0 and stays bounded by `--ceiling`. New chips and new pipelines stay at `--free`. `CodeAnt` is on an unlimited plan and satisfies the CR-path merge gate alone (`cr-merge-gate.md` Step 1), so work keeps landing at any `k`.

What degrades is **review coverage**: CodeRabbit blocks, BugBot is cap-exhausted and refusing a majority of PRs, and PRs merge with progressively thinner review. The measured end state is the one number that matters here — **36% of blocked PRs merged unreviewed**. The cap exists to keep the reviewers that find things actually participating, which is why it is worth enforcing even though nothing visibly stalls without it.

## Per-mode width — `--width` and `--poll-interval` (#2430)

The run mode (`run-modes.md`, read only through `run-mode.sh get`) sets how wide a thread runs. `active-work-cap.sh --width` is the one read `/pm`, `/subagent` and `/wave` use for it:

```
governing width = min(mode width, ACTIVE_WORK_CAP)
```

| Mode | Mode width | Config key (`## Active work`) | Env override |
|------|------------|-------------------------------|--------------|
| default | 15 | `DEFAULT_MODE_WIDTH` | `CLAUDE_DEFAULT_MODE_WIDTH` |
| speed | 15 | `SPEED_MODE_WIDTH` | `CLAUDE_SPEED_MODE_WIDTH` |
| cheap | `PIPELINE_CEILING` (default 4) | `CHEAP_MODE_WIDTH` | `CLAUDE_CHEAP_MODE_WIDTH` |

- Each key is an integer in [1, 20] and follows the ceiling's cascade (env → config → default). An out-of-range or unparseable value warns on stderr naming the key and falls back to that mode's default.
- Cheap is the ceiling **or lower**: a `CHEAP_MODE_WIDTH` above `PIPELINE_CEILING` warns once and clamps to the ceiling.
- A repo whose cap is below 15 runs default and speed at the cap. `--width` returns the cap in that case; the one-line note that the mode would have gone wider is the caller's to print once.
- A mode never raises the repo-wide cap. A mode change never stops a running pipeline: a narrower mode only holds refilling until the count falls under the new width.
- The read is network-free and fails open. An absent, non-enum or unreadable run mode reads as `default`.

**Why default's upper limit is 15 when the cap was derived from 5 reviews/hour.** The cap's 5-per-hour derivation (Term 1 above) assumed every PR waits for a bot review. Since #1899 a PR that gets no bot verdict ten minutes after its first request merges on CI and acceptance checks alone (`cr-merge-gate.md`). The width above the review rate therefore costs merges without a bot review, not stalls. At width 15 roughly two thirds of PRs in a busy hour merge without one; the thread states that once, in one line, when it runs wider than the reviewer can keep up with. No paid review is ever triggered to cover the gap.

**Review-poll cadence (`--poll-interval N`).** `N` is the count of concurrent pipelines. It prints `120` above 8 and `60` at or below 8. Above 8, ten 60-second pollers exceeded the shared GitHub request allowance; the wider cadence keeps the count under it. A rate-limited response is treated as no data, never as a clean result.

## Subordination — `min()`, never `max()`

The repo-wide cap and the per-thread pipeline ceiling are separate limits and the tighter one governs:

```
effective limit = min(mode width, ACTIVE_WORK_CAP)
mode width      = PIPELINE_CEILING in cheap run mode; DEFAULT_MODE_WIDTH / SPEED_MODE_WIDTH otherwise (#2430)
```

**The cap never raises the per-thread width.** A repo configured `ACTIVE_WORK_CAP=10` in cheap mode still runs 4 pipelines per thread (the ceiling's default); in default mode the same repo runs up to 10, and the 10 bounds the cross-thread total, nothing else.

**A repo widens its own per-thread band with `PIPELINE_CEILING`** (#1729) — an integer in [1, 20] in the same `## Active work` section of its own `.claude/pm-config.md`, resolved by `active-work-cap.sh --ceiling` (env `CLAUDE_PIPELINE_CEILING` overrides; absent → 4 silently; out of range or non-integer → one stderr warning and 4). It is a config change in the repo that needs it, not a global rule edit, and it cannot outrun the cap either: running wider than the cap means raising **both** knobs, so `ACTIVE_WORK_CAP` stays the repo-wide backstop. Consumers — `/subagent` Step 7, `/pm`'s slot math, `/wave` Step 6 — read the resolved value; `/wave`'s `MAX_WAVE` still only lowers it.

**Why the default stays 4.** The CodeRabbit-rate derivation above still holds for any repo that relies on CodeRabbit: past ~5 concurrent PRs each one loses its hourly review round. A repo on a review plan without that throughput limit (e.g. CodeAnt's unlimited tier) opts in explicitly. Changing the default itself — for every repo — is still a reviewed change to this script and `subagent-orchestration.md`.

## What counts as active

Four author-scoped, durable sources, summed by `active-work-cap.sh`:

| Source | Read | Why |
|--------|------|-----|
| Open PRs you authored | `gh pr list --state open --author @me` | Work already consuming reviewer budget. Author-scoped per #732/#733 — a collaborator's PR is context, never a gate. Drafts no live pipeline owns, PRs labelled HOLD, and unowned PRs with an explicit HOLD title marker are reported as `held_prs` and do not fill ACTIVE (issue #2588). `open_prs` is the count that does. |
| Registry chip offers | `chip-offer-registry.sh --list` (snapshot filtered to `offered`/`running`, non-expired entries; supplies both the entry count and the issue list for dedup) | One registry entry = one chip = one capacity slot. Batch reservations store multiple issues per entry; the entry count is used for capacity, not the issue count. |
| Live offered issue-maker chips (legacy) | `~/.claude/handoffs/issue-maker-*-log.json`, **distinct** `chip_task_id`s among entries with `status: "open"` and non-null `chip_task_id` | Backward-compatible source for emitters not yet using the registry. Deduplicated against registry by issue number so no chip is counted twice. |
| Running inline pipelines not yet at PR | `session-state.sh --session-view --all-repos`, live `active_agents` entries with no `.pr` that name this repo or name no repo | Work in motion that has not yet become a PR, so it is invisible to the first source. |

**Held drafts do not fill the cap (issue #2588).** A draft whose number is not `.pr` on a live pipeline for this repo, an open PR with a label named HOLD, and an unowned open PR whose title carries an explicit, case-sensitive HOLD marker (`[HOLD]`, `HOLD:`, or a standalone uppercase `HOLD`) are left out of ACTIVE. An imperative title such as "Hold PM windowed dispatch…" is not a marker. `--json` reports that count as `held_prs`. `open_prs` is only the PRs that fill the cap. The plain `CAP=` line is unchanged. Held PRs stay in the closing-issue subtraction, so a chip for an issue a held draft already closes is still not counted twice. A draft or HOLD-titled PR a live pipeline owns still counts: ownership wins over the title. The HOLD label wins even when a pipeline owns the PR. A gh that cannot show `isDraft`, `title`, or `labels` counts every open PR and sets `held_prs` to 0.

**Offered-but-not-yet-accepted work counts.** A pending inline-run offer or an unclicked chip both invite an execution start — that was the observed 2026-08-18 failure mode, so an offer is treated as committed work regardless of delivery mode. Deferred issues are re-offered as active work drains; nothing is dropped.

**Sources 1 and 4 are disjoint by construction**, and need no reconciliation: an `active_agents` entry acquires a `.pr` the moment its pipeline opens a PR, at which point the first source counts it and the fourth stops.

**Which pre-PR agents count (issue #2589).** The census reads one `--all-repos` snapshot, not the scoped view. The scoped view keeps every untagged pre-PR agent and does not look at a legacy `.repo` tag, so it cannot be the filter. Each surviving agent (no `.pr`, not terminal, inside the TTL) is classified by the first non-empty string of `owner_repo`, then `repo`, trimmed and lowercased:

- A tag equal to the target repo key counts. `Owner/Repo` and `owner/repo` are the same repo.
- Any other tag is another repo. That agent is excluded and its issue number is not subtracted from chips.
- No tag at all still counts. Unknown ownership is not evidence the agent belongs somewhere else, including when its issue and `session_id` match another repo's pipeline record. Dropping it would under-count work that may be local.

Spawn writes `owner_repo` as that normalized key (`/subagent` 7.1 from `REPO_KEY`, PMM from `OWNER_REPO`). `_unknown`, an empty string, and a mixed-case value are never stamped; an unresolved key is JSON `null`.

**Sources 1 and 3 are not**, and the script performs two explicit narrowings to keep them from double-counting or over-reaching. Do not remove either on the assumption that the sources are independent:

1. **Subtract entries an open OR recently-merged PR already covers.** A chip's log entry survives the click, and its issue stays open until the PR merges, so a clicked chip would be counted once as a chip and again as a PR — halving the effective cap. Entries whose issue appears in any `closingIssuesReferences` of either (a) an open PR or (b) a recently-merged PR authored by `@me` are excluded. The merged-PR path (#1285 fix) covers the case where the PR finishes and leaves the open list — previously the exclusion lapsed and the chip re-entered the count while the issue remained open. The `CLAUDE_ACTIVE_WORK_MERGED_PR_LIMIT` tunable (default 50) sets how many recently-merged PRs are fetched.
2. **Keep only entries whose issue is still open.** `chip_task_id` is cleared on acceptance (after `/subagent` starts), on decline, and on explicit retract — so without this filter the count would still be a monotonic high-water mark for any log entries whose issue closed before the offer resolved.

Both narrowings apply **only to entries attributed to this repo**. An entry carrying no usable URL is counted unconditionally and skips both: its number is meaningless outside a repo, so matching it against this repo's PR-closed or open issues would drop it on a coincidence and turn a deliberate over-count into an under-count.

**Self-referential double-count fix (#1285).** Once a thread accepts an offer, it appears in `active_agents` (source 4). Until a PR is opened, the same work is visible in both the chip sources (2a/2b) and the pipeline source (4). The script resolves this by subtracting pipeline issue numbers from both registry and legacy log chip counts: a chip whose issue is already tracked by a live pipeline is not counted a second time. This prevents the observed state where `ACTIVE` was 6 with only 4 units genuinely live.

### Entries are not offers (#1247)

`/issue-maker` emits **one** inline-run offer (or on-request chip) per capture session covering every issue it filed (`issue-maker/SKILL.md` Step 9c), so an N-issue session writes N log entries carrying a single `chip_task_id` value (offer token or live card tool id). Counting entries let one 24-issue capture session report `ACTIVE=24` against a `CAP=6` board on `auerbachb/inventory` with no open PRs and no running pipelines — a false `FREE=0` that silently stalled every chip emitter on an idle repo.

The count is therefore over **distinct `chip_task_id`s**, and the de-duplication runs **after** both narrowings above, never before. Applying it earlier would let one absorbed issue speak for its whole chip and weaken both filters.

**Partial absorption.** A chip whose issues are some absorbed and some not is still one live offer and counts 1; it reaches 0 only when *every* issue it covers is absorbed. Clicking it opens one thread, and while any of its issues is still open that thread has real work to do — releasing the slot sooner hands back capacity that is still in use.

**The issue-level rule still binds alongside it.** One issue offered by two capture sessions is one slot, not two, because the unit of work is the issue. Each surviving issue therefore names a single representative chip before the distinct count, so the two rules compose to "one unit of work, one slot" from either direction: N issues under one chip count 1, and one issue under N chips also counts 1.

This is a narrowing *within* the sources the script already reads. The one remaining known gap is that the count is not a reservation — two concurrent emitters can both observe the same `FREE` value before either stamps. The chip-offer registry's `--reserve` closes that race for chip-mode emitters; the legacy log path has no lock.

## Portability

The cap and the count resolve from the **target** repo, not the orchestrator's checkout (#1189): `repo-root.sh` resolves the root, and the cap is read with `pm-config-get.sh --section "Active work" --file <resolved-path>`. A `/pm` thread running in one repo and a chip-spawned thread running in another therefore see that repo's own cap. The `/pm` config bootstrap (`shared:config`) emits the `## Active work` section, so a newly bootstrapped repo has the knob without anyone adding it.

Repos whose primary reviewer is BugBot or Greptile have a different budget — BugBot's is a monthly spend cap and Greptile's a monthly credit pool, neither of which is an hourly burst limit. The knob is per-repo for exactly this reason; the default derived here is a CodeRabbit-primary default.

## Resolution order and failure behavior

`CLAUDE_ACTIVE_WORK_CAP` (env) → `ACTIVE_WORK_CAP` in `pm-config.md` → built-in default 6.

`CLAUDE_ACTIVE_WORK_MERGED_PR_LIMIT` (env, default 50) — how many recently-merged PRs authored by `@me` to fetch when checking whether a chip's issue is already done. A non-integer value warns and falls back to 50. Set to 0 to disable the merged-PR check entirely (not recommended — reverts to the pre-#1285 bug).

An absent value is normal and silent. An **unparseable or out-of-range** value warns on stderr and falls back to the default rather than erroring — the `MAX_WAVE` and `CLAUDE_BGWORK_CEILING_S` precedent. A count source that *fails* is different from one that is *empty*: a `gh` failure or a malformed chip log is reported and exits non-zero rather than being counted as zero, because a fabricated zero reads as "nothing active" and would silently uncap the gate (`feedback_fabricated_sentinel_stable_signature.md`, `feedback_guard_must_fail_closed.md`).

## gh client requirement — 2.72.0 for an exact count (#1335)

`closingIssuesReferences` reached `gh pr list --json` in **gh 2.72.0**, via [cli/cli PR #10544](https://github.com/cli/cli/pull/10544) (merged 2025-04-29). Issue #1335 proposed **2.49** and said the field already existed on `gh pr view`; both are wrong — the field did not exist on any `gh` surface until that 2025 merge, roughly a year after 2.49 shipped. The `DEGRADED` line therefore says "upgrade to 2.72.0 or later, latest preferred", so the advice still lands if the exact first release is off by one.

It is the field that stops a clicked chip being counted twice alongside the PR it became, and it feeds exactly one consumer, `chips_covered_by_prs`, where it is only ever *subtracted* — the open-PR count itself needs `number` alone.

Older clients reject the field **client-side, before any network call**. That used to reach `die_read` and exit 5, and since `/pm` Step 0 reads a non-zero exit as `FREE=0`, a stale `gh` froze chip offers repo-wide with no hint the remedy was a client upgrade — observed on `auerbachb/still-point`, 2026-08-26, gh 2.48.0. Because the gap costs accuracy in a subtraction rather than the census itself, it now **degrades instead of failing**:

- **Detected by the observed error, never by a parsed version.** A version-parse bug must not be able to freeze a working `gh`. The version is read only so the remedy line can name the stale client.
- **The retry swaps the field for `body`** and reconstructs the references from GitHub closing keywords — the same predicate `/pm` 1B.2 uses (`close`/`closes`/`closed`, `fix`/`fixes`/`fixed`, `resolve`/`resolves`/`resolved`, case-insensitive), across the `#N`, `owner/repo#N`, and issue-URL forms. Cross-repo references are kept only when the slug is the repo being counted.
- **A separator is required** — a colon, or at least one space or tab, and never a newline. `Closes#5` is not a documented GitHub form and appears nowhere in the 60-PR sample, so there is no evidence it links; matching it would subtract a chip no PR covers. Where the reading is uncertain the tighter rule is the safe one, since a missed reference over-counts while an invented one under-counts.
- **Fenced code blocks, inline code spans, and HTML comments are stripped first**, because GitHub links no keyword inside them. This is load-bearing rather than cosmetic: over 60 real merged PRs on this repo the parse matched the API field on 59 and disagreed on exactly one — a PR *about* closing-keyword parsing, whose body quoted nine keyword examples as code spans. With the strip, the same comparison is 60/60.
- **It is loud on two channels.** One `DEGRADED:` line on stderr per run, naming the detected version, the 2.72.0 minimum and the remedy (`brew upgrade gh`); and `--json` reports `closing_refs_source: "body-keywords"`.
- **Residual error ran the safe way in every shape measured.** A reference the keywords cannot see — linked through the GitHub UI with no keyword in the body — subtracts one chip fewer, so `ACTIVE` reads high and `FREE` low. That is the over-counting direction this file already calls safe, and the parse never adopts another repo's reference.
- **The known gap.** One-directionality is not proved. The strip removes fenced blocks, inline spans and HTML comments, but **not** four-space-indented code blocks or `<pre>`/`<code>` HTML, so a closing keyword quoted in one of those would still be read as a reference and would over-subtract — the under-counting direction. No instance appears in the 60-PR sample; the three stripped forms are the ones that did. Treat this as a bounded known gap, and if a `body-keywords` census ever reads suspiciously free, look here first.

Every **other** `gh` failure — rate limit, auth, network, a different missing field, or a second unknown-field error on the retry — still exits 5. The degradation is narrow by construction.

## `--json` output

`active-work-cap.sh --json` emits a single-line JSON object. Relevant fields for diagnosing a `FREE=0` reading:

| Field | Description |
|-------|-------------|
| `cap`, `active`, `free` | Top-level figures |
| `open_prs` | Source 1 count |
| `live_chips` | Source 2 count (registry + legacy, after dedup and narrowings) |
| `inline_pipelines` | Source 4 count |
| `offered_issue_nums` | Sorted array of issue numbers that make up the offered-work term (sources 2a + 2b after all narrowings, AC#3 — #1285). Use this to identify which specific issues are holding capacity. |
| `registry_baseline` | Raw count from the registry before dedup against legacy log |
| `cap_source` | Which config level resolved the cap |
| `closing_refs_source` | `api` normally; `body-keywords` when the client is too old for `closingIssuesReferences` and the references were reconstructed from PR bodies (see the gh client requirement above). A `body-keywords` reading means `FREE` may be conservatively low. |

## Known limits

- **Offer-side only.** The cap binds where work is *created* — batch chip emission and wave sizing. A freshly launched coding thread does not self-check the cap at start, and does not pause pre-push when over. #1191 deferred that deliberately: offer-side capping may be sufficient, and the evidence to decide is a future over-cap incident that offer-side capping failed to prevent.
- **A count, not a scheduler.** The helper reports `CAP`/`ACTIVE`/`FREE`. It does not queue, prioritize, or re-offer; deferral and re-offer are the emitters' behavior, defined once in `chip-launching.md`.
- **The per-developer assumption.** Term 1 divides one developer's 5/hr allowance. A repo where several seat-holders open PRs concurrently has a larger aggregate budget, and this default is conservative there. The knob is the escape hatch.
- **`r = 2` productive rounds is an estimate.** The rebase term `k(k−1)/2` is exact arithmetic; the `2k` it is added to is a modelling assumption. Changing `r` moves the churn-share percentages but not the parity point, which depends only on `k` relative to the allowance.
- **`/pm` undercounts.** It creates chips without writing to the issue-maker legacy log. It uses the registry (source 2), so its offers are visible to the cap. Work claimed before a PR opens but after the chip is dismissed may transiently not appear in any source; this window is short and bounded by the pipeline ceiling.
- **Cross-session task-id stability.** Registry `task_id`s generated automatically use timestamp + PID + random; they are unique with high probability but not guaranteed globally. A caller-supplied `--task-id` should be stable and unique if used for durable cross-session tracking (#1238 §Deferral 3).
