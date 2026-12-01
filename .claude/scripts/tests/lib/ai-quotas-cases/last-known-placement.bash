#!/usr/bin/env bash
# Source-only quota fixture group: last-known-placement. Run ai-quotas.test.sh.
# shellcheck source=../ai-quotas-fixtures.bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ai-quotas-fixtures.bash"

# Split from the last-known group so both run in parallel inside the suite
# budget. Every case points the reader at this group's own temporary folder.
LKD="$TMP/last-known"

# --- 22k. #2330: a failed Claude or Codex read shows EVERY saved window ------
#
# The readers stay live-only: an account-wide failure emits one figureless
# 7-day placeholder, and apply_last_known alone expands it into one row per
# saved series. No reader row, history row or saved file carries a cached figure.

reset_state
rm -rf "$LKD"
export AI_QUOTAS_LAST_KNOWN_DIR="$LKD"
C1="$(seed_claude_profile claude-one@example.com "Claude Code-credentials-AAA")"
X1="$(seed_codex_profile codex-one@example.com "$(codex_snapshot_both)")"
write_config \
  "$(account_json claude claude-one@example.com "$C1" "Claude Code-credentials-AAA")" \
  "$(account_json codex codex-one@example.com "$X1")"
# A healthy --five-hour read saves both windows for both accounts.
run --json --five-hour
check_eq "$(printf '%s' "$OUT" | jq -r '[.[] | select(.status == "ok") | .window] | join(",")')" \
  "7-day,5-hour,7-day,5-hour" "seed: a healthy --five-hour read returns both windows for both accounts"
LK_CLAUDE="$LKD/claude--claude-one@example.com.json"
LK_CODEX="$LKD/codex--codex-one@example.com.json"
check_eq "$(jq -r '[.rows[].window] | sort | join(",")' "$LK_CLAUDE" 2>/dev/null)" "5-hour,7-day" "seed: both claude windows are saved"
check_eq "$(jq -r '[.rows[].window] | sort | join(",")' "$LK_CODEX" 2>/dev/null)" "5-hour,7-day" "seed: both codex windows are saved"
cp "$LK_CLAUDE" "$TMP/lk-claude-before.json"
cp "$LK_CODEX" "$TMP/lk-codex-before.json"
HIST_BEFORE="$(history_count)"

# Both accounts now fail account-wide: Anthropic is down; Codex has no
# app-server snapshot and an unparseable HTTP body.
echo "down" > "$STUB_ANTHROPIC_MODE"
rm -f "$X1/rate-limits.json"
printf 'not json' > "$STUB_CHATGPT_BODY"

lk_fail_rows() { # — label|window|status|used_pct|last_known_used_pct|last_known_source|last_known_expired
  printf '%s' "$OUT" | jq -r '.[] | [.label, .window, .status, (.used_pct | tostring),
    (.last_known_used_pct | tostring), (.last_known_source | tostring), (.last_known_expired | tostring)] | join("|")'
}
run --json --no-last-known
check_eq "$(lk_fail_rows)" "claude-one@example.com|7-day|unreachable|null|null|null|null
codex-one@example.com|7-day|unreachable|null|null|null|null" \
  "control: with --no-last-known each failed account is one figureless 7-day placeholder"

run --json
check_eq "$(lk_fail_rows)" "claude-one@example.com|7-day|unreachable|null|64|live: oauth-usage|false
claude-one@example.com|5-hour|unreachable|null|12|live: oauth-usage|false
codex-one@example.com|7-day|unreachable|null|45|live: app-server|false
codex-one@example.com|5-hour|unreachable|null|9|live: app-server|false" \
  "a failed read shows one row per saved window, each with its own figure, without --five-hour"
cmp -s "$LK_CLAUDE" "$TMP/lk-claude-before.json"
check_eq "$?" "0" "the failed claude read leaves its saved file byte-identical"
cmp -s "$LK_CODEX" "$TMP/lk-codex-before.json"
check_eq "$?" "0" "the failed codex read leaves its saved file byte-identical"
check_eq "$(history_count)" "$HIST_BEFORE" "the failed reads append no history rows"

run
check_eq "$RC" "0" "the table renders after the failed reads"
for lk_fig in "64% (last known" "12% (last known" "45% (last known" "9% (last known"; do
  check_contains "$OUT" "$lk_fig" "the table labels the saved figure: $lk_fig"
done
check_eq "$(history_count)" "$HIST_BEFORE" "and the table run appends no history rows either"
unset AI_QUOTAS_LAST_KNOWN_DIR

