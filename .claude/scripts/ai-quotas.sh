#!/usr/bin/env bash
# ai-quotas.sh — report each registered AI account's remaining allowance
# (issue #1667).
# catalog: token-measurement — Read every account registered by `/quotas-setup` and print one row per usage window — used %, reset time in Eastern, and a countdown — for `claude` (Anthropic OAuth usage endpoint), `codex` (`codex app-server`, HTTP fallback), `cursor` (the dashboard's own usage response, read with the access token the Cursor IDE already holds for the signed-in user), and `antigravity` (Google's quota service with the sign-in `agy` holds, else the saved text of the `agy` `/usage` panel), recording each reading to `~/.claude/ai-quotas-history.jsonl`; display only, never a dispatch or spend gate
#
# PURPOSE
#   The owner runs several premium AI subscriptions side by side and drains
#   them in rotation. The question that decides which one to use next is
#   "which accounts have room left this week, and when does each one come
#   back". This script answers exactly that, for every account
#   `/quotas-setup` registered, in one table.
#
#   DISPLAY ONLY. Nothing here may gate dispatch, pause work, downgrade a
#   model, or feed `credit-budget.sh`. It writes no dispatch state: not
#   `session-state.json`, not `credit-budget.sh`'s inputs
#   (`~/.claude/usage-limit-events.jsonl`, `~/.claude/usage-limit-last.json`,
#   the `credit_budget` state key), not any dispatch gate. Quota and spend
#   authority stays where `.claude/rules/safety.md` §"Anthropic Quota & Spend
#   Authority" puts it: Anthropic's own in-app UI and upstream harness
#   signals. The earlier `/quota` skill was rolled back in issue #499 for
#   gating agent decisions on locally-read numbers; this one reports and
#   stops.
#
#   NO CREDENTIAL VALUE IS EVER PRINTED OR LOGGED. Each account's live token
#   is borrowed in place for the one request that needs it, passed to `curl`
#   through a config on stdin rather than on the command line (so it never
#   reaches `ps`), and never echoed, written to a log, or copied into the
#   output at any verbosity.
#
# USAGE
#   ai-quotas.sh [--json] [--five-hour] [--account <label>] [--quiet]
#   ai-quotas.sh --help | -h
#
#   --json         Emit the report document with rows, reliability and recommendations.
#   --browser      Explicit interactive browser fallback (never scheduled). Cursor
#                  reads through the Chrome bridge; Claude is observation-only and
#                  reports that an agent-collected observation is needed (#2299).
#   --browser-results FILE  Resume one --account (Cursor or Claude) from a private
#                  browser observation file. Claude observations are provider "claude".
#   --no-last-known
#                  Do not read or write the last-known folder (#2280). Used by
#                  quota-reserve.sh --refresh so an autonomous-work gate never
#                  touches a saved figure. A failed read then shows no saved
#                  figure.
#   --five-hour    Add each account's five-hour window, which arrives in the
#                  same payload as the weekly one. Weekly rows are the
#                  default because the weekly cap is what the switching
#                  decision turns on.
#   --account <label>
#                  Restrict the run to accounts registered under <label>.
#   --quiet        Unattended run. Records this run's snapshots as
#                  `scheduled` rather than `manual`, and drops the table's
#                  trailing advisory prose (the cheapest-next block, the
#                  display-only footer) because nobody is reading it live.
#                  It does NOT silence stderr: the launchd log is the only
#                  place a broken unattended read can be noticed, and a
#                  scheduled reader that fails silently is a history file
#                  with a hole in it and nothing saying why. This is the flag
#                  the LaunchAgent `/quotas-setup schedule install` writes
#                  uses; `AI_QUOTAS_SOURCE=scheduled` does the same for a
#                  caller that cannot pass a flag.
#
# Read outcomes (#1883): each supported account attempt also writes one row
# to <history-stem>.outcomes.jsonl (45 days / 50,000 rows, mode 600). JSON
# account_reliability and the RELIABILITY footer show 7d/30d failure rates
# and consecutive failures. python3 is required for outcomes; successful
# snapshot reporting keeps working if the helper is unavailable.
#
# HISTORY — ONE SNAPSHOT PER ROW PER RUN (#1700)
#   Every run appends one JSON line per SUCCESSFULLY READ row to
#   ~/.claude/ai-quotas-history.jsonl (mode 600, created on first write):
#
#     {"ts","provider","label","nickname","window","used_pct",
#      "resets_at_epoch","window_start_epoch","source"}
#
#   `ts` is this run's UTC ISO-8601 instant, identical on every row of one
#   run, so a run is a group rather than a scatter of near-equal times.
#   `window` is the row's POOL where the provider has pools and its window
#   otherwise — the same value the table's third column shows — which is what
#   makes a Cursor account's two pool rows two distinct series instead of two
#   readings of one. `source` is `manual` unless --quiet or
#   AI_QUOTAS_SOURCE=scheduled says otherwise.
#
#   `window_start_epoch` (#1701) is when the window that reading belongs to
#   OPENED — `resets_at − 7 days` for a Claude week, `resets_at −
#   windowDurationMins × 60` for Codex, the billing-cycle start for Cursor,
#   null where this reader could not place it. Recorded rather than re-derived
#   later: the reset time can move, and a line carrying its own window start
#   can be assigned to a cycle months on without knowing what the window
#   length was then. Lines written before #1701 have no such field; the
#   projection derives one from the window label where it can.
#
#   A row that did NOT produce a figure appends NOTHING — no line with a null
#   percentage, which a later reader would have to tell apart from a real 0 %.
#   The whole append is best-effort: a history file that cannot be written
#   warns once and changes neither the table nor the exit status. History is
#   a record, never a gate; nothing in this repo reads it to decide whether
#   work may proceed (.claude/rules/safety.md §"Anthropic Quota & Spend
#   Authority"). The burn-rate projection in #1701 is its first reader.
#
#   The table ends with a LAST SNAPSHOT line naming the most recent
#   `scheduled` snapshot — `stale (>1 day)` past 24 h, `none yet` when the
#   daily job has never run — and --json carries the same instant in
#   `last_scheduled_snapshot_at`.
#
# WHAT IT READS
#   Accounts        ~/.claude/ai-quotas.json, written by ai-quotas-setup.sh.
#                   Schema and profile layout: .claude/reference/ai-quotas.md.
#                   Each account's optional `nickname` is what the table's
#                   ACCOUNT column shows; without one it shows the label.
#   claude          The account's live OAuth access token — a nonempty
#                   `<profile_dir>/.credentials.json` on every platform, or,
#                   on macOS only when that file is absent or empty, the
#                   Keychain item named by `credential_ref.service` — then
#                   GET https://api.anthropic.com/api/oauth/usage with
#                   `anthropic-beta: oauth-2025-04-20` and a
#                   `User-Agent: claude-code/<version>` header. The
#                   User-Agent is REQUIRED: without it the endpoint answers
#                   429 indefinitely, which reads as a rate limit and is
#                   really a missing header.
#                   When the stored expiry has passed — or the endpoint
#                   answers 401 anyway — the reader RENEWS that token from
#                   the refresh token in the same item and writes the renewed
#                   pair back into it, exactly as Claude Code does on launch,
#                   so a profile nobody opens Claude Code in keeps reporting.
#                   One refresh, one retry; a rejected grant is needs-login.
#   codex           `codex app-server` under that account's CODEX_HOME,
#                   JSON-RPC `account/rateLimits/read`. Falls back to
#                   GET https://chatgpt.com/backend-api/wham/usage with the
#                   `auth.json` bearer and `ChatGPT-Account-Id` header only
#                   when app-server is unavailable, and says which path a row
#                   came from.
#   cursor          The access token the Cursor IDE already holds for the
#                   signed-in user, borrowed in place exactly as the claude
#                   path borrows Claude Code's: read from the IDE's own state
#                   store (`cursorAuth/accessToken` in the `ItemTable` of
#                   `state.vscdb`), turned into the dashboard's session cookie
#                   IN MEMORY, and used for three requests —
#                   POST https://cursor.com/api/dashboard/{get-current-period-usage,
#                   get-plan-info,get-monthly-billing-cycle}, endpoints
#                   CAPTURED from the live dashboard (2026-09-08, re-verified
#                   against this path 2026-09-11), not guessed. Two rows come
#                   back per account, `cursor-models` and `other-models`. The
#                   token and the cookie never reach argv, stdout, stderr, the
#                   history file, or the telemetry line.
#
#                   The IDE-token path launches no browser. Sign-in stays in
#                   the IDE: cursor.com's sign-in page runs a human-verification
#                   check that fails inside every automation browser, which is
#                   what retired the Playwright reader (#1703). An attended
#                   `--browser` read can use an already signed-in Chrome
#                   session; it does not sign in. One IDE holds one Cursor
#                   account, so one machine reads one Cursor account.
#   antigravity     Google's quota service, asked with the sign-in `agy` holds in the
#                   keychain (Issue #2465; sources backend,terminal,observation; terminal, Issue #2466, runs `agy` in a visible terminal on attended runs only), else the text of the `agy` `/usage` panel, saved with its capture
#                   time by quotas-antigravity-capture.sh (observation file
#                   ~/.claude/ai-quotas-antigravity.json, or the path in
#                   AI_QUOTAS_ANTIGRAVITY_OBSERVATION). One row per model group
#                   and window, `<group> <window>` (percent used, reset time).
#                   An observation older than 3 h, or whose window reset since the
#                   capture, shows its age and the last known figure, never a
#                   guess. The sign-in token is used in memory for the request only, never printed or stored.
#                   Display only: it never feeds quota-reserve.sh.
#
# WINDOW SELECTION
#   The weekly Codex window is chosen by `windowDurationMins == 10080`,
#   never by position. On a Pro account the weekly figures arrive in
#   `primary` with `secondary` null; on others they arrive in `secondary`.
#   Reading position instead of duration reports the wrong window on half
#   the plans, and it looks exactly like a right answer.
#
# OVERAGE AND THE CHEAPEST-NEXT HINT (#1669)
#   Every row also carries what continuing PAST that cap costs — `1 free
#   reset`, `~$90/reset`, `API rate`, `on-demand $1007.50 of $1000` — and when
#   at least one account is at or below the remaining threshold (default 20 %)
#   the table ends with `Cheapest to continue on: <label> (<reason>)`. Both
#   come from quotas-cheapest-next.sh, which owns the checked-in price table,
#   the threshold knob, and the Codex reset watermark; run it with --help for
#   those. Absent or broken, this script says DEGRADED once and reports
#   without prices or a hint — it never guesses at one.
#
#   INFORMATIONAL ONLY, like everything else here. The hint never switches an
#   account, never purchases anything, and never gates dispatch.
#
# THE BURN-RATE PROJECTION (#1701)
#   Three more columns say how fast each cap is going: START (the first day of
#   the window any usage was recorded, as a weekday plus `d<N>`), %/DAY, and
#   LEFT (days of runway at that pace, `resets first` when the window comes
#   back sooner). They come from quotas-forecast.sh, over the history file
#   above plus this run own reading — so the very first run projects too. A
#   START cell prefixed `<=` means the record does not reach back to the
#   window start: usage may have begun earlier, and the rate is then computed
#   from the window start, which is the slowest pace the record supports.
#
#   `-` in those columns means there is nothing to project: no window to place
#   the reading in, no usage yet, a reading whose window has already reset, or
#   a row that did not read. Absent or broken, the helper leaves every one of
#   them `-` and says DEGRADED once on stderr — the columns stay, so the table
#   has one shape either way, and no other column is affected.
#
#   INFORMATIONAL ONLY, exactly like the hint above. A pace is printed to the
#   owner and acted on by nobody: it gates no dispatch, pauses no work, and
#   feeds no budget.
#
#   To make room, the table drops the PROVIDER column (the account name
#   already says which subscription it is), folds STATUS into the NOTE — the
#   status word now LEADS the note on any row that is not `ok`, where the
#   instruction about it already lived — shows the reset as a weekday and time
#   rather than a full date with a zone, and drops the countdown's `in `
#   prefix. `provider`, `status`, and the long `resets_at_et` are all still on
#   every --json row.
#
# OUTPUT
#   stdout: the table (default) or a JSON OBJECT (--json). Each JSON row
#           carries provider, label, nickname, reported_email, window,
#           used_pct, remaining_pct, resets_at_epoch, resets_at_et,
#           resets_at_et_short, status, action,
#           plus detail, source, plan, pool, used_usd, included_usd,
#           plan_used_usd, plan_included_usd, spend_limit_used_usd,
#           spend_limit_usd, spend_limit_unlimited, identity_verified, overage, window_start_epoch, and the projection
#           fields usage_start_epoch, usage_start_is_floor, usage_start_day,
#           usage_start_display, pct_per_day, days_left, and days_left_note.
#           The account-level columns (#2409, #2408, #2415) have fields too, on every
#           row: paid_enabled, paid_cap_usd, paid_cap_unlimited, paid_spent_usd,
#           paid_currency, paid_period, paid_read_at_epoch (paid usage: the table
#           columns $?, $ CAP and $), limit_resets_available and limit_resets (RST),
#           top_label, top_used_pct and top_resets_at_epoch (TOP, TOP%), and
#           account_primary (the row of the account the table shows them on). Each is
#           null when the provider did not report it, never zero or off. The table also
#           has fetched_at, fetched and fetched_display (FETCHED: now for a figure read
#           within 120 seconds before the run began, otherwise its date).
#           `days_left` is a NUMBER or null — never the table's `resets first`
#           wording, which lives in `days_left_note`.
#           Every row DECLARES all of them, so
#           the shape never varies; the ones after `status` are `null` on
#           providers that have no such notion, and `nickname` is `null` on any
#           account the owner has not named.
#           The table's third column shows the POOL where a provider has
#           pools and the window otherwise.
#
#           The table has no REMAIN column (#1700): it was `100 - USED` on
#           every row, and the width it cost is what a five-account table
#           needs to stay inside its column budget (140 columns for six accounts since
#           #2409; a note too long for its cell prints as a numbered footnote under the
#           table). `remaining_pct` is STILL on
#           every JSON row — dropping a derived column from the display is
#           not a reason to break a consumer that already reads the field.
#
#           `--json` emits {"schema_version","threshold_pct","basis","rows",
#           "cheapest_next","last_scheduled_snapshot_at"} — an object, NOT
#           the bare array increments
#           #1667/#1668 emitted. `cheapest_next` is a top-level property of
#           the whole report rather than of any one row, so an array had
#           nowhere to put it; `schema_version` is there so a consumer can
#           tell the two apart instead of inferring it from the JSON type.
#           The "no accounts" and "no account matched" exits emit the same
#           object with an empty `rows`, never a bare `[]`.
#   stderr: one-line per-account diagnostics.
#
#   Statuses are per row, and one failing account never stops the others:
#     ok            figures were read
#     needs-login   no usable credential or saved session — the exact
#                   `/quotas-setup relogin` command is in the row's note
#     rate-limited  the provider answered 429; the retry window is in the note
#     unreachable   network failure, a missing driver, or a response this
#                   reader did not recognise (its top-level keys are printed
#                   rather than a silent 0 %)
#     unreadable    the response arrived but its shape changed; the note names
#                   the keys actually seen. Never a figure, never 0 %.
#     unsupported   a provider this reader does not know
#
# ENVIRONMENT (overrides; the defaults are what you want)
#   AI_QUOTAS_CONFIG          Account registry path.
#   AI_QUOTAS_HISTORY         Snapshot history path
#                             (~/.claude/ai-quotas-history.jsonl).
#   AI_QUOTAS_SOURCE          `manual` (default) or `scheduled`, the value
#                             written into each snapshot's `source`. --quiet
#                             sets `scheduled`; an unrecognised value is
#                             refused on stderr and `manual` is used, because
#                             a source nobody can interpret makes an
#                             unattended reading indistinguishable from a
#                             hand-run one.
#   AI_QUOTAS_NOTIFY_STATE    Private local notification state path (default
#                             ~/.claude/ai-quotas-notifications.json).
#   AI_QUOTAS_NOTIFY_DAY      Local YYYY-MM-DD override for synthetic tests.
#   AI_QUOTAS_NOTIFY_BIN      Notification adapter for tests; receives provider,
#                             label, action as three argv values. Default:
#                             bounded native macOS notification.
#   AI_QUOTAS_CURL_BIN        Path to curl.
#   AI_QUOTAS_SECURITY_BIN    Path to macOS security(1).
#   AI_QUOTAS_CLAUDE_BIN      Path to the `claude` CLI (User-Agent version).
#   AI_QUOTAS_CODEX_BIN       Path to the `codex` CLI.
#   AI_QUOTAS_CLAUDE_VERSION  User-Agent version, skipping the CLI probe.
#   AI_QUOTAS_PLATFORM        Platform name (default `uname -s`); `Darwin`
#                             selects the Keychain credential path.
#   AI_QUOTAS_ANTHROPIC_URL   Claude usage endpoint.
#   AI_QUOTAS_CLAUDE_TOKEN_URL
#                             Claude OAuth token endpoint, used to renew an
#                             expired access token from the stored refresh
#                             token (default: Claude Code's own).
#   AI_QUOTAS_CLAUDE_CLIENT_ID
#                             OAuth client id sent with that renewal
#                             (default: Claude Code's own).
#   AI_QUOTAS_CHATGPT_URL     Codex HTTP fallback endpoint.
#   AI_QUOTAS_HTTP_TIMEOUT    Per-request wall-clock bound, seconds (15).
#   AI_QUOTAS_CHEAPEST_BIN    Path to quotas-cheapest-next.sh. Used
#                             EXCLUSIVELY when set — a value that is not
#                             executable degrades the run to "no prices, no
#                             hint" rather than falling back to a search,
#                             which is what makes the unavailable-helper path
#                             testable from inside a checkout.
#   AI_QUOTAS_FORECAST_BIN    Path to quotas-forecast.sh. Used EXCLUSIVELY
#                             when set, for the same reason
#                             AI_QUOTAS_CHEAPEST_BIN is: a value that is not
#                             executable degrades the run to "no projection"
#                             rather than falling back to a search, which is
#                             what makes the unavailable-helper path testable
#                             from inside a checkout.
#   AI_QUOTAS_LAST_KNOWN_DIR  Last-known folder (default
#                             ~/.claude/ai-quotas/last-known). One private file
#                             per account holds its last usable live reading,
#                             shown in NOTE when a later live read fails (#2280).
#                             Tests point it at a temporary folder.
#   AI_QUOTAS_LAST_KNOWN_BIN  Path to the last-known helper. Used EXCLUSIVELY
#                             when set; a value that is not executable disables
#                             the feature with a DEGRADED warning.
#   AI_QUOTAS_SQLITE3_BIN     Path to sqlite3 (reads the Cursor IDE store).
#   AI_QUOTAS_CURSOR_STATE_DB Path to the Cursor IDE state store. Lets the
#                             tests point at a fixture DB, so no test ever
#                             touches the real IDE store.
#   AI_QUOTAS_CODEX_TIMEOUT   app-server response bound, seconds (20).
#                             Both must be a positive integer with no leading
#                             zero. Anything else is refused on stderr and the
#                             default is used, because a value arithmetic
#                             cannot read makes the bound it governs elapse
#                             instantly and report itself as a timeout.
#   AI_QUOTAS_NOW             Epoch seconds to treat as "now" (countdowns, and
#                             the ET month the reset watermark is read
#                             against).
#   Every one of these exists so .claude/scripts/tests/ai-quotas.test.sh can
#   drive each path against stubs without a live account, network, or
#   keychain. They are not meant for normal use.
#
# EXIT STATUS
#   0   The report was produced. A `needs-login`, `rate-limited`,
#       `unreachable`, `unreadable`, or `unsupported` ROW is not a failure: this is a
#       report, never a gate, so it must not be read as a verdict about
#       whether work may proceed.
#   3   Usage error — unknown flag, or --account without a label.
#   5   The tool cannot run: `jq` missing, or the registry is unreadable,
#       unparseable, or written by a different schema major.
#   70  --help header extraction produced no output (internal defect).
#
# DEPENDENCIES
#   - bash 3.2+, jq, curl
#   - Python 3.9+ (Unix) for bounded date capability checks/operations and the
#     optional read-outcome ledger and reliability stats. Without the date
#     adapter, reset formatting degrades explicitly rather than guessing a dialect.
#   - macOS security(1) for the Keychain credential path
#   - the `codex` CLI for the preferred Codex path (the HTTP fallback needs
#     only curl)
#   - sqlite3(1) for the Cursor path, to read the IDE's state store. Ships
#     with macOS at /usr/bin/sqlite3. Absent, cursor rows read `unreachable`
#     naming it; every other account still reports.
#   - .claude/scripts/lib/bounded-run.sh (sibling library) for the local CLI
#     probes, which must not hang the report
#
# SEE ALSO
#   .claude/reference/ai-quotas.md      registry schema and profile layout
#   .claude/reference/ai-quotas-reader.md   reader contract, the overage
#                                       table with its sources
#   .claude/skills/quotas/SKILL.md      the /quotas surface
#   ai-quotas-setup.sh --help           registering and re-logging in accounts
#   quotas-cheapest-next.sh --help      the overage prices, the threshold
#                                       knob, and the Codex reset watermark
#   quotas-forecast.sh --help           the burn-rate projection: how the
#                                       usage start, the daily rate, and the
#                                       days-left cap are computed

