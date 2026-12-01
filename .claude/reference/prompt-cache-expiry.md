# Prompt-cache expiry for this setup

Issue #2608, corrected by Issue #2665. Display and ordering only: nothing here gates or delays a launch.

## What expires, and how it was confirmed

Confirmed on 2026-12-01 from Claude Code's prompt-caching page, [How Claude Code uses prompt caching](https://code.claude.com/docs/en/prompt-caching), section "Which TTL each request gets". That page is the confirmation. It also says a live check is `claude -p "hello" --output-format json` and then `usage.cache_creation`: one-hour writes are `ephemeral_1h_input_tokens`, five-minute writes are `ephemeral_5m_input_tokens`. This note does not include such a reading from this machine.

Claude Code picks the TTL per request. Unless a setting overrides it, the defaults are:

| Request | Claude subscription, inside the plan | Usage credits, an API key, or another provider |
| --- | --- | --- |
| Main conversation | One hour | Five minutes |
| Everything else (subagents, workflows, compaction, and the rest) | Five minutes, except a few server-controlled helpers that get an hour | Five minutes |

A cache hit re-reads history at about a tenth of the input price. The transcript stores the input side as three counts, and each has its own price:

- `input_tokens` is uncached input, billed at the base input rate.
- `cache_read_input_tokens` is a cache hit, billed at the discounted cache-read rate.
- `cache_creation_input_tokens` is a cache write, billed at a separate write rate for that write's TTL.

A miss that rebuilds cached history, including the first turn after a move onto another account, can land in `cache_creation_input_tokens` rather than in `input_tokens`. Calling that miss a full-price re-read understates it: the write rate is its own price, above the base input rate. This note does not add a numeric multiplier.

The five-minute expiry applies to subagent requests, and to the main conversation once the account is drawing usage credits. Quota reserve stops autonomous work as the weekly cap is approached, which is when usage credits would start. The "~5 minutes" line in `scheduling-failure-modes.md` Pattern 2 is that five-minute bucket, not the in-plan main conversation. An earlier checklist assumed five minutes for every gap; that is the figure this note replaces for in-plan main-conversation turns.

## Which ticks wake the model

A shell poll is not a model turn. Expiry follows the gap between model requests. `monitor-quiet-tick.sh` exits 10 on an unchanged tick, and the Monitor loop prints nothing, so no model turn runs and the main-conversation cache is not kept warm.

`/babysit-pr` wakes the model on a changed digest, a review deadline, a fail-open helper or contract failure, and at the widen, stable-frozen, and `--max-iter` thresholds. An unchanged exit 10 does not.

`/pm day` uses the same helper. An unchanged tick stays in the shell. The widen and stable-frozen thresholds wake the model.

`/pr-monitor-and-manage` can collect, advance its streak, and widen the shell cadence without a model turn. A quiet poll is not a main-conversation request. A lifecycle wake — a change, a deadline, or the stable-frozen pause — is.

## Cadence policy compared with that expiry

The stable-state widen is `max(15 minutes, 3 × base)` (`scheduling-reliability.md`). That figure is the shell sleep. It keeps a cache warm only on the ticks that also wake the model.

| Widened shell interval | Policy |
| --- | --- |
| 50 minutes or less, including a 5-minute base widened to 15 | Left as computed. Inside the one-hour in-plan window. A 15-minute widen has 45 minutes of slack against that hour. |
| 51–59 minutes. Bases 17, 18, and 19 widen to 51, 54, and 57 | Left as computed. Still inside the hour. Pulling these back to 45 would poll more often with no cache benefit. |
| 60–75 minutes. Bases 20–25 produce this band | Pulled back to 45 minutes. At or past the hour, while the gap is still about an hour. 45 stays inside the hour with 15 minutes of slack and stays slower than those bases. The pull-back is in `polling-backoff-warn.sh` and in the `/babysit-pr`, `/pm day`, and `/pr-monitor-and-manage` cadence arithmetic. |
| 76 minutes or more | Left in place. An owner-chosen sparse poll: three times a base of 26 minutes or more. `/pm day` allows a base up to 60 minutes, which widens to 180. Pulling that back to 45 would ignore the cadence the owner set. Against the five-minute bucket the gap is long enough that the fewer checks are the point of the backoff. |

A 15-minute widen is past the five-minute bucket. It is not pulled under five minutes, because that would restore the flood the backoff exists to stop. Model turns, when they happen, are main-conversation turns whose in-plan expiry is an hour. The widen is not stretched out to make a cold five-minute read cheaper than staying warm, because that cold read is not the price while the account is inside the plan.

## What the reports show

The orchestrator cost report prints, per turn class, the cheap-read share: cache-read tokens divided by cache-read plus uncached input tokens. The floor is 50%. The share is labelled `known`, and a class under the floor is flagged, only when both of those fields were measured on every message in the class. When either field is missing from some messages, the same ratio is a `known_subtotal` and is not flagged. A missing side, or a zero denominator, is unknown and is not flagged. A missing worker log does not by itself make a fully observed class partial. The share gates nothing.

The reserve crossing notice and the `/go-on --resume-options` list name each stopped thread's approximate context size and put small or just-compacted threads first. The size is the last complete main-thread assistant usage in the transcript tail (uncached input plus cache read plus cache write). A newer main-thread assistant usage with a missing or invalid field makes the size unknown. A sidechain or non-assistant record does not. A compact boundary after the last measured usage means the live context is the summary, which the tail has not measured, so the thread is marked just compacted and sorts with the small ones. The notice describes that context as something a move may need to rebuild. It does not price the rebuild at the base input rate, because a rebuild can be a cache write. Message text is not copied into the list or the notice. A missing size sorts last and is not priced. An unavailable park lookup or an unreadable checkpoint record makes an empty roster unknown, and a roster that still has visible threads incomplete, instead of claiming that nothing is stopped. None of these figures delay a launch or a resume.