# --- 22l. #2330: placement claims each saved series once per account ---------
#
# Real readers rarely emit multi-row failures, so the placement rules are
# driven directly: the REAL apply_last_known, extracted by its anchored
# definition, runs on synthetic documents with a stubbed helper.

LKP_SRC="$(awk '/^apply_last_known\(\) \{/{f=1} f{print} f && /^\}$/{exit}' "$SCRIPT")"
check_eq "$(printf '%s\n' "$LKP_SRC" | grep -c 'lk_run lookup' || true)" "1" \
  "control(+): the extracted body is the function that asks the helper for saved figures"
LKP_DIR="$TMP/lk-place"
mkdir -p "$LKP_DIR"

lkp_row() { # <provider> <label> <window> <pool|""> <status> <used_pct|null> <detail>
  jq -cn --arg p "$1" --arg l "$2" --arg w "$3" --arg pool "$4" --arg s "$5" --argjson u "$6" --arg d "$7" \
    '{provider: $p, label: $l, window: $w, pool: (if $pool == "" then null else $pool end),
      status: $s, used_pct: $u, detail: $d}'
}
lkp_series() { # <provider> <label> <window> <pool|""> <used_pct> [<fetched_at_epoch>]
  jq -cn --arg p "$1" --arg l "$2" --arg w "$3" --arg pool "$4" --argjson u "$5" --argjson at "${6:-1000}" \
    '{provider: $p, label: $l, window: $w, pool: (if $pool == "" then null else $pool end),
      used_pct: $u, fetched_at_epoch: $at, source: "live: fixture", resets_at_epoch: null, expired: false}'
}
lkp_doc() { # <row-json…> — writes the document
  jq -n --args '{rows: ($ARGS.positional | map(fromjson))}' -- "$@" > "$LKP_DIR/doc.json"
}
lkp_run() { # <helper-exit> — places $LKP_DIR/series.jsonl into doc.json; keys asked go to keys.jsonl
  : > "$LKP_DIR/keys.jsonl"; : > "$LKP_DIR/warn.log"
  ( TMP="$LKP_DIR"; LK_ENABLED=1; LK_DIR="$LKP_DIR/unused"; NOW=2000
    warn() { printf '%s\n' "$*" >> "$LKP_DIR/warn.log"; }
    epoch_to_et() { printf 'ET-%s' "$1"; }
    lk_run() {
      [[ "$1" == "lookup" ]] || return 9
      cat > "$LKP_DIR/keys.jsonl"
      cat "$LKP_DIR/series.jsonl"
      return "$LKP_HELPER_RC"
    }
    LKP_HELPER_RC="$1"
    eval "$LKP_SRC"
    apply_last_known "$LKP_DIR/doc.json" )
}
lkp_rows() { # — label|window|pool|status|detail|used_pct|last_known_used_pct, one row per line
  jq -r '.rows[] | [.label, .window, (.pool // "-"), .status, .detail, (.used_pct | tostring),
    (.last_known_used_pct | tostring)] | join("|")' "$LKP_DIR/doc.json"
}
lkp_keys() { jq -r '.label' "$LKP_DIR/keys.jsonl" | paste -sd, -; }

# A failed 7-day and a failed 5-hour row, with only the 7-day series saved:
# the 5-hour failure row stays visible (it used to be dropped).
lkp_doc "$(lkp_row claude a 7-day "" unreachable null d1)" "$(lkp_row claude a 5-hour "" unreachable null d2)"
lkp_series claude a 7-day "" 50 > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_rows)" "a|7-day|-|unreachable|d1|null|50
a|5-hour|-|unreachable|d2|null|null" \
  "a failed row with no saved series of its own is kept unchanged beside the derived row"

# An unrelated account with two failed rows and nothing saved keeps both rows,
# though another account's saved series is placed in the same run.
lkp_doc "$(lkp_row claude a 7-day "" unreachable null d1)" \
  "$(lkp_row codex b 7-day "" unreachable null e1)" "$(lkp_row codex b 5-hour "" needs-login null e2)"
lkp_series claude a 7-day "" 50 > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_rows)" "a|7-day|-|unreachable|d1|null|50
b|7-day|-|unreachable|e1|null|null
b|5-hour|-|needs-login|e2|null|null" \
  "an account with no saved series keeps every row, whatever other accounts receive"
check_eq "$(lkp_keys)" "a,b" "both failed accounts are looked up"

# Duplicate live keys: the saved series attaches once, to the first matching
# row; its own series comes before an orphan whatever order the helper used.
lkp_doc "$(lkp_row claude a 7-day "" unreachable null d1)" "$(lkp_row claude a 7-day "" unreachable null d2)"
{ lkp_series claude a 5-hour "" 20; lkp_series claude a 7-day "" 50; } > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_rows)" "a|7-day|-|unreachable|d1|null|50
a|5-hour|-|unreachable|d1|null|20
a|7-day|-|unreachable|d2|null|null" \
  "a duplicate-key row claims nothing and is kept; no series is repeated; own before orphan"

