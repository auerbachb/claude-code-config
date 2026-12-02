#!/usr/bin/env bash
# catalog: tests — 15-row board fixture: refill keeps merged members, one source line per row, cold and warm lookup counts
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
ROUND_TEST_SHELL="${ROUND_TEST_SHELL:-$BASH}" python3 - "$ROOT" "$@" <<'PY'
import json, os, re, shlex, subprocess, sys, tempfile, time, unittest
from pathlib import Path
ROOT = Path(sys.argv[1])
SHELL = os.environ['ROUND_TEST_SHELL']
REPO = 'auerbachb/claude-code-config'
NOW = '2026-09-02T18:38:00Z'
START = '2026-09-02T16:00:00Z'
MERGED_AT = '2026-09-02T17:00:00Z'
EST = 'Est: 60\u201390 min \u00b7 plan on 90'
READER = ROOT / '.claude/scripts/round-membership.sh'

def fence(source, name):
    with tempfile.NamedTemporaryFile('w', suffix='.md') as document:
        document.write(source)
        document.flush()
        return subprocess.check_output(
            [SHELL, '-c', 'source "$1"; extract_skill_bash "$2" "$3"', '--',
             str(ROOT / '.claude/scripts/tests/lib/skill-bash.sh'), document.name, name],
            text=True).rstrip('\n')

SUB = (ROOT / '.claude/skills/subagent/SKILL.md').read_text()
BOARD = (ROOT / '.claude/skills/board/SKILL.md').read_text()
WRITE = fence(SUB, 'subagent-step7-round-membership-write')
QUEUE = fence(BOARD, 'board-step3-queued-from-round')
TITLE = fence(BOARD, 'board-row-title')
ESTIMATE = fence(BOARD, 'board-row-estimate')
ET = fence(BOARD, 'board-row-et-clock')
ACTUAL = fence(BOARD, 'board-row-actual-cell')
CLOCK = fence(BOARD, 'board-row-clock')

def issues(block, values):
    pattern = r'(?m)^(\s*)ROUND_ISSUES=\(<[^\n]*\)$'
    out, n = re.subn(pattern, lambda m: m.group(1) + 'ROUND_ISSUES=(' + ' '.join(shlex.quote(v) for v in values) + ')', block)
    if n != 1:
        raise AssertionError('caller issue placeholder was not bound')
    return out

def split_row(line):
    cols, buf, i = [], [], 0
    while i < len(line):
        if line[i] == '\\' and i + 1 < len(line):
            buf.append(line[i + 1])
            i += 2
            continue
        if line[i] == '|':
            cols.append(''.join(buf).strip())
            buf = []
            i += 1
            continue
        buf.append(line[i])
        i += 1
    cols.append(''.join(buf).strip())
    if cols and cols[0] == '':
        cols = cols[1:]
    if cols and cols[-1] == '':
        cols = cols[:-1]
    return cols

