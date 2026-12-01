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
python3 - "$ROOT" <<'PY'
import json, pathlib, re, shlex, shutil, subprocess, sys, tempfile, time
root=pathlib.Path(sys.argv[1]); skill=root/'.claude/skills/issue-maker'
def source(name): return (skill/name).read_text()
def blocks(name): return re.findall(r'```bash\n(.*?)\n\s*```', source(name), re.S)
def run(script,cwd=None): return subprocess.run(['bash','-eu','-c',script],text=True,capture_output=True,cwd=cwd)
selector=re.search(r"^MINE_DEF=.*$",source('modules/session-state.md'),re.M)[0]
with tempfile.TemporaryDirectory(prefix='issue-maker-behavior-') as td:
    log=pathlib.Path(td)/'log.json'
    setup=selector+'\n'+f'LOG={shlex.quote(str(log))}\nREPO=owner/repo\n'+f'set_log() {{ {shlex.quote(str(skill/"scripts/set-log.sh"))} "$LOG" "$@"; }}\n'
    def seed(rows): log.write_text(json.dumps({'issues':rows,'target_repo':'owner/repo'}))
    def row(n,**kw): return dict(number=n,title=f'Issue {n}',url=f'https://github.com/owner/repo/issues/{n}',status='open',chip_task_id=None,created_at='2026-10-30',**kw)
    # The production writer must serialize reads as well as atomic renames.
    seed([])
    writers=[subprocess.Popen(['bash','-eu','-c',setup+"set_log '.counter = ((.counter // 0) + 1)'"],text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,cwd=root) for _ in range(12)]
    results=[p.communicate(timeout=20) for p in writers]
    assert all(p.returncode==0 for p in writers) and json.loads(log.read_text())['counter']==12,results
    before=log.read_bytes()
    for bad_filter in ('empty','., .','42','if .counter != 0 then error("stale") else . end'):
        r=run(setup+'set_log '+shlex.quote(bad_filter))
        assert r.returncode!=0 and log.read_bytes()==before and not list(log.parent.glob(log.name+'.tmp.*')),(bad_filter,r.stderr)
    print('ok workflow: locked writer preserves concurrent updates and rejects stale/empty/multiple/nonobject results without changing the log')
    # First-session setup is an exclusive complete-file publish. A late first
    # invocation must not replace a winner after it records external work.
    initialize=next(b for b in blocks('modules/session-state.md') if 'created_at:$now' in b)
    seed([row(1,origin='create')]);data=json.loads(log.read_text());data['handoff_checkpoint']={'state':'spawn-uncertain','task_id':None};log.write_text(json.dumps(data));before=log.read_bytes()
    r=run(setup+'ARGUMENTS=""\nSESSION_ID=late-initializer\ngh() { printf owner/repo; }\n'+initialize)
    assert r.returncode==1 and log.read_bytes()==before and not list(log.parent.glob(log.name+'.init.*')),(r.stderr,log.read_text())
    log.unlink()
    r=run(setup+'ARGUMENTS=rapid-fire\nSESSION_ID=fresh-initializer\ngh() { printf owner/repo; }\n'+initialize)
    assert r.returncode==0 and json.loads(log.read_text())['mode']=='rapid-fire' and json.loads(log.read_text())['session_id']=='fresh-initializer' and not list(log.parent.glob(log.name+'.init.*')),(r.stderr,log.read_text())
    print('ok workflow: session initialization publishes complete bytes exclusively and preserves a concurrent winner receipt')
    # Threshold configuration is read from the target checkout only; a helper
    # installed elsewhere must not silently apply the invoking repo's policy.
    thresholds=next(b for b in blocks('modules/create/reflect-and-draft.md') if 'SPLIT_THRESHOLDS=' in b)
    th_home=pathlib.Path(td)/'threshold-home'; th_helper=th_home/'.claude/scripts/split-thresholds.sh'; th_helper.parent.mkdir(parents=True)
    th_args=pathlib.Path(td)/'threshold-args'
    th_helper.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$@" > '+shlex.quote(str(th_args))+"\nprintf '{\\\"split_over_min\\\":240,\\\"increment_bound_min\\\":120}\\n'\n"); th_helper.chmod(0o755)
    git_stub='git() { if [[ "$1" == rev-parse ]]; then printf /target/root; else printf "%s" "$ORIGIN_URL"; fi; }\n'
    r=run('HOME='+shlex.quote(str(th_home))+'\nORIGIN_URL=git@github.com:owner/repo.git\n'+git_stub+setup+thresholds+'\nprintf "RESULT=%s/%s" "$SPLIT_OVER_MIN" "$INCREMENT_BOUND_MIN"')
    assert r.returncode==0 and r.stdout.endswith('RESULT=240/120') and th_args.read_text().splitlines()==['--json','--path','/target/root'],(r.returncode,r.stdout,r.stderr,th_args.read_text() if th_args.exists() else None)
    th_args.unlink()
    r=run('HOME='+shlex.quote(str(th_home))+'\nORIGIN_URL=git@github.com:other/repo.git\n'+git_stub+setup+thresholds+'\nprintf "RESULT=%s/%s" "$SPLIT_OVER_MIN" "$INCREMENT_BOUND_MIN"')
    assert r.returncode==0 and r.stdout.endswith('RESULT=180/120') and not th_args.exists() and 'current checkout does not match owner/repo' in r.stderr,(r.returncode,r.stdout,r.stderr)
    print('ok workflow: sizing reads target repo thresholds and degrades explicitly when checkout origin differs')
    seed([row(1,origin='create'),row(2,origin='update'),row(3),row(4,edited_at='2026-10-31'),row(5,edited_at='2026-10-31',tier='Light'),dict(row(6),url='https://github.com/other/repo/issues/6')])
    stamp=next(b for b in blocks('modules/create/postfile.md') if 'OFFER_TOKEN="offer-' in b)
    r=run(setup+stamp); assert r.returncode==0,r.stderr
    rows=json.loads(log.read_text())['issues']
    assert [x['number'] for x in rows if x['chip_task_id']]==[1,3,5],rows
    cleanup='set_log "$MINE_DEF"\'(.issues[] | mine | .chip_task_id) = null\' --arg repo "$REPO"'
    r=run(setup+cleanup); assert r.returncode==0,r.stderr
    assert all(x['chip_task_id'] is None for x in json.loads(log.read_text())['issues'])
    print('ok workflow: offers and cleanup include filed/legacy-created rows, exclude update-only/foreign/ambiguous rows')
    fetch=blocks('modules/update.md')[0]
    r=run(setup+'\nN=42\nDELIVERS=stale\nEST_BOUND=300\ngh() { printf \'%s\' \'{"title":"Fetched title","url":"https://github.com/owner/repo/issues/42","state":"CLOSED","body":"old body"}\'; }\n'+fetch+'\nprintf \'%s|%s|%s|%s|%s\' "$TITLE" "$ISSUE_URL" "$ISSUE_STATUS" "$DELIVERS" "$EST_BOUND"')
    assert r.returncode==0 and r.stdout.endswith('Fetched title|https://github.com/owner/repo/issues/42|closed||'),(r.stdout,r.stderr)
    update=next(b for b in blocks('modules/update.md') if 'set_log' in b)
    seed([dict(row(42),url='https://github.com/foreign/repo/issues/42')])
    before=json.loads(log.read_text())['issues'][0]
    r=run(setup+'N=42\nUPDATE_RECEIPT='+shlex.quote(json.dumps(dict(repo='owner/repo',number=42,title='Fetched title',url='https://github.com/owner/repo/issues/42',status='closed')))+'\n'+update)
    assert r.returncode==0,r.stderr
    rows=json.loads(log.read_text())['issues']; assert rows[0]==before and rows[1]['origin']=='update' and rows[1]['title']=='Fetched title' and rows[1]['status']=='closed',rows
    print('ok workflow: update fetch assigns metadata and backfills the right repo without creating offered work')
    # A mode switch is a persisted session operation, not an initial-argument re-seed.
    seed([]); data=json.loads(log.read_text()); data['mode']='default'; log.write_text(json.dumps(data))
    mode_block=blocks('modules/session-mode.md')[0]
    r=run(setup+'REQUESTED_MODE=rapid-fire\n'+mode_block+'\nprintf "%s" "$MODE"')
    assert r.returncode==0 and r.stdout=='rapid-fire' and json.loads(log.read_text())['mode']=='rapid-fire',(r.stdout,r.stderr,log.read_text())
    r=run(setup+'REQUESTED_MODE=default\n'+mode_block+'\nprintf "%s" "$MODE"')
    assert r.returncode==0 and r.stdout=='default' and json.loads(log.read_text())['mode']=='default',(r.stdout,r.stderr,log.read_text())
    print('ok workflow: explicit mode switches persist in the recovered session log')
    # Session helper resolution follows the selected dispatcher root, even when
    # the invocation runs outside the repository or uses an installed copy.
    resolve_setup=blocks('modules/session-state.md')[0]
    writer_setup=next(b for b in blocks('modules/session-state.md') if 'SET_LOG=""' in b)
    installed=pathlib.Path(td)/'installed/.claude/skills/issue-maker'; (installed/'scripts').mkdir(parents=True)
    for name in ['dispatch-module.sh','resolve-log.sh','set-log.sh']:
        shutil.copy2(skill/'scripts'/name,installed/'scripts'/name)
    (installed/'../../scripts').resolve().mkdir(parents=True,exist_ok=True)
    shutil.copy2(root/'.claude/scripts/state-lock.sh',(installed/'../../scripts/state-lock.sh').resolve())
    for label,skill_root,home in [('bundled',skill,pathlib.Path(td)/'home-bundled'),('installed',installed,pathlib.Path(td)/'home-installed')]:
        home.mkdir(parents=True)
        dispatcher=skill_root/'scripts/dispatch-module.sh'
        r=run('export HOME='+shlex.quote(str(home))+'\nexport DISPATCHER='+shlex.quote(str(dispatcher.resolve()))+'\nexport CLAUDE_SESSION_ID=local-'+label+'\n'+resolve_setup+'\nprintf "RESOLVE=%s|LOG=%s|SESSION=%s" "$RESOLVE_LOG" "$LOG" "$SESSION_ID"',cwd='/tmp')
        fields=dict(part.split('=',1) for part in r.stdout.split('|')) if r.stdout else {}
        assert r.returncode==0 and fields.get('RESOLVE')==str((skill_root/'scripts/resolve-log.sh').resolve()) and fields.get('SESSION'),(label,r.returncode,r.stdout,r.stderr)
        helper_log=home/'.claude/handoffs/writer-check.json'; helper_log.parent.mkdir(parents=True,exist_ok=True); helper_log.write_text('{"issues":[]}')
        r=run('export HOME='+shlex.quote(str(home))+'\nexport DISPATCHER='+shlex.quote(str(dispatcher.resolve()))+'\nLOG='+shlex.quote(str(helper_log))+'\n'+writer_setup+'\nset_log \'.mode = $v\' --arg v rapid-fire\nprintf "%s" "$SET_LOG"',cwd='/tmp')
        assert r.returncode==0 and r.stdout==str((skill_root/'scripts/set-log.sh').resolve()) and json.loads(helper_log.read_text())['mode']=='rapid-fire',(label,r.returncode,r.stdout,r.stderr,helper_log.read_text())
    # Published skills are directory symlinks; bind the lock to that physical
    # installation too, rather than accidentally using an ambient global copy.
    linked=pathlib.Path(td)/'linked-skill';linked.symlink_to(installed,target_is_directory=True)
    r=run('LOG='+shlex.quote(str(helper_log))+'\n'+shlex.quote(str(linked/'scripts/set-log.sh'))+' "$LOG" \' .symlink_writer = true \'',cwd='/tmp')
    assert r.returncode==0 and json.loads(helper_log.read_text())['symlink_writer'] is True,r.stderr
    (installed/'../../scripts/state-lock.sh').resolve().unlink()
    before=helper_log.read_bytes()
    r=run('LOG='+shlex.quote(str(helper_log))+'\n'+shlex.quote(str(linked/'scripts/set-log.sh'))+' "$LOG" \' .unexpected = true \'',cwd=root)
    assert r.returncode!=0 and helper_log.read_bytes()==before and 'state-lock.sh missing' in r.stderr,(r.returncode,r.stderr)
    print('ok workflow: bundled and installed invocations resolve session helpers from DISPATCHER outside the repo cwd')
    # A shell guard cannot stand in for explicit user acceptance or skill execution.
    seed([dict(row(1,origin='create'),chip_task_id='offer-token'),dict(row(2,origin='create'),chip_task_id='foreign-token',url='https://github.com/other/repo/issues/2')])
    inline_guard=next(b for b in blocks('modules/create/postfile.md') if 'INLINE_REQUEST=' in b)
    accept=next(b for b in blocks('modules/create/postfile.md') if 'INLINE_RESULT' in b)
    before=log.read_bytes();r=run(setup+inline_guard);assert r.returncode==1 and log.read_bytes()==before
    r=run(setup+'USER_ACCEPTED=true\n'+inline_guard);assert r.returncode==0,r.stderr
    data=json.loads(log.read_text());assert not data.get('offer_accepted') and data['issues'][0]['chip_task_id']=='offer-token' and data['inline_checkpoint']['issues']==[1]
    inline_attempt=data['inline_checkpoint']['attempt_id']
    accept='INLINE_ATTEMPT_ID='+shlex.quote(inline_attempt)+'\n'+accept
    pending=log.read_bytes();r=run(setup+accept);assert r.returncode==1 and log.read_bytes()==pending
    r=run(setup+'INLINE_RESULT=failed\n'+accept);assert r.returncode==1 and log.read_bytes()==pending
    calls=pathlib.Path(td)/'accept-calls';failing='set_log() { printf x >> '+shlex.quote(str(calls))+'; return 1; }\n'
    r=run(setup+failing+'INLINE_RESULT=success\n'+accept+'\nprintf AFTER');assert r.returncode==1 and log.read_bytes()==pending and 'AFTER' not in r.stdout
    r=run(setup+'INLINE_RESULT=success\n'+accept);data=json.loads(log.read_text());assert r.returncode==0 and data['offer_accepted'] is True and data['inline_checkpoint'] is None and data['issues'][0]['chip_task_id'] is None and data['issues'][1]['chip_task_id']=='foreign-token',(r.stderr,data)
    print('ok workflow: separate guard/invocation/receipt calls cannot autoaccept, failure retains intent, confirmed success clears only covered tokens')
    close=next(b for b in blocks('modules/retract.md') if 'if ! gh issue close' in b)
    for remote,view_rc,expected_rc,expected_status in [('OPEN',0,1,'open'),('',1,1,'open'),('CLOSED',0,0,'closed')]:
        seed([dict(row(42,origin='create'),chip_task_id='offer-original')]); before=log.read_bytes()
        gh='gh() { if [[ "$2" == close ]]; then return 1; fi; printf \'%s\' '+shlex.quote(remote)+'; return '+str(view_rc)+'; }\n'
        r=run(setup+'N=42\n'+gh+close)
        assert r.returncode==expected_rc,(r.returncode,r.stderr)
        rows=json.loads(log.read_text())['issues']; assert rows[0]['status']==expected_status and rows[0]['chip_task_id']=='offer-original',rows
        if expected_rc: assert log.read_bytes()==before,'uncertain or failed close mutated state'
    print('ok workflow: failed/uncertain close leaves state byte-identical; verified lost response logs only closed status and retains cleanup token')
    seed([row(42,origin='create',chain={'chain_id':'c','position':1,'total':2})])
    data=json.loads(log.read_text()); data['active_chain']={'chain_id':'c','total':2,'repository':'owner/repo'}; log.write_text(json.dumps(data))
    r=run(setup+'N=42\nCHAIN_ID=c\ngh() { return 0; }\n'+close)
    data=json.loads(log.read_text()); assert r.returncode==0 and data['issues'][0]['status']=='closed' and data['active_chain'] is None,(r.stderr,data)
    print('ok workflow: retracting the last filed member clears its cancelled active-chain recovery receipt')
    seed([row(42,origin='create',chain={'chain_id':'c','position':3,'total':4}),dict(row(42,origin='create',chain={'chain_id':'c','position':3,'total':4}),url='https://github.com/foreign/repo/issues/42')])
    data=json.loads(log.read_text()); data['active_chain']={'chain_id':'c','total':4,'repository':'owner/repo'}; log.write_text(json.dumps(data))
    recut=next(b for b in blocks('modules/retract.md') if 'SURVIVOR_N' in b)
    r=run(setup+'SURVIVOR_N=42\nCHAIN_ID=c\nNEW_TITLE="Theme 2/3"\nNEW_POSITION=2\nNEW_TOTAL=3\n'+recut);assert r.returncode==0,r.stderr
    data=json.loads(log.read_text()); rows=data['issues']; assert rows[0]['title']=='Theme 2/3' and rows[0]['chain']=={'chain_id':'c','position':2,'total':3} and rows[1]['chain']['position']==3 and data['active_chain']['total']==3,(rows,data)
    print('ok workflow: re-cut updates survivor title, coordinates, and active plan total together')
    # First handoff emission after a declined inline offer has no token to reuse.
    seed([row(1,origin='create'),row(2,origin='update')])
    release_block=next(b for b in blocks('modules/handoff.md') if 'handoff_release_unstarted()' in b)
    payload_setup='HANDOFF_ISSUES_JSON=$(jq -c --arg repo \"$REPO\" \"$MINE_DEF\"\'[.issues[] | mine | .number]\' \"$LOG\")\nHANDOFF_PAYLOAD=\'**Model:** fixture\n**Effort:** fixture\nVerbatim prompt with shell-looking $(literal) and `literal` text.\n\'\n'
    handoff_stamp=release_block+'\n'+next(b for b in blocks('modules/handoff.md') if 'OFFER_TOKEN="offer-' in b)
    r=run(setup+'CHIP_TOOL_AVAILABLE=false\nISSUE_ARGS=()\n'+payload_setup+handoff_stamp); assert r.returncode==0,r.stderr
    rows=json.loads(log.read_text())['issues']; assert rows[0]['chip_task_id'].startswith('offer-') and rows[1]['chip_task_id'] is None
    print('ok workflow: explicit fallback handoff after decline stamps only session-filed rows')
    # An unset or false chip-tool flag takes the uncounted path and says so (#1892).
    for flag,needle in [('unset CHIP_TOOL_AVAILABLE\n','CHIP_TOOL_AVAILABLE not set'),('CHIP_TOOL_AVAILABLE=false\n','CHIP_TOOL_AVAILABLE=false')]:
        seed([row(1,origin='create'),row(2,origin='update')])
        r=run(setup+flag+'ISSUE_ARGS=()\n'+payload_setup+handoff_stamp); assert r.returncode==0,r.stderr
        assert 'DEGRADED:' in r.stderr and needle in r.stderr and 'continuing uncounted' in r.stderr,(flag,r.stderr)
    print('ok workflow: unset or false CHIP_TOOL_AVAILABLE emits DEGRADED for the uncounted handoff path')
    # Execute the production reservation/stamp/launch/receipt/cleanup fences with
    # the REAL registry helper. Only boundary failures are injected by a shim.
    home=pathlib.Path(td)/'reserve-home'; registry=home/'.claude/skills-worktree/.claude/scripts/chip-offer-registry.sh'; registry.parent.mkdir(parents=True)
    cap=registry.parent/'active-work-cap.sh'; cap_args=pathlib.Path(td)/'cap-args'
    cap.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$@" > '+shlex.quote(str(cap_args))+'\nprintf \'{"free":1,"registry_baseline":0}\\n\'\n'); cap.chmod(0o755)
    registry_args=pathlib.Path(td)/'registry-args'
    reserve_started=pathlib.Path(td)/'reserve-started'; reserve_continue=pathlib.Path(td)/'reserve-continue'
    registry.write_text('''#!/usr/bin/env bash
printf '%s\\n' "$*" >> '''+shlex.quote(str(registry_args))+'''
case " $* " in
  *" --reserve "*)
    [[ "${FAULT:-}" == deny ]] && exit 7
    if [[ "${FAULT:-}" == reserve-hold ]]; then
      : > '''+shlex.quote(str(reserve_started))+'''
      for wait_tick in {1..500}; do [ ! -f '''+shlex.quote(str(reserve_continue))+''' ] || break; sleep .02; done
      [ -f '''+shlex.quote(str(reserve_continue))+''' ] || exit 4
    fi
    if [[ "${FAULT:-}" == reserve-lost ]]; then bash '''+shlex.quote(str(root/'.claude/scripts/chip-offer-registry.sh'))+''' "$@" >/dev/null; exit 4; fi ;;
  *" --list "*) [[ "${FAULT:-}" == list-fail ]] && exit 4 ;;
  *" --retract "*) [[ "${FAULT:-}" == retract-fail ]] && exit 4 ;;
esac
exec bash '''+shlex.quote(str(root/'.claude/scripts/chip-offer-registry.sh'))+''' "$@"
'''); registry.chmod(0o755)
    env_setup='export HOME='+shlex.quote(str(home))+'\nCHIP_TOOL_AVAILABLE=true\n'+payload_setup
    state_file=home/'.claude/session-state.json'
    def fresh():
        seed([row(1,origin='create'),row(2,origin='update'),dict(row(3,origin='create'),url='https://github.com/foreign/repo/issues/3')])
        state_file.write_text('{"repos":{"foreign/repo":{"chip_offers":[{"task_id":"foreign","state":"running"}]}}}')
        registry_args.write_text('')
    def offers(): return json.loads(state_file.read_text())['repos'].get('owner/repo',{}).get('chip_offers',[])
    def invoke(extra='',body=handoff_stamp):
        attempt=json.loads(log.read_text()).get('handoff_checkpoint') or {}
        return run(setup+env_setup+release_block+'\nHANDOFF_ATTEMPT_ID='+shlex.quote(attempt.get('attempt_id',''))+'\n'+extra+'\n'+body)
    launch=next(b for b in blocks('modules/handoff.md') if '.delivery_mode = "chip-pending"' in b)
    receipt=next(b for b in blocks('modules/handoff.md') if '.delivery_mode = "chip" | .reg_tid =' in b)
    fallback=next(b for b in blocks('modules/handoff.md') if 'SPAWN_OUTCOME' in b)
    # A resolved-but-unreadable cap never takes the uncounted admission path.
    cap_good=cap.read_text();cap.write_text('#!/usr/bin/env bash\nexit 4\n')
    fresh();r=invoke();assert r.returncode==1 and not offers() and not registry_args.read_text()
    cap.write_text(cap_good)
    # Failure before reservation intent cannot write either external store.
    fresh(); r=invoke('set_log() { return 1; }'); assert r.returncode==1 and not offers() and not registry_args.read_text()
    # Payload-save/preflight failure stops before reservation or any tool action.
    fresh();before=log.read_bytes();r=invoke('python3() { return 1; }')
    assert r.returncode==1 and log.read_bytes()==before and not offers() and not registry_args.read_text(),r.stderr
    fresh();before=log.read_bytes();r=invoke('HANDOFF_ISSUES_JSON="[999]"')
    assert r.returncode==1 and log.read_bytes()==before and not offers() and not registry_args.read_text(),r.stderr
    # A cap race may checkpoint admission intent but never stamps/emits or leaks a slot.
    fresh();r=invoke('export FAULT=deny');d=json.loads(log.read_text());assert r.returncode==7 and d.get('reg_tid') is None and d['issues'][0]['chip_task_id'] is None and not offers(),(r.stderr,d)
    assert cap_args.read_text().splitlines()==['--json','--repo','owner/repo']
    # Lost successful reserve response is reconciled by exact caller ID, not retried.
    fresh();r=invoke('export FAULT=reserve-lost');d=json.loads(log.read_text());assert r.returncode==0 and len(offers())==1 and d['reg_tid']==offers()[0]['task_id'] and d['delivery_mode']=='chip-reserved' and offers()[0]['issues']==[1],(r.stderr,d,offers())
    assert d['issues'][1]['chip_task_id'] is None and d['issues'][2]['chip_task_id'] is None
    # Restart before any spawn is described as reservation, never a started chip.
    recovery=next(b for b in blocks('modules/session-state.md') if 'if [ -f "$LOG" ]' in b)
    r=run(setup+recovery);assert r.returncode==0 and 'capacity reserved; no spawn confirmed' in r.stdout and 'chip started' not in r.stdout,r.stdout
    before=log.read_bytes();r=invoke();assert r.returncode==1 and log.read_bytes()==before and len(offers())==1
    # Unknown registry read preserves intent and blocks a launch (no stamp yet).
    fresh();r=invoke('export FAULT=list-fail');d=json.loads(log.read_text());assert r.returncode==1 and d['handoff_checkpoint']['state']=='reservation-intent' and d['issues'][0]['chip_task_id'] is None and len(offers())==1
    # Failed offer stamp with confirmed release clears the pre-persisted receipt.
    fail_stamp='set_log() { if [[ "$1" == *"chip_task_id) = $tok"* ]]; then return 1; fi; '+shlex.quote(str(skill/'scripts/set-log.sh'))+' "$LOG" "$@"; }'
    # Literal $tok must be matched, not expanded under nounset.
    fail_stamp=fail_stamp.replace('== *"chip_task_id) = $tok"*','== *\'chip_task_id) = $tok\'*')
    fresh();r=invoke(fail_stamp);d=json.loads(log.read_text());assert r.returncode==1 and d['reg_tid'] is None and d['handoff_checkpoint'] is None and offers()[0]['state']=='retracted' and d['issues'][0]['chip_task_id'] is None,(r.stderr,d,offers())
    fresh();r=invoke('export FAULT=retract-fail\n'+fail_stamp);d=json.loads(log.read_text());assert r.returncode==1 and d['reg_tid'] and d['handoff_checkpoint']['state']=='cleanup-pending' and d['handoff_checkpoint']['spawn_status']=='not-started' and offers()[0]['state']=='offered'
    # A failed local cleanup after successful retract retains enough for restart.
    fresh();r=invoke(fail_stamp.replace("then return 1; fi;", "then return 1; fi; if [[ \"$1\" == *'.reg_tid = null'* ]]; then return 1; fi;",1));d=json.loads(log.read_text());assert r.returncode==1 and d['reg_tid'] and offers()[0]['state']=='retracted'
    # Pre-tool intent failure stops; no tool was invoked and reservation is released.
    fresh();r=invoke();assert r.returncode==0,r.stderr
    reg=json.loads(log.read_text())['reg_tid']; base_state=log.read_bytes(); base_registry=state_file.read_bytes()
    def saved(): log.write_bytes(base_state);state_file.write_bytes(base_registry)
    replay=next(b for b in blocks('modules/handoff.md') if '# Load the definitions fence above' in b)
    attempt=json.loads(base_state)['handoff_checkpoint']['attempt_id']
    replay_receipt=json.loads(base_state)['handoff_replays'][attempt]
    frozen=pathlib.Path(replay_receipt['path']);frozen_bytes=frozen.read_bytes()
    assert frozen.stat().st_mode & 0o077 == 0 and frozen_bytes.endswith(b'\n') and replay_receipt['issues']==[1]
    assert replay_receipt['sha256']==__import__('hashlib').sha256(frozen_bytes).hexdigest()
    # Replaying uses only the saved file; changing current issue text cannot
    # regenerate or change it, and live-offer cleanup keeps its replay receipt.
    r=invoke('', 'handoff_restore && handoff_release_unstarted "$OFFER_TOKEN"');assert r.returncode==0,r.stderr
    after=json.loads(log.read_text());assert after['handoff_checkpoint'] is None and after['handoff_replays'][attempt]==replay_receipt
    after['issues'][0]['title']='Changed after offer cleanup';log.write_text(json.dumps(after));before=log.read_bytes();args=registry_args.read_text()
    r=invoke('HANDOFF_ATTEMPT_ID='+shlex.quote(attempt),replay)
    assert r.returncode==0 and r.stdout.encode()==frozen_bytes and log.read_bytes()==before and registry_args.read_text()==args,(r.stdout,r.stderr)
    frozen.chmod(0o600);frozen.write_bytes(b'tampered');frozen.chmod(0o400)
    r=invoke('HANDOFF_ATTEMPT_ID='+shlex.quote(attempt),replay)
    assert r.returncode==1 and not r.stdout and 'hash mismatch' in r.stderr and registry_args.read_text()==args,r.stderr
    frozen.chmod(0o600);frozen.write_bytes(frozen_bytes);frozen.chmod(0o400)
    saved()
    print('ok workflow: private per-attempt frozen payload/hash/issue receipt survives cleanup and replays exact bytes; failed save/stale input/tamper cannot emit or launch')
    launch_fail='set_log() { if [[ "$1" == *\'spawn-uncertain\'* ]]; then return 1; fi; '+shlex.quote(str(skill/'scripts/set-log.sh'))+' "$LOG" "$@"; }'
    r=invoke('REGISTRY='+shlex.quote(str(registry))+'\nREG_TID='+shlex.quote(reg)+'\nOFFER_TOKEN='+shlex.quote(json.loads(base_state)['issues'][0]['chip_task_id'])+'\n'+launch_fail,release_block+'\n'+launch);assert r.returncode==1 and offers()[0]['state']=='retracted' and json.loads(log.read_text())['issues'][0]['chip_task_id'] is None
    # A writer can commit and lose its response. A committed launch intent
    # remains unknown and cannot be rolled back as proof of non-creation.
    saved()
    lost_launch='set_log() { '+shlex.quote(str(skill/'scripts/set-log.sh'))+' "$LOG" "$@" || return $?; [[ "$1" != *\'spawn-uncertain\'* ]]; }'
    r=invoke(lost_launch,launch);d=json.loads(log.read_text())
    assert r.returncode==1 and d['handoff_checkpoint']['spawn_status']=='unknown' and offers()[0]['state']=='offered',(r.stderr,d,offers())
    # A committed stamp with a lost response is cleaned by its exact token.
    fresh()
    lost_stamp='set_log() { '+shlex.quote(str(skill/'scripts/set-log.sh'))+' "$LOG" "$@" || return $?; [[ "$1" != *\'chip_task_id) = $tok\'* ]]; }'
    r=invoke(lost_stamp);d=json.loads(log.read_text())
    assert r.returncode==1 and d['reg_tid'] is None and d['handoff_checkpoint'] is None and d['issues'][0]['chip_task_id'] is None and offers()[0]['state']=='retracted',(r.stderr,d,offers())
    # A restart during tool invocation has unknown outcome; fallback cannot release it.
    saved();r=invoke('',launch);assert r.returncode==0,r.stderr
    pending_state=log.read_bytes();r=run(setup+recovery);assert 'spawn outcome unknown' in r.stdout and 'chip started' not in r.stdout,r.stdout
    r=invoke('',launch);assert r.returncode==1 and log.read_bytes()==pending_state,'launch fence must reject replay after intent'
    r=invoke('REGISTRY='+shlex.quote(str(registry))+'\nREG_TID='+shlex.quote(reg)+'\nSPAWN_OUTCOME=unknown',release_block+'\n'+fallback);assert r.returncode==1 and log.read_bytes()==pending_state and offers()[0]['state']=='offered'
    # The release helper itself refuses unknown spawn and wrong-repo identities.
    for guard_args in ('','REPO=other/repo\n'):
        r=invoke('REGISTRY='+shlex.quote(str(registry))+'\nREG_TID='+shlex.quote(reg)+'\n'+guard_args,release_block+'\nhandoff_release_unstarted')
        assert r.returncode==1 and log.read_bytes()==pending_state and offers()[0]['state']=='offered'
    # Inline refresh/accept/decline cannot overwrite a pending chip receipt.
    for inline_block in [b for b in blocks('modules/create/postfile.md') if 'HOLD: reconcile existing chip' in b]:
        r=run(setup+inline_block);assert r.returncode==1 and log.read_bytes()==pending_state,(r.stderr,log.read_text())
    # A malformed atomic update leaves the prior log intact and no temp file.
    before=log.read_bytes();r=run(setup+"set_log 'this is invalid jq'\n")
    assert r.returncode!=0 and log.read_bytes()==before and not list(log.parent.glob(log.name+'.tmp.*'))
    # Confirmed spawn, failed primary receipt, and failed BOTH writes retain reg ID.
    for failure in ('none','first','all'):
        log.write_bytes(pending_state);state_file.write_bytes(base_registry)
        fail='' if failure=='none' else ('set_log() { return 1; }' if failure=='all' else 'set_log() { if [[ "$1" == *\'.delivery_mode = "chip" |\'* ]]; then return 1; fi; '+shlex.quote(str(skill/'scripts/set-log.sh'))+' "$LOG" "$@"; }')
        r=invoke('REG_TID='+shlex.quote(reg)+'\nTASK_ID=task-confirmed\n'+fail,receipt);d=json.loads(log.read_text())
        assert d['reg_tid']==reg and offers()[0]['state']=='offered'
        assert (r.returncode,d['handoff_checkpoint']['state'])==((0,'spawned') if failure=='none' else (1,'spawned-receipt-pending' if failure=='first' else 'spawn-uncertain')),(r.stderr,d)
        rec=run(setup+recovery);assert ('spawn outcome unknown' in rec.stdout)==(failure=='all'),rec.stdout
    # Confirmed spawned receipt cannot be overwritten by a false fallback classification.
    log.write_bytes(pending_state);state_file.write_bytes(base_registry)
    r=invoke('TASK_ID=task-confirmed\n',receipt);assert r.returncode==0,r.stderr
    confirmed=log.read_bytes();r=invoke('SPAWN_OUTCOME=not-started\n',fallback);assert r.returncode==1 and log.read_bytes()==confirmed
    # Explicit no-creation response releases and leaves the copyable offer token.
    log.write_bytes(pending_state);state_file.write_bytes(base_registry)
    r=invoke('REGISTRY='+shlex.quote(str(registry))+'\nREG_TID='+shlex.quote(reg)+'\nSPAWN_OUTCOME=not-started',release_block+'\n'+fallback);d=json.loads(log.read_text());assert r.returncode==0 and d['reg_tid'] is None and d['delivery_mode']=='inline' and d['issues'][0]['chip_task_id'].startswith('offer-') and offers()[0]['state']=='retracted'
    # Retract after confirmed remote close: reserved can release; unknown/spawned cannot.
    retract_cleanup=next(b for b in blocks('modules/retract.md') if 'CLOSED_NUMBERS_JSON=' in b)
    for mode,status,should_release in [('chip-reserved','not-started',True),('chip-pending','unknown',False),('chip','spawned',False)]:
        saved();d=json.loads(log.read_text());d['issues'][0]['status']='closed';d['delivery_mode']=mode;d['handoff_checkpoint']['spawn_status']=status;log.write_text(json.dumps(d))
        tok=d['issues'][0]['chip_task_id'];r=invoke('N=1\nSHARERS=0\nOFFER_TOKEN='+shlex.quote(tok),retract_cleanup);after=json.loads(log.read_text())
        assert (r.returncode==0)==should_release,(r.stderr,after)
        assert offers()[0]['state']==('retracted' if should_release else 'offered')
        assert (after['issues'][0]['chip_task_id'] is None)==should_release
    # Release+closed-token cleanup is one local write: failure retains BOTH receipts.
    saved();d=json.loads(log.read_text());d['issues'][0]['status']='closed';log.write_text(json.dumps(d));before=log.read_bytes()
    r=invoke('N=1\nset_log() { if [[ \"$1\" == *\'.chip_task_id) = null | if $clear\'* ]]; then return 1; fi; '+shlex.quote(str(skill/'scripts/set-log.sh'))+' \"$LOG\" \"$@\"; }\n',retract_cleanup)
    after=json.loads(log.read_text()); assert r.returncode==1 and after['reg_tid']==reg and after['issues'][0]['chip_task_id']==d['issues'][0]['chip_task_id'] and after['handoff_checkpoint']['state']=='cleanup-pending' and offers()[0]['state']=='retracted',(r.stderr,after,offers())
    r=invoke('N=1\n',retract_cleanup);d=json.loads(log.read_text());assert r.returncode==0 and d['reg_tid'] is None and d['issues'][0]['chip_task_id'] is None,r.stderr
    # A launch-intent failure followed by failed release retains its token.
    saved();r=invoke('export FAULT=retract-fail\n'+launch_fail,launch)
    rollback=json.loads(log.read_text()); token=rollback['issues'][0]['chip_task_id']
    assert r.returncode==1 and rollback['reg_tid']==reg and rollback['handoff_checkpoint']['offer_token']==token and rollback['handoff_checkpoint']['state']=='cleanup-pending',(r.stderr,rollback)
    rollback['issues'][0]['status']='closed';log.write_text(json.dumps(rollback))
    r=invoke('', 'handoff_restore && handoff_release_unstarted "$OFFER_TOKEN"')
    after=json.loads(log.read_text());assert r.returncode==0 and after['reg_tid'] is None and after['handoff_checkpoint'] is None and after['issues'][0]['chip_task_id'] is None,(r.stderr,after)
    # Different callers cannot adopt another attempt merely by using its log.
    for phase in (launch,receipt,fallback,'handoff_release_unstarted'):
        saved();before=log.read_bytes();args=registry_args.read_text()
        r=invoke('HANDOFF_ATTEMPT_ID=unrelated\nTASK_ID=wrong-task\nSPAWN_OUTCOME=not-started',phase)
        assert r.returncode==1 and log.read_bytes()==before and registry_args.read_text()==args,(r.stderr,phase)
    # A full-checkpoint CAS rejects same-attempt stale writes as well.
    saved();r=invoke('', 'handoff_restore\nset_log \' .handoff_checkpoint.offer_token = "newer-token" \'\nhandoff_write \' .handoff_checkpoint.state = "spawn-uncertain" \'')
    assert r.returncode!=0 and json.loads(log.read_text())['handoff_checkpoint']['offer_token']=='newer-token' and json.loads(log.read_text())['handoff_checkpoint']['state']=='reserved',r.stderr
    # Put both callers just before the REAL locked writer, with identical reads.
    def race(bodies,pattern):
        barrier=pathlib.Path(tempfile.mkdtemp(prefix='race-',dir=td));release=barrier/'go'
        attempt=(json.loads(log.read_text()).get('handoff_checkpoint') or {}).get('attempt_id','')
        wrapper='set_log() { if [[ "$1" == *'+shlex.quote(pattern)+'* ]]; then : > '+shlex.quote(str(barrier))+'/"$$"; for wait_tick in {1..500}; do [ ! -f '+shlex.quote(str(release))+' ] || break; sleep .02; done; [ -f '+shlex.quote(str(release))+' ] || return 1; fi; '+shlex.quote(str(skill/'scripts/set-log.sh'))+' "$LOG" "$@"; }\n'
        procs=[subprocess.Popen(['bash','-eu','-c',setup+env_setup+release_block+'\nHANDOFF_ATTEMPT_ID='+shlex.quote(attempt)+'\n'+wrapper+body],text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,cwd=root) for body in bodies]
        deadline=time.monotonic()+10
        while len(list(barrier.iterdir()))<len(procs) and time.monotonic()<deadline: time.sleep(.02)
        ready=len(list(barrier.iterdir()));release.touch()
        outputs=[p.communicate(timeout=15) for p in procs]
        assert ready==len(procs),(ready,outputs)
        return [p.returncode for p in procs],outputs
    cap.write_text(cap_good.replace('"free":1','"free":4'))
    fresh();codes,outputs=race([handoff_stamp,handoff_stamp],'attempt_id:$attempt,state:"reservation-intent"')
    d=json.loads(log.read_text());assert sorted(codes)==[0,1] and len(offers())==1 and d['reg_tid']==offers()[0]['task_id'],(codes,outputs,d,offers())
    assert sum(' --reserve ' in (' '+line+' ') for line in registry_args.read_text().splitlines())==1,registry_args.read_text()
    concurrent_state=log.read_bytes();concurrent_registry=state_file.read_bytes()
    codes,outputs=race([launch,launch],'spawn-uncertain')
    assert sorted(codes)==[0,1] and json.loads(log.read_text())['handoff_checkpoint']['spawn_status']=='unknown' and offers()[0]['state']=='offered',(codes,outputs,log.read_text(),offers())
    # Cleanup and launch contend on the same receipt; at most one can proceed.
    log.write_bytes(concurrent_state);state_file.write_bytes(concurrent_registry)
    cleanup='handoff_release_unstarted'
    # Both phase changes contain this prefix; later cleanup writes cannot reach
    # the barrier until the parent has released its first two arrivals.
    codes,outputs=race([launch,cleanup],'.handoff_checkpoint.state =')
    def assert_launch_cleanup_result(codes,outputs):
        d=json.loads(log.read_text())
        if d.get('handoff_checkpoint') is None:
            assert d.get('reg_tid') is None and d['delivery_mode']=='inline' and offers()[0]['state']=='retracted',(d,offers())
            assert codes in ([1,0],[1,1]),(codes,outputs,d)
            if codes==[1,1]:
                assert 'launch intent failed; no spawn attempted' in outputs[0][1],outputs
                assert 'stale handoff receipt' in outputs[1][1] and 'reservation released but session cleanup could not be persisted' in outputs[1][1],outputs
                assert all(row['chip_task_id'] is None for row in d['issues']),d
        else:
            assert codes==[0,1] and d['handoff_checkpoint']['spawn_status']=='unknown' and offers()[0]['state']=='offered',(codes,outputs,d,offers())
        return d
    d=assert_launch_cleanup_result(codes,outputs)

    # Force all three real write orderings. Public launch failure stays failure
    # even when its rollback completes cleanup before the other final clear.
    def scheduled_launch_cleanup(schedule):
        barrier=pathlib.Path(tempfile.mkdtemp(prefix='scheduled-',dir=td))
        attempt=json.loads(log.read_text())['handoff_checkpoint']['attempt_id']
        expected_replays=json.loads(log.read_text())['handoff_replays']
        stage=r'''stage_wait() {
  local tick
  for tick in {1..500}; do [[ ! -f "$1" ]] || return 0; sleep .02; done
  echo "fixture stage timed out: $1" >&2; return 98
}
set_log() {
  local change="$1" result=0
  if [[ "$ROLE" == launch && "$change" == *'state = "spawn-uncertain"'* ]]; then
    : > "$STAGES/intent-ready"
    stage_wait "$STAGES/cleanup-ready" || return 98
    case "$SCHEDULE" in
      rollback) stage_wait "$STAGES/cleanup-claimed" || return 98 ;;
      cleanup) stage_wait "$STAGES/cleanup-done" || return 98 ;;
    esac
  fi
  if [[ "$ROLE" == cleanup && "$change" == *'.handoff_checkpoint.state = "cleanup-pending"'* ]]; then
    : > "$STAGES/cleanup-ready"
    stage_wait "$STAGES/intent-ready" || return 98
    if [[ "$SCHEDULE" == launch ]]; then stage_wait "$STAGES/intent-committed" || return 98; fi
  fi
  if [[ "$ROLE" == cleanup && "$SCHEDULE" == rollback && "$change" == *'.reg_tid = null | .delivery_mode = "inline"'* ]]; then
    stage_wait "$STAGES/rollback-done" || return 98
  fi
  "$REAL_SET_LOG" "$LOG" "$@" || result=$?
  if [[ $result -eq 0 ]]; then
    if [[ "$ROLE" == launch && "$change" == *'state = "spawn-uncertain"'* ]]; then : > "$STAGES/intent-committed"; fi
    if [[ "$ROLE" == cleanup && "$change" == *'.handoff_checkpoint.state = "cleanup-pending"'* ]]; then : > "$STAGES/cleanup-claimed"; fi
    if [[ "$change" == *'.reg_tid = null | .delivery_mode = "inline"'* ]]; then
      if [[ "$ROLE" == launch ]]; then : > "$STAGES/rollback-done"; else : > "$STAGES/cleanup-done"; fi
    fi
  fi
  return "$result"
}
'''
        procs=[]
        try:
            for role,body in [('launch',launch),('cleanup',cleanup)]:
                prefix=setup+env_setup+release_block+'\nHANDOFF_ATTEMPT_ID='+shlex.quote(attempt)+'\nSTAGES='+shlex.quote(str(barrier))+'\nROLE='+role+'\nSCHEDULE='+schedule+'\nREAL_SET_LOG='+shlex.quote(str(skill/'scripts/set-log.sh'))+'\n'
                procs.append(subprocess.Popen(['bash','-eu','-c',prefix+stage+body],text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,cwd=root))
            outputs=[proc.communicate(timeout=20) for proc in procs]
            codes=[proc.returncode for proc in procs]
            assert all('fixture stage timed out' not in err for out,err in outputs),outputs
            d=assert_launch_cleanup_result(codes,outputs)
            assert d['handoff_replays']==expected_replays,d
            expected_codes={'launch':[0,1],'cleanup':[1,0],'rollback':[1,1]}[schedule]
            assert codes==expected_codes,(schedule,codes,outputs)
            if schedule=='launch':
                assert d['handoff_checkpoint']['state']=='spawn-uncertain' and not (barrier/'rollback-done').exists(),d
                before=log.read_bytes();r=invoke('',launch)
                assert r.returncode==1 and log.read_bytes()==before,r.stderr
            else:
                assert d['issues'][0]['chip_task_id']==(None if schedule=='rollback' else json.loads(concurrent_state)['issues'][0]['chip_task_id']),d
                # A subsequent fresh attempt can reserve once; no receipt or
                # retracted reservation wedges bounded restart.
                before_count=len(offers());r=invoke();after=json.loads(log.read_text())
                assert r.returncode==0 and len(offers())==before_count+1 and after['handoff_checkpoint']['state']=='reserved',(r.stderr,after,offers())
            print('ok workflow: deterministic launch/cleanup '+schedule+' ordering preserves fenced state and bounded recovery')
        finally:
            for proc in procs:
                if proc.poll() is None:proc.kill()
                proc.communicate(timeout=5)
    for schedule in ('launch','cleanup','rollback'):
        log.write_bytes(concurrent_state);state_file.write_bytes(concurrent_registry)
        scheduled_launch_cleanup(schedule)
    # Explicit acceptance still needs one atomic invocation claim; concurrent
    # accepted callers cannot both proceed to the separate skill action.
    seed([dict(row(1,origin='create'),chip_task_id='inline-offer')])
    codes,outputs=race(['USER_ACCEPTED=true\n'+inline_guard]*2,'.inline_checkpoint =')
    d=json.loads(log.read_text());assert sorted(codes)==[0,1] and not d.get('offer_accepted') and d['inline_checkpoint']['issues']==[1],(codes,outputs,d)
    before=log.read_bytes()
    raw_accept=next(b for b in blocks('modules/create/postfile.md') if 'INLINE_RESULT' in b)
    r=run(setup+'INLINE_ATTEMPT_ID=stale-caller\nINLINE_RESULT=success\n'+raw_accept)
    assert r.returncode==1 and log.read_bytes()==before,r.stderr
    cap.write_text(cap_good)
    print('ok workflow: concurrent fresh/launch/cleanup calls, stale callers and failed rollback preserve one durable attempt and every cleanup token')
    # An absent row while reserve is still executing cannot authorize cleanup.
    fresh()
    proc=subprocess.Popen(['bash','-eu','-c',setup+env_setup+release_block+'\nexport FAULT=reserve-hold\n'+handoff_stamp],text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,cwd=root)
    deadline=time.monotonic()+10
    while not reserve_started.exists() and time.monotonic()<deadline: time.sleep(.02)
    assert reserve_started.exists(),'reserve did not reach its external boundary'
    r=invoke('', 'handoff_release_unstarted')
    inflight=json.loads(log.read_text())
    assert r.returncode==1 and inflight['reg_tid'] and inflight['handoff_checkpoint']['state']=='cleanup-pending' and not offers(),(r.stderr,inflight,offers())
    reserve_continue.touch();out,err=proc.communicate(timeout=15)
    after=json.loads(log.read_text())
    assert proc.returncode==1 and len(offers())==1 and offers()[0]['state']=='retracted' and after['reg_tid'] is None and after['handoff_checkpoint'] is None,(out,err,after,offers())
    print('ok workflow: cleanup during an in-flight reserve preserves intent until the committed reservation can be reconciled and released')
    # Receipt ownership and every external registry operation are exact-repo scoped.
    for line in registry_args.read_text().splitlines(): assert line.startswith('--repo owner/repo '),line
    assert json.loads(state_file.read_text())['repos']['foreign/repo']['chip_offers'][0]['state']=='running'
    print('ok workflow: real registry reservation/stamp/spawn/recovery/retract failure matrix preserves ownership and truthful monotonic receipts')
    # Execute the actual filing block with a missing postfile module: no gh write.
    fake=pathlib.Path(td)/'skill'; (fake/'scripts').mkdir(parents=True)
    dispatcher=fake/'scripts/dispatch-module.sh'; dispatcher.write_text((skill/'scripts/dispatch-module.sh').read_text())
    create_block='ISSUE_TIER=Light\nDELIVERS=Safe\nEST_BOUND=60\n'+next(b for b in blocks('modules/create/file.md') if 'FILED=$(' in b)
    r=run('DISPATCHER='+shlex.quote(str(dispatcher))+'\n'+create_block)
    assert r.returncode==3 and 'required module missing' in r.stderr,(r.returncode,r.stderr)
    print('ok workflow: missing postfile dependency exits before the actual create block can call GitHub')
    recovery=next(b for b in blocks('modules/session-state.md') if 'if [ -f "$LOG" ]' in b)
    seed([]); data=json.loads(log.read_text()); data['target_repo']=''; log.write_text(json.dumps(data)); before=log.read_bytes()
    r=run(setup+recovery)
    assert r.returncode==1 and log.read_bytes()==before and 'no target repository' in r.stderr,(r.returncode,r.stderr)
    print('ok workflow: recovery with unknown target repository refuses operation work without mutating state')

    # A user-supplied retarget is validated before the first target_repo write.
    retarget=next(b for b in blocks('modules/session-state.md') if 'FOREIGN=$(jq' in b)
    retarget=retarget.replace('REPO="<owner/repo the user supplied>"','REPO="__TEST_REPO__"')
    seed([]); before=log.read_bytes()
    r=run(setup+retarget.replace('__TEST_REPO__','https://github.com/owner/repo'))
    assert r.returncode==1 and log.read_bytes()==before and 'expected owner/repo' in r.stderr,(r.returncode,r.stderr)
    r=run(setup+retarget.replace('__TEST_REPO__','new-owner/new-repo'))
    assert r.returncode==0 and json.loads(log.read_text())['target_repo']=='new-owner/new-repo',(r.returncode,r.stderr,log.read_text())
    # Insert a handoff claim AFTER the advisory read, before the real write.
    seed([]);data=json.loads(log.read_text());data['target_repo']='old/repo';log.write_text(json.dumps(data))
    intercept='set_log() { '+shlex.quote(str(skill/'scripts/set-log.sh'))+' "$LOG" \' .handoff_checkpoint = {state:"reservation-intent",repository:"old/repo",attempt_id:"other-caller"} | .reg_tid = "other-caller" \' || return $?; '+shlex.quote(str(skill/'scripts/set-log.sh'))+' "$LOG" "$@"; }\n'
    r=run(setup+intercept+retarget.replace('__TEST_REPO__','owner/repo'))
    d=json.loads(log.read_text());assert r.returncode==1 and d['target_repo']=='old/repo' and d['reg_tid']=='other-caller',(r.stderr,d)
    print('ok workflow: retarget validates slug format before mutation and stores a valid owner/repo')

    # Siblings are excluded before the helper's result cap and in fallback results.
    seed([row(11,origin='create',chain={'chain_id':'chain-a','position':1,'total':3}),row(12,origin='create',chain={'chain_id':'chain-a','position':2,'total':3}),row(13,origin='create',chain={'chain_id':'chain-b','position':1,'total':2})])
    home=pathlib.Path(td)/'dedup-home'; helper=home/'.claude/scripts/issue-dedup.sh'; helper.parent.mkdir(parents=True); args_file=pathlib.Path(td)/'dedup-args'
    helper.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$@" > '+shlex.quote(str(args_file))+'\n'); helper.chmod(0o755)
    dedup=blocks('modules/create/dedup.md')[0].replace('KEYWORDS="<significant words from the title and problem statement>"','KEYWORDS="alpha beta"')
    r=run(setup+'HOME='+shlex.quote(str(home))+'\nCHAIN_ID=chain-a\n'+dedup)
    assert r.returncode==0 and args_file.read_text().splitlines()==['alpha beta','--repo','owner/repo','--exclude','11,12'],(r.returncode,r.stderr,args_file.read_text() if args_file.exists() else None)
    fallback=blocks('modules/create/dedup.md')[1]
    r=run('REPO=owner/repo\nKEYWORDS=alpha\nSIBLING_NUMBERS=11,12\nCANDIDATES='+shlex.quote('[{"number":11,"state":"OPEN"},{"number":13,"state":"OPEN"},{"number":14,"state":"CLOSED","closedAt":"2020-01-01T00:00:00Z"}]')+'\ngh() { printf "%s" "$CANDIDATES"; }\n'+fallback)
    assert r.returncode==0 and r.stdout.startswith('DEDUP_CANDIDATES=') and json.loads(r.stdout.split('=',1)[1])==[{'number':13,'state':'OPEN'}],(r.stdout,r.stderr)
    print('ok workflow: chain siblings reach helper exclusion before its cap and are filtered from fallback candidates')

    # The body delimiter is chosen after content exists; even the former marker
    # and shell-looking body lines remain literal file content.
    create_block='ISSUE_TIER=Light\nDELIVERS=Safe\nEST_BOUND=60\n'+next(b for b in blocks('modules/create/file.md') if 'FILED=$(' in b)
    marker='ISSUE_BODY_7f34d1c9'; unique='ISSUE_BODY_generated_42'
    create_block=create_block.replace(marker,unique)
    body='## Background\n'+marker+'\n$(touch '+str(pathlib.Path(td)/'body-executed')+')\n_Captured via /issue-maker._'
    create_block=create_block.replace('## Background\n...\n_Captured via /issue-maker._',body)
    home=pathlib.Path(td)/'file-home'; helper=home/'.claude/skills-worktree/.claude/scripts/issue-file.sh'; helper.parent.mkdir(parents=True)
    captured=pathlib.Path(td)/'captured-body'
    helper.write_text('#!/usr/bin/env bash\nwhile [ "$#" -gt 0 ]; do case "$1" in --body-file) cp "$2" '+shlex.quote(str(captured))+'; shift 2;; *) shift;; esac; done\nprintf \'{"url":"https://github.com/owner/repo/issues/7","number":7,"labels":[]}\'\n'); helper.chmod(0o755)
    dispatcher=pathlib.Path(td)/'dispatcher.sh'; dispatcher.write_text('#!/usr/bin/env bash\nexit 0\n'); dispatcher.chmod(0o755)
    r=run('HOME='+shlex.quote(str(home))+'\nDISPATCHER='+shlex.quote(str(dispatcher))+'\nREPO=owner/repo\nTITLE="Safe title"\nACCEPTED_LABELS=""\n'+create_block)
    assert r.returncode==0 and not (pathlib.Path(td)/'body-executed').exists() and marker in captured.read_text() and '$(touch' in captured.read_text(),(r.returncode,r.stdout,r.stderr,captured.read_text() if captured.exists() else None)
    print('ok workflow: generated quoted heredoc delimiter keeps delimiter-like and shell-looking issue body lines literal')

    # The issue-file phase and postfile phase run as separate invocations. The
    # structured receipt output must carry the remote write across that boundary.
    receipt_line=next(line for line in r.stdout.splitlines() if line.startswith('CREATE_RECEIPT='))
    receipt=json.loads(receipt_line.split('=',1)[1])
    assert receipt=={'repo':'owner/repo','tier':'Light','delivers':'Safe','bound':60,'chain':None,'set_member':False,'number':7,'url':'https://github.com/owner/repo/issues/7','title':'Safe title','labels':[]},receipt
    seed([])
    record=next(b for b in blocks('modules/create/postfile.md') if '.issues +=' in b)
    restore='CREATE_RECEIPT='+shlex.quote(json.dumps(receipt))+'\n'
    restore+='ISSUE_NUMBER=$(printf %s "$CREATE_RECEIPT" | jq -er .number)\n'
    restore+='ISSUE_URL=$(printf %s "$CREATE_RECEIPT" | jq -er .url)\n'
    restore+='TITLE=$(printf %s "$CREATE_RECEIPT" | jq -er .title)\n'
    restore+='ACCEPTED_LABELS=$(printf %s "$CREATE_RECEIPT" | jq -r \' .labels[]? \')\n'
    restore+='CHAIN_JSON=null\nIS_INCREMENT=false\nISSUE_TIER=Light\nDELIVERS="Safe issue receipt"\nEST_BOUND=60\n'
    recorded=run(setup+restore+record)
    rows=json.loads(log.read_text())['issues']
    assert recorded.returncode==0 and len(rows)==1 and rows[0]['number']==7 and rows[0]['url']==receipt['url'],(recorded.returncode,recorded.stderr,rows)
    print('ok workflow: create receipt survives a separate postfile invocation and records the confirmed issue')

    # Uncertain create reconciliation compares the body byte-for-byte from its
    # file and fails closed for same-second exact duplicates from another session.
    create_block='ISSUE_TIER=Light\nDELIVERS=Safe\nEST_BOUND=60\n'+next(b for b in blocks('modules/create/file.md') if 'FILED=$(' in b)
    body='## Background\nbody\n_Captured via /issue-maker._\n'
    create_block=create_block.replace('## Background\n...\n_Captured via /issue-maker._',body)
    home=pathlib.Path(td)/'recover-home'; helper=home/'.claude/skills-worktree/.claude/scripts/issue-file.sh'; helper.parent.mkdir(parents=True)
    helper.write_text('#!/usr/bin/env bash\nexit 4\n'); helper.chmod(0o755)
    dispatcher=pathlib.Path(td)/'dispatcher.sh'; dispatcher.write_text('#!/usr/bin/env bash\nexit 0\n'); dispatcher.chmod(0o755)
    candidate={'number':8,'url':'https://github.com/owner/repo/issues/8','title':'Safe title','body':body+'\n','createdAt':'2026-10-30T12:00:01Z','labels':[]}
    def recovery_env(candidate):
        payload=json.dumps([candidate])
        return 'HOME='+shlex.quote(str(home))+'\nDISPATCHER='+shlex.quote(str(dispatcher))+'\nREPO=owner/repo\nTITLE="Safe title"\nACCEPTED_LABELS=""\ndate() { printf "2026-10-30T12:00:00Z"; }\ngh() { printf %s '+shlex.quote(payload)+'; }\n'
    env=recovery_env(candidate)
    r=run(env+create_block)
    assert r.returncode==0 and 'FILE_RC=0' in r.stdout and json.loads(next(x for x in r.stdout.splitlines() if x.startswith('CREATE_RECEIPT=')).split('=',1)[1])['number']==8,(r.returncode,r.stdout,r.stderr)
    # Same-second candidate is ambiguous and therefore cannot be claimed.
    candidate['createdAt']='2026-10-30T12:00:00Z'
    env=recovery_env(candidate)
    r=run(env+create_block)
    assert r.returncode==0 and 'FILE_RC=6' in r.stdout and 'exact matches' in r.stderr,(r.returncode,r.stdout,r.stderr)
    # A body with a missing trailing newline is not normalized into a match.
    candidate['body']=body.rstrip('\n'); candidate['createdAt']='2026-10-30T12:00:01Z'
    env=recovery_env(candidate)
    r=run(env+create_block)
    assert r.returncode==0 and 'FILE_RC=6' in r.stdout,(r.returncode,r.stdout,r.stderr)
    print('ok workflow: uncertain create recovery preserves body newlines and rejects same-second ownership ambiguity')

    # Execute fresh-read/write/verify and comment flows with separate external
    # stub processes. Disk counters survive Bash command-substitution processes.
    update_apply=next(b for b in blocks('modules/update.md') if 'UPDATE_KIND' in b)
    update_record=next(b for b in blocks('modules/update.md') if 'UPDATE_RECEIPT:?' in b)
    fake_bin=pathlib.Path(td)/'update-bin';fake_bin.mkdir();gh=fake_bin/'gh'
    scenario=pathlib.Path(td)/'update-scenario.json';actions=pathlib.Path(td)/'update-actions.json'
    gh.write_text('#!/usr/bin/env python3\nimport json,pathlib,sys\np=pathlib.Path('+repr(str(scenario))+');s=json.loads(p.read_text());a=pathlib.Path('+repr(str(actions))+');old=json.loads(a.read_text()) if a.exists() else [];old.append(sys.argv[1:]);a.write_text(json.dumps(old))\nif sys.argv[2]=="view":\n v=s["views"].pop(0);p.write_text(json.dumps(s));print(json.dumps(v));sys.exit(0)\nsys.exit(s.get("write_rc",0))\n');gh.chmod(0o755)
    snap=dict(title='Old title',body='old body\n')
    final=dict(title='Proposed title',body='confirmed body',url='https://github.com/owner/repo/issues/42',state='CLOSED')
    update_env='export PATH='+shlex.quote(str(fake_bin))+':"$PATH"\nN=42\nREPO=owner/repo\nUPDATE_CONFIRMED=true\nUPDATE_SNAPSHOT='+shlex.quote(json.dumps(snap))+'\nNEW_TITLE="Proposed title"\nNEW_BODY="confirmed body"\n'
    for freshness,write_rc,expected in [(snap,4,0),(dict(snap,body='concurrent body'),0,1),(dict(snap,title='Concurrent title'),0,1)]:
        scenario.write_text(json.dumps(dict(views=[freshness,final],write_rc=write_rc)));actions.write_text('[]')
        r=run(update_env+update_apply)
        assert r.returncode==expected,(r.stdout,r.stderr)
        recorded_actions=json.loads(actions.read_text())
        assert sum(x[1]=='edit' for x in recorded_actions)==(1 if expected==0 else 0),recorded_actions
        if expected==0:
            update_receipt=json.loads(next(x.split('=',1)[1] for x in r.stdout.splitlines() if x.startswith('UPDATE_RECEIPT=')))
            seed([row(42,origin='create')]);r=run(setup+'N=42\nUPDATE_RECEIPT='+shlex.quote(json.dumps(update_receipt))+'\n'+update_record)
            assert r.returncode==0 and json.loads(log.read_text())['issues'][0]['status']=='closed',r.stderr
    # Comment success refetches fresh state; failed response writes no receipt.
    for write_rc in (0,4):
        scenario.write_text(json.dumps(dict(views=[final],write_rc=write_rc)));actions.write_text('[]')
        r=run(update_env+'UPDATE_KIND=comment\nCOMMENT=context\n'+update_apply)
        assert r.returncode==(0 if write_rc==0 else 1),(r.stdout,r.stderr)
        assert ('UPDATE_RECEIPT=' in r.stdout)==(write_rc==0)
        if write_rc==0:assert json.loads(r.stdout.split('UPDATE_RECEIPT=',1)[1])['status']=='closed'
    print('ok workflow: actual prewrite freshness check blocks stale writes, uncertain writes verify once, and comments emit fresh cross-process metadata receipts')

    # A chain identity exists before dedup; recovery restores it without minting.
    seed([])
    init=blocks('modules/create/increment-draft.md')[0]
    r=run('set +e\nTOTAL=2\nREPO=owner/repo\nset_log() { return 1; }\n'+init+'\nprintf AFTER')
    assert r.returncode==1 and 'AFTER' not in r.stdout and 'could not persist the active chain' in r.stderr,(r.returncode,r.stdout,r.stderr)
    print('ok workflow: failed active-chain receipt stops before dedup/file')
    r=run(setup+'TOTAL=2\n'+init+'\nprintf \'%s\' "$CHAIN_ID"'); assert r.returncode==0,r.stderr
    chain_id=r.stdout; assert json.loads(log.read_text())['active_chain']['chain_id']==chain_id
    r=run(setup+recovery+'\nprintf \'RESTORED=%s|%s|%s\' "$CHAIN_ID" "$TOTAL" "$POSITION"')
    assert r.returncode==0 and 'RESTORED='+chain_id+'|2|1' in r.stdout,(r.stdout,r.stderr)
    chain_init=next(b for b in blocks('modules/create/postfile.md') if 'CHAIN_JSON=null' in b)
    r=run(setup+'IS_INCREMENT=true\nCHAIN_ID='+shlex.quote(chain_id)+'\nPOSITION=1\nTOTAL=2\n'+chain_init+'\nprintf \'%s\' "$CHAIN_JSON"')
    assert r.returncode==0 and json.loads(r.stdout)=={'chain_id':chain_id,'position':1,'total':2},(r.stdout,r.stderr)
    r=run(setup+'IS_INCREMENT=false\nCHAIN_JSON=stale\n'+chain_init+'\nprintf \'%s\' "$CHAIN_JSON"')
    assert r.returncode==0 and r.stdout=='null',(r.stdout,r.stderr)
    record=next(b for b in blocks('modules/create/postfile.md') if '.issues +=' in b)
    for position in [1,2]:
        params='IS_INCREMENT=true\nCHAIN_ID='+shlex.quote(chain_id)+'\nPOSITION='+str(position)+'\nTOTAL=2\nISSUE_NUMBER='+str(position)+'\nTITLE=Increment\nISSUE_URL=https://github.com/owner/repo/issues/'+str(position)+'\nACCEPTED_LABELS=""\nISSUE_TIER=Light\nDELIVERS=Slice\nEST_BOUND=60\n'
        rcpt=dict(repo='owner/repo',number=position,title='Increment',url='https://github.com/owner/repo/issues/'+str(position),labels=[],tier='Light',delivers='Slice',bound=60,chain=dict(chain_id=chain_id,position=position,total=2))
        r=run(setup+params+'CREATE_RECEIPT='+shlex.quote(json.dumps(rcpt))+'\n'+record); assert r.returncode==0,r.stderr
        data=json.loads(log.read_text())
        assert data['issues'][-1]['chain']=={'chain_id':chain_id,'position':position,'total':2}
        assert (data['active_chain'] is None)==(position==2)
    print('ok workflow: chain identity precedes dedup, survives phase recovery, and record initialization clears stale standalone metadata')
    # New standalone intent never erases an active chain before confirmed recording.
    seed([]);old_chain=dict(chain_id='older-chain',total=3,repository='owner/repo');d=json.loads(log.read_text());d['active_chain']=old_chain;log.write_text(json.dumps(d))
    new_ask=next(b for b in blocks('modules/create/reflect-and-draft.md') if '.create_intent =' in b)
    r=run(setup+new_ask);assert r.returncode==0 and json.loads(log.read_text())['active_chain']==old_chain
    r=run(setup+recovery+'\nprintf "INCREMENT=%s" "$IS_INCREMENT"');assert 'INCREMENT=false' in r.stdout,r.stdout
    standalone=dict(repo='owner/repo',number=91,title='Standalone',url='https://github.com/owner/repo/issues/91',labels=[],tier='Light',delivers='Fresh ask',bound=60,chain=None)
    before=log.read_bytes()
    for rc in (3,5,6):
        r=run(setup+'FILE_RC='+str(rc)+'\n[ "$FILE_RC" -eq 0 ] || exit "$FILE_RC"\n'+record)
        assert r.returncode==rc and log.read_bytes()==before
    r=run(setup+'CREATE_RECEIPT='+shlex.quote(json.dumps(standalone))+'\nset_log() { return 1; }\n'+record);assert r.returncode==1 and log.read_bytes()==before
    r=run(setup+'CREATE_RECEIPT='+shlex.quote(json.dumps(standalone))+'\n'+record);d=json.loads(log.read_text());assert r.returncode==0 and d['active_chain'] is None and d['create_intent'] is None and len(d['issues'])==1,(r.stderr,d)
    r=run(setup+'CREATE_RECEIPT='+shlex.quote(json.dumps(standalone))+'\n'+record);assert r.returncode==0 and len(json.loads(log.read_text())['issues'])==1
    print('ok workflow: new standalone/resume selection and failed/uncertain/local-failed creates preserve the prior plan; confirmed recording clears it once')
    labels=blocks('modules/create/file.md')[0]
    gh_labels='gh() { if [[ " $* " == *" --limit 1000 "* ]]; then printf \'first\nlabel-after-30\n\'; else printf \'first\n\'; fi; }\n'
    r=run(setup+gh_labels+labels+'\nprintf \'%s\' "$REPO_LABELS"')
    assert r.returncode==0 and 'label-after-30' in r.stdout,(r.stdout,r.stderr)
    print('ok workflow: label prefetch includes names beyond gh default first page with the shared helper bound')
    assert 'FILED=$(' not in source('modules/create/reflect-and-draft.md')
    assert 'Finalize sizing only after the estimate exists' in source('modules/create/reflect-and-draft.md')
    # Guard the executable remote write's phase placement rather than a copied implementation.
    assert 'issue-maker-create' in source('modules/create/file.md')
    print('ok workflow: reflection contains no create invocation; estimate precedes final sizing and file phase owns the write')
    # Coherence pass (#2544): an explicit set, stamped members, a quiet skip
    # for small batches, and one recorded run that recovery never repeats.
    open_set=next(b for b in blocks('modules/batch.md') if 'SOURCE_ASK' in b)
    gate=next(b for b in blocks('modules/create/postfile.md') if 'COHERENCE=run' in b)
    begin=next(b for b in blocks('modules/create/coherence.md') if 'COHERENCE=done' in b)
    fix=next(b for b in blocks('modules/create/coherence.md') if '.active_set.applied_fixes = ' in b)
    finish=next(b for b in blocks('modules/create/coherence.md') if 'REPORT_LINES:?' in b)
    record=next(b for b in blocks('modules/create/postfile.md') if '.issues +=' in b)
    def file_member(n,chain=None,member=True,ok=True):
        rcpt=dict(repo='owner/repo',number=n,title=f'Issue {n}',url=f'https://github.com/owner/repo/issues/{n}',labels=[],tier='Light',delivers='Slice',bound=60,chain=chain,set_member=member)
        r=run(setup+'CREATE_RECEIPT='+shlex.quote(json.dumps(rcpt))+'\n'+record); assert (r.returncode==0)==ok,(r.returncode,r.stderr)
    def state(): return json.loads(log.read_text())
    seed([]); file_member(1,member=False); file_member(2,ok=False)
    r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and state()['issues'][0]['set_id'] is None and 'coherence_runs' not in state(),(r.stdout,r.stderr)
    print('ok workflow: a single issue opens no set, a member receipt with no open set is refused, and the coherence gate prints nothing')
    log.write_text('{not json'); before=log.read_bytes()
    r=run(setup+gate); assert r.returncode!=0 and 'COHERENCE=run' not in r.stdout and log.read_bytes()==before,(r.returncode,r.stdout)
    print('ok workflow: an unreadable log stops the coherence gate instead of skipping the pass')
    seed([]); r=run(setup+'SOURCE_ASK="a and b"\nSET_EXPECTED=2\n'+open_set); assert r.returncode==0 and state()['active_set']['expected']==2,r.stderr
    sid=state()['active_set']['set_id']
    before=log.read_bytes()
    r=run(setup+'SOURCE_ASK="a different filing"\nSET_EXPECTED=2\n'+open_set); assert r.returncode!=0 and log.read_bytes()==before,(r.returncode,r.stderr)
    r=run(setup+'SOURCE_ASK="later ask"\nIS_CHAIN_SET=true\nSET_CONTINUE=true\nTOTAL=9\n'+open_set); assert r.returncode==0 and state()['active_set']['set_id']==sid and state()['active_set']['source']['ask']=='a and b' and state()['active_set']['has_chain'] is True and state()['active_set']['expected']==2,r.stderr
    d=state(); d['active_set']['has_chain']=False; log.write_text(json.dumps(d))
    file_member(1)
    before=log.read_bytes()
    r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and log.read_bytes()==before and state()['active_set']['set_id']==sid,(r.stdout,r.stderr)
    file_member(2)
    r=run(setup+gate); d=state()
    assert r.returncode==0 and r.stdout=='' and d['active_set'] is None and d['coherence_runs'][0]['status']=='skipped' and [x['set_id'] for x in d['issues']]==[sid,sid],(r.stdout,r.stderr,d)
    d['active_set']=dict(set_id='x',repository='other/repo',has_chain=False,source=dict(ask='q',ref=None));log.write_text(json.dumps(d));before=log.read_bytes()
    r=run(setup+'SOURCE_ASK=q\nSET_EXPECTED=1\n'+open_set); assert r.returncode!=0 and log.read_bytes()==before
    seed([]); run(setup+'SOURCE_ASK="abandoned"\nSET_EXPECTED=1\n'+open_set); old=state()['active_set']['set_id']; file_member(1)
    r=run(setup+'SOURCE_ASK="next filing"\nSET_EXPECTED=1\n'+open_set); assert r.returncode!=0,r.stderr
    d=state(); d['issues'][0]['status']='closed'; log.write_text(json.dumps(d))
    r=run(setup+'SOURCE_ASK="next filing"\nSET_EXPECTED=1\n'+open_set); d=state()
    assert r.returncode==0 and d['active_set']['set_id']!=old and d['active_set']['expected']==1 and d['active_set']['source']['ask']=='next filing' and d['coherence_runs'][-1]['set_id']==old and d['coherence_runs'][-1]['status']=='abandoned',(r.stderr,d)
    print('ok workflow: a two-issue batch closes its set silently; an open set is reused only to continue its own filing, a foreign one is refused, and a set whose members were all retracted is closed as abandoned')
    seed([]); run(setup+'SOURCE_ASK="three things"\nSET_EXPECTED=3\n'+open_set); sid=state()['active_set']['set_id']
    for n in (1,2): file_member(n)
    file_member(9,member=False); assert state()['issues'][-1]['set_id'] is None
    r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and state()['active_set']['set_id']==sid and 'coherence_runs' not in state(),(r.stdout,r.stderr)
    file_member(3)
    r=run(setup+gate); assert r.returncode==0 and r.stdout.strip()=='COHERENCE=run SET_ID='+sid,(r.stdout,r.stderr)
    r=run(setup+'SET_ID='+sid+'\n'+begin); assert r.returncode==0 and state()['active_set']['review']['status']=='pending',r.stderr
    assert [m['number'] for m in json.loads(r.stdout.strip().splitlines()[-1])['members']]==[1,2,3],r.stdout
    for f in ('depends','depends','marker'): r=run(setup+'SET_ID='+sid+'\nN=2\nFIX='+f+'\n'+fix); assert r.returncode==0,r.stderr
    assert state()['active_set']['applied_fixes']==[dict(number=2,fix='depends'),dict(number=2,fix='marker')]
    r=run(setup+'SET_ID='+sid+'\nN=2\nFIX=other\n'+fix); assert r.returncode!=0
    r=run(setup+'SET_ID='+sid+'\nREPORT_LINES="Fixed #2: Depends on #1\nGap: export lands nowhere"\n'+finish); d=state()
    assert r.returncode==0 and d['active_set'] is None and d['coherence_runs'][-1]['status']=='done' and d['coherence_runs'][-1]['report']==['Fixed #2: Depends on #1','Gap: export lands nowhere'] and d['coherence_runs'][-1]['applied_fixes']==[dict(number=2,fix='depends'),dict(number=2,fix='marker')],(r.stderr,d)
    before=log.read_bytes()
    r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and log.read_bytes()==before
    r=run(setup+'SET_ID='+sid+'\n'+begin); assert r.returncode==0 and 'COHERENCE=done' in r.stdout and 'Gap: export lands nowhere' in r.stdout and log.read_bytes()==before,(r.stdout,r.stderr)
    print('ok workflow: a three-issue batch runs the pass once, keeps a standalone issue out of its set and its gate from closing it early, and records each fix by issue and kind; recovery reprints the stored report and never reruns it')
    seed([]); run(setup+'SOURCE_ASK="one chain"\nIS_CHAIN_SET=true\nTOTAL=2\n'+open_set); sid=state()['active_set']['set_id']
    assert state()['active_set']['expected']==2
    for n in (1,2): file_member(n,dict(chain_id='c',position=n,total=2))
    r=run(setup+gate); assert r.returncode==0 and r.stdout.strip()=='COHERENCE=run SET_ID='+sid,(r.stdout,r.stderr)
    r=run(setup+'SOURCE_ASK="one chain"\nSET_CONTINUE=true\nSOURCE_REF="#9 § PRD"\n'+open_set); assert r.returncode==0 and state()['active_set']['source']['ref']=='#9 § PRD' and state()['active_set']['expected']==2,r.stderr
    print('ok workflow: any chain qualifies for the pass and a document reference replaces the ask as source')
    # Issue #2585: the gate waits until filed members equal the recorded count.
    expect=next(b for b in blocks('modules/batch.md') if 'SET_EXPECTED_DELTA' in b)
    assert '.issues' not in expect and 'length' not in expect
    assert source('modules/retract.md').count('SET_EXPECTED_DELTA=-1')==1
    close=next(b for b in blocks('modules/retract.md') if 'gh issue close' in b)
    assert close.index('PRIOR_STATUS') < close.index('set_log')
    owed=next(b for b in blocks('modules/retract.md') if 'EXPECTED_DELTA_OWED' in b)
    r=run(setup+'PRIOR_STATUS=open\n'+owed); assert r.returncode==0 and 'EXPECTED_DELTA=apply' in r.stdout,(r.stdout,r.stderr)
    r=run(setup+'PRIOR_STATUS=closed\nEXPECTED_DELTA_OWED=1\n'+owed); assert r.returncode==0 and 'EXPECTED_DELTA=apply' in r.stdout,(r.stdout,r.stderr)
    r=run(setup+'PRIOR_STATUS=closed\n'+owed); assert r.returncode==0 and r.stdout.strip()=='EXPECTED_DELTA=skip',r.stdout
    assert '.active_set.expected =' not in source('modules/retract.md')
    assert '.active_set.expected =' not in source('modules/create/postfile.md')
    seed([]); before=log.read_bytes()
    r=run(setup+'SOURCE_ASK="four chain"\nIS_CHAIN_SET=true\n'+open_set); assert r.returncode!=0 and log.read_bytes()==before,(r.returncode,r.stderr)
    r=run(setup+'SOURCE_ASK="plain batch"\n'+open_set); assert r.returncode!=0 and log.read_bytes()==before,(r.returncode,r.stderr)
    run(setup+'SOURCE_ASK="four chain"\nIS_CHAIN_SET=true\nTOTAL=4\n'+open_set)
    assert state()['active_set']['expected']==4 and state()['active_set']['has_chain'] is True
    sid=state()['active_set']['set_id']
    file_member(1,dict(chain_id='c4',position=1,total=4))
    before=log.read_bytes()
    r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and log.read_bytes()==before and state()['active_set']['set_id']==sid,(r.stdout,r.stderr)
    for n in (2,3):
        file_member(n,dict(chain_id='c4',position=n,total=4))
        before=log.read_bytes()
        r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and log.read_bytes()==before,(n,r.stdout,r.stderr)
    file_member(4,dict(chain_id='c4',position=4,total=4))
    r=run(setup+gate); assert r.returncode==0 and r.stdout.strip()=='COHERENCE=run SET_ID='+sid,(r.stdout,r.stderr)
    print('ok workflow: gate after member 1 of a 4-chain does nothing; gate after the last member prints COHERENCE=run')
    seed([]); run(setup+'SOURCE_ASK="three batch"\nSET_EXPECTED=3\n'+open_set)
    sid=state()['active_set']['set_id']; assert state()['active_set']['expected']==3 and state()['active_set']['has_chain'] is False
    file_member(1); file_member(2)
    before=log.read_bytes()
    r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and log.read_bytes()==before and state()['active_set']['set_id']==sid,(r.stdout,r.stderr)
    file_member(3)
    r=run(setup+gate); assert r.returncode==0 and r.stdout.strip()=='COHERENCE=run SET_ID='+sid,(r.stdout,r.stderr)
    print('ok workflow: gate after member 2 of a 3-batch does nothing; gate after the last member prints COHERENCE=run')
    seed([]); run(setup+'SOURCE_ASK="batch around a chain"\nSET_EXPECTED=4\n'+open_set)
    sid=state()['active_set']['set_id']
    r=run(setup+'SOURCE_ASK="batch around a chain"\nIS_CHAIN_SET=true\nSET_CONTINUE=true\nTOTAL=2\nCHAIN_ROLE=parent\n'+open_set)
    assert r.returncode==0 and state()['active_set']['set_id']==sid and state()['active_set']['expected']==4 and state()['active_set']['has_chain'] is True,r.stderr
    file_member(1,dict(chain_id='nest',position=1,total=2))
    file_member(2,dict(chain_id='nest',position=2,total=2))
    before=log.read_bytes()
    r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and log.read_bytes()==before,(r.stdout,r.stderr)
    file_member(3)
    before=log.read_bytes()
    r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and log.read_bytes()==before,(r.stdout,r.stderr)
    file_member(4)
    r=run(setup+gate); assert r.returncode==0 and r.stdout.strip()=='COHERENCE=run SET_ID='+sid,(r.stdout,r.stderr)
    print('ok workflow: a chain nested in a batch runs the pass once, after the batch last member')
    seed([]); run(setup+'SOURCE_ASK="parent chain"\nIS_CHAIN_SET=true\nTOTAL=4\nCHAIN_ROLE=parent\n'+open_set)
    assert state()['active_set']['expected']==5 and state()['active_set']['has_chain'] is True
    sid=state()['active_set']['set_id']
    for n in range(1,5):
        file_member(n)
        r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and state()['active_set']['set_id']==sid,(n,r.stdout,r.stderr)
    file_member(5)
    r=run(setup+gate); assert r.returncode==0 and r.stdout.strip()=='COHERENCE=run SET_ID='+sid,(r.stdout,r.stderr)
    print('ok workflow: a tracking parent chain records the parent plus its children')
    seed([])
    legacy=dict(set_id='legacy-chain',repository='owner/repo',has_chain=True,source=dict(ask='old',ref=None),review=None,applied_fixes=[])
    log.write_text(json.dumps(dict(issues=[row(1,origin='create',set_id='legacy-chain',chain=dict(chain_id='c',position=1,total=4))],target_repo='owner/repo',active_set=legacy)))
    r=run(setup+gate); assert r.returncode==0 and r.stdout.strip()=='COHERENCE=run SET_ID=legacy-chain',(r.stdout,r.stderr)
    legacy=dict(set_id='legacy-batch',repository='owner/repo',has_chain=False,source=dict(ask='old',ref=None),review=None,applied_fixes=[])
    log.write_text(json.dumps(dict(issues=[row(1,origin='create',set_id='legacy-batch'),row(2,origin='create',set_id='legacy-batch')],target_repo='owner/repo',active_set=legacy)))
    r=run(setup+gate); d=state()
    assert r.returncode==0 and r.stdout=='' and d['active_set'] is None and d['coherence_runs'][0]['status']=='skipped',(r.stdout,r.stderr,d)
    print('ok workflow: a legacy open set with no expected count behaves as before')
    seed([]); run(setup+'SOURCE_ASK="grows"\nSET_EXPECTED=3\n'+open_set); sid=state()['active_set']['set_id']
    file_member(1); file_member(2)
    r=run(setup+'SET_EXPECTED=4\n'+expect); assert r.returncode==0 and state()['active_set']['expected']==4,r.stderr
    file_member(3)
    before=log.read_bytes(); r=run(setup+gate); assert r.returncode==0 and r.stdout=='' and log.read_bytes()==before,(r.stdout,r.stderr)
    d=state(); d['issues'][0]['status']='closed'; log.write_text(json.dumps(d))
    r=run(setup+'SET_EXPECTED_DELTA=-1\n'+expect); assert r.returncode==0 and state()['active_set']['expected']==3 and state()['active_set'] is not None,r.stderr
    file_member(4)
    r=run(setup+gate); assert r.returncode==0 and r.stdout.strip()=='COHERENCE=run SET_ID='+sid,(r.stdout,r.stderr)
    seed([]); run(setup+'SOURCE_ASK="one left"\nSET_EXPECTED=1\n'+open_set)
    file_member(1); d=state(); d['issues'][0]['status']='closed'; log.write_text(json.dumps(d)); before=log.read_bytes()
    r=run(setup+'SET_EXPECTED_DELTA=-1\n'+expect); assert r.returncode!=0 and log.read_bytes()==before,(r.returncode,r.stderr)
    r=run(setup+'SOURCE_ASK="next"\nSET_EXPECTED=1\n'+open_set); d=state()
    assert r.returncode==0 and d['coherence_runs'][-1]['status']=='abandoned' and d['active_set']['expected']==1,(r.stderr,d)
    del d['active_set']['expected']; log.write_text(json.dumps(d)); before=log.read_bytes()
    r=run(setup+'SET_EXPECTED=9\n'+expect); assert r.returncode==0 and log.read_bytes()==before and 'expected' not in state()['active_set'],(r.stderr,state())
    r=run(setup+'SET_EXPECTED_DELTA=-1\n'+expect); assert r.returncode==0 and log.read_bytes()==before and 'expected' not in state()['active_set'],(r.stderr,state())
    print('ok workflow: a retraction lowers the expected count through the helper, a size change uses that same helper, and a legacy set is left unchanged')
    # Epic offer (#2547): driven only by the session-filed tracking parent's
    # recorded scope; recovery, stale parents and wrong rows never misfire.
    epic_gate=next(b for b in blocks('modules/create/postfile.md') if 'EPIC_GATE=' in b)
    scope_rec=next(b for b in blocks('modules/create/doc-gate.md') if 'PLANNED_CHILDREN' in b)
    epic_rec=next(b for b in blocks('modules/create/epic-offer.md') if '.epic_offer = {parent:' in b)
    epic_ans=next(b for b in blocks('modules/create/epic-offer.md') if 'EPIC_ANSWER' in b)
    epic_bound=next(b for b in blocks('modules/create/epic-offer.md') if 'EPIC_BOUND=""' in b)
    stamp=next(b for b in blocks('modules/create/postfile.md') if 'OFFER_TOKEN="offer-' in b)
    inline_guard=next(b for b in blocks('modules/create/postfile.md') if 'INLINE_REQUEST=' in b)
    def parent(n=10,planned=9,cut=4,cid='e',**kw):
        r=row(n,origin='create',chain=dict(chain_id=cid,position=0,total=5,role='parent'),**kw)
        if planned is not None: r['epic_scope']=dict(planned=planned,not_yet_cut=cut)
        return r
    def kids(cid='e',start=None,count=5,parent_n=10):
        if start is None: start=parent_n+1
        return [row(start+i,origin='create',chain=dict(chain_id=cid,position=i+1,total=count)) for i in range(count)]
    def gate_out(): r=run(setup+epic_gate); assert r.returncode==0,r.stderr; return r.stdout.strip()
    seed([parent()]+kids()); assert gate_out()=='EPIC_OFFER=10'
    seed([parent(planned=4,cut=1)]+kids(count=3)); assert gate_out()=='EPIC_OFFER=10'
    print('ok workflow: a session-filed parent planning nine children, or leaving scope uncut, gets the epic offer')
    seed(kids('c',1,4)); assert gate_out()==''
    seed([parent(planned=5,cut=0)]+kids()); assert gate_out()==''
    seed([parent(planned=None)]+kids()); assert gate_out()==''
    seed([dict(row(10,origin='create',labels=['epic']),title='Epic: rebuild everything')]+kids()); assert gate_out()==''
    seed([parent()]); assert gate_out()==''
    for bad in (dict(parent(),url='https://github.com/other/repo/issues/10'),dict(parent(),origin='update'),dict(parent(),status='closed')):
        seed([bad]+kids()); assert gate_out()=='',bad
    log.write_text('{not json'); r=run(setup+epic_gate); assert r.returncode!=0 and 'EPIC_OFFER' not in r.stdout
    print('ok workflow: a four-increment chain, five planned with nothing uncut, an unscoped or epic-titled row, a childless parent, and foreign/update-only/closed parents get the ordinary offer')
    seed([parent(planned=None)]+kids()); before=log.read_bytes()
    for env in ('PARENT_N=11\nPLANNED_CHILDREN=9\nNOT_YET_CUT=4\n','PARENT_N=10\nPLANNED_CHILDREN=nine\nNOT_YET_CUT=4\n','PARENT_N=10\nPLANNED_CHILDREN=9\nNOT_YET_CUT=4\nset_log() { return 1; }\n'):
        r=run(setup+env+scope_rec); assert r.returncode!=0 and log.read_bytes()==before,(env,r.stderr)
    r=run(setup+'PARENT_N=10\nPLANNED_CHILDREN=9\nNOT_YET_CUT=4\n'+scope_rec); assert r.returncode==0 and state()['issues'][0]['epic_scope']=={'planned':9,'not_yet_cut':4},r.stderr
    assert gate_out()=='EPIC_OFFER=10'
    print('ok workflow: the document gate records planned scope only on its own parent row, and a failed write changes nothing')
    # Offer record, recovery and stale-parent cleanup.
    r=run(setup+stamp); assert r.returncode==0,r.stderr
    tok=state()['issues'][1]['chip_task_id']; assert tok and state()['issues'][0]['chip_task_id'] is None
    before=log.read_bytes()
    r=run(setup+'EPIC_PARENT=11\nOFFER_TOKEN='+tok+'\nEPIC_BOUND=none\n'+epic_rec); assert r.returncode!=0 and log.read_bytes()==before
    r=run(setup+'EPIC_PARENT=10\nOFFER_TOKEN='+tok+'\nEPIC_BOUND=none\n'+epic_rec); assert r.returncode==0 and state()['epic_offer']['state']=='offered' and state()['epic_offer']['bound_epic'] is None,r.stderr
    before=log.read_bytes(); r=run(setup+'EPIC_PARENT=10\nOFFER_TOKEN='+tok+'\nEPIC_BOUND=none\n'+epic_rec); assert r.returncode!=0 and log.read_bytes()==before
    assert gate_out()=='EPIC_OFFER_STATE=offered PARENT=10'
    recovery=next(b for b in blocks('modules/session-state.md') if 'if [ -f "$LOG" ]' in b)
    r=run(setup+recovery); assert r.returncode==0 and 'Epic offer for #10 — offered' in r.stdout,r.stdout
    d=state(); d['issues'][0]['status']='closed'; log.write_text(json.dumps(d))
    assert gate_out()=='' and state()['epic_offer'] is None
    print('ok workflow: the offer receipt is recorded once for the qualifying parent, survives recovery, and is dropped when the parent is retracted before an answer')
    decline=next(b for b in blocks('modules/create/postfile.md') if '(.issues[] | mine | .chip_task_id) = null' in b and 'OFFER_TOKEN' not in b and 'INLINE' not in b)
    seed([parent()]+kids()+[dict(row(40,origin='create'),url='https://github.com/other/repo/issues/40',chip_task_id='offer-other')]); assert run(setup+stamp).returncode==0
    r=run(setup+decline); d=state(); assert r.returncode==0 and all(x['chip_task_id'] is None for x in d['issues'][:-1]) and d['issues'][-1]['chip_task_id']=='offer-other',(r.stderr,d)
    print('ok workflow: before a re-offer, the decline block clears only this session\'s stamps from a failed attempt; another repo\'s token stays counted')
    def offered(bound='none'):
        seed([parent()]+kids()); assert run(setup+stamp).returncode==0
        t=state()['issues'][1]['chip_task_id']; r=run(setup+'EPIC_PARENT=10\nOFFER_TOKEN='+t+'\nEPIC_BOUND='+bound+'\n'+epic_rec); assert r.returncode==0,r.stderr
    offered(); before=log.read_bytes()
    for env in ('EPIC_PARENT=10\n','EPIC_PARENT=11\nEPIC_ANSWER=thread\n','EPIC_PARENT=10\nEPIC_ANSWER=maybe\n','EPIC_PARENT=10\nEPIC_ANSWER=thread\nset_log() { return 1; }\n'):
        r=run(setup+env+epic_ans); assert r.returncode!=0 and log.read_bytes()==before,(env,r.stderr)
    offered('7'); assert state()['epic_offer']['bound_epic'] is None
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans); assert r.returncode==0 and state()['epic_offer']['state']=='thread',r.stderr
    offered('10'); assert state()['epic_offer']['bound_epic']==10
    before=log.read_bytes()
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans); assert r.returncode!=0 and log.read_bytes()==before
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=inline\n'+epic_ans); assert r.returncode==0 and state()['epic_offer']['state']=='inline'
    print('ok workflow: an answer needs the user choice for the offered parent, a failed write changes nothing, a different bound epic still offers a thread, and this same parent refuses a second thread')
    for a in ('inline','declined','thread'):
        offered(); d=state(); d['issues'][0]['status']='closed'; log.write_text(json.dumps(d)); before=log.read_bytes()
        r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER='+a+'\n'+epic_ans); assert r.returncode!=0 and log.read_bytes()==before,(a,r.stderr)
    offered(); assert run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans).returncode==0
    d=state(); d['issues'][0]['status']='closed'; log.write_text(json.dumps(d))
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=inline\n'+epic_ans); assert r.returncode==0 and state()['epic_offer']['state']=='inline',r.stderr
    print('ok workflow: a parent that stops qualifying after the question refuses every answer; a thread answer can still switch to inline')
    # Decline the thread, accept inline: the existing inline run covers the children, never the parent.
    offered(); r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=inline\n'+epic_ans); assert r.returncode==0
    assert all(x['chip_task_id'] for x in state()['issues'][1:])
    r=run(setup+'USER_ACCEPTED=true\n'+inline_guard); assert r.returncode==0 and state()['inline_checkpoint']['issues']==[11,12,13,14,15],(r.stderr,state())
    before=log.read_bytes(); r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans); assert r.returncode!=0 and log.read_bytes()==before
    offered(); r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=declined\n'+epic_ans); assert r.returncode==0 and state()['epic_offer']['state']=='declined' and all(x['chip_task_id'] is None for x in state()['issues'])
    print('ok workflow: choosing inline keeps the existing acceptance path over the children; declining clears the offer like today')
    # Thread: the epic-scoped handoff snapshot, guarded under the lock.
    epic_handoff=release_block+'\n'+next(b for b in blocks('modules/handoff.md') if 'OFFER_TOKEN="offer-' in b)
    hset='CHIP_TOOL_AVAILABLE=false\nISSUE_ARGS=()\nHANDOFF_PAYLOAD=epic\nHANDOFF_EPIC_PARENT=10\nEPIC_BOUND=\n'
    offered(); before=log.read_bytes()
    r=run(setup+hset+'HANDOFF_ISSUES_JSON="[11,12,13,14,15]"\n'+epic_handoff); assert r.returncode!=0 and log.read_bytes()==before,'handoff ran before a thread answer'
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans); assert r.returncode==0 and state()['epic_offer']['state']=='thread' and all(x['chip_task_id'] is None for x in state()['issues'])
    assert gate_out()=='EPIC_OFFER_STATE=thread PARENT=10'
    d=state(); d['issues'].append(row(30,origin='create')); log.write_text(json.dumps(d)); before=log.read_bytes()
    r=run(setup+hset+'HANDOFF_ISSUES_JSON="[11,12,13,14,15,30]"\n'+epic_handoff); assert r.returncode!=0 and log.read_bytes()==before
    r=run(setup+hset.replace('PARENT=10','PARENT=11')+'HANDOFF_ISSUES_JSON="[11,12,13,14,15]"\n'+epic_handoff); assert r.returncode!=0 and log.read_bytes()==before
    for b in ('EPIC_BOUND=7\n','EPIC_BOUND=unreadable\n','unset EPIC_BOUND\n'):
        r=run(setup+hset+b+'HANDOFF_ISSUES_JSON="[11,12,13,14,15]"\n'+epic_handoff); assert r.returncode!=0 and log.read_bytes()==before,(b,r.stderr)
    r=run(setup+hset+'HANDOFF_ISSUES_JSON="[11,12,13,14,15]"\n'+epic_handoff); d=state()
    assert r.returncode==0 and d['handoff_checkpoint']['issues']==[11,12,13,14,15] and d['handoff_checkpoint']['epic_parent']==10 and d['issues'][0]['chip_task_id'] is None and d['issues'][-1]['chip_task_id'] is None and d['issues'][1]['chip_task_id'],(r.stderr,d)
    before=log.read_bytes(); r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=inline\n'+epic_ans); assert r.returncode!=0 and log.read_bytes()==before
    offered(); assert run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans).returncode==0
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=inline\n'+epic_ans); assert r.returncode==0 and state()['epic_offer']['state']=='inline',r.stderr
    r=run(setup+'USER_ACCEPTED=true\n'+inline_guard); assert r.returncode==0 and state()['inline_checkpoint']['issues']==[11,12,13,14,15]
    print('ok workflow: the /pm epic handoff needs a thread answer, covers exactly the parent\'s filed children, and stamps neither the parent nor unrelated rows; thread switches to inline only before any handoff receipt')
    # The bound-epic read: this offered parent only; unreadable is never free.
    bhome=pathlib.Path(td)/'bound-home'; bss=bhome/'.claude/scripts/pm-epic.sh'; bss.parent.mkdir(parents=True)
    parent_env='EPIC_PARENT=10\n'
    for body,expect in (("printf 'free\\n'",'none'),("printf 'bound\\tsession\\tsess-a\\t{}\\n'",'10'),("printf 'bound\\tlegacy\\tlegacy-json\\n'",'10'),('exit 1','unreadable'),("printf 'garbage\\n'",'unreadable'),('exit 11','unreadable')):
        bss.write_text('#!/usr/bin/env bash\n'+body+'\n'); bss.chmod(0o755)
        r=run('export HOME='+shlex.quote(str(bhome))+'\n'+parent_env+setup+epic_bound,cwd=td); assert r.returncode==0 and r.stdout.strip()=='EPIC_BOUND='+expect,(body,r.stdout,r.stderr)
    bss.unlink(); r=run('export HOME='+shlex.quote(str(bhome))+'\n'+parent_env+setup+epic_bound,cwd=td); assert r.returncode==0 and 'EPIC_BOUND=unreadable' in r.stdout and 'DEGRADED' in r.stderr and 'pm-epic.sh' in r.stderr
    bss.write_text('#!/usr/bin/env bash\nprintf "free\\n"\n'); bss.chmod(0o755)
    r=run('export HOME='+shlex.quote(str(bhome))+'\n'+setup+epic_bound,cwd=td); assert r.returncode==0 and r.stdout.strip()=='EPIC_BOUND=unreadable',(r.stdout,r.stderr)
    bss.write_text('#!/usr/bin/env bash\n[ "${CLAUDE_SESSION_REPO:-}" = owner/repo ] && printf "free\\n" || printf "bound\\tlegacy\\tx\\n"\n'); bss.chmod(0o755)
    r=run('export HOME='+shlex.quote(str(bhome))+'\nexport CLAUDE_SESSION_REPO=other/repo\n'+parent_env+setup+epic_bound,cwd=td); assert r.returncode==0 and r.stdout.strip()=='EPIC_BOUND=none',(r.stdout,r.stderr)
    print('ok workflow: this parent bound, or an unreadable read, withholds the thread option; another epic reads as free; the read is scoped to the session log\'s repository')
    epic_refresh=next(b for b in blocks('modules/create/epic-offer.md') if 'no open epic offer to refresh' in b)
    offered(); tok=state()['epic_offer']['offer_token']; d=state(); d['issues'].append(row(30,origin='create')); log.write_text(json.dumps(d))
    before=log.read_bytes(); r=run(setup+'unset EPIC_BOUND\n'+epic_refresh); assert r.returncode!=0 and log.read_bytes()==before,'refresh without a fresh bound-epic read'
    r=run(setup+'EPIC_PARENT=10\nEPIC_BOUND=\n'+epic_refresh); d=state(); assert r.returncode==0 and d['issues'][-1]['chip_task_id']==tok and d['issues'][0]['chip_task_id'] is None and d['epic_offer']['state']=='offered',(r.stderr,d)
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=declined\n'+epic_ans); assert r.returncode==0
    before=log.read_bytes(); r=run(setup+'EPIC_PARENT=10\nEPIC_BOUND=\n'+epic_refresh); assert r.returncode!=0 and log.read_bytes()==before
    print('ok workflow: an issue filed while the epic offer is open joins its token; an answered offer is never refreshed')
    offered('7'); r=run(setup+'EPIC_PARENT=10\nEPIC_BOUND=\n'+epic_refresh); assert r.returncode==0 and state()['epic_offer']['bound_epic'] is None,r.stderr
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans); assert r.returncode==0 and state()['epic_offer']['state']=='thread',r.stderr
    offered(); r=run(setup+'EPIC_PARENT=10\nEPIC_BOUND=unreadable\n'+epic_refresh); assert r.returncode==0 and state()['epic_offer']['bound_epic']=='unreadable',r.stderr
    before=log.read_bytes(); r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans); assert r.returncode!=0 and log.read_bytes()==before
    offered(); r=run(setup+'EPIC_PARENT=10\nEPIC_BOUND=8\n'+epic_refresh); assert r.returncode==0 and state()['epic_offer']['bound_epic'] is None,r.stderr
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans); assert r.returncode==0 and state()['epic_offer']['state']=='thread',r.stderr
    offered(); r=run(setup+'EPIC_PARENT=10\nEPIC_BOUND=10\n'+epic_refresh); assert r.returncode==0 and state()['epic_offer']['bound_epic']==10,r.stderr
    before=log.read_bytes(); r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans); assert r.returncode!=0 and log.read_bytes()==before
    print('ok workflow: recovery refreshes the recorded bound epic; a different epic frees the thread option, and this parent or an unreadable read withholds it')
    for st,ok in (('declined',True),('inline',True),('offered',False),('thread',False)):
        seed([parent()]+kids()); assert run(setup+stamp).returncode==0
        d=state(); d['epic_offer']=dict(parent=5,repository='other/repo',state=st); log.write_text(json.dumps(d)); before=log.read_bytes()
        t=state()['issues'][1]['chip_task_id']; r=run(setup+'EPIC_PARENT=10\nOFFER_TOKEN='+t+'\nEPIC_BOUND=none\n'+epic_rec)
        assert (r.returncode==0)==ok and (ok or log.read_bytes()==before),(st,r.stderr)
        if ok: assert state()['epic_offer']['repository']=='owner/repo'
    print('ok workflow: another repo\'s answered epic receipt is replaced; an open or thread one blocks the record')
    # Epic decline is per parent (#2586). A later qualifying parent is asked again,
    # scoped to its own chain; the same parent, its children, and a legacy receipt are not.
    def tokmap(): return {x['number']: x['chip_task_id'] for x in state()['issues']}
    def gate_record_stamp(bound='none'):
        out=gate_out()
        parent_n=next(line.split('=',1)[1] for line in out.splitlines() if line.startswith('EPIC_OFFER='))
        tok='offer-rec-'+parent_n
        r=run(setup+f'EPIC_PARENT={parent_n}\nOFFER_TOKEN={tok}\nEPIC_BOUND={bound}\n'+epic_rec)
        assert r.returncode==0,(r.stderr,out)
        r=run(setup+stamp); assert r.returncode==0,r.stderr
        recorded=state()['epic_offer']['offer_token']
        assert recorded==tok and any(v==recorded for v in tokmap().values()),tokmap()
        return parent_n, recorded, out
    def chain_rows(cid, parent_n, start):
        return [parent(n=parent_n,cid=cid)]+kids(cid,start=start,count=5,parent_n=parent_n)
    seed(chain_rows('a',10,11)+[row(40,origin='create')])
    assert gate_out()=='EPIC_OFFER=10'
    gate_record_stamp()
    assert state()['epic_offer']['scope_chain_id'] is None
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=declined\n'+epic_ans)
    assert r.returncode==0 and state()['epic_offer']['state']=='declined',r.stderr
    declined=state()['epic_declined']
    assert len(declined)==1 and declined[0]['repository']=='owner/repo' and declined[0]['parent']==10 and declined[0]['chain_id']=='a',declined
    before=log.read_bytes(); r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=declined\n'+epic_ans)
    assert r.returncode!=0 and log.read_bytes()==before,'a second decline must not duplicate the identity'
    d=state(); d['issues'] += chain_rows('b',20,21); log.write_text(json.dumps(d))
    out=gate_out()
    assert out=='EPIC_OFFER=20',out
    assert state()['epic_offer'] is None and any(e['parent']==10 and e['chain_id']=='a' for e in state()['epic_declined'])
    parent_n, tok, _out=gate_record_stamp()
    assert parent_n=='20' and state()['epic_offer']['scope_chain_id']=='b'
    got=tokmap()
    assert all(got[n]==tok for n in range(21,26)),got
    assert all(got[n] is None for n in (10,11,12,13,14,15,20,40)),got
    print('ok workflow: declining parent A offers parent B only, scoped to B\'s children')
    r=run(setup+'EPIC_PARENT=20\nEPIC_ANSWER=inline\n'+epic_ans); assert r.returncode==0,r.stderr
    r=run(setup+'USER_ACCEPTED=true\n'+inline_guard); assert r.returncode==0,r.stderr
    assert state()['inline_checkpoint']['issues']==[21,22,23,24,25],state()['inline_checkpoint']
    print('ok workflow: inline acceptance of the re-offer snapshots only B\'s children')
    # Decline A, then an update, a re-record, and a new row on A's chain do not re-ask.
    seed(chain_rows('a',10,11)); gate_record_stamp()
    assert run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=declined\n'+epic_ans).returncode==0
    offer=state()['epic_offer']
    receipt=json.dumps(dict(repo='owner/repo',number=10,title='Updated A',url='https://github.com/owner/repo/issues/10',status='open'))
    r=run(setup+'N=10\nUPDATE_RECEIPT='+shlex.quote(receipt)+'\n'+update); assert r.returncode==0,r.stderr
    before_offer=state()['epic_offer']
    assert gate_out()=='EPIC_OFFER_STATE=declined PARENT=10'
    assert state()['epic_offer']==before_offer and all(v is None for v in tokmap().values()),tokmap()
    d=state(); kept=[x for x in d['issues'] if x['number']!=10]; again=parent(n=10,cid='a'); again['title']='A again'; kept.append(again)
    d['issues']=kept; log.write_text(json.dumps(d)); offer_again=state()['epic_offer']
    assert gate_out()=='EPIC_OFFER_STATE=declined PARENT=10' and state()['epic_offer']==offer_again
    assert all(v is None for v in tokmap().values())
    d=state(); d['issues'].append(row(19,origin='create',chain=dict(chain_id='a',position=6,total=6))); log.write_text(json.dumps(d))
    assert gate_out()=='EPIC_OFFER_STATE=declined PARENT=10' and state()['epic_offer']==offer_again
    assert all(v is None for v in tokmap().values()),tokmap()
    d=state(); d['issues']=[x for x in d['issues'] if ((x.get('chain') or {}).get('chain_id')!='a')]
    d['issues'] += chain_rows('a',16,17); log.write_text(json.dumps(d))
    assert gate_out()=='EPIC_OFFER_STATE=declined PARENT=10' and state()['epic_offer']==offer_again
    assert all(v is None for v in tokmap().values()),tokmap()
    assert offer['parent']==10 and offer['state']=='declined'
    print('ok workflow: updating, re-recording, or extending declined parent A does not ask again')
    # Two parents before the first prompt: A is offered, B is later, and B is offered after A is declined.
    seed(chain_rows('a',10,11)+chain_rows('b',20,21))
    assert gate_out()=='EPIC_OFFER=10\nEPIC_LATER=20'
    gate_record_stamp(); assert state()['epic_offer']['scope_chain_id'] is None
    assert run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=declined\n'+epic_ans).returncode==0
    assert gate_out()=='EPIC_OFFER=20'
    print('ok workflow: two qualifying parents offer A first, then B after A is declined')
    # Legacy declined receipt with no .epic_declined migrates A and offers B.
    seed(chain_rows('a',10,11)+chain_rows('b',20,21))
    d=state(); d['epic_offer']=dict(parent=10,repository='owner/repo',state='declined',offer_token='offer-old',bound_epic=None,offered_at='2026-01-01T00:00:00Z',answered_at='2026-01-01T00:00:01Z')
    log.write_text(json.dumps(d))
    assert 'epic_declined' not in state()
    assert gate_out()=='EPIC_OFFER=20'
    migrated=[e for e in state()['epic_declined'] if e['parent']==10]
    assert state()['epic_offer'] is None and len(migrated)==1 and migrated[0]['chain_id']=='a' and migrated[0]['repository']=='owner/repo',state()
    print('ok workflow: a legacy declined receipt is archived onto .epic_declined and the next parent is offered')
    # Recovery replays the newest unanswered offer and never an answered one.
    seed(chain_rows('a',10,11)+chain_rows('b',20,21)+[row(40,origin='create')])
    assert gate_out()=='EPIC_OFFER=10\nEPIC_LATER=20'
    gate_record_stamp(); assert run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=declined\n'+epic_ans).returncode==0
    assert gate_out()=='EPIC_OFFER=20'
    _b, btok, _out=gate_record_stamp()
    d=state(); d['issues'].append(row(18,origin='create',chain=dict(chain_id='a',position=8,total=8)))
    d['issues'].append(row(28,origin='create',chain=dict(chain_id='b',position=8,total=8))); log.write_text(json.dumps(d))
    r=run(setup+recovery); assert r.returncode==0 and 'Epic offer for #20 — offered' in r.stdout and 'not a pending question' in r.stdout and 'Epic offer for #10 — offered' not in r.stdout,(r.stdout,r.stderr)
    r=run(setup+epic_gate); assert r.returncode==0 and r.stdout.strip()=='EPIC_OFFER_STATE=offered PARENT=20',(r.stdout,r.stderr)
    empty_home=pathlib.Path(td)/'reask-home'; empty_home.mkdir(exist_ok=True)
    r=run('export HOME='+shlex.quote(str(empty_home))+'\n'+setup+'EPIC_PARENT=20\n'+epic_bound+'\n'+epic_refresh,cwd=td)
    assert r.returncode==0,r.stderr
    got=tokmap()
    assert got[28]==btok and got[18] is None and got[40] is None and all(got[n] is None for n in range(11,16)),got
    before=log.read_bytes()
    r=run(setup+'EPIC_PARENT=10\nEPIC_ANSWER=thread\n'+epic_ans)
    assert r.returncode!=0 and log.read_bytes()==before,(r.stderr,log.read_bytes()==before)
    print('ok workflow: recovery re-asks the open offer for B, refreshes only B\'s new child, and ignores a late answer for A')
    # Ordinary inline decline stays once per session and never trips the epic gate.
    seed([row(1,origin='create'),row(2,origin='create')])
    assert gate_out()==''
    assert run(setup+stamp).returncode==0
    assert run(setup+decline).returncode==0 and all(v is None for v in tokmap().values())
    d=state(); d['issues'].append(row(3,origin='create')); log.write_text(json.dumps(d))
    assert gate_out()==''
    assert run(setup+stamp).returncode==0 and all(tokmap()[n] for n in (1,2,3))
    print('ok workflow: an ordinary decline still clears only this session, and later work gets no epic offer')
PY

if (( fail > 0 )); then
  printf '\n%d/%d checks failed\n' "$fail" "$total" >&2
  exit 1
fi
printf '\n%d checks passed\n' "$total"
