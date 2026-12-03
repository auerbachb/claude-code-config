#!/usr/bin/env python3
"""Collect read-only GitHub evidence within an explicit Eastern workday window."""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

LIMIT = 100
PR_FIELDS = "number,title,url,body,author,additions,deletions,closingIssuesReferences"


def previous_workday(end, eastern):
    def observed(day):
        return day + dt.timedelta(days={5: -1, 6: 1}.get(day.weekday(), 0))

    def nth(year, month, weekday, occurrence):
        first = dt.date(year, month, 1)
        return first + dt.timedelta(days=(weekday - first.weekday()) % 7 + 7 * (occurrence - 1))

    day = end.astimezone(eastern).date() - dt.timedelta(days=1)
    holidays = set()
    for year in (day.year - 1, day.year, day.year + 1):
        for month, number in ((1, 1), (7, 4), (11, 11), (12, 25)):
            holidays.add(observed(dt.date(year, month, number)))
        if year >= 2021:
            holidays.add(observed(dt.date(year, 6, 19)))
        holidays.update(nth(year, m, wd, n) for m, wd, n in ((1, 0, 3), (2, 0, 3), (9, 0, 1), (10, 0, 2)))
        last_may = dt.date(year, 5, 31)
        holidays.add(last_may - dt.timedelta(days=last_may.weekday()))
        thanksgiving = nth(year, 11, 3, 4)
        holidays.update((thanksgiving, thanksgiving + dt.timedelta(days=1)))
    while day.weekday() >= 5 or day in holidays:
        day -= dt.timedelta(days=1)
    return dt.datetime.combine(day, dt.time(12), eastern)


def timestamp(value, eastern):
    if re.fullmatch(r"\d{4}-\d\d-\d\d", value):
        return dt.datetime.combine(dt.date.fromisoformat(value), dt.time(), eastern)
    stamp = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if stamp.utcoffset() is None:
        raise ValueError("An explicit timestamp needs a UTC offset")
    return stamp


def github(*args):
    env = dict(os.environ, GH_PROMPT_DISABLED="1")
    env.pop("GH_REPO", None)
    try:
        p = subprocess.run(["gh", *args], capture_output=True, text=True, env=env, timeout=90)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ValueError("GitHub CLI unavailable or timed out") from exc
    if p.returncode:
        raise ValueError("GitHub read failed; check repository access, authentication and rate limits")
    return json.loads(p.stdout)


def read_history(repo, start, end, zone):
    # gh search supports timestamp ranges. Filter the returned timestamps again
    # to implement an exclusive lower boundary and an inclusive upper boundary.
    def iso(t):
        return t.astimezone(dt.timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")

    # GitHub search accepts whole seconds. Round outward before the exact local filter.
    search_end = end.astimezone(dt.timezone.utc)
    if search_end.microsecond:
        search_end += dt.timedelta(microseconds=1_000_000 - search_end.microsecond)
    interval = f"{iso(start)}..{iso(search_end)}"
    sections = {}
    for key, command, state, field in (("merged", "pr", "merged", "mergedAt"),
                                      ("closed", "issue", "closed", "closedAt"),
                                      ("open_now", "pr", "open", "createdAt")):
        fields = PR_FIELDS if command == "pr" else "number,title,url"
        filters = ["--author", "@me"] if key == "open_now" else ["--search", f"{state}:{interval}"]
        try:
            raw = github(command, "list", "--repo", repo, "--state", state, *filters,
                         "--json", fields + "," + field, "--limit", str(LIMIT + 1))
            if not isinstance(raw, list):
                raise ValueError("GitHub list response unavailable")
            items = raw if key == "open_now" else [v for v in raw if start < timestamp(v[field], zone) <= end]
            # The sentinel is checked before time filtering: there may be additional matching items.
            section = {"state": "partial" if len(raw) > LIMIT else "complete", "items": items[:LIMIT]}
            if section["state"] == "partial":
                section["reason"] = f"Read bound of {LIMIT} items; narrow the interval for full counts"
            if command == "pr":
                for pr in section["items"]:
                    # Summaries can need source material even with a checked-off template.
                    # Return native closing links; automatically read the first for a brief body.
                    links = pr["closingIssuesReferences"]
                    text = re.sub(r"<!--.*?-->", "", pr["body"] or "", flags=re.S).strip()
                    if len(text) >= 160 or not links:
                        continue
                    link = links[0]
                    url = urlsplit(link["url"])
                    if f"{url.netloc}{url.path}".lower() != f"{repo}/issues/{link['number']}".lower():
                        pr["linked_issue_status"] = "outside repository scope"
                        continue
                    try:
                        pr["linked_issue"] = github("issue", "view", str(link["number"]), "--repo", repo,
                                                    "--json", "number,title,body,url")
                    except ValueError as exc:
                        pr["linked_issue_status"] = str(exc)
                        section["state"] = "partial"
                        section.setdefault("reason", "Linked issue context unavailable")
            sections[key] = section
        except (ValueError, TypeError, KeyError) as exc:
            sections[key] = {"state": "unavailable", "reason": str(exc)}
    return sections


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", action="append", help="OWNER/REPO or HOST/OWNER/REPO; repeat for multiple repositories")
    parser.add_argument("--since", help="Exclusive lower bound (ISO date or timestamp with offset)")
    parser.add_argument("--until", help="Inclusive upper bound (ISO date or timestamp with offset); default now")
    args = parser.parse_args()
    try:
        zone = ZoneInfo("America/New_York")
        now = dt.datetime.now(dt.timezone.utc)
        end = timestamp(args.until, zone) if args.until else now
        start = timestamp(args.since, zone) if args.since else previous_workday(end, zone)
        if start >= end or end > now:
            parser.error("the start must precede the end, and the end must be in the past or present")
    except (ValueError, ZoneInfoNotFoundError) as exc:
        parser.error(str(exc))
    report = {"since_exclusive": start.isoformat(), "until_inclusive": end.isoformat(),
              "open_snapshot_as_of": now.isoformat(), "repositories": [], "complete": True}
    seen = set()
    for target in args.repo or [None]:
        if target is not None and not re.fullmatch(r"[\w.][\w.-]*(?:/[\w.][\w.-]*){1,2}", target):
            parser.error("expected OWNER/REPO or HOST/OWNER/REPO")
        row = {"repository": target}
        try:
            repo = github("repo", "view", *([target] if target else []), "--json", "nameWithOwner,url")
            url = urlsplit(repo["url"])
            if not url.hostname:
                raise ValueError("Repository host unavailable")
            scoped = f"{url.hostname}/{repo['nameWithOwner']}"
            if scoped.lower() in seen:
                continue
            seen.add(scoped.lower())
            row["repository"] = scoped
            row.update(read_history(scoped, start, end, zone))
            if any(row[k]["state"] != "complete" for k in ("merged", "closed", "open_now")):
                report["complete"] = False
        except (ValueError, TypeError, KeyError) as exc:
            row["error"] = str(exc)
            report["complete"] = False
        report["repositories"].append(row)
    print(json.dumps(report, indent=2))
    return 0 if report["complete"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
