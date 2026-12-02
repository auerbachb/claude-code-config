# Agent issue-claims block hotspot decision

Issue #2575. Subject: `.claude/reference/agent-issue-claims-block.md`. Verdict: **KEEP** one self-contained block.

## Decision

KEEP the block as the single text `repo-bootstrap.sh --apply` copies into `AGENTS.md`. The four authoring seams in the filing (batch, PR marker, worktree holder, bootstrap provision) each propagated one shared contract. Splitting the block would make downstream repos install a fragment and miss the rest.

The contract corrections below are separate from this verdict. They change wording so the installed text matches `issue-claim.sh`. They do not split, generate, or pointer-ize the block.

## Evidence

Window start: 2026-11-05, the date in the filing. Scan: `churn-hotspots.sh --source git --ref origin/main --since 2026-11-05 --top 0 --json`, ref `3ee857b27290205c1d643ecd8207eb1d06244570` (origin/main before this change). `truncated` is false. `existing_lookup_failed` is false.

The filing listed four merged PRs. The snapshot counts five touches and score 5. PR #2311 created the file inside the window and is excluded as a creation touch, not a sweep. Recorded conflict rounds: 0. That figure is what the detector stored. A zero there can under-report a conflict that was never written to session state.

| Merged PR | Contribution |
|---|---|
| [PR #2319](https://github.com/auerbachb/claude-code-config/pull/2319) | Batch claim and release guidance (Issue #2286). |
| [PR #2340](https://github.com/auerbachb/claude-code-config/pull/2340) | Hashed `claim-holder` line for a PR opened on someone else's claim (Issue #2288). |
| [PR #2492](https://github.com/auerbachb/claude-code-config/pull/2492) | Worktree holder: claim before the worktree, and do not copy a holder off GitHub (Issue #2366). |
| [PR #2516](https://github.com/auerbachb/claude-code-config/pull/2516) | Bootstrap provisions the helpers; viewerless check; fence fixes (Issue #2412). |
| [PR #2621](https://github.com/auerbachb/claude-code-config/pull/2621) | A closed issue with no claim is `unknown`, not free to start. Landed after the filing. |

## Why keep it together

Every counted PR edited this file and the marked region of `AGENTS.md` together. The block is the contract a repo that does not carry the helper scripts still has to follow: check, claim, renew, release, the plain `gh` recipe, and the PR holder line. `issue-claim.md` is the on-demand mechanism note. It is not installed anywhere. A pointer from the block to that note would drop the recipe from every bootstrapped `AGENTS.md`.

Rejected:

- Split into fragments and generate one checked-in block. The generator would be a second writer of a text whose only job is to be copied whole.
- Compose the fragments inside `repo-bootstrap.sh` at install time. Install would then know claim rules.
- Replace sections with pointers. Downstream agents would not see the recipe unless they opened this repo.

## Contract corrections

These are not the structural verdict. The helper already behaved this way; the block described it wrong.

- `--check` prints `unclaimed`, not `free`. `claimed` stops (exit 1). `unknown` stops and fails closed (exit 3 or 4). The default stdout is one verdict word. `.holder` is on `--json` only.
- The plain `gh` fallback elects the newest live claim. Equal timestamps break to the higher comment id, matching `sort_by(.created_at, .id) | last` in `issue-claim.sh`. The old text said an earlier claim wins and a lower id breaks the tie. Acquisition now matches the renewal sentence, which already stops for a newer foreign claim. GitHub has no atomic election: the writer re-reads, and `issue-claim.sh --check` is authoritative when the helper exists.
- Four hours stays the default expiry. `CLAIM_STALE_HOURS` overrides it.
- Without `issue-claim-batch.sh`, a single-issue release confirms `mine` with `--check --json`, then passes `--expect-claim-id`. A bare `--release` is account-scoped, not holder-scoped. That is the same rule as `issue-claim.md`.

The marker shape `<!-- claude-claim: ... -->`, the `<!-- claim-holder: h-<12 hex> -->` line, and the `**Check** before` sentence are unchanged. `repo-bootstrap.sh`, the claim helpers, hooks, and workflows are unchanged.

## Baseline

The snapshot above was accepted: the file is in the hotspot rows, conflict rounds are 0, and neither truncated nor lookup-failed. `.claude/reference/churn-hotspot-baselines.json` records score 5 and PR count 5 as of 2026-12-02. No catalog exemption and no policy exemption were added. Nothing in the lint requires these edits to keep happening.

## Follow-up

Issue #2691 tracks a source-level prediction in `issue-claim-batch.sh`: an indexed issue whose state read is `err` is delegated to the single helper, while the reference says a failed existence read is `unknown`. It also lists mock gaps. Those were not reproduced here, and the batch helper was not edited.

## Reconsideration

Revisit a split only if two installed readers need different text from this block, or if a later snapshot records a conflict round on this file. Keep one installed copy of the marker, the election rule, and the release pin if that happens.
