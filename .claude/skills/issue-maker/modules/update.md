# Update existing issue

> Load only for: `/update` or natural-language edit-in-place for an existing issue
> Prerequisites: session state loaded; issue number and target repo identified

## Step 10: `/update <issue#> <statement>` — structured update

A first-class command for adding information to an existing issue **without leaving capture mode**. It is *not* a raw append — it follows a disciplined process:

1. **Fetch** current state:
   ```bash
   # Optional changed-field values are per edit; discard any prior create values.
   DELIVERS=""; EST_BOUND=""
   ISSUE_JSON=$(gh issue view "$N" --repo "$REPO" --json number,body,title,url,state,comments) || exit 1
   TITLE=$(printf '%s' "$ISSUE_JSON" | jq -er '.title') || exit 1
   ISSUE_URL=$(printf '%s' "$ISSUE_JSON" | jq -er '.url') || exit 1
   ISSUE_STATUS=$(printf '%s' "$ISSUE_JSON" | jq -er '.state | ascii_downcase') || exit 1
   CURRENT_BODY=$(printf '%s' "$ISSUE_JSON" | jq -r '.body')
   UPDATE_SNAPSHOT=$(printf '%s' "$ISSUE_JSON" | jq -ce '{title,body}') || exit 1
   printf 'UPDATE_SNAPSHOT=%s\n' "$UPDATE_SNAPSHOT"
   ```
2. **Classify** the statement — is it best added as:
   - a new checkbox under `## Acceptance Criteria` (precise, implementer-facing detail), or
   - an addendum to an existing section (Background / Problem / Notes), or
   - a new top-level section, or
   - a title edit when the request explicitly changes the issue title, or
   - a **comment** on the issue rather than a body edit (status/context that doesn't belong in the canonical spec)?

   Default bias: prefer **body edits** for AC/scope, prefer **comments** for status/context.
3. **Reflect before proposing the edit** — check whether the ask is narrower than it sounds, needs an adjacent concern, contains distinct issues, exceeds one bounded reviewable PR/pipeline, or contains material ambiguity; state the assumptions in the concrete proposal. If scope or estimate changes, evaluate both deliverable fit and the new planning bound. Resolve `split-thresholds.sh` through the three standard script candidates and use its coherent `--json` pair (documented missing/unusable fallback 180/120 with a `DEGRADED:` note); compare the bound with `split_over_min` using strict `>`. A natural seam plus an over-threshold bound triggers the split conversation even for one deliverable; with no independently mergeable seam, retain the long estimate and state why. If the new statement implies the issue should be **split**, surface that instead of blindly appending. This update operation never starts filing a chain silently.

   **A tracking parent** is a chain's parent, not a slice. Recognize it by its log row's `chain.role` being `"parent"` (from `create:doc-gate`), or, whenever its row is missing or has no `chain.role` (an update-only backfill row carries `chain:null`), by the fetched body carrying an `## Increment chain` section. Do not run the sizing or split reflection on it. Keep its `## Increment chain` checklist and its document link exactly as fetched unless the edit is about them, and never add a closing keyword that points at it. When the edit changes which children belong, update the checklist, the children's `- Parent:` lines, every row's `chain.total`, and the parent's `## Estimate` (the sum of the remaining children's estimates) together, then write the new bound to the parent row's `est_bound` after the edit is verified. Removing an open child from the chain without closing it is a membership-only repair: the child stays open, its `- Parent:` line and `chain` row are dropped, and its successor's `Depends on` line, the survivors' positions and the `{i}/{n}` titles are repaired the way `retract:close`'s re-cut does, minus the close, all as one confirmed change.
