# AI Quota Tracking — re-login, launchers, shared config and layout repair

Part of the quota reference — start at [`ai-quotas.md`](./ai-quotas.md). The display-only rule, the reserve exception and the separate-wallet boundary stated there apply to this file.

## Re-login commands (exact)

`/quotas-setup relogin <label> [<provider>]` uses the registered profile and re-verifies
it. Use that action for Claude on macOS: it discovers and records the Keychain service,
which a manual login can leave unregistered.

For a manual Codex login or a file-backed Claude login off macOS, set `profile_dir`
to the exact value from `ai-quotas-setup.sh list --json` for the selected label and
provider. The label alone does not determine the directory.

```bash
# claude, off macOS
# A bare `claude` against an unauthenticated CLAUDE_CONFIG_DIR opens the browser
# login and persists the credential scoped to that directory. Exit the session
# (/exit or Ctrl-D) once the login completes.
CLAUDE_CONFIG_DIR="$profile_dir" claude

# codex
CODEX_HOME="$profile_dir" codex login

# cursor — the Agent CLI has `agent login`. The IDE sign-in remains the alternative.
```

`add cursor` and `relogin … cursor` launch nothing and create no profile directory.
They confirm a CLI login first (Keychain attributes or an `auth.json` file, never the
token value) and otherwise the IDE token, printing `agent login` and then `open the
Cursor IDE and sign in` when neither is present. cursor.com still refuses automation
browsers (#1703).

## Adopting a folder that is already signed in

`add <claude|codex> <label> --adopt <folder>` records an existing config folder as that
account's profile and does not open a sign-in. The folder must already hold a credential.
The check is presence only: a non-empty `.credentials.json` (claude) or `auth.json`
(codex), Codex `login status` when `auth.json` is absent (the output is discarded), or
on macOS the Keychain item bound to that Claude folder. The service name is derived from
the folder path the same way layout repair derives it (`Claude Code-credentials-` plus
the first 8 hex characters of the SHA-256 of the NFC path). No credential value is read,
printed, or stored. A folder with none is refused (exit 1) and the registry is unchanged.
The folder is never created, moved, chmodded, or deleted.

A missing folder, a symlink path, or a symlinked credential file is refused. A folder
already registered for another account is refused. Cursor and Antigravity have no config
folder, so `--adopt` does not apply to them. `--adopt` and `--no-login` cannot be combined.

When stdin and stdout are both terminals and neither flag is given, `add` asks for a
folder and opens a sign-in only if the answer is empty. `AI_QUOTAS_ADOPT_INTERACTIVE=0`
skips the question; `=1` asks even when the session is not a terminal.

An account registered with `--no-login` (an empty placeholder) can be pointed at a folder
with the same `add … --adopt` command. The placeholder directory is left on disk. An
account that is already signed in is not retargeted; remove it first.

`list` shows `ok` and the adopted path while the credential is present. When it lapses,
`list` and `/quotas` name the account and give one command — `ai-quotas-setup.sh relogin
<label> <provider>` from `list`, `/quotas-setup relogin <label> <provider>` from `/quotas`.
Neither types a credential. `relogin` runs against the adopted folder and does not create
a new one. `remove` drops the registry row and leaves the folder on disk. `doctor` reports
the path as `custom` (outside the label/provider layout) and does not repair it.
`launchers` resolves the adopted path by label. `share-config` refuses a folder outside
the profile root and leaves it untouched. `export` records `login.adopted: true` and still
carries no path and no credential; `import` does not open a sign-in for that account and
tells you to point it at the folder with `--adopt`.

The `claude` and `codex` logins are interactive: they open the provider's normal
magic-link or SSO flow. The tool launches the command and waits; it never types or reads
credentials. If the CLI is not installed, `ai-quotas-setup.sh` exits `6` and prints
exactly the command above — for `cursor`, a missing `sqlite3` is named only when no CLI
login is present either, because `sqlite3` is what reads the IDE store. The tracker never
runs `agent login` itself.

**Bare `claude` stays the helper default.** That is `CLAUDE_CONFIG_DIR` set to the
account's profile, and the session is exited once the login completes. Current Claude
Code also has [`claude auth login`](https://code.claude.com/docs/en/cli-reference)
(`--email`, `--sso`, `--console`). The helper launches that form only when
`AI_QUOTAS_CLAUDE_LOGIN_ARGS` is set; the replacement runbook below uses
`auth login --claudeai`, verified here on Claude Code 2.1.312. `claude setup-token`
does exist, but it **prints** a one-year OAuth token to stdout rather than persisting
a subscription login; routing a credential value through this tool is precisely what
the design forbids, so it is not a substitute. The `claude /login` shortcut is
available the same way, through `AI_QUOTAS_CLAUDE_LOGIN_ARGS=/login`.

## Launchers and shared config (#1851)

The registry alone leaves two gaps: nothing *starts* a CLI against one account's profile,
and a fresh profile has a login and nothing else. Two actions on `ai-quotas-setup.sh`
close them. Both are display/config operations like everything else here — they gate
nothing — and neither opens a login credential or prints anything from `.claude.json`.

### `launchers` — `~/.claude/ai-quotas/launchers.zsh`

One zsh function per registered `claude` and `codex` account (override the path with
`AI_QUOTAS_LAUNCHERS_FILE`). The file carries a `GENERATED by ai-quotas-setup.sh
launchers` marker on its second line: a file whose second line is that marker is
overwritten in place on the next run (the marker anywhere else does not count — a
hand-written file quoting it is still the owner's), a file without it — the hand-written original — is moved aside as
`launchers.zsh.pre-share` (a timestamped sibling when that name is taken, numbered when
the timestamp is taken too) and never
deleted. The printed `source` line writes the path as `"$HOME/…"` only when the rest of
the path carries nothing the shell would expand inside double quotes; an override path
with a `$`, backtick, `"` or `\` in it is single-quoted whole, so the line is safe to
paste whatever `AI_QUOTAS_LAUNCHERS_FILE` holds. It carries no timestamp, so two runs over the same registry produce the same
bytes, and it is written mode `600` like the registry whose labels it carries. The action
ends by printing the one line to add to `~/.zshrc`; the tool never edits `~/.zshrc`.

```zsh
_ai_profile_dir() { … "$setup" list --json | jq -r '.[] | select(.provider == $p and .label == $l) | .profile_dir' … }
_ai_launch()      { … [[ -t 1 ]] && printf '\e]1;%s\a\e]2;%s\a' "$nick" "$nick"; CLAUDE_CONFIG_DIR="$dir" command claude "$@" … }

claude-work()     { _ai_launch claude 'work@example.com'     'Claude Work'     "$@"; }
claude-personal() { _ai_launch claude 'personal@example.com' 'Claude Personal' "$@"; }
codex-personal()  { _ai_launch codex  'personal@example.com' 'GPT Personal'    "$@"; }
codex-lm()        { _ai_launch codex  'lm@example.com'       'GPT LM'          "$@"; }
```

**Names.** `<provider>-<slug>`, where the slug is the nickname lowercased with every run
of non-alphanumerics collapsed to one `-`, and a leading provider word (`claude`, `codex`,
`gpt`, `chatgpt`, `openai`) dropped — so `Claude Work` is `claude-work`, not
`claude-claude-work`, and `GPT Personal` is `codex-personal`. An account with no nickname
(or one that is only the provider word) uses the local part of its label:
`someone@example.com` → `claude-someone`. Two accounts that would share a name are
refused with exit `3` naming both — zsh would not complain, the second definition would
silently win, and the owner would get the wrong account with no message. So is a
`(provider, label)` pair the registry holds twice (`add` refuses it, a hand edit can
produce it): the by-label lookup would return two directories. Claude functions come
first, then Codex, registry order within each.

**Resolution is by label, at run time.** The function passes its provider and label to
`_ai_profile_dir`, which runs `ai-quotas-setup.sh list --json` and selects that row's
`profile_dir`. It never builds `profiles/<label>/<provider>` out of the label: #1850
records that the two Claude directories on the owner's machine are named backwards
against their labels, and a path-building launcher would start the wrong account. The
setup script is found in the order `~/.claude/skills-worktree/.claude/scripts/`,
`~/.claude/scripts/`, then the absolute path of the script that generated the file — the
durable locations first, so a file generated from a checkout keeps working after that
worktree is gone.

**What a function does.** Sets the terminal tab and window title to the nickname (the
`ESC ] 1 ;` / `ESC ] 2 ;` OSC sequences, so parallel sessions stay distinguishable) —
only when stdout is a terminal, so `claude-work -p … | jq` is never handed the escape —
then runs `command claude` or `command codex` with `CLAUDE_CONFIG_DIR` or `CODEX_HOME`
set for that one invocation, forwarding every argument. A label with no
registry row, or a `profile_dir` that no longer exists, returns `1` with a message naming
the account; nothing is launched. The CLI finds its own credential inside the profile; the
launcher never touches one.

A nickname may contain an apostrophe (`O'Brien`); it is single-quoted and escaped for
zsh, and the suite asserts the generated file parses. A label cannot carry a quote
(`valid_label`).

### `share-config <label> [<provider>]`

Makes a profile behave like the primary install. For a **claude** profile:

| Item | Action | Why |
|------|--------|-----|
| `skills`, `agents`, `rules`, `hooks`, `plugins`, `projects`, `CLAUDE.md`, `account-config.md` | symlink → `~/.claude/<name>` | One copy of the harness config and memory; a profile that lagged the primary would behave differently in ways nobody would think to check. The target is the primary *path* — `~/.claude/rules` is itself a symlink into the skills worktree, and linking to the path rather than its resolution keeps that indirection. |
| `settings.json` | copy (`cp -p`, mode carried across) | Claude Code rewrites it in place; a symlink would make two installs fight over one file. |
| `.claude.json` | merge the primary's `mcpServers` into the profile's own | The file is also the account's login and onboarding state (`oauthAccount`, `userID`, `hasCompletedOnboarding`, …). Only `mcpServers` crosses: the union of the profile's own and the primary's, the primary winning on a shared name. Every other key of the profile's file is kept; nothing else of the primary's comes across. Claude Code rewrites this file itself while a session runs and honours no lock, so the helper re-reads the file before it makes the backup and installs the merge. If the re-read detects a change, the helper refuses to replace `.claude.json` (exit `5`); earlier share items may already have changed. A write after the check can still race the replacement. Share only with an idle profile, and inspect any per-item lines before retrying. |

For a **codex** profile: `rules` symlinked to `~/.codex/rules`, `config.toml` copied from
`~/.codex`. The primary locations default from `HOME` and are overridable
(`AI_QUOTAS_PRIMARY_CLAUDE_DIR`, `AI_QUOTAS_PRIMARY_CLAUDE_JSON`,
`AI_QUOTAS_PRIMARY_CODEX_HOME`).

Every item reports one line — `linked`, `copied`, `merged`, `kept`, `moved`, `skipped` —
and the summary gives the counts. **Idempotent:** a symlink already pointing at the
target, a copy already identical, a `.claude.json` already holding every primary server
is `kept`, so a re-run changes nothing. **Nothing is deleted:** a directory, file, or
wrong-pointing symlink in the way is moved to `<name>.pre-share` (timestamped when that
name is taken), and the old `.claude.json` becomes `.claude.json.pre-share` before the
merged one is installed at the same mode. That holds for `.claude.json` too: a symlink
(dangling or not) or a directory at that name is moved aside first, and the merge then
starts from an empty object — it never writes through a link into another install's
file. A primary item that does not exist is `skipped` — no dangling symlink is ever
created.

**Refusals.** Exit `3` for a `cursor` account (no profile directory), for a
`profile_dir` whose physical path *is* the primary install — compared with `pwd -P`, so a
symlinked `profile_dir` cannot slip past — because every `linked` step would otherwise
first move the real `~/.claude/skills` aside and then link it to itself, and for a
`profile_dir` whose physical path is outside the profile root (every profile `add` creates
is under it; only a hand-edited row is not). A relative `AI_QUOTAS_PRIMARY_*` directory is
made absolute before any link is written, since `ln -s` resolves a relative target from
the link's own directory. Exit `5` when the
profile directory does not exist yet (`relogin` first), the primary install is missing,
`HOME` is unset without the overrides, or the profile's `.claude.json` is not a JSON
object — which is never rewritten.

**No login credential, no printing.** `.credentials.json`, `auth.json`, and the Keychain
are never opened. The only JSON parsed is `.claude.json`, and nothing from it is printed.
What the merge does carry across is the `mcpServers` block, and an MCP server entry can
hold an API key in its `env` block. Its value is preserved in the merged JSON, while
serialization can change formatting. The merge line reports a count, never a name or
a value. The suite plants a login-credential-shaped fixture in every profile and asserts it
reaches no output and no file either action writes.

## Diagnose and repair label/path layout (Issue #1850)

`ai-quotas-setup.sh doctor [--json]` reads registry metadata and filesystem
presence only. It reports `match`, `label-mismatch` (including a registered swap
peer), `custom`, `missing`, `shared`, `skipped`, and `interrupted-repair`. Exit 8
means at least one `label-mismatch`, `missing`, `shared`, or
`interrupted-repair` finding. `custom` and `skipped` are informational: exit 0
means no problem findings. This report never gates dispatch. Text `list` points to
`doctor` for mismatches; its JSON schema stays unchanged.

Stop all quota reads, setup commands and sessions using affected profiles, then run
`ai-quotas-setup.sh repair-layout claude` (or `codex`). The helper claims affected
relogin slots, locks and rechecks the registry, stages directory renames within
the profile root, and publishes every affected `profile_dir` in one atomic
registry replacement. Each directory follows its original registry identity;
swapping only the strings would swap credentials. Failed renames or publication
roll back the directories. A failed rollback exits 9 and preserves
`.layout-repair/plan.json` plus remaining-rename instructions: preserve these
for recovery. Abrupt termination can also leave this journal; doctor reports it
and further repair refuses. Readers do not take the registry lock: quiescence
is required throughout the operation, not just at commit.

Missing/shared paths, collisions, symlinks, duplicate identities and interrupted
transactions are refused. Codex repair requires a non-empty file-backed
`auth.json`; other Codex credential stores cannot be relocated safely by this helper.
Custom paths remain untouched.

Claude Keychain repair supports complete, homogeneous cycles such as the two
reported swapped profiles. Every destination must be another source in the
same cycle. Service names and path-owned sidecars must match
`Claude Code-credentials-<SHA256(NFC(config-dir))[:8]>`, hashing the
NFC-normalized UTF-8 path; no credential files or
inherited `CLAUDE_SECURESTORAGE_CONFIG_DIR` override may be present. This
binding was verified against Claude Code **2.1.312** using synthetic config
directories and a fake security command inside a sandbox denying real
Keychain access. Other client versions fail closed until verified.

The native macOS adapter requires Swift and Python3. It reads attributes only,
requires one OAuth item for the current OS account, and refuses ambiguous or
alternate API-key bindings. `SecItemUpdate` changes only the service attribute;
it never retrieves or replaces secret bytes or changes ACLs. Services move
through unique temporary names, directories move through the filesystem
journal, then registry paths and service references publish together. Failed
service, directory or registry updates roll both kinds of rename back; failed
rollback preserves the journal and remaining service/path moves. Handled
termination is ignored during mutation and rollback to protect those updates.

The `.keychain-service-claude` sidecars live next to the provider directories,
so a complete cycle leaves these path-owned files unchanged. Each final ref,
sidecar and harness-derived destination service must agree. Native integration
tests use only a private temporary Keychain with fixed synthetic credentials;
they verify byte/ACL preservation and an unchanged user search list. No
production Keychain item was migrated during testing or development.

No password is stored or replayed. The adapter disables interactive prompts;
locked or inaccessible Keychain metadata fails before moves. Non-cycle and
mixed-store profiles use the explicit fresh-profile reauthentication alternative
below (Issue #1887); in-place migration remains refused. Use supported commands
rather than hand-editing the registry.

Stored-path semantics: `add` alone derives `<root>/<label>/<provider>`;
`relogin` uses the stored path, and `remove` retains the directory. Supported
actions do not swap account paths; the history audit and missing operator
provenance evidence are recorded in Issue #1850.

For interrupted recovery, numbered staging directory `.layout-repair/N`
corresponds to zero-based element `N` of `plan.json`: repair iterates that array
in order. Its `profile_dir` is the original source and `expected_profile_dir`
is the intended destination. Stop every affected consumer and preserve a copy
of the journal. Inspect the registry to determine whether its paths are still
original sources or all intended destinations; absence of numbered entries
alone does not prove success. If publication did not happen, first restore any journaled Keychain services through
their temporary names, then evacuate remaining directories into numbered staging
slots before restoring every original source so swaps cannot collide. Keychain
entries identify original, temporary and target service names plus OS account;
these are metadata, never credential values. If publication completed, verify every
destination and registry row instead. Verify credential file presence and each
account's retained identity without printing values. Only when all affected
rows, directories and service identities agree with one verified endpoint and
no numbered entries remain may an operator remove the journal and empty staging
directory. After a full rollback, the original label-mismatch findings are
expected; there must be no new missing/shared findings. After completed repair,
only the journal finding should remain. If publication or identity cannot be established, preserve
everything for manual recovery; never guess or rerun repair over the journal.

### Fresh-profile reauthentication

When a non-cycle or mixed-store Claude layout cannot be rebound safely, the
supported alternative is a **new permanent label and canonical profile**, with
an owner-completed subscription login. This replaces the registry entry; it
does not relocate an existing credential. Complete homogeneous observed cycles
still use the repair above. No additional client version is admitted to that
metadata repair. Unknown bindings, locked/inaccessible metadata, secure-storage
overrides and managed authentication policies are reasons to stop and establish
a supported login context, never to guess a service name or bypass a policy.

Before starting, stop affected quota readers, setup processes and Claude sessions.
If this chat uses an affected profile, exit it and work from an unaffected owner
shell. Keep readers paused until the old row is retired, so the same account is
not counted twice. Resolve the installed setup helper as `SETUP`, the actual
registry and physical profile root using the configured `AI_QUOTAS_CONFIG` and
`AI_QUOTAS_PROFILE_ROOT` (defaults are `~/.claude/ai-quotas.json` and
`~/.claude/ai-quotas/profiles`). Record privately the original label, path,
credential-ref service, sidecar and expected subscription email/account. Keep a
private registry metadata snapshot for comparison; do not dump credential files,
security password values, tokens or cookies. Preserve any interrupted-repair
journal and finish its recovery before this procedure.

1. Choose a new unused label, for example `work-recovered`, and its canonical
   `<profile-root>/work-recovered/claude` path. Confirm the label is absent from
   the registry and that neither that path nor its path-owned
   `<profile-root>/work-recovered/.keychain-service-claude` sidecar exists
   (including dangling links). `add` can reuse a directory, so these checks are
   required; do not use the original label, a symlink or an existing path.
   On macOS, for the verified 2.1.312 binding, also check **attributes only** that
   the predicted `Claude Code-credentials-<SHA256(NFC(config-dir))[:8]>` service
   is absent, using the exact physical config-dir string the CLI will receive.
   An existing service, ambiguous result, locked store or access error requires
   another verified unused destination or manual diagnosis. Do not interpret an
   arbitrary command failure as absence. For an unverified client binding, first
   establish the client's documented store/isolation behavior; this runbook
   supplies no new-version binding guarantee.
2. In that unaffected owner shell, reserve only the fresh slot:

   ```bash
   "$SETUP" add claude work-recovered --no-login
   ```

   Re-read the registry to verify the new canonical path and unchanged original
   row. No login has run. Keep original directories, services, refs, sidecars and
   ACLs untouched. Do not copy credentials, rename services or hand-edit paths.
3. For the verified Claude Code 2.1.312 auth-only subscription flow, the owner runs:

   ```bash
   AI_QUOTAS_CLAUDE_LOGIN_ARGS='auth login --claudeai' \
     "$SETUP" relogin work-recovered claude
   ```

   Use an ordinary subscription-login environment. Credential/API-key/cloud auth
   overrides or `CLAUDE_SECURESTORAGE_CONFIG_DIR` can redirect the store or hide
   which login is used; resolve them before continuing without changing managed
   policy. This command does not clear such overrides for you. Do not substitute
   `setup-token`: its documented one-year token is for model requests and does
   not establish supported subscription usage-endpoint permission. Console OAuth
   without an API key is stored outside the config directory and is not evidence
   of an isolated subscription profile. See the official [authentication
   guidance](https://code.claude.com/docs/en/authentication) and [CLI
   reference](https://code.claude.com/docs/en/cli-reference).
4. Confirm the new registry ref and path-owned sidecar agree with the newly
   observed service. `list --json` reporting `ok` proves credential presence,
   **not account identity**. Independently verify the expected subscription account
   through the CLI's authenticated account display in the exact new config-dir;
   `auth status` provides method/config context, and the owner must confirm the
   expected email/account. Check the original account/path/binding stayed intact.
   Run the same auth-only `relogin` once more and repeat identity, ref/sidecar and
   original-binding checks. A mismatch or unreadable identity stops cutover.
5. Only after both logins are independently verified, retire the original registry
   row using `"$SETUP" remove OLD_LABEL claude`. This leaves its directory and
   Keychain item on disk. Re-read the registry: the original row is absent and
   the new verified row remains. Keep the originals for recovery. Update owner
   aliases/nicknames or regenerate launchers for the new permanent label, then
   resume readers. Historical ledger entries keep their old label; do not rewrite
   them to imply the replacement was used historically.

Failure/recovery boundaries: before final retirement, the original registry row
and credential remain the recovery endpoint. Failed reservation/publication may
leave a fresh directory but must not replace the original row. A canceled login,
missing credential, ambiguous new service, failed relogin publication or failed
identity check means **do not remove the original row**. Preserve the new path,
sidecar and any newly created service for manual inspection; the provider may have
written a credential even when setup failed. A retry at that existing destination
must explicitly reconcile its actual service/ref/identity first; otherwise choose
another unused destination. To abandon staging, remove only the replacement's
registry row if it exists; retain its files/items. Do not delete arbitrary items
or restore a whole stale registry snapshot over concurrent changes. Failed old-row
retirement leaves both rows for inspection; readers stay paused. If retirement
succeeds but alias updates fail, the verified replacement is the active endpoint
and originals remain preserved. No secret-store rollback is promised because this
procedure never rewrites the original store.

## Export and import of the account list (#2468)

`ai-quotas-setup.sh export [--out FILE]` writes `schema: "ai-quotas-accounts/1"` (default `./ai-quotas-accounts.json`, mode 600, `--out -` for stdout). Per account it copies, by name, only: `provider`, `label`, `nickname`, `ids`, `plan_override` (`tier`, `usd_per_month`), `sources`, and `login.method` (`claude-cli`, `codex-cli`, `cursor-ide`, `agy-cli`); an adopted account also sets `login.adopted` to `true` (still no path). The top level adds `exported_at` and `source_failure_threshold` when set. Each `ids` value must be a UUID, digits, or a `user-`/`org-`/`acct-` prefixed token and must not look like a credential (`sk-`, `ghp_`, JWT `eyJ`, `token`/`secret`/`key` segments, …); anything else is left out of the export with a stderr count, and refused on import. `--out` refuses the live registry (same path, symlink, or hard link). It never carries a credential, a `credential_ref` (a keychain item name is per-machine), `added_at`, or a `profile_dir` — **no path of any kind**, so nothing about the source's directory layout leaks and import has nothing stale to follow. A field added to the registry later is not exported until `export_json` is changed on purpose. The file holds emails (labels) and account IDs, so it should be kept private.

`import FILE` validates every field with the rule the matching action enforces (nicknames in bytes like `nick`, prices to two decimals like `plan`) and refuses the whole file (exit 3, nothing written) on any invalid entry or a `schema` that is not exactly `ai-quotas-accounts/1`. Then, under the registry write lock: an entry already registered for `(provider, label)` is kept, and a field the file states that differs (nickname, plan override, source order, IDs) is a reported **conflict** — the entry is never overwritten; a second Cursor or Antigravity account is **refused** with `add`'s one-per-machine message; anything else is added with `profile_dir` recomputed under this environment's profile root and no `credential_ref` (the login records it). Conflicts and refusals exit 3 *after* the rest of the file is imported. Re-importing an unchanged file writes nothing.

The guided login pass runs over every account the file names that is registered here, using the same sign-in status `list` reports. Signed in: skipped — except that an agy sign-in whose email differs from the label is listed under needs-you, and Cursor (whose IDE does not reveal its account) is marked ready with a note to confirm the account. Signed out: the step is printed (`manual_login_command` for Claude/Codex, the IDE or `agy` step otherwise) and the person is waited on; a Claude/Codex login runs as `relogin <label> <provider>` in a fresh process only after Enter. Nothing is typed, read, or automated. An account whose sign-in cannot be checked (`unverified`) is listed under needs-you rather than claimed. Without a terminal on both stdin and stdout (`AI_QUOTAS_IMPORT_INTERACTIVE=0` forces it), no prompt is shown and each pending login is listed to do elsewhere. `--no-login` stops after the entries.
