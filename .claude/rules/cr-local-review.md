# Local Review Loop — CodeRabbit + CodeAnt CLIs (Primary)

> **Always:** Run both local CLI reviews (CodeRabbit + CodeAnt) before push; verify findings; exit after one clean pass on each available CLI.
> **Ask first:** Never — review, fix, push and PR creation are automatic.
> **Never:** Push before local review; treat local review as the merge gate; skip a healthy CLI because the other came back clean.

Local review catches issues before PR noise and quota; it does not replace the GitHub merge gate. CLI quotas are separate from the Apps' (`ai-review-chain-roles-decision.md` §Repo variance).

### Prerequisites

`coderabbit --version` and `codeant --version` work and are signed in; `.coderabbit.yaml` if the repo uses CR. Never print or commit either key.

### How to run

After implementation, before push, from the repo root:

- `.claude/scripts/local-review.sh --tool coderabbit`
- `.claude/scripts/local-review.sh --tool codeant`
- Options: `--scope uncommitted|committed`, `--base <branch>`, `--timeout <idle seconds>`.

### Fix loop

Run both CLIs, union the findings, verify each against the code, fix all valid ones, and rerun until each available CLI returns a verified clean run (or stops contentless-only).

### A "clean" result may be a failed run

Both CLIs exit `0` on total failure. `local-review.sh` applies the false-clean checks and emits `{"ok":…,"findings":N,"verified_run":…,"failure_mode":…,"relevant_error":…,"log_path":…}`. A CLI counts as covered only on `verified_run == true && ok == true`. Findings with `failure_mode: null` go to the fix loop (contentless: flagged-scope review, no rerun); anything else is a failed run. Failure shapes, 403 triage, 15-file cap: `.claude/reference/local-review-cli-failure-modes.md`.

On a CodeAnt 403, do not run `codeant logout`/`login`: the cause is a daily cap (`.claude/reference/pricing-matrix.md` §CodeAnt), not auth. Retry once, then drop it for the session and note it in the PR body. The CodeAnt GitHub App still satisfies the merge gate.

### Never Suppress Linter Errors

Fix the code instead of adding `eslint-disable`, `@ts-ignore`, `@ts-expect-error`, `noqa` or similar, even in a file you did not modify. Suppress only when the linter is provably wrong, with a comment saying why.

### Timeout & fallback

- A CLI that trips a `local-review.sh` bound (`failure_mode: timeout`; with `heartbeat` + `complete` logged, retry once with a larger bound) or errors twice is dropped for the session and noted in the PR body. Keep any findings it already emitted; resolve or waive them in the PR body before the remaining CLI gates.
- With both CLIs down, self-review and say so.

Before each push, classify coverage with the [coverage enum](../reference/local-review-cli-failure-modes.md#coverage-enum--mapping-failure-states).

### Exit criteria

- One verified clean pass on each available CLI (a dropped CLI gets a PR-body note; a self-review if both are down).
- Surface degraded coverage (`none`, `cr-only`, `codeant-only`) in-thread and in the PR body.
- Then commit, push, create or update the PR (`Closes #N` + Test Plan), and enter `cr-github-review.md`.