set -uo pipefail

# quota-reader-install-check-v1
SELF_NAME="$(basename "$0")"

# Telemetry logs the script name and the ACTION WORD ONLY, never "$*": the
# arguments carry an account label — the owner's subscription email — and
# script-usage.log is a long-lived plaintext file. Same reasoning as
# ai-quotas-setup.sh.
if [[ "${AI_QUOTAS_CHECK_INSTALL:-}" != 1 ]]; then
  printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$SELF_NAME" "read" \
    2>/dev/null >> "${HOME:-/tmp}/.claude/script-usage.log" || true
fi

# --- help --------------------------------------------------------------------

print_help() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
}

die_usage() {
  echo "${SELF_NAME}: $1" >&2
  echo "Run with --help for usage." >&2
  exit 3
}

die() { # <exit-code> <message>
  echo "${SELF_NAME}: $2" >&2
  exit "$1"
}

warn() { echo "${SELF_NAME}: $1" >&2; }

# --- arg parsing -------------------------------------------------------------

JSON=0
FIVE_HOUR=0
QUIET=0
NO_LAST_KNOWN=0
ACCOUNT_FILTER=""
BROWSER=0
BROWSER_RESULTS=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) print_help; exit 0 ;;
    --json) JSON=1; shift ;;
    --browser) BROWSER=1; shift ;;
    --browser-results) [[ $# -ge 2 && -n "${2:-}" ]] || die_usage "--browser-results requires a private file"; BROWSER_RESULTS="$2"; BROWSER=1; shift 2 ;;
    --five-hour) FIVE_HOUR=1; shift ;;
    --quiet) QUIET=1; shift ;;
    --no-last-known) NO_LAST_KNOWN=1; shift ;;
    --account)
      [[ $# -ge 2 && -n "${2:-}" ]] || die_usage "--account requires a label"
      ACCOUNT_FILTER="$2"; shift 2 ;;
    --account=*) ACCOUNT_FILTER="${1#--account=}"
      [[ -n "$ACCOUNT_FILTER" ]] || die_usage "--account requires a label"
      shift ;;
    *) die_usage "unknown argument: $1" ;;
  esac
done

