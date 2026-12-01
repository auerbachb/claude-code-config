# Prompt-cache expiry for this setup

Issue #2608. Display and ordering only: nothing here gates or delays a launch.

## What expires, and how it was confirmed

Confirmed on 2026-12-01 from Claude Code's prompt-caching page, [How Claude Code uses prompt caching](https://code.claude.com/docs/en/prompt-caching), section "Which TTL each request gets". That page is the confirmation. It also says a live check is `claude -p "hello" --output-format json` and then `usage.cache_creation`: one-hour writes are `ephemeral_1h_input_tokens`, five-minute writes are `ephemeral_5m_input_tokens`. This note does not include such a reading from this machine.

Claude Code picks the TTL per request. Unless a setting overrides it, the defaults are:

| Request | Claude subscription, inside the plan | Usage credits, an API key, or another provider |
| --- | --- | --- |
| Main conversation | One hour | Five minutes |
| Everything else (subagents, workflows, compaction, and the rest) | Five minutes, except a few server-controlled helpers that get an hour | Five minutes |

A cache hit re-reads history at about a tenth of the input price. A miss, including the first turn after a move to another account, re-reads it at full price. The two prices are already stored separately as cache-read tokens and uncached input tokens.

The monitors in this repo (`/babysit-pr`, `/pm day`, `/pr-monitor-and-manage`) wake the main conversation. While the account is inside its plan, the expiry that applies to those gaps is one hour. The five-minute expiry applies to subagent requests, and to the main conversation once the account is drawing usage credits. Quota reserve stops autonomous work as the weekly cap is approached, which is when usage credits would start. The "~5 minutes" line in `scheduling-failure-modes.md` Pattern 2 is that five-minute bucket, not the in-plan main conversation. An earlier checklist assumed five minutes for every gap; that is the figure this note replaces for in-plan monitors.

## Stable-state gaps compared with that expiry

The stable-state widen is `max(15 minutes, 3 × base)` (`scheduling-reliability.md`).

| Interval | Against the one-hour expiry | Decision |
| --- | --- | --- |
| Default base, 5 minutes, and any base or widen of 50 minutes or less | Comfortably inside. A 15-minute widen, which is what a 5-minute base becomes, has 45 minutes of slack. | Not moved. |
| A widened result of 51–75 minutes | Just past the hour: the cache has expired, or the tick races it, and the gap is still about an hour, so every quiet check pays full price. The bases that produce this band are 17–25 minutes. | Pulled back to 45 minutes. That stays inside the hour with 15 minutes of slack, and it stays slower than those bases. The pull-back is in `polling-backoff-warn.sh` and in the `/babysit-pr`, `/pm day`, and `/pr-monitor-and-manage` cadence arithmetic. |
| A widened result of 76 minutes or more | Past the hour, so the read is full price. | Left in place. It is an owner-chosen sparse poll: three times a base of 26 minutes or more. `/pm day` allows a base up to 60 minutes, which widens to 180. Pulling that back to 45 would ignore the cadence the owner set. Against the five-minute bucket the gap is long enough that the fewer checks are the point of the backoff. |

A 15-minute widen is past the five-minute bucket. It is not pulled under five minutes, because that would restore the flood the backoff exists to stop, and these polls are main-conversation turns whose in-plan expiry is an hour. It is not stretched out to make a cold five-minute read cheaper than staying warm, because that cold read is not the price while the account is inside the plan.

## What the reports show

The orchestrator cost report prints, per turn class, the cheap-read share: cache-read tokens divided by cache-read plus uncached input tokens. The floor is 50%, and the report prints the floor next to the share. A class under the floor is flagged. A side that was not measured is unknown and is not flagged. The share gates nothing.

The reserve crossing notice and the `/go-on --resume-options` list name each stopped thread's approximate context size and put small or just-compacted threads first. The size is the last assistant usage in the transcript tail (uncached input plus cache read plus cache write). A compact boundary after that usage means the live context is the summary, which the tail has not measured, so the thread is marked just compacted and sorts with the small ones. The notice states the re-read as that many tokens at full price. Message text is not copied into the list or the notice. A missing size sorts last and is not priced. None of these figures delay a launch or a resume.
