# Batch and increment chains

> Load only for: the user supplied multiple issues, or sizing requires an increment chain
> Prerequisites: session state loaded; create module loaded for per-issue behavior; crossrefs module loaded only when linking a chain

## Step 6: Batch input

If the user describes multiple issues in one message (a numbered/bulleted list, or a `batch:` prefix), treat each as its own issue: run the full per-issue flow (reflect → dedup → draft → labels → auto-create → report) **sequentially**, one `gh issue create` per issue. After the last issue of the batch is filed, print the **canonical summary table defined in Step 9a** — one row per issue, in filing order, columns and derivations exactly as that step defines them. Print it once for the whole batch, not once per create.

**Order within a batch.** Earlier `Created #N: …` links are intermediate output. Hold the last issue’s link for Step 9’s closing order, and print it only once.

**Every issue is still created; the batch gets one inline-run offer after the last issue.** Step 9c owns the offer and its repo-wide cap check for both single issues and batches; place the offer or deferral before the closing table. The cap may defer execution, but it never prevents filing any issue. A separate-thread chip is available only on explicit request, except Step 9c's epic gate: a tracking parent this filing created that plans more than five children, or leaves scope uncut, gets a recommended `/pm epic #N` thread (`create:epic-offer`).

**Increment chains preserve order in that same inline-run offer.** The sizing check turns one oversized ask into up to five increment issues. The chain is ordered and its increments land in sequence, so Step 9c names the chain and its order; the launched thread's `/subagent` Step 6.0b serializes them from there.

## Step 6b: Open the coherence set before the first create

A batch or chain is read back as a whole once its last member is filed (`create:coherence`). That pass needs to know which rows belong to this filing and what they were cut from, after compaction as well as in context, so the set is recorded explicitly — never inferred from titles, labels, timestamps, or the word "epic".

Run this block **before the first create** of every batch, and again when any request (or a single ask) becomes a chain — with `IS_CHAIN_SET=true`, before `create:increment-draft`'s identity block. Set `SOURCE_ASK` to the user's original ask text, verbatim (the whole batch message for a batch). A new set records how many members it will file. A batch passes that number as `SET_EXPECTED`. A chain records `TOTAL` — the increments being filed, not bullets left under `## Not yet cut` — and a chain with a tracking parent (`CHAIN_ROLE=parent`) records the parent plus those children (`TOTAL + 1`). A set already open is kept only when this run continues the **same** filing — a chain inside the open batch, `create:doc-gate` adding the document reference, or a recovered session resuming it — and the caller says so with `SET_CONTINUE=true`. Continuing never changes the expected count: a chain inside a batch joins the batch's set, and the pass waits for the batch's last member, not the chain's last increment. A new filing that finds a set still open stops instead: an unfinished earlier filing must reach its coherence step (or be closed) first, so two filings never share one set or one source ask. The one exception is an abandoned filing: an open set in this repository whose filed members were all retracted (none left open) and whose pass never started is closed as `abandoned` in `.coherence_runs`, and the new set opens in its place.

<!-- test-anchor: issue-maker-coherence-open-set -->
```bash
: "${SOURCE_ASK:?capture the original ask text before opening the set}"
# A new set records its member count. Continuing a set never replaces that count,
# so a chain inside a batch does not substitute the chain total.
if [ "${SET_CONTINUE:-false}" != true ]; then
  if [ "${IS_CHAIN_SET:-false}" = true ]; then
    : "${TOTAL:?a chain set records its total}"
    [[ "$TOTAL" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: chain total must be a positive whole number" >&2; exit 1; }
    if [ "${CHAIN_ROLE:-}" = parent ]; then
      SET_EXPECTED=$((TOTAL + 1))
    else
      SET_EXPECTED=$TOTAL
    fi
  fi
  : "${SET_EXPECTED:?record how many members this set will file}"
  [[ "$SET_EXPECTED" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: expected member count must be a positive whole number" >&2; exit 1; }
  EXPECTED_JSON=$SET_EXPECTED
else
  EXPECTED_JSON=null
fi
SET_ID=$(python3 -c 'import uuid; print(uuid.uuid4())') || exit 1
set_log "$MINE_DEF"'(.active_set.set_id // "") as $open
  | (if .active_set != null and $continue != true and .active_set.repository == $repo and .active_set.review == null
        and ([.issues[] | select(same_repo and .set_id == $open)] | length) > 0
        and ([.issues[] | mine | select(.set_id == $open)] | length) == 0
     then .coherence_runs = ((.coherence_runs // []) + [{set_id:$open, repository:$repo, status:"abandoned", completed_at:$ts, report:[]}])
       | .active_set = null else . end)
  | if .active_set != null and .active_set.repository != $repo then error("a coherence set is still open for another repository; finish it there first")
  elif .active_set != null and $continue != true then error("a coherence set is still open from an unfinished filing; finish or close it before starting another")
  elif .active_set != null then .active_set.has_chain = (.active_set.has_chain or $chain)
    | if $ref != "" then .active_set.source.ref = $ref else . end
  else .active_set = ({set_id:$id, repository:$repo, has_chain:$chain,
    source:{ask:$ask, ref:(if $ref == "" then null else $ref end)}, review:null, applied_fixes:[]}
    + (if ($expected | type) == "number" and $expected >= 1 then {expected:$expected}
       elif $continue then {} else error("record how many members this set will file") end)) end' \
  --arg id "$SET_ID" --arg repo "$REPO" --arg ask "$SOURCE_ASK" --arg ref "${SOURCE_REF:-}" \
  --arg ts "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" \
  --argjson chain "${IS_CHAIN_SET:-false}" --argjson continue "${SET_CONTINUE:-false}" \
  --argjson expected "$EXPECTED_JSON" || {
  echo "ERROR: could not open the coherence set; do not file the first member" >&2
  exit 1
}
```

