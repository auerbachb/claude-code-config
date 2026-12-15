# Cloud environment recipe

What a Claude Code cloud environment needs so that sessions on this harness start
ready to run the local review loop (Issue #2817). Everything here is pasted once into
the environment's settings: **Project settings → Cloud environment → gear beside the
environment**. A session cannot change the setup script or enter a secret value for
you. Background on what loads in a cloud session: [SETUP.md — Cloud sessions](../SETUP.md#cloud-sessions).

## 1. Setup script

Paste the whole of [`setup.sh`](setup.sh) into **Setup script**. It:

- checks that `jq`, `gh`, `python3`, `git`, `curl`, `unzip` and `openssl` are present
  and stops the session with a named tool if one is missing;
- installs `shellcheck` v0.11.0 from its GitHub release, checked against a pinned SHA-256;
- installs CodeRabbit CLI 0.9.9 with CodeRabbit's own installer (pre-vetted in
  `.claude/rules/safety.md`). The installer is saved to a file and then run, never
  piped into a shell, and it verifies the release signature itself;
- skips each step whose pinned version is already installed, so it is safe to run twice;
- holds no secrets. The setup script cannot read the environment's secrets anyway.

Measured on 2026-12-15 in a cloud container: **15 s** from empty, **1 s** when
everything is already installed. The cloud docs give 5 minutes as the limit for the
result to be cached.

The npm package `coderabbit` is not used: it is CodeRabbit's wrapper, but it needs
Node 24.6 or later to verify its release signature, and the cloud image ships Node 22.

## 2. Allowed domains

Network access stays on **Limited** with **Allow package managers** ticked. Add:

| Host | Why |
|------|-----|
| `cli.coderabbit.ai` | CodeRabbit installer, release binaries and signature verifier |
| `app.coderabbit.ai` | CodeRabbit sign-in and CLI service requests (US region) |
| `ide.coderabbit.ai` | CodeRabbit review connection over WSS, used on every review (US region) |

Source: [CodeRabbit CLI network requirements](https://docs.coderabbit.ai/cli/network-requirements)
plus a logged run of `setup.sh` and `local-review.sh` in a cloud container.
`github.com` (shellcheck release) is in the default list already. GitHub API traffic
goes through the cloud's own GitHub proxy and needs no entry.

Left blocked on purpose: `us.i.posthog.com` (CodeRabbit installer telemetry). Blocking
it changes nothing the harness uses.

## 3. Secrets

| Name | Where | Notes |
|------|-------|-------|
| `CODERABBIT_API_KEY` | Environment variable | An **Agentic API key** from CodeRabbit's API Keys page. |

Store it as an environment variable, not a network secret. A network secret only adds
a header at the proxy, and the CLI refuses to review until it holds a key itself:
`coderabbit auth login --api-key` is the only non-browser sign-in it offers, and it
does not read `CODERABBIT_API_KEY` on its own. `local-review.sh` signs the CLI in from
that variable the first time it runs in a signed-out session. That command takes the key
as an argument, so `local-review.sh` runs it only in a cloud session
(`CLAUDE_CODE_REMOTE=true`, a single-tenant container), never on a shared machine.

This environment is personal, so only its owner's sessions can read the variable.
CodeRabbit's docs warn against putting the key in an environment that other people
use; do not copy it into a shared one.

## CodeAnt: not in the cloud recipe

CodeAnt CLI 0.5.18 installs its own `undici` network agent at start-up
(`src/utils/fetchApi.js`), which ignores `HTTPS_PROXY`. Cloud sessions reach the
internet only through that proxy, so every CodeAnt review call fails with `ENOTFOUND`,
even with `service.codeant.ai` allowed. Measured on 2026-12-15; plain Node `fetch` to
the same host through the proxy succeeds.

So the cloud recipe leaves CodeAnt out and no CodeAnt key is stored. In a cloud
session `local-review.sh --tool codeant` reports `not_installed`, local coverage is
`cr-only`, and that is noted in the PR body as `cr-local-review.md` requires. The
CodeAnt GitHub App is unaffected and still reviews every PR. Revisit when CodeAnt's
CLI honours proxy settings.

## Checking a fresh session

```bash
shellcheck --version && coderabbit --version
.claude/scripts/local-review.sh --tool coderabbit --scope uncommitted
```

The second command should return `"verified_run":true`, or a `relevant_error` naming
the next blocker.
