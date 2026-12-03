#!/usr/bin/env bash
# Focused contract checks for the incremental /issue-maker dispatcher.
# This verifies module selection and a file-read trace at the caller boundary;
# it does not claim to observe Claude Code's private runtime loader.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT"
DISPATCH="$ROOT/.claude/skills/issue-maker/scripts/dispatch-module.sh"
TRACE="$(mktemp "${TMPDIR:-/tmp}/issue-maker-trace.XXXXXX")"
trap 'rm -f "$TRACE"' EXIT

total=0
fail=0
assert_eq() {
  local expected="$1" actual="$2" name="$3"
  total=$((total + 1))
  if [[ "$expected" == "$actual" ]]; then
    printf 'ok %s\n' "$name"
  else
    printf 'not ok %s\n  expected: %s\n  actual:   %s\n' "$name" "$expected" "$actual"
    fail=$((fail + 1))
  fi
}

read_path_once() {
  local key="$1" path="$2"
  [[ "$loaded" == *"|$key|"* ]] && return 0
  [[ -r "$path" ]] || return 1
  cat "$path" >/dev/null
  printf '%s\n' "$(cd -- "$(dirname -- "$path")" && pwd -P)/$(basename -- "$path")" >> "$TRACE"
  loaded="${loaded}|$key|"
}

load_once() {
  # Mirrors the entry-point contract: a phase already read in this context is
  # reused; only the single path returned by the dispatcher is opened.
  local op="$1" phase="$2" module
  module=$("$DISPATCH" "$op" "$phase")
  read_path_once "module:$op:$phase" "$module"
}

load_reference() {
  # A nested reference is opened only when the selected procedure reaches its
  # named trigger; unrelated references stay out of the trace.
  read_path_once "reference:$2" "$2"
}

loaded=""
load_once session state
load_once create reflect
load_reference tier-inference .claude/skills/issue-maker/references/tier-inference.md
load_reference time-estimates .claude/reference/time-estimates.md
load_once create dedup
load_reference path-resolution .claude/reference/portable-skill-resolution.md
load_reference autofile-dedup .claude/reference/autofile-dedup.md
load_once create file
load_once create postfile
load_once create dedup # Reuse the module already read in this context.
actual=$(cat "$TRACE")
expected=$(cat <<'EXPECTED'
.claude/skills/issue-maker/modules/session-state.md
.claude/skills/issue-maker/modules/create/reflect-and-draft.md
.claude/skills/issue-maker/references/tier-inference.md
.claude/reference/time-estimates.md
.claude/skills/issue-maker/modules/create/dedup.md
.claude/reference/portable-skill-resolution.md
.claude/reference/autofile-dedup.md
.claude/skills/issue-maker/modules/create/file.md
.claude/skills/issue-maker/modules/create/postfile.md
EXPECTED
)
expected=$(printf '%s\n' "$expected" | sed "s#^#$ROOT/#")
assert_eq "$expected" "$actual" 'create trace reads selected phases and required nested references; repeat is reused'

: > "$TRACE"
loaded=""
load_once session state
load_once update edit
actual=$(cat "$TRACE")
expected=$(cat <<'EXPECTED'
.claude/skills/issue-maker/modules/session-state.md
.claude/skills/issue-maker/modules/update.md
EXPECTED
)
expected=$(printf '%s\n' "$expected" | sed "s#^#$ROOT/#")
assert_eq "$expected" "$actual" 'update trace does not read create, batch, retract, export, or references'

: > "$TRACE"
loaded=""
load_once session state
load_once retract close
actual=$(cat "$TRACE")
expected=$(cat <<'EXPECTED'
.claude/skills/issue-maker/modules/session-state.md
.claude/skills/issue-maker/modules/retract.md
EXPECTED
)
expected=$(printf '%s\n' "$expected" | sed "s#^#$ROOT/#")
assert_eq "$expected" "$actual" 'retract trace reads only session and retract modules'

