#!/usr/bin/env bash
# catalog: tests — Verifies rank config load reads every section from one snapshot
# covers: .claude/skills/pm/modules/rank/load.md .claude/skills/pm/modules/rank/score.md .claude/skills/pm/modules/shared/config.md .claude/skills/pm/modules/resume/load.md .claude/pm-config.md
set -euo pipefail

test_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$test_dir/../../.." && pwd)
source "$test_dir/lib/skill-bash.sh"
block=$(extract_skill_bash "$root/.claude/skills/pm/modules/rank/load.md" pm-rank-load-config)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pm-rank-config-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
export TMPDIR="$tmp/tmpdir"
mkdir -p "$HOME/.claude" "$TMPDIR" "$tmp/checkout/.claude"
cd "$tmp/checkout"
config=.claude/pm-config.md
parser="$root/.claude/scripts/pm-config-get.sh"
load_md="$root/.claude/skills/pm/modules/rank/load.md"
score_md="$root/.claude/skills/pm/modules/rank/score.md"
config_md="$root/.claude/skills/pm/modules/shared/config.md"
resume_md="$root/.claude/skills/pm/modules/resume/load.md"
file_log="$tmp/file-log"
mode_log="$tmp/mode-log"
section_log="$tmp/section-log"
marker="$tmp/marker"
new_config="$tmp/new-config"
shim="$tmp/parser-shim"
export TEST_REAL_PM_CONFIG_GET="$parser"
export REAL_CONFIG_FIXTURE="$config"
export RANK_FILE_LOG="$file_log"
export RANK_MODE_LOG="$mode_log"
export RANK_SECTION_LOG="$section_log"
export RANK_MARKER="$marker"
export RANK_NEW_CONFIG="$new_config"

read_rank_config() {
  local shell="${2:-$BASH}"
  PM_CONFIG_GET="$1" "$shell" -u -c "$block"
}
assert_result() {
  local expected="$1" actual="$2" label="$3"
  if [ "$actual" != "$expected" ]; then
    printf 'FAIL: %s\nexpected: %s\nactual: %s\n' "$label" "$expected" "$actual" >&2
    exit 1
  fi
  printf 'ok — %s\n' "$label"
}
assert_no_snapshot() {
  local leftover
  leftover=$(find "$TMPDIR" -name 'pm-rank-config.*' -print)
  if [ -n "$leftover" ]; then
    printf 'FAIL: snapshot left behind\n%s\n' "$leftover" >&2
    exit 1
  fi
}
write_config() {
  local okr="$1"
  cat > "$config" <<CONFIG
# PM config
## Project
project body
## Business Goal
first line

second line
## Empty
## OKRs
${okr}
CONFIG
}
ready_expected() {
  local mode="$1" okr="$2"
  printf '%s\n' \
    'RANK_CONFIG=ready' \
    'LIST_RC=0' \
    "OKR_MODE=$mode" \
    '## Project' \
    'project body' \
    '## Business Goal' \
    'first line' \
    '' \
    'second line' \
    '## Empty' \
    '' \
    '## OKRs' \
    "$okr"
}
reset_race_logs() {
  : > "$file_log"
  : > "$mode_log"
  : > "$section_log"
  rm -f "$marker"
}
install_race_shim() {
  cat > "$shim" <<'SHIM'
#!/usr/bin/env bash
prev=""
file_arg=""
for arg in "$@"; do
  if [ "$prev" = --file ]; then
    file_arg="$arg"
  fi
  prev="$arg"
done
printf '%s\n' "$file_arg" >> "$RANK_FILE_LOG"
printf '%s\n' "$1" >> "$RANK_MODE_LOG"
if [ "$1" = --section ]; then
  printf '%s\n' "$2" >> "$RANK_SECTION_LOG"
fi
if [ "$1" = --section ] && [ "$2" = 'Business Goal' ]; then
  printf 'edited\n' > "$RANK_MARKER"
  cp "$RANK_NEW_CONFIG" "$REAL_CONFIG_FIXTURE"
fi
exec "$TEST_REAL_PM_CONFIG_GET" "$@"
SHIM
  chmod +x "$shim"
}
assert_one_snapshot() {
  local first line
  if [ ! -s "$file_log" ]; then
    printf 'FAIL: parser argument log is empty\n' >&2
    exit 1
  fi
  first=$(head -n 1 "$file_log")
  while IFS= read -r line; do
    if [ "$line" != "$first" ]; then
      printf 'FAIL: parser calls used more than one file\n%s\n' "$(cat "$file_log")" >&2
      exit 1
    fi
  done < "$file_log"
  case "$first" in
    */pm-rank-config.*) ;;
    *) printf 'FAIL: parser file is not the rank snapshot: %s\n' "$first" >&2; exit 1 ;;
  esac
  if [ "$first" = "$config" ] || [ "$first" = "$tmp/checkout/$config" ]; then
    printf 'FAIL: parser read the original config path\n' >&2
    exit 1
  fi
  if ! grep -Fxq -- '--list' "$mode_log"; then
    printf 'FAIL: snapshot reader never listed sections\n' >&2
    exit 1
  fi
  if ! grep -Fxq -- 'OKRs' "$section_log"; then
    printf 'FAIL: snapshot reader never read OKRs\n' >&2
    exit 1
  fi
  printf 'ok — every parser call used one snapshot\n'
}

