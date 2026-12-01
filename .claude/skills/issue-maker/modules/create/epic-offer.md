# Create: recommend a `/pm epic` thread for a big capture

> Load only for: `create:postfile` Step 9c's epic gate printed `EPIC_OFFER=<n>` or `EPIC_OFFER_STATE=<state> PARENT=<n>`
> Prerequisites: session state loaded; Step 9b tier known; Step 9c's cap read, offer stamp, acceptance and decline blocks in context

A capture that ends with a tracking parent bigger than one chain — more than five planned children, or scope still under `## Not yet cut` — is work for several waves. Running it in this thread ties the capture thread up for days, and `/pm epic #N` (`/pm` Step 0d) exists for exactly that. So the closing offer **recommends a new thread running `/pm epic #N`** for that parent and keeps the inline run as the second choice. Every other capture keeps Step 9c's offer word for word.

**What makes it fire, and nothing else.** The parent must be a row this session filed with `role:"parent"` and an `epic_scope` record (`create:doc-gate`), read through `epic_parent` (`session:state`). No title, label, keyword or body text is read, so an issue titled "epic …" never triggers it, and only an explicit `/pm epic #N` ever makes an issue an epic in `/pm`. This is the one place a capture thread recommends a chip; the rule exception it uses is `chip-launching.md` "PM-context inline gate", third non-routing case.

## 1. Read whether this parent is bound

`/pm epic` keeps one session per epic, in `.repos[<key>].epics[<session>]`. A second thread for this same parent would fight its scope record, so ask `pm-epic.sh bound-by` about this parent first. Another epic being bound does not withhold the offer: only this parent does. Resolve `pm-epic.sh` to the first executable of `$HOME/.claude/skills-worktree/.claude/scripts/pm-epic.sh`, `$HOME/.claude/scripts/pm-epic.sh`, `.claude/scripts/pm-epic.sh` (skip the installed paths when `HOME` is unset or empty).

<!-- test-anchor: issue-maker-epic-bound -->
```bash
PM_EPIC_SH=""
for candidate in "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/pm-epic.sh}" "${HOME:+$HOME/.claude/scripts/pm-epic.sh}" ".claude/scripts/pm-epic.sh"; do
  [ -n "$candidate" ] && [ -x "$candidate" ] && { PM_EPIC_SH="$candidate"; break; }
done
EPIC_BOUND=""   # this parent's number, "unreadable", or empty for free
if [ -z "$PM_EPIC_SH" ]; then
  echo "DEGRADED: pm-epic.sh not found (checked all three paths) — cannot see a bound epic, recommending inline" >&2
  EPIC_BOUND=unreadable
elif [ -z "${EPIC_PARENT:-}" ]; then
  echo "DEGRADED: no parent number to check — cannot see a bound epic, recommending inline" >&2
  EPIC_BOUND=unreadable
else
  BOUND_RC=0
  BOUND_LINE=$(CLAUDE_SESSION_REPO="$REPO" "$PM_EPIC_SH" bound-by "$EPIC_PARENT" 2>/dev/null) || BOUND_RC=$?
  if [ "$BOUND_RC" -eq 0 ] && [ "$BOUND_LINE" = free ]; then
    EPIC_BOUND=""
  elif [ "$BOUND_RC" -eq 0 ] && [ "${BOUND_LINE%%$'\t'*}" = bound ]; then
    EPIC_BOUND="$EPIC_PARENT"
  else
    EPIC_BOUND=unreadable
  fi
fi
printf 'EPIC_BOUND=%s\n' "${EPIC_BOUND:-none}"
```

