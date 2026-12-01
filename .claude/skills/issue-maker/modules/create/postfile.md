# Create: record, report and handoff

> Load only for: after a filing, or an explicit tally/body-reprint/offer-response request
> Prerequisites: session state loaded; confirmed filing receipt for new-row recording; batch module only for a batch or chain

**Report-only routing:** `report:status` performs only the requested tally, body reprint, or existing offer response/refresh below. It does not run the new-row recording block or create another issue. On recovery after a confirmed create, first check `.number` plus `same_repo`: record a missing row from the persisted filing receipt, or reuse the matching existing row; never append the same receipt twice. A failed log write stops reporting/offer emission with the confirmed GitHub URL and pending recording step checkpointed; it never authorizes retrying the remote create.

## Step 9: Record + offer the session's coding hand-off + print the URL (the closing-line rule)

After **every** create — and after every update/close — append/refresh the session log and **print the GitHub issue URL as a clickable markdown link as the final line of the response.** This rule is absolute: the link is never buried in prose, never mid-paragraph — it is the closing line.

**Closing order for a filing.** Earlier `Created #N: …` links in a batch or chain are intermediate output. After the final issue is filed, finish all report prose, then the coherence pass for a qualifying batch or chain (Step 9b2), then any applicable inline-run offer or deferral. Then print the one canonical summary table (Step 9a) immediately before the final `Created #N: …` link. The table and link are the last two parts of the response: no text goes between them or after the link.

**Initialize `CHAIN_JSON` for drafting.** The emitted create receipt freezes the selected chain coordinates; recording below restores them so separate shell calls cannot inherit stale coordinates. `create:increment-draft` minted/restored the stable identity before dedup. Every record starts with null so ordinary issues cannot inherit a prior chain object:

```bash
CHAIN_JSON=null
if [ "${IS_INCREMENT:-false}" = true ]; then
  : "${CHAIN_ID:?restore the chain identity before recording}"
  : "${POSITION:?restore this member position before recording}"
  : "${TOTAL:?restore the chain total before recording}"
  CHAIN_JSON=$(jq -nc --arg id "$CHAIN_ID" --argjson i "$POSITION" --argjson n "$TOTAL" \
    '{chain_id:$id, position:$i, total:$n}') || exit 1
fi
```

Build the labels as a JSON array from the accepted labels (the same set passed via `--label` flags in Step 5/7), then record the issue through the `set_log` helper:

```bash
# Restore the emitted remote+recording receipt in this fresh shell process.
: "${CREATE_RECEIPT:?restore confirmed create output before recording}"
printf '%s' "$CREATE_RECEIPT" | jq -e --arg repo "$REPO" '.repo == $repo and (.number|type)=="number" and .number>0 and (.labels|type)=="array" and (.bound|type)=="number" and .bound>0 and (.tier|type)=="string" and (.delivers|type)=="string"' >/dev/null || exit 1
ISSUE_NUMBER=$(printf '%s' "$CREATE_RECEIPT" | jq -er '.number') || exit 1
TITLE=$(printf '%s' "$CREATE_RECEIPT" | jq -er '.title') || exit 1
ISSUE_URL=$(printf '%s' "$CREATE_RECEIPT" | jq -er '.url') || exit 1
ACCEPTED_LABELS=$(printf '%s' "$CREATE_RECEIPT" | jq -r '.labels[]') || exit 1
ISSUE_TIER=$(printf '%s' "$CREATE_RECEIPT" | jq -er '.tier') || exit 1
DELIVERS=$(printf '%s' "$CREATE_RECEIPT" | jq -er '.delivers') || exit 1
EST_BOUND=$(printf '%s' "$CREATE_RECEIPT" | jq -er '.bound') || exit 1
CHAIN_JSON=$(printf '%s' "$CREATE_RECEIPT" | jq -c '.chain // null') || exit 1
SET_MEMBER=$(printf '%s' "$CREATE_RECEIPT" | jq -c '.set_member == true') || exit 1
# ACCEPTED_LABELS holds the labels applied to this issue, one per line
# (empty if none). Convert to a JSON array — `[]` when there are none.
LABELS_JSON=$(printf '%s\n' "$ACCEPTED_LABELS" | jq -R . | jq -s 'map(select(length>0))')

set_log "$MINE_DEF"'if any(.issues[]; same_repo and .number == ($n|tonumber)) then . else .issues += [{number:($n|tonumber), title:$t, url:$u, labels:$labels,
                      created_at:$ts, origin:"create", status:"open", chip_task_id:null, chain:$chain,
                      tier:$tier, delivers:$delivers, est_bound:($bound|tonumber),
                      set_id:(if $member | not then null
                              elif .active_set != null and .active_set.repository == $repo then .active_set.set_id
                              else error("set member filed with no open coherence set; reconcile confirmed receipt") end)}]
         | if $chain == null and .create_intent.kind == "new-standalone"
           then if .create_intent.repository != $repo or .active_chain != .create_intent.superseded_chain
                then error("create intent changed; reconcile confirmed receipt")
                else .active_chain = null | .create_intent = null end
           elif $chain != null and $chain.position == $chain.total
              and .active_chain.chain_id == $chain.chain_id
           then .active_chain = null | .create_intent = null else . end end' \
  --arg repo "$REPO" --arg n "$ISSUE_NUMBER" --arg t "$TITLE" --arg u "$ISSUE_URL" \
  --arg ts "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" --argjson labels "$LABELS_JSON" \
  --argjson chain "$CHAIN_JSON" --argjson member "$SET_MEMBER" --arg tier "$ISSUE_TIER" \
  --arg delivers "$DELIVERS" --arg bound "$EST_BOUND" || exit 1
```