4. **Propose** the concrete diff, including the proposed title when it changes, the edited body, or the comment text, and ask for confirmation.
5. **Apply** once confirmed and capture the write result:
   **Freshness check before a whole-body write.** Immediately before applying a confirmed body edit, fetch the current title and body again. If either differs from the snapshot used for the proposal, do not write the stale proposal; rebuild it from the latest issue and get confirmation again. This is a best-effort stale check, not compare-and-swap: `gh issue edit --body` replaces the whole body and exposes no conditional revision, so a concurrent edit in the small interval between this final read and the write can still be overwritten. The post-write refetch verifies the resulting title/body, but cannot prove that a racing edit was not overwritten. When another editor is actively changing the issue, coordinate or use a comment instead of claiming the body update is atomic.

   ```bash
   [ "${UPDATE_CONFIRMED:-false}" = true ] || { echo "HOLD: confirmed edit proposal required" >&2; exit 1; }
   WRITE_RC=0
   if [ "${UPDATE_KIND:-body}" = comment ]; then
     gh issue comment "$N" --repo "$REPO" --body "$COMMENT" || WRITE_RC=$?
     [ "$WRITE_RC" -eq 0 ] || exit 1
     VERIFIED=$(gh issue view "$N" --repo "$REPO" --json title,url,state) || exit 1
     TITLE=$(printf '%s' "$VERIFIED" | jq -er '.title') || exit 1
     ISSUE_URL=$(printf '%s' "$VERIFIED" | jq -er '.url') || exit 1
     ISSUE_STATUS=$(printf '%s' "$VERIFIED" | jq -er '.state | ascii_downcase') || exit 1
   else
     : "${UPDATE_SNAPSHOT:?restore the snapshot used for the confirmed proposal}"
     FRESH=$(gh issue view "$N" --repo "$REPO" --json title,body) || exit 1
     printf '%s' "$FRESH" | jq -e --argjson before "$UPDATE_SNAPSHOT" '.title == $before.title and .body == $before.body' >/dev/null || {
       echo "HOLD: issue changed during confirmation; rebuild and confirm a new proposal before writing" >&2
       exit 1
     }
     NEW_TITLE="${NEW_TITLE:-$(printf '%s' "$UPDATE_SNAPSHOT" | jq -er '.title')}"  # preserve fetched title unless the proposal changed it
     WRITE_RC=0
     gh issue edit "$N" --repo "$REPO" --title "$NEW_TITLE" --body "$NEW_BODY" || WRITE_RC=$?
     # Verify after both success and uncertain failure; never retry blindly.
     VERIFIED=$(gh issue view "$N" --repo "$REPO" --json title,body,url,state) || exit 1
     VERIFIED_TITLE=$(printf '%s' "$VERIFIED" | jq -er '.title') || exit 1
     VERIFIED_BODY=$(printf '%s' "$VERIFIED" | jq -er '.body') || exit 1
     [ "$VERIFIED_TITLE" = "$NEW_TITLE" ] && [ "$VERIFIED_BODY" = "$NEW_BODY" ] || {
       echo "ERROR: remote issue does not match the confirmed title/body; no session receipt was written" >&2
       exit 1
     }
     TITLE="$VERIFIED_TITLE"
     ISSUE_URL=$(printf '%s' "$VERIFIED" | jq -er '.url') || exit 1
     ISSUE_STATUS=$(printf '%s' "$VERIFIED" | jq -er '.state | ascii_downcase') || exit 1
   fi
   UPDATE_RECEIPT=$(jq -cn --arg title "$TITLE" --arg url "$ISSUE_URL" --arg status "$ISSUE_STATUS" --arg repo "$REPO" --arg n "$N" --arg delivers "${DELIVERS:-}" --arg bound "${EST_BOUND:-}" '{repo:$repo,number:($n|tonumber),title:$title,url:$url,status:$status,delivers:$delivers,bound:$bound}') || exit 1
   printf 'UPDATE_RECEIPT=%s\n' "$UPDATE_RECEIPT"
   ```
   Carry `UPDATE_SNAPSHOT` across confirmation and `UPDATE_RECEIPT` across the apply/record tool boundary explicitly; shell variables do not survive separate tool calls.
   Use the fetch → modify → write-whole-body pattern (`gh issue edit --body` replaces the entire body — never truncate the existing content). do not retry blindly. For a comment update, a failed or uncertain response blocks the log update; inspect the remote comments before retrying.