# Resolve file links as well as directory links. Older macOS readlink has no -f.
SELF_PATH="${BASH_SOURCE[0]}"
SELF_LINKS=0
while [[ -L "$SELF_PATH" ]]; do
  SELF_LINKS=$((SELF_LINKS + 1))
  [[ "$SELF_LINKS" -le 40 ]] || die 5 "too many quota reader symlinks"
  SELF_PARENT="$(cd -P "$(dirname "$SELF_PATH")" && pwd -P)" \
    || die 5 "could not resolve quota reader directory"
  SELF_PATH="$(readlink "$SELF_PATH")" || die 5 "could not resolve quota reader symlink"
  [[ "$SELF_PATH" == /* ]] || SELF_PATH="$SELF_PARENT/$SELF_PATH"
done
SELF_DIR="$(cd -P "$(dirname "$SELF_PATH")" && pwd -P)" \
  || die 5 "could not resolve quota reader directory"

# Require the modules before reading any provider or writing usage history.
for quota_library in "$SELF_DIR/lib/ai-quotas-"{antigravity,claude,codex,cursor,forecast,report}.sh; do
  # shellcheck source=/dev/null
  if [[ ! -f "$quota_library" || ! -r "$quota_library" ]] || ! source "$quota_library" 2>/dev/null; then
    die 5 "required quota library could not load: lib/${quota_library##*/} — install the complete scripts directory or link to the skills worktree"
  fi
done
unset quota_library

# The setup script uses this offline probe before writing a LaunchAgent.
[[ "${AI_QUOTAS_CHECK_INSTALL:-}" != 1 ]] || exit 0

# --- defaults ----------------------------------------------------------------

_HOME="${HOME:-}"
if [[ -z "$_HOME" && -z "${AI_QUOTAS_CONFIG:-}" ]]; then
  die 5 "HOME is unset — set it, or pass AI_QUOTAS_CONFIG"
fi

CONFIG_FILE="${AI_QUOTAS_CONFIG:-${_HOME}/.claude/ai-quotas.json}"
# Empty means "no history this run". Reached only when HOME is unset AND no
# explicit path was given — the same combination read_config tolerates because
# AI_QUOTAS_CONFIG was supplied. Resolving it to `/.claude/…` instead would
# aim every snapshot at the filesystem root and warn once per run about a path
# the caller never chose.
HISTORY_FILE="${AI_QUOTAS_HISTORY:-}"
if [[ -z "$HISTORY_FILE" && -n "$_HOME" ]]; then
  HISTORY_FILE="${_HOME}/.claude/ai-quotas-history.jsonl"
fi
OUTCOMES_FILE=""
[[ -z "$HISTORY_FILE" ]] || OUTCOMES_FILE="${HISTORY_FILE%.jsonl}.outcomes.jsonl"

# `manual` unless this run says otherwise. The flag wins over the environment
# so the LaunchAgent's argv is the readable record of what the job does, and
# an unrecognised AI_QUOTAS_SOURCE is REFUSED rather than written through: a
# history whose `source` holds arbitrary strings cannot answer "when did the
# unattended job last run", which is the one question the footer exists for.
SNAPSHOT_SOURCE="manual"
if [[ -n "${AI_QUOTAS_SOURCE:-}" ]]; then
  case "$AI_QUOTAS_SOURCE" in
    manual|scheduled) SNAPSHOT_SOURCE="$AI_QUOTAS_SOURCE" ;;
    *) warn "ignoring AI_QUOTAS_SOURCE='${AI_QUOTAS_SOURCE}' — expected 'manual' or 'scheduled'; recording this run as manual" ;;
  esac
fi
[[ "$QUIET" -eq 0 ]] || SNAPSHOT_SOURCE="scheduled"
if [[ "$SNAPSHOT_SOURCE" == scheduled ]]; then
  [[ "$BROWSER" -eq 0 ]] || warn "browser flags ignored for unattended snapshot"
  BROWSER=0; BROWSER_RESULTS=""
elif [[ -n "$BROWSER_RESULTS" && -z "$ACCOUNT_FILTER" ]]; then
  die_usage "--browser-results requires --account to resume exactly one account"
fi
PLATFORM="${AI_QUOTAS_PLATFORM:-$(uname -s 2>/dev/null || echo unknown)}"
SECURITY_BIN="${AI_QUOTAS_SECURITY_BIN:-security}"
CURL_BIN="${AI_QUOTAS_CURL_BIN:-curl}"
SQLITE3_BIN="${AI_QUOTAS_SQLITE3_BIN:-sqlite3}"
ANTHROPIC_URL="${AI_QUOTAS_ANTHROPIC_URL:-https://api.anthropic.com/api/oauth/usage}"
CHATGPT_URL="${AI_QUOTAS_CHATGPT_URL:-https://chatgpt.com/backend-api/wham/usage}"
# Both timeouts end up in arithmetic (`[[ -lt ]]`) or in curl's --max-time, and
# an unusable value fails in a way that looks like the thing it bounds: `abc`
# evaluates to 0 in arithmetic context, so the app-server loop never runs a
# single pass and the row reports "did not answer within abcs" — a silent
# degradation to the HTTP fallback, wearing a timeout's clothes. `08` is worse
# still: arithmetic reads a leading zero as octal, `8` is not an octal digit,
# and bash prints its own error. Neither is a real timeout, so refuse the value
# and say so rather than bounding the wait with it.
positive_int_or_default() { # <value> <default> <env-var-name>
  case "$1" in
    "" | *[!0-9]*) ;;   # empty, or not all digits
    0*) ;;              # leading zero: 0 and 00 are not positive, 08 is not octal
    *) printf '%s' "$1"; return 0 ;;   # all digits, starts 1-9, so >= 1
  esac
  warn "$3='$1' is not a positive integer number of seconds — using ${2}s"
  printf '%s' "$2"
}
HTTP_TIMEOUT="$(positive_int_or_default "${AI_QUOTAS_HTTP_TIMEOUT:-15}" 15 AI_QUOTAS_HTTP_TIMEOUT)"
CODEX_TIMEOUT="$(positive_int_or_default "${AI_QUOTAS_CODEX_TIMEOUT:-20}" 20 AI_QUOTAS_CODEX_TIMEOUT)"
SCHEMA_MAJOR="1"
# Last-resort User-Agent version, used only when the `claude` CLI cannot be
# found AND AI_QUOTAS_CLAUDE_VERSION is unset. The endpoint rejects a request
# with no plausible claude-code User-Agent (persistent 429), so sending
# nothing is worse than sending a stale number — and when a 429 does come
# back on this fallback, the row's note names the unresolved version as the
# first thing to check.
CLAUDE_UA_FALLBACK="0.0.0"

command -v jq >/dev/null 2>&1 || die 5 "'jq' not found on PATH"

TMP="$(mktemp -d)" || die 5 "could not create a temp directory"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT
ROWS="$TMP/rows.jsonl"
: > "$ROWS"
OUTCOMES_RUN="$TMP/outcomes.jsonl"
RELIABILITY="$TMP/reliability.json"
: > "$OUTCOMES_RUN"
printf '[]' > "$RELIABILITY"
OUTCOME_STATUS=""
OUTCOME_SOURCE=""
OUTCOME_ERROR_CLASS=""
OUTCOME_USABLE=0

# Only constants and structured numeric codes enter the outcome ledger. Never
# infer an error class from a response body, diagnostic, path, or credential.
set_outcome() { # <status> <source> <fixed-error-class>
  case "$1" in ok|logged_out|unreadable|rate_limited|timeout|parse_error) OUTCOME_STATUS="$1" ;; *) OUTCOME_STATUS="unreadable" ;; esac
  OUTCOME_SOURCE="$2"
  OUTCOME_ERROR_CLASS="$3"
}

transport_outcome() { # <curl-exit> <source>
  if [[ "$1" == "28" ]]; then set_outcome timeout "$2" curl_28
  else set_outcome unreadable "$2" "curl_${1}"; fi
}


# The two local CLI probes below (`claude --version`, `codex login status`)
# are cheap in I/O terms and still unbounded in wall-clock terms, which is
# exactly the shape issue #1363 was about. Sourcing the shared bound is not
# fatal if it is missing — the report degrades to unbounded probes and says
# so once — because a missing sibling library must not turn a read-only
# report into an error.
BOUNDED=0
if [[ -r "$SELF_DIR/lib/bounded-run.sh" ]]; then
  # shellcheck source=./lib/bounded-run.sh
  if source "$SELF_DIR/lib/bounded-run.sh" 2>/dev/null; then
    BOUNDED=1
    CAPTURE="$TMP/bounded.out"
    CAPTURE_ERR="$TMP/bounded.err"
  fi
fi
if [[ "$BOUNDED" -eq 0 ]]; then
  warn "DEGRADED: lib/bounded-run.sh unavailable — local CLI probes run without a wall-clock bound"
fi

# Runs a local CLI probe with a bound when one is available. stdout of the
# probe lands in PROBE_OUT; the return value is the probe's own status.
PROBE_OUT=""
probe() { # <secs> <command> [args…]
  local secs="$1"; shift
  local rc=0
  PROBE_OUT=""
  if [[ "$BOUNDED" -eq 1 ]]; then
    # Never inside $( ): a subshell would discard BOUNDED_TIMED_OUT and the
    # capture handover along with it.
    run_bounded "$secs" "$@" || rc=$?
    PROBE_OUT="$(cat "$CAPTURE" 2>/dev/null || true)"
  else
    PROBE_OUT="$("$@" 2>/dev/null)" || rc=$?
  fi
  return "$rc"
}

# --- registry ----------------------------------------------------------------

# The result comes back in a GLOBAL, and the function is called bare — never
# through `$(…)`. Command substitution runs it in a subshell, where every
# `die 5` below exits that subshell only: the parent would carry on with an
# empty config, count zero accounts, and print "No accounts registered yet"
# with exit 0. A refusal that reports success is worse than no check at all.
CONFIG=""

