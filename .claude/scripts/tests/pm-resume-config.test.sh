#!/usr/bin/env bash
# catalog: tests — Verifies portable PM resume config loading with the shared parser
# covers: .claude/pm-config.md .claude/skills/pm/modules/resume/load.md .claude/scripts/pm-config-get.sh
set -euo pipefail

test_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$test_dir/../../.." && pwd)
source "$test_dir/lib/skill-bash.sh"
block=$(extract_skill_bash "$root/.claude/skills/pm/modules/resume/load.md" pm-resume-load-config)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pm-resume-config.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME/.claude" "$tmp/checkout/.claude"
cd "$tmp/checkout"
config=.claude/pm-config.md
parser="$root/.claude/scripts/pm-config-get.sh"

read_resume_config() {
  PM_CONFIG_GET="$1" "$BASH" -u -c "$block"
}
assert_result() {
  local expected="$1" actual="$2" label="$3"
  if [ "$actual" != "$expected" ]; then
    printf 'FAIL: %s\nexpected: %s\nactual: %s\n' "$label" "$expected" "$actual" >&2
    exit 1
  fi
  printf 'ok — %s\n' "$label"
}

cat > "$config" <<'CONFIG'
# PM config
## Project
project body
## Business Goal
first line

second line
## Empty
CONFIG
expected=$'RESUME_CONFIG=ready
LIST_RC=0\n## Project\nproject body\n## Business Goal\nfirst line\n\nsecond line\n## Empty'
assert_result "$expected" "$(read_resume_config "$parser")" 'spaced section and multiline body'

export TEST_REAL_PM_CONFIG_GET="$parser"
shim="$tmp/parser-with-fault"
cat > "$shim" <<'SHIM'
#!/usr/bin/env bash
if [ "$1" = --section ] && [ "$2" = 'Business Goal' ]; then exit 3; fi
exec "$TEST_REAL_PM_CONFIG_GET" "$@"
SHIM
chmod +x "$shim"
assert_result $'RESUME_CONFIG=failed
LIST_RC=3' "$(read_resume_config "$shim")" 'failed section read emits no partial config'
assert_result $'RESUME_CONFIG=defaults\nLIST_RC=1' "$(read_resume_config '')" 'unavailable optional parser uses defaults'

export REAL_CONFIG_FIXTURE="$config"
cat > "$shim" <<'RACE'
#!/usr/bin/env bash
if [ "$1" = --section ] && [ "$2" = 'Business Goal' ]; then
  printf '%s\n' '## Project' 'changed after listing' > "$REAL_CONFIG_FIXTURE"
fi
exec "$TEST_REAL_PM_CONFIG_GET" "$@"
RACE
assert_result "$expected" "$(read_resume_config "$shim")" 'mid-read config edit cannot mix versions'
assert_result 'changed after listing' "$("$parser" --section Project)" 'fixture really changed the original config'

# Force the snapshot copy to span an in-place rewrite of the real input.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/cat" <<'RACE'
#!/usr/bin/env bash
if [ "$#" -eq 1 ] && [ "$1" = "$REAL_CONFIG_FIXTURE" ]; then
  printf '%s\n' '## Project' 'old prefix'
  printf '%s\n' '## Project' 'new prefix' '## Business Goal' 'new tail' > "$1"
  printf '%s\n' '## Business Goal' 'new tail'
  exit 0
fi
exec /bin/cat "$@"
RACE
chmod +x "$tmp/bin/cat"
assert_result $'RESUME_CONFIG=unreadable\nLIST_RC=2' \
  "$(PATH="$tmp/bin:$PATH" read_resume_config "$parser")" 'mixed snapshot from an in-place rewrite is rejected'
assert_result 'new prefix' "$("$parser" --section Project)" 'fixture actually rewrote the source while copying'

export RACE_COUNT="$tmp/race-count"
printf '0\n' > "$RACE_COUNT"
cat > "$config" <<'CONFIG'
# PM config
## Project
project body
CONFIG
cat > "$tmp/bin/cat" <<'RACE'
#!/usr/bin/env bash
if [ "$#" -eq 1 ] && [ "$1" = "$REAL_CONFIG_FIXTURE" ]; then
  n=$(cat "$RACE_COUNT" 2>/dev/null || echo 0)
  printf '%s\n' "$((n + 1))" > "$RACE_COUNT"
  if [ "$n" -eq 0 ]; then
    /bin/cat "$1"
    replaced=$(mktemp "${TMPDIR:-/tmp}/pm-config-replace.XXXXXX")
    printf '%s\n' '# PM config' '## Project' 'replaced project' > "$replaced"
    mv -f "$replaced" "$1"
    exit 0
  fi
fi
exec /bin/cat "$@"
RACE
chmod +x "$tmp/bin/cat"
assert_result $'RESUME_CONFIG=ready\nLIST_RC=0\n## Project\nreplaced project' \
  "$(PATH="$tmp/bin:$PATH" read_resume_config "$parser")" \
  'atomic replace between copy and compare keeps the new snapshot'
assert_result '2' "$(cat "$RACE_COUNT")" 'atomic replace took the one retry'

printf '%s\n' '# No sections' > "$config"
assert_result $'RESUME_CONFIG=empty
LIST_RC=1' "$(read_resume_config "$parser")" 'empty config has no section bodies'
cat > "$config" <<'CONFIG'
# PM config
## Project
first project
## Project
later project
CONFIG
assert_result $'RESUME_CONFIG=failed
LIST_RC=4' "$(read_resume_config "$parser")" 'a repeated section name is not a ready config'
mv "$config" "$tmp/no-sections"
assert_result $'RESUME_CONFIG=missing
LIST_RC=2' "$(read_resume_config "$parser")" 'missing config preserves the bootstrap status'
mkdir "$config"
assert_result $'RESUME_CONFIG=unreadable\nLIST_RC=2' "$(read_resume_config "$parser")" \
  'existing unreadable config never routes to bootstrap'