: > "$TRACE"
loaded=""
load_once session state
load_once create reflect
load_once create increment-draft
load_reference tier-inference .claude/skills/issue-maker/references/tier-inference.md
load_reference time-estimates .claude/reference/time-estimates.md
load_once batch chain
load_once create dedup
load_reference path-resolution .claude/reference/portable-skill-resolution.md
load_reference autofile-dedup .claude/reference/autofile-dedup.md
load_once create crossrefs
load_once create file
load_once create postfile
actual=$(cat "$TRACE")
expected=$(cat <<'EXPECTED'
.claude/skills/issue-maker/modules/session-state.md
.claude/skills/issue-maker/modules/create/reflect-and-draft.md
.claude/skills/issue-maker/modules/create/increment-draft.md
.claude/skills/issue-maker/references/tier-inference.md
.claude/reference/time-estimates.md
.claude/skills/issue-maker/modules/batch.md
.claude/skills/issue-maker/modules/create/dedup.md
.claude/reference/portable-skill-resolution.md
.claude/reference/autofile-dedup.md
.claude/skills/issue-maker/modules/create/crossrefs.md
.claude/skills/issue-maker/modules/create/file.md
.claude/skills/issue-maker/modules/create/postfile.md
EXPECTED
)
expected=$(printf '%s\n' "$expected" | sed "s#^#$ROOT/#")
assert_eq "$expected" "$actual" 'batch trace loads increment rules, chain steps, and required nested references'

: > "$TRACE"
loaded=""
load_once export prompt
# Bounded literal sources are emitted by a tool, rather than loaded as workflows.
reflect="$ROOT/.claude/skills/issue-maker/modules/create/reflect-and-draft.md"
handoff="$ROOT/.claude/skills/issue-maker/modules/handoff.md"
body_excerpt=$(awk '/^## Step 5: Canonical issue body/ {on=1} on {print} on && /^```$/ {closed=1; exit} END {if (!on || !closed) exit 1}' "$reflect")
[[ "$body_excerpt" == *'## Background'* && "$body_excerpt" == *'## Estimate'* ]]
printf '%s#body-template\n' "$reflect" >> "$TRACE"
handoff_excerpt=$(awk '/^\*\*Model:\*\*/ {on=1} on {print} on && /^```$/ {closed=1; exit} END {if (!on || !closed) exit 1}' "$handoff")
[[ "$handoff_excerpt" == *'## Constraints'* && "$handoff_excerpt" == *'Merging is automatic and yours to do'* ]]
printf '%s#handoff-template\n' "$handoff" >> "$TRACE"
load_reference chip-launching .claude/reference/chip-launching.md
actual=$(cat "$TRACE")
expected=$(cat <<'EXPECTED'
.claude/skills/issue-maker/modules/portable-prompt.md
.claude/skills/issue-maker/modules/create/reflect-and-draft.md#body-template
.claude/skills/issue-maker/modules/handoff.md#handoff-template
.claude/reference/chip-launching.md
EXPECTED
)
expected=$(printf '%s\n' "$expected" | sed "s#^#$ROOT/#")
assert_eq "$expected" "$actual" 'portable export reads only its module, bounded literal templates, and chip contract'

actual=$(cd /tmp && "$DISPATCH" update edit)
expected="$ROOT/.claude/skills/issue-maker/modules/update.md"
assert_eq "$expected" "$actual" 'dispatcher resolves modules from its install path outside the repo cwd'

# Parity guards for remote-write uncertainty and shared single/batch handoff gates.
assert_eq 0 "$(grep -q 'do not retry blindly' .claude/skills/issue-maker/modules/update.md; echo $?)" 'update uncertainty requires remote verification before logging'
assert_eq 0 "$(grep -q 'Immediately before applying a confirmed body edit' .claude/skills/issue-maker/modules/update.md; echo $?)" 'update refreshes the issue before applying a whole-body proposal'
assert_eq 0 "$(grep -q 'not compare-and-swap' .claude/skills/issue-maker/modules/update.md; echo $?)" 'update documents the GitHub whole-body concurrency limit'
assert_eq 0 "$(grep -q 'log state was not changed' .claude/skills/issue-maker/modules/retract.md; echo $?)" 'retract uncertainty leaves the log unchanged'
assert_eq 0 "$(grep -q 'chip-pending' .claude/skills/issue-maker/modules/retract.md; echo $?)" 'retract distinguishes pending chips before any release'
assert_eq 0 "$(grep -q 'Handoff recovery needed' .claude/skills/issue-maker/modules/session-state.md; echo $?)" 'compaction surfaces a persisted handoff reservation checkpoint'
assert_eq 0 "$(grep -q 'Resolve `active-work-cap.sh`' .claude/skills/issue-maker/modules/create/postfile.md; echo $?)" 'single and batch postfile share the cap census procedure'
assert_eq 0 "$(grep -q 'only on explicit request' .claude/skills/issue-maker/modules/batch.md; echo $?)" 'batch handoff wording keeps inline as the default'
assert_eq "$ROOT/.claude/skills/issue-maker/modules/session-mode.md" "$("$DISPATCH" session mode)" 'mode-switch requests dispatch to the dedicated mode module'
assert_eq 0 "$(grep -q 'switch to rapid-fire mode.*session:mode' .claude/skills/issue-maker/SKILL.md; echo $?)" 'entry classifies explicit mode switches'