After the set is open, its expected count changes only through the helper below — never by counting filed rows. When the user adds an issue mid-filing, run it with `SET_EXPECTED` set to the new count (the stored count plus how many were added). When `retract:close` retracts one member mid-filing and other open members of the set remain, it runs the helper with `SET_EXPECTED_DELTA=-1` only for the reconciliation that closed the row, or a retry whose checkpoint still owes that delta. A retry that finds the row already closed and the delta already applied does not run the helper. When that retraction leaves no open member, it does not run the helper; the next filing closes the set as `abandoned`, as above. A set with no `expected` number, opened before this count was recorded, is left unchanged.

<!-- test-anchor: issue-maker-set-expected -->
```bash
# The only update of an open set's expected count. SET_EXPECTED replaces it;
# SET_EXPECTED_DELTA adds to the stored number. Never count rows to decide it.
if [ -n "${SET_EXPECTED:-}" ] && [ -n "${SET_EXPECTED_DELTA:-}" ]; then
  echo "ERROR: set SET_EXPECTED or SET_EXPECTED_DELTA, not both" >&2
  exit 1
fi
if [ -n "${SET_EXPECTED_DELTA:-}" ]; then
  [[ "$SET_EXPECTED_DELTA" =~ ^-?[1-9][0-9]*$ ]] || { echo "ERROR: expected-count delta must be a non-zero whole number" >&2; exit 1; }
  EXPECTED_ARG=null
  DELTA_ARG=$SET_EXPECTED_DELTA
elif [ -n "${SET_EXPECTED:-}" ]; then
  [[ "$SET_EXPECTED" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: expected member count must be a positive whole number" >&2; exit 1; }
  EXPECTED_ARG=$SET_EXPECTED
  DELTA_ARG=null
else
  echo "ERROR: name the set's expected member count" >&2
  exit 1
fi
KIND=$(jq -er --arg repo "$REPO" '.active_set as $s | if $s == null or $s.repository != $repo then "missing" elif ($s.expected | type) != "number" then "legacy" elif $s.review != null then "started" else "open" end' "$LOG") || { echo "ERROR: could not read the coherence set" >&2; exit 1; }
case "$KIND" in
  legacy) exit 0 ;;
  missing) echo "ERROR: no coherence set is open in this repository" >&2; exit 1 ;;
  started) echo "ERROR: coherence pass already started" >&2; exit 1 ;;
esac
set_log "$MINE_DEF"'if .active_set == null or .active_set.repository != $repo then error("no coherence set is open in this repository")
  elif .active_set.review != null then error("coherence pass already started")
  elif (.active_set.expected | type) != "number" then .
  elif $delta != null then
    (.active_set.expected + $delta) as $next |
    if $next < 1 then error("expected member count must stay positive")
    else .active_set.expected = $next end
  elif $n != null then .active_set.expected = $n
  else error("expected count missing") end' \
  --arg repo "$REPO" --argjson n "$EXPECTED_ARG" --argjson delta "$DELTA_ARG" || {
  echo "ERROR: could not update the coherence set's expected count" >&2
  exit 1
}
```

File every member of the set with `SET_MEMBER=true` in `create:file` (a chain increment defaults to it); that receipt field, not the open set alone, is what stamps the row with the set's id.

`SOURCE_REF` is empty until a document exists. `create:doc-gate` reruns the open-set block above with `SET_CONTINUE=true` and `SOURCE_REF` set to the approved document's location (`#<parent> § PRD`, the shared doc link, or the repo path) so the pass reads the set against the document rather than the ask. That continue does not change the expected count. A single issue never loads this module, so it never opens a set and never gets a pass.

---
