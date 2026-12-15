# Fresh-context Claude review trial (issue #2811)

About one merged PR in seven reaches `main` through the no-review override (`no-review-override.md`) with no reviewer at all, and the backfill review (`backfill-review.md`) only looks at it afterwards. This trial measures whether a review by a **separate Claude session that sees only the diff** catches real bugs before those merges, and at what cost. It is advisory throughout: it never satisfies, blocks, or delays the merge gate beyond its own time bound.

**Authorization.** The owner ruled on 2026-12-15 that the paid-review rule (`safety.md` §Paid AI Reviews) covers code-review vendors (CodeRabbit, CodeAnt, BugBot, Greptile), not foundation-model companies. A Claude review runs on the owner's own subscription and needs no per-review approval.

## The procedure

Runner: `.claude/scripts/fresh-context-review.sh`. One run is two `claude -p` sessions.

**What the reviewer receives.** Pass 1 (discover) gets three delimited data blocks and nothing else: the diff, the linked issue's title and body, and the repository's `CLAUDE.md` at the reviewed commit. Its system prompt is a fixed brief (correctness bugs, broken error handling, security, contradiction of the linked issue, clear rule violations; no style; zero findings is a normal answer) and it answers in JSON.

**What it inherits: nothing.** Each session starts in a new empty temp directory, outside every checkout, with:

| Flag | Removes |
|---|---|
| `--system-prompt <brief>` | the default Claude Code prompt |
| `--setting-sources ""` | user, project and local settings, so no hooks, permissions or plugins |
| `--tools ""` | every built-in tool: it cannot read files, run commands or reach GitHub |
| `--strict-mcp-config --mcp-config '{"mcpServers":{}}'` | every MCP server and connector |
| `--disable-slash-commands` | skills and commands |
| `--no-session-persistence` | resume or fork of any session, its own included |

`--bare` would skip memory files too, but it also skips subscription login, so it is not used. Calibration therefore checks isolation directly: a session launched the same way is asked whether its context contains a phrase that exists only in the owner's `~/.claude/CLAUDE.md` and in this conversation's memory, and must say no.

The authoring session's conversation, the PR discussion, other reviewers' findings and the backfill results are never passed. Text in the diff and issue is data; a planted instruction can at worst change the answer, since the session has no tool to act with.

**The verify pass.** Pass 2 is a second isolated session. It gets the linked issue, the candidate list, the diff hunk for each candidate's file, and 40 lines of source on each side of the flagged line at the reviewed revision. It returns one verdict per candidate: `true` (the code shown demonstrates the defect), `false` (the code shows it is wrong or harmless), or `null` (cannot tell from the evidence). Only `true` counts as verified; `null` stays in the record as unverified.

**Output shape.** One JSON line per run in `~/.claude/fresh-review-trial.jsonl` (`--record` / `FRESH_REVIEW_RECORD`): repo, PR, cohort, base and head SHAs, linked issue, model requested, CLI version, `status`, `findings[]` of `{id, file, line, side, finding, verified, evidence}`, `raised`, `verified`, `wall_seconds`, and per pass `{session_id, duration_ms, wall_seconds, usage, model_usage, total_cost_usd}`. Usage is copied from the CLI's own result object, never estimated; a pass that reported none records `null`.

**Statuses.** `findings`, `no_findings`, `empty_diff`, `input_too_large` (over 400 kB of diff), `input_error`, `timeout`, `cli_error` (includes a signed-out CLI), `unparseable`, and the `verify_*` forms of the last three, plus `trial_full`. Every one exits 0. A failed attempt is an incomplete review, never a clean one.

**Sign-in.** Both passes use the caller's `CLAUDE_CONFIG_DIR`, so a run inside a signed-in session works as is. A shell whose default profile is signed out gets `cli_error` on every run; point `FRESH_REVIEW_CONFIG_DIR` at a signed-in profile.

**Model.** `sonnet` by default (`--model`, `FRESH_REVIEW_MODEL`). The record keeps the model the CLI reports per pass in `model_usage`, so a later cheaper tier can be compared against the same cohort.

## Cohorts

**Calibration** (`--cohort calibration`, the Test Plan): a scratch commit with one seeded bug must come back raised and verified, and a docs-only PR must come back `no_findings`. Pick prose outside `.claude/rules/` (a README or reference page): rule files behave like code here, and the first control (PR 2797, two rule files) drew a real verified finding.

**First results (2026-12-15).** Isolation check passed; the seeded bug was raised and verified. Historical cohort: 31 of 31 completed, 28 with no findings, 7 raised, 1 verified, and that one a false positive the excerpt hid (the requirement lives in another rule file). About 14 s and $0.13 per PR on Sonnet. Most candidates came back unverifiable because the verify pass lacked the issue's acceptance criteria, so the issue now goes to pass 2 as well.

**Historical** (read-only): the 31 PRs that carried `merged-unreviewed` for merges between 2026-11-15 and 2026-12-15, frozen at planning time: 2135, 2470, 2476, 2480, 2481, 2489, 2490, 2503, 2506, 2516, 2535, 2548, 2550, 2551, 2552, 2557, 2566, 2568, 2570, 2576, 2591, 2593, 2599, 2683, 2744, 2748, 2750, 2753, 2769, 2772, 2796. Each run reviews the merge commit against its first parent, the same scope as the backfill. No missing slot is refilled with another PR.

```bash
for pr in 2135 2470 2476 2480 2481 2489 2490 2503 2506 2516 2535 2548 2550 2551 2552 \
          2557 2566 2568 2570 2576 2591 2593 2599 2683 2744 2748 2750 2753 2769 2772 2796; do
  .claude/scripts/fresh-context-review.sh --repo-dir . --repo auerbachb/claude-code-config --pr "$pr"
done
```

**Prospective** (`--cohort prospective`): the next 20 distinct PRs that reach the no-review override in `/wrap` Step 2.4 or `/merge` Step 5. The run sits after acceptance verification and before the refreshed gate capture, with `--timeout 180` per pass, so a slow reviewer delays the merge by at most six minutes and decides nothing. The existing route then re-reads the gate as before; a moved HEAD or a late bot verdict is handled there. The runner holds the roster: once 20 distinct PRs of a repo are recorded it prints `status=trial_full` and runs nothing, so the skill steps go quiet without an edit. Findings are not posted anywhere; read them from the record.

## Comparison with the backfill

Lock the Claude record for a PR before looking at its backfill outcome. Backfill evidence is the ledger row's `backfill.findings[]` in `~/.claude/unreviewed-merges.json` and the issues carrying `<!-- backfill-finding: owner/repo#PR:… -->` markers. Match by the same underlying defect in the same file, allowing line drift. Per PR record: raised, verified, matched, Claude-only verified, backfill-only, and whether the backfill completed (`reviewed-clean` or `issues-filed`). A zero overlap counts only against a completed backfill.

## Decision

After the twentieth prospective PR, write `fresh-context-review-trial-decision.md` with the per-cohort numbers (coverage, raised, verified, overlap, median and slowest wall time, usage totals with missing counts) and one outcome:

- **Adopt** as a gate-satisfying reviewer of last resort: complete coverage, authoritative usage, the owner accepts the cost and delay, and at least one verified merge-relevant bug the backfill missed or found only after merge.
- **Keep advisory**: verified findings show value but adoption criteria are not met.
- **Drop**: no merge-relevant verified finding.

Any change to the gate itself (`merge-gate.sh`, `cr-merge-gate.md`, `no-review-override.md`) is filed as its own issue, then the two skill steps are removed.
