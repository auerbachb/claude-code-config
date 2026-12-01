"""The merge-text closing-reference guard refuses unverified keywords and fails closed."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HELPER = Path(__file__).parents[1] / '.claude/scripts/lib/merge_closing_refs.py'
ADAPTER = Path(__file__).parents[1] / '.claude/scripts/merge-closing-refs.sh'
HEAD = 'a' * 40
OTHER = 'b' * 40
FAKE_GH = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
root = Path(os.environ['CLOSING_FIXTURE'])
args = sys.argv[1:]
with (root / 'calls').open('a') as handle:
    handle.write(json.dumps(args) + '\n')
scenario = json.loads((root / 'scenario').read_text())
if scenario.get('fail'):
    sys.stderr.write('gh failed\n')
    sys.exit(1)
if scenario.get('malformed'):
    sys.stdout.write('{')
    sys.exit(0)
cursor = next((item[7:] for item in args if item.startswith('cursor=')), None)
commits = scenario['commits']
offset = int(cursor or 0)
chunk = commits[offset:offset + 100]
end = offset + len(chunk)
has_next = end < len(commits)
head = scenario.get('head_by_cursor', {}).get(cursor or '', scenario['head'])
page = {
    'data': {
        'repository': {
            'nameWithOwner': scenario.get('nameWithOwner', 'owner/repo'),
            'pullRequest': {
                'number': scenario.get('number', 20),
                'headRefOid': head,
                'title': scenario.get('title', 'Ship the slice'),
                'body': scenario.get('body', 'Refs #7'),
                'closingIssuesReferences': {
                    'pageInfo': {'hasNextPage': scenario.get('links_has_next', False)},
                    'nodes': scenario.get('links', []),
                },
                'commits': {
                    'totalCount': scenario.get('total_count', len(commits)),
                    'pageInfo': {'hasNextPage': has_next, 'endCursor': str(end) if has_next else None},
                    'nodes': [{'commit': commit} for commit in chunk],
                },
            },
        },
    },
}
if scenario.get('graphql_errors'):
    page['errors'] = [{'message': 'nope'}]
sys.stdout.write(json.dumps(page))
'''


class MergeClosingRefs(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='merge-closing-refs-')
        self.root = Path(self.temporary.name)
        binary = self.root / 'bin'
        binary.mkdir()
        stub = binary / 'gh'
        stub.write_text(FAKE_GH)
        stub.chmod(0o700)
        self.env = dict(os.environ, CLOSING_FIXTURE=str(self.root), PATH=str(binary) + os.pathsep + os.environ['PATH'])
        self.scenario = {
            'head': HEAD,
            'commits': [{'oid': HEAD, 'message': 'implement the slice\n'}],
        }
        self.write_scenario()

    def tearDown(self):
        self.temporary.cleanup()

    def write_scenario(self):
        (self.root / 'scenario').write_text(json.dumps(self.scenario))

    def calls(self):
        path = self.root / 'calls'
        if not path.exists():
            return []
        return [json.loads(line) for line in path.read_text().splitlines() if line]

    def run_guard(self, *extra, head=HEAD, pr='20', repo='owner/repo'):
        command = [sys.executable, str(HELPER), '--repo', repo, '--pr', pr, '--head', head, *extra]
        return subprocess.run(command, env=self.env, capture_output=True, text=True, timeout=15)

    def assert_read_only(self):
        for args in self.calls():
            text = ' '.join(args)
            self.assertNotIn('merge', text)
            self.assertNotIn('--method', text)

    def assert_refusal(self, proc, identity):
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertEqual(proc.stdout, '')
        self.assertTrue(proc.stderr.startswith('unverified-closing-reference\n'), proc.stderr)
        self.assertIn(identity, proc.stderr)
        self.assertIn('Remedy:', proc.stderr)
        self.assert_read_only()

    def assert_indeterminate(self, proc, reason):
        self.assertEqual(proc.returncode, 4, proc.stderr)
        self.assertEqual(proc.stdout, '')
        self.assertIn('closing-reference-indeterminate: ' + reason, proc.stderr)
        self.assert_read_only()

    def test_refs_body_and_closes_commit_refuses(self):
        self.scenario['body'] = 'Refs #2363'
        self.scenario['commits'] = [{'oid': HEAD, 'message': 'slice\n\nCloses #2363\n'}]
        self.write_scenario()
        self.assert_refusal(self.run_guard(), 'owner/repo#2363 commit ' + HEAD)

    def test_native_link_allows_the_same_commit_keyword(self):
        self.scenario['links'] = [{'number': 2363, 'repository': {'nameWithOwner': 'owner/repo'}}]
        self.scenario['commits'] = [{'oid': HEAD, 'message': 'Closes #2363\n'}]
        self.write_scenario()
        proc = self.run_guard()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stderr, '')
        report = json.loads(proc.stdout)
        self.assertEqual(report['repo'], 'owner/repo')
        self.assertEqual(report['pr'], 20)
        self.assertEqual(report['head'], HEAD)
        self.assertEqual(report['commit_count'], 1)
        self.assertEqual(report['native_links'], ['owner/repo#2363'])
        self.assert_read_only()

    def test_keyword_variants_without_a_native_link_refuse(self):
        variants = [
            ('CLOSES: #8\n', 'owner/repo#8'),
            ('fixed #8\n', 'owner/repo#8'),
            ('resolves Owner/Repo#8\n', 'owner/repo#8'),
            ('Closes:#8\n', 'owner/repo#8'),
            ('Closes https://github.com/owner/repo/issues/8\n', 'owner/repo#8'),
        ]
        for message, identity in variants:
            with self.subTest(message=message):
                self.scenario['commits'] = [{'oid': HEAD, 'message': message}]
                self.write_scenario()
                (self.root / 'calls').write_text('')
                self.assert_refusal(self.run_guard(), identity + ' commit ' + HEAD)

    def test_foreign_reference_is_not_satisfied_by_the_same_local_number(self):
        self.scenario['links'] = [{'number': 7, 'repository': {'nameWithOwner': 'owner/repo'}}]
        self.scenario['commits'] = [{'oid': HEAD, 'message': 'Closes other/repo#7\n'}]
        self.write_scenario()
        self.assert_refusal(self.run_guard(), 'other/repo#7 commit ' + HEAD)

    def test_null_body_is_empty_and_a_closing_commit_still_refuses(self):
        self.scenario['body'] = None
        self.scenario['title'] = None
        self.write_scenario()
        proc = self.run_guard()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.scenario['commits'] = [{'oid': HEAD, 'message': 'Closes #2363\n'}]
        self.write_scenario()
        self.assert_refusal(self.run_guard(), 'owner/repo#2363 commit ' + HEAD)

    def test_title_keyword_refuses_and_a_non_keyword_does_not(self):
        self.scenario['title'] = 'Fix #9'
        self.write_scenario()
        self.assert_refusal(self.run_guard(), 'owner/repo#9 title')
        self.scenario['title'] = 'prefixclosed #9'
        self.scenario['body'] = 'Refs #9 and enclosed #56 stay open'
        self.write_scenario()
        proc = self.run_guard()
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_later_commit_page_is_read(self):
        commits = [{'oid': 'c' * 40, 'message': 'interim\n'} for _ in range(100)]
        commits.append({'oid': HEAD, 'message': 'tail\n\nCloses #4\n'})
        self.scenario['commits'] = commits
        self.write_scenario()
        self.assert_refusal(self.run_guard(), 'owner/repo#4 commit ' + HEAD)
        self.assertEqual(len(self.calls()), 2)
        commits[-1]['message'] = 'tail\n'
        self.write_scenario()
        (self.root / 'calls').write_text('')
        proc = self.run_guard()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(json.loads(proc.stdout)['commit_count'], 101)
        self.assert_read_only()

    def test_incomplete_evidence_is_indeterminate(self):
        cases = []
        self.scenario['total_count'] = 3
        self.write_scenario()
        cases.append((self.run_guard(), 'commit_count_mismatch'))
        self.scenario.pop('total_count')
        self.scenario['head'] = OTHER
        self.write_scenario()
        cases.append((self.run_guard(), 'head_mismatch'))
        self.scenario['head'] = HEAD
        self.scenario['commits'] = [{'oid': OTHER, 'message': 'not head\n'}]
        self.write_scenario()
        cases.append((self.run_guard(), 'last_commit_not_head'))
        self.scenario['commits'] = [{'oid': HEAD, 'message': 'ok\n'}]
        self.scenario['links_has_next'] = True
        self.write_scenario()
        cases.append((self.run_guard(), 'closing_reference_limit'))
        self.scenario['links_has_next'] = False
        self.scenario['fail'] = True
        self.write_scenario()
        cases.append((self.run_guard(), 'github_request_failed'))
        self.scenario['fail'] = False
        self.scenario['malformed'] = True
        self.write_scenario()
        cases.append((self.run_guard(), 'github_response_invalid'))
        for proc, reason in cases:
            with self.subTest(reason=reason):
                self.assert_indeterminate(proc, reason)

    def test_commit_cap_is_indeterminate(self):
        self.scenario['total_count'] = 501
        self.write_scenario()
        self.assert_indeterminate(self.run_guard(), 'commit_limit')

    def test_head_mismatch_on_a_later_page_refuses_to_pass(self):
        commits = [{'oid': 'c' * 40, 'message': 'interim\n'} for _ in range(100)]
        commits.append({'oid': HEAD, 'message': 'tail\n'})
        self.scenario['commits'] = commits
        self.scenario['head_by_cursor'] = {'100': OTHER}
        self.write_scenario()
        self.assert_indeterminate(self.run_guard(), 'head_mismatch')

    def test_dot_prefixed_repository_is_a_real_name(self):
        for repo in ('owner/.', 'owner/..'):
            with self.subTest(repo=repo):
                refused = self.run_guard(repo=repo)
                self.assertEqual(refused.returncode, 2, refused.stderr)
        self.assertEqual(self.calls(), [])
        self.scenario['nameWithOwner'] = 'owner/.github'
        self.write_scenario()
        proc = self.run_guard(repo='owner/.github')
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(json.loads(proc.stdout)['repo'], 'owner/.github')
        self.assert_read_only()

    def test_dot_prefixed_closing_reference_is_detected(self):
        self.scenario['body'] = 'Closes owner/.github#7'
        self.scenario['commits'] = [{
            'oid': HEAD,
            'message': 'Closes https://github.com/owner/.github/issues/8\n',
        }]
        self.write_scenario()
        proc = self.run_guard()
        self.assert_refusal(proc, 'owner/.github#7 body')
        self.assertIn('owner/.github#8 commit ' + HEAD, proc.stderr)
        self.scenario['commits'] = [{'oid': HEAD, 'message': 'no keyword\n'}]
        self.scenario['links'] = [{
            'number': 7,
            'repository': {'nameWithOwner': 'owner/.github'},
        }]
        self.write_scenario()
        allowed = self.run_guard()
        self.assertEqual(allowed.returncode, 0, allowed.stderr)

    def test_usage_errors_do_not_query_github(self):
        for args in ([], ['--repo', 'nope', '--pr', '1', '--head', HEAD], ['--repo', 'owner/repo', '--pr', '0', '--head', HEAD]):
            with self.subTest(args=args):
                proc = subprocess.run([sys.executable, str(HELPER), *args], env=self.env, capture_output=True, text=True, timeout=15)
                self.assertEqual(proc.returncode, 2, proc.stderr)
                self.assertEqual(self.calls(), [])

    def test_adapter_refuses_the_same_shape(self):
        self.scenario['body'] = 'Refs #2363'
        self.scenario['commits'] = [{'oid': HEAD, 'message': 'Closes #2363\n'}]
        self.write_scenario()
        proc = subprocess.run(
            [str(ADAPTER), '--repo', 'owner/repo', '--pr', '20', '--head', HEAD],
            env=self.env, capture_output=True, text=True, timeout=15)
        self.assert_refusal(proc, 'owner/repo#2363')


if __name__ == '__main__':
    unittest.main()