write_config 'No OKRs set'
placeholder_expected=$(ready_expected false 'No OKRs set')
assert_result "$placeholder_expected" "$(read_rank_config "$parser")" \
  'CONFIG_EXISTS keeps the placeholder objective false'
assert_no_snapshot

write_config 'Ship one snapshot'
objective_expected=$(ready_expected true 'Ship one snapshot')
assert_result "$objective_expected" "$(read_rank_config "$parser")" \
  'CONFIG_EXISTS keeps a real objective true'
assert_no_snapshot

cat > "$new_config" <<'CONFIG'
# PM config
## Project
changed project
## Business Goal
changed goal
## Empty
## OKRs
Ship the snapshot
CONFIG
write_config 'No OKRs set'
reset_race_logs
install_race_shim
assert_result "$placeholder_expected" "$(read_rank_config "$shim")" \
  'mid-read edit cannot mix section bodies or OKR_MODE'
assert_one_snapshot
if [ ! -f "$marker" ]; then
  printf 'FAIL: race shim never edited the source\n' >&2
  exit 1
fi
assert_result 'changed project' "$("$parser" --section Project)" 'source project really changed'
assert_result 'Ship the snapshot' "$("$parser" --section OKRs)" 'source objective really changed'
printf 'ok — marker and rewritten source confirm the edit landed\n'
assert_no_snapshot

cat > "$new_config" <<'CONFIG'
# PM config
## Project
changed project
## Business Goal
changed goal
## Empty
## OKRs
No OKRs set
CONFIG
write_config 'Ship one snapshot'
reset_race_logs
assert_result "$objective_expected" "$(read_rank_config "$shim")" \
  'mid-read edit cannot flip a real objective to the placeholder'
assert_result 'No OKRs set' "$("$parser" --section OKRs)" 'inverse fixture rewrote the live objective'
assert_no_snapshot

rm -f "$config"
assert_result $'RANK_CONFIG=missing\nLIST_RC=2\nOKR_MODE=false' "$(read_rank_config "$parser")" \
  'absent config is the only bootstrap trigger'
assert_no_snapshot
# The write below stands in for shared:config bootstrap. The re-read is the same block.
write_config 'No OKRs set'
cat > "$new_config" <<'CONFIG'
# PM config
## Project
changed project
## Business Goal
changed goal
## Empty
## OKRs
Ship the snapshot
CONFIG
reset_race_logs
assert_result "$placeholder_expected" "$(read_rank_config "$shim")" \
  'post-bootstrap re-read stays on the pre-edit snapshot'
