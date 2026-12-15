<!-- go-on-routing:begin -->
Route `review:merge`.

**Trigger:** the lane reaches Step 8.

**Prerequisites:** the `token-exhaustion` or `unplanned` kind module routed the lane here, and the lane preflight resolved every review module. `review:prepare` ran, and Step 7 found no unresolved findings.

**Loop-backs:** Step 8 returns to Steps 6 and 7 in `review:respond`. Its non-clean `BEHIND` path uses Step 1's exit table in `review:prepare`. Test Plan checkboxes are never checked before merging (`cr-merge-gate.md` Step 2).
<!-- go-on-routing:end -->

## Step 8: Check merge gate

Run the shared merge-gate verifier (implements CR 1 explicit APPROVED on current HEAD / BugBot 1-clean / Greptile severity + CI + BEHIND checks):

```bash
# CLEAN_BEHIND is state derived from THIS evaluation only. Clear it on entry —
# before the gate runs, ahead of every branch below, including exit 0 — because
# /go-on re-enters Step 8 (the rebase branch re-runs the gate, and Step 7 loops
# back through Step 6). A value left over from an earlier pass would hand a PR
# that is no longer BEHIND to Step 10 as a clean-BEHIND merge.
CLEAN_BEHIND=0

GATE_JSON=$("$MERGE_GATE_SH" "$PR_NUM")
GATE_EXIT=$?
```

Branch on the exit code:

