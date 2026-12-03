# Code-Owner Bot Approvals (CODEOWNERS)

Full detail extracted from `.claude/rules/cr-merge-gate.md` (the rule file keeps a summary + pointer to here). Loaded on demand, not every turn.

Some repos list CR (`@coderabbitai`) or Greptile (`@greptile-apps`) in `CODEOWNERS`. When branch protection has `require_code_owner_reviews`, that bot's `APPROVED` review on the current HEAD SHA satisfies the code-owner approval requirement. Do not ask the PR author to self-approve; the bot approval is the terminal unblock when fresh.

Because `CODEOWNERS` varies by repo, this is a runtime check. `.claude/scripts/merge-gate.sh` reads `CODEOWNERS`, `.github/CODEOWNERS`, or `docs/CODEOWNERS`; when CR, Greptile, or **CodeAnt** (`@codeant-ai`) is a code owner it also requires GitHub `reviewDecision == "APPROVED"` on the current PR head. If branch protection is `BLOCKED` after a push, check `.code_owner_bots` and the approval SHA. When a listed bot can clear a stale or dismissed approval, request only that bot and wait for a fresh approval on HEAD. Escalate an actual human change request to the reviewer.

- For CodeRabbit use `@coderabbitai full review` within its hourly budget. For CodeAnt use `@codeant-ai review`. In a tier-aware repo, check `review-triggers-allowed.sh <PR>`, claim the allowed trigger before posting, and release it on a failed post. Defer when the helper says to wait. If the required code owner is excluded, report the blocker.
- Greptile re-review is paid. Check the tier's escalation policy and use `"$PAID_GRANT_SH" --trigger <PR> --vendor greptile` only under an owner grant. See [Paid review approval](paid-review-approval.md) for attended requests. Stop and report a missing helper or any non-triggered status. Report a new request only when the trigger succeeds.