assert_one_snapshot
assert_result 'changed project' "$("$parser" --section Project)" 'post-bootstrap source really changed'
assert_no_snapshot

rm -rf "$config"
mkdir "$config"
assert_result $'RANK_CONFIG=unreadable\nLIST_RC=2\nOKR_MODE=false' "$(read_rank_config "$parser")" \
  'directory source is unreadable and does not bootstrap'
rmdir "$config"
assert_no_snapshot

printf '%s\n' '# No sections' > "$config"
assert_result $'RANK_CONFIG=empty\nLIST_RC=1\nOKR_MODE=false' "$(read_rank_config "$parser")" \
  'headerless config has no section bodies'
assert_no_snapshot

cat > "$config" <<'CONFIG'
# PM config
## Project
first project
## OKRs
first okrs
## Project
later project
CONFIG
assert_result $'RANK_CONFIG=failed\nLIST_RC=4\nOKR_MODE=false' "$(read_rank_config "$parser")" \
  'a repeated section name is not a ready config'
assert_no_snapshot

# awk -v would turn the \n in this title into a newline and miss the body.
cat > "$config" <<'CONFIG'
# PM config
## Project
project body
## Notes\nkept
literal body
CONFIG
assert_result $'RANK_CONFIG=ready\nLIST_RC=0\nOKR_MODE=false\n## Project\nproject body\n## Notes\\nkept\nliteral body' \
  "$(read_rank_config "$parser")" \
  'a backslash in a section title still returns that body'
assert_result 'literal body' "$("$parser" --section 'Notes\nkept' --file "$config")" \
  'parser looks up a backslash title literally'
assert_no_snapshot

write_config 'No OKRs set'
cat > "$shim" <<'SHIM'
#!/usr/bin/env bash
if [ "$1" = --section ] && [ "$2" = 'Business Goal' ]; then exit 3; fi
exec "$TEST_REAL_PM_CONFIG_GET" "$@"
SHIM
chmod +x "$shim"
failed=$(read_rank_config "$shim")
assert_result $'RANK_CONFIG=failed\nLIST_RC=3\nOKR_MODE=false' "$failed" \
  'failed section read emits no partial config'
case "$failed" in
  *'## Project'*|*'project body'*) printf 'FAIL: partial sections leaked\n%s\n' "$failed" >&2; exit 1 ;;
esac
printf 'ok — failed read has no partial sections\n'
assert_no_snapshot

assert_result $'RANK_CONFIG=defaults\nLIST_RC=1\nOKR_MODE=false' "$(read_rank_config '')" \
  'unavailable optional parser uses defaults'
assert_no_snapshot

write_config 'No OKRs set'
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
assert_result $'RANK_CONFIG=unreadable\nLIST_RC=2\nOKR_MODE=false' \
  "$(PATH="$tmp/bin:$PATH" read_rank_config "$parser")" \
  'mixed snapshot from an in-place rewrite is rejected'
assert_result 'new prefix' "$("$parser" --section Project)" 'copy race rewrote the source'
assert_no_snapshot

# An atomic replace between cat and cmp is a second complete file, not a tear.
write_config 'No OKRs set'
export RACE_COUNT="$tmp/race-count"
printf '0\n' > "$RACE_COUNT"
cat > "$tmp/bin/cat" <<'RACE'
#!/usr/bin/env bash
if [ "$#" -eq 1 ] && [ "$1" = "$REAL_CONFIG_FIXTURE" ]; then
  n=$(cat "$RACE_COUNT" 2>/dev/null || echo 0)
  printf '%s\n' "$((n + 1))" > "$RACE_COUNT"
  if [ "$n" -eq 0 ]; then
    /bin/cat "$1"
    replaced=$(mktemp "${TMPDIR:-/tmp}/pm-config-replace.XXXXXX")
    printf '%s\n' '# PM config' '## Project' 'replaced project' '## OKRs' 'Ship the replacement' > "$replaced"
    mv -f "$replaced" "$1"
    exit 0
  fi
