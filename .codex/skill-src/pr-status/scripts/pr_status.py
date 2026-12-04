#!/usr/bin/env python3
"""Read GitHub PR evidence for the invoking repository without invoking its code."""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
from urllib.parse import urlsplit


LIST = """query OpenPulls($owner:String!, $name:String!, $cursor:String) {
 repository(owner:$owner,name:$name) { nameWithOwner viewerPermission
  pullRequests(first:40,after:$cursor,states:OPEN,orderBy:{field:UPDATED_AT,direction:DESC}) {
   totalCount pageInfo {hasNextPage endCursor}
   nodes {number title url updatedAt headRefOid} } } }"""
INFO = """query PullEvidence($owner:String!, $name:String!, $number:Int!) {
 repository(owner:$owner,name:$name) { pullRequest(number:$number) {
  state headRefOid isDraft mergeable mergeStateStatus reviewDecision
  commits(last:1) {nodes {commit {oid committedDate statusCheckRollup {state
   contexts(first:100) {totalCount nodes {__typename
    ... on CheckRun {name status conclusion}
    ... on StatusContext {context state} } } } } } }
  reviews(last:50) {pageInfo {hasPreviousPage} nodes {
   author {login} authorAssociation submittedAt state commit {oid} }}
  reviewThreads(first:100) {totalCount nodes {isResolved isOutdated}
    pageInfo {hasNextPage endCursor} }
 } } }"""
THREADS = """query MoreThreads($owner:String!, $name:String!, $number:Int!, $cursor:String!) {
 repository(owner:$owner,name:$name) { pullRequest(number:$number) {state headRefOid
  reviewThreads(first:100,after:$cursor) {totalCount nodes {isResolved isOutdated}
    pageInfo {hasNextPage endCursor} } } } }"""