**`DELIVERS` and `EST_BOUND` are the summary table's two per-row inputs, persisted here on purpose.** `DELIVERS` is the row's one-clause `Delivers` text — **one line, with any `|` escaped as `\|`**, since it is dropped straight into a markdown table cell and a raw pipe or newline splits the row — and `EST_BOUND` the raw `plan on` bound in minutes from the body's `## Estimate` line — both already in hand when the issue is drafted (Step 3 sub-step 4, Step 5). Writing them to the log is what lets the running tally re-render the canonical table after compaction, when the in-context values are gone and only `$LOG` survives; `tier` covers the `Model` column the same way. A tally that had to re-derive them would drift from the table printed at filing time. Because they are persisted rather than re-derived, a later `/update` that changes the delivered scope or the estimate has to write them back — Step 10 sub-step 6 owns that refresh.

**`set_id` ties the row to its filing.** It is copied from `.active_set`, which `batch:chain` opens before the first member of a batch or chain (Step 6b); a single issue records `null`. Membership comes from the receipt's `set_member` (`create:file`), never from whether a set happens to be open, so a standalone issue filed while an unfinished batch's set is still open is never stamped into it. The coherence pass (Step 9b2) reads its members by this id, never by title, label, or filing time.

**`chain_id` is what makes the chain recoverable.** Sibling detection (Step 4), the queued-successor note (Step 9c), and retraction (Step 12) all resolve membership by matching `chain_id` in `$LOG` — never by theme text or position number, which collide across unrelated chains and cannot survive a re-worded title. It also survives compaction: the log is re-read in Step 1, so a chain interrupted mid-filing is still identifiable afterwards, which in-context memory alone would not give you.

### Step 9a: The post-create report — summary + decision points + the summary table

The report is what replaces the old draft-reprint-and-approve gate, and it is the safety valve that makes auto-filing low-risk. It has three parts, on **two different cadences**: parts 1 and 2 are **per issue** — emit them immediately after logging that issue, before the hand-off (Step 9c) and before its closing URL — while part 3, the summary table, is **per filing** and lands once, at the end. For a single issue the two cadences coincide and all three parts appear together; in a batch or chain, each member gets parts 1 and 2 as it is filed and the table arrives once, after the last one. An early member of a batch is never expected to carry the table.

1. **Summary (1–3 sentences).** What issue you just opened, in plain functional terms — the same voice as the body's lead sections, not a section-by-section readout.
2. **Decision points (1–3 sentences).** The actual calls you made that the user might want to revisit — scope you narrowed or expanded, a split you considered but did *not* make, **a sizing split you did make**, assumptions you encoded, the labels you auto-applied, a weak-duplicate pointer (Step 4). **Name the concrete call** (e.g. *"scoped to the create flow only; assumed rapid-fire keeps its narrower dedup bar; applied `skill`, `enhancement`"*), never boilerplate like "made some scope decisions." If you genuinely made no non-obvious call, say so in one line rather than padding.

   **A sizing split is a decision point like any other** — report it once, on the chain head, naming the count and *why* the ask exceeded one pipeline: *"sized as a 4-increment chain because one pipeline can't land hero, services page, contact form, and SEO metadata as one reviewable PR."* Say what the increments are and that they're linked; the user re-cuts the chain with `/update` or `close` if the boundaries are wrong. Successor increments do not each repeat the split rationale.

3. **The summary table (always, no exceptions).** Every filing closes with the canonical table defined below. It is the part of the report that actually gets read — one glance says what was filed, in what order, on which model, and how much calendar time to block. Parts 1 and 2 are per-issue; this part closes the **filing** (see "Emitted once per filing" below), so in a batch or chain it appears once, after the last member, rather than after each create.

#### The canonical summary table (the one shape)

