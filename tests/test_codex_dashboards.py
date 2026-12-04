"""Exercise both installed skill helpers in an unrelated project with read-only gh fixtures."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SKILLS = ROOT / ".codex" / "skill-src"
REPO = {"nameWithOwner": "org/project", "url": "https://github.example/org/project"}
HEAD = "a" * 40
FAKE_GH = """#!/usr/bin/env python3
import json, os, sys
assert 'GH_REPO' not in os.environ
args = sys.argv[1:]
path = os.environ['GH_FIXTURE']
with open(path) as f: steps = json.load(f)
assert steps, 'unexpected command'
step = steps.pop(0)
with open(path, 'w') as f: json.dump(steps, f)
assert args[:len(step['start'])] == step['start'], args
for wanted in step.get('has', []): assert wanted in args, (wanted,args)
for wanted in step.get('contains', []): assert any(wanted in a for a in args), (wanted,args)
if 'error' in step: sys.exit(step['error'])
print(json.dumps(step['result']))
"""


def gh(start, result=None, has=(), contains=(), error=None):
    step = {"start": start, "result": result, "has": list(has), "contains": list(contains)}
    if error:
        step["error"] = error
    return step


def page(nodes, total=None, cursor=None):
    return {"nodes": nodes, "totalCount": len(nodes) if total is None else total,
            "pageInfo": {"hasNextPage": bool(cursor), "endCursor": cursor}}


def graphql(query, result, *args):
    return gh(["api", "--hostname", "github.example", "graphql"], {"data": {"repository": result}},
              ["owner=org", "name=project", *args], [query])


def listed(number=42):
    return {"number": number, "title": "Ship a result", "url": REPO["url"] + "/pull/" + str(number),
            "updatedAt": "2020-11-10T12:00:00Z", "headRefOid": HEAD}


def pull():
    return {"state": "OPEN", "headRefOid": HEAD, "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN",
            "isDraft": False, "reviewDecision": "APPROVED",
            "commits": {"nodes": [{"commit": {"oid": HEAD, "committedDate": "2020-11-09T10:00:00Z",
                          "statusCheckRollup": {"state": "FAILURE", "contexts": {"nodes": [
                              {"__typename": "StatusContext", "context": "legacy", "state": "FAILURE"}],
                              "totalCount": 1}}}}]},
            "reviews": {"pageInfo": {"hasPreviousPage": True}, "nodes": [
                {"commit": {"oid": "0" * 40}, "state": "APPROVED"},
                {"commit": {"oid": HEAD}, "state": "COMMENTED", "author": {"login": "pat"},
                 "authorAssociation": "MEMBER", "submittedAt": "2020-11-09T11:00:00Z"}]},
            "reviewThreads": page([{"isResolved": True, "isOutdated": False}], 2, "next")}


def historical_pr(number=7, stamp="2020-11-30T16:59:00Z"):
    return {"number": number, "mergedAt": stamp, "additions": 8, "deletions": 2,
            "author": {"login": "pat"}, "title": "Show report", "body": "Fixes #8",
            "url": REPO["url"] + "/pull/" + str(number),
            "closingIssuesReferences": [{"number": 8, "url": REPO["url"] + "/issues/8"}]}


class InstalledDashboards(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name)
        self.project = base / "another project" / "nested"
        self.project.mkdir(parents=True)
        self.install = base / "installed skills"
        for name in ("pr-status", "standup"):
            shutil.copytree(SKILLS / name, self.install / name)
        (base / "gh").write_text(FAKE_GH)
        (base / "gh").chmod(0o755)
        self.fixture = base / "gh-sequence.json"
        self.env = dict(os.environ, PATH=str(base) + os.pathsep + os.environ["PATH"],
                        HOME=str(base / "unused home"), GH_REPO="unrelated/leak", GH_FIXTURE=str(self.fixture))

    def invoke(self, skill, steps, *args, status=0):
        self.fixture.write_text(json.dumps(steps))
        helper = self.install / skill / "scripts" / (skill.replace("-", "_") + ".py")
        p = subprocess.run([sys.executable, str(helper), *args], cwd=self.project, env=self.env,
                           capture_output=True, text=True)
        self.assertEqual(p.returncode, status, p.stdout + p.stderr)
        self.assertEqual(json.loads(self.fixture.read_text()), [])
        self.assertEqual(list(self.project.iterdir()), [])
        self.assertFalse(Path(self.env["HOME"]).exists())
        return json.loads(p.stdout)

    def test_dashboard_uses_head_bound_checks_and_every_thread_page(self):
        first, second = listed(), listed(43)
        missing = pull()
        missing["headRefOid"] = "b" * 40
        report = self.invoke("pr-status", [
            gh(["repo", "view", "--json"], REPO),
            graphql("OpenPulls", dict(REPO, viewerPermission="READ", pullRequests=page([first], 2, "list2"))),
            graphql("OpenPulls", dict(REPO, viewerPermission="READ", pullRequests=page([second], 2)), "cursor=list2"),
            graphql("PullEvidence", {"pullRequest": pull()}, "number=42"),
            graphql("MoreThreads", {"pullRequest": {"state": "OPEN", "headRefOid": HEAD,
                    "reviewThreads": page([{"isResolved": False, "isOutdated": True}], 2)}}, "cursor=next"),
            graphql("PullEvidence", {"pullRequest": missing}, "number=43"),
        ], status=1)
        self.assertFalse(report["complete"])
        self.assertEqual(report["viewer_permission"], "READ")
        a, b = report["pull_requests"]
        self.assertNotIn("evidence", b)
        self.assertIn("HEAD changed", b["error"])
        e = a["evidence"]
        self.assertEqual((e["unresolved"], e["unresolved_outdated"]), (1, 1))
        self.assertEqual((e["checks"]["head"], e["checks"]["state"]), (HEAD, "FAILURE"))
        self.assertEqual([r["reviewer"] for r in e["head_reviews"]], ["pat"])
        self.assertIs(e["head_reviews"][0]["predates_head"], False)
        self.assertFalse(e["review_history_complete"])
        self.assertIn("unavailable", report["merge_gate"])
        self.assertIn("unavailable", report["cr_quota"])

    def test_empty_and_denied_are_distinct(self):
        for skill in ("pr-status", "standup"):
            report = self.invoke(skill, [gh(["repo", "view", "org/hidden"], error=1)],
                                 "--repo", "org/hidden", status=1)
            self.assertFalse(report["complete"])
        report = self.invoke("pr-status", [gh(["repo", "view"], REPO),
                             graphql("OpenPulls", dict(REPO, viewerPermission="READ", pullRequests=page([])))])
        self.assertTrue(report["complete"])
        self.assertEqual(report["pull_requests"], [])

    def test_standup_thanksgiving_window_and_attributed_bodies(self):
        target = "github.example/org/project"
        exact = historical_pr(6, "2020-11-25T17:00:00Z")
        steps = [gh(["repo", "view", "--json"], REPO),
                 gh(["pr", "list"], [historical_pr(), exact], ["--repo", target, "merged",
                    "merged:2020-11-25T17:00:00Z..2020-11-30T17:00:00Z", "101"]),
                 gh(["issue", "view", "8"], {"title": "User-visible benefit", "body": "Enabled reporting"},
                    [target]),
                 gh(["issue", "list"], [{"number": 8, "closedAt": "2020-11-30T17:00:00Z"}], [target]),
                 gh(["pr", "list"], [], [target, "open", "@me"])]
        result = self.invoke("standup", steps, "--until", "2020-11-30T12:00:00-05:00")
        self.assertEqual(result["since_exclusive"], "2020-11-25T12:00:00-05:00")
        row = result["repositories"][0]
        self.assertEqual([p["number"] for p in row["merged"]["items"]], [7])
        self.assertEqual(row["merged"]["items"][0]["linked_issue"]["body"], "Enabled reporting")
        self.assertEqual(len(row["closed"]["items"]), 1)
        self.assertEqual(row["open_now"]["items"], [])
        self.assertTrue(result["complete"])

    def test_standup_fractional_boundaries(self):
        window = "2020-07-07T12:59:59Z..2020-07-07T13:00:01Z"
        bounds = ("2020-07-07T12:59:59.900Z", "2020-07-07T13:00:00.750Z")
        closed = [{"number": n, "closedAt": stamp} for n, stamp in enumerate(
            (bounds[0], "2020-07-07T13:00:00.125Z", bounds[1], "2020-07-07T13:00:00.751Z"))]
        steps = [gh(["repo", "view"], REPO), gh(["pr", "list"], [], ["merged:" + window]),
                 gh(["issue", "list"], closed, ["closed:" + window]), gh(["pr", "list"], [])]
        report = self.invoke("standup", steps, "--since", bounds[0], "--until", bounds[1])
        self.assertEqual([item["number"] for item in report["repositories"][0]["closed"]["items"]], [1, 2])

    def test_standup_partial_sources_cutoff_and_scope(self):
        explicit = ["--repo", "org/project", "--since", "2020-07-01", "--until", "2020-07-07T13:00:00Z"]
        h = historical_pr(stamp="2020-07-02T14:00:00Z")
        h["closingIssuesReferences"] = [{"number": 1, "url": "https://github.example/other/repo/issues/1"}]
        many = [{"number": i, "closedAt": "2020-07-06T13:00:00Z"} for i in range(101)]
        report = self.invoke("standup", [gh(["repo", "view", "org/project"], REPO),
            gh(["pr", "list"], [h], ["merged:2020-07-01T04:00:00Z..2020-07-07T13:00:00Z"]),
            gh(["issue", "list"], many), gh(["pr", "list"], error=1)], *explicit, status=1)
        row = report["repositories"][0]
        self.assertEqual(row["merged"]["items"][0]["linked_issue_status"], "outside repository scope")
        self.assertEqual((row["closed"]["state"], len(row["closed"]["items"])), ("partial", 100))
        self.assertEqual(row["open_now"]["state"], "unavailable")
        self.assertNotIn("items", row["open_now"])

    def test_denied_repo_does_not_hide_another_repo(self):
        steps = [gh(["repo", "view", "org/hidden"], error=1), gh(["repo", "view", "org/project"], REPO),
                 gh(["pr", "list"], []), gh(["issue", "list"], []), gh(["pr", "list"], [])]
        result = self.invoke("standup", steps, "--repo", "org/hidden", "--repo", "org/project", status=1)
        denied, visible = result["repositories"]
        self.assertIn("error", denied)
        self.assertEqual(visible["merged"], {"state": "complete", "items": []})

    def test_calendar_matches_observed_cross_year_and_dst(self):
        for until, expected in [("2020-06-20T19:00:00Z", "2020-06-19T12:00:00-04:00"),
                                ("2021-06-19T19:00:00Z", "2021-06-17T12:00:00-04:00"),
                                ("2022-01-03T19:00:00Z", "2021-12-30T12:00:00-05:00"),
                                ("2020-03-09T18:00:00Z", "2020-03-06T12:00:00-05:00"),
                                ("2020-07-06T18:00:00Z", "2020-07-02T12:00:00-04:00")]:
            result = self.invoke("standup", [gh(["repo", "view"], error=1)], "--until", until, status=1)
            self.assertEqual(result["since_exclusive"], expected)


if __name__ == "__main__":
    unittest.main()
