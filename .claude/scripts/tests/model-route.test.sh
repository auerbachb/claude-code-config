#!/usr/bin/env bash
# Tests actual routing CLI decisions across multi-attempt recovery and safety boundaries.
# catalog: tests — Multi-attempt cheap retries, diagnosed escalation, caller wiring and eligibility boundaries for model-route.sh
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
python3 - "$ROOT" <<'PY'
import copy
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

root = Path(sys.argv[1])
script = root / '.claude/scripts/model-route.sh'
report = []
base = {
    'task': 'fixture-task', 'phase': 'A', 'tier': 'Light', 'launch_allowed': True,
    'permissions_preserved': True, 'attempts': [],
    'runtime': {'version':'2.1.312', 'model_override_forced':False},
    'models': [dict(model=m, available=True, capable=True, budget_allowed=True,
                    reserve_allowed=True, evidence='fixture/runtime.json')
               for m in ['haiku', 'sonnet', 'opus', 'fable']],
}


def attempt(n, **changes):
    row = dict(id=f'a{n}', model='haiku', outcome='failed', bug='precedence',
               signature='wrong-precedence', approach=f'approach-{n}',
               method_fingerprint=hashlib.sha256(f'normalized-method-{n}'.encode()).hexdigest(),
               method_evidence=f'fixture/method-{n}.json',
               evidence=[f'fixture/check-{n}.json'], new_evidence=[],
               remaining_blocker='precedence still fails', cost_usd=None,
               elapsed_seconds=None, review_rounds=0, ci_reruns=0)
    row.update(changes)
    return row