# A multi-row Cursor failure with two saved pools: each pool goes to its own
# row once; a failure row whose pool nothing saved is kept unchanged.
lkp_doc "$(lkp_row cursor cur billing-cycle cursor-models unreadable null c1)" \
  "$(lkp_row cursor cur billing-cycle other-models unreadable null c2)" \
  "$(lkp_row cursor cur billing-cycle "" unreadable null c3)"
{ lkp_series cursor cur other-models other-models 70; lkp_series cursor cur cursor-models cursor-models 60; } > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_rows)" "cur|billing-cycle|cursor-models|unreadable|c1|null|60
cur|billing-cycle|other-models|unreadable|c2|null|70
cur|billing-cycle|-|unreadable|c3|null|null" \
  "cursor: each saved pool is placed once, on its own row, and the unclaimed row is kept"

# One account-wide Cursor placeholder still carries both saved pools.
lkp_doc "$(lkp_row cursor cur billing-cycle "" unreadable null c1)"
{ lkp_series cursor cur cursor-models cursor-models 60; lkp_series cursor cur other-models other-models 70; } > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_rows)" "cur|billing-cycle|cursor-models|unreadable|c1|null|60
cur|billing-cycle|other-models|unreadable|c1|null|70" \
  "cursor: a single failure placeholder expands into one row per saved pool"

# #2515. A failed window beside a usable live row shows its own saved series.
# A sibling with no saved series stays figureless. A saved series for another
# window is not placed on either. An account with no usable row still expands
# an orphan series under its placeholder.
lkp_doc "$(lkp_row codex partial 7-day "" ok 71 live)" \
  "$(lkp_row codex partial 5-hour "" unreachable null short-failed)" \
  "$(lkp_row codex partial window "" ok null "no short window")" \
  "$(lkp_row claude wide 7-day "" unreachable null down)"
live_before="$(jq -c '.rows[0]' "$LKP_DIR/doc.json")"
{ lkp_series codex partial 5-hour "" 33
  lkp_series codex partial 7-day "" 80
  lkp_series codex partial 3-hour "" 7
  lkp_series claude wide 7-day "" 64
  lkp_series claude wide 5-hour "" 12
} > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_keys)" "partial,wide" "a partial account is looked up, and so is an account with no live row"
check_eq "$(jq -c '.rows[0]' "$LKP_DIR/doc.json")" "$live_before" \
  "the usable live row is left exactly as read"
check_eq "$(lkp_rows)" "partial|7-day|-|ok|live|71|null
partial|5-hour|-|unreachable|short-failed|null|33
partial|window|-|ok|no short window|null|null
wide|7-day|-|unreachable|down|null|64
wide|5-hour|-|unreachable|down|null|12" \
  "the failed window shows its own saved figure; a window with no series stays figureless; an account with no live row still expands"
check_eq "$(jq '.rows | length' "$LKP_DIR/doc.json")" "5" "partial success adds no row for an orphan series"

# The Codex shape: a figureless ok short window beside a live weekly row.
lkp_doc "$(lkp_row codex partial 7-day "" ok 71 live)" \
  "$(lkp_row codex partial 5-hour "" ok null "this plan reports no short window")"
live_before="$(jq -c '.rows[0]' "$LKP_DIR/doc.json")"
lkp_series codex partial 5-hour "" 33 > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(jq -c '.rows[0]' "$LKP_DIR/doc.json")" "$live_before" \
  "a figureless ok sibling does not change the live weekly row"
check_eq "$(lkp_rows)" "partial|7-day|-|ok|live|71|null
partial|5-hour|-|unreadable|live read returned no usable figure|null|33" \
  "a figureless ok window becomes unreadable and shows its own saved figure"

# Two saved readings of the same window: the newer capture is the one shown.
lkp_doc "$(lkp_row codex partial 7-day "" ok 71 live)" "$(lkp_row codex partial 5-hour "" unreachable null short-failed)"
{ lkp_series codex partial 5-hour "" 33 1000; lkp_series codex partial 5-hour "" 44 1500; } > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_rows)" "partial|7-day|-|ok|live|71|null
partial|5-hour|-|unreachable|short-failed|null|44" \
  "when two series match one failed window, the newest capture wins"

