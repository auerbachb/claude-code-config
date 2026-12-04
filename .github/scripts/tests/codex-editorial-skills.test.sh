#!/usr/bin/env bash
# Exercise the packaged audit from another checkout, including rejected and partial results.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)
mkdir -p "$tmp/package" "$tmp/scratch" "$tmp/repo/docs"
export TMPDIR="$tmp/scratch"
cp -RL "$root/.codex/skill-src/markdown-audit" "$tmp/package/"
audit="$tmp/package/markdown-audit/scripts/audit.py"
test -f "$tmp/package/markdown-audit/references/levels.md"
test ! -L "$tmp/package/markdown-audit/scripts/mdaudit.py"
test ! -L "$tmp/package/markdown-audit/references/levels.md"

git -C "$tmp/repo" init -q
cat >"$tmp/repo/docs/a.md" <<'DOC'
# Publishing
Upload the finished report to the release archive before announcing its availability to the team.
Upload the finished report to the release archive before announcing its availability to the team.
Keep staged releases private until approved.
DOC
cp "$tmp/repo/docs/a.md" "$tmp/repo/docs/b.md"
git -C "$tmp/repo" add docs
git -C "$tmp/repo" -c user.email=fixture@example.invalid -c user.name=Fixture -c commit.gpgsign=false commit -qm fixture
cd "$tmp/repo/docs"
run="$tmp/scratch"
call_audit() { python3 -I -B "$audit" "$1" a.md --from block --stop-at group "${@:2}"; }
call_audit prepare >"$run/prepare.json"
token=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$run/prepare.json")
call_audit read --expect "$token" --file docs/a.md --start 2 --end 2 >"$tmp/read.txt"
test "$(cut -f1 "$tmp/read.txt")" = 2
cat >"$run/findings.jsonl" <<'JSONL'
{"file":"docs/a.md","start":3,"level":2,"action":"cut","reason":"The preceding line already gives the same command."}
{"file":"docs/a.md","start":3,"level":3,"action":"cut","reason":"The repeated sentence adds no distinct step."}
{"file":"docs/a.md","start":4,"level":3,"action":"keep","reason":"The approval condition changes who can see a staged release."}
{"file":"docs/a.md","start":4,"level":3,"action":"cut","reason":"A proposal that conflicts with the keep."}
{"file":"docs/a.md","start":99,"level":3,"action":"cut","reason":"An invalid location."}
{"file":"docs/a.md","start":2,"other_file":"docs/b.md","other_start":2,"level":6,"action":"merge","target":"docs/b.md","reason":"Same instruction in both files; candidate still needs a pair review."}
JSONL
cat >"$run/coverage.jsonl" <<'JSONL'
{"file":"docs/a.md","level":2,"status":"reviewed"}
{"file":"docs/a.md","level":3,"status":"reviewed"}
JSONL
python3 - "$run" <<'PYDATA'
import json,sys
from pathlib import Path
run = Path(sys.argv[1])
data = {k: [json.loads(line) for line in (run / (k + ".jsonl")).read_text().splitlines()] for k in ("findings","coverage")}
(run / "judgments.json").write_text(json.dumps(data))
PYDATA
call_audit report --expect "$token" <"$run/judgments.json" --format json >"$tmp/report.json"
python3 - "$run" "$tmp/report.json" <<'PY'
import json, sys
from pathlib import Path
run = Path(sys.argv[1])
r = json.loads(Path(sys.argv[2]).read_text())
assert [p["level"] for p in json.loads((run / "prepare.json").read_text())["pairs"]] == [6]
assert r["from"] == 2 and r["stop_at"] == 6
assert r["total_removed"] == len(Path("a.md").read_text().splitlines()[2].split())
assert len(r["invalid"]) == len(r["conflicts"]) == len(r["unreviewed_pair_findings"]) == 1
assert r["coverage"]["file_levels_reviewed"] == 2
assert sorted(x["level"] for x in r["coverage"]["file_levels_unreviewed"]) == [4, 5]
assert len(r["coverage"]["pairs"]["unreviewed"]) == 1
PY
call_audit report --expect "$token" <"$run/judgments.json" >"$tmp/report.md"
test -s "$tmp/report.md"
test -z "$(git status --short)"

if python3 -I -B "$audit" prepare a.md --from 6 --stop-at 2 >"$tmp/rejected" 2>&1; then exit 1; fi
TMPDIR="$PWD" call_audit prepare >"$tmp/readonly.json"
test -z "$(git status --short)"
printf 'a concurrent edit\n' >>a.md
if call_audit read --expect "$token" --file docs/a.md >"$tmp/rejected" 2>&1; then exit 1; fi
if call_audit report --expect "$token" <"$run/judgments.json" >"$tmp/result" 2>"$tmp/rejected"; then exit 1; fi
test ! -s "$tmp/result"
grep -Eq 'changed|CHANGED' "$tmp/rejected"
echo "PASS: external Markdown audit, scope, evidence, counts, coverage and changed-input refusal"
