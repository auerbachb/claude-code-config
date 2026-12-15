#!/usr/bin/env bash
# issue-claim.sh — Claim an issue at PICK time so two threads can't work it at once (issue #873).
# catalog: backlog-pm — Claim an issue at pick time so two threads cannot work the same issue at once
#
# PURPOSE
#   Every entry path that starts work on an issue (/start-issue, /subagent Step
#   6.0, a chip-launched coding thread, an ad-hoc "work on #N") used to guard
#   itself by asking "is there an open PR for this issue?" — but a PR is the LAST
#   artifact a thread produces. For the whole plan-and-code window (routinely
#   30+ minutes) that check comes back clean, so a second thread picks the same
#   issue in good faith. This script stakes the claim when work STARTS.
#
#   GitHub is the only source of truth. There is no local claim state — a
#   local file by definition cannot see a sibling thread, let alone another
#   machine. The claim is written as three GitHub artifacts:
#
#     1. the `in-progress` label   — the coarse "someone is working this" bit,
#                                    visible in every issue list at a glance
#     2. the `@me` assignee        — ownership at ACCOUNT level (issue #732)
#     3. a claim comment carrying  — HOLDER identity + the "claimed at" timestamp
#        <!-- claude-claim: {...} -->
#
# WHY A HOLDER, NOT JUST A LOGIN
#   The failure this script exists to prevent is two Claude threads belonging to
#   the SAME human. Both authenticate as the same GitHub login, so "is the
#   assignee me?" answers "yes" in both tabs and blocks nothing. The claim
#   comment therefore records a holder token, and `mine` means *this thread*,
#   not *this account*.
#
#   Holder resolution order:
#     --holder ID  ->  $CLAUDE_CLAIM_HOLDER  ->  $CLAUDE_SESSION_ID
#                  ->  h-<12 hex>   (default: a digest of <hostname>:<git toplevel>)
#   The default is honest about its granularity: two threads sharing one
#   checkout resolve to one holder. That is acceptable because CLAUDE.md
#   mandates a worktree per thread, so the mandated workflow always yields
#   distinct holders — but a caller that has a real session id should pass it.
#   The digest keeps the hostname and checkout path out of a public comment
#   (issue #2284). Claims written with the OLD default (<hostname>:<toplevel>)
#   are still recognized as `mine` by a defaulted holder: the legacy token is
#   computed locally and matched as an alias, never published. A renewal of
#   such a claim writes the new token (migrates it).
#
# WHO HOLDS IT (issue #2284)
#   A claim also records PROVIDER (which tool), DEVICE (a machine nickname) and
#   LABEL (a short run label) in the marker payload and names all three in the
#   visible sentence, so a person or another agent can tell who holds it.
#     provider: --provider -> $AGENT_CLAIM_PROVIDER -> detected agent env -> unknown
#     device:   --device   -> $AGENT_CLAIM_DEVICE   -> ~/.claude/device-nickname
#                          -> device-<6 hex> digest of the hostname
#     label:    --label    -> $AGENT_CLAIM_LABEL    -> none
#   Neither provider nor device ever falls back to the raw hostname or a path.
#   Older markers lack the fields; they read back as null and behave as before.
#
# BLOCK AT HOLDER LEVEL, RELEASE AT ACCOUNT LEVEL (deliberate asymmetry)
#   --check/--claim compare HOLDERS, so a sibling thread of yours is blocked.
#   --release compares LOGINS, so a terminal state reached by a different thread
#   of yours (a Phase C merger, a /wrap in another worktree) still clears the
#   claim instead of leaking it. Releasing your own account's claim is always
#   safe; #732 only protects a *collaborator's* claim, and that is still never
#   touched by any action here.
#
# STALE IS A WARNING, NEVER A PERMANENT BLOCK
#   A thread that dies mid-task must not poison the issue forever. A claim older
#   than CLAIM_STALE_HOURS (default 4) reports `stale` and exits 0. On an open
#   issue that is a warning: the caller proceeds, and --claim takes it over.
#   On a closed issue the same verdict is a holder receipt, not a start, and
#   --claim writes nothing.
#
# RENEWAL — HOW LIVE WORK OUTLASTS THE STALE WINDOW (issue #1914)
#   Age is measured from the newest claim comment's GitHub `created_at`, so a
#   holder keeps a long-running claim fresh by RENEWING it: post a new marker,
#   re-read to verify it wins, then delete only this holder's older markers
#   authored by this account. The label and the old marker stay until the new
#   marker exists, so there is never an unclaimed interval.
#   - Renewal is due only once the marker is older than CLAIM_RENEW_MINUTES
#     (default: half the stale window). Inside that, a same-holder call writes
#     nothing — routine resumes cause no comment spam.
#   - --claim by the same holder renews when due (else the old no-op).
#     --renew renews when due and NEVER acquires or takes over: any verdict
#     other than `mine` exits 5 with nothing written.
#   - Renewal needs the marker's payload login AND its comment author to be the
#     viewer; a same holder token from another account is never renewed
#     (--claim warns `renew-not-authorized`, --renew exits 5).
#   - The new marker carries `since` (the original pickup time), so
#     `claimed_since` survives renewals; staleness still uses `created_at`.
#   - CLAIM_RENEW_MINUTES at or past the stale window is rejected (stderr
#     warning) in favour of the default half-window. Exception: with
#     CLAIM_STALE_HOURS=0 there is no window to compare against, so the clamp
#     does not apply (issue #1933 documents this as accepted).
#   - A renewal that loses to a newer foreign marker deletes its own new marker
#     and exits 5 (`superseded`). One that finds its replaced marker gone or the
#     issue closed on re-read (a concurrent --release) withdraws its new marker,
#     never re-adds the label, and exits 5 (`released`); a closed issue is never
#     renewed, due or not. The label/assignee is re-asserted only after
#     verification. A renewal of an already-stale own claim
#     succeeds with reason `renewed-after-expiry` and a stderr warning.
#   - After cleanup, one final re-read (issue #1933) catches a release that
#     landed after verification: no marker of this holder left, or the issue
#     closed -> withdraw, roll back what this run re-added, exit 5 `released`.
#     A surviving marker whose label was removed under it gets the label back.
#   - A not-due same-holder call on an open issue re-adds a missing label or
#     assignee (best effort), so a marker never stays invisible to label-
#     filtering readers (/wave) after a failed or raced re-assert.
#   - Residual race: a takeover that read the claim as stale BEFORE the renewal
#     can still post after verification. Renewing well inside the stale window
#     (the default threshold) is what keeps that window closed in practice.
#     The other residual windows: .claude/reference/issue-claim.md.
#
# FAIL-CLOSED
#   Any indeterminate `gh` result (viewer lookup, issue fetch, comment fetch,
#   timeline fetch) resolves to verdict `unknown`, exit 4. Callers MUST treat
#   `unknown` exactly like `claimed`: skip with a visible note. An `unknown`
#   verdict NEVER reads as permission.
#
# OVERRIDE
#   --allow-claimed proceeds past a fresh foreign claim and SAYS SO in its
#   output. It is only ever an explicit per-issue, per-session chat override
#   from the user ("start it anyway") — never a config default, never inferred
#   from context, never carried forward to the next issue.
#
# USAGE
#   issue-claim.sh <issue_number> --check   [--repo owner/repo] [--holder ID] [--json] [--no-viewer]
#   issue-claim.sh <issue_number> --claim   [--repo owner/repo] [--holder ID] [--json] [--allow-claimed]
#                    [--provider NAME] [--device NAME] [--label TEXT]
#                    [--batch LABEL --batch-size N]
#   issue-claim.sh <issue_number> --release [--repo owner/repo] [--holder ID] [--json]
#                    [--expect-claim-id ID|none]
#   issue-claim.sh <issue_number> --renew   [--repo owner/repo] [--holder ID] [--json]
#                    [--provider NAME] [--device NAME] [--label TEXT]
#                    [--batch LABEL --batch-size N]
#   issue-claim.sh --help | -h
#
#   --check          Report the verdict without writing anything.
#   --claim          Take the claim (no-op when already yours; renews when due).
#   --release        Drop your own claim (idempotent; never a collaborator's).
#   --renew          Renew this holder's own claim when due; never acquires.
#   --repo           Act on a named repo instead of the current checkout's.
#   --holder ID      Override the holder token (see above).
#   --expect-claim-id ID|none  Release only the observed winner (exit 5 if changed).
#                    --check --json exposes claim_comment_id; none means no marker.
#   --json           Machine-readable object on stdout instead of the verdict word.
#   --no-viewer      Check-only (exit 2 with any other action): skip the
#                    `gh api user` viewer lookup, for automated read-only
#                    consumers whose token cannot call it, such as the PR claim
#                    checker under an Actions installation token (issue #2412).
#                    The verdict, the holder comparison and every other
#                    fail-closed path are unchanged; --json reports
#                    viewer: null and omits the claimant_* evidence fields.
#                    Without it, a failed viewer lookup is still unknown/4.
#   --allow-claimed  Explicit user override; only valid with --claim.
#   --provider/--device/--label  Who-holds-it facts (see above); only valid with
#                    --claim or --renew. A renewal carries the old marker's
#                    values forward and fills missing ones from these.
#   --batch LABEL --batch-size N  Mark this claim as one of N taken together
#                    (issue #2286): recorded in the marker as batch/batch_size
#                    and named in the visible sentence. Only valid with --claim
#                    or --renew, and only as a pair. issue-claim-batch.sh passes
#                    them; --check --json then reports batch/batch_size (only
#                    when the winning marker has them - other output is
#                    unchanged).
#
# ENVIRONMENT
#   CLAIM_STALE_HOURS     Stale window in hours (default 4).
#   CLAIM_RENEW_MINUTES   Renewal threshold in minutes (default: half the stale
#                         window). A same-holder marker older than this renews.
#   CLAUDE_CLAIM_HOLDER   Holder token, when no --holder is passed.
#   CLAUDE_SESSION_ID     Fallback holder token.
#   AGENT_CLAIM_PROVIDER / AGENT_CLAIM_DEVICE / AGENT_CLAIM_LABEL
#                         Provider, machine nickname and run label defaults.
#
# OUTPUT
#   Default: one word on stdout — unclaimed | mine | claimed | stale | unknown.
#            Human-readable refusal / warning / override lines go to stderr, so a
#            caller reading only the exit code still surfaces a clear message.
#   --json:  {"issue":N,"repo":...,"viewer":...,"holder":...,"verdict":...,
#             "issue_state":"open"|"closed"|null,"claim_state":...|null,
#             "claimant":...,"claimant_holder":...,"provider":...,"device":...,
#             "label":...,"claim_comment_id":...,"claimed_at":...,
#             "claimed_since":...,"previous_claimed_at":...,"renewed":true|false,
#             "stale":true|false,"overridden":true|false,"reason":"..."}
#            claimed_at is the GitHub created_at of the live marker (after a
#            renewal, the new one); claimed_since is the original pickup time
#            (payload `since`, else claimed_at); previous_claimed_at is the
#            replaced marker's created_at when renewed is true. provider,
#            device and label describe the winning claim (null for a marker
#            written before issue #2284).
#            repo is the repository read: --repo, else the issue's
#            repository_url (no extra API call); null when neither resolves
#            (issue #2366).
#            --check on a claimed/stale verdict with a readable marker holder
#            adds claimant evidence (issue #2366) — never a verdict change:
#              claimant_is_viewer        marker login and author are the viewer
#              claimant_device_is_local  marker device equals this device's id
#              claimant_checkout         a local worktree of this repository
#                                        whose checkout-default holder is the
#                                        marker holder (viewer's claims only)
#              claimant_checkout_holder_form  "digest" (h-…) or "legacy"
#              claimant_checkout_holder  that default, derived locally from the
#                                        worktree path (not copied from GitHub)
#            issue_state is "open" or "closed" from the startup snapshot, or
#            null when that state is missing or not one of those two words.
#            claim_state is the ownership classification (unclaimed | mine |
#            claimed | stale) once the label and marker reads succeed, or null
#            when that evidence is unreadable, the read failed, or the issue
#            was not found. Closure, a null claim_comment_id, or a missing
#            label is not itself absence. A closed issue with no claim
#            (issue #2517) reports verdict unknown and keeps claim_state
#            unclaimed. Verified absence is all three: verdict unknown,
#            issue_state closed, claim_state unclaimed. A bare unknown is
#            still unreadable evidence, never absence.
#
# EXIT STATUS
#   0  startable / authorized — unclaimed, mine, stale, or an --allow-claimed
#      override; also every successful --claim / --release. `unclaimed` on
#      --check is an issue whose state is not exactly "closed". --release of
#      a closed issue that holds no claim is still unclaimed/0.
#   1  blocked   — a fresh claim held by another thread or person, or (--check
#                  / --claim) the issue carries the `human-tasks` label: the
#                  owner's own to-do list, never agent work (issue #2539).
#                  Verdict `claimed`; --allow-claimed does not lift it.
#   2  usage     — bad/missing issue number, unknown or conflicting flags.
#   3  not_found — no such issue.
#   4  unknown   — claim state undetermined, OR a closed issue that is not
#                  startable (issue #2517). FAIL-CLOSED: treat as claimed.
#                  Includes a renewal that could not be written or verified.
#                  --check on a closed issue with no claim returns unknown,
#                  not unclaimed. --claim that would acquire, take over a
#                  stale claim, or override one on a closed issue returns
#                  unknown and writes nothing. A missing or unexpected state
#                  does not take this path. Ownership receipts on a closed
#                  issue (mine, claimed, stale), the not-due same-holder
#                  no-op, the closed renewal not-held result, and --release
#                  are unchanged.
#   5  not held  — --renew found no claim held by this holder (`not-held`,
#                  `renew-not-authorized`), or a renewal was superseded by a
#                  newer foreign marker (`superseded`) or released under it /
#                  the issue closed (`released`). Stop and report lost
#                  ownership; nothing of anyone else's was touched.
#                  Also: --release --expect-claim-id observed a changed winner
#                  or remaining markers; their metadata is retained.
#   70  --help header extraction produced no output (internal defect).
#
# DEPENDENCIES
#   - gh (authenticated)
#   - jq
#
# EXAMPLES
#   issue-claim.sh 873 --check                 # -> unclaimed (exit 0)
#   issue-claim.sh 873 --claim                 # -> mine      (exit 0)
#   issue-claim.sh 873 --check                 # -> claimed   (exit 1, in another thread)
#   issue-claim.sh 873 --claim --allow-claimed # -> mine      (exit 0, override stated)
#   issue-claim.sh 873 --renew --holder "$H"   # -> mine      (exit 0; renewed when due)
#   issue-claim.sh 873 --release               # -> unclaimed (exit 0)
#   issue-claim.sh --pickup-time MERGED_AT < comments.json  # pure pickup-time lookup