def read_gh(*args):
    env = dict(os.environ, GH_PROMPT_DISABLED="1")
    env.pop("GH_REPO", None)
    try:
        result = subprocess.run(["gh", *args], capture_output=True, text=True, env=env, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ValueError("GitHub CLI unavailable or timed out") from exc
    if result.returncode:
        raise ValueError("GitHub read failed; check repository access, authentication and rate limits")
    return json.loads(result.stdout)


def graphql(host, owner, name, query, number=None, cursor=None):
    args = ["api", "--hostname", host, "graphql", "-f", "query=" + query,
            "-f", "owner=" + owner, "-f", "name=" + name]
    if number is not None:
        args.extend(["-F", "number=" + str(number)])
    if cursor is not None:
        args.extend(["-f", "cursor=" + cursor])
    response = read_gh(*args)
    if response.get("errors") or not (response.get("data") or {}).get("repository"):
        raise ValueError("Repository or requested GitHub fields unavailable")
    return response["data"]["repository"]


def next_page(connection, cursors):
    page = connection["pageInfo"]
    if not page["hasNextPage"]:
        return None
    cursor = page["endCursor"]
    if not cursor or cursor in cursors:
        raise ValueError("Incomplete GitHub pagination")
    cursors.add(cursor)
    return cursor


def evidence(call, row):
    head, number = row["headRefOid"], row["number"]
    pr = call(INFO, number=number)["pullRequest"]

    def same_head(value):
        if not value or value["state"] != "OPEN" or value["headRefOid"] != head:
            raise ValueError("Pull request closed or HEAD changed during the read; refresh")

    same_head(pr)
    commit = pr["commits"]["nodes"][-1]["commit"]
    if commit["oid"] != head:
        raise ValueError("Check data does not match the listed HEAD; refresh")
    rollup = commit["statusCheckRollup"]
    checks = None
    if rollup:
        contexts = rollup["contexts"]
        checks = {"head": head, "state": rollup["state"], "contexts": contexts["nodes"],
                  "total": contexts["totalCount"], "complete": len(contexts["nodes"]) == contexts["totalCount"]}

    connection = pr["reviewThreads"]
    total = connection["totalCount"]
    seen, unresolved, outdated = 0, 0, 0
    cursors = set()
    while True:
        if connection["totalCount"] != total:
            raise ValueError("Thread set changed during pagination; refresh")
        for thread in connection["nodes"]:
            seen += 1
            if thread["isResolved"] is False:
                unresolved += 1
                outdated += int(thread["isOutdated"])
        cursor = next_page(connection, cursors)
        if cursor is None:
            break
        page = call(THREADS, number=number, cursor=cursor)["pullRequest"]
        same_head(page)
        connection = page["reviewThreads"]
    if seen != total:
        raise ValueError("Incomplete review-thread read")

    reviews = pr["reviews"]
    recent = []

    def parse_time(value):
        return dt.datetime.fromisoformat(value.replace("Z", "+00:00")) if value else None

    committed_at = parse_time(commit["committedDate"])
    for review in reviews["nodes"]:
        if (review["commit"] or {}).get("oid") == head:
            submitted_at = parse_time(review["submittedAt"])
            recent.append({"reviewer": (review["author"] or {}).get("login"),
                           "association": review["authorAssociation"], "state": review["state"],
                           "submitted_at": review["submittedAt"],
                           "predates_head": submitted_at < committed_at if submitted_at and committed_at else None})
    return {"draft": pr["isDraft"], "mergeable": pr["mergeable"], "merge_state": pr["mergeStateStatus"],
            "review_decision": pr["reviewDecision"], "head_committed_at": commit["committedDate"],
            "checks": checks, "head_reviews": recent, "review_history_complete": not reviews["pageInfo"]["hasPreviousPage"],
            "unresolved": unresolved, "unresolved_outdated": outdated}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", help="OWNER/REPO (optional HOST/OWNER/REPO)")
    args = parser.parse_args()
    report = {"repository": args.repo, "pull_requests": [], "complete": False,
              "merge_gate": "unavailable: provider-specific policy was not evaluated",
              "cr_quota": "unavailable: provider usage ledger was not read"}
    try:
        if args.repo and not re.fullmatch(r"[\w.][\w.-]*(?:/[\w.][\w.-]*){1,2}", args.repo):
            parser.error("expected OWNER/REPO or HOST/OWNER/REPO")
        target = [args.repo] if args.repo else []
        repo = read_gh("repo", "view", *target, "--json", "nameWithOwner,url")
        owner, name = repo["nameWithOwner"].split("/")
        host = urlsplit(repo["url"]).hostname
        if not host:
            raise ValueError("Repository host unavailable")
        report["repository"] = repo["url"]

        def call(query, **params):
            return graphql(host, owner, name, query, **params)

        cursor, cursors, numbers = None, set(), set()
        # Capture list pages before collecting per-PR evidence so paging is short-lived.
        while True:
            data = call(LIST, cursor=cursor)
            if data["nameWithOwner"].lower() != f"{owner}/{name}".lower():
                raise ValueError("Repository scope changed during the read")
            report["viewer_permission"] = data["viewerPermission"]
            conn = data["pullRequests"]
            for row in conn["nodes"]:
                if row["number"] in numbers:
                    raise ValueError("Open PR list changed during pagination; refresh")
                numbers.add(row["number"])
                report["pull_requests"].append(row)
            cursor = next_page(conn, cursors)
            if cursor is None:
                if len(numbers) != conn["totalCount"]:
                    raise ValueError("Incomplete open PR list; refresh")
                break
        report["complete"] = True
        for row in report["pull_requests"]:
            try:
                row["evidence"] = evidence(call, row)
            except (ValueError, KeyError, TypeError, IndexError) as exc:
                row["error"] = str(exc)
                report["complete"] = False
    except (ValueError, KeyError, TypeError, IndexError) as exc:
        report["error"] = str(exc)
    print(json.dumps(report, indent=2))
    return 0 if report["complete"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