`bound-by` reads the session log's `$REPO` (passed as `CLAUDE_SESSION_REPO`), not the working directory's repository. It prints `free` when this parent has no owner (another epic's binding counts as free). A `bound` line, session or legacy, means this parent is bound. Any other status, a non-zero exit, a missing helper, or a missing parent number is `unreadable`, never free. The printed form of free is `none`; empty and `none` mean the same thing.

## 2. Cap, stamp, record

With no receipt yet (`EPIC_OFFER=`), first run Step 9c's decline block: it clears only this session's tokens, so stamps an earlier failed attempt left behind are not counted against this offer, while other sessions' tokens stay counted. Then run Step 9c's repo-wide cap read as written. At `FREE == 0` (or an unreadable count) print Step 9c's deferral line; only when this parent is free (`EPIC_BOUND` empty or `none`; the printed form is `none`) add the clause `When work drains, start a new thread with /pm epic #<n> for the tracking parent.` (this parent bound, or an unreadable read, gets the deferral line alone). Nothing is stamped, recorded or offered; no chip is suggested in its place.

Otherwise record and stamp in this order. When `.epic_declined` has no entry for this repository, run Step 9c's offer-stamp block first — it stamps every `runnable` row, exactly as an ordinary offer does — then record the offer with `scope_chain_id` null. When `.epic_declined` already has an entry for this repository (a later parent after a decline, including a legacy declined receipt the gate just archived), mint `OFFER_TOKEN`, record the offer first so `scope_chain_id` is that parent's chain, then run the same stamp block. The stamp reads the pending receipt: a `scope_chain_id` writes the recorded token only onto that chain's `runnable` rows, and a null scope writes it onto every `runnable` row. This receipt is what recovery reads:

<!-- test-anchor: issue-maker-epic-offer-record -->
```bash
: "${EPIC_PARENT:?take the parent from EPIC_OFFER=}"
: "${OFFER_TOKEN:?run the Step 9c offer stamp first}"
set_log "$MINE_DEF"'if .epic_offer != null and (.epic_offer.repository == $repo or .epic_offer.state == "offered" or .epic_offer.state == "thread")
    then error("an epic offer is already recorded; follow its state, or reconcile it in its own repository")
  elif ([.issues[] | epic_parent | select(.number == ($p|tonumber))] | length) != 1 then error("not a qualifying tracking parent from this session")
  else ([.issues[] | epic_parent | select(.number == ($p|tonumber))][0]) as $parent
    | (any((.epic_declined // [])[]; .repository == $repo)) as $reoffer
    | .epic_offer = {parent:($p|tonumber), repository:$repo, state:"offered", offer_token:$tok,
    bound_epic:(if $bound == "" or $bound == "none" then null
      elif $bound == "unreadable" or $bound == "unset" then "unreadable"
      elif $bound == $p then ($p|tonumber) else null end),
    offered_at:$ts,
    scope_chain_id:(if $reoffer then ($parent.chain.chain_id // null) else null end)} end' \
  --arg repo "$REPO" --arg p "$EPIC_PARENT" --arg tok "$OFFER_TOKEN" --arg bound "${EPIC_BOUND-unset}" \
  --arg ts "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" || exit 1
```

A failed write stops before the question; the stamps it followed are ordinary offer tokens, cleared by the decline block above when the gate re-offers on resume. An answered (`inline` or `declined`) receipt from another repository in a shared log is replaced; an unanswered or `thread` one blocks until reconciled there.

**Refresh before an answer.** When more issues are filed while the offer is still `offered`, or on recovery, re-run section 1 first, then stamp the new `runnable` rows with the recorded token and name them in the re-asked question. The refresh also replaces the recorded `bound_epic` with that fresh read, so a different epic (or this parent becoming free) stores null and frees the thread option, while this same parent or an unreadable read withholds it; the receipt itself is not replaced:

<!-- test-anchor: issue-maker-epic-offer-refresh -->
```bash
[ "${EPIC_BOUND+set}" = set ] || { echo "HOLD: re-run section 1's bound-epic read before the refresh" >&2; exit 1; }
: "${EPIC_PARENT:?refresh the offer recorded for this parent}"
set_log "$MINE_DEF"'if .epic_offer == null or .epic_offer.repository != $repo or .epic_offer.state != "offered" or .epic_offer.parent != ($p|tonumber) then error("no open epic offer to refresh")
  else .epic_offer.bound_epic = (if $bound == "" or $bound == "none" then null
    elif $bound == "unreadable" or $bound == "unset" then "unreadable"
    elif $bound == (.epic_offer.parent|tostring) then .epic_offer.parent else null end)
    | .epic_offer.offer_token as $tok | .epic_offer.scope_chain_id as $cid
    | (.issues[] | runnable | select(.chip_task_id == null) | select($cid == null or ((.chain.chain_id // "") == $cid)) | .chip_task_id) = $tok end' \
  --arg repo "$REPO" --arg bound "$EPIC_BOUND" --arg p "$EPIC_PARENT" || exit 1
```

## 3. Ask

Ask once for this parent through `AskUserQuestion` (vehicle `ask-menu.md`; typed prose only when headless), recommended option first. Name the parent, its planned and not-yet-cut counts, the inline tier from Step 9b with its model step-up warning, and the issues an inline run would cover, in filing order. When the gate printed `EPIC_LATER=`, name those parents in one line as next after this epic finishes (`/pm epic #<m>`). One session holds each epic, so this parent never gets a second thread option while it is bound. A different epic being bound does not change the question.

- **This parent is free** (`EPIC_BOUND` empty or `none`, including when a different epic is bound): `"New thread: /pm epic #{N} (Recommended)"`, `"Run {K} issue(s) inline here"`, `"Leave them filed"`.
- **This parent is already bound, or the read is unreadable**: say `Epic #{N} already has a /pm epic thread` (or `could not read whether epic #{N} is bound`), then `"Run {K} issue(s) inline here (Recommended)"`, `"Leave them filed"`. No thread option.

Rapid-fire, one line, keeping Step 9b's step-up warning: `Epic #{N} plans {P} children ({U} not yet cut) — new /pm epic thread (recommended), inline here — {TIER} ({MODEL}/{EFFORT}), or leave filed?`; when this parent is bound or the read failed, `Epic #{N} already has a /pm epic thread — run {K} inline here — {TIER} ({MODEL}/{EFFORT}) (recommended), or leave filed?`

**Issues outside the epic.** When `scope_chain_id` is null and the session also filed `runnable` rows that are not on the parent's chain, the inline option covers all of them, as today, and the thread option covers only the parent's children. Say so in the question, naming the others: after a thread answer they stay filed with no pending offer, and the next step for them is `/subagent #x …` here or a fresh `/issue-maker` offer.

**Re-offer after a decline.** When the recorded receipt's `scope_chain_id` is set, the inline option lists only that chain's runnable children and names this tracking parent as tracking-only. Do not name an earlier chain, or any standalone row, as inline coverage.

## 4. Record the answer

Set `EPIC_ANSWER` only from the user's actual choice: `thread`, `inline`, or `declined`. The write re-checks the parent under the session-log lock, so a parent retracted since the question, an answer for another parent, a repeated answer, or a thread answer while an epic was bound all fail with nothing changed. One switch is allowed: `thread` → `inline` while no handoff receipt exists yet (for example, the handoff's bound-epic re-check stopped it), so the inline choice survives without a second reservation. That switch skips the parent re-check, because the inline run covers the session's runnable rows rather than the parent.