**This is the skill's only issue-table format.** Step 6's batch summary, the running tally (Step 9), and the exported prompt (Step 13) all render *this* table; no second column set exists anywhere in the skill. Everywhere inside the skill, **cite this definition rather than restating the shape** — Step 13 is the single deliberate exception, because an exported prompt lands where this file cannot be read. Five columns, in this order:

| Column | Contents |
|--------|----------|
| `#` | The issue as a clickable link — `[Issue #N](url)`. The `Issue #` prefix is `CLAUDE.md`'s GitHub-reference rule, which binds inside link text too. |
| `Increment` | `{i}/{n}` for a chain member (the Step 5 marker), `—` for a standalone issue or a member of an unrelated batch. |
| `Delivers` | One plain-English clause, functional voice — what the issue gets you, not how. Not the title restated verbatim. |
| `Model` | The bare family name for the issue's tier (below). |
| `Est` | The issue's planning bound at 30-minute granularity (below). |

**Emitted once per filing, always.** A filing is one single issue, one batch, or one chain — so a single filed issue produces a **one-row** table, and a batch or chain produces **one row per member**, printed once after the last member is filed rather than re-printed and re-grown after each create. There is no mode, size, or shape in which the table is skipped: it is the closing summary of every filing this skill makes.

**It never displaces the closing URL line.** The table is emitted **in addition to** the `Created #N: …` closing line (Step 9), which stays the final line of the response. A table row's link is a summary, not the closing line.

**`Model` — the bare family name for the inferred tier.** Read `ISSUE_TIER` for that row's issue, already inferred in Step 3 sub-step 4, and take the model its tier maps to in `references/tier-inference.md` — that file owns the mapping; do not restate it here. Per-row, never the session's `BATCH_TIER` — that running maximum belongs to the Step 9c offer, and using it here would report a Light issue as Opus work. **Never a version number or an API token** — the same bare-family-names bar Step 9b states.

**`Est` — the body's `plan on` bound, rendered at 30-minute granularity.** Read the `{bound}` from that issue's `## Estimate` line (`Est: {lo}–{hi} min · plan on {bound}`, Step 5) and render the bound alone; the range stays in the body, because the table exists to block calendar time. Two steps, in this order:

1. **Round up to the next multiple of 30** if the bound is not already one — `45` becomes `60`. The tier bounds in `time-estimates.md` are all multiples of 30 already, so this bites only when Step 5's scope adjustment produced something else. Rounding *up*: the column is a planning bound, and rounding down under-books the day.
2. **Render the rounded value**, taking the first case that matches:
   - **Under 60 minutes → `30min`** — the only sub-hour value that survives step 1. (`0h30` reads worse.)
   - **A whole number of hours → `{h}h`** — `180` → `3h`, `300` → `5h`.
   - **A trailing half hour → `{h}h30`** — `90` → `1h30`, `210` → `3h30`.

**Reading the bound never rewrites it.** The table consumes the `## Estimate` line as filed; the body's own `Est:` line keeps the exact machine-parse shape `time-estimates.md` fixes (`^Est:\s+(\d+)–(\d+)\s+min\s+·\s+plan\s+on\s+(\d+)$`), which `/pm` and `/subagent` parse. Whatever the seed values are — issue #1670 recalibrated them to a rounds-based figure — this table only reads the bound and is agnostic to how it was computed.

**Chains get a total row.** A chain is one theme delivered in sequence, so a final row sums the `plan on` bounds of every increment (in minutes) and renders the sum with the same rule above, so the whole theme's planning bound is visible at a glance. The row leaves `#` and `Increment` empty, labels itself `**Chain total**` in `Delivers`, leaves `Model` empty, and carries the bolded total in `Est`. A **batch of unrelated issues gets no total row** — independent asks that will not be worked as one sequence have no meaningful joint bound.

A chain filed as two increments, each Standard (`plan on 180`) — a real chain from before
the `INCREMENT_BOUND_MIN` rule above, kept because it is what the rendering teaches; a chain
filed today would carry Light-tier increments:

```markdown
| # | Increment | Delivers | Model | Est |
|---|-----------|----------|-------|-----|
| [Issue #1670](https://github.com/auerbachb/claude-code-config/issues/1670) | 1/2 | Rounds-based `Est:` formula so estimates track real merge time | Opus | 3h |
| [Issue #1671](https://github.com/auerbachb/claude-code-config/issues/1671) | 2/2 | Always-on summary table with Model and Est columns | Opus | 3h |
| | | **Chain total** | | **6h** |
```

In default mode, remind the user before the closing table that they can change the issue with `/update #N …` or `close #N`. **Rapid-fire** keeps the table and can add an optional one-line summary. Omit the decision-point elaboration, including scope-change or assumption lists under other headings. In both modes follow Step 9 for the closing order.

