<!-- pm-routing:begin -->
Route `shared:menu`. Walk the operator through `/pm`'s options as menus, print the equivalent one-line command, and return that argument string to the existing parser. Loaded only when `PM_MENU=true`.
<!-- pm-routing:end -->
### Guided start (`/pm menu`, issue #2693)

`/pm menu` is a second way in, never a required step. This module sets no parser variable, runs no Step, and writes nothing. It builds one argument string and returns it to SKILL.md, which re-runs the **existing** parse on it with `PM_MENU` cleared. There is no second route into Steps 0-3.

**Never entered by:** a day tick, a probe wake, resume recovery, or any internal `--tick`, `--probe-wake` or `--day-generation` form; or a `menu` that is not the exact first token (`/pm improve the menu rendering` is a goal). SKILL.md's gate enforces this before loading the module.

**Guard (every menu call).** Open a menu only when `AskUserQuestion` is available and `unattended.sh is-active` (installed-first, via Step 0's `resolve_script`) exits 1 with empty stderr (any other exit, or any stderr such as a missing `jq`, leaves the away state unknown, never inactive) and `~/.claude/session-state.json` is either absent or passes `jq -e . ~/.claude/session-state.json` (the scripts read an unparseable file as inactive, so exit 1 alone cannot prove it; a file that exists but fails to parse is unknown, never inactive). A missing question tool, an active unattended mode, or a guard that cannot be established prints the cheat sheet below and stops: start nothing, apply no defaults, take no partial answers. If a hook denies a menu and records the question, print its human-queue receipt exactly and stop. Do not reopen the guide from a queue wake.

**Cheat sheet** (one line per option, exact spelling):

```text
/pm                       rank once (cold start)
/pm day                   continuous day mode
/pm resume                continue saved in-flight state
/pm epic #N               work only the open children of issue N
--window "until 5:00 PM"  fit the batch in a planning window ("3 hours", "overnight")
--away "until 8:00 AM"    declare you are away ("overnight", "2h", "back at 10")
--no-clean                skip the inline cleanup
--lane NAME [--lane-paths a,b] [--lane-labels a,b]   day only: one disjoint scope
--mode speed|cheap|default   set the run mode
<goal text>               rank against a business goal
refresh config            whole remainder: refresh the PM config (cold start only)
```

**Round one** (`ask-menu.md`: at most 4 questions per call, 2-4 options each, recommended first):

1. Run type: `Rank once (Recommended)`, `Day mode`, `Resume`, `Epic`.
2. Time shape: `None (Recommended)`, `Window`, `Away`.

Ask both in one call. Then, knowing the run type, ask extras in a second call so a combination the parser rejects is never offered:

3. Extras, multi-select: `Skip cleanup`, `Run mode`, and `Lane` only when the run type is Day. A skipped group wins over any other pick in it.
4. Goal, single-select: `None (Recommended)`, `Business goal`, and `Refresh config` only when the run type is Rank once and the time shape is None (Away declares unattended mode before a refresh could be confirmed). Refresh and a goal are mutually exclusive (refresh is the whole remainder), and refresh is cold-start only, so Resume, Epic and Day are never offered it.

**Round two.** Ask only for values the chosen options need, using the menu's built-in Other field for text:

- Epic: an issue number. Validate with `pm-epic.sh parse-arg` (Step 0's `resolve_script`); an empty or non-numeric answer re-asks once, then stops with the cheat sheet. Never start an unscoped run.
- Window or away: the value, validated as Step 0b/0c would (`window-plan.sh`, the away normalization), re-asked once.
- Lane: name matching `^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$`, then optional comma-separated paths and labels.
- Run mode: `speed`, `cheap` or `default`. Goal: free text.

Cancel or a second unusable value stops the guide and prints the cheat sheet; nothing starts.

**Assemble** in the parser's order: `day`, `resume`, `epic #N` as chosen; `--no-clean`; `--window "<v>"`; `--away "<v>"`; `--lane NAME --lane-paths <a,b> --lane-labels <a,b>`; `--mode <m>`; then the goal text or `refresh config`. Quote multi-word option values. If a value cannot round-trip through direct syntax without changing its meaning (for example a goal that begins with `default`, `speed`, `cheap` or `epic`), stop and say so. Never evaluate the string as shell.

Print `Equivalent command: /pm <args>` (exactly `/pm` for empty args), then return `<args>` to SKILL.md for the normal parse. Rank once with no extras returns an empty string: a normal cold start.
