# Review timing on December 3, 2026

In claude-code-config, CodeAnt reviews on commits with failed CI rose from 18/60 in November to 26/28 in December. In still-point they fell from 10/12 to 9/22. Only six of the 54 timed December responses in those two repositories had an observed matching request. The data show different outcomes across repositories and do not establish whether review-on-request caused either change. [November 11 baseline](review-timing-baseline-2026-11-11.md)

## Selection and recovery

The November selection found eight repositories. On December 3 the same owner-wide selection of repositories pushed in the preceding 30 days (since November 3) found ten. Seven appeared in both selections. All five previously labeled private repositories qualified again. The public nest_commerce repository fell outside the window. Three newly selected private repositories appear only in aggregate to preserve the original A–E labels.

The same `review-ci-report.sh --json --limit 25` classifier uses the last 25 merged PRs by update time, a ten-minute wait, and no merge-date cutoff. Seven original full reads succeeded. Three returned HTTP 502. For recovery, the PR list was fetched separately, restricted to PRs merged by the original sampling cutoff (17:57:36 UTC), and the reporter’s same nested fields and bounds were read in small batches for those PRs. The reporter replay reproduced every successful original repository’s PR count, CI metrics and reviewer metrics, and supplied the three missing full windows. A PR updated between reads could change the ordering for an initially unread repository. Its original response contained no PR list to cross-check. The final sample covers all ten selected repositories and 225 merged PRs. One newly selected repository had no merged PRs. Time windows can overlap between months, particularly in quiet repositories. [Reporter](../scripts/review-ci-report.sh)

November’s private rows were matched by the published commit counts, completed/failed CI and reviewer counts. The sole November full-window HTTP 504 identifies private repo C. Its separate November diagnostic read ten PRs. In December its five-PR retry succeeded (six commits, six CodeAnt reviews, zero completed CI), and its full read succeeded (25 PRs, 28 commits, zero completed CI). A failed-CI share is undefined for both December reads. Only the full window enters the tables.

## CI samples

| Repository | December PRs / commits | Failed / completed CI, November | Failed / completed CI, December | December CI median / p90 (min) |
| --- | ---: | ---: | ---: | ---: |
| claude-code-config | 25 / 45 | 21/69 (30.4%) | 36/41 (87.8%) | 19.2 / 35.8 |
| still-point | 25 / 61 | 30/42 (71.4%) | 11/42 (26.2%) | 5.8 / 9.9 |
| private repo A | 25 / 44 | 33/39 (84.6%) | 12/37 (32.4%) | 5.8 / 24.6 |
| private repo B | 25 / 46 | 1/31 (3.2%) | 1/18 (5.6%) | 7.4 / 34.2 |
| private repo C | 25 / 28 | Unread (504) | No completed CI | — |
| private repo D | 25 / 68 | 13/35 (37.1%) | 13/35 (37.1%) | 14.4 / 41.4 |
| private repo E | 25 / 30 | 0/29 (0.0%) | 0/29 (0.0%) | 0.2 / 0.3 |
| nest_commerce | — | No merged PRs | Outside selection | — |
| Additional private cohort (3) | 50 / 226 | New cohort | 71/96 (74.0%) | 4.3 / 15.5 |

## Reviewer timing

Each pair reads November → December. “Failed CI” uses only reviews on commits with completed CI. “Within wait” and “matched requests” use timed reviews. A timed review uses the earliest matching request after the push proxy, or the push proxy when the request is missing. The final two columns separate the median across all timed responses from the median for request-anchored responses. In November the stored aggregates retained the anchor counts and the combined median, so a request-only median is recoverable when every timed review had a request. “Unrecorded” marks a mixed November sample whose request-only median cannot be recovered.