# Document gate (#2543): its own module, wired from sizing, never keyed on "epic".
DOC_GATE="$ROOT/.claude/skills/issue-maker/modules/create/doc-gate.md"
assert_eq "$DOC_GATE" "$("$DISPATCH" create doc-gate)" 'oversized asks dispatch to the document gate module'
assert_eq 0 "$(grep -q 'test-anchor: issue-maker-doc-gate-tiers' "$DOC_GATE"; echo $?)" 'document gate holds the one tier definition'
assert_eq 0 "$(grep -q 'load `create:doc-gate` first' .claude/skills/issue-maker/modules/create/reflect-and-draft.md; echo $?)" 'sizing loads the document gate before chain modules'
assert_eq 0 "$(grep -q 'picked \*\*File as-is\*\*' .claude/skills/issue-maker/modules/create/crossrefs.md; echo $?)" 'the re-cut question follows the gate only on file as-is'
assert_eq 0 "$(grep -q 'Nothing here reads the word "epic"' "$DOC_GATE"; echo $?)" 'the gate never keys on the word epic'
assert_eq 0 "$(grep -qF 'heading `## Increment chain`' "$DOC_GATE"; echo $?)" 'gate checklist uses the /subagent Step 5.1 heading'
assert_eq 0 "$(grep -qF '\n\n## Increment chain\n\n' .claude/skills/subagent/SKILL.md; echo $?)" '/subagent still writes the shared checklist heading'
assert_eq 1 "$(grep -Eiq 'label.*epic|epic.*label' .claude/skills/issue-maker/scripts/*.sh; echo $?)" 'no issue-maker script reads an epic label'
record_chain_snippet=$(awk '/^RECORD_CHAIN=null$/{f=1} f{print} f&&/^fi$/{exit}' .claude/skills/issue-maker/modules/create/file.md)
parent_chain=$(IS_INCREMENT=true CHAIN_ID=c POSITION=0 TOTAL=3 CHAIN_ROLE=parent bash -c "$record_chain_snippet"'
printf "%s" "$RECORD_CHAIN"')
member_chain=$(IS_INCREMENT=true CHAIN_ID=c POSITION=1 TOTAL=3 CHAIN_ROLE= bash -c "$record_chain_snippet"'
printf "%s" "$RECORD_CHAIN"')
assert_eq '{"chain_id":"c","position":0,"total":3,"role":"parent"}' "$parent_chain" 'tracking parent records its role at position 0'
assert_eq '{"chain_id":"c","position":1,"total":3}' "$member_chain" 'chain members keep the unchanged record shape'
assert_eq 0 "$(grep -qF '`- Parent: #<parent>`' "$DOC_GATE"; echo $?)" 'children carry the Parent marker /subagent reads'
assert_eq 1 "$(grep -rqF 'Part of #' .claude/skills/issue-maker; echo $?)" 'no issue-maker module writes the unread Part of marker'
assert_eq 0 "$(grep -qF "sed -n 's/^- Parent: #" .claude/skills/subagent/SKILL.md; echo $?)" '/subagent still reads the Parent marker'
MINE_DEF_LINE=$(grep -m1 '^MINE_DEF=' .claude/skills/issue-maker/modules/session-state.md)
runnable_rows=$(eval "$MINE_DEF_LINE"; printf '%s' '{"issues":[{"number":1,"url":"https://github.com/o/r/issues/1","status":"open","origin":"create","chain":{"chain_id":"c","position":0,"total":2,"role":"parent"}},{"number":2,"url":"https://github.com/o/r/issues/2","status":"open","origin":"create","chain":{"chain_id":"c","position":1,"total":2}},{"number":3,"url":"https://github.com/o/r/issues/3","status":"open","origin":"create","chain":null}]}' | jq -c --arg repo o/r "$MINE_DEF"'[.issues[] | runnable | .number]')
assert_eq '[2,3]' "$runnable_rows" 'the inline offer and hand-off exclude a tracking parent'
assert_eq 0 "$(grep -qF '(.issues[] | runnable | .chip_task_id) = $tok' .claude/skills/issue-maker/modules/create/postfile.md; echo $?)" 'the offer stamp skips a tracking parent'
assert_eq 0 "$(grep -qF 'never offer `"Re-cut remainder"`' .claude/skills/issue-maker/modules/retract.md; echo $?)" 'parent retract offers exactly two unambiguous options'

# Coherence pass (#2544): its own phase, loaded only after the last member.
COHERENCE="$ROOT/.claude/skills/issue-maker/modules/create/coherence.md"
assert_eq "$COHERENCE" "$("$DISPATCH" create coherence)" 'a finished set dispatches to the coherence module'
assert_eq 0 "$(grep -qF '| create / coherence | `modules/create/coherence.md` |' .claude/skills/issue-maker/SKILL.md; echo $?)" 'entry index lists the coherence phase'
assert_eq 0 "$(grep -qF 'load `create:coherence` only when postfile Step 9b2 prints `COHERENCE=run`' .claude/skills/issue-maker/SKILL.md; echo $?)" 'entry loads the coherence phase only on its trigger'
coherence_gate=$(sed -n '/test-anchor: issue-maker-coherence-gate/,/^```$/p' .claude/skills/issue-maker/modules/create/postfile.md)
assert_eq 0 "$(grep -qF 'COHERENCE=run' <<<"$coherence_gate"; echo $?)" 'the coherence gate block is found by its anchor'
assert_eq 1 "$(grep -Eiq 'epic|label' <<<"$coherence_gate"; echo $?)" 'the coherence gate keys on the set, never on epic or labels'
: > "$TRACE"
loaded=""
load_once session state
load_once create postfile
load_once create coherence
expected=$(printf '%s\n' .claude/skills/issue-maker/modules/session-state.md .claude/skills/issue-maker/modules/create/postfile.md .claude/skills/issue-maker/modules/create/coherence.md | sed "s#^#$ROOT/#")
assert_eq "$expected" "$(cat "$TRACE")" 'the coherence pass loads after postfile without other create phases'

# Epic offer (#2547): its own phase, keyed only on the session-filed parent row.
EPIC_OFFER="$ROOT/.claude/skills/issue-maker/modules/create/epic-offer.md"
assert_eq "$EPIC_OFFER" "$("$DISPATCH" create epic-offer)" 'a big tracking parent dispatches to the epic-offer module'
assert_eq 0 "$(grep -qF '| create / epic-offer | `modules/create/epic-offer.md` |' .claude/skills/issue-maker/SKILL.md; echo $?)" 'entry index lists the epic-offer phase'
assert_eq 0 "$(grep -qF 'Load `create:epic-offer` only when postfile Step 9c'"'"'s epic gate prints' .claude/skills/issue-maker/SKILL.md; echo $?)" 'entry loads the epic offer only on its gate'
assert_eq 0 "$(grep -qF 'plus `create:epic-offer` once the document gate'"'"'s plan records a tracking parent' .claude/skills/issue-maker/SKILL.md; echo $?)" 'entry preflights the epic-offer module before the first remote write'
epic_gate=$(sed -n '/test-anchor: issue-maker-epic-gate/,/^```$/p' .claude/skills/issue-maker/modules/create/postfile.md)
assert_eq 0 "$(grep -qF 'epic_parent' <<<"$epic_gate"; echo $?)" 'the epic gate reads the epic_parent selector'
assert_eq 1 "$(grep -Eq '\.title|\.labels|\.body|test\(' <<<"$epic_gate"; echo $?)" 'the epic gate reads no title, label, body or keyword'
assert_eq 0 "$(grep -qF '`"New thread: /pm epic #{N} (Recommended)"`, `"Run {K} issue(s) inline here"`' "$EPIC_OFFER"; echo $?)" 'the epic offer recommends the /pm epic thread first and inline second'
assert_eq 0 "$(grep -qF 'Run `/pm epic #{parent}` in this thread.' .claude/skills/issue-maker/modules/handoff.md; echo $?)" 'the epic handoff payload runs /pm epic for the parent'
assert_eq 0 "$(grep -qF 'Ready to run {N} issue(s) inline via /subagent' .claude/skills/issue-maker/modules/create/postfile.md; echo $?)" 'the ordinary inline offer text is unchanged'
assert_eq 1 "$(grep -c '^\*\*Model:\*\* {MODEL from Step 9b}' .claude/skills/issue-maker/modules/handoff.md)" 'the handoff keeps one chip template'
assert_eq 0 "$(grep -qF '#1190' .claude/reference/chip-launching.md && grep -qF 'A capture-time epic parent' .claude/reference/chip-launching.md; echo $?)" 'chip-launching names the epic parent as a third non-routing case'
assert_eq 0 "$(grep -qF 'One narrow third trigger lives outside `/pm`' .claude/skills/pm/SKILL.md; echo $?)" 'pm Execution Boundary names the third trigger'
assert_eq 0 "$(grep -qF 'epic-parent `/pm epic` thread' .claude/rules/chip-spawn.md; echo $?)" 'chip-spawn emission gate names the epic-parent case'
: > "$TRACE"
loaded=""
load_once session state
load_once create postfile
load_once create epic-offer
load_once offer handoff
expected=$(printf '%s\n' .claude/skills/issue-maker/modules/session-state.md .claude/skills/issue-maker/modules/create/postfile.md .claude/skills/issue-maker/modules/create/epic-offer.md .claude/skills/issue-maker/modules/handoff.md | sed "s#^#$ROOT/#")
assert_eq "$expected" "$(cat "$TRACE")" 'the epic offer loads after postfile and before the handoff, without other create phases'

set +e
"$DISPATCH" create unknown >/dev/null 2>&1
invalid_rc=$?
FAKE_SKILL="$(mktemp -d "${TMPDIR:-/tmp}/issue-maker-missing.XXXXXX")"
mkdir "$FAKE_SKILL/scripts"
cp "$DISPATCH" "$FAKE_SKILL/scripts/dispatch-module.sh"
(cd /tmp && "$FAKE_SKILL/scripts/dispatch-module.sh" update edit >/dev/null 2>&1)
missing_rc=$?
rm -f "$FAKE_SKILL/scripts/dispatch-module.sh"
rmdir "$FAKE_SKILL/scripts" "$FAKE_SKILL"
set -e
assert_eq 2 "$invalid_rc" 'invalid operation phase fails closed'
assert_eq 3 "$missing_rc" 'missing selected module fails closed with its path'

# The phase receipt uses the same atomic log writer as existing issue state.
STATE_LOG="$(mktemp "${TMPDIR:-/tmp}/issue-maker-state.XXXXXX")"
printf '%s\n' '{"target_repo":"owner/repo"}' > "$STATE_LOG"
SET_LOG="$ROOT/.claude/skills/issue-maker/scripts/set-log.sh"
"$SET_LOG" "$STATE_LOG" \
  '.checkpoint = {operation:$operation,module_phase:$phase,issue:(if $issue == "" then null else $issue end),repository:$repo,current_evidence:$evidence,next_step:$next}' \
  --arg operation update --arg phase edit --arg issue 42 --arg repo owner/repo \
  --arg evidence 'issue body fetched; pending user confirmation' --arg next 'present diff and wait for confirmation'
checkpoint=$(jq -c '.checkpoint' "$STATE_LOG")
expected='{"operation":"update","module_phase":"edit","issue":"42","repository":"owner/repo","current_evidence":"issue body fetched; pending user confirmation","next_step":"present diff and wait for confirmation"}'
assert_eq "$expected" "$checkpoint" 'phase checkpoint persists recovery fields atomically'
recovered_repo=$(jq -r '.target_repo // empty' "$STATE_LOG")
assert_eq 'owner/repo' "$recovered_repo" 'session recovery restores target repository from the log'

# A restarted context routes directly from the persisted checkpoint.
: > "$TRACE"
loaded=""
load_once session state
load_once "$(jq -r '.checkpoint.operation' "$STATE_LOG")" "$(jq -r '.checkpoint.module_phase' "$STATE_LOG")"
assert_eq "$ROOT/.claude/skills/issue-maker/modules/session-state.md
$ROOT/.claude/skills/issue-maker/modules/update.md" "$(cat "$TRACE")" 'compaction resumes only session and active update module'

rm -f "$STATE_LOG"

# Execute the production Markdown blocks against offline state and gh stubs.
# These validate state changes and failure behavior, not LLM prose inference.
python3 "$ROOT/tests/issue_maker_workflows.py" "$ROOT"

if (( fail > 0 )); then
  printf '\n%d/%d checks failed\n' "$fail" "$total" >&2
  exit 1
fi
printf '\n%d checks passed\n' "$total"