Tone precedent: `/wrap`'s terse "here's what I decided — flag anything wrong" framing and `issue-planning.md`'s number/title/rationale/link quartet. Keep the whole report to a few lines; its value is signal density, not length.

### Step 9b: Infer a coding tier (for the offer's tier statement and model step-up warning)

The inline-run offer (Step 9c) names the batch's inferred tier so the user knows what model/effort the work warrants. **Reuse `BATCH_TIER` accumulated in Step 3 sub-step 4** — each issue's tier was already inferred there to compute the `## Estimate` section, and the running maximum was kept. Re-infer only if Step 3 was skipped or `BATCH_TIER` is unavailable. Full signal definitions, tier table, and evaluation rules: `references/tier-inference.md`. Summary:

| Tier | Trigger (any is sufficient) | Model / effort |
|------|-----------------------------|----------------|
| **Heavy** | `touches_rules`, `touches_claude_md`, `has_orchestration_keywords`, or `file_count > 5` | Opus, Extra |
| **Standard** | not Heavy, and (`file_count` 2–5, `ac_count > 3`, or `touches_skill`) | Opus, High |
| **Light** | not Heavy/Standard, **and** a positive Light signal (`scope_keywords` or `file_count ≤ 1` with clear scope) | Sonnet, Low |

Default to **Standard** when signals are sparse. Values are bare family names / picker labels — never version numbers or API tokens.

**A session's offer covers several issues, so it takes the most demanding tier among them** — the batch-tier rule ("a batch of 3 issues where one is Heavy makes the batch tier Heavy"). Infer each issue's tier as it is filed and keep the running maximum.

**Model step-up warning (best-effort).** An inline run inherits the thread's model — there is no picker to set. When the thread's self-reported model sits below the inferred tier, the offer states the gap before asking:

> "Note: this thread is running on {CURRENT_MODEL} but the batch infers {INFERRED_TIER} ({INFERRED_MODEL}/{INFERRED_EFFORT}). An inline run will use {CURRENT_MODEL}."

For a **large gap** (e.g. Heavy batch on a Haiku or Sonnet thread), additionally recommend declining: *"For best results, consider declining and either switching this thread's model before accepting, or requesting the on-request hand-off below (which has a model picker)."* The offer never blocks — the user's explicit yes is the only gate. The inline path carries **no MODEL GUARD preamble** (that preamble stays only in the on-request chip/fallback block).

**Both the tier name and recommended model/effort reach Step 9c** — named in the offer text before the acceptance question. A tier computed here and then dropped is the defect #791 fixed.

### Step 9b2: Read a finished set back before the offer

Run this once, right after the **last** member of a batch or chain has its per-issue summary and decision points and the `/update #N` / `close #N` reminder, and before the Step 9c offer. The last member is the filing that brings the set's open rows up to its expected count: the batch's count when a chain sits inside a larger batch, not that chain's last increment. With no open set — a single issue — skip this step silently; the gate also does nothing when the issue just recorded is not a member of the open set, so a standalone issue filed while an earlier set is unfinished leaves that set open for its own last member. Reaching the gate before the expected count is met prints nothing, writes no receipt, and leaves `.active_set` open. A set with no `expected` number, opened before this count was recorded, keeps the previous rule and acts whenever the row just recorded belongs to the set.

<!-- test-anchor: issue-maker-coherence-gate -->
```bash
# jq -e: 0 = true, 1 = false; anything else is an unreadable log and stops here.
OPEN_RC=0
# Open in this repo AND the row just recorded is one of its members: a standalone
# issue filed while an unfinished set is open neither closes nor runs that set.
# A recorded expected count holds the gate until the open filed members equal it.
# No expected number means a set opened before the count existed: membership alone.
jq -e --arg repo "$REPO" "$MINE_DEF"'.active_set as $set
  | $set != null and $set.repository == $repo
  and ([.issues[] | select(same_repo)] | last | .set_id) == $set.set_id
  and (
    ($set.expected | type) != "number"
    or ([.issues[] | select(same_repo and .status == "open" and .set_id == $set.set_id)] | length) == $set.expected
  )' "$LOG" >/dev/null || OPEN_RC=$?
case "$OPEN_RC" in 0|1) ;; *) echo "ERROR: could not read $LOG for the coherence gate; stop before the offer" >&2; exit 1 ;; esac
if [ "$OPEN_RC" -eq 0 ]; then
  SET_ID=$(jq -er '.active_set.set_id' "$LOG") || exit 1
  QUALIFY_RC=0
  jq -e --arg repo "$REPO" --arg id "$SET_ID" "$MINE_DEF"'.active_set.has_chain or ([.issues[] | select(same_repo and .set_id == $id)] | length) >= 3' "$LOG" >/dev/null || QUALIFY_RC=$?
  case "$QUALIFY_RC" in
    0) printf 'COHERENCE=run SET_ID=%s\n' "$SET_ID" ;;
    1) set_log 'if .active_set.set_id != $id then error("coherence set changed") else
         .coherence_runs = ((.coherence_runs // []) + [{set_id:$id, repository:$repo, status:"skipped", completed_at:$ts, report:[]}])
         | .active_set = null end' --arg id "$SET_ID" --arg repo "$REPO" --arg ts "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" || exit 1 ;;
    *) echo "ERROR: could not count the coherence set in $LOG; stop before the offer" >&2; exit 1 ;;
  esac
fi
```

