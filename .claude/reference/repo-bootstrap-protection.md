# Branch-Protection Remediation — Discovery & Payload

Mechanism behind the remediation paragraph in `.claude/rules/repo-bootstrap.md` §Branch protection. That rule owns the constraints — ask before changing protection, never downgrade it, drop the subject for the session if declined. This file carries how to discover check names and what to PUT.

`repo-bootstrap.sh` reports protection state but never changes it. Everything below runs only after the user has said yes in chat.

## 1. Discover CI check names

Primary source — the check-runs on the latest commit on `main`:

```bash
SHA=$(gh api repos/{owner}/{repo}/commits/main --jq .sha)
gh api "repos/{owner}/{repo}/commits/${SHA}/check-runs?per_page=100" \
  --jq '.check_runs[].name' | sort -u
```

Fallback when `main` has no recent check-runs (fresh repo, workflows never triggered): parse job names out of `.github/workflows/*.yml`. Job *names* are what appear as contexts, so prefer an explicit `name:` on the job over the job key.

## 2. Ask, naming what you found

```text
No required status checks on `main` — PRs can merge with failing CI.
Found checks: lint, test, build. Want me to enable protection with those required?
```

If declined: move on, and do not raise it again in the same session.

## 3. Read-then-PUT (never a blind PUT)

GitHub's branch-protection API is a whole-object replace: a PUT carrying only `required_status_checks` silently drops required reviews, admin enforcement, linear-history, and everything else already configured. Always read first, then send the read payload back with only the fields you intend to change.

```bash
gh api repos/{owner}/{repo}/branches/main/protection > /tmp/protection.json   # 404 = none yet
```

- **Existing protection (200):** send the full read payload back, changing only `required_status_checks.contexts` (merge your discovered checks into whatever is already listed — do not replace the list wholesale) and `required_status_checks.strict: true`.
- **No protection (404):** send a sensible-default payload instead:

```json
{
  "required_status_checks": { "strict": true, "contexts": ["lint", "test", "build"] },
  "enforce_admins": false,
  "required_pull_request_reviews": null,
  "restrictions": null
}
```

`enforce_admins: false` is deliberate on a solo-owner repo: it is what keeps the plain `admin-merge.sh --auto-plain` shape available without modifying protection (`.claude/reference/admin-merge-auto-plain.md`). Turning it on converts every admin merge into a protection-modifying operation, which Claude may never auto-run.

## 4. Verify

```bash
gh api repos/{owner}/{repo}/branches/main/protection --jq '.required_status_checks'
```

Confirm the contexts you added are present *and* that everything that was there before still is. A remediation that removed a pre-existing requirement is a downgrade, not a fix.

## 5. Rulesets, and what GitHub enforces on this repo

Branch protection exempts repository administrators by default, and agents merge as the owner, so a rule that lives only in branch protection does not bind an `--admin` merge. A ruleset binds everyone who is not on its bypass list. `repo-bootstrap.sh` therefore lists each branch ruleset with its enforcement: `[OK]` active, `[OFF]` disabled, `[NONE]` when there are none, `[SKIP]` when the list cannot be read. The lines are a report only. They never change the exit code, and the script never edits a ruleset. Changing one needs the owner's approval in chat, like branch protection, and a cloud session cannot write it at all: the GitHub proxy refuses ruleset writes, so the change runs on the owner's machine.

Owner decision for `auerbachb/claude-code-config`, 2026-12-15 (Issue #2810):

| Stop | Enforced by GitHub? | Why |
|---|---|---|
| Changes reach `main` only through a squash-merged PR; no force-push, no deletion | Yes. The "no push to main" ruleset is active with an empty bypass list | A PR leaves a record and is easy to revert |
| Required checks green (`rule-lint`, `hook-tests`, `hook-tests-py39`) and branch up to date | Branch protection only, so administrators are exempt | The clean-`BEHIND` path (`admin-merge.sh --auto-plain`) must keep working, and an override is needed on a day CI itself is broken |
| Review threads resolved | No | A minor finding must be deferrable to a follow-up issue (Issue #2838) |
| Test Plan boxes checked | No | The owner wants this check out of the merge path (Issue #1333) |

The stops GitHub does not enforce stay with the agent-side gate in `.claude/rules/cr-merge-gate.md`. Do not propose moving them into the ruleset again without new evidence: in the 250 merges before the decision, none went through with a required check that was not green.