read_config() {
  CONFIG=""
  if [[ ! -e "$CONFIG_FILE" ]]; then
    CONFIG='{"schema_version":"1.0","accounts":[]}'
    return 0
  fi
  [[ -r "$CONFIG_FILE" ]] || die 5 "registry not readable: $CONFIG_FILE"
  local raw
  raw="$(cat "$CONFIG_FILE")" || die 5 "could not read registry: $CONFIG_FILE"
  # Structural check only, and deliberately the same shape ai-quotas-setup.sh
  # enforces on write: a row whose profile_dir reads back as the string
  # "null" would be handed to CODEX_HOME and to the Keychain lookup, and the
  # report would blame the account for a broken config.
  printf '%s' "$raw" | jq -e '
      type == "object"
      and (.accounts | type == "array")
      and ((.source_failure_threshold // 3) | type == "number" and . >= 1 and . == floor)
      and (.accounts | all((.sources == null) or
             (.sources | type == "array" and length > 0 and all(type == "string" and test("^[a-z][a-z0-9_-]{0,39}$")))))
      and (.accounts | all(
            type == "object"
            and (.provider    | type == "string" and length > 0)
            and (.label       | type == "string" and length > 0)
            and (.profile_dir | type == "string" and length > 0)
            # credential_ref is optional, but when present it must be the
            # object the Keychain lookup indexes. A string here makes that
            # lookup a jq type error, the service reads back empty, and the row
            # says `needs-login` — blaming the ACCOUNT for a broken REGISTRY,
            # which is the exact confusion the checks above exist to prevent.
            and ((.credential_ref | type) as $t
                 | $t == "null"
                   or ($t == "object"
                       and (.credential_ref.service
                            | . == null or (type == "string" and length > 0))))))' >/dev/null 2>&1 \
    || die 5 "registry is not valid ai-quotas JSON — every account needs a non-empty string provider, label, and profile_dir, and any credential_ref must be an object whose service (if present) is a non-empty string: $CONFIG_FILE"
  local found_major
  found_major="$(printf '%s' "$raw" | jq -r '(.schema_version // "1.0") | tostring | split(".")[0]')"
  if [[ "$found_major" != "$SCHEMA_MAJOR" ]]; then
    die 5 "registry schema_version is v${found_major}.x but this reader understands v${SCHEMA_MAJOR}.x — refusing to guess at $CONFIG_FILE"
  fi
  CONFIG="$raw"
}

# --- time --------------------------------------------------------------------

# The override is validated, not trusted: a non-numeric AI_QUOTAS_NOW would
# reach `(( e - NOW ))`, where bash errors and the arithmetic yields 0 — so
# every reset would read as already elapsed and every row would say `reset`.
# A bad override falls back to the real clock and says so once.
#
# NAMED `report_now_epoch`, NOT `now_epoch`. lib/bounded-run.sh — sourced
# above — exports its own `now_epoch`, and a function defined here after the
# source silently REPLACES it for the rest of the run. That is not a style
# point: bounded-run.sh reads the clock twice to decide whether a child has
# run past its bound, so a frozen AI_QUOTAS_NOW would make both reads equal,
# `now - start` permanently 0, and EVERY wall-clock bound in this script
# vanish — under the test suite, which is exactly where the bounds are
# asserted. A collision between a sourced library and its caller has no
# symptom until the day something hangs.
report_now_epoch() {
  if [[ -n "${AI_QUOTAS_NOW:-}" ]]; then
    if [[ "$AI_QUOTAS_NOW" =~ ^[0-9]+$ ]]; then printf '%s' "$AI_QUOTAS_NOW"; return 0; fi
    warn "ignoring AI_QUOTAS_NOW='${AI_QUOTAS_NOW}' — not epoch seconds; using the real clock"
  fi
  date -u +%s
}

NOW="$(report_now_epoch)"
# The clock is load-bearing for every countdown; without it the reader would
# quietly report `reset` for everything.
[[ "$NOW" =~ ^[0-9]+$ ]] || die 5 "could not read the current time from date(1)"

# Select operation capabilities once; unsupported tools remain explicit unknowns.
QUOTA_DATE_DIALECT=unavailable
if [[ -r "$SELF_DIR/lib/quota-date.sh" ]] && source "$SELF_DIR/lib/quota-date.sh"; then
  QUOTA_DATE_DIALECT=$(quota_date_detect) || QUOTA_DATE_DIALECT=unavailable
fi
if [[ "$QUOTA_DATE_DIALECT" == unavailable ]]; then
  warn "DEGRADED: quota date operations unavailable — reset dates/weekday or calendar validation may be unknown"
fi

# ISO-8601 (…Z or with an offset) → epoch seconds. Empty output means "not
# parseable", which callers render as `-` rather than as a reset that has
# already happened.
iso_to_epoch() { # <iso>
  [[ "$QUOTA_DATE_DIALECT" != unavailable ]] || return 0
  quota_date_iso "$QUOTA_DATE_DIALECT" "${1:-}" || true
}

epoch_to_et() { # <epoch>
  [[ "$QUOTA_DATE_DIALECT" != unavailable ]] || return 0
  quota_date_format "$QUOTA_DATE_DIALECT" "${1:-}" '+%a %b %-d %-I:%M %p %Z' America/New_York || true
}

# `Thu 8:00 PM` — the same instant, for the table (#1701). The date is dropped
# because the IN countdown beside it already says how far away it is, and the
# zone because the column heading says ET; what a reader needs from that cell
# is which day and what time. The full string is still on every --json row.
epoch_to_et_short() { # <epoch>
  [[ "$QUOTA_DATE_DIALECT" != unavailable ]] || return 0
  quota_date_format "$QUOTA_DATE_DIALECT" "${1:-}" '+%a %-I:%M %p' America/New_York || true
}

# `Nov 6 6:31 PM ET` — a deadline as an instant (#1862). The provider states the
# expiry to the second, and on a credit's last day the hour decides whether it
# can still be used, so a bare date would mislead. The zone is spelled out
# because this cell, unlike the RESETS column, has no ET heading.
epoch_to_et_datetime_short() { # <epoch>
  local e="${1:-}"
  [[ -n "$e" && "$e" =~ ^[0-9]+$ ]] || return 0
  [[ "$QUOTA_DATE_DIALECT" != unavailable ]] || return 0
  quota_date_format "$QUOTA_DATE_DIALECT" "$e" '+%b %-d %-I:%M %p ET' America/New_York || true
}

# `{"window_start_epoch": N}` merged into a provider's extra object, or that
# object unchanged when this row has no window to place. Both arguments must be
# plain integers: a reset this reader could not parse, or a duration the
# payload did not report, means the window START is unknown — and a projection
# over a window nobody established is a guess dressed as a measurement.
with_window_start() { # <extra-json> <resets_epoch|""> <span_seconds|"">
  local extra="${1:-}" resets="${2:-}" span="${3:-}" start
  # An empty or non-object extra becomes `{}` rather than reaching jq as one:
  # a merge onto a value that is not an object aborts the program, and an
  # aborted jq here would cost the row its window start AND every field the
  # caller had already put in that object.
  [[ -n "$extra" ]] || extra="{}"
  printf '%s' "$extra" | jq -e 'type == "object"' >/dev/null 2>&1 || extra="{}"
  if [[ ! "$resets" =~ ^[0-9]+$ || ! "$span" =~ ^[0-9]+$ || "$span" -eq 0 ]]; then
    printf '%s' "$extra"; return 0
  fi
  start=$(( resets - span ))
  # A window whose start lands at or before the epoch is not a window; it is
  # arithmetic on a reset time this reader misread.
  if [[ "$start" -le 0 ]]; then printf '%s' "$extra"; return 0; fi
  printf '%s' "$extra" | jq -c --argjson ws "$start" '. + {window_start_epoch: $ws}' 2>/dev/null \
    || printf '%s' "$extra"
}

# "in 2d 4h" / "in 4h 12m" / "in 37m" / "reset" once the moment has passed.
# A reset timestamp as either provider may report it — epoch seconds today,
# an ISO-8601 string if either payload ever changes shape — reduced to epoch
# seconds, or to nothing when it is neither.
to_epoch_maybe() { # <value>
  local v="${1:-}"
  [[ -n "$v" && "$v" != "null" ]] || return 0
  if [[ "$v" =~ ^[0-9]+$ ]]; then printf '%s' "$v"; return 0; fi
  iso_to_epoch "$v"
}

countdown() { # <epoch>
  local e="${1:-}" delta d h m
  [[ -n "$e" && "$e" != "null" ]] || return 0
  delta=$(( e - NOW ))
  if [[ "$delta" -le 0 ]]; then printf 'reset'; return 0; fi
  d=$(( delta / 86400 ))
  h=$(( (delta % 86400) / 3600 ))
  m=$(( (delta % 3600) / 60 ))
  if [[ "$d" -gt 0 ]]; then printf 'in %dd %dh' "$d" "$h"
  elif [[ "$h" -gt 0 ]]; then printf 'in %dh %dm' "$h" "$m"
  else printf 'in %dm' "$m"; fi
}

# --- row model ---------------------------------------------------------------
# One shape for every provider. #1668's cursor reader added its fields through
# the optional extra-JSON argument below rather than a second renderer, and
# #1669's overage column lands the same way.

# Every numeric conversion below is guarded. A bare `tonumber` on an
# unexpected value — a percentage that arrived as "64%", a reset that arrived
# as an ISO string — aborts jq, and an aborted jq writes NO ROW: the account
# would vanish from a report whose entire promise is that every account gets
# one. A value this reader cannot turn into a number becomes `null`, which
# the table renders as `-` and nobody mistakes for zero usage.
# The nickname of the account currently being read (#1700). A GLOBAL rather
# than a twelfth positional argument: every provider path calls emit_row from
# several places, some of them error paths, and threading one more argument
# through all of them is how a `needs-login` row ends up as the only row in
# the table with no nickname. The main loop sets it once per account and
# clears it, so a row emitted outside that loop simply has none.
ROW_NICKNAME=""

emit_row() { # <provider> <label> <email> <window> <used_pct|""> <resets_epoch|""> <status> <detail> <source> <plan> [<extra-json>]
  local used="${5:-}" resets="${6:-}"
  local outcome_source="${9:-}"
  if [[ -z "$outcome_source" ]]; then
    case "$1:$7" in
      claude:needs-login|codex:needs-login) outcome_source="credential-store" ;;
      claude:*) outcome_source="oauth-usage" ;;
      codex:*) outcome_source="app-server" ;;
      cursor:*) outcome_source="ide-token" ;;
      antigravity:*) outcome_source="backend" ;;
    esac
  fi
  if [[ "$7" == "ok" ]]; then
    # An account succeeds if at least one window supplies a usable figure.
    # In particular, the intentional empty Codex short-window placeholder
    # cannot turn an otherwise unreadable account into a successful read.
    if [[ -n "$used" ]] && printf '%s' "$used" | jq -e 'type == "number" and (isinfinite | not) and (isnan | not)' >/dev/null 2>&1; then
      OUTCOME_USABLE=1
      set_outcome ok "$outcome_source" ""
    elif [[ "$OUTCOME_USABLE" -eq 0 ]]; then
      set_outcome parse_error "$outcome_source" invalid_usage
    fi
  elif [[ -z "$OUTCOME_STATUS" ]]; then
    case "$7" in
      needs-login) set_outcome logged_out "$outcome_source" credential_unavailable ;;
      rate-limited) set_outcome rate_limited "$outcome_source" http_429 ;;
      unreadable) set_outcome parse_error "$outcome_source" response_shape ;;
      *) set_outcome unreadable "$outcome_source" reader_unavailable ;;
    esac
  fi
  # Optional 11th argument: a JSON OBJECT merged over the base row, which is
  # how a provider adds a field without forking the renderer (the cursor pool
  # rows use it, and #1669's overage column will). Validated here rather than
  # trusted: a malformed value would abort jq, and an aborted jq writes no
  # row at all — the account would vanish from a report whose whole promise
  # is one row per account.
  local extra="{}"
  if [[ $# -ge 11 && -n "${11:-}" ]]; then
    if printf '%s' "${11}" | jq -e 'type == "object"' >/dev/null 2>&1; then
      extra="${11}"
    else
      warn "internal defect: ignoring a non-object extra field set on the $1 row for ${2}"
    fi
  fi
  # `account_label`, not `label`: `label` is a jq KEYWORD (`label $out | …`), and
  # while jq 1.7 accepts it after `$`, nothing in this repo pins a jq version —
  # the dependency list says "jq". A keyword-named binding is free to rename and
  # not worth betting every row on.
  #
  # The append is checked. Every provider path funnels through here, so a jq
  # program that fails to build a row would otherwise leave `$ROWS` empty and
  # the run would still exit 0 — an empty table, or `[]` under --json, reported
  # as a successful read. That is the report saying "no accounts" when it means
  # "I could not build a row", which is the one thing a display-only tool must
  # never do.
  #
  # Built into a file rather than a `$(…)` capture: bash 3.2 — the fleet's
  # primary shell — scans command substitutions by counting parens, and this jq
  # program is full of them.
  local rowf="$TMP/row.json"
  : > "$rowf"
  jq -nc \
    --arg provider "$1" --arg account_label "$2" --arg email "$3" --arg window "$4" \
    --arg used "$used" --arg resets "$resets" \
    --arg status "$7" --arg detail "${8:-}" --arg source "${9:-}" --arg plan "${10:-${ROW_PLAN_DEFAULT:-}}" \
    --arg nickname "$ROW_NICKNAME" \
    --arg et "$(epoch_to_et "$resets")" --arg et_short "$(epoch_to_et_short "$resets")" \
    --arg in "$(countdown "$resets")" \
    --argjson extra "$extra" \
    '{provider: $provider,
      label: $account_label,
      # The short name the owner chose, or null. Declared on every row like
      # every other optional field, so `.nickname // .reported_email` is a
      # complete rule for "what do I call this account" and no consumer has
      # to test whether the key is there.
      nickname: (if $nickname == "" then null else $nickname end),
      reported_email: (if $email == "" then $account_label else $email end),
      window: $window,
      used_pct: (if $used == "" then null else (try ($used | tonumber) catch null) end),
      remaining_pct: (if $used == "" then null
                      else ((try ($used | tonumber) catch null) | if . == null then null else 100 - . end) end),
      resets_at_epoch: (if $resets == "" then null else (try ($resets | tonumber) catch null) end),
      resets_at_et: (if $et == "" then null else $et end),
      # The same instant, collapsed to weekday and time (#1701). The table
      # shows this one: three new projection columns had to come from
      # somewhere, and `Thu Sep 10 8:00 PM EDT` spends eleven columns saying
      # what `Thu 8:00 PM` says, with the countdown beside it and the zone in
      # the column heading. The FULL string stays on every --json row, because
      # narrowing a display is not a reason to take a field away from a
      # consumer that already reads it.
      resets_at_et_short: (if $et_short == "" then null else $et_short end),
      countdown: (if $in == "" then null else $in end),
      status: $status,
      detail: $detail,
      source: (if $source == "" then null else $source end),
      plan: (if $plan == "" then null else $plan end),
      # Declared on EVERY row, null where the provider has no such notion, so
      # --json has one shape whatever produced it. A consumer forced to test
      # whether a key exists before reading it is a consumer that will
      # eventually read a partial row as a complete one.
      pool: null,
      used_usd: null,
      included_usd: null,
      plan_used_usd: null,
      plan_included_usd: null,
      # #1669. `overage` is filled in AFTER every row is built, by
      # quotas-cheapest-next.sh, because the price of continuing is a property
      # of the provider and the reset watermark rather than of this read — and
      # declaring it here means a run where that helper is unavailable still
      # emits the same keys, with `null` where the price would be. The two
      # spend-limit fields carry the Cursor on-demand block
      # (`spendLimitUsage`), and are null on every other provider.
      overage: null,
      spend_limit_used_usd: null,
      spend_limit_usd: null,
      spend_limit_unlimited: null,
      # #1870. Whether the account behind a browser observation was tied to the
      # expected account (false: the page showed no email). Null where it does not apply.
      identity_verified: null,
      # The two speculative Codex live figures. `codex_live_overage` DROPS a
      # key it could not read as a plain number, so without these defaults the
      # field would be present on some Codex rows and absent on every other
      # row — exactly the "test whether the key exists before reading it"
      # shape the note above exists to prevent.
      free_resets_remaining: null,
      credits_remaining_usd: null,
      # #1862. The soonest expiry among the reset credits that are still
      # available, and the same instant as an Eastern date and time.
      free_reset_expires_epoch: null,
      free_reset_expires_et_short: null,
      # #1701. `window_start_epoch` is the one figure only the PROVIDER PATH
      # knows — a Claude week is `resets_at - 7 days`, a Codex window is
      # `resets_at - windowDurationMins`, a Cursor cycle starts where the
      # dashboard says — so each path supplies it through the extra object and
      # this default covers every row that has no window to place.
      window_start_epoch: null,
      # The projection itself is filled in AFTER every row is built, by
      # quotas-forecast.sh, for the same reason `overage` is: it is a property
      # of the recorded history rather than of this read. Declaring the fields
      # here is what makes a run where that helper is unavailable emit the same
      # keys, with `null` where a pace would be — never a row missing a key a
      # consumer was told to expect.
      usage_start_epoch: null,
      usage_start_is_floor: null,
      usage_start_day: null,
      usage_start_display: null,
      pct_per_day: null,
      days_left: null,
      days_left_note: null,
      # #2280, #2515. The saved reading for a window whose live read failed.
      # Set only on derived rows by apply_last_known; `used_pct` stays null
      # on every such row, so a saved figure is never read as live usage.
      last_known_used_pct: null,
      last_known_at_epoch: null,
      last_known_at_et: null,
      last_known_source: null,
      last_known_resets_at_epoch: null,
      last_known_resets_et: null,
      last_known_expired: null,
      # #2406. The ONE field a provider sets when its figure was NOT read in
      # this run: the epoch the figure was actually read. Left null, the figure
      # counts as live only when `source` is a live read. stamp_fetched_field
      # turns it into fetched_at / fetched / fetched_display.
      fetched_at_epoch: null,
      # #2409, #2408, #2415. Account-level figures, declared on EVERY row (null where
      # the provider did not report them, never zero) so --json has one shape. Paid
      # usage: `paid_enabled` true/false only when the provider said so, the cap in
      # dollars (or `paid_cap_unlimited` true for no cap), the dollars spent this
      # period, the currency, the period and when the figures were read. Resets:
      # how many limit resets are available (0 only when the provider said none) and
      # each one kind and expiry. Top tier: the own label the provider gives the model
      # with a separate allowance and the percent of it used. `account_primary`
      # (set after every row exists) marks the row of the account that carries
      # these values in the table; the others repeat them in JSON only.
      paid_enabled: null,
      paid_cap_usd: null,
      paid_cap_unlimited: null,
      paid_spent_usd: null,
      paid_currency: null,
      paid_period: null,
      paid_read_at_epoch: null,
      limit_resets_available: null,
      limit_resets: null,
      top_label: null,
      top_used_pct: null,
      top_resets_at_epoch: null,
      account_primary: null}
     + $extra' > "$rowf" 2>/dev/null
  if [[ ! -s "$rowf" ]]; then
    ROW_BUILD_FAILURES=$(( ROW_BUILD_FAILURES + 1 ))
    warn "internal defect: could not build the $1 row for ${2} — this account is missing from the report"
    return 1
  fi
  cat "$rowf" >> "$ROWS"
}