class Render(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='board-render-')
        self.addCleanup(self.tmp.cleanup)
        home = Path(self.tmp.name)
        self.home = home
        (home / '.claude').mkdir()
        self.state = home / '.claude' / 'session-state.json'
        self.data = {'repos': {REPO: {'pipelines': {}, 'rounds': {}}}}
        self.state.write_text(json.dumps(self.data))
        self.real = ROOT / '.claude/scripts/session-state.sh'
        self.helper = home / 'state-wrapper.sh'
        self.helper.write_text('#!/usr/bin/env bash\nset -u\nexec "$REAL_STATE" "$@"\n')
        self.helper.chmod(0o700)
        self.meta = home / 'meta'
        self.gh_log = home / 'gh.log'
        self.fix = home / 'fix'
        self.fix.mkdir()
        bin_dir = home / 'bin'
        bin_dir.mkdir()
        (bin_dir / 'gh').write_text(
            '#!/bin/bash\n'
            'printf \'%s\\n\' "$*" >> "$GH_LOG"\n'
            'n=""\nprev=""\n'
            'for a in "$@"; do\n'
            '  if [[ "$prev" == view ]]; then n="$a"; fi\n'
            '  prev="$a"\n'
            'done\n'
            'if [[ "$*" == *body,labels* ]]; then\n'
            '  cat "$FIX/$n.estimate.json"\n'
            'else\n'
            '  cat "$FIX/$n.title"\n'
            'fi\n')
        (bin_dir / 'gh').chmod(0o700)
        long_title = '0123456789' * 4 + 'EXTRA'
        titles = {
            '1': 'alpha | beta',
            '2': 'a\\b',
            '3': 'has\nnewline',
            '4': long_title,
        }
        for n in range(1, 16):
            title = titles.get(str(n), 'issue %s title' % n)
            (self.fix / ('%s.title' % n)).write_text(title)
            if n == 6:
                body = 'no estimate here\n'
            else:
                body = '## Estimate\n%s\n' % EST
            (self.fix / ('%s.estimate.json' % n)).write_text(json.dumps({'body': body, 'labels': []}))
        self.env = os.environ.copy()
        self.env.update(
            HOME=str(home),
            SESSION_STATE_SH=str(self.helper),
            REAL_STATE=str(self.real),
            REPO_KEY=REPO,
            CLAUDE_SESSION_ID='sess-a',
            BOARD_META_DIR=str(self.meta),
            BOARD_META_CACHE_SH=str(ROOT / '.claude/scripts/board-meta-cache.sh'),
            ESTIMATE_RESOLVE_SH=str(ROOT / '.claude/scripts/estimate-resolve.sh'),
            OVERRUN_CHECK_SH=str(ROOT / '.claude/scripts/overrun-check.sh'),
            GH_LOG=str(self.gh_log),
            FIX=str(self.fix),
            PATH=str(bin_dir) + os.pathsep + self.env.get('PATH', ''),
            BOARD_NOW=NOW,
            ROUND_SCOPE='own',
            ROUND_SESSION='sess-a',
            ROW_REPO=REPO,
        )

    def write_round(self, members, mode):
        env = self.env.copy()
        env['ROUND_MODE'] = mode
        block = issues(WRITE, [str(n) for n in members])
        return subprocess.run([SHELL, '-u', '-c', block], cwd=ROOT, env=env, capture_output=True, text=True, timeout=20)

    def round_record(self):
        return json.loads(self.state.read_text())['repos'][REPO]['rounds']['sess-a']

    def render_rows(self):
        record = self.round_record()
        members = record['members']
        pipelines = {}
        rows = []
        for n in range(1, 12):
            pipelines[str(n)] = {'started_at': START}
            if 7 <= n <= 11:
                pipelines[str(n)]['pr'] = 1000 + n
                pipelines[str(n)]['state'] = 'MERGED'
        queued = subprocess.run(
            [SHELL, '-u', '-c', QUEUE + '\nprintf "%s" "$QUEUED_ISSUES"'],
            cwd=ROOT, env=dict(self.env, ROW_ROUND_MEMBERS=json.dumps(members),
                               ROW_PIPELINES=json.dumps(pipelines),
                               ROW_ROUND_PLANNED=json.dumps(['1', '12']),
                               ROW_RUNNING_IDS=json.dumps([str(n) for n in range(1, 7)])),
            capture_output=True, text=True, timeout=20)
        self.assertEqual(queued.returncode, 0, queued.stderr)
        queued_ids = [line for line in queued.stdout.splitlines() if line]
        started = [n for n in members if n in pipelines]
        ordered = started + queued_ids
        self.assertEqual(len(ordered), 15)
        self.assertEqual(len(set(ordered)), 15)
        script = (
            'DELIVERED_CELLS=()\nDELIVERED_REPOS=()\nDELIVERED_APPROX=()\n'
            + TITLE + '\n' + ESTIMATE + '\n' + ET + '\n' + ACTUAL + '\n' + CLOCK + '\n'
            + 'printf \'%s\\n\' "$CELL_SCOPE" "$EST_CELL" "$CELL_START" "$CELL_END" "$CELL_REMAINING" "$ROW_STATUS"\n'
        )
        lines = []
        for n in ordered:
            if n in queued_ids and n not in pipelines:
                status, started_at, merged_at, recorded = 'queued', '', '', ''
            elif 7 <= int(n) <= 11:
                status, started_at, merged_at, recorded = 'merged', START, MERGED_AT, START
            elif n == '1':
                status, started_at, merged_at, recorded = 'Phase A', START, '', START
            elif n == '2':
                status, started_at, merged_at, recorded = 'Phase A (unconfirmed)', START, '', START
            elif n == '6':
                status, started_at, merged_at, recorded = 'Phase B', START, '', START
            else:
                status, started_at, merged_at, recorded = 'Phase B', START, '', START
            env = self.env.copy()
            env.update(
                ROW_ISSUE=n, ROW_STATUS=status, STARTED_AT=started_at, MERGED_AT=merged_at,
                RECORDED_START=recorded, ROUND_DISPATCHED_AT=record['dispatched_at'],
                DELIVERED_APPROX_FLAG='false')
            proc = subprocess.run([SHELL, '-u', '-c', script], cwd=ROOT, env=env, capture_output=True, text=True, timeout=20)
            self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
            cells = proc.stdout.splitlines()
            self.assertEqual(len(cells), 6, proc.stdout)
            scope, est, start, end, remaining, got_status = cells
            # Test-local assembly. Model is a constant here; the model fence is not this issue's contract.
            model = '—' if status == 'queued' else 'Sonnet'
            line = '| #%s | %s | %s | %s | %s | %s | %s | %s |' % (n, scope, got_status, model, est, start, end, remaining)
            self.assertNotIn('\n', line)
            rows.append((n, status, line, scope, est, start, end, remaining))
        return rows, queued_ids

    def test_fifteen_row_round_survives_refill_and_caches_lookups(self):
        first = self.write_round(list(range(1, 12)), 'new')
        self.assertEqual(first.returncode, 0, first.stderr)
        data = json.loads(self.state.read_text())
        for n in range(7, 12):
            data['repos'][REPO]['pipelines'][str(n)] = {'pr': 1000 + n, 'state': 'MERGED', 'started_at': START}
        self.state.write_text(json.dumps(data))
        second = self.write_round([12, 13, 14, 15], 'extend')
        self.assertEqual(second.returncode, 0, second.stderr)
        members = self.round_record()['members']
        self.assertEqual(members, [str(n) for n in range(1, 16)])
        for n in range(7, 12):
            self.assertIn(str(n), members)
        self.gh_log.write_text('')
        started = time.monotonic()
        rows, queued_ids = self.render_rows()
        cold = time.monotonic() - started
        cold_calls = len(self.gh_log.read_text().splitlines())
        self.assertEqual(queued_ids, ['12', '13', '14', '15'])
        self.assertEqual(cold_calls, 30, 'cold render is one title and one estimate lookup per row')
        started = time.monotonic()
        warm, _queued = self.render_rows()
        warm_s = time.monotonic() - started
        warm_calls = len(self.gh_log.read_text().splitlines())
        self.assertEqual(warm_calls, cold_calls, 'warm render does no title or estimate lookup')
        self.assertEqual([row[0] for row in warm], [row[0] for row in rows])
        header = '| Issue | Scope | Status | Model | Est | Start (ET) | Projected end (ET) | Remaining |'
        self.assertEqual(len(split_row(header)), 8)
        running = merged = queued = 0
        for n, status, line, scope, est, start, end, remaining in rows:
            cols = split_row(line)
            self.assertEqual(len(cols), 8, line)
            self.assertEqual(cols[0], '#' + n)
            if n == '1':
                self.assertEqual(cols[1], 'alpha | beta')
                self.assertIn('\\|', scope)
            if n == '2':
                self.assertEqual(cols[1], 'a\\b')
            if n == '3':
                self.assertEqual(cols[1], 'has newline')
                self.assertNotIn('\n', scope)
            if n == '4':
                self.assertEqual(cols[1], '0123456789' * 4)
                self.assertEqual(len(cols[1]), 40)
            if status == 'queued':
                queued += 1
                self.assertEqual(start, '—')
                self.assertEqual(end, '—')
                self.assertEqual(remaining, '—')
            elif status == 'merged':
                merged += 1
                self.assertNotEqual(start, '—')
                self.assertNotEqual(end, '—')
                self.assertIn('plan', remaining)
            else:
                running += 1
                self.assertNotEqual(start, '—')
            if n == '6':
                self.assertEqual(est, 'unestimated')
                self.assertEqual(end, '—')
            elif status != 'queued':
                self.assertIn('plan on 90', est)
        self.assertEqual((running, merged, queued), (6, 5, 4))
        # Harness-with-stubs times, not live GitHub latency.
        print('HARNESS_COLD_S=%.3f HARNESS_WARM_S=%.3f cold_gh=%d warm_gh=%d (harness-with-stubs, not live latency)' % (cold, warm_s, cold_calls, warm_calls - cold_calls))

if __name__ == '__main__':
    unittest.main(argv=[sys.argv[0], *sys.argv[2:]], verbosity=2)
PY