`COHERENCE=run` loads `create:coherence` and follows it to the end before Step 9c. Anything else prints nothing here: a one- or two-issue batch with no chain closes its set with a `skipped` receipt and adds no output, and only once its open filed members equal the expected count. Before that count is met the step prints nothing and writes nothing. A failed receipt write stops before the offer, with the set still open for recovery.

### Step 9c: Offer the inline run before the closing table

A capture session **offers to run every open issue it filed, right here in this thread, via `/subagent`** — not by emitting a separate-thread chip. The ordinary inline offer is made **once per session**, after the last issue is filed and before the final table (Step 9). No auto-start: execution begins only on an explicit "yes" in chat. The epic offer is made **once per qualifying parent**: declining one parent does not answer a different parent filed later.

**Epic branch — run this gate first.** One case changes the offer: this session's own filing created a tracking parent (`create:doc-gate`) whose recorded scope plans more than five children or leaves some not yet cut, and at least one of its children is filed. The gate reads only the `epic_parent` selector (`session:state`) over this session's rows — never a title, label or keyword — and skips a parent `epic_declined_match` already declined. It prints nothing for every other capture, and the rest of this step runs exactly as written.

<!-- test-anchor: issue-maker-epic-gate -->
```bash
EPIC_GATE=$(jq -ec --arg repo "$REPO" "$MINE_DEF"'. as $root |
  [.issues[] | epic_parent | . as $p
   | select(any($root.issues[]; (mine | (.chain.role // "") != "parent") and .chain.chain_id == $p.chain.chain_id))] as $qual |
  [$qual[] | select(epic_declined_match($root) | not) | .number] as $parents |
  {parents:$parents, qualifying:[$qual[].number],
   declined_chain:(if $root.epic_offer != null and $root.epic_offer.repository == $repo and $root.epic_offer.state == "declined" then
     ([$root.issues[] | select(same_repo and .number == $root.epic_offer.parent) | (.chain.chain_id // "")] | first // "")
     else "" end),
   offer:(if $root.epic_offer != null and $root.epic_offer.repository == $repo then $root.epic_offer else null end)}' "$LOG") \
  || { echo "ERROR: could not read $LOG for the epic gate; stop before the offer" >&2; exit 1; }
EPIC_RECORDED=$(printf '%s' "$EPIC_GATE" | jq -r '.offer.parent // empty')
if [ -n "$EPIC_RECORDED" ] && printf '%s' "$EPIC_GATE" | jq -e '.offer.state == "offered" and (.offer.parent as $p | .qualifying | index($p) | not)' >/dev/null; then
  # The parent was retracted or no longer qualifies: drop the unanswered offer.
  # The guard is this repository and this parent; it never clears another receipt.
  set_log 'if .epic_offer == null or .epic_offer.repository != $repo or .epic_offer.state != "offered" or .epic_offer.parent != ($p|tonumber) then error("epic offer changed") else .epic_offer = null end' --arg repo "$REPO" --arg p "$EPIC_RECORDED" || exit 1
  EPIC_RECORDED=""
  EPIC_GATE=$(printf '%s' "$EPIC_GATE" | jq -c '.offer = null')
fi
if [ -n "$EPIC_RECORDED" ] && printf '%s' "$EPIC_GATE" | jq -e '.offer.state == "declined" and (.parents | length > 0)' >/dev/null; then
  # A declined receipt yields only to a new undeclined qualifying parent.
  DECLINED_CHAIN=$(printf '%s' "$EPIC_GATE" | jq -r '.declined_chain // empty')
  set_log 'if .epic_offer == null or .epic_offer.repository != $repo or .epic_offer.state != "declined" or .epic_offer.parent != ($p|tonumber) then error("epic offer changed")
    else .epic_declined = ((.epic_declined // []) as $d
      | if any($d[]; .repository == $repo and (.parent == ($p|tonumber) or (($cid != "") and .chain_id == $cid))) then $d
        else $d + [{repository:$repo, parent:($p|tonumber), chain_id:(if $cid == "" then null else $cid end), declined_at:$ts}] end)
      | .epic_offer = null end' \
    --arg repo "$REPO" --arg p "$EPIC_RECORDED" --arg cid "$DECLINED_CHAIN" --arg ts "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" || exit 1
  EPIC_RECORDED=""
fi
if [ -n "$EPIC_RECORDED" ]; then
  printf 'EPIC_OFFER_STATE=%s PARENT=%s\n' "$(printf '%s' "$EPIC_GATE" | jq -r '.offer.state')" "$EPIC_RECORDED"
elif printf '%s' "$EPIC_GATE" | jq -e '.parents | length > 0' >/dev/null; then
  printf 'EPIC_OFFER=%s\n' "$(printf '%s' "$EPIC_GATE" | jq -r '.parents[0]')"
  LATER=$(printf '%s' "$EPIC_GATE" | jq -r '.parents[1:] | map(tostring) | join(" ")')
  [ -z "$LATER" ] || printf 'EPIC_LATER=%s\n' "$LATER"
fi
```