# The one-line CLI sign-in step. `agent` is the current entry point. The
# backward-compatible alias is used only when it is the binary on PATH.
cursor_cli_login_step() {
  if ! command -v agent >/dev/null 2>&1 && command -v cursor-agent >/dev/null 2>&1; then
    printf 'Run `cursor-agent login` in a terminal, then rerun /quotas'
  else
    printf 'Run `agent login` in a terminal, then rerun /quotas'
  fi
}

relogin_hint() { # <provider> <label>
  local quoted
  quoted="$(jq -nr --arg value "$2" '$value | if test("^[A-Za-z0-9@._+%-]+$") then . else @sh end')"
  [[ "$2" != -* ]] || quoted="-- $quoted"
  printf '/quotas-setup relogin %s %s' "$quoted" "$1"
}

# Ordered acquisition sources. Browser is activated only by an explicit agent run.
effective_sources() { # <provider> <account-index>
  printf '%s' "$CONFIG" | jq -r --arg p "$1" --argjson i "$2" '
    .accounts[$i].sources // (if $p == "claude" then ["oauth-usage","browser"]
      elif $p == "codex" then ["app-server","http"]
      elif $p == "antigravity" then ["backend","terminal","observation"] else ["cli","ide-token","browser"] end) | .[]'
}

# Shared mapping from a browser observation's fixed error class to a row and
# a ledger outcome (#2299: the same classes serve Cursor and Claude).
browser_failure_row() { # <provider> <label> <email> <window> <result-json>
  local provider="$1" label="$2" email="$3" window="$4" result="$5"
  local error_class detail outcome_status=unreadable
  error_class="$(printf '%s' "$result" | jq -r '.error_class' 2>/dev/null)" || error_class=""
  case "$error_class" in
    browser_launch_failed) detail="browser bridge could not launch" ;;
    browser_connection_unavailable) detail="browser connection unavailable" ;;
    browser_tool_denied) detail="browser tool denied by the read-only guard" ;;
    browser_tab_create_failed) detail="browser owned-tab creation failed" ;;
    browser_destination_unverified) detail="browser owned-tab destination could not be verified" ;;
    browser_observation_rejected) detail="browser observation rejected" ;;
    browser_read_unverified) detail="browser page read could not be verified" ;;
    browser_timeout) detail="browser bridge reached its outer timeout"; outcome_status=timeout ;;
    *) error_class=browser_stage_unknown; detail="browser unavailable; failure stage unknown" ;;
  esac
  set_outcome "$outcome_status" browser "$error_class"
  emit_row "$provider" "$label" "$email" "$window" "" "" unreadable "$detail" browser ""
}