with tempfile.TemporaryDirectory() as tmp:
    request = Path(tmp) / 'request.json'

    def check(name, data, action, model=None, code=0, fallback=None, gaps=None, reason=None):
        request.write_text(json.dumps(data), encoding="utf-8")
        started = time.monotonic()
        run = subprocess.run([str(script), '--input', str(request)], capture_output=True, text=True)
        measured = time.monotonic() - started
        result = json.loads(run.stdout)
        assert run.returncode == code, (name, run.returncode, result, run.stderr)
        assert result['action'] == action, (name, result)
        assert result['model'] == model, (name, result)
        if action != 'invalid':
            assert isinstance(result['capability_fallback'], list) and isinstance(result['capability_gaps'], list), (name, result)
        if fallback is not None:
            assert action != 'invalid', (name, result)
            assert [(n['model'], n['basis']) for n in result['capability_fallback']] == fallback, (name, result)
        if gaps is not None:
            assert [(n['model'], n['kind']) for n in result['capability_gaps']] == gaps, (name, result)
        if reason is not None:
            assert all(part in result['reason'] for part in reason), (name, result)
        report.append(dict(scenario=name, passed=True, action=action, model=model,
                           router_elapsed_seconds=round(measured, 6), metrics=result.get('metrics')))
        return result

    check('cheap initial worker', base, 'start', 'haiku')
    data = copy.deepcopy(base)
    data['current_model'] = 'haiku'
    data['attempts'] = [attempt(1)]
    check('one wrong answer retains cheap model', data, 'retry', 'haiku')
    # More than any customary retry cap: each attempt discovers a distinct fact.
    data['attempts'] = [attempt(n, new_evidence=[f'fixture/discovery-{n}.json']) for n in range(1, 21)]
    check('twenty useful failed attempts stay cheap', data, 'retry', 'haiku')
    data['attempts'].append(attempt(21, outcome='complete'))
    complete = check('cheap completion after useful failures', data, 'complete')
    assert complete['metrics']['failed_attempts'] == 20
    assert complete['metrics']['total_cost_usd'] is None
    assert complete['metrics']['total_elapsed_seconds'] is None
    data['attempts'] = [attempt(1), attempt(2)]
    check('loop requires diagnosis not immediate upgrade', data, 'diagnose', 'haiku', 3)
    data['diagnosis'] = dict(model='haiku', kind='stuck_bug', attempt_ids=['a1', 'a2'],
                             evidence=['fixture/diagnosis.json'], approaches_verified=True,
                             why_more_retries_unlikely='Two distinct precedence approaches failed without new evidence.')
    check('diagnosed unresolved bug steps only this phase', data, 'escalate', 'sonnet')
    other = copy.deepcopy(base)
    other['task'] = 'unrelated-task'
    other['phase'] = 'B'
    check('unrelated work remains cheap', other, 'start', 'haiku')
    data['attempts'][1]['approach'] = 'Rewording the same approach'
    data['attempts'][1]['method_fingerprint'] = data['attempts'][0]['method_fingerprint']
    check('reworded method is not a meaningfully different approach', data, 'diagnose', 'haiku', 3)
    data['attempts'] = [attempt(1), attempt(2)]
    data['diagnosis']['approaches_verified'] = False
    check('method hashes require diagnostic verification', data, 'diagnose', 'haiku', 3)
    data['diagnosis']['approaches_verified'] = True
    data['attempts'][1].pop('method_evidence')
    check('missing actual method evidence remains diagnosis', data, 'diagnose', 'haiku', 3)
    data['attempts'] = [attempt(1, poor_patch=True, review_rounds=1),
                        attempt(2, poor_patch=True, ci_reruns=1, signature='different-defect')]
    data['diagnosis']['kind'] = 'poor_patch_churn'
    check('documented repeated poor patch review and CI churn', data, 'escalate', 'sonnet')
    data['owner_model'] = 'haiku'
    check('owner pin needs owner escalation decision', data, 'owner_decision', 'haiku', 3)
    data.pop('owner_model')
    data['models'][1]['available'] = False
    check('next suitable tier skips unavailable model', data, 'escalate', 'opus')
    data['models'][2]['budget_allowed'] = False
    check('escalation never purchases a blocked tier', data, 'blocked', code=3)
    data = copy.deepcopy(base)
    data['models'][0]['available'] = False
    check('initial unavailable cheapest tier', data, 'start', 'sonnet')
    data['models'][1]['capable'] = False
    data['models'][1]['capability_gap'] = dict(kind='context', detail='needs the unattended phase brief',
                                               evidence='fixture/context-gap.json')
    check('required context or tool support filters candidate', data, 'start', 'opus',
          fallback=[], gaps=[('sonnet', 'context')])
    data['owner_model'] = 'haiku'
    check('unavailable owner pin never substituted', data, 'blocked', code=3)
    data['owner_model'] = 'opus'
    check('explicit available owner choice preserved', data, 'start', 'opus')
    data['owner_model'] = 'fable'
    check('explicit owner choice outside unattended ladder', data, 'start', 'fable')
    data = copy.deepcopy(base)
    for row in data['models']:
        row['reserve_allowed'] = False
    check('provider reserve blocks every tier', data, 'blocked', code=3)
    data = copy.deepcopy(base)
    data['launch_allowed'] = False
    check('paused deadline or capacity gate never bypassed', data, 'blocked', code=3)
    data = copy.deepcopy(base)
    data['permissions_preserved'] = False
    check('permission change is not routing authority', data, 'blocked', code=3)
    data = copy.deepcopy(base)
    for row in data['models']:
        row.pop('capable')
    check('unknown capability is not available', data, 'blocked', code=3)

    # Capability basis: capable:false is honoured; a valid capability_gap records a concrete missing requirement.
    GAP = dict(kind='tool', detail='needs the repo-local MCP tool', evidence='fixture/tool-gap.json')

    def row_of(d, model):
        return next(r for r in d['models'] if r['model'] == model)

    data = copy.deepcopy(base)
    row_of(data, 'haiku')['capable'] = False
    # Issue #2449: a capable:false judgment is honoured without a gap and kept as a recorded note.
    result = check('capable false without basis is honoured as caller judgment', data, 'start', 'sonnet',
                   fallback=[('haiku', 'missing')], gaps=[],
                   reason=['haiku skipped on caller judgment', 'basis missing'])
    assert result['recommended_model'] == 'sonnet' and result['choice'] is None, result
    data = copy.deepcopy(base)
    row_of(data, 'haiku')['capable'] = False
    row_of(data, 'haiku')['capability_gap'] = GAP
    check('documented haiku gap allows the step-up', data, 'start', 'sonnet',
          fallback=[], gaps=[('haiku', 'tool')], reason=['skipped for accepted tool capability gap'])
    for label, gap in [
            ('invalid kind', dict(GAP, kind='network')),
            ('blank detail', dict(GAP, detail='   ')),
            ('blank evidence', dict(GAP, evidence='')),
            ('non-object gap', 'tool')]:
        data = copy.deepcopy(base)
        row_of(data, 'haiku')['capable'] = False
        row_of(data, 'haiku')['capability_gap'] = gap
        check('malformed basis (' + label + ') still honours the judgment', data, 'start', 'sonnet',
              fallback=[('haiku', 'malformed')], gaps=[])
    data = copy.deepcopy(base)
    row_of(data, 'haiku')['capable'] = False
    row_of(data, 'haiku')['available'] = False
    check('unavailable haiku with capable false is ineligible without a note', data, 'start', 'sonnet',
          fallback=[], gaps=[])
    data = copy.deepcopy(base)
    row_of(data, 'haiku')['capable'] = True
    row_of(data, 'haiku')['capability_gap'] = GAP
    check('capable true ignores a stray gap', data, 'start', 'haiku', fallback=[], gaps=[])
    data = copy.deepcopy(base)
    for model in ('haiku', 'sonnet'):
        row_of(data, model)['capable'] = False
        row_of(data, model)['capability_gap'] = dict(GAP)
    check('two documented gaps climb to opus with both recorded', data, 'start', 'opus',
          fallback=[], gaps=[('haiku', 'tool'), ('sonnet', 'tool')])
    data = copy.deepcopy(base)
    for model in ('haiku', 'sonnet', 'opus'):
        row_of(data, model)['capable'] = False
    check('every tier judged unsuitable blocks and names each', data, 'blocked', code=3,
          fallback=[('haiku', 'missing'), ('sonnet', 'missing'), ('opus', 'missing')], gaps=[])
    data = copy.deepcopy(base)
    for model in ('haiku', 'sonnet', 'opus'):
        row_of(data, model)['capable'] = False
        row_of(data, model)['capability_gap'] = dict(GAP)
    check('every tier documented as incapable blocks', data, 'blocked', code=3,
          fallback=[], gaps=[('haiku', 'tool'), ('sonnet', 'tool'), ('opus', 'tool')])
    data = copy.deepcopy(base)
    data['submission'] = dict(local_checks_passed=True, distinct_changes=True, batched=True)
    row_of(data, 'haiku')['capable'] = False
    result = check('judged tier keeps submission guard usable', data, 'start', 'sonnet',
                   fallback=[('haiku', 'missing')], gaps=[])
    assert result['submission_allowed'] is True
    data = copy.deepcopy(base)
    data['current_model'] = 'haiku'
    data['attempts'] = [attempt(1), attempt(2)]
    row_of(data, 'sonnet')['capable'] = False
    data['diagnosis'] = dict(model='haiku', kind='stuck_bug', attempt_ids=['a1', 'a2'],
                             evidence=['fixture/diagnosis.json'], approaches_verified=True,
                             why_more_retries_unlikely='Two distinct precedence approaches failed without new evidence.')
    check('escalation skips a sonnet judged unsuitable', data, 'escalate', 'opus',
          fallback=[('sonnet', 'missing')], gaps=[], reason=['sonnet skipped on caller judgment'])
    row_of(data, 'sonnet')['capability_gap'] = dict(GAP)
    check('escalation with sonnet gap skips to opus', data, 'escalate', 'opus',
          fallback=[], gaps=[('sonnet', 'tool')])
    # A current tier judged unsuitable moves up after ONE failure, with no diagnosis required.
    data = copy.deepcopy(base)
    data['current_model'] = 'haiku'
    data['attempts'] = [attempt(1)]
    row_of(data, 'haiku')['capable'] = False
    result = check('current tier judged unsuitable moves up without diagnosis', data, 'escalate', 'sonnet',
                   fallback=[('haiku', 'missing')], gaps=[], reason=['Caller judged haiku unsuitable'])
    assert result['reason'].endswith('haiku skipped on caller judgment (capable:false, basis missing).'), result
    row_of(data, 'sonnet')['available'] = False
    row_of(data, 'opus')['available'] = False
    check('judged current tier with nothing above blocks and names it', data, 'blocked', code=3,
          fallback=[('haiku', 'missing')], gaps=[], reason=['no eligible tier is above it'])
    data = copy.deepcopy(base)
    data['owner_model'] = 'opus'
    row_of(data, 'opus')['capable'] = False
    result = check('owner pin keeps a judged tier and records the note', data, 'start', 'opus',
                   fallback=[('opus', 'missing')], gaps=[])
    assert result['reason'].endswith('Owner pin kept opus despite capable:false (basis missing).'), result
    row_of(data, 'opus')['capability_gap'] = dict(GAP)
    check('owner pin with documented gap is blocked', data, 'blocked', code=3, fallback=[], gaps=[('opus', 'tool')],
          reason=['blocked by accepted tool capability gap', 'never substitute silently'])

    # Issue #2449: the table recommends, the launching thread decides with a one-line reason.
    WHY = 'design-heavy refactor across three modules'
    data = copy.deepcopy(base)
    data.update(mode='cheap', tier='Heavy', parent_choice=dict(model='sonnet', reason=WHY))
    result = check('parent picks sonnet over the cheap heavy recommendation', data, 'start', 'sonnet',
                   reason=['Parent choice sonnet', 'recommended haiku', WHY])
    assert result['recommended_model'] == 'haiku', result
    assert result['choice'] == dict(by='parent', model='sonnet', reason=WHY, applied=True), result
    for label, bad in [('no reason', dict(model='sonnet')), ('blank reason', dict(model='sonnet', reason='  ')),
                       ('multi-line reason', dict(model='sonnet', reason='one\ntwo')),
                       ('reason wrapped in line breaks', dict(model='sonnet', reason='\nuse sonnet\n')),
                       ('reason with a trailing line break', dict(model='sonnet', reason='use sonnet\n')),
                       ('unknown model', dict(model='gpt', reason=WHY))]:
        data['parent_choice'] = bad
        refused = check('parent choice refused: ' + label, data, 'invalid', code=2)
        assert 'parent_choice' in refused['error'], refused
    data['parent_choice'] = dict(model='sonnet')
    request.write_text(json.dumps(data), encoding='utf-8')
    refused = json.loads(subprocess.run([str(script), '--input', str(request)], capture_output=True, text=True).stdout)
    assert 'reason is required' in refused['error'], refused
    data = copy.deepcopy(base)
    data.update(tier='Heavy', parent_choice=dict(model='haiku', reason='mechanical rename only'))
    result = check('parent may choose lower than the recommendation', data, 'start', 'haiku',
                   reason=['recommended opus'])
    assert result['recommended_model'] == 'opus', result
    data = copy.deepcopy(base)
    data.update(current_model='haiku', attempts=[attempt(1)],
                parent_choice=dict(model='sonnet', reason='first patch misread the parser contract'))
    result = check('parent moves a retry after one failure in default mode', data, 'escalate', 'sonnet',
                   reason=['recommended haiku', 'router action retry'])
    assert result['recommended_model'] == 'haiku', result
    data['parent_choice']['model'] = 'haiku'
    check('parent may keep the current model with a reason', data, 'retry', 'haiku')
    data = copy.deepcopy(base)
    data.update(current_model='haiku', attempts=[attempt(1), attempt(2)])
    check('failure threshold still forces reconsideration', data, 'diagnose', 'haiku', 3)
    data['parent_choice'] = dict(model='opus', reason='two equivalent failures; reconsidered')
    result = check('reconsideration at the threshold may move with a reason', data, 'escalate', 'opus',
                   reason=['router action diagnose'])
    assert result['recommended_model'] is None, result
    data = copy.deepcopy(base)
    data.update(owner_model='opus', parent_choice=dict(model='haiku', reason='cheaper is enough'))
    result = check('owner pin wins over a conflicting parent choice', data, 'start', 'opus',
                   reason=['Owner pin wins over the parent choice of haiku'])
    assert result['choice']['applied'] is False, result
    data = copy.deepcopy(base)
    data.update(mode='cheap', parent_choice=dict(model='fable', reason='hardest bug in the repo'))
    check('parent cannot pick fable outside speed mode', data, 'blocked', code=3,
          reason=['owner choice outside speed mode'])
    data['mode'] = 'speed'
    check('parent may pick fable in speed mode', data, 'start', 'fable')
    data = copy.deepcopy(base)
    data['parent_choice'] = dict(model='sonnet', reason=WHY)
    row_of(data, 'sonnet')['budget_allowed'] = False
    check('parent choice never buys a budget-blocked tier', data, 'blocked', code=3, reason=['never substitute'])
    row_of(data, 'sonnet')['budget_allowed'] = True
    row_of(data, 'sonnet')['capable'] = False
    row_of(data, 'sonnet')['capability_gap'] = dict(GAP)
    check('parent choice cannot override a documented gap', data, 'blocked', code=3, gaps=[('sonnet', 'tool')])
    data = copy.deepcopy(base)
    data.update(current_model='haiku', attempts=[attempt(1)])
    row_of(data, 'haiku')['capable'] = False
    row_of(data, 'haiku')['capability_gap'] = dict(GAP)
    check('current tier with a documented gap blocks without a choice', data, 'blocked', code=3,
          gaps=[('haiku', 'tool')])
    data['parent_choice'] = dict(model='sonnet', reason='haiku lacks the required tool')
    check('a reasoned parent choice moves off a current tier with a documented gap', data, 'escalate', 'sonnet',
          gaps=[('haiku', 'tool')])
    data = copy.deepcopy(base)
    data.update(launch_allowed=False, parent_choice=dict(model='sonnet', reason=WHY))
    check('parent choice never bypasses launch gates', data, 'blocked', code=3)
    data = copy.deepcopy(base)
    data.update(current_model='haiku', parent_choice=dict(model='sonnet', reason=WHY),
                attempts=[dict(id='wait-1', model='haiku', outcome='waiting',
                               evidence=['fixture/pending-review.json'], next_action='await reviewer')])
    check('parent choice does not wake an unchanged wait', data, 'wait', code=3)
    row_of(data, 'haiku')['available'] = False
    check('unchanged wait holds even when the current model is ineligible', data, 'wait', code=3)
    data = copy.deepcopy(base)
    data.update(mode='cheap', parent_choice=dict(model='opus', reason=WHY))
    row_of(data, 'haiku')['capable'] = False
    row_of(data, 'haiku')['capability_gap'] = dict(GAP)
    row_of(data, 'sonnet')['capable'] = False
    result = check('parent choice keeps the baseline exclusion evidence', data, 'start', 'opus',
                   fallback=[('sonnet', 'missing')], gaps=[('haiku', 'tool')],
                   reason=['haiku skipped for accepted tool capability gap', 'sonnet skipped on caller judgment'])
    assert result['recommended_model'] == 'opus', result
    data = copy.deepcopy(base)
    result = check('unknown local checks cannot submit', data, 'start', 'haiku')
    assert result['submission_allowed'] is False
    data['submission'] = dict(local_checks_passed=True, distinct_changes=True, batched=True)
    result = check('checked changed batched patch can submit', data, 'start', 'haiku')
    assert result['submission_allowed'] is True
    data['submission']['distinct_changes'] = False
    result = check('unchanged push blocked while local retries allowed', data, 'start', 'haiku')
    assert result['submission_allowed'] is False
    data['current_model'] = 'haiku'
    data['attempts'] = [attempt(1, cost_usd=0.02, elapsed_seconds=4), attempt(2)]
    result = check('partial cost not a complete spend total', data, 'diagnose', 'haiku', 3)
    assert result['metrics']['known_cost_usd'] == 0.02
    assert result['metrics']['total_cost_usd'] is None
    data['attempts'][1].update(cost_usd=0.03, elapsed_seconds=6)
    result = check('actual recorded totals retained', data, 'diagnose', 'haiku', 3)
    assert abs(result['metrics']['total_cost_usd'] - 0.05) < 1e-10
    assert result['metrics']['total_elapsed_seconds'] == 10
    data['attempts'][1]['model'] = 'sonnet'
    check('history model mismatch fails validation', data, 'invalid', code=2)
    data['current_model'] = 'sonnet'
    check('fresh higher tier does not inherit cheap-tier loop', data, 'retry', 'sonnet')
    data['attempts'][1]['cost_usd'] = '0'
    check('string spend not silently coerced to zero', data, 'invalid', code=2)
    data = copy.deepcopy(base)
    data['current_model'] = 'haiku'
    data['attempts'] = [attempt(1, outcome='progress')]
    check('asserted progress requires new evidence', data, 'invalid', code=2)
    data['attempts'][0]['new_evidence'] = ['fixture/new-cause.json']
    check('documented progress retains cheap model', data, 'retry', 'haiku')
    gapped = copy.deepcopy(data)
    row_of(gapped, 'haiku')['capable'] = False
    row_of(gapped, 'haiku')['capability_gap'] = dict(GAP)
    check('retry on a tier with a valid gap blocks instead of moving', gapped, 'blocked', code=3,
          gaps=[('haiku', 'tool')], reason=['blocked by accepted tool capability gap'])
    data['attempts'][0]['cost_usd'] = float('nan')
    check('nonfinite spend never becomes known', data, 'invalid', code=2)
    data = copy.deepcopy(base)
    data['current_model'] = 'opus'
    check('old premium default is not retry history', data, 'invalid', code=2)
    data['current_model'] = 'fable'
    data['attempts'] = [attempt(1, model='fable')]
    check('owner-only tier never loses its explicit pin', data, 'blocked', code=3)
    data['attempts'][0]['cost_usd'] = 10 ** 1000
    check('overflowing JSON integer returns structured invalid', data, 'invalid', code=2)
    data = copy.deepcopy(base)
    data['runtime']['version'] = '2.1.250'
    check('legacy runtime cannot override recorded cheap route', data, 'blocked', code=3)
    data['runtime']['version'] = '2.1.312'
    data['runtime']['model_override_forced'] = True
    check('forced runtime model choice is not silently cleared', data, 'blocked', code=3)
    data.pop('runtime')
    check('unknown runtime precedence cannot launch', data, 'blocked', code=3)
    data = copy.deepcopy(base)
    data['current_model'] = 'haiku'
    data['attempts'] = [dict(id='wait-1', model='haiku', outcome='waiting',
                             evidence=['fixture/pending-review.json'], next_action='await changed reviewer state')]
    check('truthful unchanged waiting does not invoke model', data, 'wait', code=3)
    data['wake_evidence'] = ['fixture/new-review.json']
    check('changed evidence resumes waiting task on cheap model', data, 'retry', 'haiku')
    data['attempts'] = [dict(id='exhaust-1', model='haiku', outcome='exhaustion',
                             evidence=['fixture/valid-handoff.json'], next_action='resume preserved investigation')]
    check('exhaustion is not a quality failure', data, 'retry', 'haiku')

    # Run mode x issue tier: starting model with every tier available (fable included, never a start).
    START = {
        ('default', 'Light'): 'haiku', ('default', 'Standard'): 'sonnet', ('default', 'Heavy'): 'opus',
        ('speed', 'Light'): 'sonnet', ('speed', 'Standard'): 'opus', ('speed', 'Heavy'): 'opus',
        ('cheap', 'Light'): 'haiku', ('cheap', 'Standard'): 'haiku', ('cheap', 'Heavy'): 'haiku',
    }
    for (mode, tier), expected in START.items():
        data = copy.deepcopy(base)
        data.update(mode=mode, tier=tier)
        result = check(f'{mode} mode {tier} starts on {expected}', data, 'start', expected)
        assert result['mode'] == mode and result['tier'] == tier, result
    data = copy.deepcopy(base)
    data['tier'] = 'Heavy'
    check('absent mode reads as default', data, 'start', 'opus', reason=['default mode'])
    data['mode'] = 'turbo'
    assert check('unknown mode reads as default', data, 'start', 'opus')['mode'] == 'default'
    # An unresolved tier (no tier key, or null) routes as Standard and the reason says so.
    no_tier = copy.deepcopy(base)
    del no_tier['tier']
    assert check('no tier routes as standard', no_tier, 'start', 'sonnet',
                 reason=['Tier unresolved; routed as Standard'])['tier'] == 'Standard'
    null_tier = copy.deepcopy(base)
    null_tier.update(mode='speed', tier=None)
    check('null speed tier routes as standard on opus', null_tier, 'start', 'opus',
          reason=['Tier unresolved; routed as Standard'])
    check('supplied tier names no unresolved note', copy.deepcopy(base), 'start', 'haiku', reason=[])
    data = copy.deepcopy(base)
    data['tier'] = 'Huge'
    check('unrecognized tier is invalid', data, 'invalid', code=2)
    # Fable is never a starting tier in any mode: speed Heavy starts on opus even with fable
    # available, and an unavailable opus falls back to sonnet (never fable) with a note.
    data = copy.deepcopy(base)
    data.update(mode='speed', tier='Heavy')
    check('speed heavy with fable available starts on opus', data, 'start', 'opus')
    next(r for r in data['models'] if r['model'] == 'opus')['available'] = False
    check('speed opus unavailable falls back to sonnet and says so', data, 'start', 'sonnet',
          reason=['preferred opus unavailable', 'started on sonnet'])
    # Owner pins win in every mode; an unavailable pin still blocks in every mode.
    for mode in ('default', 'speed', 'cheap'):
        data = copy.deepcopy(base)
        data.update(mode=mode, tier='Heavy', owner_model='haiku')
        check(f'{mode} owner pin overrides mode', data, 'start', 'haiku')
        next(r for r in data['models'] if r['model'] == 'haiku')['available'] = False
        check(f'{mode} unavailable owner pin blocks', data, 'blocked', code=3)
    # Speed escalates after one failure without new evidence; default and cheap do not.
    for mode, action, model in (('speed', 'escalate', 'opus'), ('default', 'retry', 'sonnet'),
                                ('cheap', 'retry', 'sonnet')):
        data = copy.deepcopy(base)
        data.update(mode=mode, current_model='sonnet', attempts=[attempt(1, model='sonnet')])
        check(f'{mode} one failed attempt', data, action, model)
    # Two equivalent failures: diagnosis is still required in default and cheap; speed moves up.
    two = copy.deepcopy(base)
    two.update(current_model='sonnet', attempts=[attempt(1, model='sonnet'), attempt(2, model='sonnet')])
    for mode in ('default', 'cheap'):
        data = copy.deepcopy(two)
        data['mode'] = mode
        check(f'{mode} two failures need diagnosis', data, 'diagnose', 'sonnet', 3)
        data['diagnosis'] = dict(model='sonnet', kind='stuck_bug', attempt_ids=['a1', 'a2'],
                                 evidence=['fixture/diagnosis.json'], approaches_verified=True,
                                 why_more_retries_unlikely='Two distinct approaches failed without new evidence.')
        check(f'{mode} diagnosed failures escalate', data, 'escalate', 'opus')
    data = copy.deepcopy(two)
    data['mode'] = 'speed'
    check('speed two failures escalate', data, 'escalate', 'opus')
    # Speed escalation reaches fable only from an opus worker, and only when fable is eligible.
    for mode in ('speed',):
        data = copy.deepcopy(base)
        data.update(mode=mode, tier='Heavy', current_model='opus', attempts=[attempt(1, model='opus')])
        check('speed opus one failure escalates to fable', data, 'escalate', 'fable')
        next(r for r in data['models'] if r['model'] == 'fable')['available'] = False
        check('speed opus one failure with fable unavailable retries opus', data, 'retry', 'opus')
        two_opus = copy.deepcopy(base)
        two_opus.update(mode='speed', tier='Heavy', current_model='opus',
                        attempts=[attempt(1, model='opus'), attempt(2, model='opus')])
        check('speed opus two failures escalate to fable', two_opus, 'escalate', 'fable')
    # Default and cheap never escalate opus to fable: one failure retries, and a diagnosed
    # repeat has no eligible next tier (blocked) rather than fable.
    for mode in ('default', 'cheap'):
        data = copy.deepcopy(base)
        data.update(mode=mode, tier='Heavy', current_model='opus', attempts=[attempt(1, model='opus')])
        check(f'{mode} opus one failure never reaches fable', data, 'retry', 'opus')
        two_opus = copy.deepcopy(base)
        two_opus.update(mode=mode, tier='Heavy', current_model='opus',
                        attempts=[attempt(1, model='opus'), attempt(2, model='opus')])
        two_opus['diagnosis'] = dict(model='opus', kind='stuck_bug', attempt_ids=['a1', 'a2'],
                                     evidence=['fixture/diagnosis.json'], approaches_verified=True,
                                     why_more_retries_unlikely='Two distinct approaches failed without new evidence.')
        check(f'{mode} diagnosed opus has no fable escalation', two_opus, 'blocked', code=3)
    # A speed-started fable worker is kept (no owner pin); other modes block it as before.
    fable_run = copy.deepcopy(base)
    fable_run.update(current_model='fable', attempts=[attempt(1, model='fable')], mode='speed')
    check('speed fable worker retries on fable', fable_run, 'retry', 'fable')
    fable_run['mode'] = 'default'
    check('default mode does not keep an unpinned fable worker', fable_run, 'blocked', code=3)
    fable_run['parent_choice'] = dict(model='opus', reason='mode left speed; move off fable')
    result = check('parent choice moves an unpinned fable worker off fable outside speed', fable_run,
                   'escalate', 'opus', reason=['Parent choice opus'])
    assert result['recommended_model'] is None and result['choice']['applied'] is True, result
    fable_run['parent_choice'] = dict(model='fable', reason='keep fable')
    check('parent choice cannot keep an unpinned fable worker outside speed', fable_run, 'blocked', code=3)
    fable_run.update(owner_model='sonnet', parent_choice=dict(model='opus', reason='mode left speed'))
    check('owner pin still wins over a parent choice off fable', fable_run, 'start', 'sonnet',
          reason=['Owner pin wins over the parent choice of opus'])
    # A mode change affects only later launches: a running cheap-tier worker keeps its model.
    running = copy.deepcopy(base)
    running.update(mode='speed', current_model='opus',
                   attempts=[attempt(1, model='opus', outcome='progress', new_evidence=['fixture/ok.json'])])
    check('mode change keeps running worker model', running, 'retry', 'opus')
    # The caller examples must still feed all three phase call sites through routing.
    skill = (root / '.claude/skills/subagent/SKILL.md').read_text(encoding="utf-8")
    assert skill.count('`model: ROUTED_MODEL`') == 3
    assert 'model-route.sh' in skill and 'failed write' in skill
    pmm = (root / '.claude/skills/pr-monitor-and-manage/references/pmm-act.md').read_text(encoding="utf-8")
    assert 'model: ROUTED_MODEL' in pmm and 'task-model-route-dispatch' in pmm
    reference = (root / '.claude/reference/task-model-routing.md').read_text(encoding='utf-8')
    handoff_block = reference.split('# routed-handoff-write\n', 1)[1].split('\n```', 1)[0]
    submission_block = reference.split('# model-route-submission\n', 1)[1].split('\n```', 1)[0]
    normalize = lambda content: '\n'.join(line.strip() for line in content.splitlines())
    phase_a = (root / '.claude/agents/phase-a-fixer.md').read_text(encoding='utf-8')
    phase_b = (root / '.claude/agents/phase-b-reviewer.md').read_text(encoding='utf-8')
    assert normalize(handoff_block) in normalize(phase_a)
    assert normalize(handoff_block) in normalize(skill)
    assert normalize(submission_block) in normalize(phase_a)
    assert normalize(submission_block) in normalize(phase_b)
    assert 'model-route-request-file' in phase_a
    assert 'use its `.request` for `MODEL_ROUTE_REQUEST`' not in phase_a
    assert 'Later pushes in the same phase' in reference
    assert 'request file path the parent named in the brief' in reference
    assert 'Later pushes in the same phase' in phase_b
    for role in ['phase-a-fixer', 'phase-b-reviewer', 'phase-c-merger', 'pm-worker', 'researcher']:
        agent = (root / '.claude/agents' / (role + '.md')).read_text(encoding="utf-8")
        assert '\nmodel: haiku\n' in agent