`EPIC_OFFER=` or `EPIC_OFFER_STATE=` loads `create:epic-offer`, which uses this step's cap read, offer stamp, acceptance and decline blocks and replaces only the offer text and its answer. With no output, continue below unchanged.

**Repo-wide cap (before the offer, for a single issue or batch).** Resolve `active-work-cap.sh` to the first executable of `$HOME/.claude/skills-worktree/.claude/scripts/active-work-cap.sh`, `$HOME/.claude/scripts/active-work-cap.sh`, or `.claude/scripts/active-work-cap.sh` — this repo may carry no `.claude/` directory. Read the census once per session; the default output line gives `CAP`, `ACTIVE`, and `FREE` together. Offer inline while `FREE > 0`; at `FREE == 0` **defer**, naming `{ACTIVE}/{CAP}` and the scope: `hand-off deferred — repo-wide active-work cap ({ACTIVE}/{CAP} in motion across all threads)`. If the script does not resolve, print `DEGRADED: active-work-cap.sh not found (checked all three paths) — offering inline without a repo-wide bound` and offer it anyway (the run applies its own ceiling; withholding it strands the issues). A **non-zero exit** from a script that did resolve means the count could not be read — treat it as `FREE = 0` and defer, naming the read failure rather than a fabricated count.

**Offer stamp.** When the offer is emitted, generate a local offer token (e.g. `offer-$(date +%s%N)`) and write it into `chip_task_id` on every open issue the offer covers — this is what stops `/wave` or `/pm` from launching a second offer for work already covered. The stamp is **not** a live card tool return; it is a locally-generated string. It is written through `runnable` — `mine` minus a tracking parent (`create:doc-gate`) — so it reaches only `$REPO`'s session-filed open rows that `/subagent` can run, and can never overwrite a token that belongs to another session's batch. A tracking parent is never offered, never stamped, and never sent in `INLINE_REQUEST` (`/subagent` refuses it as tracking-only); its children are offered like any chain. An ordinary offer, and the first epic offer of a session, stamp every `runnable` row. When a pending same-repository epic receipt is `offered`, the stamp writes that receipt's token instead: every `runnable` row when `scope_chain_id` is null, and only that chain's `runnable` rows when it is set.

<!-- test-anchor: issue-maker-step9c-offer-stamp -->
```bash
if jq -e '(.reg_tid // "") != "" or .handoff_checkpoint != null or .inline_checkpoint != null or .delivery_mode == "chip" or .delivery_mode == "chip-pending" or .delivery_mode == "chip-reserved"' "$LOG" >/dev/null; then
  echo "HOLD: reconcile existing chip reservation/launch before changing inline offers" >&2
  exit 1
fi
OFFER_TOKEN="offer-$(date +%s%N)"
set_log "$MINE_DEF"'if (.reg_tid // "") != "" or .handoff_checkpoint != null or .inline_checkpoint != null or .offer_accepted == true or .delivery_mode == "chip" or .delivery_mode == "chip-pending" or .delivery_mode == "chip-reserved" then error("reconcile existing execution receipt") else . end | .delivery_mode = "inline"
  | if .epic_offer != null and .epic_offer.repository == $repo and .epic_offer.state == "offered" then
      .epic_offer.offer_token as $recorded | .epic_offer.scope_chain_id as $cid
      | (.issues[] | runnable | select($cid == null or ((.chain.chain_id // "") == $cid)) | .chip_task_id) = $recorded
    else (.issues[] | runnable | .chip_task_id) = $tok end' \
  --arg tok "$OFFER_TOKEN" --arg repo "$REPO"
```

**Offer text.** Include the batch's inferred tier (Step 9b) and the model step-up warning when applicable. In default mode, ask explicitly:

