#!/usr/bin/env bash
# catalog: tests — Active-day worktree cleanup (issue #2850) against a disposable repo, synthetic transcripts and a stubbed cwd census
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
python3 - "$ROOT" <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone

source = Path(sys.argv[1])
script = source / '.claude/scripts/stale-cleanup.sh'
real_git = shutil.which('git')
checks = 0


def verify(value, message):
    global checks
    if not value:
        raise SystemExit('FAIL: ' + message)
    checks += 1


with tempfile.TemporaryDirectory(prefix='active-days-test-') as directory:
    tmp = Path(directory).resolve()
    home, root, bin_dir = tmp / 'home', tmp / 'repo', tmp / 'bin'
    for p in (home, root, bin_dir):
        p.mkdir()
    census = tmp / 'census'
    census.write_text('')
    (bin_dir / 'lsof').write_text('#!/bin/sh\nprintf "p1\\nn%s\\n" "$ACTIVE_TEST_SAFE"\n'
                                  '[ -n "$ACTIVE_TEST_LSOF_WARN" ] && echo "lsof: WARNING: output information may be incomplete" >&2\n'
                                  'while read -r line; do [ -n "$line" ] && printf "p2\\nn%s\\n" "$line"; done < "$ACTIVE_TEST_CENSUS"\n')
    (bin_dir / 'lsof').chmod(0o755)
    env = dict(os.environ, HOME=str(home), TZ='UTC', GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull,
               ACTIVE_TEST_SAFE=str(tmp), ACTIVE_TEST_CENSUS=str(census),
               PATH=str(bin_dir) + os.pathsep + os.environ['PATH'])
    env.pop('CLAUDE_CONFIG_DIR', None)

    def git(*args, cwd=root):
        return subprocess.run([real_git, '-C', str(cwd), *args], env=env, text=True,
                              capture_output=True, check=True).stdout.strip()

    def day(n):  # fixture day n at noon UTC; "today" is day 40
        return datetime(2026, 11, 1, 12, tzinfo=timezone.utc) + timedelta(days=n)

    now = int(day(40).timestamp())

    def age(path, n):
        ts = day(n).timestamp()
        for here, dirs, files in os.walk(path):
            for name in dirs + files:
                os.utime(os.path.join(here, name), (ts, ts), follow_symlinks=False)
        os.utime(path, (ts, ts))

    git('init', '-q', '-b', 'main')
    git('config', 'user.email', 't@example.com')
    git('config', 'user.name', 'T')
    (root / '.gitignore').write_text('node_modules/\n.env\n')
    (root / 'a.txt').write_text('a\n')
    git('add', '.')
    git('commit', '-qm', 'init')
    wtdir = root / '.claude/worktrees'
    wtdir.mkdir(parents=True)
    (wtdir / 'lead-data-private').mkdir()  # plain folder, not a worktree
    (wtdir / 'lead-data-private/notes.txt').write_text('keep\n')

    names = ['old', 'recent', 'gap', 'dirty', 'envfile', 'live', 'lockheld', 'lockstale', 'cwdtouch']
    for name in names:
        git('worktree', 'add', '-q', '-b', 'b-' + name, str(wtdir / name))
        nm = wtdir / name / 'node_modules/pkg'
        nm.mkdir(parents=True)
        (nm / 'index.js').write_text('x\n')
    (wtdir / 'dirty/a.txt').write_text('changed\n')
    (wtdir / 'envfile/.env').write_text('SECRET=1\n')
    git('worktree', 'lock', '--reason', 'claude agent agent-x (pid %d)' % os.getpid(), str(wtdir / 'lockheld'))
    git('worktree', 'lock', '--reason', 'claude agent agent-y (pid 999999)', str(wtdir / 'lockstale'))
    common = root / '.git'
    for name in names:
        touched = {'recent': 33, 'gap': 22}.get(name, 5)
        age(wtdir / name, touched)
        age(common / 'worktrees' / name, touched)
        for sub in ('logs/refs/heads', 'refs/heads'):
            p = common / sub / ('b-' + name)
            if p.exists():
                os.utime(p, (day(touched).timestamp(),) * 2)
    # node_modules churn is not a touch.
    os.utime(wtdir / 'old/node_modules/pkg/index.js', (day(39).timestamp(),) * 2)

    # Active days: 10..19 (ten days), then idle 20..33, then 34..39 (six days).
    proj = home / '.claude/projects/-repo'
    proj.mkdir(parents=True)
    lines = []
    for n in list(range(10, 20)) + list(range(34, 40)):
        lines.append(json.dumps({'type': 'user', 'timestamp': day(n).strftime('%Y-%m-%dT%H:%M:%S.000Z'),
                                 'cwd': str(root)}))
    lines.append(json.dumps({'type': 'user', 'timestamp': day(38).strftime('%Y-%m-%dT%H:%M:%S.000Z'),
                             'cwd': str(wtdir / 'cwdtouch/sub')}))
    t = proj / 's1.jsonl'
    t.write_text('\n'.join(lines) + '\n')
    os.utime(t, (day(39).timestamp(),) * 2)
    census.write_text(str(wtdir / 'live/node_modules') + '\n')
    git('worktree', 'add', '-q', '-b', 'b-gone', str(wtdir / 'gone'))
    shutil.rmtree(wtdir / 'gone')  # a vanished checkout must not block the others

    def sweep(*args):
        run = subprocess.run(['bash', str(script), *args, '--root', str(root), '--json'], cwd=str(tmp), env=dict(env, STALE_CLEANUP_NOW=str(now)),
                             text=True, capture_output=True)
        return run.returncode, (json.loads(run.stdout) if run.stdout.strip().startswith('{') else run.stdout + run.stderr)

    index_before = (common / 'worktrees/old/index').stat().st_mtime
    rc, rep = sweep('--check', '--max-active-days', '7', '--any-state')
    verify((common / 'worktrees/old/index').stat().st_mtime == index_before, 'check never rewrites a worktree index')
    verify(isinstance(rep, dict), 'check emits JSON: %r' % (rep,))
    verify(rc == 1, 'check exits 1 with candidates, got %d' % rc)
    verify(rep['active_days_scan'] == 'complete', 'scan complete: %r' % rep)
    verify(rep['active_dates_total'] == 16, 'sixteen active dates, got %d' % rep['active_dates_total'])
    cand = {Path(r['path']).name: r for r in rep['active_day_candidates']}
    kept = {Path(r['path']).name: r['reason'] for r in rep['active_day_kept']}
    verify(set(cand) == {'old', 'lockstale'}, 'candidates are old+lockstale: %r / kept %r' % (sorted(cand), kept))
    verify(cand['old']['active_days'] == 16, 'idle days do not count: %r' % cand['old'])
    verify(cand['old']['last_touch_source'] != 'files' or cand['old']['last_touch'].startswith('2026-11-06'),
           'node_modules mtime ignored: %r' % cand['old'])
    verify(kept.get('recent', '').startswith('recent:6'), 'six active days keeps recent: %r' % kept)
    verify(kept.get('gap', '').startswith('recent:6'), 'idle gap does not age a worktree: %r' % kept)
    verify(kept.get('dirty') == 'uncommitted_tracked_changes', 'dirty kept')
    verify(kept.get('envfile') == 'protected_env_files', 'dotenv kept')
    verify(kept.get('live') == 'live_process', 'live cwd kept')
    verify(kept.get('lockheld') == 'locked', 'held lock kept')
    verify(kept.get('cwdtouch', '').startswith('recent:1'), 'transcript cwd counts as a touch: %r' % kept)
    verify(kept.get('repo') == 'main_worktree', 'main kept')
    verify(kept.get('gone') == 'prunable_registration', 'vanished checkout is kept, not fatal: %r' % kept)
    verify(not any('lead-data-private' in r['path'] for r in rep['active_day_kept'] + rep['active_day_candidates']),
           'plain folder never considered')
    verify((wtdir / 'old').is_dir(), 'check removes nothing')

    env['ACTIVE_TEST_LSOF_WARN'] = '1'
    rc, warned = sweep('--check', '--max-active-days', '7', '--any-state')
    env['ACTIVE_TEST_LSOF_WARN'] = ''
    verify(any(Path(r['path']).name == 'old' and r['reason'] == 'process_check_unknown' for r in warned['active_day_unknown'])
           and not warned['active_day_candidates'], 'an lsof warning makes the census unknown, never a pass')
    heads = {n: git('rev-parse', 'refs/heads/b-' + n) for n in names}
    rc, rep = sweep('--apply', '--max-active-days', '7', '--any-state')
    verify(rc == 0, 'apply exits 0, got %d: %r' % (rc, rep))
    outcomes = {Path(r['path']).name: r['outcome'] for r in rep['active_day_apply']}
    verify(outcomes == {'old': 'removed', 'lockstale': 'removed'}, 'outcomes %r %s' % (outcomes, json.dumps(rep)[:3000]))
    verify(not (wtdir / 'old').exists() and not (wtdir / 'lockstale').exists(), 'checkouts removed')
    listed = git('worktree', 'list', '--porcelain')
    verify(str(wtdir / 'old') not in listed, 'registration removed')
    verify(all(git('rev-parse', 'refs/heads/b-' + n) == heads[n] for n in names), 'branch refs untouched')
    verify((wtdir / 'lead-data-private/notes.txt').exists(), 'plain folder survives')
    for n in ('recent', 'gap', 'dirty', 'envfile', 'live', 'lockheld', 'cwdtouch'):
        verify((wtdir / n).is_dir(), n + ' survives apply')

    # A spent run budget during loading or detection is incomplete evidence too.
    env['STALE_CLEANUP_ACTIVE_BUDGET_SECS'] = '0.000001'
    rc, rep = sweep('--apply', '--max-active-days', '1', '--any-state')
    del env['STALE_CLEANUP_ACTIVE_BUDGET_SECS']
    verify(rc == 1 and isinstance(rep, dict) and rep['active_days_scan'] == 'incomplete' and rep['budget_exhausted'],
           'spent budget before detection -> incomplete, budget_exhausted: %r' % (rep if not isinstance(rep, dict) else rep.get('active_days_scan'),))
    verify(all(r['outcome'] != 'removed' for r in rep.get('active_day_apply', [])), 'spent budget removes nothing')
    verify((wtdir / 'recent').is_dir(), 'recent still present after spent budget')

    # A missing activity source is incomplete evidence: nothing is removed.
    shutil.move(str(home / '.claude/projects'), str(tmp / 'projects-away'))
    census.write_text('')
    rc, rep = sweep('--apply', '--max-active-days', '1', '--any-state')
    verify(rc == 1 and rep['active_days_scan'] == 'incomplete', 'missing transcripts -> incomplete')
    verify(all(r['outcome'] != 'removed' for r in rep.get('active_day_apply', [])), 'incomplete removes nothing')
    verify((wtdir / 'recent').is_dir(), 'recent still present')

    for bad in (['--check', '--max-active-days', '7'], ['--check', '--any-state'],
                ['--apply-finished', '--max-active-days', '7', '--any-state'],
                ['--check', '--max-active-days', '0', '--any-state'],
                ['--check', '--max-active-days', '18446744073709551617', '--any-state']):
        run = subprocess.run(['bash', str(script), *bad], cwd=str(root), env=env, capture_output=True)
        verify(run.returncode == 3, 'usage error for %r' % bad)

    # A cached run must not pin local dates to the timezone that wrote it.
    shutil.move(str(tmp / 'projects-away'), str(home / '.claude/projects'))
    probe = ("import sys,time,os; sys.path.insert(0, sys.argv[1]); import stale_cleanup_active_days as m; "
             "a = m.Activity(sys.argv[2], int(sys.argv[3]), sys.argv[4]).load(); print(min(a.dates))")
    cache = str(tmp / 'cache.json')
    def first_date(tz):
        return subprocess.run([sys.executable, '-c', probe, str(source / '.claude/scripts/lib'), str(home / '.claude/projects'),
                               str(now), cache], env=dict(env, TZ=tz), text=True, capture_output=True, check=True).stdout.strip()
    offset = subprocess.run([sys.executable, '-c', "import sys; sys.path.insert(0, sys.argv[1]); import stale_cleanup_active_days as m; "
                             "print(int(m.parse_ts(b'2026-11-26T02:00:00', b'+05:30')), int(m.parse_ts(b'2026-11-25T12:30:00', b'-08:00')))",
                             str(source / '.claude/scripts/lib')], env=env, text=True, capture_output=True, check=True).stdout.split()
    want = int(datetime(2026, 11, 25, 20, 30, tzinfo=timezone.utc).timestamp())
    verify(offset == [str(want), str(want)], 'explicit +HH:MM and -HH:MM offsets convert to the right UTC instant: %r' % offset)
    # A transcript line with an explicit offset lands on its UTC instant's local date.
    oproj = tmp / 'offset-projects/p'
    oproj.mkdir(parents=True)
    (oproj / 'o.jsonl').write_text(json.dumps({'type': 'user', 'timestamp': '2026-11-26T02:00:00+05:30', 'cwd': '/nowhere'}) + '\n')
    os.utime(oproj / 'o.jsonl', (datetime(2026, 11, 25, 20, 30, tzinfo=timezone.utc).timestamp(),) * 2)
    odates = subprocess.run([sys.executable, '-c', "import sys; sys.path.insert(0, sys.argv[1]); import stale_cleanup_active_days as m; "
                             "print(' '.join(sorted(m.Activity(sys.argv[2], int(sys.argv[3]), sys.argv[4]).load().dates)))",
                             str(source / '.claude/scripts/lib'), str(tmp / 'offset-projects'), str(now), str(tmp / 'offset-cache.json')],
                            env=dict(env, TZ='UTC'), text=True, capture_output=True, check=True).stdout.split()
    verify(odates == ['2026-11-25'], 'offset transcript fixture yields the UTC-derived active date: %r' % odates)
    # A deadline that passes mid-transcript stops the parse and marks history partial.
    spent = subprocess.run([sys.executable, '-c', "import sys, time; sys.path.insert(0, sys.argv[1]); import stale_cleanup_active_days as m; "
                            "a = m.Activity(sys.argv[2], int(sys.argv[3]), None, time.monotonic() - 1)\n"
                            "try:\n    a._scan_file(sys.argv[4], 0); print('parsed')\nexcept m.BudgetSpent:\n    print('spent')\n"
                            "print(sorted(set(m.Activity(sys.argv[2], int(sys.argv[3]), None, time.monotonic() - 1).load().errors)))",
                            str(source / '.claude/scripts/lib'), str(tmp / 'offset-projects'), str(now), str(oproj / 'o.jsonl')],
                           env=env, text=True, capture_output=True, check=True).stdout.split('\n')
    verify(spent[:2] == ['spent', "['run_budget_exhausted']"], 'budget expiry mid-scan stops parsing and marks history partial: %r' % spent)
    # Expiry after parsing has begun: the clock passes the deadline on the
    # line-2000 check inside a 5,000-line transcript.
    lproj = tmp / 'long-projects/p'
    lproj.mkdir(parents=True)
    line = json.dumps({'type': 'user', 'timestamp': day(30).strftime('%Y-%m-%dT%H:%M:%S.000Z'), 'cwd': '/nowhere'})
    (lproj / 'long.jsonl').write_text((line + '\n') * 5000)
    os.utime(lproj / 'long.jsonl', (day(30).timestamp(),) * 2)
    midscan = subprocess.run([sys.executable, '-c', "import sys; sys.path.insert(0, sys.argv[1]); import stale_cleanup_active_days as m\n"
                              "calls = []\n"
                              "def clock():\n    calls.append(1); return 0.0 if len(calls) <= 3 else 10.0\n"
                              "m.time.monotonic = clock\n"
                              "a = m.Activity(sys.argv[2], int(sys.argv[3]), None, 5.0).load()\n"
                              "print(len(calls), sorted(set(a.errors)), len(a.dates))",
                              str(source / '.claude/scripts/lib'), str(tmp / 'long-projects'), str(now)],
                             env=env, text=True, capture_output=True, check=True).stdout.split(' ', 1)
    verify(midscan[0] == '4' and midscan[1].startswith("['run_budget_exhausted'] 0"),
           'deadline passing mid-parse stops the scan with partial history and no dates: %r' % midscan)
    utc = first_date('UTC')
    verify(Path(cache).exists(), 'activity cache written')
    verify(first_date('XYZ-13') != utc and first_date('UTC') == utc, 'cached activity re-derives local dates per timezone')
print('stale-cleanup-active-days: %d checks passed' % checks)
PY