payload = dict(kind='deterministic_router_fixtures', model_quality=None,
               model_spend_usd=None, scenarios=report)
if os.environ.get('MODEL_ROUTE_TRIAL_REPORT'):
    Path(os.environ['MODEL_ROUTE_TRIAL_REPORT']).write_text(json.dumps(payload, indent=2) + '\n', encoding='utf-8')
print(f'{len(report)} routing scenarios passed; simulated attempt histories, no inference/savings claim.')
PY

# Exercise the actual dispatch block with the real locked state writers.
source "$ROOT/.claude/scripts/tests/lib/skill-bash.sh"
ROUTE_TMP=$(mktemp -d)
trap 'rm -rf "$ROUTE_TMP"' EXIT
export HOME="$ROUTE_TMP/home"
mkdir -p "$HOME"
export OWNER_REPO=fixture/router
export MODEL_ROUTE_SH="$ROOT/.claude/scripts/model-route.sh"
export SESSION_STATE_SH="$ROOT/.claude/scripts/session-state.sh"
export HANDOFF_STATE_SH="$ROOT/.claude/scripts/handoff-state.sh"
export MODEL_ROUTE_REQUEST="$ROUTE_TMP/request.json"
unset PR_NUMBER
extract_skill_bash "$ROOT/.claude/reference/task-model-routing.md" task-model-route-dispatch > "$ROUTE_TMP/dispatch.sh"
cat > "$MODEL_ROUTE_REQUEST" <<'JSON'
{"task":"issue-123","phase":"A","launch_allowed":true,"permissions_preserved":true,"runtime":{"version":"2.1.312","model_override_forced":false},"attempts":[],"models":[{"model":"haiku","available":true,"capable":true,"budget_allowed":true,"reserve_allowed":true,"evidence":"fixture/runtime.json"}]}
JSON
printf '\nprintf "%%s" "$ROUTED_MODEL"\n' >> "$ROUTE_TMP/dispatch.sh"
selected=$(bash "$ROUTE_TMP/dispatch.sh")
[[ "$selected" == haiku ]]
saved=$("$SESSION_STATE_SH" --repo "$OWNER_REPO" --get-json '.repos["fixture/router"].tasks["issue-123"].model_routing.A.decision.model')
[[ "$saved" == '"haiku"' || "$saved" == haiku ]]