```text
Ready to run {N} issue(s) inline via /subagent — inferred tier: {TIER} ({MODEL}/{EFFORT}).
{Model step-up warning if applicable — see Step 9b.}

Issues to run, in filing order:
1. #{a} — {title}
2. #{b} — {title}
{…one per open issue, in filing order}
{Increment chains: "#{b}–#{d} are increments 2–4 of one chain behind #{a}; they land in that order."}

Say **yes** to run them now in this thread. Say **no** to leave them filed; you can request the hand-off chip at any time.
```

In **rapid-fire mode**, use terser framing: *"Run {N} issue(s) inline — {TIER} ({MODEL}/{EFFORT})? [yes/no]"*; prepend the same applicable model step-up warning from Step 9b (including the Heavy-on-lower-tier recommendation), keeping it to one concise line. Rapid-fire trims commentary, never the pre-acceptance model/effort information

**On yes — acceptance.** Explicit user acceptance is required. The guard below records an invocation intent, not success. Set `USER_ACCEPTED=true` only from the user's actual yes; a guard's exit0 never authorizes marking execution accepted. A same-repository epic receipt in state `inline` with a non-null `scope_chain_id` snapshots only the runnable rows on that chain; otherwise the snapshot is every `runnable` row.

```bash
[ "${USER_ACCEPTED:-false}" = true ] || { echo "HOLD: explicit inline acceptance required" >&2; exit 1; }
if jq -e '(.reg_tid // "") != "" or .handoff_checkpoint != null or .inline_checkpoint != null or .offer_accepted == true or .delivery_mode == "chip" or .delivery_mode == "chip-pending" or .delivery_mode == "chip-reserved"' "$LOG" >/dev/null; then
  echo "HOLD: reconcile existing execution receipt before invoking /subagent" >&2
  exit 1
fi
INLINE_ATTEMPT_ID="inline-$(date -u +%s)-$$-$RANDOM-$RANDOM"
set_log "$MINE_DEF"'if (.reg_tid // "") != "" or .handoff_checkpoint != null or .inline_checkpoint != null or .offer_accepted == true or .delivery_mode == "chip" or .delivery_mode == "chip-pending" or .delivery_mode == "chip-reserved" then error("reconcile existing execution receipt") else . end
  | (if .epic_offer != null and .epic_offer.repository == $repo and .epic_offer.state == "inline" and (.epic_offer.scope_chain_id // "") != ""
     then .epic_offer.scope_chain_id as $cid | [.issues[] | runnable | select((.chain.chain_id // "") == $cid) | .number]
     else [.issues[] | runnable | .number] end) as $covered |
  if ($covered|length)==0 then error("no session issues") else
  .inline_checkpoint = {attempt_id:$attempt,state:"invocation-pending", repository:$repo, issues:$covered} end' --arg repo "$REPO" --arg attempt "$INLINE_ATTEMPT_ID" || exit 1
printf 'INLINE_REQUEST=%s\n' "$(jq -c '.inline_checkpoint' "$LOG")"
```

**Separate skill action:** invoke `/subagent` once with the issue numbers in the emitted `INLINE_REQUEST`. Do not execute the next shell block until that actual invocation returns confirmed success. A failed, partial, or lost invocation response leaves the intent for reconciliation and never authorizes an automatic retry. If evidence proves nothing started, clear only `.inline_checkpoint` and keep the offer pending. No shell comment substitutes for this skill action.

**Post-success receipt, in a separate tool call:** set `INLINE_RESULT=success` only from that actual successful invocation. Pass `INLINE_ATTEMPT_ID` from the emitted request into this later invocation (recover it from the pending receipt only for that invocation). Missing or non-success result stops without changing acceptance/tokens. The pending issue list, rather than newly filed rows, bounds cleanup.

```bash
[ -n "${INLINE_ATTEMPT_ID:-}" ] || { echo "HOLD: supply the saved inline attempt ID" >&2; exit 1; }
[ "${INLINE_RESULT:-unknown}" = success ] || { echo "HOLD: /subagent success was not confirmed" >&2; exit 1; }
if ! set_log "$MINE_DEF"'if .inline_checkpoint.state != "invocation-pending" or .inline_checkpoint.repository != $repo or .inline_checkpoint.attempt_id != $attempt
  then error("inline invocation receipt missing/mismatched") else
  .inline_checkpoint.issues as $covered | .offer_accepted = true |
  (.issues[] | mine | select(.number as $n | $covered | index($n)) | .chip_task_id) = null |
  .inline_checkpoint = null end' --arg repo "$REPO" --arg attempt "$INLINE_ATTEMPT_ID"; then
  echo "ERROR: /subagent started, but receipt persistence failed; retain pending intent and reconcile before another run" >&2
  exit 1
fi
```