# The expected identity for a Claude observation (#2299). The profile's own
# oauthAccount.emailAddress is the independent evidence; an email-shaped label
# is the fallback. Two different emails mean the identity is unknown, and an
# empty answer makes the reader reject any observation (fail closed).
claude_expected_email() { # <label> <profile_dir>
  local label="$1" dir="$2" profile="" from_label="" re='^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
  if [[ -n "$dir" && -f "$dir/.claude.json" && ! -L "$dir/.claude.json" ]]; then
    profile="$(jq -r '.oauthAccount.emailAddress // empty' "$dir/.claude.json" 2>/dev/null || true)"
  fi
  [[ ! "$label" =~ $re ]] || from_label="$label"
  if [[ -n "$profile" && -n "$from_label" ]]; then
    if [[ "$(printf '%s' "$profile" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$from_label" | tr '[:upper:]' '[:lower:]')" ]]; then
      return 0
    fi
  fi
  if [[ -n "$profile" ]]; then printf '%s' "$profile"; else printf '%s' "$from_label"; fi
}

# The organization ID the profile records (#2337), read like the email above: a
# symlinked or missing profile file yields nothing, so an observation carrying an
# organization ID is then rejected rather than trusted.
claude_expected_org() { # <profile_dir>
  local dir="$1" org=""
  if [[ -n "$dir" && -f "$dir/.claude.json" && ! -L "$dir/.claude.json" ]]; then
    org="$(jq -r '.oauthAccount.organizationUuid // empty' "$dir/.claude.json" 2>/dev/null || true)"
  fi
  printf '%s' "$org"
}

# #2406. A browser observation is a file an agent saved earlier, so its figure
# was read at the observation's own capture time, not by this request. Stamp that
# time onto the row's `extra`; with no usable capture time the row gets none and
# the FETCHED column stays blank rather than claiming `now`.
browser_fetched_extra() { # <extra-json> <validated-observation-json>
  local extra="$1" obs="$2" e
  e="$(printf '%s' "$obs" | jq -r '.observed_at_epoch | if type == "number" and . >= 0 and . <= 253402300799 then floor else empty end' 2>/dev/null || true)"
  if [[ "$e" =~ ^[0-9]+$ ]]; then
    printf '%s' "$extra" | jq -c --argjson e "$e" '. + {fetched_at_epoch: $e}'
  else
    printf '%s' "$extra"
  fi
}

# The account-level fields a Claude observation carries (#2409, #2408, #2415): paid
# usage, limit resets and the top model's allowance. Only what the page showed is
# set; an absent block leaves its fields out, never zero.
claude_browser_account_extra() { # <validated-observation-json>
  printf '%s' "$1" | jq -c --argjson now "${NOW:-0}" '
    (.observed_at_epoch | if type == "number" then floor else null end) as $at
    | def keep: with_entries(select(.value != null));
    ((.extra_usage // null) | if . == null then {}
       else {paid_enabled: .enabled, paid_cap_usd: .monthly_limit_usd, paid_spent_usd: .spent_usd,
             paid_currency: (if .monthly_limit_usd != null or .spent_usd != null then "USD" else null end),
             paid_period: "monthly", paid_read_at_epoch: $at} | keep end)
    + ((.limit_resets // null) | if . == null then {}
       else {limit_resets_available: .count,
             limit_resets: (if (.items | type) == "array" and (.items | length) > 0
                             then [.items[] | .expires_at_epoch |= floor] else null end)} | keep end)
    + ((.top_model // null) | if . == null or ((.resets_at_epoch | type) == "number" and .resets_at_epoch <= $now) then {}
       else {top_label: .label, top_used_pct: .used_pct, top_resets_at_epoch: (.resets_at_epoch | if type == "number" then floor else null end)} | keep end)' 2>/dev/null || printf '{}'
}

# Claude browser source (#2299). Observation-only: the agent reads the
# claude.ai usage page with its own browser tools and passes the result file
# through --browser-results. The reader never opens a page for Claude.
read_claude_browser() { # <label> <profile_dir>
  local label="$1" dir="$2" expected expected_org result status email row used reset window span extra emitted=0
  if [[ -z "$BROWSER_RESULTS" ]]; then
    set_outcome unreadable browser browser_agent_observation_required
    emit_row claude "$label" "" "7-day" "" "" unreadable \
      "browser fallback needs an agent-collected claude.ai usage observation; not attempted by plain --browser" browser ""
    return 0
  fi
  expected="$(claude_expected_email "$label" "$dir")"
  expected_org="$(claude_expected_org "$dir")"
  result="$(python3 "$SELF_DIR/lib/quotas-browser.py" "$BROWSER_RESULTS" "$label" "$expected" "$NOW" "" claude "$expected_org" 2>/dev/null)"
  status="$(printf '%s' "$result" | jq -r '.status' 2>/dev/null)" || status=""
  if [[ "$status" != "ok" ]]; then
    if [[ "$status" == "logged_out" ]]; then
      set_outcome logged_out browser browser_logged_out
      emit_row claude "$label" "$expected" "7-day" "" "" needs-login "browser is logged out; sign in yourself" browser ""
    else
      browser_failure_row claude "$label" "$expected" "7-day" "$result"
    fi
    return 0
  fi
  email="$(printf '%s' "$result" | jq -r '.email')"
  while IFS= read -r row; do
    window="$(printf '%s' "$row" | jq -r '.window')"
    # The five-hour row follows the OAuth convention: shown only with --five-hour.
    [[ "$window" != "5-hour" || "$FIVE_HOUR" -eq 1 ]] || continue
    used="$(printf '%s' "$row" | jq -r '.used_pct // empty')"
    reset="$(printf '%s' "$row" | jq -r '.resets_at_epoch | if type == "number" and . <= 253402300799 then floor else empty end')"
    if [[ -z "$used" ]]; then
      # One window unread on the page: report it unreadable, never as an invented figure.
      # The account-level values belong to the account, not to this window, so an
      # unreadable window still carries them (the table shows them once per account).
      emit_row claude "$label" "$email" "$window" "" "$reset" unreadable "window not shown on the observed page" browser "" \
        "$(claude_browser_account_extra "$result")"
      emitted=1
      continue
    fi
    span=604800
    [[ "$window" != "5-hour" ]] || span=18000
    extra="$(with_window_start "{}" "$reset" "$span")"
    extra="$(browser_fetched_extra "$extra" "$result")"
    extra="$(printf '%s' "$extra" | jq -c --argjson a "$(claude_browser_account_extra "$result")" '. + $a')"
    emit_row claude "$label" "$email" "$window" "$used" "$reset" ok \
      "browser observation; account verified" browser "" "$extra"
    emitted=1
  done < <(printf '%s' "$result" | jq -c '.rows[]')
  # The fallback only when no row at all was emitted, so the account never vanishes
  # and a window already reported unreadable is not duplicated.
  if [[ "$emitted" -eq 0 ]]; then
    emit_row claude "$label" "$email" "7-day" "" "" unreadable "browser observation carried no figure to show" browser ""
  fi
}

# The start of a monthly cycle that resets at <epoch>: the same day and time one calendar
# month earlier (UTC), never "reset minus 30 days". A day the earlier month lacks (Mar 31)
# falls back to that month's last day, validated through the quota date helper. Prints
# nothing when the instant cannot be placed, so the row keeps a null window start (#1870).
monthly_cycle_start() { # <resets_epoch>
  local reset="${1:-}" iso y m d t pm py cand start
  [[ "$reset" =~ ^[0-9]+$ && "$QUOTA_DATE_DIALECT" != unavailable ]] || return 0
  iso="$(quota_date_format "$QUOTA_DATE_DIALECT" "$reset" '+%Y-%m-%dT%H:%M:%SZ' UTC)" || return 0
  y="${iso:0:4}"; m="${iso:5:2}"; d="${iso:8:2}"; t="${iso:11:8}"
  py=$((10#$y)); pm=$((10#$m - 1)); d=$((10#$d))
  if [[ "$pm" -eq 0 ]]; then pm=12; py=$((py - 1)); fi
  # Day 28 exists in every month, so this loop always returns.
  while [[ "$d" -ge 28 ]]; do
    printf -v cand '%04d-%02d-%02d' "$py" "$pm" "$d"
    if quota_date_calendar "$QUOTA_DATE_DIALECT" "$cand" >/dev/null 2>&1; then
      start="$(quota_date_iso "$QUOTA_DATE_DIALECT" "${cand}T${t}Z")" || return 0
      if [[ "$start" =~ ^[0-9]+$ && "$start" -gt 0 && "$start" -lt "$reset" ]]; then printf '%s' "$start"; fi
      return 0
    fi
    d=$((d - 1))
  done
  return 0
}

read_cursor_browser() { # <label>
  local label="$1" email="$CURSOR_EMAIL" result row used reset window db browser_cli status error_class detail outcome_status
  if [[ -z "$email" ]]; then
    db="$(cursor_state_db)"
    [[ ! -f "$db" ]] || email="$(cursor_cached_email "$db")"
  fi
  [[ -n "$email" || "$label" != *@* ]] || email="$label"
  local identity_note="account not verified" identity_verified="false"
  browser_cli="${AI_QUOTAS_BROWSER_CLI:-}"
  [[ -n "$browser_cli" ]] || browser_cli="$(claude_bin || true)"
  result="$(python3 "$SELF_DIR/lib/quotas-browser.py" "$BROWSER_RESULTS" "$label" "$email" "$NOW" "$browser_cli" 2>/dev/null)"
  status="$(printf '%s' "$result" | jq -r '.status' 2>/dev/null)" || status=""
  if [[ "$status" != "ok" ]]; then
    if [[ "$status" == "logged_out" ]]; then
      set_outcome logged_out browser browser_logged_out
      emit_row cursor "$label" "$email" "$CURSOR_WINDOW" "" "" needs-login "browser is logged out; sign in yourself" browser ""
    else
      browser_failure_row cursor "$label" "$email" "$CURSOR_WINDOW" "$result"
    fi
    return 0
  fi
  # Spending-page fields (#1870): plan, on-demand dollars and limit, and the cycle reset
  # date. All optional in the observation; an absent one stays null, never zero.
  local spend plan_name cycle_start
  # Cursor's dashboard shows no account email (#1870), so the observation may carry none. The
  # figures still show, marked unverified in the detail and in identity_verified.
  if [[ "$(printf '%s' "$result" | jq -r '.identity_verified // false' 2>/dev/null)" == "true" ]]; then
    identity_note="account verified"; identity_verified="true"
  fi
  spend="$(printf '%s' "$result" | jq -c '{plan: (.plan // ""), used: .on_demand_used_usd, limit: .on_demand_limit_usd,
    unlimited: (.on_demand_unlimited // false), cycle_reset: .cycle_resets_at_epoch}' 2>/dev/null || printf '{}')"
  [[ -n "$spend" ]] || spend='{}'
  plan_name="$(printf '%s' "$spend" | jq -r '.plan // ""' 2>/dev/null || true)"
  while IFS= read -r row; do
    used="$(printf '%s' "$row" | jq -r '.used_pct // empty')"
    reset="$(printf '%s' "$row" | jq -r --argjson s "$spend" '(.resets_at_epoch // $s.cycle_reset) | if type == "number" and . <= 253402300799 then floor else empty end')"
    window="$(printf '%s' "$row" | jq -r '.window')"
    cycle_start="$(monthly_cycle_start "$reset")"
    emit_row cursor "$label" "$(printf '%s' "$result" | jq -r '.email // ""')" "$CURSOR_WINDOW" "$used" "$reset" ok \
      "browser observation; $identity_note" browser "$plan_name" \
      "$(browser_fetched_extra "$(jq -nc --arg pool "$window" --arg ws "$cycle_start" --argjson s "$spend" --argjson iv "$identity_verified" '{identity_verified:$iv,pool:$pool,window_start_epoch:(if $ws == "" then null else ($ws | tonumber) end),plan_used_usd:null,plan_included_usd:null,
        spend_limit_used_usd:($s.used // null),spend_limit_usd:($s.limit // null),spend_limit_unlimited:(($s.unlimited // false) | if . then true else null end)}')" "$result")"
  done < <(printf '%s' "$result" | jq -c '.rows[]')
}

read_source_chain() { # <provider> <label> <dir> <service> <index>
  local provider="$1" label="$2" dir="$3" service="$4" index="$5"
  local real_rows="$ROWS" attempts="$TMP/source-attempts.jsonl" last_rows="$TMP/source-last.jsonl"
  local source skip last_skip="" last_skip_source="" last_index=-1 count=0 success=0
  [[ "$provider" != cursor ]] || CURSOR_EMAIL=""
  SOURCE_WHY=""; : > "$attempts"; : > "$last_rows"
  # Source names stay on the loop's stdin, as they always did; the caller's own stdin is kept on fd 9 for the
  # terminal source alone (Issue #2466).
  exec 9<&0
  while IFS= read -r source; do
    # A result resumes at browser, so the earlier primary failure is not repeated.
    [[ -z "$BROWSER_RESULTS" || "$source" == "browser" || "$success" -eq 2 ]] || continue
    [[ -z "$BROWSER_RESULTS" || "$source" != "browser" ]] || success=2
    ROWS="$TMP/source-rows.jsonl"; : > "$ROWS"
    ROW_PLAN_DEFAULT=""
    OUTCOME_STATUS=""; OUTCOME_SOURCE=""; OUTCOME_ERROR_CLASS=""; OUTCOME_USABLE=0; skip=""
    if [[ "$source" == browser && ( "$BROWSER" -eq 0 || "$SNAPSHOT_SOURCE" == scheduled ) ]]; then
      set_outcome unreadable browser browser_unattended; skip="browser-unattended"
    elif [[ "$provider:$source" == antigravity:terminal && ( "$SNAPSHOT_SOURCE" == scheduled || "${AI_QUOTAS_TERMINAL:-on}" == off ) ]]; then
      # Issue #2466: an unattended run never opens a terminal; the reason rides on the next source's rows.
      if [[ "$SNAPSHOT_SOURCE" == scheduled ]]; then
        set_outcome unreadable terminal terminal_unattended; skip="terminal-unattended"
        ANTIGRAVITY_BACKEND_WHY="${ANTIGRAVITY_BACKEND_WHY:+${ANTIGRAVITY_BACKEND_WHY}; }terminal read skipped: no terminal is opened on an unattended run"
      else
        set_outcome unreadable terminal terminal_disabled; skip="terminal-disabled"
        ANTIGRAVITY_BACKEND_WHY="${ANTIGRAVITY_BACKEND_WHY:+${ANTIGRAVITY_BACKEND_WHY}; }terminal read skipped: AI_QUOTAS_TERMINAL=off"
      fi
    else
      case "$provider:$source" in
        claude:oauth-usage) read_claude_account "$label" "$dir" "$service" ;;
        codex:app-server|codex:http) read_codex_account "$label" "$dir" "$source" ;;
        cursor:cli) read_cursor_cli "$label" ;;
        cursor:ide-token) read_cursor_account "$label" ;;
        cursor:browser) read_cursor_browser "$label" ;;
        claude:browser) read_claude_browser "$label" "$dir" ;;
        antigravity:backend) read_antigravity_backend "$label" ;;
        antigravity:terminal) read_antigravity_terminal "$label" <&9 ;;
        antigravity:observation) read_antigravity_account "$label" ;;
        *) set_outcome unreadable "$source" source_unsupported
           emit_row "$provider" "$label" "" "7-day" "" "" unsupported "source is unavailable for this provider" "$source" "" ;;
      esac
    fi
    [[ -n "$OUTCOME_STATUS" ]] || set_outcome unreadable "$source" unclassified
    jq -nc --arg provider "$provider" --arg account_label "$label" --arg source "$OUTCOME_SOURCE" \
      --arg requested_source "$source" --arg status "$OUTCOME_STATUS" --arg error_class "$OUTCOME_ERROR_CLASS" --arg trigger "$SNAPSHOT_SOURCE" --arg skip "$skip" '
      {provider:$provider,label:$account_label,source:$source,requested_source:$requested_source,status:$status,error_class:$error_class,trigger:$trigger,terminal:false}
      + (if $skip == "" then {} else {skip_reason:$skip} end)' >> "$attempts"
    if [[ -n "$skip" ]]; then
      last_skip="$skip"; last_skip_source="$source"
    else
      cp "$ROWS" "$last_rows"; last_index=$count
      if [[ "$OUTCOME_STATUS" == ok ]]; then success=1; break; fi
      SOURCE_WHY="$(jq -sr 'first.detail // "source failed"' "$ROWS")"
    fi
    count=$((count+1))
  done < <(effective_sources "$provider" "$index")
  exec 9<&-
  ROW_PLAN_DEFAULT=""
  ROWS="$real_rows"
  [[ "$last_index" -lt 0 ]] || jq -sc --argjson last "$last_index" 'to_entries[] | .value + (if .key == $last then {terminal:true} else {} end)' "$attempts" >> "$OUTCOMES_RUN"
  if [[ "$last_index" -lt 0 ]]; then
    cat "$attempts" >> "$OUTCOMES_RUN"
    emit_row "$provider" "$label" "" "billing-cycle" "" "" unreachable "skipped:${last_skip:-browser-unattended}" "${last_skip_source:-browser}" ""
  else
    cat "$last_rows" >> "$ROWS"
  fi
}

# --- main --------------------------------------------------------------------

# Bare call: see read_config's own note on why this must not be a `$(…)`.
read_config
if [[ -n "$BROWSER_RESULTS" ]]; then
  # The observation's provider picks the account among any that share the label (#2337).
  # An unreadable file or an unsupported provider is refused here, before any read.
  RESUME_PROVIDER="$(python3 "$SELF_DIR/lib/quotas-browser.py" --print-provider "$BROWSER_RESULTS" 2>/dev/null)" \
    && [[ "$RESUME_PROVIDER" == cursor || "$RESUME_PROVIDER" == claude ]] \
    || die_usage "--browser-results requires a readable Cursor or Claude observation file"
  resume_targets="$(printf '%s' "$CONFIG" | jq --arg account_label "$ACCOUNT_FILTER" --arg provider "$RESUME_PROVIDER" '[.accounts[] | select(.label == $account_label and .provider == $provider)]')"
  printf '%s' "$resume_targets" | jq -e 'length == 1 and ((.[0].sources // (if .[0].provider == "claude" then ["oauth-usage","browser"] else ["cli","ide-token","browser"] end)) | index("browser") != null)' >/dev/null \
    || die_usage "--browser-results requires one unambiguous Cursor or Claude label with browser configured for the observation's provider"
fi
COUNT="$(printf '%s' "$CONFIG" | jq '.accounts | length' 2>/dev/null || true)"
# read_config only returns on a config it has already validated, so a count
# that is not a number here means the read itself failed in a way this
# script does not model — which must be an error, never an empty report that
# reads exactly like "you have no accounts".
[[ "$COUNT" =~ ^[0-9]+$ ]] || die 5 "could not count the accounts in $CONFIG_FILE"

MATCHED=0
ROW_BUILD_FAILURES=0
resolve_claude_version

for (( i = 0; i < COUNT; i++ )); do
  PROVIDER="$(printf '%s' "$CONFIG" | jq -r --argjson i "$i" '.accounts[$i].provider')"
  LABEL="$(printf '%s' "$CONFIG" | jq -r --argjson i "$i" '.accounts[$i].label')"
  DIR="$(printf '%s' "$CONFIG" | jq -r --argjson i "$i" '.accounts[$i].profile_dir')"
  SERVICE="$(printf '%s' "$CONFIG" | jq -r --argjson i "$i" '.accounts[$i].credential_ref.service // ""')"

  if [[ -n "$ACCOUNT_FILTER" && "$LABEL" != "$ACCOUNT_FILTER" ]]; then
    continue
  fi
  # An observation belongs to one (provider, label) pair (#2337). A same-label account of
  # another provider is left out, as other labels are, and never receives the observation.
  if [[ -n "$BROWSER_RESULTS" && "$PROVIDER" != "$RESUME_PROVIDER" ]]; then
    continue
  fi
  MATCHED=$(( MATCHED + 1 ))

  # `// ""` covers both an absent key and an explicit null, and a nickname
  # that is not a string is dropped rather than stringified: `jq -r` would
  # render `{"a":1}` into the ACCOUNT column verbatim, and a column showing
  # a JSON fragment is worse than one showing the label.
  #
  # Control characters are dropped on READ as well, not only refused on write.
  # `/quotas-setup nick` rejects them, but this reader accepts any compatible
  # `1.x` registry — a hand-edited one, or one written by a future sibling —
  # and the value goes straight into a terminal table: a tab splits the
  # columns, a newline forges a row, and an escape sequence is executed by the
  # terminal rather than shown. Tested by `explode` rather than a regex so a
  # NUL is covered like any other. The fallback is the same one an absent
  # nickname takes, so the ACCOUNT column shows the label — silently, matching
  # the non-string case directly above.
  ROW_NICKNAME="$(printf '%s' "$CONFIG" | jq -r --argjson i "$i" \
    '.accounts[$i].nickname // ""
     | if type == "string"
         and ((explode | map(select(. < 32 or . == 127)) | length) == 0)
       then . else "" end' 2>/dev/null || true)"

  # Every account is read on its own. A provider that fails takes its row
  # down with it and nothing else — which is the whole point of a report
  # across five subscriptions.
  case "$PROVIDER" in
    claude|codex|cursor|antigravity) read_source_chain "$PROVIDER" "$LABEL" "$DIR" "$SERVICE" "$i" ;;
    *) emit_row "$PROVIDER" "$LABEL" "" "7-day" "" "" unsupported "provider unsupported" "" "" ;;
  esac