# Same task IDs in different repositories must never share routing history.
jq '.owner_model="sonnet" | .models += [{"model":"sonnet","available":true,"capable":true,"budget_allowed":true,"reserve_allowed":true,"evidence":"fixture/runtime.json"}]' "$MODEL_ROUTE_REQUEST" > "$ROUTE_TMP/other-repo.json"
selected=$(OWNER_REPO=Fixture/Other MODEL_ROUTE_REQUEST="$ROUTE_TMP/other-repo.json" bash "$ROUTE_TMP/dispatch.sh")
[[ "$selected" == sonnet ]]
"$SESSION_STATE_SH" --repo "$OWNER_REPO" --get-json '.repos["fixture/router"].tasks["issue-123"].model_routing.A.decision.model' | jq -e '. == "haiku"' >/dev/null
"$SESSION_STATE_SH" --repo "$OWNER_REPO" --get-json '.repos["fixture/other"].tasks["issue-123"].model_routing.A.decision.model' | jq -e '. == "sonnet"' >/dev/null
"$SESSION_STATE_SH" --repo "$OWNER_REPO" --get-json '.tasks' | jq -e '. == null' >/dev/null
selected=$(OWNER_REPO=Fixture/Router bash "$ROUTE_TMP/dispatch.sh")
[[ "$selected" == haiku ]]
"$SESSION_STATE_SH" --repo "$OWNER_REPO" --get-json '.repos["Fixture/Router"]' | jq -e '. == null' >/dev/null
rc=0
SESSION_STATE_SH=/usr/bin/false bash "$ROUTE_TMP/dispatch.sh" > "$ROUTE_TMP/failed-session-write.out" 2>/dev/null || rc=$?
[[ "$rc" == 4 && ! -s "$ROUTE_TMP/failed-session-write.out" ]]