# Saved account columns stay off this path, so they cannot reach the live row.
lkp_doc "$(lkp_row codex partial 7-day "" ok 71 live)" "$(lkp_row codex partial 5-hour "" unreachable null short-failed)"
lkp_series codex partial 5-hour "" 33 | jq -c '. + {account: {paid_enabled: false, paid_spent_usd: 9}}' > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(jq -r '.rows[1].last_known_used_pct' "$LKP_DIR/doc.json")" "33" \
  "the failed window still receives its own series"
check_eq "$(jq -r '.rows[0].paid_enabled // "null"' "$LKP_DIR/doc.json")" "null" \
  "a saved account column is not placed on the usable live row"
check_eq "$(jq -r '.rows[1].paid_enabled // "null"' "$LKP_DIR/doc.json")" "null" \
  "and not on the failed sibling either"

# Cursor: the failed pool gets its own series. The live pool and a pool-less
# placeholder do not, and a pool the live read did not return adds no row.
lkp_doc "$(lkp_row cursor cur billing-cycle cursor-models ok 40 live)" \
  "$(lkp_row cursor cur billing-cycle other-models unreadable null c2)" \
  "$(lkp_row cursor cur billing-cycle "" unreadable null c3)"
{ lkp_series cursor cur cursor-models cursor-models 60
  lkp_series cursor cur other-models other-models 70
  lkp_series cursor cur auto auto 15
} > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_rows)" "cur|billing-cycle|cursor-models|ok|live|40|null
cur|billing-cycle|other-models|unreadable|c2|null|70
cur|billing-cycle|-|unreadable|c3|null|null" \
  "cursor: only the failed pool is enriched, and no extra pool row appears"

# A non-ok row that already has a number is not a failed window. The account
# is not looked up, and the number stays.
lkp_doc "$(lkp_row codex partial 7-day "" ok 71 live)" "$(lkp_row codex partial 5-hour "" unreachable 40 kept)"
lkp_series codex partial 5-hour "" 99 > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_keys)" "" "a numeric failed row beside a live row is not looked up"
check_eq "$(lkp_rows)" "partial|7-day|-|ok|live|71|null
partial|5-hour|-|unreachable|kept|40|null" \
  "and that row keeps the figure the reader reported"

# A figureless ok row becomes unreadable; a derived row never keeps a reader used_pct.
lkp_doc "$(lkp_row claude a 7-day "" ok null "")" "$(lkp_row codex b 7-day "" unreachable 40 e1)"
{ lkp_series claude a 7-day "" 50; lkp_series codex b 7-day "" 45; } > "$LKP_DIR/series.jsonl"
lkp_run 0
check_eq "$(lkp_rows)" "a|7-day|-|unreadable|live read returned no usable figure|null|50
b|7-day|-|unreachable|e1|null|45" \
  "a figureless ok row reads unreadable, and every derived row has used_pct null"

# The helper returns no series, or fails: the document is unchanged.
lkp_doc "$(lkp_row claude a 7-day "" unreachable null d1)" "$(lkp_row claude a 5-hour "" unreachable null d2)"
cp "$LKP_DIR/doc.json" "$LKP_DIR/doc-before.json"
: > "$LKP_DIR/series.jsonl"
lkp_run 0
cmp -s "$LKP_DIR/doc.json" "$LKP_DIR/doc-before.json"
check_eq "$?" "0" "no saved series leaves the document byte-identical"
lkp_series claude a 7-day "" 50 > "$LKP_DIR/series.jsonl"
lkp_run 1
cmp -s "$LKP_DIR/doc.json" "$LKP_DIR/doc-before.json"
check_eq "$?" "0" "a failed helper call leaves the document byte-identical"
check_contains "$(cat "$LKP_DIR/warn.log")" "DEGRADED" "and says so"

# --- 22m. #2515: a real Codex failed window beside a live weekly row ---------
#
# The reader stays live-only. A healthy --five-hour read saves both windows;
# the next read keeps the weekly figure and returns a figureless 5-hour row.
# That row shows its own saved series. An account that never saved a 5-hour
# series stays figureless. History is restored between the two comparison
# runs so the live weekly row is compared from the same recorded past.

reset_state
rm -rf "$LKD"
export AI_QUOTAS_LAST_KNOWN_DIR="$LKD"
XA="$(seed_codex_profile codex-partial@example.com "$(codex_snapshot_both)" codex-partial@example.com)"
XB="$(seed_codex_profile codex-noseries@example.com "$(codex_snapshot_primary_weekly)" codex-noseries@example.com)"
write_config \
  "$(account_json codex codex-partial@example.com "$XA")" \
  "$(account_json codex codex-noseries@example.com "$XB")"
