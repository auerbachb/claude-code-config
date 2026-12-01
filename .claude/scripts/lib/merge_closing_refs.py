#!/usr/bin/env python3
"""Refuse a merge whose text closes an issue that is not a native closing link.

A squash merge can carry closing keywords from commit messages, the PR title,
or the PR body even after the body is changed to Refs. GitHub then closes the
issue. This guard reads those texts, bound to one HEAD, and fails closed when
any closing reference is not already a closingIssuesReferences link.
"""
import argparse
import json
import re
import subprocess
import sys

# A repository name may start with a dot (owner/.github). "." and ".." are not names.
OWNER = r'[A-Za-z0-9][A-Za-z0-9_.-]*'
NAME = r'(?:[A-Za-z0-9][A-Za-z0-9_.-]*|\.(?!\.?(?:[#/\s]|\Z))[A-Za-z0-9_.-]*)'
REPO = re.compile(OWNER + r'/' + NAME + r'\Z')
SHA = re.compile(r'[0-9a-f]{40}\Z')
PAGE_SIZE = 100
COMMIT_CAP = 500
QUERY = '''query($owner:String!,$name:String!,$number:Int!,$cursor:String){
 repository(owner:$owner,name:$name){nameWithOwner
  pullRequest(number:$number){number headRefOid title body
   closingIssuesReferences(first:100){pageInfo{hasNextPage}
    nodes{number repository{nameWithOwner}}}
   commits(first:100,after:$cursor){totalCount
    pageInfo{hasNextPage endCursor}
    nodes{commit{oid message}}}}}}'''
KEYWORD = r'(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)'
REFERENCE = (
    r'(?:#(?P<bare>[0-9]+)'
    r'|(?P<owner>' + OWNER + r')/(?P<name>' + NAME + r')#(?P<qualified>[0-9]+)'
    r'|https?://(?:www\.)?github\.com/(?P<uowner>' + OWNER + r')/'
    r'(?P<uname>' + NAME + r')/issues/(?P<urlnum>[0-9]+))'
)
CLOSING = re.compile(
    r'(?<![A-Za-z0-9_])' + KEYWORD + r'\s*:?\s*' + REFERENCE,
    re.IGNORECASE)
REMEDY = (
    'Remedy: rewrite each closing keyword to Refs, push the new HEAD, and rerun the merge gate. '
    'A Refs-only PR body does not stop a commit message or title from closing the issue.')


class GuardError(Exception):
    """A fail-closed result. Code 1 is a named refusal; 4 is indeterminate."""

    def __init__(self, reason, code=4):
        super().__init__(reason)
        self.code = code