export PR_NUMBER=123
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --init "$PR_NUMBER" '{"unknown_future":{"keep":true},"model_routing":{"old-task":{"B":{"sentinel":true}}}}' >/dev/null
selected=$(bash "$ROUTE_TMP/dispatch.sh")
[[ "$selected" == haiku ]]
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --get "$PR_NUMBER" | jq -e '.model_routing["old-task"].B.sentinel and .model_routing["issue-123"].A.decision.model == "haiku"' >/dev/null
rc=0
HANDOFF_STATE_SH=/usr/bin/false bash "$ROUTE_TMP/dispatch.sh" > "$ROUTE_TMP/failed-write.out" 2>/dev/null || rc=$?
[[ "$rc" == 4 && ! -s "$ROUTE_TMP/failed-write.out" ]]
jq '.launch_allowed=false' "$MODEL_ROUTE_REQUEST" > "$ROUTE_TMP/blocked.json"
rc=0
MODEL_ROUTE_REQUEST="$ROUTE_TMP/blocked.json" bash "$ROUTE_TMP/dispatch.sh" > "$ROUTE_TMP/blocked.out" || rc=$?
[[ "$rc" == 3 && ! -s "$ROUTE_TMP/blocked.out" ]]
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --get "$PR_NUMBER" | jq -e '.model_routing["issue-123"].A.decision.action == "blocked" and .model_routing["issue-123"].A.decision.model == null' >/dev/null
rc=0
PR_NUMBER=999 bash "$ROUTE_TMP/dispatch.sh" > "$ROUTE_TMP/missing.out" 2>/dev/null || rc=$?
[[ "$rc" == 4 && ! -s "$ROUTE_TMP/missing.out" ]]
echo 'Real dispatch block: session and handoff records persisted, other phase retained, blocked/write-failure/missing-record launches refused.'