**On no — decline.** Leave all issues filed and launch nothing. Clear `chip_task_id` from all covered issues so they are no longer counted as pending offered work in the cap census. The inline offer is withdrawn; the on-request hand-off block below remains available on explicit request (`"give me the chip"`, `"print the hand-off"`, etc.).

```bash
if jq -e '(.reg_tid // "") != "" or .handoff_checkpoint != null or .inline_checkpoint != null or .delivery_mode == "chip" or .delivery_mode == "chip-pending" or .delivery_mode == "chip-reserved"' "$LOG" >/dev/null; then
  echo "HOLD: reconcile existing chip reservation/launch before changing inline offers" >&2
  exit 1
fi
set_log "$MINE_DEF"'if (.reg_tid // "") != "" or .handoff_checkpoint != null or .inline_checkpoint != null or .offer_accepted == true or .delivery_mode == "chip" or .delivery_mode == "chip-pending" or .delivery_mode == "chip-reserved" then error("reconcile existing execution receipt") else . end | (.issues[] | mine | .chip_task_id) = null' --arg repo "$REPO"
```

**Refresh before acceptance.** When more issues arrive in later turns before acceptance, refresh the offer: re-emit the offer text covering all open issues (including the new ones), update `chip_task_id` on the new issues to the same offer token, and append the new issues to the offer.

**After acceptance.** New issues filed in later turns join the running batch (call `/subagent #newN` for each one as it is filed) rather than triggering a fresh offer.

**Increment chains.** The offer names the chain and its order; `/subagent` Step 6.0b serializes the increments behind their predecessor. Never split a chain across two offers.

A capture session ends with exactly one of **five** outcomes for its filed issues; never none, and never two:

1. **inline-run offer** — the user is asked in-thread; yes ends capture mode and starts `/subagent`, no leaves issues filed;
2. **deferred offer** — the repo-wide cap left no headroom (`FREE == 0`, or the count could not be read);
3. **inline-run offer (DEGRADED)** — active-work-cap.sh did not resolve; offer is still made without a repo-wide bound (a single inline run applies its own ceiling);
4. **on-request hand-off only** — the user explicitly asked for a chip instead of the inline path;
5. **epic offer** — the epic gate above printed a parent: `create:epic-offer` recommends a new `/pm epic #N` thread and keeps outcome 1 as the second choice (or, when this parent is already bound or its binding is unreadable, recommends outcome 1).

Outcome 2 defers the offer, never the issues: every issue is still filed, logged, and its URL still printed. Say so in one line and give the retry:

```text
Inline-run offer deferred — repo-wide active-work cap ({ACTIVE}/{CAP} in motion across all threads). All {N} issues are filed; re-run `/issue-maker` once work drains to offer inline execution.
```

---

**On-request hand-off:** only when explicitly requested, resolve/read `offer:handoff`; the chip/fallback template and registry mechanics are deferred to that module.

**Print the full issue for #N (on demand).** Because default mode no longer reprints the body at create time, the whole body is available on request instead: when the user asks to **"print the full issue for #N"** (or "show me the whole body of #N"), re-emit that issue's complete body **exactly as filed**, sourced from GitHub as the source of truth so the reprint always matches what is actually on the issue. Reprint what is there rather than asserting a shape: an issue this skill created carries the canonical 7 sections, but one opened elsewhere may not, and the reprint never implies otherwise.

```bash
gh issue view "$N" --repo "$REPO" --json body --jq .body
```

This is distinct from the "print the full prompt for #N" replay just above, which re-emits the coding-chip *prompt*, not the issue body. Printing is not a state change — the issue stays exactly as-is (mirrors `chip-launching.md` "Print-on-demand replay").

Closing line format:

```
Created #N: [<owner>/<repo>#N — <title>](<ISSUE_URL>)
```

**Running tally:** the log is the source of truth for "issues opened in this thread." Surface a tally after every 5 issues and on explicit request — rendered as the **canonical summary table from Step 9a** (`#`, `Increment`, `Delivers`, `Model`, `Est`), one row per open issue in filing order — including a `**Chain total**` row for each open chain it covers, since it is the same table under the same rules. **Rows come from `mine`, not from every open row** (`set_log`'s selector above): "issues opened in this thread" means this repo's, and a shared log otherwise renders another repo's URL, `Delivers`, `Model`, and `Est` here as if they were ours — the read-side counterpart of the write scoping — so the tally and the post-filing table are the same object rather than two competing shapes. Anything closed or retracted since is named in one line beneath the table instead of earning columns of its own. Every cell comes from the log record above — `delivers`, `tier`, and `est_bound` are stored there for exactly this reason — so the tally survives compaction; a row missing one renders `—` (Step 10's backfill rule), never a guess. The compaction recap in Step 1 reads the same log.

---