| Repository | Reviewer | Reviews on failed CI | Within ten minutes | Matched requests / timed | Median, all (min) | Median from request (min) |
| --- | --- | --- | --- | --- | --- | --- |
| claude-code-config | CodeAnt | 18/60 → 26/28 | 55/60 → 23/28 | 12/60 → 1/28 | 4.2 → 3.7 | Unrecorded → 0.7 |
| claude-code-config | CodeRabbit | 5/13 → 1/2 | 12/15 → 2/2 | 0/15 → 0/2 | 4.9 → 2.1 | — → — |
| claude-code-config | BugBot | No reviews → 1/1 | No reviews → 1/1 | No reviews → 0/1 | No reviews → 3.3 | No reviews → — |
| still-point | CodeAnt | 10/12 → 9/22 | 12/12 → 22/22 | 3/12 → 5/22 | 0.5 → 3.9 | Unrecorded → 4.9 |
| still-point | CodeRabbit | 8/8 → 0/1 | 8/8 → 1/1 | 0/8 → 0/1 | 4.5 → 7.6 | — → — |
| still-point | BugBot | 0/1 → No reviews | 1/1 → No reviews | 1/1 → No reviews | 4.4 → No reviews | 4.4 → No reviews |
| private repo A | CodeAnt | 14/14 → 7/21 | 14/14 → 13/21 | 14/14 → 21/21 | 7.1 → 8.8 | 7.1 → 8.8 |
| private repo B | CodeAnt | 1/11 → 1/15 | 17/19 → 17/23 | 0/19 → 1/23 | 4.9 → 4.5 | — → 2.7 |
| private repo B | CodeRabbit | 0/4 → No reviews | 4/6 → No reviews | 0/6 → No reviews | 6.1 → No reviews | — → No reviews |
| private repo B | BugBot | No reviews → 0/1 | No reviews → 1/1 | No reviews → 0/1 | No reviews → 4.7 | No reviews → — |
| private repo C | CodeAnt | Unread → No completed CI | Unread → 27/28 | Unread → 3/28 | Unread → 4.6 | Unread → 1.4 |
| private repo D | CodeAnt | 13/33 → 13/35 | 41/41 → 44/52 | 39/41 → 50/52 | 3.5 → 4.6 | Unrecorded → 4.6 |
| private repo D | CodeRabbit | 1/3 → 1/3 | 7/9 → 7/9 | 0/9 → 0/9 | 7.4 → 7.4 | — → — |
| private repo D | BugBot | 2/6 → 2/6 | 7/7 → 7/7 | 7/7 → 7/7 | 7.3 → 7.3 | 7.3 → 7.3 |
| private repo E | CodeRabbit | 0/1 → 0/1 | 1/1 → 1/1 | 0/1 → 0/1 | 0.4 → 0.4 | — → — |
| private repo E | Greptile | 0/3 → 0/3 | 3/3 → 3/3 | 2/3 → 2/3 | 5.0 → 5.0 | Unrecorded → 5.2 |
| Additional private cohort (3) | CodeAnt | New → 65/83 | New → 98/100 | New → 21/100 | New → 0.7 | New → 2.5 |
| Additional private cohort (3) | CodeRabbit | New → 18/29 | New → 27/35 | New → 1/35 | New → 5.9 | New → 0.1 |
| Additional private cohort (3) | BugBot | New → No completed CI | New → 9/10 | New → 10/10 | New → 7.1 | New → 7.1 |

“No reviews” means the read succeeded and found none for that reviewer. “Unread” denotes the November 504. “New” denotes the three repositories outside the November selection. Rows with no reviews in either month are omitted. Small denominators limit interpretation. The November classifier had been updated for the final claude-code-config read only, so the other November rows also carry the classification caveat in the baseline.

## Adoption at the measurement date

The table distinguishes the versioned CodeRabbit switch at the sampling cutoff from evidence that the repository completed its entire review-on-request rollout. The reporter observes requests and reviews, while dashboard configuration requires separate evidence.

| Repository | Evidence at the cutoff | Full rollout |
| --- | --- | --- |
| claude-code-config | CodeRabbit automatic review disabled. The adoption tracker remains open. | Unverified |
| still-point | CodeRabbit automatic review disabled. The configuration PR merged. Dashboard switches and live verification have their own follow-up. | Unverified |
| private repo A | CodeRabbit automatic review disabled. Adoption tracker open. | Unverified |
| private repo B | CodeRabbit automatic review disabled. Adoption tracker closed. | Configuration adopted. Full dashboard and live verification unconfirmed. |
| private repo C | CodeRabbit automatic review disabled. Adoption tracker open. | Unverified |
| private repo D | CodeRabbit automatic review enabled. | Not fully adopted |
| private repo E | CodeRabbit automatic review disabled. A complete rollout could not be verified. | Unverified |
| Additional private cohort (3) | Two had CodeRabbit automatic review enabled. The third had no tracked CodeRabbit configuration at the sampled revision. | Two had not fully adopted. One unverified. |
| nest_commerce | Outside the December sample. Its adoption tracker remained open. | Outside measurement scope |

Public adoption evidence is available in the [configuration tracker](https://github.com/auerbachb/claude-code-config/issues/2258), [still-point configuration PR](https://github.com/auerbachb/still-point/pull/1187) and [still-point dashboard follow-up](https://github.com/auerbachb/still-point/issues/1186).

## Spot checks and limits

PR #2760 has an explicit CodeAnt request and an approval. PR #2758 has a CodeAnt approval without a matched explicit request in its sampled window. PR #2747 contains multiple review objects, including two approvals, illustrating why counting all comments as completed reviews would inflate the sample. [PR #2760](https://github.com/auerbachb/claude-code-config/pull/2760) · [PR #2758](https://github.com/auerbachb/claude-code-config/pull/2758) · [PR #2747](https://github.com/auerbachb/claude-code-config/pull/2747)

The samples omit unmerged PRs, force-pushed-away commits and checks beyond the reporter’s bounds. A later green rerun does not erase an earlier failed check. The samples measure review timing and CI outcomes. They contain no billing evidence.