6. Set `TITLE` and `ISSUE_URL` from that verified refetch; refresh `ISSUE_STATUS` if the edit changes state. **Only after the remote write is confirmed**, record `edited_at` on the log entry — **plus any summary-table field the edit actually changed** — and **print the updated issue URL as the closing line.** If the issue isn't already tracked in this thread's log (e.g. you're updating an issue opened elsewhere), add a minimal entry for it instead of silently skipping:

   ```bash
   : "${UPDATE_RECEIPT:?restore confirmed update receipt before local logging}"
   printf '%s' "$UPDATE_RECEIPT" | jq -e --arg repo "$REPO" --arg n "$N" '.repo == $repo and .number == ($n|tonumber)' >/dev/null || exit 1
   TITLE=$(printf '%s' "$UPDATE_RECEIPT" | jq -er '.title') || exit 1
   ISSUE_URL=$(printf '%s' "$UPDATE_RECEIPT" | jq -er '.url') || exit 1
   ISSUE_STATUS=$(printf '%s' "$UPDATE_RECEIPT" | jq -er '.status') || exit 1
   DELIVERS=$(printf '%s' "$UPDATE_RECEIPT" | jq -r '.delivers // ""') || exit 1
   EST_BOUND=$(printf '%s' "$UPDATE_RECEIPT" | jq -r '.bound // ""') || exit 1
   # DELIVERS / EST_BOUND: re-read from the body you just wrote, and set ONLY
   # when this edit changed them — empty string means "unchanged, leave the
   # stored value alone". EST_BOUND is the `plan on` bound in minutes.
   # Both are `${VAR:-}`: unlike Step 9's create path they are normally UNSET
   # here, and a bare "$DELIVERS" would abort the whole update under `set -u`.
   set_log "$MINE_DEF"'if any(.issues[]; .number == ($n|tonumber) and same_repo)
            then (.issues[] | select(.number == ($n|tonumber) and same_repo)) |=
                   (.edited_at = $ts
                    | .title = $t | .url = $u | .status = $status
                    | if $delivers == "" then . else .delivers = $delivers end
                    | if $bound == "" then . else .est_bound = ($bound|tonumber) end)
            else .issues += [{number:($n|tonumber), title:$t, url:$u, labels:[],
                              created_at:$ts, edited_at:$ts, status:$status, origin:"update", chip_task_id:null,
                              chain:null, tier:null, delivers:null, est_bound:null}] end' \
     --arg n "$N" --arg t "$TITLE" --arg u "$ISSUE_URL" --arg repo "$REPO" --arg status "$ISSUE_STATUS" \
     --arg ts "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" \
     --arg delivers "${DELIVERS:-}" --arg bound "${EST_BOUND:-}" || exit 1
   ```

   **An edit that changes what the issue delivers, or its estimate, must refresh those two fields — otherwise the running tally reports create-time values as current.** The log is the tally's source of truth after compaction (Step 9), so a `delivers`/`est_bound` left at its filing-time value survives as a confident-looking row that no longer matches the issue. Refresh on the two edits that move them: a body edit that changes the `## Estimate` line (re-read the `plan on` bound) or that materially changes the delivered scope (re-state the one-clause `Delivers`, `|` escaped as `\|`). A comment-only update and an AC clarification that moves neither leave both empty and change nothing. `tier` is deliberately not refreshed here — re-inferring a model tier is a fresh reflection pass (Step 3), not a byproduct of an append; if an edit genuinely re-sizes the work, that is the split conversation in sub-step 3, not a silent field rewrite.

   **Update-only backfills are excluded from `mine` and the session tally.** Their summary fields remain `null` because this thread inferred no tier and read no estimate. Rows included in the tally render missing `delivers`, `tier`, or `est_bound` as `—`; do not fabricate values.

   **Chips are create-time only.** `/update`/edit-in-place never spawns or refreshes a chip — a chip offered at Step 9 stays as-is even if the body changes materially afterward. Re-planning the chip itself is out of scope for this skill (open question in issue #635's Notes); if the drift matters, retract and re-create. This also means `/update` can never cause the reverse double-offer (`/wave` or `/pm` already offered a chip for this issue, then someone edits it here via `/update`): the step above never *reads* an existing `chip_task_id` to decide anything, and the only value it ever *writes* is `null` (when backfilling a minimal entry for an issue this thread's log didn't already track) — never a live one, so it has no way to spawn a competing chip.

### Coherence-pass fixes

`create:coherence` applies its clear fixes through this step, and only these: a `Depends on #<predecessor>` line between neighbouring chain increments, a `- Parent: #<parent>` line on a child, a boundary line's final/non-final form with its named content unchanged, and an `{i}/{n}` title marker. Each must target an open member of the set being read back (`set_id` matches, `origin:"create"`). For those, the pass's finding stands in for sub-step 4: set `UPDATE_CONFIRMED=true` without asking, and set `UPDATE_SNAPSHOT` to the `{title,body}` of the pass's own fetch — the read the fix was built from. When the pass has already written a fix to the same issue, the snapshot for the next one is that write's verified post-write read (sub-step 5), not the original fetch, and the next fix is built from that read too — otherwise the pass's own first write would fail the second fix's freshness check. Skip sub-step 1's fetch block, since re-running it would replace that snapshot with a newer read and let the freshness check accept an edit the fix never saw. Sub-steps 5 and 6 run unchanged — the freshness check against that snapshot, the post-write verification, and the confirmed-only log update. A freshness mismatch is not re-proposed: the fix is dropped and the pass reports it as a finding. `DELIVERS` and `EST_BOUND` stay empty, since none of these edits moves scope or the estimate. Any other edit the pass suggests goes through the ordinary confirmed path.

The same substitution applies to a `/subagent` split child when every one of these holds: the target is open, it is a child of the current split record (`.repos[<repo>].splits[<parent>]`), that split created it, and its body carries `- Parent: #<parent>`. The safety rules are the same for both callers. Build the fix from the pass snapshot. For a second fix on the same issue, use the verified post-write read. Refetch and compare immediately before the write. On a mismatch, drop the fix into the report. Verify the result after the write. The write is not compare-and-swap: `gh issue edit --body` replaces the whole body and exposes no conditional revision. For the `/subagent` caller, the caller records the verified `UPDATE_RECEIPT` on the split record. Do not write the issue-maker log row. Do not print the issue URL closing line.

---

## Step 11: Natural-language edit-in-place

Phrases like **"also add X to issue #N"**, **"edit #N …"**, **"update #N with …"** route through the same fetch → classify → propose → confirm → apply → print-link path as `/update` (Step 10) — they edit the existing issue via `gh issue edit`, never create a duplicate. The explicit `/update` command and natural-language edits are two front doors to one mechanism.

---