def gh(args):
    """Read-only GitHub call. Any failure is indeterminate, never an empty history."""
    try:
        proc = subprocess.run(args, capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise GuardError('github_unavailable') from exc
    if proc.returncode:
        raise GuardError('github_request_failed')
    if len(proc.stdout) > 1024 * 1024:
        raise GuardError('github_response_limit')
    try:
        value = json.loads(proc.stdout)
    except (TypeError, ValueError) as exc:
        raise GuardError('github_response_invalid') from exc
    if not isinstance(value, dict) or value.get('errors') or 'data' not in value:
        raise GuardError('github_response_invalid')
    return value['data']


def graphql(owner, name, number, cursor):
    args = ['gh', 'api', '--hostname', 'github.com', 'graphql',
            '-f', 'query=' + QUERY, '-f', 'owner=' + owner, '-f', 'name=' + name,
            '-F', 'number=' + str(number)]
    if cursor:
        args.extend(['-f', 'cursor=' + cursor])
    return gh(args)


def identity(owner_repo, number):
    return owner_repo.lower() + '#' + str(number)


def closing_references(text, source, repo):
    """Every closing keyword in text, as (owner/repo#N, source) pairs."""
    found = []
    seen = set()
    if not isinstance(text, str):
        raise GuardError('merge_text_invalid')
    for match in CLOSING.finditer(text):
        if match.group('bare'):
            owner_repo, number = repo, int(match.group('bare'))
        elif match.group('qualified'):
            owner_repo = match.group('owner') + '/' + match.group('name')
            number = int(match.group('qualified'))
        else:
            owner_repo = match.group('uowner') + '/' + match.group('uname')
            number = int(match.group('urlnum'))
        if not REPO.fullmatch(owner_repo) or number <= 0:
            raise GuardError('closing_reference_invalid')
        item = (identity(owner_repo, number), source)
        if item not in seen:
            seen.add(item)
            found.append(item)
    return found


def native_links(connection):
    if not isinstance(connection, dict):
        raise GuardError('closing_reference_invalid')
    page = connection.get('pageInfo')
    if not isinstance(page, dict) or page.get('hasNextPage') is not False:
        raise GuardError('closing_reference_limit')
    nodes = connection.get('nodes')
    if not isinstance(nodes, list):
        raise GuardError('closing_reference_invalid')
    links = []
    for node in nodes:
        owner_repo = (node or {}).get('repository', {}).get('nameWithOwner', '') if isinstance(node, dict) else ''
        number = node.get('number') if isinstance(node, dict) else None
        if type(number) is not int or number <= 0 or not REPO.fullmatch(owner_repo):
            raise GuardError('closing_reference_invalid')
        links.append(identity(owner_repo, number))
    return links


def commit_page(connection, expected_total):
    if not isinstance(connection, dict):
        raise GuardError('commit_page_invalid')
    total = connection.get('totalCount')
    page = connection.get('pageInfo')
    nodes = connection.get('nodes')
    if type(total) is not int or total < 0 or not isinstance(page, dict) or not isinstance(nodes, list):
        raise GuardError('commit_page_invalid')
    if total > COMMIT_CAP:
        raise GuardError('commit_limit')
    if expected_total is not None and total != expected_total:
        raise GuardError('commit_count_mismatch')
    has_next = page.get('hasNextPage')
    if has_next not in (True, False):
        raise GuardError('commit_page_invalid')
    cursor = page.get('endCursor')
    if has_next and (not isinstance(cursor, str) or not cursor):
        raise GuardError('commit_page_invalid')
    commits = []
    for node in nodes:
        commit = node.get('commit') if isinstance(node, dict) else None
        if not isinstance(commit, dict) or not isinstance(commit.get('message'), str) or not SHA.fullmatch(commit.get('oid', '')):
            raise GuardError('commit_invalid')
        commits.append((commit['oid'], commit['message']))
    return total, has_next, cursor if has_next else None, commits


def pull_request_page(data, repo, number, head):
    repository = data.get('repository') if isinstance(data, dict) else None
    pr = repository.get('pullRequest') if isinstance(repository, dict) else None
    if (not isinstance(repository, dict) or repository.get('nameWithOwner', '').lower() != repo
            or not isinstance(pr, dict) or pr.get('number') != number or pr.get('headRefOid') != head):
        raise GuardError('head_mismatch')
    if 'title' not in pr or 'body' not in pr:
        raise GuardError('merge_text_invalid')
    # GraphQL returns null for an empty title or body. That text closes nothing.
    title = '' if pr.get('title') is None else pr.get('title')
    body = '' if pr.get('body') is None else pr.get('body')
    if not isinstance(title, str) or not isinstance(body, str):
        raise GuardError('merge_text_invalid')
    return pr, title, body


def evaluate(repo, number, head):
    owner, name = repo.split('/', 1)
    cursor = None
    seen = set()
    total = None
    commits = []
    links = None
    title = body = None
    pages = (COMMIT_CAP + PAGE_SIZE - 1) // PAGE_SIZE
    for _ in range(pages):
        if cursor in seen:
            raise GuardError('cursor_repeated')
        seen.add(cursor)
        pr, title, body = pull_request_page(graphql(owner, name, number, cursor), repo, number, head)
        links = native_links(pr.get('closingIssuesReferences'))
        page_total, has_next, cursor, page_commits = commit_page(pr.get('commits'), total)
        total = page_total
        commits.extend(page_commits)
        if len(commits) > COMMIT_CAP:
            raise GuardError('commit_limit')
        if not has_next:
            break
    else:
        raise GuardError('commit_limit')
    if total is None or total == 0 or len(commits) != total or commits[-1][0] != head:
        raise GuardError('last_commit_not_head' if commits and commits[-1][0] != head else 'commit_count_mismatch')
    found = []
    found.extend(closing_references(body, 'body', repo))
    found.extend(closing_references(title, 'title', repo))
    for oid, message in commits:
        found.extend(closing_references(message, 'commit ' + oid, repo))
    native = set(links)
    unverified = [item for item in found if item[0] not in native]
    if unverified:
        lines = ['unverified-closing-reference']
        lines.extend('%s %s' % item for item in unverified)
        lines.append(REMEDY)
        raise GuardError('\n'.join(lines), 1)
    return {
        'repo': repo,
        'pr': number,
        'head': head,
        'commit_count': total,
        'native_links': sorted(native),
        # The caller re-reads these immediately before merge. A later edit of
        # either one is a different text than the text this check accepted.
        'title': title,
        'body': body,
    }


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', required=True)
    parser.add_argument('--pr', required=True)
    parser.add_argument('--head', required=True)
    args = parser.parse_args(argv)
    if not REPO.fullmatch(args.repo) or not args.pr.isdigit() or args.pr == '0' or not SHA.fullmatch(args.head):
        parser.error('--repo OWNER/REPO, --pr N, and --head <40-hex SHA> are required')
    return args.repo.lower(), int(args.pr), args.head


def main(argv):
    try:
        repo, number, head = parse_args(argv)
        report = evaluate(repo, number, head)
    except GuardError as exc:
        text = str(exc)
        if exc.code != 1:
            text = 'closing-reference-indeterminate: ' + text
        sys.stderr.write(text + '\n')
        return exc.code
    json.dump(report, sys.stdout, sort_keys=True)
    sys.stdout.write('\n')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