run --json --five-hour
check_eq "$(field_of codex-partial@example.com "5-hour" used_pct)" "9" \
  "seed: the partial account returns a real 5-hour figure"
check_eq "$(field_of codex-noseries@example.com "5-hour" used_pct)" "null" \
  "seed: the other account has no short-window figure to save"
jq -n --argjson week "$WEEK_RESET" --argjson five "$FIVE_RESET" \
  '{rateLimits: {limitId: "codex", planType: "plus",
                 primary: {usedPercent: 71, windowDurationMins: 10080, resetsAt: $week},
                 secondary: {usedPercent: "invalid", windowDurationMins: 300, resetsAt: $five}}}' \
  > "$XA/rate-limits.json"
cp -a "$HISTORY" "$TMP/lk-hist-seed.jsonl"
cp -a "$LKD" "$TMP/lk-dir-seed"
run --json --five-hour --no-last-known
base7="$(printf '%s' "$OUT" | jq -cS --arg l codex-partial@example.com 'map(select(.label == $l and .window == "7-day")) | .[0]')"
check_eq "$(field_of codex-partial@example.com "5-hour" last_known_used_pct)" "null" \
  "control: --no-last-known leaves the failed short window figureless"
cp -a "$TMP/lk-hist-seed.jsonl" "$HISTORY"
rm -rf "$LKD"
cp -a "$TMP/lk-dir-seed" "$LKD"
five_before="$(jq -c 'select(.label == "codex-partial@example.com" and .window == "5-hour")' "$HISTORY" | grep -c . || true)"
run --json --five-hour
now7="$(printf '%s' "$OUT" | jq -cS --arg l codex-partial@example.com 'map(select(.label == $l and .window == "7-day")) | .[0]')"
check_eq "$now7" "$base7" "the live weekly row matches the run with saved figures turned off"
check_eq "$(printf '%s' "$OUT" | jq -r --arg l codex-partial@example.com '[.[] | select(.label == $l) | .window] | join(",")')" \
  "7-day,5-hour" "the failed window does not add or drop a row"
check_eq "$(field_of codex-partial@example.com "7-day" used_pct)" "71" "the live weekly figure stays 71"
check_eq "$(field_of codex-partial@example.com "7-day" last_known_used_pct)" "null" "and no saved figure is placed on it"
check_eq "$(field_of codex-partial@example.com "5-hour" used_pct)" "null" "the failed window keeps used_pct null"
check_eq "$(field_of codex-partial@example.com "5-hour" last_known_used_pct)" "9" "and shows its own saved 5-hour figure"
check_eq "$(field_of codex-partial@example.com "5-hour" status)" "unreadable" "a figureless ok window reads unreadable"
check_eq "$(field_of codex-partial@example.com "5-hour" detail)" "live read returned no usable figure" \
  "with the shared no-figure detail"
check_eq "$(field_of codex-partial@example.com "5-hour" last_known_expired)" "false" "the saved window has not reset"
check_eq "$(field_of codex-partial@example.com "5-hour" fetched)" "saved" "FETCHED marks the saved capture, not a live read"
check_not_contains "$(field_of codex-partial@example.com "5-hour" fetched_display)" "now" \
  "and the saved date is not now"
check_eq "$(field_of codex-noseries@example.com "5-hour" status)" "ok" \
  "a window with no saved series keeps the status the reader emitted"
check_eq "$(field_of codex-noseries@example.com "5-hour" used_pct)" "null" "and stays figureless"
check_eq "$(field_of codex-noseries@example.com "5-hour" last_known_used_pct)" "null" "with no saved figure attached"
check_contains "$(field_of codex-noseries@example.com "5-hour" detail)" "no short window" \
  "and keeps the reader's own detail"
check_eq "$(field_of codex-noseries@example.com "7-day" last_known_used_pct)" "null" \
  "its live weekly row takes no saved figure either"
five_after="$(jq -c 'select(.label == "codex-partial@example.com" and .window == "5-hour")' "$HISTORY" | grep -c . || true)"
check_eq "$five_after" "$five_before" "the failed window appends no history row for the saved figure"
check_eq "$(jq -r '[.rows[] | select(.window == "5-hour") | .used_pct] | join(",")' "$LKD/codex--codex-partial@example.com.json")" "9" \
  "storage still keeps the failed window's own series"
run --five-hour
check_contains "$OUT" "9% (last known" "the table labels the saved figure last known"
check_eq "$(printf '%s\n' "$(table_only "$OUT")" | awk '{ if (length($0) > m) m = length($0) } END { print (m <= 140) ? "fits" : "wide" }')" "fits" \
  "and the table stays within 140 columns"
unset AI_QUOTAS_LAST_KNOWN_DIR