done
# Cleared with the loop that owns it, so nothing emitted later can inherit the
# last account's nickname.
ROW_NICKNAME=""

# --- overage annotation (#1669) ----------------------------------------------
#
# The price of continuing is a property of the provider and the reset
# watermark, not of this read, so it is computed by a helper over the finished
# rows rather than threaded through every provider path. INFORMATIONAL ONLY:
# it names the cheapest account to continue on and stops. It never switches an
# account, never buys anything, and never gates dispatch
# (.claude/rules/safety.md §"Anthropic Quota & Spend Authority"; the #499
# rollback is the precedent).
#
# Resolved sibling-first, then through the standard three-candidate lookup, so
# a copy of this script running outside a checkout still finds it.
# AI_QUOTAS_CHEAPEST_BIN, when set, is used EXCLUSIVELY — no fall-through to
# the search below. A seam that falls back would find the repo copy through
# the relative candidate whenever the caller happens to be standing in a
# checkout, so the "helper unavailable" case could never be exercised from
# inside this repo, which is the only place anyone runs the suite.
CHEAPEST_SH=""
if [[ -n "${AI_QUOTAS_CHEAPEST_BIN:-}" ]]; then
  [[ -x "$AI_QUOTAS_CHEAPEST_BIN" ]] && CHEAPEST_SH="$AI_QUOTAS_CHEAPEST_BIN"
else
  for _c in "$SELF_DIR/quotas-cheapest-next.sh" \
            "${_HOME}/.claude/skills-worktree/.claude/scripts/quotas-cheapest-next.sh" \
            "${_HOME}/.claude/scripts/quotas-cheapest-next.sh" \
            ".claude/scripts/quotas-cheapest-next.sh"; do
    if [[ -x "$_c" ]]; then CHEAPEST_SH="$_c"; break; fi
  done
  unset _c
fi

