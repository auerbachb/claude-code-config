<!-- pm-routing:begin -->
Route `rank:load`. Load the project config, operator order, pause and scope before fetching or composing ranking output.
<!-- pm-routing:end -->
### 1B.1: Load or bootstrap pm-config.md

<!-- test-anchor: pm-rank-load-config -->
```bash
pm_rank_config() (
  umask 077
  local source_config=.claude/pm-config.md config_snapshot
  local list_rc=0 section_rc=0 okr_rc=0 section_names section_name section_body config_body=""
  local config_ok=0 config_try=0
  local okr_body="" okr_mode=false
  if [ -z "${PM_CONFIG_GET:-}" ]; then
    printf '%s\n' 'RANK_CONFIG=defaults' 'LIST_RC=1' 'OKR_MODE=false'
    return
  fi
  if [ ! -e "$source_config" ] && [ ! -L "$source_config" ]; then
    printf '%s\n' 'RANK_CONFIG=missing' 'LIST_RC=2' 'OKR_MODE=false'
    return
  fi
  if [ ! -f "$source_config" ] || ! config_snapshot=$(mktemp "${TMPDIR:-/tmp}/pm-rank-config.XXXXXX"); then
    printf '%s\n' 'RANK_CONFIG=unreadable' 'LIST_RC=2' 'OKR_MODE=false'
    return
  fi
  trap 'rm -f "$config_snapshot"' EXIT
  # A copy that spans an in-place edit can contain more than one version.
  # An atomic rename between the copy and the compare is a different complete
  # file, so retry once and keep that file. Two mismatches stay unreadable.
  while [ "$config_try" -lt 2 ]; do
    if cat "$source_config" > "$config_snapshot" && cmp -s "$source_config" "$config_snapshot"; then
      config_ok=1
      break
    fi
    config_try=$((config_try + 1))
  done
  if [ "$config_ok" -eq 0 ]; then
    printf '%s\n' 'RANK_CONFIG=unreadable' 'LIST_RC=2' 'OKR_MODE=false'
    return
  fi

  section_names=$("$PM_CONFIG_GET" --list --file "$config_snapshot" 2>/dev/null) || list_rc=$?
  # --section returns only the first body of a repeated name. Rebuilding from
  # --list would copy that body onto every later copy and drop the rest.
  if [ "$list_rc" -eq 0 ] && printf '%s\n' "$section_names" | awk 'NF && seen[$0]++ { bad=1 } END { exit !bad }'; then
    list_rc=4
  fi
  if [ "$list_rc" -eq 0 ]; then
    while IFS= read -r section_name; do
      [ -n "$section_name" ] || continue
      section_rc=0
      section_body=$("$PM_CONFIG_GET" --section "$section_name" --file "$config_snapshot" 2>/dev/null) ||
        section_rc=$?
      case "$section_rc" in
        0|1) printf -v config_body '%s## %s\n%s\n' "$config_body" "$section_name" "$section_body" ;;
        *) list_rc="$section_rc"; break ;;
      esac
    done <<< "$section_names"
  fi
  if [ "$list_rc" -eq 0 ] || [ "$list_rc" -eq 1 ]; then
    okr_body=$("$PM_CONFIG_GET" --section OKRs --file "$config_snapshot" 2>/dev/null) || okr_rc=$?
    case "$okr_rc" in
      0)
        # True only when this snapshot body does not start with the placeholder.
        if [ "${okr_body#"No OKRs set"}" = "$okr_body" ]; then
          okr_mode=true
        fi
        ;;
      1) ;;
      *) list_rc="$okr_rc" ;;
    esac
  fi
  case "$list_rc" in
    0) printf 'RANK_CONFIG=ready\nLIST_RC=0\nOKR_MODE=%s\n%s' "$okr_mode" "$config_body" ;;
    1) printf '%s\n' 'RANK_CONFIG=empty' 'LIST_RC=1' 'OKR_MODE=false' ;;
    *) printf 'RANK_CONFIG=failed\nLIST_RC=%s\nOKR_MODE=false\n' "$list_rc" ;;
  esac
)
pm_rank_config
```

Run `pm-rank-load-config` for every rank config load. Section names, section bodies, and `OKR_MODE` come from that one private snapshot, whose bytes matched a second read of the source before parsing. One mismatch is retried, so an atomic replace between those reads is kept. Do not make any other live `--section` read for those values.