set -uo pipefail

CLAIM_MARKER="claude-claim"

# Classify the two protocol envelopes, not arbitrary Markdown. The writer has
# always used the claim notice, a blank line, then the hidden marker; a bare
# marker comment is also accepted. Quoted examples cannot enter either form.
# No output means "not a record". A null line is a recognized but damaged
# envelope and must remain a candidate so the newest unreadable record blocks.
# Cloud sessions append a "---" + "_Generated by [Claude Code](…)_" footer to
# every comment they post (#2820); that exact trailing block is set aside
# before classifying, so a claim written from a cloud thread reads back.
filter_claim_comments() {
  jq -s --arg m "$CLAIM_MARKER" '
    def marker_start($prefix): test("^[ ]{0,3}" + $prefix);
    def drop_footer:
      if length >= 3 and .[-1] != null
         and (.[-1] | test("^_Generated by \\[Claude Code\\]\\(https://[^ )]+\\)_$"))
         and .[-2] == "---" and .[-3] == ""
      then .[:-3] else . end;
    def record_line($prefix):
      (gsub("\r\n"; "\n") | sub("^\n+"; "") | sub("\n+$"; "") | split("\n") | drop_footer) as $lines
      | if ($lines[0] | test("^🔒 Claimed by `[^`]+` for active work[.]")) then
          if ($lines | length) == 3 and $lines[1] == ""
             and ($lines[2] | marker_start($prefix))
          then $lines[2] else null end
        elif ($lines[0] | marker_start($prefix)) then
          if ($lines | length) == 1 then $lines[0] else null end
        else empty end;
    def decode($line; $prefix):
      if $line == null then null
      else
        (try ($line | capture("^[ ]{0,3}" + $prefix + " *(?<p>.*)-->[ \t]*$") | .p | fromjson)
         catch null) // null
      end
      | if type == "object" then . else null end;
    ("<!-- " + $m + ":") as $prefix
    | [ .[] | .[]? | select(.body != null and (.body | contains($prefix) or contains("🔒 Claimed by ")))
        | (.body | record_line($prefix)) as $line
        | ._claim_payload = decode($line; $prefix) ]'
}

# Pure input mode for estimate logging. Take paginated GitHub comment arrays
# on stdin. It does not resolve a repository, log usage, or change ownership.
estimate_pickup_time() {
  [[ $# == 1 ]] || { printf '%s\n' 'Usage: issue-claim.sh --pickup-time MERGED_AT < comments.json' >&2; return 2; }
  local records result
  records="$(filter_claim_comments)" || return 4
  result="$(printf '%s' "$records" | jq -r --arg bound "$1" '
    def utc:
      . as $text
      | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")
        and ((try (fromdateiso8601 | strftime("%Y-%m-%dT%H:%M:%SZ")) catch null) == $text);
    def holder_ok: type == "string" and length > 0 and all(explode[]; . >= 32 and . != 127);
    if ($bound != "" and ($bound | utc | not)) or any(.[]; (.created_at | utc | not)) then
      empty
    else
      [.[] | select($bound == "" or .created_at <= $bound)]
      | sort_by(.created_at, .id) | last as $record
      | $record._claim_payload as $payload
      | select($payload.holder | holder_ok)
      | ($payload.since | select(utc and . <= $record.created_at)) // $record.created_at
    end')" || return 4
  [[ -n "$result" ]] || return 3
  printf '%s\n' "$result"
}

if [[ "${1:-}" == --pickup-time ]]; then
  shift
  estimate_pickup_time "$@"
  exit $?
fi

# The usage ledger is advisory; an unset HOME must not block ownership checks.
if [[ -n "${HOME:-}" ]]; then
  printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(basename "$0")" "${*//$'\n'/ }" 2>/dev/null >> "$HOME/.claude/script-usage.log" || true
fi

CLAIM_LABEL="in-progress"
# The owner's own to-do list issue (#2539): never startable.
HUMAN_TASKS_LABEL="human-tasks"
GUARD_REF="the issue-claim guard (.claude/rules/issue-planning.md)"

print_help() {
  # Print the leading comment header (everything after the shebang up to the
  # first blank line), stripping the leading "# ".
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
    { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
}

die_usage() {
  echo "issue-claim.sh: $1" >&2
  echo "Run with --help for usage." >&2
  exit 2
}

# --- arg parsing ---------------------------------------------------------------
ISSUE_NUMBER=""
REPO=""
ACTION=""
HOLDER_ARG=""
JSON=0
ALLOW_CLAIMED=0
EXPECT_CLAIM_ID_SET=0
EXPECTED_CLAIM_ID=""
PROVIDER_ARG=""
DEVICE_ARG=""
LABEL_ARG=""
BATCH_ARG=""
BATCH_SIZE_ARG=""
NO_VIEWER=0

set_action() {
  [[ -n "$ACTION" ]] && die_usage "only one of --check / --claim / --release / --renew may be given (got --$ACTION and $1)"
  ACTION="${1#--}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)      print_help; exit 0 ;;
    --check|--claim|--release|--renew) set_action "$1"; shift ;;
    --json)         JSON=1; shift ;;
    --allow-claimed) ALLOW_CLAIMED=1; shift ;;
    --no-viewer)    NO_VIEWER=1; shift ;;
    --repo)
      [[ $# -lt 2 || -z "${2-}" ]] && die_usage "--repo requires a value (owner/repo)"
      REPO="$2"; shift 2 ;;
    --repo=*)
      REPO="${1#--repo=}"
      [[ -z "$REPO" ]] && die_usage "--repo requires a value (owner/repo)"
      shift ;;
    --expect-claim-id)
      [[ $# -ge 2 ]] || die_usage "--expect-claim-id requires an ID or none"
      EXPECTED_CLAIM_ID="$2"; EXPECT_CLAIM_ID_SET=1; shift 2 ;;
    --expect-claim-id=*)
      EXPECTED_CLAIM_ID="${1#--expect-claim-id=}"; EXPECT_CLAIM_ID_SET=1; shift ;;
    --holder)
      [[ $# -lt 2 || -z "${2-}" ]] && die_usage "--holder requires a value"
      HOLDER_ARG="$2"; shift 2 ;;
    --holder=*)
      HOLDER_ARG="${1#--holder=}"
      [[ -z "$HOLDER_ARG" ]] && die_usage "--holder requires a value"
      shift ;;
    --provider|--device|--label)
      # A following option is a missing value; use --flag=VALUE for a literal.
      [[ $# -lt 2 || -z "${2-}" || "${2-}" == --* ]] && die_usage "$1 requires a value"
      case "$1" in
        --provider) PROVIDER_ARG="$2" ;;
        --device)   DEVICE_ARG="$2" ;;
        --label)    LABEL_ARG="$2" ;;
      esac
      shift 2 ;;
    --provider=*|--device=*|--label=*)
      [[ -z "${1#*=}" ]] && die_usage "${1%%=*} requires a value"
      case "$1" in
        --provider=*) PROVIDER_ARG="${1#*=}" ;;
        --device=*)   DEVICE_ARG="${1#*=}" ;;
        --label=*)    LABEL_ARG="${1#*=}" ;;
      esac
      shift ;;
    --batch|--batch-size)
      [[ $# -lt 2 || -z "${2-}" || "${2-}" == --* ]] && die_usage "$1 requires a value"
      case "$1" in
        --batch)      BATCH_ARG="$2" ;;
        --batch-size) BATCH_SIZE_ARG="$2" ;;
      esac
      shift 2 ;;
    --batch=*|--batch-size=*)
      [[ -z "${1#*=}" ]] && die_usage "${1%%=*} requires a value"
      case "$1" in
        --batch=*)      BATCH_ARG="${1#*=}" ;;
        --batch-size=*) BATCH_SIZE_ARG="${1#*=}" ;;
      esac
      shift ;;
    --) shift; break ;;
    -*) die_usage "unknown flag: $1" ;;
    *)
      [[ -n "$ISSUE_NUMBER" ]] && die_usage "unexpected positional argument: $1"
      ISSUE_NUMBER="$1"; shift ;;
  esac
done

[[ -z "$ISSUE_NUMBER" ]] && die_usage "<issue_number> is required"
[[ "$ISSUE_NUMBER" =~ ^[1-9][0-9]*$ ]] || die_usage "<issue_number> must be a positive integer, got: $ISSUE_NUMBER"
[[ -z "$ACTION" ]] && die_usage "one of --check / --claim / --release / --renew is required"
if (( EXPECT_CLAIM_ID_SET )); then
  [[ "$ACTION" == release ]] || die_usage "--expect-claim-id is release-only"
  [[ "$EXPECTED_CLAIM_ID" == none || "$EXPECTED_CLAIM_ID" =~ ^[1-9][0-9]*$ ]] || die_usage "--expect-claim-id requires a positive ID or none"