<!-- test-anchor: issue-maker-epic-answer -->
```bash
case "${EPIC_ANSWER:-}" in thread|inline|declined) ;; *) echo "HOLD: record the user's actual answer (thread, inline or declined)" >&2; exit 1 ;; esac
: "${EPIC_PARENT:?answer the offer recorded for this parent}"
set_log "$MINE_DEF"'if .epic_offer == null or .epic_offer.repository != $repo or .epic_offer.parent != ($p|tonumber)
    or (.epic_offer.state != "offered" and ($a != "inline" or .epic_offer.state != "thread"))
    then error("no open epic offer for this parent")
  elif (.reg_tid // "") != "" or .handoff_checkpoint != null or .inline_checkpoint != null or .offer_accepted == true
    or .delivery_mode == "chip" or .delivery_mode == "chip-pending" or .delivery_mode == "chip-reserved"
    then error("reconcile existing execution receipt")
  elif $a == "thread" and .epic_offer.bound_epic != null then error("this parent already has a /pm epic thread, or its binding is unreadable; no second thread")
  elif .epic_offer.state == "offered" and ([.issues[] | epic_parent | select(.number == ($p|tonumber))] | length) != 1
    then error("tracking parent no longer qualifies")
  else .epic_offer.state = $a | .epic_offer.answered_at = $ts
    | if $a == "declined" then
        ([.issues[] | select(same_repo and .number == ($p|tonumber)) | .chain.chain_id // empty] | first // null) as $cid
        | .epic_declined = ((.epic_declined // []) as $d
            | if any($d[]; .repository == $repo and (.parent == ($p|tonumber) or (((.chain_id // "") != "") and $cid != null and .chain_id == $cid)))
              then $d
              else $d + [{repository:$repo, parent:($p|tonumber), chain_id:$cid, declined_at:$ts}] end)
      else . end
    | if $a == "inline" then . else (.issues[] | mine | .chip_task_id) = null end end' \
  --arg repo "$REPO" --arg p "$EPIC_PARENT" --arg a "$EPIC_ANSWER" --arg ts "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" || exit 1
```

Then, by answer:

- **`inline`** — run Step 9c's **On yes** acceptance block with `USER_ACCEPTED=true`, the `/subagent` invocation, and the post-success receipt, unchanged. The recorded `inline` answer is the user's yes.
- **`declined`** — the write above already cleared the offer tokens, as Step 9c's decline does, and recorded this parent on `.epic_declined`. The decline applies to this parent only; a later, different epic parent gets its own question. Leave everything filed; `/pm epic #{N}` in a new thread is still the way to run this parent later.
- **`thread`** — the write cleared this offer's inline stamps. Load `offer:handoff` with `HANDOFF_EPIC_PARENT={N}` and follow it from its cap check: reservation, frozen payload, the live card tool or a printed block. Its payload is the epic variant (that module). The user's pick is the explicit request that module requires.

## 5. Recovery

The gate prints `EPIC_OFFER_STATE=<state> PARENT=<n>` while a receipt exists. Resume by state. Never ask again or re-stamp an answered receipt (`inline`, `thread`, or `declined`). An `offered` receipt is refreshed, then re-asked. Entries in `.epic_declined` are answered; never replay them.

| State | Next step |
|-------|-----------|
| `offered` | Re-run section 1, then the refresh block (it stores the fresh `bound_epic` and stamps rows filed since on this receipt's scope; no new record), then ask section 3's question again from the recorded parent and the refreshed binding. A failed refresh stops before the question. A parent retracted meanwhile was already dropped by the gate, and the ordinary offer runs. |
| `inline` | `.inline_checkpoint` set → Step 9c reconciliation only. `offer_accepted` → done. Neither → run the acceptance block from the recorded answer. |
| `thread` | `.handoff_checkpoint` set → `offer:handoff` reconciliation only, never a second reservation. None → load `offer:handoff` fresh with `HANDOFF_EPIC_PARENT`, or, when it stopped because this parent is already bound or the read failed, or the user now picks inline, record `EPIC_ANSWER=inline` and continue as `inline`. |
| `declined` | Nothing to run for this parent. Then rerun the Step 9c gate: a different undeclined qualifying parent filed later is offered, and this parent is not asked again. |