# The actual handoff-write block retains old completed tasks while seeding a new goal.
extract_skill_bash "$ROOT/.claude/reference/task-model-routing.md" routed-handoff-write > "$ROUTE_TMP/handoff-write.sh"
export HANDOFF_JSON='{"phase_completed":"A","notes":"fixture metadata"}'
jq '.current_model="haiku" | .attempts=[{"id":"done-1","model":"haiku","outcome":"complete","evidence":["fixture/passed.json"]}]' "$MODEL_ROUTE_REQUEST" > "$ROUTE_TMP/completed-request.json"
route_decision=$("$MODEL_ROUTE_SH" --input "$ROUTE_TMP/completed-request.json")
export MODEL_ROUTE_RECORD
MODEL_ROUTE_RECORD=$(jq -cn --slurpfile request "$ROUTE_TMP/completed-request.json" --argjson decision "$route_decision" '{request:$request[0],decision:$decision}')
bash "$ROUTE_TMP/handoff-write.sh"
jq '.task="pr-123-new-findings" | del(.current_model) | .attempts=[]' "$MODEL_ROUTE_REQUEST" > "$ROUTE_TMP/new-task-request.json"
route_decision=$("$MODEL_ROUTE_SH" --input "$ROUTE_TMP/new-task-request.json")
MODEL_ROUTE_RECORD=$(jq -cn --slurpfile request "$ROUTE_TMP/new-task-request.json" --argjson decision "$route_decision" '{request:$request[0],decision:$decision}')
bash "$ROUTE_TMP/handoff-write.sh"
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --get "$PR_NUMBER" | jq -e '.model_routing["issue-123"].A.decision.action == "complete" and .model_routing["pr-123-new-findings"].A.decision.action == "start" and .model_routing["old-task"].B.sentinel and .unknown_future.keep' >/dev/null

