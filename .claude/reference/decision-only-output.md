# Decision-only human output

Canonical human-facing output policy (Issue #1873). CLAUDE.md gives this policy precedence over older rule/skill/reference prose and embedded echo/report examples. A required host progress update still follows the host's instructions. This policy governs presentation, never authorization, safety gates, or machine interfaces.

## Notification decisions

| Situation | Human-facing default | Required record/action |
|---|---|---|
| Routine progress, successful check, launch or dispatch | Silent | Update existing issue/PR/session records and continue |
| Unchanged monitoring, first/resume tick, backoff | Silent | Persist tick, digest, watermarks, cadence; retain script-side filtering |
| Round dispatch, and each `TABLE FLOOR:` line from the armed floor watch (last full board over an hour old while work runs) | Full "Running now" table, running and queued rows together, once per dispatch and once per floor line | `table-freshness.sh --note-rendered` after every render; watch, wake-up check and re-arm per `time-estimates.md` §"Table freshness" |
| Board below limit after a refill evaluation | One line when occupied slots or reason counts change, including a verified `refill_missed` fault | Persist every census and keep unchanged notices and full boards quiet |
| Ordinary recoverable failure | Silent during authorized recovery | Preserve full failure capture and nonzero exit; repair/retry within existing bounds |
| Owner-only blocker, ambiguity, safety event, exhausted recovery or genuine stall | Immediate concise notice | State action, practical options/consequence, evidence; persist stop and resume state |
| Explicit status, summary, board or verbose request | Answer the requested scope | Render from existing records; tables are available on request |
| `/pm` standing status request | Report a changed active board every 30 minutes by default and immediately on a terminal outcome | Set `report_every_min: 0` to opt out or a positive value to change cadence. Use the existing PM turn, canonical board and exact report receipt |
| Completion of a user `/pm` invocation | One step receipt, after the immediate tick on a day arming invocation | Render recorded outcomes and flag missing ones. Internal ticks and probes stay silent. |
| Terminal completion | Minimal outcome; useful artifact link only | Preserve full verification in PR/issue/logs; emit clean merge line once |
| Idle thread after a verified merge, outside `/pm` and `/subagent` | One close-hint line after `merged PR #N`, once | `thread-boundary.sh close-hint`; never blocks and never repeats |
| Unrelated issue after that merge, outside `/pm` and `/subagent` | One fresh-thread advisory, then continue the work | `thread-boundary.sh advise`; orchestration threads print nothing |
| Operator away (`presence.sh is-away`; Issue #2594) | Nothing, every row above included: no chat text | Append each would-be message to `away-log.sh`; `/back` reads it. Records, gates and the question queue are unchanged (`away-log.md`) |

A stopped pipeline must never disappear: when recovery ends, surface why and how it can resume even if the owner cannot fix the underlying service. Do not repeat an unchanged notice every tick. A materially changed blocker, failed notification, or a new required decision may notify again. Never silence a safety event merely because recovery is possible.

Use one or two concise sentences for an ask: “Choose A (effect) or B (effect) so work can resume. Evidence: [PR/issue/log].” Include time only when it affects that choice, such as a real deadline or reset time. No timestamp prefixes for ceremony. Scheduled PM reports cover the invoking repository. Ordinary recap tables, file-write counters, refill announcements, and skill banners remain silent. A `TABLE FLOOR:` line is the exception: it means render the full table now, the same rule `/subagent` Step 8 and `time-estimates.md` apply. Explicit requests for status remain immediate. When `/pm` or `/pm day` dispatches a round, the full "Running now" table is shown once, running and queued rows together. While at least one pipeline is running or queued, the same full table is shown again at least once an hour even when nothing changed; recording any render, including `/board`, restarts the hour. Idle threads stay quiet, with no always-on pulse.

## Multi-item chat replies

When several items merit a reply, lead with those needing the operator. Give each a single headline containing the conclusion, one grounding fact and any useful link, issue number or path. Keep a decision, failure, risk or uncertainty visible with one extra line for the next step or unknown. Put `(unverified)` next to the specific unconfirmed claim. There is no word cap: keep the caveat even when it makes a line longer. When the operator quotes one headline and asks for detail, expand that item alone.

The operator reported reading only the bold lead on five of seven items. Supporting prose stays available on demand. An explicit request for detail, a required board, a safety notice or an away window still follows the notification table above. Keep issue bodies, PR comments, handoffs and machine records complete.

### Worked example from Issue #2756

The seven items below paraphrase the actual December 3 sales-kit oversight reply that prompted [Issue #2756](https://github.com/auerbachb/claude-code-config/issues/2756). Customer identities, message text and locations are omitted. The example reports what was known at the time.

**Before (original order, abridged)**

1. **The five emails went out.** They went at noon Eastern, which was 9 a.m. Pacific for those recipients. That brought the day's first emails to 25.
2. **The day-three follow-up was on schedule for the recipient checked.** Its time followed the first email, sent Monday at 12:48 p.m. Eastern. Only one of the 19 due was checked. The agent planned to verify the batch after 1 p.m.
3. **The CLI works again.** Its launcher uses compiled output from the main checkout. A rebuild restored the missing output. The cause of its disappearance was unknown. The operator could request a separate installation.
4. **A bounce stopped follow-ups.** The full mailbox raised a notice. There was no automatic retry. The operator needed to choose between text and a different email address.
5. **An email rejection was classified as an opt-out.** The pursuit was marked stop requested. Suppression awaited confirmation even though the operator's rule called for an automatic opt-out.
6. **Text replies were handled.** They had been answered, opted out or passed to a representative. Three calls remained with representatives.
7. **The sole email reply was the same rejection.** It required no reply. Its outstanding suppression was already covered in item 5.

**After (same snapshot, action items first)**

1. The bounced mailbox has no automatic retry.<br>
   Choose text or a different email address for follow-up.
2. One clear email opt-out still awaits suppression.<br>
   Confirm suppression; the standing rule called for this to happen automatically.
3. Only 1 of 19 day-three follow-ups was checked, due at 12:48 p.m. Eastern.<br>
   Batch delivery (unverified); the agent will check after 1 p.m.
4. Rebuilding the missing compiled output restored the CLI.<br>
   Deletion cause (unverified); a separate installation is available to request.
5. All 25 first emails went out, including the final five at 9 a.m. Pacific.
6. Text replies are handled; three calls remain with representatives.
7. The sole email reply was the opt-out above; no reply is due.

## Worked work summary from December 3, 2026

The sales-kit operator asked what had improved that day. These excerpts paraphrase the original recap and its plain-language follow-up, with customer identities omitted. Apply **Work summaries** in CLAUDE.md to this kind of answer.

**Before**

> 31 PRs merged. Campaign vs sales rules: #4909, #4904. Monday drip recovery: #4914, #4916, #4923, #4925. Telegram and reports: #4863, #4911, #4876. CI and runners: #4892 and six smaller fixes. The Friday call stack is still open.

**After**

> **Sending.** The campaign’s daily limit no longer holds up a reply you independently approve. You can preview follow-ups that a wording change has cancelled. All 19 delayed Monday emails were redrafted and sent after you approved them.
>
> **Replies and alerts.** A Telegram approval card now shows the incoming text above the proposed reply, so you can decide without looking it up. You get an alert when a campaign email fails before reaching the mail provider and still needs a new draft.
>
> **Groundwork.** The larger automated tests now run across multiple machines. That changes how we check releases without changing how you send messages.
>
> **Still pending.** There’s no daily comparison of planned and sent messages yet. You still can’t test an automated return call in the app.

## Evidence and recovery

This policy does not alter stdout/stderr schemas, parser-required EXIT_REPORT/FIXPR footers, exit codes, CI artifacts, merge-gate missing sets, AC checkboxes, review findings, claim ownership, or monitor lifecycle. Machine reports remain complete between agents; only their redundant human-facing rendering is suppressed. Never redirect a failed gate to success or drop raw diagnostics to achieve silence.

Use existing structured results first: `ok`, `failed_tests`, `relevant_error`, `log_path`, gate missing sets, HEAD, and state paths. Keep full CI/review output in raw logs and structured AC/safety/resume records. A missing/unreadable/corrupt record is unknown, never success; refetch or stop under the existing gate contract. Preserve evidence paths across handoff; if an ephemeral path expires, refetch the named CI job/review or rerun the bounded check and record its new path. Do not claim an expired log is recoverable.

Read a cached PR bundle with a bounded `jq` projection for the immediate decision (HEAD, gate verdict, counts, IDs, URLs). Select finding bodies by specific ID/path only when fixing or replying. Do not `cat` an entire bundle or raw log merely to report success or discover a status already in JSON. On failure, use `relevant_error` then a targeted line range in `log_path`; expand when diagnosis requires it. Full logs remain available without entering every model context. Failure stderr retained by existing wrappers is machine evidence, not mandatory chat narration.

## Monitoring boundary and caller audit

Issue #1878 owns avoiding unchanged-tick model invocation. Keep its script-side digest/filter path and scheduling intact; do not add a summarizer model to decide to say nothing. Silencing text alone claims no inference or token savings.

- `/wrap`: persist the complete current-run recovery audit and last gate JSON in `.prs["<PR>"].wrap_sweep.recovery_audit` after each action, before continuing or exiting; failed writes stop recovery. Retain `pr-state.sh` bundle caching, gate JSON and per-iteration missing sets. Read selected fields before specific findings; preserve all post-merge sweep/AC state.
- `/fixpr`: save the latest snapshot in handoff `.fixpr_wait` before classification (HEAD, baseline, bundle path, observation time and complete wait verdict); a failed write cannot return clean. Retain bounded wait-state fields (`bots_pending`, `ci_pending`, `ci_failing`, `new_findings`, `head_moved`) and parser footers. Wait-loop diagnostic echoes go to evidence, not routine chat.
- `/babysit-pr`: retain fetch error handling (skip classification on empty state), gate exit codes, digest/cadence persistence, dispatch locks and exact teardown. T7 is an optional status rendering, not a per-tick notification.
- `/pr-monitor-and-manage`: persist `.pmm.watch_posture` (status, hold reason, launch/finish flags and observation time) before dispatch; clear ticks overwrite previous holds, and failed writes stop the tick. Compute/persist state and row digests even with no table; retain complete dispatch inputs. Status tables/reviewer engagement matrices render only on explicit request; owner asks need only relevant rows.
- `/pm` and `/subagent`: retain launch/queue/claim and handoff records. Keep explicit `/board` access. The scheduled PM report gate uses existing turns and never starts a model or watch for routine board freshness. Do not stamp a board render that did not occur.

No new proxy, universal interception, or optional compression tooling is introduced. Existing compact-result and PR-state contracts remain the foundation.


Runtime integration (Issue #1977): the silence detector, parent ceiling, PostCompact recovery and PMM Step5e apply this policy. The ceiling independently observes Agent artifacts; parent heartbeat freshness cannot hide unchanged child evidence. Investigate suspect/unknown notices; preserve ownership, generation, acknowledgment and watch lifecycle. Coverage and limitations: `bgwork-ceiling.md` §Child progress and coverage. Instruction-contract tests verify the emitted policy cases; they do not claim the hooks classify user intent or recovery state themselves.