- `ready` or `empty` (**CONFIG_EXISTS**): use only the sections and `OKR_MODE` printed by this `pm-rank-load-config` run. The Step 1 start gate has already refreshed an existing file (automatic, or explicit when `/pm refresh config` was given); do not run the refresh again here.
- `missing`: resolve `shared:config` and run its bootstrap (detect infrastructure, map architecture, generate pm-config.md). When it returns without an error, run `pm-rank-load-config` again. That second run is the post-bootstrap re-read of the effective file (the new bootstrap file or a concurrent winner). Use that result. If the post-bootstrap `pm-rank-load-config` re-read is `missing`, `unreadable`, or `failed`, report the bootstrap or read failure, do not run bootstrap again, and continue with no section bodies and `OKR_MODE=false`.
- `unreadable` or `failed` on the first run: report the read failure. Do not bootstrap and do not overwrite the file. Continue with no section bodies and `OKR_MODE=false`.
- `defaults`: continue with defaults and `OKR_MODE=false`.

`OKR_MODE` is true only when that same snapshot's `OKRs` read returns rc 0 and the body does not start with `No OKRs set`.

<!-- pm-routing:begin -->
At this gate, read `shared:priority` and apply its existing instructions.
<!-- pm-routing:end -->
**Read the refill pause before dispatching anything — and before composing the ranking output above**, the way Step 1C runs ahead of everything else in this step. Cold start is the default mode for a bare `/pm`, so this path runs in repos where a human already said "stop" and that stop was persisted. The resume path reads it in 1A.2 and this path reads it here — dispatching without the same read is how an inverted default silently relaunches against an explicit stop:

```bash
REPO_KEY=$("$SESSION_STATE_SH" --repo-key)
RC=0
SCOPE_RC=0
PAUSED=$("$SESSION_STATE_SH" --get ".repos[\"$REPO_KEY\"].refill.paused") || RC=$?
SCOPE=$("$SESSION_STATE_SH" --get ".repos[\"$REPO_KEY\"].refill.scope" 2>/dev/null) || SCOPE_RC=$?
# A requested window that could not be parsed or persisted blocks dispatch (Step 0b).
[[ "${WINDOW_PARSE_FAILED:-}" == "true" ]] && PAUSED=true
```

Interpret **both** reads with **3.4's table, unchanged**: `RC=0` + `true` → paused; `RC=0` + `false`/`null`, or `RC=3` (no state file ever written) → dispatch; any other `RC` → unreadable state is **not** permission, so treat it as paused and say the state was unreadable. `SCOPE_RC` gets the same treatment — a failed scope read yields an empty `$SCOPE`, which is indistinguishable from "no narrowing exists" and would dispatch the full backlog, so anything but `0` or `3` is paused-and-unreadable too. When paused, rank and report only — launch nothing, and say the pause out loud with how to lift it ("Refill is paused (you stopped it earlier) — say resume to restart it"). A non-null `$SCOPE` is a narrowing, not a stop: drop every candidate outside it **before** ranking decides anything, so the recommendations the user reads never contain work they excluded — filtering after the list renders surfaces exactly that work. Name the scope in the report. **This gate binds the default dispatch only.** A live in-chat request to start a specific issue is the human acting, not refill — it proceeds, and it does not on its own lift the pause for future refills. Step 0's degraded rules still win over this default: no `SESSION_STATE_SH` means rank and report without starting pipelines, and an unreadable `chip-launching.md` stops chip offers before they happen.

**An unreadable operator priority is a stop of the same kind** (`PRIORITY_UNREADABLE=true`, 1B.1a): rank and report, launch nothing, and say so with 1B.1a's one-line warning. It lifts on its own once the file reads cleanly again (fixed, or removed) — no human resume is needed, because nothing was paused on purpose.

<!-- pm-routing:begin -->
Epic scope (issue #2545, per session since #2584): read `shared:epic` here, beside `$SCOPE` and before ranking. When Step 0d did not just bind `EPIC_NUMBER`, run its Restore block, so a restored epic (resume, a later re-rank, the same session id after compaction) narrows this ranking to this session's epic only. A plain cold start already cleared this session's slot in Step 0d. With an active epic, bound or restored, apply its candidate filter: the candidate set is that epic's open children intersected with any non-null repo-wide `refill.scope` (empty once the epic is complete). The rest of the backlog is not ranked, offered or launched, and the parent is never a candidate. `released`, `legacy-pending`, `unreadable`, and `no-session-id bound` are pauses: report Restore's `EPIC_PAUSE_REASON` and launch nothing. With no active epic (`none`, `cleared`, or `no-session-id` while nothing is bound), rank the whole backlog as before: no title, label or keyword ever narrows it to an epic. `refill.scope` stays per repository on purpose.
<!-- pm-routing:end -->