# The same tested post-edit guard is embedded in both fixer agents.
mkdir -p "$HOME/.claude/scripts"
ln -s "$MODEL_ROUTE_SH" "$HOME/.claude/scripts/model-route.sh"
ln -s "$ROOT/.claude/scripts/lib" "$HOME/.claude/scripts/lib"
extract_skill_bash "$ROOT/.claude/reference/task-model-routing.md" model-route-submission > "$ROUTE_TMP/submission.sh"
printf '\nprintf "%%s\\n" "$SUBMISSION_RESULT"\n' >> "$ROUTE_TMP/submission.sh"
rc=0
bash "$ROUTE_TMP/submission.sh" > "$ROUTE_TMP/submission.out" || rc=$?
[[ "$rc" == 5 && ! -s "$ROUTE_TMP/submission.out" ]]
jq '.submission={local_checks_passed:true,distinct_changes:true,batched:true}' "$MODEL_ROUTE_REQUEST" > "$ROUTE_TMP/checked-request.json"
submission_out=$(MODEL_ROUTE_REQUEST="$ROUTE_TMP/checked-request.json" bash "$ROUTE_TMP/submission.sh")
jq -e '.submission_allowed == true' <<<"$submission_out" >/dev/null
# JSON text is not a path: refuse before the router, and do not reach the sentinel.
JSON_TEXT=$(jq -c . "$ROUTE_TMP/checked-request.json")
rc=0
MODEL_ROUTE_REQUEST="$JSON_TEXT" bash "$ROUTE_TMP/submission.sh" > "$ROUTE_TMP/json-text.out" 2>"$ROUTE_TMP/json-text.err" || rc=$?
[[ "$rc" == 5 && ! -s "$ROUTE_TMP/json-text.out" ]]
grep -q 'must name a request file, not JSON text' "$ROUTE_TMP/json-text.err"
rc=0
MODEL_ROUTE_REQUEST="$ROUTE_TMP/missing-request.json" bash "$ROUTE_TMP/submission.sh" > "$ROUTE_TMP/missing-request.out" 2>"$ROUTE_TMP/missing-request.err" || rc=$?
[[ "$rc" == 5 && ! -s "$ROUTE_TMP/missing-request.out" ]]
echo 'Real handoff/submit blocks: completed task retained, new task seeded, unknown fields kept, post-edit push guard enforced.'

# Two pushes in the same phase reuse the brief's request file. Each push rewrites
# that file from the durable record, then refreshes submission flags from new evidence.
extract_skill_bash "$ROOT/.claude/reference/task-model-routing.md" model-route-request-file > "$ROUTE_TMP/request-file.sh"
PUSH_RECORD=$(jq -cn --slurpfile request "$MODEL_ROUTE_REQUEST" '{request:$request[0], decision:{action:"start", model:"haiku"}}')
BRIEF="$ROUTE_TMP/brief-request.json"
MODEL_ROUTE_REQUEST="$BRIEF" MODEL_ROUTE_RECORD="$PUSH_RECORD" bash "$ROUTE_TMP/request-file.sh"
jq '.submission={local_checks_passed:true,distinct_changes:true,batched:true}' "$BRIEF" > "$ROUTE_TMP/push1.json"
mv "$ROUTE_TMP/push1.json" "$BRIEF"
submission_out=$(MODEL_ROUTE_REQUEST="$BRIEF" bash "$ROUTE_TMP/submission.sh")
jq -e '.submission_allowed == true' <<<"$submission_out" >/dev/null
MODEL_ROUTE_REQUEST="$BRIEF" MODEL_ROUTE_RECORD="$PUSH_RECORD" bash "$ROUTE_TMP/request-file.sh"
jq '.submission={local_checks_passed:true,distinct_changes:false,batched:true}' "$BRIEF" > "$ROUTE_TMP/push2-stale.json"
mv "$ROUTE_TMP/push2-stale.json" "$BRIEF"
rc=0
MODEL_ROUTE_REQUEST="$BRIEF" bash "$ROUTE_TMP/submission.sh" > "$ROUTE_TMP/stale-push.out" || rc=$?
[[ "$rc" == 5 && ! -s "$ROUTE_TMP/stale-push.out" ]]
MODEL_ROUTE_REQUEST="$BRIEF" MODEL_ROUTE_RECORD="$PUSH_RECORD" bash "$ROUTE_TMP/request-file.sh"
jq '.submission={local_checks_passed:true,distinct_changes:true,batched:true}' "$BRIEF" > "$ROUTE_TMP/push2-fresh.json"
mv "$ROUTE_TMP/push2-fresh.json" "$BRIEF"
submission_out=$(MODEL_ROUTE_REQUEST="$BRIEF" bash "$ROUTE_TMP/submission.sh")
jq -e '.submission_allowed == true' <<<"$submission_out" >/dev/null
cp "$ROUTE_TMP/request-file.sh" "$ROUTE_TMP/request-file-print.sh"
printf '\nprintf "%%s\\n" "$MODEL_ROUTE_REQUEST"\n' >> "$ROUTE_TMP/request-file-print.sh"
GOOD_RECORD=$(jq -c '.request.submission={local_checks_passed:true,distinct_changes:true,batched:true}' <<<"$PUSH_RECORD")
created=$(env -u MODEL_ROUTE_REQUEST TMPDIR="$ROUTE_TMP" MODEL_ROUTE_RECORD="$GOOD_RECORD" bash "$ROUTE_TMP/request-file-print.sh")
[[ -r "$created" && "$created" != "$BRIEF" ]]
submission_out=$(MODEL_ROUTE_REQUEST="$created" bash "$ROUTE_TMP/submission.sh")
jq -e '.submission_allowed == true' <<<"$submission_out" >/dev/null
rc=0
MODEL_ROUTE_RECORD='{"decision":{}}' MODEL_ROUTE_REQUEST="$ROUTE_TMP/bad-request.json" bash "$ROUTE_TMP/request-file.sh" >"$ROUTE_TMP/bad-request.out" 2>"$ROUTE_TMP/bad-request.err" || rc=$?
[[ "$rc" != 0 && ! -e "$ROUTE_TMP/bad-request.json" ]]
grep -q 'MODEL_ROUTE_RECORD.request must be a JSON object' "$ROUTE_TMP/bad-request.err"
echo 'Later push in the same phase: brief path rewritten from the record, stale flags refused, fresh flags allowed, missing path materialized, malformed record refused.'