fi
if [[ -n "$REPO" ]] && ! [[ "$REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
  die_usage "--repo must be owner/repo, got: $REPO"
fi
# --allow-claimed is a write-time override; on --check or --release it would be
# silently inert, and a silently-inert override flag is how an override leaks
# into a config default. Reject it outright instead.
if (( ALLOW_CLAIMED )) && [[ "$ACTION" != "claim" ]]; then
  die_usage "--allow-claimed is only valid with --claim"
fi

# --no-viewer drops the account lookup that every write authorizes against, so
# it is a read-only mode: rejected outright with any action that writes.
if (( NO_VIEWER )) && [[ "$ACTION" != "check" ]]; then
  die_usage "--no-viewer is only valid with --check"
fi

if [[ -n "$PROVIDER_ARG$DEVICE_ARG$LABEL_ARG" && "$ACTION" != claim && "$ACTION" != renew ]]; then
  die_usage "--provider / --device / --label are only valid with --claim or --renew"
fi

if [[ -n "$BATCH_ARG$BATCH_SIZE_ARG" ]]; then
  [[ "$ACTION" == claim || "$ACTION" == renew ]] || die_usage "--batch / --batch-size are only valid with --claim or --renew"
  [[ -n "$BATCH_ARG" && -n "$BATCH_SIZE_ARG" ]] || die_usage "--batch and --batch-size must be given together"
  [[ "$BATCH_SIZE_ARG" =~ ^[1-9][0-9]{0,3}$ ]] || die_usage "--batch-size must be a positive integer up to 9999, got: $BATCH_SIZE_ARG"
fi

for dep in gh jq; do
  command -v "$dep" >/dev/null 2>&1 || { echo "issue-claim.sh: '$dep' not found on PATH" >&2; exit 2; }
done

STALE_HOURS="${CLAIM_STALE_HOURS:-4}"
if ! [[ "$STALE_HOURS" =~ ^[0-9]+$ ]]; then
  die_usage "CLAIM_STALE_HOURS must be a non-negative integer, got: $STALE_HOURS"
fi
# Force base 10: a leading zero (`08`) passes the digit check but is invalid
# octal in shell arithmetic.
STALE_HOURS=$(( 10#$STALE_HOURS ))
# Renewal threshold: half the stale window by default, so live work renews well
# before any other holder can read its claim as stale.
RENEW_MINUTES="${CLAIM_RENEW_MINUTES:-$(( STALE_HOURS * 30 ))}"
if ! [[ "$RENEW_MINUTES" =~ ^[0-9]+$ ]]; then
  die_usage "CLAIM_RENEW_MINUTES must be a non-negative integer, got: $RENEW_MINUTES"
fi
RENEW_MINUTES=$(( 10#$RENEW_MINUTES ))
# A threshold at or past the stale window would let another holder read live
# work as stale (and take it over) before renewal is ever due. Fall back to the
# default half-window instead of honouring it. STALE_HOURS=0 is exempt on
# purpose: every claim is stale at once there, so no threshold can keep it
# fresh, and rejecting it would turn --check/--release into usage errors too
# (accepted residual, issue #1933).
if [[ -n "${CLAIM_RENEW_MINUTES:-}" ]] && (( STALE_HOURS > 0 && RENEW_MINUTES * 60 >= STALE_HOURS * 3600 )); then
  echo "issue-claim.sh: warning — CLAIM_RENEW_MINUTES=$RENEW_MINUTES is not below the ${STALE_HOURS}h stale window; using the default $(( STALE_HOURS * 30 ))m instead" >&2
  RENEW_MINUTES=$(( STALE_HOURS * 30 ))
fi

# --- holder resolution ---------------------------------------------------------
resolve_holder() {
  [[ -n "$HOLDER_ARG" ]] && { printf '%s' "$HOLDER_ARG"; return; }
  [[ -n "${CLAUDE_CLAIM_HOLDER:-}" ]] && { printf '%s' "$CLAUDE_CLAIM_HOLDER"; return; }
  [[ -n "${CLAUDE_SESSION_ID:-}" ]] && { printf '%s' "$CLAUDE_SESSION_ID"; return; }
  local d
  d="$(digest_hex "$(legacy_holder)" 12)" || return 1
  printf 'h-%s' "$d"
}
# legacy_holder [toplevel]: the pre-#2284 default token. Computed only to be
# hashed or to be matched against older markers; it is never written to GitHub.
# The optional argument names another checkout's top level (claimant evidence,
# issue #2366); without it the current checkout is used.
legacy_holder() {
  local host top
  host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown-host)"
  top="${1:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
  printf '%s:%s' "$host" "$top"
}
# digest_hex <text> <n>: first n hex chars of a SHA-256 (cksum as a last resort).
digest_hex() {
  local d=""
  if command -v shasum >/dev/null 2>&1; then
    d="$(printf '%s' "$1" | shasum -a 256 2>/dev/null | cut -c1-64)"
  elif command -v sha256sum >/dev/null 2>&1; then
    d="$(printf '%s' "$1" | sha256sum 2>/dev/null | cut -c1-64)"
  fi
  # No SHA-256 tool: fail closed. A 32-bit checksum could collide and let
  # another checkout read as the same holder, bypassing the claim block.
  if [[ -z "$d" ]]; then
    echo "issue-claim.sh: no shasum or sha256sum found; cannot derive a default holder/device id; pass --holder/--device or set CLAUDE_CLAIM_HOLDER/AGENT_CLAIM_DEVICE" >&2
    return 1
  fi
  printf '%s' "${d:0:$2}"
}
# Append a sentinel so command substitution cannot silently trim a malformed
# holder into the identity of a different thread.
HOLDER="$(resolve_holder && printf '.')"
[[ -n "$HOLDER" ]] || die_usage "could not resolve a holder token"
HOLDER="${HOLDER%.}"
[[ "$HOLDER" =~ [[:cntrl:]] ]] && die_usage "holder must not contain control characters"

# A defaulted holder also answers to the legacy default token, so claims written
# before the digest default stay `mine` (issue #2284). An explicit holder never
# gets an alias.
HOLDER_LEGACY=""
if [[ -z "$HOLDER_ARG" && -z "${CLAUDE_CLAIM_HOLDER:-}" && -z "${CLAUDE_SESSION_ID:-}" ]]; then
  HOLDER_LEGACY="$(legacy_holder)"
fi
# holder_is_mine <token>: true when the token is this holder (or its legacy alias).
holder_is_mine() {
  [[ -n "$1" && ( "$1" == "$HOLDER" || ( -n "$HOLDER_LEGACY" && "$1" == "$HOLDER_LEGACY" ) ) ]]
}

# --- provider / device / label (issue #2284) -----------------------------------
# Values are published in a public comment, so they are restricted to a small
# safe alphabet: no path separators, no markup, no control characters.
FACT_RE='^[A-Za-z0-9._:+@#-][A-Za-z0-9 ._:+@#-]{0,63}$'
valid_fact() { [[ "$1" =~ $FACT_RE ]]; }

resolve_provider() {
  local v="${PROVIDER_ARG:-${AGENT_CLAIM_PROVIDER:-}}"
  if [[ -z "$v" ]]; then
    if [[ -n "${CLAUDECODE:-}" || -n "${CLAUDE_CODE_ENTRYPOINT:-}" || -n "${CLAUDE_SESSION_ID:-}" ]]; then
      v="claude-code"
    elif [[ -n "${CODEX_SANDBOX:-}" || -n "${CODEX_THREAD_ID:-}" || -n "${CODEX_HOME:-}" ]]; then
      v="codex"
    elif [[ -n "${CURSOR_AGENT:-}" || -n "${CURSOR_TRACE_ID:-}" ]]; then
      v="cursor"
    else
      v="unknown"
    fi
  fi
  printf '%s' "$v" | tr '[:upper:]' '[:lower:]'
}
resolve_device() {
  local v="${DEVICE_ARG:-${AGENT_CLAIM_DEVICE:-}}"
  if [[ -z "$v" && -n "${HOME:-}" && -r "$HOME/.claude/device-nickname" ]]; then
    v="$(head -n 1 "$HOME/.claude/device-nickname" 2>/dev/null || true)"
    v="${v%$'\r'}"
    # A free-form nickname file must never block claiming: only this file-sourced
    # value falls back to the hostname-derived id; explicit values stay strict.
    valid_fact "$v" || v=""
  fi
  [[ -n "$v" ]] || v="device-$(digest_hex "$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown-host)" 6)" || return 1
  printf '%s' "$v"
}
RES_PROVIDER=""; RES_DEVICE=""; RES_LABEL=""; RES_BATCH=""; RES_BATCH_SIZE=""
if [[ "$ACTION" == claim || "$ACTION" == renew ]]; then
  RES_PROVIDER="$(resolve_provider)"
  RES_DEVICE="$(resolve_device)" || die_usage "could not resolve a device id"
  RES_LABEL="${LABEL_ARG:-${AGENT_CLAIM_LABEL:-}}"
  RES_BATCH="$BATCH_ARG"; RES_BATCH_SIZE="$BATCH_SIZE_ARG"
  valid_fact "$RES_PROVIDER" || die_usage "provider must be 1-64 chars of letters, digits, space or . _ : + @ # - (got: $RES_PROVIDER)"
  valid_fact "$RES_DEVICE" || die_usage "device must be 1-64 chars of letters, digits, space or . _ : + @ # - (got: $RES_DEVICE)"
  if [[ -n "$RES_LABEL" ]]; then
    valid_fact "$RES_LABEL" || die_usage "label must be 1-64 chars of letters, digits, space or . _ : + @ # - (got: $RES_LABEL)"
  fi
  if [[ -n "$RES_BATCH" ]]; then
    valid_fact "$RES_BATCH" || die_usage "batch must be 1-64 chars of letters, digits, space or . _ : + @ # - (got: $RES_BATCH)"
  fi
fi

# --- API path helpers ----------------------------------------------------------
# {owner}/{repo} resolves from the current checkout unless --repo names one.
REPO_PREFIX="repos/{owner}/{repo}"
[[ -n "$REPO" ]] && REPO_PREFIX="repos/$REPO"

# Select the repo via GH_REPO rather than a `--repo` argument array: an empty
# array expanded under `set -u` is an unbound-variable error in bash 3.2, which
# is the shell macOS ships. GH_REPO is read natively by every `gh` subcommand
# and by the {owner}/{repo} placeholder, so one export covers all of them.
[[ -n "$REPO" ]] && export GH_REPO="$REPO"

# --- REST write helpers (#2820) ------------------------------------------------
# Every write goes over REST. `gh issue edit`, `gh issue comment` and
# `gh label list` call GraphQL, which cloud sessions and Project threads refuse
# (HTTP 403), so a claim written through them always failed closed there.

# uri_encode <text> -> the text percent-encoded for one URL path segment.
uri_encode() { jq -rn --arg s "$1" '$s | @uri'; }

# rest_list <method> <path> <key> <value>... -> one REST call sending the
# values as the JSON array <key>[] (labels or assignees).
rest_list() {
  local method="$1" path="$2" key="$3" v args=()
  shift 3
  for v in "$@"; do args+=(-f "${key}[]=$v"); done
  gh api -X "$method" "$path" ${args[@]+"${args[@]}"} >/dev/null
}

# issue_edit [--add-label L] [--remove-label L] [--add-assignee U|@me]
#            [--remove-assignee U] ... -> the `gh issue edit` flags this script
# uses, one REST call per kind of change: labels added, each label removed,
# assignees added, assignees removed, in that order. Removing a label the
# issue no longer carries (404) is a no-op, as it was under `gh issue edit`.
# Returns non-zero on the first failed call, its error on stderr; calls before
# it have landed, and every caller already handles that partial state.
issue_edit() {
  local add_l=() rm_l=() add_a=() rm_a=() who x out
  while (( $# >= 2 )); do
    who="$2"; [[ "$who" == "@me" ]] && who="$VIEWER"
    case "$1" in
      --add-label)       add_l+=("$2") ;;
      --remove-label)    rm_l+=("$2") ;;
      --add-assignee)    add_a+=("$who") ;;
      --remove-assignee) rm_a+=("$who") ;;
      *) echo "issue_edit: unsupported flag $1" >&2; return 2 ;;
    esac
    shift 2
  done
  local base="$REPO_PREFIX/issues/$ISSUE_NUMBER"
  if (( ${#add_l[@]} > 0 )); then
    rest_list POST "$base/labels" labels ${add_l[@]+"${add_l[@]}"} || return 1
  fi
  if (( ${#rm_l[@]} > 0 )); then
    for x in ${rm_l[@]+"${rm_l[@]}"}; do
      if ! out="$(gh api -X DELETE "$base/labels/$(uri_encode "$x")" 2>&1 >/dev/null)"; then
        [[ "$out" == *"HTTP 404"* ]] || { printf '%s\n' "$out" >&2; return 1; }
      fi
    done
  fi
  if (( ${#add_a[@]} > 0 )); then
    rest_list POST "$base/assignees" assignees ${add_a[@]+"${add_a[@]}"} || return 1
  fi
  if (( ${#rm_a[@]} > 0 )); then
    rest_list DELETE "$base/assignees" assignees ${rm_a[@]+"${rm_a[@]}"} || return 1
  fi
  return 0
}

# --- emit helper ---------------------------------------------------------------
# Populated as the state is read; emit() serializes whatever is known.
VIEWER=""
VERDICT=""
CLAIMANT=""
CLAIMANT_HOLDER=""
CLAIMED_AT=""
CLAIMED_SINCE=""
PREVIOUS_CLAIMED_AT=""
RENEWED="false"
MARKER_ID=""
MARKER_AUTHOR=""
MARKER_SINCE=""
CLAIM_PROVIDER=""
CLAIM_DEVICE=""
CLAIM_LABEL_TEXT=""
CLAIM_BATCH=""
CLAIM_BATCH_SIZE=""
IS_STALE="false"
OVERRIDDEN="false"
# The repository actually read: --repo, else the issue's repository_url (#2366).
RESOLVED_REPO="$REPO"
# Lifecycle vs ownership (issue #2517). Empty until a successful read fills them.
ISSUE_STATE=""
CLAIM_STATE=""
# Claimant evidence for --check (issue #2366). Empty = not computed (null).
EV_IS_VIEWER=""
EV_DEVICE_LOCAL=""
EV_CHECKOUT=""
EV_FORM=""
EV_CHECKOUT_HOLDER=""

# emit <verdict> <exit_code> <reason>
emit() {
  local verdict="$1" code="$2" reason="$3" observed_claim_id=null
  if [[ "$ACTION" == check && "${W_ID:-}" =~ ^[1-9][0-9]*$ ]]; then
    observed_claim_id="$W_ID"
  fi
  if [[ "$JSON" -eq 1 ]]; then
    jq -cn \
      --argjson issue "$ISSUE_NUMBER" \
      --arg repo "${RESOLVED_REPO:-$REPO}" \
      --arg civ "$EV_IS_VIEWER" \
      --arg cdl "$EV_DEVICE_LOCAL" \
      --arg cco "$EV_CHECKOUT" \
      --arg cform "$EV_FORM" \
      --arg cch "$EV_CHECKOUT_HOLDER" \
      --arg viewer "$VIEWER" \
      --arg holder "$HOLDER" \
      --arg verdict "$verdict" \
      --arg issue_state "$ISSUE_STATE" \
      --arg claim_state "$CLAIM_STATE" \
      --arg claimant "$CLAIMANT" \
      --arg claimant_holder "$CLAIMANT_HOLDER" \
      --arg provider "$CLAIM_PROVIDER" \
      --arg device "$CLAIM_DEVICE" \
      --arg label "$CLAIM_LABEL_TEXT" \
      --arg batch "$CLAIM_BATCH" \
      --arg batch_size "$CLAIM_BATCH_SIZE" \
      --argjson claim_comment_id "$observed_claim_id" \
      --arg claimed_at "$CLAIMED_AT" \
      --arg claimed_since "$CLAIMED_SINCE" \
      --arg previous_claimed_at "$PREVIOUS_CLAIMED_AT" \
      --argjson renewed "$RENEWED" \
      --argjson stale "$IS_STALE" \
      --argjson overridden "$OVERRIDDEN" \
      --arg reason "$reason" \
      '{issue: $issue,
        repo: (if $repo == "" then null else $repo end),
        viewer: (if $viewer == "" then null else $viewer end),
        holder: $holder,
        verdict: $verdict,
        issue_state: (if ($issue_state == "open" or $issue_state == "closed") then $issue_state else null end),
        claim_state: (if ($claim_state == "unclaimed" or $claim_state == "mine" or $claim_state == "claimed" or $claim_state == "stale") then $claim_state else null end),
        claimant: (if $claimant == "" then null else $claimant end),
        claimant_holder: (if $claimant_holder == "" then null else $claimant_holder end),
        provider: (if $provider == "" then null else $provider end),
        device: (if $device == "" then null else $device end),
        label: (if $label == "" then null else $label end),
        claim_comment_id: $claim_comment_id,
        claimed_at: (if $claimed_at == "" then null else $claimed_at end),
        claimed_since: (if $claimed_since == "" then null else $claimed_since end),
        previous_claimed_at: (if $previous_claimed_at == "" then null else $previous_claimed_at end),
        renewed: $renewed,
        stale: $stale,
        overridden: $overridden,
        reason: $reason}
       | if $batch == "" then . else . + {batch: $batch, batch_size: ($batch_size | tonumber)} end
       | if $civ == "" then . else . + {
           claimant_is_viewer: ($civ == "true"),
           claimant_device_is_local: ($cdl == "true"),
           claimant_checkout: (if $cco == "" then null else $cco end),
           claimant_checkout_holder_form: (if $cform == "" then null else $cform end),
           claimant_checkout_holder: (if $cch == "" then null else $cch end)} end'
  else
    printf '%s\n' "$verdict"
  fi
  # Non-startable verdicts, the stale warning, and the override statement all go
  # to stderr so a caller reading only the exit code still surfaces a message.
  case "$verdict" in
    claimed|unknown) echo "issue-claim.sh: $reason" >&2 ;;
    stale)           echo "issue-claim.sh: $reason" >&2 ;;
    *)               [[ "$code" -eq 5 ]] && echo "issue-claim.sh: $reason" >&2 ;;
  esac
  [[ "$OVERRIDDEN" == "true" ]] && echo "issue-claim.sh: OVERRIDE — proceeding past a live claim on issue #$ISSUE_NUMBER because --allow-claimed was passed. This is only valid as an explicit per-issue instruction from the user; it is never a default." >&2
  exit "$code"
}

fail_closed() {
  emit unknown 4 "$1 — claim state undetermined; treat issue #$ISSUE_NUMBER as claimed (fail-closed per $GUARD_REF)"
}

# --- resolve the authenticated viewer ------------------------------------------
# --no-viewer (check-only) skips it: VIEWER stays empty and --json says null.
if (( ! NO_VIEWER )); then
  VIEWER="$(gh api user --jq '.login' 2>/dev/null || true)"
  if [[ -z "$VIEWER" || "$VIEWER" == "null" ]]; then
    fail_closed "could not resolve the authenticated user (gh api user failed)"
  fi
fi

# --- read the issue ------------------------------------------------------------
ERR_FILE="$(mktemp)"
trap 'rm -f "$ERR_FILE" 2>/dev/null' EXIT

if ! ISSUE_JSON="$(gh api "$REPO_PREFIX/issues/$ISSUE_NUMBER" 2>"$ERR_FILE")"; then
  # ERE for BSD/macOS grep portability (pr-authorship.sh lesson).
  if grep -qiE "http 404|not found|could not resolve|no such" "$ERR_FILE"; then
    emit unknown 3 "issue #$ISSUE_NUMBER not found${REPO:+ in $REPO} — cannot act"
  fi
  fail_closed "gh api failed reading issue #$ISSUE_NUMBER ($(tr '\n' ' ' < "$ERR_FILE"))"
fi

# Report which repository was read even without --repo (issue #2366), from data
# already fetched. Never changes a verdict; an unreadable value stays null.
REPO_RE='^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$'
if [[ -z "$RESOLVED_REPO" ]]; then
  RESOLVED_REPO="$(printf '%s' "$ISSUE_JSON" | jq -r '(.repository_url // "") | if type == "string" then (capture("/repos/(?<r>[^/]+/[^/]+)$").r // "") else "" end' 2>/dev/null || true)"
  [[ "$RESOLVED_REPO" =~ $REPO_RE ]] || RESOLVED_REPO=""
fi

ISSUE_STATE="$(printf '%s' "$ISSUE_JSON" | jq -r 'if (.state == "open" or .state == "closed") then .state else "" end' 2>/dev/null || true)"
HAS_LABEL="$(printf '%s' "$ISSUE_JSON" | jq -r --arg l "$CLAIM_LABEL" '[.labels[]?.name] | index($l) != null' 2>/dev/null || echo "ERR")"
[[ "$HAS_LABEL" == "ERR" ]] && fail_closed "could not parse issue #$ISSUE_NUMBER labels"
ASSIGNEES="$(printf '%s' "$ISSUE_JSON" | jq -r '[.assignees[]?.login] | join(" ")' 2>/dev/null || echo "ERR")"
[[ "$ASSIGNEES" == "ERR" ]] && fail_closed "could not parse issue #$ISSUE_NUMBER assignees"

# The owner's `human-tasks` list issue (#2539) holds the owner's own to-dos: it is never
# agent work, so --check and --claim report it as not startable (verdict
# `claimed`, exit 1 — the existing "skip it" contract every caller already
# honours). --allow-claimed does not lift it; --release and --renew are unaffected.
if [[ "$ACTION" == check || "$ACTION" == claim ]]; then
  IS_HUMAN_TASKS="$(printf '%s' "$ISSUE_JSON" | jq -r --arg l "$HUMAN_TASKS_LABEL" '[.labels[]?.name | ascii_downcase] | index($l) != null' 2>/dev/null || echo "ERR")"
  [[ "$IS_HUMAN_TASKS" == "ERR" ]] && fail_closed "could not parse issue #$ISSUE_NUMBER labels"
  if [[ "$IS_HUMAN_TASKS" == "true" ]]; then
    emit claimed 1 "issue #$ISSUE_NUMBER is the owner's $HUMAN_TASKS_LABEL list — the owner's own to-dos, never agent work; not startable, and --allow-claimed does not override it"
  fi
fi

# --- read the claim comment ----------------------------------------------------
# The marker is an HTML comment so it renders invisibly, and carries the holder
# token + claimant login as JSON. Newest matching comment wins.
if ! COMMENTS_JSON="$(gh api --paginate "$REPO_PREFIX/issues/$ISSUE_NUMBER/comments?per_page=100" 2>"$ERR_FILE")"; then
  fail_closed "gh api failed reading issue #$ISSUE_NUMBER comments ($(tr '\n' ' ' < "$ERR_FILE"))"
fi

# --paginate concatenates one JSON array per page; -s flattens them into one.
CLAIM_COMMENTS="$(printf '%s' "$COMMENTS_JSON" | filter_claim_comments 2>/dev/null || echo "ERR")"
[[ "$CLAIM_COMMENTS" == "ERR" ]] && fail_closed "could not parse issue #$ISSUE_NUMBER comments"

# Select the winning (newest) claim comment and parse its payload. The payload
# is the JSON object between the marker prefix and the closing " -->". Ties on
# created_at break on the comment id, so "which marker wins" is deterministic —
# renewal verification compares winners by id. One jq pass emits the winner's
# fields separated by US (0x1f): a non-whitespace IFS keeps empty fields
# positional, which a tab would not. Reject control bytes before serialization:
# a payload separator or NUL can shift or truncate a holder in Bash. A present
# but unreadable winner is not an empty marker list.
#
# parse_winner <claim-comments-json> -> sets W_ID W_AUTHOR W_HOLDER W_LOGIN W_SINCE W_AT
#   plus W_PROVIDER W_DEVICE W_LABEL (empty for a marker older than issue #2284)
# An empty array is a successful read of absence; any unreadable winner is nonzero.
parse_winner() {
  W_ID=""; W_AUTHOR=""; W_HOLDER=""; W_LOGIN=""; W_SINCE=""; W_AT=""
  W_PROVIDER=""; W_DEVICE=""; W_LABEL=""; W_BATCH=""; W_BATCH_SIZE=""
  [[ "$1" == '[]' ]] && return 0
  local rec
  rec="$(printf '%s' "$1" | jq -r '
    (sort_by(.created_at, .id) | last) as $c
    | $c._claim_payload as $p
    | select(($p.holder | type) == "string" and ($p.holder | length) > 0)
    | [($c.id // ""), ($c.user.login // ""), ($p.holder // ""), ($p.login // ""),
       ($p.since // ""), ($c.created_at // ""),
       (if ($p.provider | type) == "string" then $p.provider else "" end),
       (if ($p.device | type) == "string" then $p.device else "" end),
       (if ($p.label | type) == "string" then $p.label else "" end),
       (if ($p.batch | type) == "string" and ($p.batch_size | type) == "number" and ($p.batch_size | floor) >= 1 and ($p.batch_size | floor) <= 9999 then $p.batch else "" end),
       (if ($p.batch | type) == "string" and ($p.batch_size | type) == "number" and ($p.batch_size | floor) >= 1 and ($p.batch_size | floor) <= 9999 then ($p.batch_size | floor) else "" end)]
    | map(tostring)
    | select(all(.[]; all(explode[]; . >= 32 and . != 127)))
    | join("\u001f")' 2>/dev/null)" || return 1
  [[ -n "$rec" ]] || return 1
  IFS=$'\x1f' read -r W_ID W_AUTHOR W_HOLDER W_LOGIN W_SINCE W_AT W_PROVIDER W_DEVICE W_LABEL W_BATCH W_BATCH_SIZE <<<"$rec"
}

# read_claim_comments -> stdout: the claim-marker comments as one JSON array.
# Returns non-zero on any read or parse failure (callers fail closed). Used for
# the renewal's verification re-read; the initial read above keeps its own
# distinct error messages.
read_claim_comments() {
  local raw
  raw="$(gh api --paginate "$REPO_PREFIX/issues/$ISSUE_NUMBER/comments?per_page=100" 2>"$ERR_FILE")" || return 1
  printf '%s' "$raw" | filter_claim_comments 2>/dev/null
}

parse_winner "$CLAIM_COMMENTS" || fail_closed "newest claim marker for issue #$ISSUE_NUMBER is unreadable"
MARKER_ID="$W_ID"
MARKER_AUTHOR="$W_AUTHOR"
CLAIMANT_HOLDER="$W_HOLDER"
CLAIMANT="$W_LOGIN"
CLAIMED_AT="$W_AT"
MARKER_SINCE="$W_SINCE"
CLAIM_PROVIDER="$W_PROVIDER"
CLAIM_DEVICE="$W_DEVICE"
CLAIM_LABEL_TEXT="$W_LABEL"
CLAIM_BATCH="$W_BATCH"; CLAIM_BATCH_SIZE="$W_BATCH_SIZE"

HAS_CLAIM_COMMENT=0
[[ -n "$CLAIMANT_HOLDER" ]] && HAS_CLAIM_COMMENT=1

# --- fallback timestamp: the label's most recent `labeled` timeline event ------
# Only needed when the label was applied without a claim comment (a human
# labelling the issue by hand). Skipped otherwise so the common path stays at
# three API reads.
if [[ "$HAS_LABEL" == "true" && "$HAS_CLAIM_COMMENT" -eq 0 ]]; then
  if ! TIMELINE_JSON="$(gh api --paginate "$REPO_PREFIX/issues/$ISSUE_NUMBER/timeline?per_page=100" 2>"$ERR_FILE")"; then
    fail_closed "gh api failed reading issue #$ISSUE_NUMBER timeline ($(tr '\n' ' ' < "$ERR_FILE"))"
  fi
  CLAIMED_AT="$(printf '%s' "$TIMELINE_JSON" | jq -rs --arg l "$CLAIM_LABEL" '
    [ .[] | .[]? | select(.event == "labeled" and .label.name == $l) ]
    | if length == 0 then "" else (sort_by(.created_at) | last | .created_at) end' 2>/dev/null || printf '')"
fi

# --- staleness -----------------------------------------------------------------
# Portable epoch conversion: GNU date and BSD date disagree on -d/-j, so parse
# the ISO-8601 timestamp arithmetically instead of shelling out to either.
iso_to_epoch() {
  local ts="$1"
  [[ -z "$ts" ]] && { printf ''; return; }
  printf '%s' "$ts" | awk '
    match($0, /^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})/) {
      y = substr($0,1,4)+0; mo = substr($0,6,2)+0; d = substr($0,9,2)+0
      h = substr($0,12,2)+0; mi = substr($0,15,2)+0; s = substr($0,18,2)+0
      # Days since the Unix epoch via the civil-from-days algorithm.
      yy = y - (mo <= 2 ? 1 : 0)
      era = int((yy >= 0 ? yy : yy - 399) / 400)
      yoe = yy - era * 400
      doy = int((153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5) + d - 1
      doe = yoe * 365 + int(yoe/4) - int(yoe/100) + doy
      days = era * 146097 + doe - 719468
      print days * 86400 + h * 3600 + mi * 60 + s
    }'
}

# claimed_since: the original pickup time. A renewed marker carries it as the
# payload `since`; an unparseable or absent `since` falls back to created_at.
CLAIMED_SINCE="$CLAIMED_AT"
if [[ -n "$MARKER_SINCE" && -n "$(iso_to_epoch "$MARKER_SINCE")" ]]; then
  CLAIMED_SINCE="$MARKER_SINCE"
fi

NOW_EPOCH="$(date -u +%s)"
CLAIMED_EPOCH="$(iso_to_epoch "$CLAIMED_AT")"
AGE_SECONDS=""
if [[ -n "$CLAIMED_EPOCH" ]]; then
  AGE_SECONDS=$(( NOW_EPOCH - CLAIMED_EPOCH ))
fi

is_stale() {
  # A claim with no readable timestamp cannot be aged out. Fail closed: it stays
  # a live claim rather than expiring instantly into "startable".
  [[ -z "$AGE_SECONDS" ]] && return 1
  (( AGE_SECONDS > STALE_HOURS * 3600 ))
}

# --- verdict -------------------------------------------------------------------
# A claim exists when EITHER artifact is present: the comment (written by this
# script) or the label (which a human may apply by hand). Requiring both would
# let a half-written claim read as unclaimed.
CLAIM_EXISTS=0
[[ "$HAS_LABEL" == "true" || "$HAS_CLAIM_COMMENT" -eq 1 ]] && CLAIM_EXISTS=1

if (( ! CLAIM_EXISTS )); then
  VERDICT="unclaimed"
elif [[ "$HAS_CLAIM_COMMENT" -eq 1 ]] && holder_is_mine "$CLAIMANT_HOLDER"; then
  VERDICT="mine"
elif is_stale; then
  VERDICT="stale"
  IS_STALE="true"
else
  VERDICT="claimed"
fi
# Ownership classification, kept even when --check / --claim later report
# unknown for a closed issue. Unset on every path that failed before this.
CLAIM_STATE="$VERDICT"

viewer_owns_claim() {
  # Account-level ownership, for --release only (see the header's asymmetry
  # note). True when the claim comment is the viewer's, or when there is no
  # claim comment but the viewer is assigned alongside the label.
  if [[ "$HAS_CLAIM_COMMENT" -eq 1 ]]; then
    [[ "$CLAIMANT" == "$VIEWER" ]]
  else
    [[ " $ASSIGNEES " == *" $VIEWER "* ]]
  fi
}

describe_claim() {
  local who="${CLAIMANT:-an unknown account}"
  local when="${CLAIMED_AT:-an unrecorded time}"
  local facts=""
  [[ -n "$CLAIM_PROVIDER" ]] && facts+=", provider $CLAIM_PROVIDER"
  [[ -n "$CLAIM_DEVICE" ]] && facts+=", device $CLAIM_DEVICE"
  [[ -n "$CLAIM_LABEL_TEXT" ]] && facts+=", label $CLAIM_LABEL_TEXT"
  [[ -n "$CLAIM_BATCH" ]] && facts+=", batch $CLAIM_BATCH (one of $CLAIM_BATCH_SIZE)"
  printf 'issue #%s is already being worked — claimed by %s (holder %s%s) at %s' \
    "$ISSUE_NUMBER" "$who" "${CLAIMANT_HOLDER:-unknown}" "$facts" "$when"
}

# compute_claimant_evidence: for a claimed/stale verdict with a readable marker
# holder, report whether the claim is this account's, from this device, and
# from which local worktree's checkout-default holder (issue #2366). Evidence
# only: it never changes the verdict, the exit code or holder precedence, and a
# sibling worktree's default never counts as `mine`. The reported checkout
# holder is derived locally from that worktree's path with the same formula as
# the default holder; it is never copied from the marker.
compute_claimant_evidence() {
  [[ "$VERDICT" == claimed || "$VERDICT" == stale ]] || return 0
  [[ -n "$CLAIMANT_HOLDER" ]] || return 0
  # Without a viewer there is no account to compare against; report no evidence.
  (( NO_VIEWER )) && return 0
  if [[ "$CLAIMANT" == "$VIEWER" && "$MARKER_AUTHOR" == "$VIEWER" ]]; then
    EV_IS_VIEWER=true
  else
    EV_IS_VIEWER=false
  fi
  local dev
  dev="$(resolve_device 2>/dev/null)" || dev=""
  if [[ -n "$CLAIM_DEVICE" && "$CLAIM_DEVICE" == "$dev" ]]; then
    EV_DEVICE_LOCAL=true
  else
    EV_DEVICE_LOCAL=false
  fi
  [[ "$EV_IS_VIEWER" == true ]] || return 0
  local line path top legacy d
  while IFS= read -r line; do
    [[ "$line" == "worktree "* ]] || continue
    path="${line#worktree }"
    top="$(git -C "$path" rev-parse --show-toplevel 2>/dev/null)" || top="$path"
    legacy="$(legacy_holder "$top")"
    if [[ "$CLAIMANT_HOLDER" == "$legacy" ]]; then
      EV_CHECKOUT="$top"; EV_FORM=legacy; EV_CHECKOUT_HOLDER="$legacy"; return 0
    fi
    d="$(digest_hex "$legacy" 12 2>/dev/null)" || continue
    if [[ "$CLAIMANT_HOLDER" == "h-$d" ]]; then
      EV_CHECKOUT="$top"; EV_FORM=digest; EV_CHECKOUT_HOLDER="h-$d"; return 0
    fi
  done < <(git worktree list --porcelain 2>/dev/null)
  return 0
}

# --- action: --check -----------------------------------------------------------
if [[ "$ACTION" == "check" ]]; then
  compute_claimant_evidence
  # A closed issue is not startable (issue #2517). Only the unclaimed
  # classification changes: mine / claimed / stale stay ownership receipts,
  # and --release / --renew still see the classifier above. A missing or
  # unexpected state does not take this path.
  if [[ "$ISSUE_STATE" == "closed" && "$VERDICT" == "unclaimed" ]]; then
    emit unknown 4 "issue #$ISSUE_NUMBER is closed — not startable; no claim observed"
  fi
  case "$VERDICT" in
    unclaimed) emit unclaimed 0 "issue #$ISSUE_NUMBER is unclaimed — startable" ;;
    mine)      emit mine 0 "issue #$ISSUE_NUMBER is already claimed by this thread (holder $HOLDER) — startable" ;;
    stale)
      if [[ "$ISSUE_STATE" == "closed" ]]; then
        emit stale 0 "$(describe_claim), which is older than the ${STALE_HOURS}h stale window — the issue is closed, so this is a holder receipt, not a start; --claim writes nothing"
      fi
      emit stale 0 "$(describe_claim), which is older than the ${STALE_HOURS}h stale window — proceeding is allowed; surface this as a warning, not a block" ;;
    claimed)   emit claimed 1 "$(describe_claim). Skipping. Only an explicit per-issue instruction from the user (\"start it anyway\") authorizes starting it, per $GUARD_REF." ;;
  esac
fi

# --- action: --release ---------------------------------------------------------
if [[ "$ACTION" == "release" ]]; then
  if (( ! CLAIM_EXISTS )); then
    emit unclaimed 0 "issue #$ISSUE_NUMBER holds no claim — nothing to release"
  fi
  if (( EXPECT_CLAIM_ID_SET )); then
    if [[ ( "$EXPECTED_CLAIM_ID" == none && "$HAS_CLAIM_COMMENT" -ne 0 ) \
          || ( "$EXPECTED_CLAIM_ID" != none && "${W_ID:-}" != "$EXPECTED_CLAIM_ID" ) ]]; then
      emit "$VERDICT" 5 "claim identity changed on issue #$ISSUE_NUMBER — observed claim $EXPECTED_CLAIM_ID is no longer current; nothing released"
    fi
  fi
  if ! viewer_owns_claim; then
    # Never touch a collaborator's claim (issue #732). Not an error: releasing
    # what isn't yours was never the job.
    emit "$VERDICT" 0 "issue #$ISSUE_NUMBER is claimed by ${CLAIMANT:-another account}, not you ($VIEWER) — left untouched"
  fi

  RELEASE_ERRORS=0

  # ORDER MATTERS: comments first, label last.
  #
  # A release can fail part-way, and the two possible half-states are not
  # equally safe. The `in-progress` label is the cheap index every batch reader
  # uses to narrow a backlog before calling --check at all (`/wave` Step 2), so
  # a claim comment left WITHOUT the label is invisible to those readers and
  # reads as unclaimed. The reverse — label without comment — still shows up in
  # every batch scan and still blocks. Removing the label last makes the label a
  # superset of the claim at every intermediate point, so a partial failure
  # degrades toward over-blocking (which expires on its own) rather than toward
  # a missed claim (which does not).
  while IFS= read -r cid; do
    [[ -z "$cid" ]] && continue
    gh api -X DELETE "$REPO_PREFIX/issues/comments/$cid" >/dev/null 2>"$ERR_FILE" || RELEASE_ERRORS=1
  done < <(printf '%s' "$CLAIM_COMMENTS" | jq -r --arg v "$VIEWER" \
    '.[] | select((.user.login // "") == $v) | .id' 2>/dev/null || true)

  # A scoped cleanup deletes only the IDs captured above. If a later marker
  # appeared meanwhile, retain the index metadata for its owner.
  if (( EXPECT_CLAIM_ID_SET && ! RELEASE_ERRORS )); then
    REMAINING_CLAIMS=$(read_claim_comments) || fail_closed "could not verify scoped release on issue #$ISSUE_NUMBER; metadata retained"
    if ! printf '%s' "$REMAINING_CLAIMS" | jq -e 'length == 0' >/dev/null 2>&1; then
      emit unknown 5 "claim markers remain after scoped release on issue #$ISSUE_NUMBER; metadata retained"
    fi
  fi

  # Ordering alone is not enough — the label must also be WITHHELD when a comment
  # delete failed. Dropping it anyway would produce exactly the comment-without-
  # label state the ordering exists to prevent, just one step later.
  if (( ! RELEASE_ERRORS )); then
    EDIT_ARGS=()
    [[ "$HAS_LABEL" == "true" ]] && EDIT_ARGS+=(--remove-label "$CLAIM_LABEL")
    [[ " $ASSIGNEES " == *" $VIEWER "* ]] && EDIT_ARGS+=(--remove-assignee "$VIEWER")
    if (( ${#EDIT_ARGS[@]} > 0 )); then
      issue_edit "${EDIT_ARGS[@]}" >/dev/null 2>"$ERR_FILE" || RELEASE_ERRORS=1
    fi
  fi

  if (( RELEASE_ERRORS )); then
    fail_closed "release of issue #$ISSUE_NUMBER partially failed ($(tr '\n' ' ' < "$ERR_FILE"))"
  fi
  CLAIMANT=""; CLAIMANT_HOLDER=""; CLAIMED_AT=""; CLAIMED_SINCE=""; IS_STALE="false"
  CLAIM_PROVIDER=""; CLAIM_DEVICE=""; CLAIM_LABEL_TEXT=""; CLAIM_BATCH=""; CLAIM_BATCH_SIZE=""
  emit unclaimed 0 "released the claim on issue #$ISSUE_NUMBER"
fi

# --- shared write helpers ------------------------------------------------------
# Create the label idempotently, over REST (#2820). An existing label is
# reused, never recreated; a failed create is left for the label write itself
# to report, since adding a missing label to an issue creates it.
ensure_label() {
  if ! gh api "$REPO_PREFIX/labels/$(uri_encode "$CLAIM_LABEL")" >/dev/null 2>&1; then
    gh api -X POST "$REPO_PREFIX/labels" \
      -f name="$CLAIM_LABEL" \
      -f color=FBCA04 \
      -f description="A thread is actively working this issue (issue-claim.sh)" \
      >/dev/null 2>&1 || true
  fi
}

# claim_body <payload-json> <provider> <device> [label] [batch] [batch-size] ->
# the visible claim comment, marker included. The sentence names who holds the
# claim (#2284) and, for a batch claim, that it is one of N taken together
# (#2286). It stays ONE line: the marker classifier accepts only that shape.
claim_body() {
  printf '%s\n\n%s\n' \
    "🔒 Claimed by \`$VIEWER\` for active work. Held by $2 on device $3${4:+ (run: $4)}.${5:+ One of ${6:-several} claimed together (batch $5).} It will be released when this issue's PR merges or when the issue closes; it becomes stale if not renewed within ${STALE_HOURS}h." \
    "<!-- $CLAIM_MARKER: $1 -->"
}

# --- renewal (issue #1914) -----------------------------------------------------
renew_due() {
  [[ -n "$AGE_SECONDS" ]] && (( AGE_SECONDS > RENEW_MINUTES * 60 ))
}

# Issue-snapshot predicates (take the issue JSON as $1).
issue_is_closed()  { [[ "$(printf '%s' "$1" | jq -r '.state // ""' 2>/dev/null)" == "closed" ]]; }
issue_has_label()  { [[ "$(printf '%s' "$1" | jq -r --arg l "$CLAIM_LABEL" '[.labels[]?.name] | index($l) != null' 2>/dev/null)" == "true" ]]; }
issue_has_viewer() { [[ "$(printf '%s' "$1" | jq -r --arg v "$VIEWER" '[.assignees[]?.login] | index($v) != null' 2>/dev/null)" == "true" ]]; }

# repair_claim_metadata (issue #1933): a not-due, authorized, same-holder call
# on an open issue re-adds a missing label and/or viewer assignee. The marker is
# the claim; the label is the index batch readers (/wave) filter on, so a fresh
# marker without it reads as unclaimed to them. Reaches that state: a failed
# label re-assert after a renewal POST (exit 4), or a release that removed the
# label after a renewal's final re-read. Best effort — a failed repair warns and
# leaves the verdict alone; the next call tries again.
#
# Why this cannot resurrect a release in flight: the issue is read before the
# comments, and --release deletes markers before it removes the label. So
# "label gone, marker present" here means the label went first — never the
# middle of a release of this marker.
repair_claim_metadata() {
  local args=()
  [[ "$HAS_LABEL" != "true" ]] && args+=(--add-label "$CLAIM_LABEL")
  [[ " $ASSIGNEES " != *" $VIEWER "* ]] && args+=(--add-assignee "@me")
  (( ${#args[@]} == 0 )) && return 0
  # The caller's open check used the startup snapshot; an issue closed since
  # then must not be re-labelled. Re-read right before the edit, and once
  # more after it to roll back a close that landed in between (narrows the
  # window; no compare-and-set exists on GitHub).
  local fresh=""
  if ! fresh="$(gh api "$REPO_PREFIX/issues/$ISSUE_NUMBER" 2>/dev/null)" || issue_is_closed "$fresh"; then
    return 0
  fi
  [[ "$HAS_LABEL" != "true" ]] && ensure_label
  if issue_edit "${args[@]}" >/dev/null 2>"$ERR_FILE"; then
    REPAIR_NOTE="; re-asserted the missing label/assignee"
    if fresh="$(gh api "$REPO_PREFIX/issues/$ISSUE_NUMBER" 2>/dev/null)" && issue_is_closed "$fresh"; then
      local undo=()
      [[ "$HAS_LABEL" != "true" ]] && undo+=(--remove-label "$CLAIM_LABEL")
      [[ " $ASSIGNEES " != *" $VIEWER "* ]] && undo+=(--remove-assignee "$VIEWER")
      if issue_edit "${undo[@]}" >/dev/null 2>&1; then
        REPAIR_NOTE="; the issue closed during the label/assignee repair, which was rolled back"
      else
        REPAIR_NOTE="; the issue closed during the label/assignee repair and rolling it back failed — clear it with: issue-claim.sh $ISSUE_NUMBER --release"
      fi
    fi
  else
    echo "issue-claim.sh: warning — issue #$ISSUE_NUMBER carries this holder's marker but lacks the in-progress label or assignee, and re-adding them failed ($(tr '\n' ' ' < "$ERR_FILE")); label-filtering readers (/wave) may not see the claim until the next --renew or --claim repairs it" >&2
  fi
}
REPAIR_NOTE=""

# withdraw_markers <ids-newline> <context>: best-effort delete of this run's
# own markers. Each id must come from this run (the POST or its nonce).
withdraw_markers() {
  local rid
  while IFS= read -r rid; do
    [[ -z "$rid" ]] && continue
    gh api -X DELETE "$REPO_PREFIX/issues/comments/$rid" >/dev/null 2>&1 \
      || echo "issue-claim.sh: warning — could not withdraw this run's marker $rid on issue #$ISSUE_NUMBER $2; delete only that comment with: gh api -X DELETE $REPO_PREFIX/issues/comments/$rid (an account-level --release could also clear another holder's claim)" >&2
  done <<<"$1"
}

# emit_renew_released <label-note>: exit 5 `released`, reporting the parsed
# winner (W_*) as the current claimant when it is not this holder's.
emit_renew_released() {
  local v="unclaimed"
  CLAIM_PROVIDER="$W_PROVIDER"; CLAIM_DEVICE="$W_DEVICE"; CLAIM_LABEL_TEXT="$W_LABEL"
  CLAIM_BATCH="$W_BATCH"; CLAIM_BATCH_SIZE="$W_BATCH_SIZE"
  if [[ -n "$W_ID" ]] && ! { holder_is_mine "$W_HOLDER" && [[ "$W_AUTHOR" == "$VIEWER" ]]; }; then
    v="claimed"; CLAIMANT="$W_LOGIN"; CLAIMANT_HOLDER="$W_HOLDER"; CLAIMED_AT="$W_AT"; CLAIMED_SINCE="$W_AT"
  else
    CLAIMANT=""; CLAIMANT_HOLDER=""; CLAIMED_AT=""; CLAIMED_SINCE=""
    CLAIM_PROVIDER=""; CLAIM_DEVICE=""; CLAIM_LABEL_TEXT=""; CLAIM_BATCH=""; CLAIM_BATCH_SIZE=""
  fi
  IS_STALE="false"
  emit "$v" 5 "released — the claim on issue #$ISSUE_NUMBER was released (or the issue closed) while this renewal was in flight; this run's marker was withdrawn and $1 — ownership is lost, stop and report"
}

# emit_renew_superseded: exit 5 `superseded`, reporting the parsed foreign
# winner (W_*). The caller has already withdrawn this run's own markers.
emit_renew_superseded() {
  CLAIMANT="$W_LOGIN"; CLAIMANT_HOLDER="$W_HOLDER"; CLAIMED_AT="$W_AT"
  CLAIMED_SINCE="$W_AT"; MARKER_ID="$W_ID"; MARKER_AUTHOR="$W_AUTHOR"
  CLAIM_PROVIDER="$W_PROVIDER"; CLAIM_DEVICE="$W_DEVICE"; CLAIM_LABEL_TEXT="$W_LABEL"
  CLAIM_BATCH="$W_BATCH"; CLAIM_BATCH_SIZE="$W_BATCH_SIZE"
  # A renewed winner carries its original pickup time as `since`.
  if [[ -n "$W_SINCE" && -n "$(iso_to_epoch "$W_SINCE")" ]]; then
    CLAIMED_SINCE="$W_SINCE"
  fi
  local v="claimed" w_epoch
  w_epoch="$(iso_to_epoch "$W_AT")"
  if [[ -n "$w_epoch" ]] && (( $(date -u +%s) - w_epoch > STALE_HOURS * 3600 )); then
    v="stale"; IS_STALE="true"
  else
    IS_STALE="false"
  fi
  emit "$v" 5 "superseded — a newer claim by ${W_LOGIN:-an unknown account} (holder ${W_HOLDER:-unknown}) won issue #$ISSUE_NUMBER while this renewal was in flight; ownership is lost — stop and report"
}

# The holder token alone is not proof of ownership: another account could pass
# the same string. Renewal additionally needs the marker's payload login and
# its comment author to be the viewer — the account whose own comments the
# cleanup step is allowed to delete.
renew_authorized() {
  [[ "$CLAIMANT" == "$VIEWER" && "$MARKER_AUTHOR" == "$VIEWER" ]]
}

# winner_is_ours: the parsed winner (W_*) is a viewer-authored marker for this
# holder other than the one being replaced.
winner_is_ours() {
  [[ -n "$W_ID" && "$W_ID" != "$1" ]] && holder_is_mine "$W_HOLDER" \
    && [[ "$W_AUTHOR" == "$VIEWER" && "$W_LOGIN" == "$VIEWER" ]]
}

# own_run_markers <claim-comments-json> -> ids (one per line) of the
# viewer-authored markers carrying this run's nonce (payload `run`). The nonce
# is the only proof a marker is this run's own: a sibling same-holder renewal's
# marker is otherwise indistinguishable, so nothing is ever reconciled or
# withdrawn by holder or by id order.
own_run_markers() {
  printf '%s' "$1" | jq -r --arg v "$VIEWER" --arg r "$RUN_NONCE" '
    .[] | select((.user.login // "") == $v and ._claim_payload.run == $r)
    | .id' 2>/dev/null || true
}

# do_renew: create a new marker, verify it wins, then delete this holder's older
# viewer-authored markers. Always exits via emit. The order is what keeps the
# claim continuously held: the label and the old marker stay in place until the
# new marker is verified, and a failure at any step leaves at least one live
# marker of ours behind (over-blocking, which expires) rather than none.
do_renew() {
  local old_id="$MARKER_ID" old_at="$CLAIMED_AT" since="$CLAIMED_SINCE"
  local was_stale=0 new_id="" post_out="" post_err="" verify="" payload issue_now="" post_id=""
  is_stale && was_stale=1

  # A closed issue is terminal: its claim is being (or was) released, so a
  # renewal must not resurrect it.
  if [[ "$(printf '%s' "$ISSUE_JSON" | jq -r '.state // ""' 2>/dev/null)" == "closed" ]]; then
    emit "$VERDICT" 5 "not-held — issue #$ISSUE_NUMBER is closed; its claim is not renewed — nothing written"
  fi

  # Per-run nonce: identifies this run's own marker on re-read (own_run_markers).
  RUN_NONCE="$(date -u +%s)-$$-$RANDOM$RANDOM"
  # Carry the old marker's who-holds-it facts forward; fill missing ones (an
  # older marker) from this run's resolved values.
  local r_provider="${CLAIM_PROVIDER:-$RES_PROVIDER}" r_device="${CLAIM_DEVICE:-$RES_DEVICE}" r_label="${CLAIM_LABEL_TEXT:-$RES_LABEL}"
  # Batch membership is carried forward too; an older marker without it takes
  # the values this run was given (if any).
  local r_batch="${CLAIM_BATCH:-$RES_BATCH}" r_batch_size="${CLAIM_BATCH_SIZE:-$RES_BATCH_SIZE}"
  payload="$(jq -cn --arg h "$HOLDER" --arg l "$VIEWER" --arg s "$since" --arg r "$RUN_NONCE" \
    --arg p "$r_provider" --arg d "$r_device" --arg lb "$r_label" \
    --arg bt "$r_batch" --arg bn "$r_batch_size" \
    '{holder: $h, login: $l, since: $s, run: $r, provider: $p, device: $d, label: (if $lb == "" then null else $lb end)}
     | if $bt == "" or $bn == "" then . else . + {batch: $bt, batch_size: ($bn | tonumber)} end')"
  # `gh api` POST (not `gh issue comment`) so the response carries the new
  # comment's id — the identity verification compares.
  if post_out="$(gh api -X POST "$REPO_PREFIX/issues/$ISSUE_NUMBER/comments" \
       -f "body=$(claim_body "$payload" "$r_provider" "$r_device" "$r_label" "$r_batch" "$r_batch_size")" 2>"$ERR_FILE")"; then
    new_id="$(printf '%s' "$post_out" | jq -r '.id // empty' 2>/dev/null || true)"
    post_id="$new_id"
  else
    post_err="$(tr '\n' ' ' < "$ERR_FILE")"
  fi

  # Verification re-read. A failed POST may still have landed (a timeout after
  # the write), so it is re-read too and reconciled rather than assumed lost.
  if ! verify="$(read_claim_comments)"; then
    if [[ -z "$new_id" ]]; then
      fail_closed "renew-failed — could not post the renewal marker on issue #$ISSUE_NUMBER (${post_err:-no comment id returned}) and could not re-read to reconcile; the existing marker was left in place"
    fi
    fail_closed "renew-unverified — posted renewal marker $new_id on issue #$ISSUE_NUMBER but could not re-read to verify it; no older marker was deleted"
  fi
  parse_winner "$verify" || fail_closed "renew-unverified — newest claim marker on issue #$ISSUE_NUMBER is unreadable after posting; no marker was deleted"

  if [[ -z "$new_id" ]]; then
    # The POST reported failure but may have landed. Reconcile ONLY by this
    # run's nonce — never by holder or id order, which cannot tell this run's
    # marker from a sibling renewal's. Not found: nothing of ours landed.
    new_id="$(own_run_markers "$verify" | tail -n 1)"
    if [[ -z "$new_id" ]]; then
      fail_closed "renew-failed — could not post the renewal marker on issue #$ISSUE_NUMBER (${post_err:-no comment id returned}) and no marker of this run is on the re-read; nothing was deleted — retry"
    fi
  fi
  post_id="$new_id"

  # Concurrent release (e.g. /wrap after merge): it deletes the replaced marker
  # and then the label. If the replaced marker is gone or the issue closed, the
  # claim was released under us — withdraw this run's marker(s), leave the
  # label alone, and report lost ownership rather than resurrect the claim.
  if ! issue_now="$(gh api "$REPO_PREFIX/issues/$ISSUE_NUMBER" 2>"$ERR_FILE")"; then
    fail_closed "renew-unverified — posted the renewal marker${new_id:+ $new_id} on issue #$ISSUE_NUMBER but could not re-read the issue to confirm it is still open ($(tr '\n' ' ' < "$ERR_FILE")); no older marker was deleted"
  fi
  local issue_closed=0 old_gone=0 concurrent_own=0
  [[ "$(printf '%s' "$issue_now" | jq -r '.state // ""' 2>/dev/null)" == "closed" ]] && issue_closed=1
  [[ "$(printf '%s' "$verify" | jq -r --arg old "$old_id" \
        'any(.[]; (.id | tostring) == $old)' 2>/dev/null)" == "false" ]] && old_gone=1
  # A missing replaced marker is NOT a release when another renewal of this
  # same holder (a heartbeat --renew racing a resume --claim) already won: the
  # winner is a newer viewer-authored marker of ours that this run did not post,
  # and the label that renewal re-asserted is still present. Withdrawing then
  # would delete the sibling's live marker and leave the issue unclaimed.
  # post_id is the id this run created (from the POST, or reconciled by this
  # run's nonce from an errored-but-landed POST), so it never names a sibling's.
  if (( old_gone && ! issue_closed )) && winner_is_ours "$old_id" \
     && [[ -n "$post_id" && "$W_ID" != "$post_id" ]] \
     && [[ "$(printf '%s' "$issue_now" | jq -r --arg l "$CLAIM_LABEL" \
           '[.labels[]?.name] | index($l) != null' 2>/dev/null)" == "true" ]]; then
    concurrent_own=1
  fi
  if (( issue_closed || (old_gone && ! concurrent_own) )); then
    withdraw_markers "$({ printf '%s\n' "$new_id"; own_run_markers "$verify"; } | sort -u)" "after a concurrent release"
    emit_renew_released "the label left as found"
  fi

  if [[ -n "$new_id" ]] && { [[ "$W_ID" == "$new_id" ]] || winner_is_ours "$old_id"; }; then
    # Re-assert the label/assignee only now, once the claim is confirmed still
    # held — doing it before the POST would re-add a label a concurrent release
    # had just removed.
    ensure_label
    if ! issue_edit \
         --add-label "$CLAIM_LABEL" --add-assignee "@me" >/dev/null 2>"$ERR_FILE"; then
      fail_closed "renew-failed — could not re-assert the label/assignee on issue #$ISSUE_NUMBER ($(tr '\n' ' ' < "$ERR_FILE")); the renewal marker was left in place and the next --renew or --claim re-adds the label"
    fi
    # Verified: a marker of ours, newer than the one replaced, wins. Clean up
    # every OTHER viewer-authored marker for this holder — never a different
    # holder's, never a collaborator's.
    new_id="$W_ID"
    local cleanup_failed=0 cid
    while IFS= read -r cid; do
      [[ -z "$cid" ]] && continue
      gh api -X DELETE "$REPO_PREFIX/issues/comments/$cid" >/dev/null 2>&1 || cleanup_failed=1
    done < <(printf '%s' "$verify" | jq -r --arg v "$VIEWER" --arg h "$HOLDER" --arg hl "$HOLDER_LEGACY" \
      --arg keep "$new_id" '
      .[] | select((.user.login // "") == $v and ((.id | tostring) != $keep))
      | select(._claim_payload.holder == $h or ($hl != "" and ._claim_payload.holder == $hl))
      | .id' 2>/dev/null || true)
    (( cleanup_failed )) && echo "issue-claim.sh: warning — renewed issue #$ISSUE_NUMBER but could not delete an older marker of this holder; the duplicate is inert (the newest marker wins) and the next renewal or release removes it" >&2

    # Final consistency re-read (issue #1933). The verification snapshot can be
    # stale by now: a --release that ran after it deleted the markers and the
    # label, and the re-assert above would have put a label back on a released
    # claim. Re-read once and judge on the fresh state. The replaced marker is
    # deliberately not consulted here — cleanup just deleted it. This narrows
    # the window; it cannot close it (no compare-and-set on GitHub), and a
    # failed re-read keeps the already-verified renewal.
    local final="" final_issue="" final_ok=1 kept_id="$new_id"
    if ! final="$(read_claim_comments)"; then
      final_ok=0
    elif ! final_issue="$(gh api "$REPO_PREFIX/issues/$ISSUE_NUMBER" 2>"$ERR_FILE")"; then
      final_ok=0
    fi
    if (( ! final_ok )); then
      echo "issue-claim.sh: warning — renewed issue #$ISSUE_NUMBER but the final consistency re-read failed; the renewal was already verified, so it stands" >&2
    else
      parse_winner "$final" || fail_closed "renew-unverified — newest claim marker on issue #$ISSUE_NUMBER is unreadable on the final re-read; no further marker or metadata cleanup attempted"
      local f_closed=0 f_ours=0 kept_present=0
      issue_is_closed "$final_issue" && f_closed=1
      [[ -n "$W_ID" && "$W_AUTHOR" == "$VIEWER" && "$W_LOGIN" == "$VIEWER" ]] \
        && holder_is_mine "$W_HOLDER" && f_ours=1
      [[ "$(printf '%s' "$final" | jq -r --arg k "$kept_id" \
            'any(.[]; (.id | tostring) == $k)' 2>/dev/null)" == "true" ]] && kept_present=1
      if (( ! f_closed && f_ours )); then
        # Still held (this run's marker, or a sibling renewal of this holder).
        # The label follows the marker: put back whatever a racing release
        # removed after the re-assert above.
        local fix=()
        issue_has_label "$final_issue" || fix+=(--add-label "$CLAIM_LABEL")
        issue_has_viewer "$final_issue" || fix+=(--add-assignee "@me")
        if (( ${#fix[@]} > 0 )); then
          if ! issue_edit "${fix[@]}" >/dev/null 2>"$ERR_FILE"; then
            fail_closed "renew-failed — the label/assignee on issue #$ISSUE_NUMBER was removed after this renewal re-asserted it, and re-adding it failed ($(tr '\n' ' ' < "$ERR_FILE")); the renewal marker was left in place and the next --renew or --claim re-adds the label"
          fi
        fi
        new_id="$W_ID"
      else
        local mine_ids
        mine_ids="$(own_run_markers "$final")"
        withdraw_markers "$mine_ids" "after a concurrent release"
        if (( ! f_closed && kept_present )); then
          # This run's marker is still there but a newer foreign one wins.
          emit_renew_superseded
        fi
        # Released under us (or closed). Roll back only what this run added —
        # the label/assignee absent before the re-assert — and only when no
        # marker at all is left, so a newer claim's label is never stripped.
        local rest
        rest="$(printf '%s' "$final" | jq -c --arg ids "$mine_ids" \
          '($ids | split("\n")) as $w | [ .[] | select(((.id | tostring) as $i | $w | index($i)) | not) ]' 2>/dev/null || printf '')"
        parse_winner "$rest" || fail_closed "renew-unverified — remaining claim markers on issue #$ISSUE_NUMBER could not be interpreted; label and assignee retained"
        local note="the label left as found"
        local undo=()
        if [[ -n "$rest" && -z "$W_ID" ]]; then
          issue_has_label "$issue_now" || { issue_has_label "$final_issue" && undo+=(--remove-label "$CLAIM_LABEL"); }
          issue_has_viewer "$issue_now" || { issue_has_viewer "$final_issue" && undo+=(--remove-assignee "$VIEWER"); }
        fi
        if (( ${#undo[@]} > 0 )); then
          if issue_edit "${undo[@]}" >/dev/null 2>"$ERR_FILE"; then
            note="the label/assignee this run re-added were rolled back"
          else
            note="the label/assignee this run re-added could NOT be rolled back — clear them with: issue-claim.sh $ISSUE_NUMBER --release"
          fi
        fi
        emit_renew_released "$note"
      fi
    fi

    MARKER_ID="$new_id"; MARKER_AUTHOR="$VIEWER"
    CLAIMANT="$VIEWER"; CLAIMANT_HOLDER="$HOLDER"
    # Report the winning marker's facts (W_* is the verified winner, which may
    # be a sibling renewal's marker); empty fields stay empty and emit as null.
    CLAIM_PROVIDER="$W_PROVIDER"; CLAIM_DEVICE="$W_DEVICE"; CLAIM_LABEL_TEXT="$W_LABEL"
    CLAIM_BATCH="$W_BATCH"; CLAIM_BATCH_SIZE="$W_BATCH_SIZE"
    PREVIOUS_CLAIMED_AT="$old_at"; CLAIMED_AT="$W_AT"; CLAIMED_SINCE="$since"
    IS_STALE="false"; RENEWED="true"
    if (( was_stale )); then
      echo "issue-claim.sh: warning — the claim on issue #$ISSUE_NUMBER had already aged past the ${STALE_HOURS}h stale window before this renewal; another holder could have taken it over in that gap" >&2
      emit mine 0 "renewed-after-expiry — renewed the expired claim on issue #$ISSUE_NUMBER for holder $HOLDER (previous marker $old_at)"
    fi
    emit mine 0 "renewed — renewed the claim on issue #$ISSUE_NUMBER for holder $HOLDER (previous marker $old_at)"
  fi

  if [[ -n "$W_ID" && "$W_ID" != "$old_id" && "$W_ID" != "$new_id" ]]; then
    # A newer marker that is not ours won the race. Remove our own new marker
    # (best effort) so it can never resurface as the winner later, and report
    # the winner. Nothing of the winner's is touched.
    # new_id is this run's marker (from the POST or reconciled by nonce).
    withdraw_markers "$({ printf '%s\n' "$new_id"; own_run_markers "$verify"; } | sort -u)" "after it was superseded"
    emit_renew_superseded
  fi

  fail_closed "renew-unverified — the renewal marker${new_id:+ $new_id} on issue #$ISSUE_NUMBER was not found on re-read; no older marker was deleted"
}

# --- action: --renew -----------------------------------------------------------
# Renew-only: a heartbeat caller must never acquire or take over an issue, so
# anything but this holder's own claim exits 5 with nothing written.
if [[ "$ACTION" == "renew" ]]; then
  if [[ "$VERDICT" != "mine" ]]; then
    emit "$VERDICT" 5 "not-held — issue #$ISSUE_NUMBER is not claimed by this thread (holder $HOLDER; verdict $VERDICT); --renew never acquires or takes over a claim — nothing written"
  fi
  if ! renew_authorized; then
    emit claimed 5 "renew-not-authorized — the claim marker on issue #$ISSUE_NUMBER carries holder $HOLDER but was written by ${MARKER_AUTHOR:-an unknown account} for ${CLAIMANT:-an unknown account}, not $VIEWER — nothing written"
  fi
  # A closed issue is terminal whether or not renewal is due (issue #1933): a
  # heartbeat on a closed issue must hear "stop", not `mine`/0. Same output as
  # do_renew's own closed check.
  if issue_is_closed "$ISSUE_JSON"; then
    emit "$VERDICT" 5 "not-held — issue #$ISSUE_NUMBER is closed; its claim is not renewed — nothing written"
  fi
  if ! renew_due; then
    repair_claim_metadata
    emit mine 0 "issue #$ISSUE_NUMBER is claimed by this thread (holder $HOLDER); renewal not due (threshold ${RENEW_MINUTES}m) — no-op$REPAIR_NOTE"
  fi
  do_renew
fi

# --- action: --claim -----------------------------------------------------------
# Already ours: a genuine no-op. A resumed thread or a post-compaction recovery
# re-claims constantly; writing a second marker each time would turn recovery
# into comment spam and break the "one live claim" read.
#
# Renewal (issue #1914): once the marker is older than the renewal threshold, a
# same-holder --claim renews it instead, so a resumed long-running thread keeps
# its claim fresh. Inside the threshold it stays the old silent no-op.
if [[ "$VERDICT" == "mine" ]]; then
  if renew_due; then
    if renew_authorized; then
      do_renew
    fi
    echo "issue-claim.sh: warning — renew-not-authorized: the claim marker on issue #$ISSUE_NUMBER carries holder $HOLDER but was written by ${MARKER_AUTHOR:-an unknown account} for ${CLAIMANT:-an unknown account}, not $VIEWER; it was not renewed" >&2
  elif renew_authorized && ! issue_is_closed "$ISSUE_JSON"; then
    # Not due: the same label/assignee repair --renew does (issue #1933). A
    # closed issue keeps the old silent no-op — never re-label a closed issue.
    repair_claim_metadata
  fi
  emit mine 0 "issue #$ISSUE_NUMBER is already claimed by this thread (holder $HOLDER) — no-op$REPAIR_NOTE"
fi

# Closed issues are not startable (issue #2517). Refuse before the first write
# — including repository-label creation — on acquisition, stale takeover, and
# an --allow-claimed override. The startup snapshot is the only state read; a
# close that lands after it is the documented residual race. A fresh foreign
# claim without the override still refuses as claimed/1, below.
if [[ "$ISSUE_STATE" == "closed" && "$VERDICT" != "claimed" ]]; then
  emit unknown 4 "issue #$ISSUE_NUMBER is closed — not claimable; nothing written"
fi

if [[ "$VERDICT" == "claimed" ]]; then
  if (( ! ALLOW_CLAIMED )); then
    emit claimed 1 "$(describe_claim). Refusing to claim it. Only an explicit per-issue instruction from the user (\"start it anyway\") authorizes taking it, per $GUARD_REF."
  fi
  if [[ "$ISSUE_STATE" == "closed" ]]; then
    emit unknown 4 "issue #$ISSUE_NUMBER is closed — not claimable; nothing written"
  fi
  OVERRIDDEN="true"
fi

PRIOR_HOLDER="$CLAIMANT_HOLDER"
PRIOR_CLAIMANT="$CLAIMANT"

ensure_label

if ! issue_edit \
     --add-label "$CLAIM_LABEL" --add-assignee "@me" >/dev/null 2>"$ERR_FILE"; then
  fail_closed "could not write the claim on issue #$ISSUE_NUMBER ($(tr '\n' ' ' < "$ERR_FILE"))"
fi

# Stale takeover / override: drop our OWN stale markers so exactly one live
# claim comment of ours remains and staleness is measured from the new claim.
#
# A collaborator's claim comment is deliberately left in place even here (#732):
# deleting another person's comment is a write to their content, and an
# --allow-claimed override authorizes starting the work, not editing someone
# else's writing. Leaving it is safe — every read takes the newest claim
# comment, which is the one written just below.
if (( HAS_CLAIM_COMMENT )); then
  while IFS= read -r cid; do
    [[ -z "$cid" ]] && continue
    gh api -X DELETE "$REPO_PREFIX/issues/comments/$cid" >/dev/null 2>&1 || true
  done < <(printf '%s' "$CLAIM_COMMENTS" | jq -r --arg v "$VIEWER" \
    '.[] | select((.user.login // "") == $v) | .id' 2>/dev/null || true)
fi

CLAIM_BODY="$(claim_body "$(jq -cn --arg h "$HOLDER" --arg l "$VIEWER" --arg p "$RES_PROVIDER" --arg d "$RES_DEVICE" --arg lb "$RES_LABEL" \
  --arg bt "$RES_BATCH" --arg bn "$RES_BATCH_SIZE" \
  '{holder: $h, login: $l, provider: $p, device: $d, label: (if $lb == "" then null else $lb end)}
   | if $bt == "" then . else . + {batch: $bt, batch_size: ($bn | tonumber)} end')" "$RES_PROVIDER" "$RES_DEVICE" "$RES_LABEL" "$RES_BATCH" "$RES_BATCH_SIZE")"

if ! gh api -X POST "$REPO_PREFIX/issues/$ISSUE_NUMBER/comments" -f body="$CLAIM_BODY" >/dev/null 2>"$ERR_FILE"; then
  # ROLL BACK the label + assignee this run added. A half-written claim (marker
  # present, holder absent) is worse than no claim: `mine` requires a parsed
  # claim comment, so the very thread that wrote the label reads its own claim
  # back as a foreign `claimed` and cannot re-claim without --allow-claimed —
  # while every other thread stays blocked too. Leave the issue as we found it.
  COMMENT_ERR="$(tr '\n' ' ' < "$ERR_FILE")"
  ROLLBACK_ARGS=()
  [[ "$HAS_LABEL" != "true" ]] && ROLLBACK_ARGS+=(--remove-label "$CLAIM_LABEL")
  [[ " $ASSIGNEES " != *" $VIEWER "* ]] && ROLLBACK_ARGS+=(--remove-assignee "$VIEWER")
  if (( ${#ROLLBACK_ARGS[@]} == 0 )); then
    fail_closed "could not post the claim comment on issue #$ISSUE_NUMBER ($COMMENT_ERR); this run added no marker of its own, so nothing was left behind"
  fi
  if issue_edit "${ROLLBACK_ARGS[@]}" >/dev/null 2>&1; then
    fail_closed "could not post the claim comment on issue #$ISSUE_NUMBER ($COMMENT_ERR); the label/assignee this run added were rolled back, so the issue is unclaimed — retry"
  fi
  fail_closed "could not post the claim comment on issue #$ISSUE_NUMBER ($COMMENT_ERR) AND could not roll the label/assignee back; the issue carries a holderless marker that expires in ${STALE_HOURS}h — clear it with: issue-claim.sh $ISSUE_NUMBER --release"
fi

CLAIMANT="$VIEWER"
CLAIMANT_HOLDER="$HOLDER"
CLAIM_PROVIDER="$RES_PROVIDER"; CLAIM_DEVICE="$RES_DEVICE"; CLAIM_LABEL_TEXT="$RES_LABEL"
CLAIM_BATCH="$RES_BATCH"; CLAIM_BATCH_SIZE="$RES_BATCH_SIZE"
CLAIMED_AT="$(date -u +%FT%TZ)"
# Verification re-read (issue #2691): the newest marker is what every later
# --check reads, so this run holds the issue only if its marker wins. A failed
# re-read cannot show that and is `unknown` (marker and metadata retained; a
# retry by this holder reads `mine`). A readable foreign winner means a
# concurrent claim won: withdraw this holder's own markers, leave the label and
# assignee for the winner, and report `claimed`/1. On a win, prefer the
# marker's GitHub created_at over the local clock.
if ! POSTED_COMMENTS="$(read_claim_comments)"; then
  fail_closed "claim-unverified — posted the claim marker on issue #$ISSUE_NUMBER but could not re-read to verify it wins ($(tr '\n' ' ' < "$ERR_FILE")); marker and metadata retained"
fi
parse_winner "$POSTED_COMMENTS" || fail_closed "claim-unverified — newest claim marker on issue #$ISSUE_NUMBER is unreadable after posting; marker and metadata retained"
[[ -n "$W_ID" ]] || fail_closed "claim-unverified — the claim marker this run posted on issue #$ISSUE_NUMBER was not found on re-read (a concurrent release?); metadata retained"
if ! { [[ "$W_AUTHOR" == "$VIEWER" ]] && holder_is_mine "$W_HOLDER"; }; then
  withdraw_markers "$(printf '%s' "$POSTED_COMMENTS" | jq -r --arg v "$VIEWER" --arg h "$HOLDER" \
    '.[] | select((.user.login // "") == $v and ._claim_payload.holder == $h) | .id' 2>/dev/null || true)" "after losing the claim race"
  CLAIMANT="$W_LOGIN"; CLAIMANT_HOLDER="$W_HOLDER"; CLAIMED_AT="$W_AT"; CLAIMED_SINCE="$W_AT"
  # A renewed winner carries its original pickup time as `since`.
  [[ -n "$W_SINCE" && -n "$(iso_to_epoch "$W_SINCE")" ]] && CLAIMED_SINCE="$W_SINCE"
  CLAIM_PROVIDER="$W_PROVIDER"; CLAIM_DEVICE="$W_DEVICE"; CLAIM_LABEL_TEXT="$W_LABEL"
  CLAIM_BATCH="$W_BATCH"; CLAIM_BATCH_SIZE="$W_BATCH_SIZE"; IS_STALE="false"; OVERRIDDEN="false"
  emit claimed 1 "lost-race — a concurrent claim by ${W_LOGIN:-an unknown account} (holder ${W_HOLDER:-unknown}) won issue #$ISSUE_NUMBER; this run's marker was withdrawn and the label/assignee left for the winner — do not start it"
fi
if [[ "$W_HOLDER" == "$HOLDER" && -n "$(iso_to_epoch "$W_AT")" ]]; then
  CLAIMED_AT="$W_AT"
  # The re-read may have selected a newer marker of this same holder (a
  # concurrent run with different facts); report the winner's facts.
  CLAIM_PROVIDER="$W_PROVIDER"; CLAIM_DEVICE="$W_DEVICE"; CLAIM_LABEL_TEXT="$W_LABEL"
  CLAIM_BATCH="$W_BATCH"; CLAIM_BATCH_SIZE="$W_BATCH_SIZE"
fi
CLAIMED_SINCE="$CLAIMED_AT"
IS_STALE="false"

if [[ "$OVERRIDDEN" == "true" ]]; then
  emit mine 0 "claimed issue #$ISSUE_NUMBER for holder $HOLDER, overriding a live claim held by ${PRIOR_CLAIMANT:-another account} (holder ${PRIOR_HOLDER:-unknown})"
elif [[ "$VERDICT" == "stale" ]]; then
  emit mine 0 "took over the stale claim on issue #$ISSUE_NUMBER (previously ${PRIOR_CLAIMANT:-an unknown account}, holder ${PRIOR_HOLDER:-unknown}) for holder $HOLDER"
fi
emit mine 0 "claimed issue #$ISSUE_NUMBER for holder $HOLDER"