- `0` → `[DONE]` — Merge gate satisfied. Proceed to Step 10. `CLEAN_BEHIND` stays `0` here.
- `1` → `[ACTION]` — Gate not met. Parse `missing` from the JSON output and act accordingly:
  - CR path with **"need 1 explicit CR APPROVED review on HEAD"**: if the current SHA is still within the 12-minute CR polling window, return to **Step 6** and keep polling — do NOT re-trigger yet. Only after the 12-minute timeout, and only within the 2-trigger-per-hour budget, post `@coderabbitai full review` once and return to **Step 6**.
  - CR path with **"CR approval on HEAD ... retracted by later CHANGES_REQUESTED"**: CR retracted approval. Return to **Step 7** to process the findings. Re-trigger only after fixes are pushed (the new SHA invalidates prior reviews regardless).
  - CR path with **"CodeRabbit check-run not green on HEAD"** or **"latest CR review on HEAD requests changes"**: CR has findings; return to **Step 7** to process them.
  - BugBot path with **"no BugBot review on HEAD"**: BugBot hasn't reviewed the current HEAD yet; return to **Step 6** to poll for the review.
  - BugBot path with **"latest BugBot review on HEAD has findings"**: return to **Step 7** to process findings.
  - Greptile path with **"unresolved Greptile thread(s)"**: return to **Step 7** to process; if P0 remains after fix, a re-trigger is a new paid review: ask the owner, and post `@greptileai` only on their approval in chat (subject to the 3-review cap per `.claude/rules/greptile.md`).
  - **"branch is BEHIND base"**: **probe before prescribing anything** (issue #1564). A *verified clean* `BEHIND` is an auto-merge, not a rebase — canonical in `.claude/rules/cr-merge-gate.md` Step 1d and `CLAUDE.md` "PR MERGE AUTHORIZATION" (issue #754), and encoded the same way in `.claude/agents/phase-c-merger.md` (issue #1563) and `fixpr/SKILL.md` Step 6. Rebasing a clean `BEHIND` moves HEAD, discarding the bot approval that had already satisfied the rest of the gate and restarting CI — the treadmill the carve-out exists to avoid.

    **Re-resolve the reviewer before probing — never reuse Step 5's variable.**
    Step 5 leaves `$REVIEWER` as the literal string `unknown` on its exit-`1`
    branch (its "treat as CR" instruction changes the *routing*, not the
    variable), and Step 6's escalations persist the new owner with
    `"$REVIEWER_OF_SH" --sticky …` **without** reassigning the shell variable. A
    bare `-n` guard therefore admits two wrong values: `--reviewer unknown` is a
    usage error (exit `2` → `[BLOCKED]`), and a stale `cr` after a
    BugBot/Greptile escalation gates the *wrong* path — a gate that can never go
    green, whose residual blocker reads as "not clean" and buys exactly the
    rebase this step exists to prevent. Validate the value and pass the flag
    **only** when it is one of the three the script accepts; otherwise omit it
    and let `merge-gate.sh` auto-detect, which reads the same sticky assignment
    Step 6 persisted. Same shape as `.claude/agents/phase-c-merger.md` Step 1
    (issue #1563).

    ```bash
    # Re-read rather than reuse: session-state holds any sticky escalation
    # Step 6 persisted, which never reached this shell's $REVIEWER.
    CB_REVIEWER=""
    RESOLVED_EXIT=0
    RESOLVED=$("$REVIEWER_OF_SH" "$PR_NUM") || RESOLVED_EXIT=$?
    if [[ "$RESOLVED_EXIT" -eq 5 ]]; then
      # Malformed session-state — STOP HERE, do not probe. Exit 5 is Step 5's
      # documented fail-fast, and omitting --reviewer would not be a safe
      # degradation: it lets merge-gate.sh fall through to a live-history guess
      # that can mis-route an already-escalated PR back to CR, mark a clean
      # BEHIND as unclean, and prescribe the rebase this step exists to prevent.
      # Report [BLOCKED] and leave CLEAN_BEHIND at 0; repair or remove
      # ~/.claude/session-state.json and re-run /go-on.
      echo "reviewer-of.sh exit 5: session-state malformed — blocking, not probing." >&2
      # → [BLOCKED]: skip the probe entirely.
    else
      case "$RESOLVED" in
        cr|bugbot|greptile) CB_REVIEWER="$RESOLVED" ;;
        *) CB_REVIEWER="" ;;   # `unknown` and anything else → omit the flag
      esac

      # Reached ONLY when the resolution above did not block. `|| CB_EXIT=$?`,
      # not a bare assignment: exit 1 is the EXPECTED pre-tick result here, and
      # under `set -e` a bare assignment would abort the block before the status
      # was ever captured.
      CB_EXIT=0
      if [[ -n "$CB_REVIEWER" ]]; then
        CB_JSON=$("$CLEAN_BEHIND_SH" "$PR_NUM" --reviewer "$CB_REVIEWER") || CB_EXIT=$?
      else
        CB_JSON=$("$CLEAN_BEHIND_SH" "$PR_NUM") || CB_EXIT=$?
      fi
    fi
    ```

    An omitted `--reviewer` is safe **only** on the non-blocking branch, where
    `reviewer-of.sh` returned a usable answer that simply was not one of the
    three enum values (`unknown` — no bot has reviewed yet). It is never a
    substitute for a resolution that failed.

    Read the JSON, never `$?` after a pipe. `CLEAN_BEHIND` was already cleared at
    Step 8 entry, so only the two clean outcomes below can raise it:

    - `0` (`safe_to_offer: true`) → `[ACTION]` — **verified clean `BEHIND`.** No snapshot, no rebase, no force-push. Set `CLEAN_BEHIND=1` and continue to **Step 10**, which hands the merge to `/wrap`.
    - `1` → genuinely non-clean `BEHIND`. Surface `reasons_not_safe`, then `[ACTION]` — `diff-survival-check.sh snapshot`, rebase onto base, then `diff-survival-check.sh verify` (Step 1 branch table) and force-push **only** on exit 0; wait for a fresh review, then re-run the gate.
    - `2`/`3`/`4` → `[BLOCKED]` — usage error / PR not found or not open / `gh`-network-jq error. Surface the JSON or stderr. Nothing was reported *about this `BEHIND`*, so it is neither clean nor unclean — **never** read a non-`1` failure as a rebase signal, which would buy a rebase on evidence you do not have.

    `churn.advisory` is context, never a gate.
  - **"CI has N failing check-run(s)"** or **"CI has N incomplete check-run(s)"**: fix CI or wait for incomplete runs, then re-run the gate.
- `3` → `[BLOCKED]` — PR not found (closed or merged).
- `2`/`4` → `[BLOCKED]` — script or gh error; surface the message to the user.

---

## Step 10: Report completion

Output a summary:

```
=== /go-on complete ===

Stoppage: <pause | end | token_exhaustion | unplanned> (recorded <record_at>)
Branch: $BRANCH
PR: #$PR_NUM
Reviewer: CR / Greptile
Merge gate: MET / MET (clean BEHIND — cleared by /wrap Step 2.4) / NOT MET
Refill: <still paused — clear with /go-on --resume-refill | cleared via <command> --resume-refill | not paused>
Status: Ready for wrap
```

A delegated lane (`pause` / `end`) reports the companion command's own board instead of this block, plus the `Stoppage:` and `Refill:` lines. Ranks 4 and unclassifiable report only what was found — no board, no status line, no state change.

If the merge gate is met, run `/wrap` immediately — no pre-merge prompt (`CLAUDE.md` "PR MERGE AUTHORIZATION"). Honor an explicit user opt-out ("don't merge" / "wait for my approval") if given in chat.

**A verified clean `BEHIND` counts as met for this hand-off (issue #1564).** `BEHIND` is cleared *by* the merge, so on that path the gate still reports exit `1` with the `BEHIND` entry present — the same loop-exit rule `/wrap` applies to itself (gate exit `1` with `BEHIND` as the sole `missing[]` item; issue #1425). When Step 8's probe returned exit `0`, dispatch `/wrap` on that basis rather than reporting NOT MET. **`/wrap` Step 2.4 is the merge executor** — it runs `admin-merge.sh "$PR_NUM" --auto-plain` itself, with no `AskUserQuestion` (issue #754): the plain shape modifies no branch protection, so it needs no user turn. **Do not run `admin-merge.sh` from `/go-on`** — `--auto-plain` carries a repeat guard, so a call here would consume the one attempt and `/wrap`'s would then refuse with exit `8`, merging nothing. Step 2.4 owns that script's semantics; its exits map as: `0` → merged, relay the `AUTO_PLAIN_MERGED` evidence block; `8` → the shape needs a protection change (or an auto attempt already ran) → **surface `/admin-merge $PR_NUM` as a user choice and never auto-run it**; `1` → the clean state no longer held at merge time (main advanced) → Step 2.4's own rebase fall-through and recovery loop.
