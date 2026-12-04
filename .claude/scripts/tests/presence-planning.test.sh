#!/usr/bin/env bash
# catalog: tests — Exercises presence-aware PM picks, away-log receipts and grouped here-window defaults.
# covers: .claude/scripts/presence.sh .claude/scripts/lib/presence-plan.jq .claude/scripts/unattended.sh .claude/hooks/unattended-digest.sh .claude/hooks/unattended-question-guard.sh .claude/reference/presence-windows.md .claude/rules/human-queue.md .claude/skills/pm/modules/rank/present.md .claude/skills/pm/modules/rank/score.md .claude/skills/pm/modules/flow/refill.md .claude/skills/pm/modules/flow/launch.md
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/presence-plan.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" CLAUDE_SESSION_ID=fixture
unset UNATTENDED_DIR AWAY_LOG_DIR CLAUDE_SESSION_REPO CLAUDE_CODE_SESSION_ID
mkdir -p "$HOME/.claude"
git init -q "$tmp/repo"
cd "$tmp/repo"
git remote add origin https://github.com/example/first.git
P="$root/.claude/scripts/presence.sh"
U="$root/.claude/scripts/unattended.sh"
A="$root/.claude/scripts/away-log.sh"
hook="$root/.claude/hooks/unattended-digest.sh"
guard="$root/.claude/hooks/unattended-question-guard.sh"
rows='[{"number":2,"labels":[{"name":"needs-operator"}]},{"number":3,"labels":[]},{"number":5,"labels":[{"name":"needs-operator:180m"}]},{"number":7,"labels":[{"name":"needs-operator:1m"}]}]'
due=$(jq -c '[.[0],.[3]]' <<<"$rows")
assert_plan() {
  local input="$1" predicate="$2"; shift 2
  "$P" plan "$@" <<<"$input" | jq -e "$predicate" >/dev/null
}
assert_plan "$rows" '.mode=="unset" and .ready==["2","3","5","7"] and .reason==null' --pick 2
[[ ! -d "$HOME/.claude/away-log" ]]
"$P" set away --by operator-message --for 2h >/dev/null
assert_plan "$rows" '.mode=="away" and .ready==["3","5"] and .deferred==["2","7"]' --complete --pick 3
"$A" read --json | jq -e 'last | .kind=="decision" and (.text | contains("#3: autonomous"))' >/dev/null
if "$P" plan --pick 2 <<<"$rows"; then exit 1; else [[ $? == 10 ]]; fi
if "$P" plan --repo example/other --pick 3 <<<"$rows"; then exit 1; fi
assert_plan '[{"number":1,"labels":[{"name":"needs-operator:soon"}]}]' '.deferred==["1"] and .ready==[]'
assert_plan "$due" '.ready==[] and .reason==null'
assert_plan "$due" '.ready==["2"] and .deferred==["7"]' --complete --pick 2
"$A" read --json | jq -e 'length==2 and (last.text | contains("#2: no eligible autonomous alternative"))' >/dev/null
# Execute the two blocks used by both PM paths and the real initial capacity slice.
anchor() {
  awk -v tag="<!-- test-anchor: $2 -->" '$0==tag{seen=1;next} seen && /^```bash$/{body=1;next}
    body && /^```$/{exit} body{print}' "$1" >"$tmp/$2"
  [[ -s "$tmp/$2" ]]
}
ref="$root/.claude/reference/presence-windows.md"
present="$root/.claude/skills/pm/modules/rank/present.md"
anchor "$ref" pm-presence-selection
anchor "$ref" pm-presence-pick
anchor "$present" pm-standing-queue-initial
PRESENCE_SH="$P" PM_SCOPE_EXHAUSTED=false LIMIT=1
# Issue 3 failed admission (e.g. deadline). It cannot re-enter at ranking or launch.
PM_ELIGIBLE_ROWS=$(jq -c 'map(select(.number!=3))' <<<"$rows")
source "$tmp/pm-presence-selection"
source "$tmp/pm-standing-queue-initial"
jq -e '.batch==["5"] and (.batch|length)<=1' <<<"$PM_QUEUE_SELECTION" >/dev/null
ISSUE_NUM=5
source "$tmp/pm-presence-pick"
LIMIT=0
source "$tmp/pm-standing-queue-initial"
jq -e '.batch==[]' <<<"$PM_QUEUE_SELECTION" >/dev/null
assert_plan '[]' '.ready==[] and .reason==null' --complete
if "$P" plan <<< '[{"number":1}]'; then exit 1; fi
if "$P" plan <<< '[{"number":1,"labels":[]},{"number":1,"labels":[]}]'; then exit 1; fi
"$P" set here --by operator-message --for 2h >/dev/null
assert_plan "$rows" '.ready==["2","7","3","5"] and .deferred==[]'
question() {
  local repo="$1" q="$2"; shift 2
  "$U" record --repo "$repo" --question "$q" --now 'The current choice is temporary.' \
    --change 'The operator can change this later.' --why 'The work can continue meanwhile.' \
    --risk 'There may be extra work later.' "$@"
}
question example/first 'Keep the original heading?' --hold-here --did 'Kept the original heading.' >/dev/null
question example/other 'Keep the original colors?' --hold-here --did 'Kept the original colors.' >/dev/null
if question example/other 'Approve the irreversible choice?' --hold-here; then exit 1; fi
[[ -z "$("$U" digest --all)" ]]
# An unreadable declaration cannot prove that the boundary was reached.
state="$HOME/.claude/session-state.json"
cp "$state" "$tmp/valid"
printf '%s\n' '{' >"$state"
if "$P" plan --complete <<<"$rows" >"$tmp/invalid"; then exit 1; else [[ $? == 21 && ! -s "$tmp/invalid" ]]; fi
[[ -z "$("$U" digest --all)" ]]
mv "$tmp/valid" "$state"
# A concurrently moved leave deadline cannot be trusted while its guarded
# correction keeps failing. Ordinary display can still expose the last state.
cp "$state" "$tmp/here"
jq '.presence.machine_on=false | .presence.closing_repo="example/first" |
  .repos["example/first"]={leave:{active:true},window:{deadline_epoch:(.presence.until_epoch+60)}}'   "$tmp/here" >"$state"
if PRESENCE_SESSION_STATE_SH=/usr/bin/false "$P" plan --complete <<<"$rows" >"$tmp/stale"; then exit 1
else [[ $? == 21 && ! -s "$tmp/stale" ]]; fi
mv "$tmp/here" "$state"
# A parked step uses the usual live question tool during a here window.
[[ -z "$("$guard" <<<'{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Approve the irreversible choice?"}]}}')" ]]
payload=$(jq -cn --arg cwd "$PWD" '{cwd:$cwd,prompt:"hello",session_id:"fixture"}')
[[ -z "$("$hook" <<<"$payload")" ]]
# A replacement declaration ends the old window even within the same clock second.
old=$("$P" status --json | jq -r '.here_window')
replacement=$("$P" set here --by operator-message --for 2h)
[[ "$replacement" == *"Keep the original heading?"* && "$replacement" == *"Keep the original colors?"* ]]
[[ "$("$P" status --json | jq -r '.here_window')" != "$old" ]]
result=$("$hook" <<<"$payload" | jq -r '.hookSpecificOutput.additionalContext')
[[ "$result" == *"Keep the original heading?"* && "$result" == *"[example/other]"* && "$result" == *"Keep the original colors?"* ]]
# One unreadable repo must not hide another repo's boundary or report success.
ln -s "$tmp/absent" "$HOME/.claude/unattended/example__broken.jsonl"
if "$U" digest --boundary-defaults >"$tmp/partial"; then exit 1; fi
grep -Fq 'Keep the original heading?' "$tmp/partial"
partial_hook=$("$hook" <<<"$payload" | jq -r '.hookSpecificOutput.additionalContext')
[[ "$partial_hook" == *"Some saved questions could not be read"* ]]
rm "$HOME/.claude/unattended/example__broken.jsonl"
mkdir "$tmp/failed-probe"
export REAL_BOUNDARY_GREP
REAL_BOUNDARY_GREP=$(command -v grep)
cat > "$tmp/failed-probe/grep" <<'PROBE'
#!/usr/bin/env bash
case "${!#}" in */example__other.jsonl) exit 2 ;; esac
exec "$REAL_BOUNDARY_GREP" "$@"
PROBE
chmod +x "$tmp/failed-probe/grep"
if PATH="$tmp/failed-probe:$PATH" "$U" digest --boundary-defaults >"$tmp/partial"; then exit 1; fi
grep -Fq 'Keep the original heading?' "$tmp/partial"
"$U" answer U-1 --repo example/first --answer 'The heading is fine.'
"$U" dismiss U-1 --repo example/other --reason 'Keep these colors.'
question example/other 'Retain the dark theme?' --hold-here --did 'Retained the dark theme.' >/dev/null
# Move the synthetic clock boundary into the past and run the real expiry winner.
state="$HOME/.claude/session-state.json"
jq --argjson now "$(date +%s)" '.presence.until_epoch=$now-1' "$state" >"$tmp/expired"
mv "$tmp/expired" "$state"
expired=$("$P" expire)
[[ "$expired" == *"Retain the dark theme?"* && "$expired" != *"Keep the original colors?"* ]]
if "$P" expire >"$tmp/lost"; then exit 1; else [[ $? == 10 && ! -s "$tmp/lost" ]]; fi
rm "$state"
assert_plan "$rows" '.mode=="unset" and .ready==["2","3","5","7"]' --pick 2
if question example/first 'Keep the backup heading?' --hold-here --did 'Kept the backup heading.'; then exit 1; else [[ $? == 10 ]]; fi
for duration in --open-ended '--for 1h'; do
  "$P" set here --by operator-message --for 2h >/dev/null
  question example/first 'Retain the baseline title?' --hold-here --did 'Retained the baseline title.' >/dev/null
  if [ "$duration" = --open-ended ]; then armed=$("$U" on --open-ended)
  else armed=$("$U" on --for 1h); fi
  [[ "$armed" == *"Retain the baseline title?"* ]]
done
printf '%s\n' 'Presence selection, receipt, normal question route and boundary delivery passed.'