fi
exec /bin/cat "$@"
RACE
chmod +x "$tmp/bin/cat"
assert_result $'RANK_CONFIG=ready\nLIST_RC=0\nOKR_MODE=true\n## Project\nreplaced project\n## OKRs\nShip the replacement' \
  "$(PATH="$tmp/bin:$PATH" read_rank_config "$parser")" \
  'atomic replace between copy and compare keeps the new snapshot'
assert_result '2' "$(cat "$RACE_COUNT")" 'atomic replace took the one retry'
assert_no_snapshot

resolved=$("$root/.claude/skills/pm/scripts/dispatch-module.sh" rank load)
if ! grep -Fq '<!-- test-anchor: pm-rank-load-config -->' "$resolved"; then
  printf 'FAIL: rank load does not resolve to the snapshot reader\n%s\n' "$resolved" >&2
  exit 1
fi
printf 'ok — dispatch rank load resolves to the anchored reader\n'

section=$(awk '
  /^### 1B\.1:/ { keep = 1 }
  /^\*\*Read the refill pause/ { keep = 0 }
  keep { print }
' "$load_md")
if ! grep -Fq 'pm-rank-load-config' <<<"$(grep -F 'CONFIG_EXISTS' <<<"$section")"; then
  printf 'FAIL: CONFIG_EXISTS branch does not name pm-rank-load-config\n' >&2
  exit 1
fi
if ! grep -Fq 'pm-rank-load-config' <<<"$(grep -F 'post-bootstrap' <<<"$section")"; then
  printf 'FAIL: post-bootstrap re-read does not name pm-rank-load-config\n' >&2
  exit 1
fi
printf 'ok — CONFIG_EXISTS and the post-bootstrap re-read name the snapshot reader\n'

while IFS= read -r line; do
  case "$line" in
    *'--section OKRs'*)
      case "$line" in
        *'--file'*) ;;
        *) printf 'FAIL: live OKRs read without --file: %s\n' "$line" >&2; exit 1 ;;
      esac
      ;;
  esac
done < "$load_md"
printf 'ok — OKRs reads in rank load name the snapshot file\n'

if ! grep -Fq 'Resolve `rank:load` for the read-only config and OKR rule in 1B.1.' "$score_md"; then
  printf 'FAIL: score.md lost the 1B.1 read-only reference\n' >&2
  exit 1
fi
if ! grep -Fq 'pm-rank-load-config' "$score_md" || ! grep -Fq 'no bootstrap and no refresh' "$score_md"; then
  printf 'FAIL: bounded rescan does not use the snapshot reader alone\n' >&2
  exit 1
fi
if ! grep -Fq 'pm-rank-load-config' "$config_md"; then
  printf 'FAIL: bootstrap handoff does not name the snapshot reader\n' >&2
  exit 1
fi
if ! grep -Fq 'pm-rank-load-config' "$resume_md" || ! grep -Fq 'CONFIG_EXISTS' "$resume_md"; then
  printf 'FAIL: resume load does not point rank branches at the snapshot reader\n' >&2
  exit 1
fi
printf 'ok — rescan, bootstrap handoff, and resume load use the snapshot reader\n'

if [ -x /bin/bash ]; then
  write_config 'No OKRs set'
  assert_result "$placeholder_expected" "$(read_rank_config "$parser" /bin/bash)" \
    '/bin/bash CONFIG_EXISTS matches the snapshot'
  reset_race_logs
  install_race_shim
  cat > "$new_config" <<'CONFIG'
# PM config
## Project
changed project
## Business Goal
changed goal
## Empty
## OKRs
Ship the snapshot
CONFIG
  assert_result "$placeholder_expected" "$(read_rank_config "$shim" /bin/bash)" \
    '/bin/bash mid-read edit cannot mix versions'
  assert_one_snapshot
  assert_no_snapshot
fi

printf 'all checks passed\n'