# Result in a file, and the caller checks it. A helper that fails must degrade
# to "no prices, no hint" — never to an empty document that reads as "no
# accounts", and never to a silent table missing a column it promised.
DOC="$TMP/doc.json"
annotate_rows() { # <rows-json-file>
  local src="$1" rc=0 want
  : > "$DOC"
  if [[ -n "$CHEAPEST_SH" ]]; then
    # How many rows went in. The helper annotates rows one-for-one, so the
    # count is the one guarantee that can be checked exactly — and checking it
    # is what keeps a helper that answers `{"rows": [], ...}` from passing a
    # shape-only test and printing a populated account list as no accounts at
    # all, successfully.
    want="$(jq 'length' "$src" 2>/dev/null || true)"
    [[ "$want" =~ ^[0-9]+$ ]] || want=""
    "$CHEAPEST_SH" < "$src" > "$DOC" 2>"$TMP/cheapest.err" || rc=$?
    # The FULL documented shape, not just `.rows`. A partial document — rows
    # present, `cheapest_next` missing — would pass a looser check and then be
    # read for a hint that was never there, so the run would silently print no
    # hint and call it "no account is low". Degrading says which it was.
    if [[ "$rc" -eq 0 && -s "$DOC" && -n "$want" ]] &&
       jq -e --argjson want "$want" \
         'type == "object" and (.rows | type == "array")
          and (.rows | length) == $want and has("cheapest_next")' \
         "$DOC" >/dev/null 2>&1; then
      # The helper writes its own warnings (an unreadable watermark, a bad
      # knob) to stderr; pass them through rather than swallowing them.
      [[ ! -s "$TMP/cheapest.err" ]] || cat "$TMP/cheapest.err" >&2
      return 0
    fi
    # Which failure it was, in the message. "failed (exit 0)" would send the
    # reader hunting an exit code that never happened, when what actually went
    # wrong is the document the helper wrote while reporting success.
    if [[ "$rc" -ne 0 ]]; then
      warn "DEGRADED: quotas-cheapest-next.sh failed (exit ${rc}) — reporting without overage prices or a cheapest-next hint"
    else
      warn "DEGRADED: quotas-cheapest-next.sh exited 0 but did not write a {rows, cheapest_next} document carrying all ${want:-the input} rows — reporting without overage prices or a cheapest-next hint"
    fi
    [[ ! -s "$TMP/cheapest.err" ]] || sed 's/^/  /' "$TMP/cheapest.err" >&2
  elif [[ -n "${AI_QUOTAS_CHEAPEST_BIN:-}" ]]; then
    # An override that does not resolve is a CONFIGURATION problem, and saying
    # "checked all three portable paths" here would send the reader looking in
    # three places this run never consulted.
    warn "DEGRADED: AI_QUOTAS_CHEAPEST_BIN names '${AI_QUOTAS_CHEAPEST_BIN}', which is not executable — reporting without overage prices or a cheapest-next hint"
  else
    warn "DEGRADED: quotas-cheapest-next.sh not found (checked the script's own directory and all three portable paths) — reporting without overage prices or a cheapest-next hint"
  fi
  # Same document shape, minus the prices. `overage` is already null on every
  # row (emit_row declares it), so a consumer sees one shape either way.
  jq -n --slurpfile rows "$src" \
    '{schema_version: "1.0", threshold_pct: null, basis: null,
      rows: ($rows[0] // []), cheapest_next: null}' > "$DOC" 2>/dev/null \
    || printf '{"schema_version":"1.0","threshold_pct":null,"basis":null,"rows":[],"cheapest_next":null}\n' > "$DOC"
  return 0
}

# --- last-known folder (#2280) ----------------------------------------------
# One private file per account keeps its last usable live reading, so a failed
# read can show a saved figure instead of nothing. DISPLAY ONLY: the folder is
# written and read through quotas-last-known.py alone, and no gate reads it
# (quota-reserve.sh passes --no-last-known; credit-budget.sh never calls this
# reader). A failed read never writes a file.
LK_DIR=""
if [[ -n "${AI_QUOTAS_LAST_KNOWN_DIR:-}" ]]; then
  LK_DIR="$AI_QUOTAS_LAST_KNOWN_DIR"
elif [[ -n "$_HOME" ]]; then
  LK_DIR="${_HOME}/.claude/ai-quotas/last-known"
fi
LK_PY="$SELF_DIR/lib/quotas-last-known.py"
LK_ENABLED=1
LK_BIN_SET=0
if [[ "$NO_LAST_KNOWN" -eq 1 || -z "$LK_DIR" ]]; then
  LK_ENABLED=0
elif [[ -n "${AI_QUOTAS_LAST_KNOWN_BIN:-}" ]]; then
  if [[ -x "$AI_QUOTAS_LAST_KNOWN_BIN" ]]; then
    LK_BIN_SET=1
  else
    warn "DEGRADED: AI_QUOTAS_LAST_KNOWN_BIN names '${AI_QUOTAS_LAST_KNOWN_BIN}', which is not executable — last-known readings disabled"
    LK_ENABLED=0
  fi
elif ! command -v python3 >/dev/null 2>&1 || [[ ! -r "$LK_PY" ]]; then
  warn "DEGRADED: python3 or quotas-last-known.py unavailable — last-known readings disabled"
  LK_ENABLED=0
fi

lk_run() { # <subcommand> [args…] — stdin and stdout pass through
  if [[ "$LK_BIN_SET" -eq 1 ]]; then
    "$AI_QUOTAS_LAST_KNOWN_BIN" "$@"
  else
    python3 -I "$LK_PY" "$@"
  fi
}

record_last_known() { # <doc-json-file> — save usable live rows; the helper keeps saved series this run did not read ok
  [[ "$LK_ENABLED" -eq 1 ]] || return 0
  local payload="$TMP/lk-record.json" err="$TMP/lk-record.err" now_et
  now_et="$(epoch_to_et "$NOW")"
  jq --argjson now "$NOW" --arg now_et "$now_et" '
    [ .rows[] | select(.provider != "antigravity" and .status == "ok" and ((.used_pct | type) == "number")) ]
    | group_by([.provider, .label])
    | map({provider: .[0].provider,
           label: .[0].label,
           nickname: .[0].nickname,
           source: ("live: " + (.[0].source // "unknown")
                    + (if ([ .[] | select(.identity_verified == false) ] | length) > 0 then " (account not verified)" else "" end)),
           # The account-level time is the NEWEST row read. Each row keeps its own
           # (below), so rows read at different times never share one date (#2406).
           fetched_at_epoch: (map(.fetched_at_epoch // $now) | max),
           fetched_at_et: (if (map(.fetched_at_epoch // $now) | max) == $now then $now_et else null end),
           rows: map({window: (.pool // .window),
                      pool: .pool,
                      used_pct: .used_pct,
                      resets_at_epoch: .resets_at_epoch,
                      resets: .resets_at_et,
                      overage: .overage,
                      source: ("live: " + (.source // "unknown")
                               + (if .identity_verified == false then " (account not verified)" else "" end)),
                      # The account-level columns travel with the series (#2409, #2408,
                      # #2415), so a saved figure restored later keeps them.
                      account: ({paid_enabled, paid_cap_usd, paid_cap_unlimited, paid_spent_usd, paid_currency,
                                 paid_period, paid_read_at_epoch, limit_resets_available, limit_resets,
                                 top_label, top_used_pct, top_resets_at_epoch}
                                | with_entries(select(.value != null))),
                      fetched_at_epoch: (.fetched_at_epoch // $now)})})
    | {accounts: .}' "$1" > "$payload" 2>/dev/null || { warn "DEGRADED: could not stage last-known readings — the report is unaffected"; return 0; }
  [[ "$(jq '.accounts | length' "$payload" 2>/dev/null)" -gt 0 ]] || return 0
  if ! lk_run record --dir "$LK_DIR" < "$payload" 2>"$err"; then
    warn "DEGRADED: could not keep last-known readings in ${LK_DIR} — the report is unaffected"
  fi
  [[ ! -s "$err" ]] || cat "$err" >&2
  return 0
}

apply_last_known() { # <doc-json-file> — saved figures for failed windows
  # An account with no usable live row keeps the account-wide placement (#2330).
  # A failed window beside a usable live row shows only that window's own saved
  # series (#2515). The figureless Codex row carries no fetched_at_epoch (the
  # live extra has no capture time), so stamp_fetched_field reads
  # last_known_at_epoch and labels the figure saved. Readers stay live-only.
  [[ "$LK_ENABLED" -eq 1 ]] || return 0
  local keys="$TMP/lk-keys.jsonl" saved="$TMP/lk-saved.jsonl" enriched="$TMP/lk-enriched.jsonl"
  local line fetched resets fet_et res_et
  jq -c '
    def usable: (.status == "ok") and ((.used_pct | type) == "number");
    # A failed window that may take its own saved series: no numeric usage,
    # and, for Cursor, an explicit pool. A pool-less Cursor placeholder is not
    # eligible here, so a partial account never fans out into extra pools.
    def partial:
      (usable | not) and ((.used_pct | type) != "number")
      and (.provider != "cursor" or ((.pool | type) == "string" and .pool != ""));
    ([ .rows[] | select(usable) | {provider, label} ] | unique) as $ok
    | ([ .rows[] | select(partial) | {provider, label} ] | unique) as $part
    | [ .rows[] | {provider, label} ] | unique | .[]
    | . as $a
    | select(([$ok[] | select(. == $a)] | length) == 0
            or ([$part[] | select(. == $a)] | length) > 0)' "$1" > "$keys" 2>/dev/null || return 0
  [[ -s "$keys" ]] || return 0
  if ! lk_run lookup --dir "$LK_DIR" --now "$NOW" < "$keys" > "$saved" 2>"$TMP/lk-lookup.err"; then
    warn "DEGRADED: could not read last-known readings from ${LK_DIR} — no saved figures shown"
    return 0
  fi
  [[ ! -s "$TMP/lk-lookup.err" ]] || cat "$TMP/lk-lookup.err" >&2
  : > "$enriched"
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    fetched="$(jq -r '.fetched_at_epoch // empty' <<<"$line")"
    resets="$(jq -r '.resets_at_epoch // empty' <<<"$line")"
    fet_et="$(epoch_to_et "$fetched")"
    res_et=""
    [[ -z "$resets" ]] || res_et="$(epoch_to_et "$resets")"
    jq -c --arg fet_et "$fet_et" --arg res_et "$res_et" '
      . + {fetched_at_et: (if $fet_et == "" then null else $fet_et end),
           resets_et: (if $res_et == "" then null else $res_et end)}' <<<"$line" >> "$enriched" 2>/dev/null || true
  done < "$saved"
  [[ -s "$enriched" ]] || return 0
  jq --argjson now "$NOW" --slurpfile series "$enriched" '
    def usable: (.status == "ok") and ((.used_pct | type) == "number");
    def partial:
      (usable | not) and ((.used_pct | type) != "number")
      and (.provider != "cursor" or ((.pool | type) == "string" and .pool != ""));
    def key: {provider: .provider, label: .label};
    def series_key: .pool // .window;
    # The seven last-known fields and the ok-to-unreadable conversion. The
    # account-wide path then rewrites window and pool and restores account
    # columns; the partial path keeps the row identity and does not.
    def derive($r; $x):
      $r + {
        used_pct: null,
        status: (if $r.status == "ok" then "unreadable" else $r.status end),
        detail: (if $r.status == "ok" then "live read returned no usable figure" else $r.detail end),
        last_known_used_pct: $x.used_pct,
        last_known_at_epoch: $x.fetched_at_epoch,
        last_known_at_et: $x.fetched_at_et,
        last_known_source: $x.source,
        last_known_resets_at_epoch: $x.resets_at_epoch,
        last_known_resets_et: $x.resets_et,
        last_known_expired: $x.expired
      };
    # The account-level columns of a restored row: ONE saved observation for the whole account
    # (the newest unexpired saved row that carries any), never a mix; its top-tier group is
    # dropped when the allowance own reset has passed; and any value the current observation
    # already carries on the row wins over the saved one. Account-wide failures only (#2330).
    def akeys: ["paid_enabled","paid_cap_usd","paid_cap_unlimited","paid_spent_usd","paid_currency","paid_period",
                "paid_read_at_epoch","limit_resets_available","limit_resets","top_label","top_used_pct","top_resets_at_epoch"];
    def acct_for($r):
      ([ $series[] | select(.provider == $r.provider and .label == $r.label and .expired != true
                            and (.account | type) == "object" and (.account | length) > 0) ]
        | sort_by(.fetched_at_epoch // 0) | last | (.account // {})) as $a
      | (if ($a.top_resets_at_epoch | type) == "number" and $a.top_resets_at_epoch <= $now
         then $a | del(.top_label, .top_used_pct, .top_resets_at_epoch) else $a end)
      + ($r | with_entries(select(.key as $k | (akeys | index($k)) != null and .value != null)));
    . as $doc
    | ([ .rows[] | select(usable) | key ]) as $ok
    # The unusable rows of accounts with no usable row, in live-row order.
    # Only these take the account-wide placement (#2330).
    | ([ $doc.rows | to_entries[]
         | select((.value | usable) | not)
         | .value as $r | select(([ $ok[] | select(. == ($r | key)) ] | length) == 0)
         | {i: .key, k: (.value | key), m: (.value | (.pool // .window))} ]) as $cand
    # Each saved series is claimed ONCE per such account: by the first such row
    # whose window or pool is its own, else (an orphan, e.g. a 5-hour reading
    # under a 7-day account-wide failure placeholder) by the first such row of
    # the account. A row that claims nothing, a later duplicate-key row
    # included, and every row of an account with no saved series, is left
    # exactly as read. Accounts that have a usable row never reach this.
    | (reduce $series[] as $x ({};
        ([ $cand[] | select(.k == {provider: $x.provider, label: $x.label}) ]) as $rows
        | if ($rows | length) == 0 then .
          else ([ $rows[] | select(.m == ($x | series_key)) ] | first) as $hit
            | if $hit != null then .[$hit.i | tostring].own += [$x]
              else .[$rows[0].i | tostring].orphan += [$x] end
          end)) as $claims
    | .rows = [ $doc.rows | to_entries[] | .key as $i | .value as $r
        | if ([ $ok[] | select(. == ($r | key)) ] | length) > 0 then
            # Partial success (#2515): one own series, or the row unchanged.
            # No orphan, no added or dropped row, no saved account columns.
            if ($r | usable) or (($r | partial) | not) then $r
            else
              ([ $series[]
                 | select(.provider == $r.provider and .label == $r.label
                          and (if $r.provider == "cursor" then ($r.pool == (. | series_key))
                                else ($r.window == (. | series_key)) end)) ]
               | sort_by(.fetched_at_epoch // 0) | last) as $hit
              | if $hit == null then $r else derive($r; $hit) end
            end
          else
            (($claims[$i | tostring] // {}) | (.own // []) + (.orphan // [])) as $saved
            | if ($saved | length) == 0 then $r
              else $saved[] as $x
                | derive($r; $x)
                  + { window: (if $x.provider == "cursor" then "billing-cycle" else $x.window end),
                      pool: (if $x.provider == "cursor" then ($x.pool // $x.window) else null end) }
                  + acct_for($r)
              end
          end
      ]' "$1" > "$TMP/lk-doc.json" 2>/dev/null && mv "$TMP/lk-doc.json" "$1" \
    || warn "DEGRADED: could not place saved figures in the report — showing live status only"
  return 0
}

# Forecast helper resolution follows the pricing helper above.
FORECAST_SH=""
if [[ -n "${AI_QUOTAS_FORECAST_BIN:-}" ]]; then
  [[ -x "$AI_QUOTAS_FORECAST_BIN" ]] && FORECAST_SH="$AI_QUOTAS_FORECAST_BIN"
else
  for _f in "$SELF_DIR/quotas-forecast.sh" \
            "${_HOME}/.claude/skills-worktree/.claude/scripts/quotas-forecast.sh" \
            "${_HOME}/.claude/scripts/quotas-forecast.sh" \
            ".claude/scripts/quotas-forecast.sh"; do
    if [[ -x "$_f" ]]; then FORECAST_SH="$_f"; break; fi
  done
  unset _f
fi

record_outcomes

# The two "nothing to report" exits emit the SAME document as a full run, with
# an empty `rows` array — not a bare `[]`. A consumer that reads `.rows` on a
# populated run and gets a top-level array here would have to special-case
# emptiness, and the special case is exactly where a partial read gets mistaken
# for a complete one.
EMPTY_ROWS="$TMP/empty.json"
printf '[]' > "$EMPTY_ROWS"

if [[ "$COUNT" -eq 0 ]]; then
  if [[ "$JSON" -eq 1 ]]; then
    annotate_rows "$EMPTY_ROWS"; stamp_snapshot_field; cat "$DOC"
  else
    echo "No accounts registered yet."
    echo "Register one with: /quotas-setup add <claude|codex|cursor|antigravity> <label>"
  fi
  exit 0
fi

if [[ "$MATCHED" -eq 0 ]]; then
  if [[ "$JSON" -eq 1 ]]; then
    annotate_rows "$EMPTY_ROWS"; stamp_snapshot_field; cat "$DOC"
  else
    echo "No registered account matches --account '${ACCOUNT_FILTER}'."
    echo "List the registered accounts with: /quotas-setup list"
  fi
  exit 0
fi

# Accounts matched the filter but nothing survived row-building: the report has
# nothing to say and no honest way to say it, because `[]` and a bare header
# both read as "no accounts". Exit 70 — the same internal-defect status the
# --help extraction failure uses — rather than emitting a successful nothing.
if [[ ! -s "$ROWS" ]]; then
  die 70 "row builder produced no rows for $MATCHED matched account(s) (${ROW_BUILD_FAILURES} failed) — refusing to print an empty report as a successful read"
fi

ROWS_JSON="$TMP/rows.json"
jq -s '.' "$ROWS" > "$ROWS_JSON" 2>/dev/null || die 70 "could not assemble the rows into an array"
# Build actions from registered identity, never endpoint prose. The nullable
# field is present on every final row, including successful fallback rows.
# login_hint is display-only: an earlier needs-login for this account, when
# the row that won came from a different source. It is not stored in history,
# last-known, or the outcomes ledger — those writers select their own fields.
ATTEMPTS_JSON="$TMP/attempts.json"
if [[ -s "$OUTCOMES_RUN" ]]; then
  jq -s '.' "$OUTCOMES_RUN" > "$ATTEMPTS_JSON" 2>/dev/null || printf '[]\n' > "$ATTEMPTS_JSON"
else
  printf '[]\n' > "$ATTEMPTS_JSON"
fi
CLI_LOGIN_STEP="$(cursor_cli_login_step)"
jq --arg cli_login "$CLI_LOGIN_STEP" --slurpfile attempts "$ATTEMPTS_JSON" '
  ($attempts[0] // []) as $led
  | map(
      . as $row
      | . + {
          action: (if .status != "needs-login" or (.label|test("[\u0000-\u001f\u007f]")) then null
            elif .provider == "cursor" and .source == "cli" then $cli_login
            elif .provider == "cursor" and .source == "browser" then "open the Cursor dashboard in Chrome and sign in"
            elif .provider == "cursor" then "open the Cursor IDE and sign in"
            elif .provider == "claude" and .source == "browser" then "open the claude.ai usage page in Chrome and sign in"
            elif .provider == "claude" or .provider == "codex" then
              "/quotas-setup relogin " + (if (.label|startswith("-")) then "-- " else "" end) + (.label | if test("^[A-Za-z0-9@._+%-]+$") then . else @sh end) + " " + .provider
            else null end),
          login_hint: (
            if .provider != "cursor" then null
            else
              ([$led[] | select(.provider == "cursor" and .label == $row.label and .status == "logged_out" and .terminal == false and .error_class != "cli_not_installed" and .source != $row.source)] | first) as $earlier
              | if $earlier == null then null
                elif $earlier.source == "cli" then $cli_login
                elif $earlier.source == "ide-token" then "open the Cursor IDE and sign in"
                elif $earlier.source == "browser" then "open the Cursor dashboard in Chrome and sign in"
                else null end
            end)
        })' "$ROWS_JSON" > "$TMP/actions.json" \
  || die 70 "could not build account actions"
mv "$TMP/actions.json" "$ROWS_JSON"
derive_account_fields "$ROWS_JSON"
derive_plan_fields "$ROWS_JSON"
annotate_rows "$ROWS_JSON"

# Recorded BEFORE the footer is read, so a scheduled run's own snapshot is the
# one its `last_scheduled_snapshot_at` names. Reading first would make every
# unattended run report the PREVIOUS day's time — a footer permanently one day
# behind, and one that reads `stale` on a job that just succeeded.
append_history "$DOC"
# Saved only from usable `ok` rows, after the history append and before the
# report is decorated. A failed read therefore never touches its file (#2280).
record_last_known "$DOC"
# AFTER the append, so the file the projection reads already holds this run.
# It does not depend on that — the live rows are projected in memory, which is
# what makes the first run and a run whose append failed still report a pace —
# but a history that lags the report it decorates is a needless difference
# between what the table says and what the file records.
apply_forecast
stamp_snapshot_field

# Notify only final logged-out accounts, after all sources have finished. This
# isolated helper owns its lock/trap; notification failure never changes output.
if [[ "$SNAPSHOT_SOURCE" == scheduled ]]; then
  if [[ -x "$SELF_DIR/quotas-notify.sh" ]]; then
    "$SELF_DIR/quotas-notify.sh" "$DOC" >/dev/null 2>&1 || true
  else
    warn "DEGRADED: quotas-notify.sh unavailable — logout notifications disabled"
  fi
fi

# Saved figures go in AFTER notification and history, so neither ever sees a
# derived row. A usable live row is left exactly as read. A failed window of
# an account that also has a usable row receives only its own saved series
# (#2515); an account with no usable row still shows every saved series (#2330).
apply_last_known "$DOC"
stamp_account_primary "$DOC"
stamp_fetched_field "$DOC"

if [[ "$JSON" -eq 1 ]]; then
  cat "$DOC"
  exit 0
fi

render_quota_table
exit 0
