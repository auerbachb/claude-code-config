#!/usr/bin/env bash
# catalog: tests — Check the live pause flags, installed return routes, and runner wake-hook registration
# covers: .claude/reference/runner-downtime.md .claude/skills/pause/SKILL.md .claude/skills/pause-resume/SKILL.md .claude/skills/go-on/SKILL.md .claude/skills/back/SKILL.md .claude/skills/leave-by/SKILL.md .claude/scripts/runner-downtime.py .claude/hooks/runner-downtime-wake.sh global-settings.json
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
. "$root/desk/tests/lib/skill-block.sh"
block=$(hq_t_skill_block "$root/.claude/skills/pause/SKILL.md" pause-runner-arguments)
test_args() {
  local arguments=$1 expected=$2 actual
  actual=$(T_START=100 ARGUMENTS="$arguments" "$BASH" -uc "$block"$'\n''printf "%s %s" "$RUNNER_CHOICE" "$T_END"')
  [[ "$actual" == "$expected" ]] || { echo "$arguments produced $actual, expected $expected" >&2; exit 1; }
}
test_args '' 'default 1000'
test_args '--runners-down --window 5' 'send 400'
test_args '0 --runners-down' 'send 100'
test_args '--no-runners-down 1' 'skip 160'
grep -Fxq '## Return' "$root/.claude/reference/runner-downtime.md"
for name in back go-on pause-resume; do
  grep -Fq 'runner-downtime.md#return)' "$root/.claude/skills/$name/SKILL.md"
done
jq -e '[.hooks.SessionStart[].hooks[] | select(.command | endswith("/.claude/hooks/runner-downtime-wake.sh"))] | length == 1' "$root/global-settings.json" >/dev/null
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
printf '{"source":"startup"}' | HOME="$temp" "$root/.claude/hooks/runner-downtime-wake.sh"
test ! -e "$temp/.claude"
echo "Runner downtime argument, return route and empty-receipt hook checks passed."
