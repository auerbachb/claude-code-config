# Review timing on December 3, 2026

In claude-code-config, CodeAnt reviews on commits with failed CI rose from 18 of 60 to 26 of 28. In still-point they fell from 10 of 12 to 9 of 22. These merged-PR samples show different outcomes across the two public repositories. They cannot isolate the effect of review-on-request. Only six of their 54 measured reviewer responses had a preceding request the reporter could match. [November 11 baseline](review-timing-baseline-2026-11-11.md)

## Comparable samples

The same selector found ten repositories pushed since November 3. The report sampled the last 25 merged PRs per repository by update time with a ten-minute wait. Seven reads succeeded, yielding 150 merged PRs. Three private full-window reads returned HTTP 502. A separate five-PR read succeeded for all eight selected private repositories, covering the smaller-window retry without substituting it for a missing 25-PR result. The mapping for the baseline's private labels is still needed before publishing per-repository private comparisons or identifying the earlier HTTP 504 row. The public nest_commerce repository was outside this month's selection.

| Public repository | Sampled commits | Failed CI / completed CI | November | CI median / p90 |
| --- | ---: | ---: | ---: | ---: |
| claude-code-config | 45 | 36/41 (87.8%) | 21/69 (30.4%) | 19.2 / 35.8 min |
| still-point | 61 | 11/42 (26.2%) | 30/42 (71.4%) | 5.8 / 9.9 min |

The following table uses the reporter's completed-CI denominator for the failed-CI column. Response times start at the first matching request when available, otherwise at the push proxy. A request-only median is shown separately. A dash indicates no matched request or no baseline reviewer row.

| Repo | Reviewer | Reviews on failed CI, Nov → Dec | Within 10 min, Nov → Dec | Dec median, all | Matched requests / timed | Dec median from request |
| --- | --- | --- | --- | ---: | ---: | ---: |
| claude-code-config | CodeAnt | 18/60 → 26/28 | 91.7% → 23/28 (82.1%) | 3.7 min | 1/28 | 0.7 min |
| claude-code-config | CodeRabbit | 5/13 → 1/2 | 80.0% → 2/2 | 2.1 min | 0/2 | — |
| claude-code-config | BugBot | — → 1/1 | — → 1/1 | 3.3 min | 0/1 | — |
| still-point | CodeAnt | 10/12 → 9/22 | 100% → 22/22 | 3.9 min | 5/22 | 4.9 min |
| still-point | CodeRabbit | 8/8 → 0/1 | 100% → 1/1 | 7.6 min | 0/1 | — |
| still-point | BugBot | 0/1 → no reviews | 100% → no reviews | — | 0/0 | — |

**Adoption.** Both public repos have disabled CodeRabbit automatic review in their tracked configuration. This repo's adoption issue remains open. Still-point merged its CodeRabbit configuration and tracks the dashboard switches and live verification separately. Full adoption is unverified for both, and a missing request does not establish that a reviewer started automatically. [Configuration issue](https://github.com/auerbachb/claude-code-config/issues/2258) · [Still-point configuration](https://github.com/auerbachb/still-point/pull/1187) · [Dashboard follow-up](https://github.com/auerbachb/still-point/issues/1186)

**Spot checks.** PR #2760 has an explicit CodeAnt request and an approval. PR #2758 has a CodeAnt approval without a matched explicit request in its sampled window. PR #2747 contains multiple review objects, including two approvals, illustrating why counting all comments as completed reviews would inflate the sample. [PR #2760](https://github.com/auerbachb/claude-code-config/pull/2760) · [PR #2758](https://github.com/auerbachb/claude-code-config/pull/2758) · [PR #2747](https://github.com/auerbachb/claude-code-config/pull/2747)

The samples omit unmerged PRs, force-pushed-away commits and checks beyond the reporter's bounds. A later green rerun does not erase an earlier failed check. CodeRabbit had just three timed responses across the two public repos this time. These counts support a follow-up measurement before drawing a vendor-wide conclusion.