# Execute the actual Phase A commit/submission block with a denied submission.
# A local commit must survive, pushes must not run, and recovery must be reached.
python3 - "$ROOT" "$ROUTE_TMP/fixer-submit.sh" <<'PYFIX'
from pathlib import Path
import sys
text = (Path(sys.argv[1]) / '.claude/agents/phase-a-fixer.md').read_text()
block = text.split('# Replace the placeholder list below', 1)[1].split('\n```', 1)[0]
Path(sys.argv[2]).write_text("git() { case \"$1\" in diff) return 1;; commit) echo commit >> \"$ROUTE_TMP/events\";; push) echo push >> \"$ROUTE_TMP/events\";; esac; }\n# Replace the placeholder list below" + block + '\n[[ "$SUBMISSION_BLOCKED" == true ]] || exit 1\nprintf recovery\n')
PYFIX
export ROUTE_TMP
[[ "$(bash "$ROUTE_TMP/fixer-submit.sh" 2>"$ROUTE_TMP/fixer-submit.err")" == recovery ]]
[[ "$(cat "$ROUTE_TMP/events")" == commit ]]
echo 'Actual Phase A refusal: local commit retained, push suppressed, recovery path reached.'

# A blocked submission writes recovery state without a completed phase marker.
HANDOFF_JSON='{"phase_completed":"","head_sha":"unpushed-fixture","outcome":"blocked","notes":"submission refused"}' bash "$ROUTE_TMP/handoff-write.sh"
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_REPO" --get "$PR_NUMBER" | jq -e '.phase_completed == "" and .outcome == "blocked" and .head_sha == "unpushed-fixture" and .model_routing["pr-123-new-findings"].A.decision.action == "start"' >/dev/null
echo 'Blocked recovery handoff: unpushed SHA/routing preserved, completion marker cleared.'

# Fresh routed write embeds the repo identity (issue #2471); a later guarded
# write, Phase C's real completion publish, then succeeds on that same record.
OWNER_FRESH=Fixture/Router
FRESH_PR=2471
FRESH_HEAD=$(printf 'c%.0s' $(seq 1 40))
FRESH_FILE=$("$HANDOFF_STATE_SH" --owner-repo "$OWNER_FRESH" --path "$FRESH_PR")
[[ ! -e "$FRESH_FILE" ]]
jq '.task="issue-2471"' "$MODEL_ROUTE_REQUEST" > "$ROUTE_TMP/fresh-request.json"
fresh_decision=$("$MODEL_ROUTE_SH" --input "$ROUTE_TMP/fresh-request.json")
FRESH_RECORD=$(jq -cn --slurpfile request "$ROUTE_TMP/fresh-request.json" --argjson decision "$fresh_decision" '{request:$request[0],decision:$decision}')
FRESH_META=$(jq -cn --arg sha "$FRESH_HEAD" '{schema_version:"1.0",pr_number:2471,head_sha:$sha,reviewer:"cr",phase_completed:"A",findings_fixed:["f1"],threads_replied:["t1"],files_changed:["a.sh"],notes:"fresh"}')
# A metadata owner naming another repo is refused before anything is written.
rc=0
OWNER_REPO=$OWNER_FRESH PR_NUMBER=$FRESH_PR MODEL_ROUTE_RECORD="$FRESH_RECORD" \
  HANDOFF_JSON=$(jq -c '.owner_repo="evil/other"' <<<"$FRESH_META") bash "$ROUTE_TMP/handoff-write.sh" 2>/dev/null || rc=$?
[[ "$rc" == 5 && ! -e "$FRESH_FILE" ]]
OWNER_REPO=$OWNER_FRESH PR_NUMBER=$FRESH_PR MODEL_ROUTE_RECORD="$FRESH_RECORD" HANDOFF_JSON="$FRESH_META" bash "$ROUTE_TMP/handoff-write.sh"
[[ "$("$HANDOFF_STATE_SH" --owner-repo "$OWNER_FRESH" --get "$FRESH_PR" | jq -r '.owner_repo')" == fixture/router ]]
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_FRESH" --get "$FRESH_PR" | jq -e --arg sha "$FRESH_HEAD" --argjson route "$FRESH_RECORD" \
  '.pr_number == 2471 and .head_sha == $sha and .phase_completed == "A" and .findings_fixed == ["f1"] and .threads_replied == ["t1"] and .model_routing["issue-2471"].A == $route' >/dev/null
FRESH_BEFORE=$(jq -S 'del(.issue_completion, .phase_completed)' "$FRESH_FILE")
extract_skill_bash "$ROOT/.claude/reference/issue-completion.md" issue-completion-publish > "$ROUTE_TMP/publish.sh"
FRESH_REPORT=$(jq -cn --arg sha "$FRESH_HEAD" '{owner_repo:"fixture/router",pr:2471,head_sha:$sha,error_class:null,outcome:"verified",scope_verified:true}')
(
  resolve_script() { printf '%s/.claude/scripts/%s\n' "$ROOT" "$1"; }
  source "$ROUTE_TMP/publish.sh"
  PR_NUM=$FRESH_PR OWNER_REPO=$OWNER_FRESH HEAD_SHA=$FRESH_HEAD COMPLETION_JSON=$FRESH_REPORT publish_completed_handoff
)
"$HANDOFF_STATE_SH" --owner-repo "$OWNER_FRESH" --get "$FRESH_PR" | jq -e '.phase_completed == "C" and .issue_completion.outcome == "verified"' >/dev/null
[[ "$(jq -S 'del(.issue_completion, .phase_completed)' "$FRESH_FILE")" == "$FRESH_BEFORE" ]]
echo 'Fresh routed handoff: owner_repo seeded, conflicting owner refused unwritten, Phase C publish succeeds on the same record.'
