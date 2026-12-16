"""Active-day worktree cleanup (issue #2850): remove linked worktrees, merged or
not, that have gone N *active* days untouched. An active day is a local
calendar date with any Claude transcript activity; idle dates never count
(owner ruling 2026-12-15: "count only active days", no restart rule).

Only the checkout folder goes. The branch ref is never written, so committed
work survives. Never removed: the main checkout, the caller's checkout, the
skills worktree, detached or dirty checkouts, untracked or protected dotenv
files, checkouts a live process uses as cwd, worktrees holding another
registered worktree, held locks, and anything that is not a registered
worktree (for example a plain folder under the worktrees directory).
Removal is plain `git worktree remove` -- never forced, never recursive rm.
"""
import argparse
from datetime import date, datetime, timezone
import importlib.util
import json
import os
from pathlib import Path
import re
import sys
import time

_spec = importlib.util.spec_from_file_location(
    "finished_cleanup", Path(__file__).with_name("stale-cleanup-finished.py"))
finished = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(finished)
Unknown, Skip, run, checked, canonical = (finished.Unknown, finished.Skip, finished.run,
                                         finished.checked, finished.canonical)

TS = re.compile(rb'"timestamp"\s*:\s*"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.\d+)?(Z|[+-]\d{2}:?\d{2})?"')
CWD = re.compile(rb'"cwd"\s*:\s*"((?:[^"\\]|\\.){1,4096})"')
WINDOW_DAYS = 120
BUCKET = 900  # every real UTC offset is a multiple of 15 minutes
WALK_LIMIT = int(os.environ.get("STALE_CLEANUP_ACTIVE_WALK_LIMIT", "300000"))
PRUNE_DIRS = {".git", "node_modules"}
LOCK_PID = re.compile(r"\bpid[ =:]*(\d+)\b", re.I)


def local_date(ts):
    return datetime.fromtimestamp(ts).date()


def parse_ts(raw, zone):
    stamp = datetime.strptime(raw.decode(), "%Y-%m-%dT%H:%M:%S")
    if not zone or zone == b"Z":
        return stamp.replace(tzinfo=timezone.utc).timestamp()
    text = zone.decode().replace(":", "")
    offset = (int(text[1:3]) * 3600 + int(text[3:5]) * 60) * (1 if text[0] == "+" else -1)
    return stamp.replace(tzinfo=timezone.utc).timestamp() - offset


# The run budget counts from process start: transcript loading and detection
# spend it too, so the whole run stays inside the daily sweep's 1800s timeout.
PROCESS_START = time.monotonic()


class BudgetSpent(Exception):
    """The run budget ran out mid-scan; the history read so far is partial."""


class Activity:
    """Active local dates plus the latest transcript event per cwd."""

    def __init__(self, projects, now, cache_path=None, deadline=None):
        self.projects, self.now, self.cache_path = Path(projects), now, cache_path
        self.deadline = deadline
        self.dates, self.cwd_latest, self.errors = set(), {}, []

    def _scan_file(self, path, size):
        dates, cwds = set(), {}

        def take(lines):
            for count, line in enumerate(lines):
                if self.deadline is not None and count % 2000 == 0 and time.monotonic() > self.deadline:
                    raise BudgetSpent()
                match = TS.search(line)
                if not match:
                    continue
                try:
                    ts = parse_ts(match.group(1), match.group(2))
                except (ValueError, OverflowError):
                    continue
                if ts > self.now + 86400:
                    continue
                dates.add(int(ts // BUCKET) * BUCKET)
                where = CWD.search(line)
                if where:
                    try:
                        cwd = json.loads(b'"' + where.group(1) + b'"')
                    except ValueError:
                        continue
                    if isinstance(cwd, str) and cwd.startswith("/") and ts > cwds.get(cwd, 0):
                        cwds[cwd] = ts

        # Stream every line, whatever the size: a skipped stretch could hide
        # the latest cwd event for a checkout and make it look older.
        with open(path, "rb") as stream:
            take(stream)
        return dates, cwds

    def load(self):
        cache = {}
        if self.cache_path and Path(self.cache_path).exists():
            try:
                stored = json.loads(Path(self.cache_path).read_text())
                cache = stored.get("files", {}) if stored.get("version") == 2 else {}
                if not isinstance(cache, dict):
                    cache = {}
            except (OSError, ValueError, AttributeError):
                cache = {}
        fresh = {}
        if not self.projects.is_dir():
            self.errors.append("activity_source_missing")
            return self
        floor = self.now - WINDOW_DAYS * 86400
        for here, dirs, files in os.walk(self.projects, onerror=lambda e: self.errors.append("activity_unreadable")):
            dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(here, d))]
            if self.deadline is not None and time.monotonic() > self.deadline:
                # Partial history could make a busy worktree look idle.
                self.errors.append("run_budget_exhausted")
                break
            for name in files:
                if not name.endswith(".jsonl"):
                    continue
                if self.deadline is not None and time.monotonic() > self.deadline:
                    self.errors.append("run_budget_exhausted")
                    break
                path = os.path.join(here, name)
                try:
                    info = os.lstat(path)
                except OSError:
                    self.errors.append("activity_unreadable")
                    continue
                if not os.path.isfile(path) or os.path.islink(path) or info.st_mtime < floor:
                    continue
                key = [info.st_size, info.st_mtime_ns]
                entry = cache.get(path)
                if not (isinstance(entry, dict) and entry.get("key") == key):
                    try:
                        dates, cwds = self._scan_file(path, info.st_size)
                    except BudgetSpent:
                        self.errors.append("run_budget_exhausted")
                        break
                    except OSError:
                        self.errors.append("activity_unreadable")
                        continue
                    dates.add(int(info.st_mtime // BUCKET) * BUCKET)
                    entry = {"key": key, "buckets": sorted(dates), "cwds": cwds}
                fresh[path] = entry
                # The cache holds UTC 15-minute buckets, never local dates, so
                # a timezone change (TZ or system) is applied on every run.
                self.dates.update(local_date(b).isoformat() for b in entry.get("buckets", []))
                for cwd, ts in entry.get("cwds", {}).items():
                    if ts > self.cwd_latest.get(cwd, 0):
                        self.cwd_latest[cwd] = ts
        if self.cache_path and not self.errors:
            try:
                tmp = Path(str(self.cache_path) + ".tmp")
                fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
                with os.fdopen(fd, "w") as stream:
                    json.dump({"version": 2, "files": fresh}, stream)
                os.replace(tmp, self.cache_path)
            except OSError:
                pass  # a cache write failure only costs the next run a rescan
        return self

    def count_after(self, touch_ts, today):
        """Completed active dates strictly after the touch date, before today."""
        start = local_date(touch_ts).isoformat()
        end = today.isoformat()
        return sum(1 for d in self.dates if start < d < end)


def pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except (PermissionError, OverflowError, ValueError):
        return True
    return True


class ActiveSweep(finished.Sweep):
    def __init__(self, root, caller, threshold, activity, now, budget):
        super().__init__(root, caller)
        self.threshold, self.activity, self.now, self.budget = threshold, activity, now, budget
        self.started = PROCESS_START
        self.today = local_date(now)
        self.report = {"active_days_scan": "complete", "threshold": threshold,
                       "today": self.today.isoformat(),
                       "active_dates_total": 0, "recent_active_dates": [],
                       "active_day_candidates": [], "active_day_kept": [],
                       "active_day_unknown": [], "budget_exhausted": False}

    def worktrees(self):
        """Porcelain records with the lock reason kept (finished drops it)."""
        raw = self.git("worktree", "list", "--porcelain", "-z")
        records, row = [], {}
        for field in raw.split("\0"):
            if not field:
                if row:
                    if not row.get("path") or not row.get("head_sha"):
                        raise Unknown("worktree_record_unknown")
                    records.append(row)
                    row = {}
                continue
            if field.startswith("worktree "):
                row["path"] = field[9:]
            elif field.startswith("HEAD "):
                row["head_sha"] = field[5:]
            elif field.startswith("branch refs/heads/"):
                row["branch"] = field[18:]
            elif field == "locked" or field.startswith("locked "):
                row["locked"] = True
                row["lock_reason"] = field[7:]
            elif field == "detached":
                row["branch"] = ""
            elif field == "prunable" or field.startswith("prunable "):
                row["prunable"] = True
        if row or not records:
            raise Unknown("worktree_enumeration_incomplete")
        return records

    def census(self):
        """lsof cwd census. Unlike the finished mode, a running desktop app is
        not itself a reason to keep everything: a live cwd is what protects a
        checkout, and an incomplete census still keeps all of them."""
        code, output, errors = run(["lsof", "-nP", "-a", "-d", "cwd", "-F", "pn"], self.root, finished.LSOF_TIMEOUT)
        if code or errors or not output.strip():
            raise Unknown("process_check_unknown")
        cwds = []
        for line in output.splitlines():
            if line.startswith("n/"):
                try:
                    cwds.append(os.path.realpath(line[1:]))
                except OSError:
                    raise Unknown("process_check_unknown")
            elif not (line.startswith("p") and line[1:].isdigit()):
                raise Unknown("process_check_unknown")
        if not cwds:
            raise Unknown("process_check_unknown")
        self.cwds = cwds

    def lock_state(self, row):
        if not row.get("locked"):
            return None
        match = LOCK_PID.search(row.get("lock_reason", ""))
        if match and not pid_alive(int(match.group(1))):
            return "stale"
        raise Skip("locked")

    def walk(self, path):
        """Newest mtime in the checkout outside .git/node_modules, plus the
        protected-dotenv check, in one bounded pass."""
        newest, seen, errors = 0.0, 0, []
        for here, dirs, files in os.walk(path, onerror=errors.append):
            dirs[:] = [d for d in dirs if d not in PRUNE_DIRS]
            for name in dirs + files:
                low = name.lower()
                if (low == ".env" or low.startswith(".env.")) and not re.fullmatch(
                        r"\.env\.(example|sample|template)", name, re.I):
                    raise Skip("protected_env_files")
                seen += 1
                if seen > WALK_LIMIT:
                    raise Unknown("touch_walk_limit")
                try:
                    newest = max(newest, os.lstat(os.path.join(here, name)).st_mtime)
                except OSError:
                    errors.append(name)
            try:
                newest = max(newest, os.lstat(here).st_mtime)
            except OSError:
                errors.append(here)
        if errors:
            raise Unknown("touch_walk_unreadable")
        return newest

    def last_touch(self, path, branch):
        sources = {"files": self.walk(path)}
        gitdir = self.git("rev-parse", "--absolute-git-dir", worktree=path).strip()
        meta = [os.path.join(gitdir, n) for n in ("HEAD", "index", "logs/HEAD")]
        meta += [os.path.join(self.common, "logs/refs/heads", branch),
                 os.path.join(self.common, "refs/heads", branch)]
        git_ts = 0.0
        for item in meta:
            try:
                git_ts = max(git_ts, os.lstat(item).st_mtime)
            except FileNotFoundError:
                continue
            except OSError as exc:
                raise Unknown("git_metadata_unreadable") from exc
        sources["git"] = git_ts
        sources["transcript"] = max([ts for cwd, ts in self.activity.cwd_latest.items()
                                     if cwd == path or cwd.startswith(path + "/")] or [0.0])
        source = max(sources, key=sources.get)
        if sources[source] <= 0:
            raise Unknown("last_touch_unknown")
        return sources[source], source

    def canon(self, path):
        try:
            return canonical(path, self.root)
        except Unknown:
            return path

    def verify(self, row, registered, refresh=False):
        if row.get("prunable"):
            raise Skip("prunable_registration")
        path = canonical(row["path"], self.root)
        if path == self.root:
            raise Skip("main_worktree")
        if self.caller == path or self.caller.startswith(path + "/"):
            raise Skip("caller_worktree")
        if path in self.skills:
            raise Skip("skills_worktree")
        branch = row.get("branch", "")
        if not branch:
            raise Skip("detached_head")
        if any(p != path and p.startswith(path + "/") for p in registered):
            raise Skip("nested_worktree")
        if any(part in path for part in ("/.codex/worktrees/", "/.cursor/worktrees/")):
            raise Skip("other_tool_worktree")
        lock = self.lock_state(row)
        common = self.git("rev-parse", "--git-common-dir", worktree=path).strip()
        if canonical(os.path.join(path, common), self.root) != self.common:
            raise Unknown("worktree_repository_unknown")
        actual = self.git("symbolic-ref", "--short", "HEAD", worktree=path).strip()
        head = self.git("rev-parse", "HEAD", worktree=path).strip()
        if actual != branch or head != row["head_sha"]:
            raise Unknown("worktree_head_changed")
        touch, source = self.last_touch(path, branch)
        days = self.activity.count_after(touch, self.today)
        entry = {"path": path, "branch": branch, "head_sha": head, "active_days": days,
                 "last_touch": datetime.fromtimestamp(touch).isoformat(timespec="minutes"),
                 "last_touch_source": source}
        if lock:
            entry["lock"] = lock
        if days < self.threshold:
            raise Skip("recent:%d_active_days" % days)
        # `git status` honours GIT_OPTIONAL_LOCKS=0, so unlike `git diff` it
        # never rewrites the index -- whose mtime is itself touch evidence.
        status = self.git("status", "--porcelain=v1", "-z", "--untracked-files=normal",
                          "--ignore-submodules=none", worktree=path)
        if status:
            kinds = [e[:2] for e in status.split("\0") if len(e) > 3]
            raise Skip("untracked_files" if kinds and all(k == "??" for k in kinds)
                       else "uncommitted_tracked_changes")
        if refresh or self.cwds is None:
            self.census()
        if any(cwd == path or cwd.startswith(path + "/") for cwd in self.cwds):
            raise Skip("live_process")
        return entry

    def keep(self, row, reason, unknown=False, fatal=False):
        """A per-worktree unknown keeps only that worktree; a fatal one (the
        activity history or the enumeration itself) blocks every removal."""
        entry = {"path": row.get("path", self.root), "branch": row.get("branch", ""), "reason": str(reason)}
        self.report["active_day_unknown" if unknown else "active_day_kept"].append(entry)
        if fatal:
            self.report["active_days_scan"] = "incomplete"

    def detect(self):
        self.root = canonical(self.root, self.root)
        self.caller = canonical(self.caller, self.root)
        self.common = canonical(os.path.join(self.root, self.git("rev-parse", "--git-common-dir").strip()), self.root)
        self.skills = set()
        for item in (Path.home() / ".claude/skills-worktree",):
            try:
                self.skills.add(canonical(str(item), self.root))
            except Unknown:
                pass
        dates = sorted(self.activity.dates)
        self.report["active_dates_total"] = len(dates)
        self.report["recent_active_dates"] = dates[-14:]
        if self.activity.errors:
            self.report["active_days_scan"] = "incomplete"
            if "run_budget_exhausted" in self.activity.errors:
                self.report["budget_exhausted"] = True
            self.report["activity_errors"] = sorted(set(self.activity.errors))
        rows = self.worktrees()
        registered = [self.canon(row["path"]) for row in rows]
        for row in rows:
            if time.monotonic() > self.started + self.budget:
                self.report["budget_exhausted"] = True
                self.keep(row, "run_budget_exhausted", True, fatal=True)
                continue
            try:
                self.report["active_day_candidates"].append(self.verify(row, registered))
            except Skip as exc:
                self.keep(row, exc)
            except Unknown as exc:
                self.keep(row, exc, True)
        self.report["active_day_candidates"].sort(key=lambda r: (-r["active_days"], r["path"]))
        return self.report

    def apply(self):
        outcomes = self.report["active_day_apply"] = []
        if self.report["active_days_scan"] != "complete":
            # Uncertain activity history must never authorize a removal.
            for c in self.report["active_day_candidates"]:
                outcomes.append({"path": c["path"], "branch": c["branch"], "outcome": "kept",
                                 "reason": "scan_incomplete"})
            return
        deadline = self.started + self.budget
        for c in self.report["active_day_candidates"]:
            item = {"path": c["path"], "branch": c["branch"], "head_sha": c["head_sha"]}
            if time.monotonic() > deadline:
                self.report["budget_exhausted"] = True
                item.update(outcome="deferred", reason="run_budget_exhausted")
                outcomes.append(item)
                continue
            try:
                rows = self.worktrees()
                match = [r for r in rows if self.canon(r["path"]) == c["path"]]
                if len(match) != 1 or match[0]["head_sha"] != c["head_sha"] or match[0].get("branch") != c["branch"]:
                    raise Unknown("worktree_changed_before_remove")
                registered = [self.canon(r["path"]) for r in rows]
                again = self.verify(match[0], registered, refresh=True)
                if again["head_sha"] != c["head_sha"]:
                    raise Unknown("worktree_changed_before_remove")
                if again.get("lock") == "stale":
                    checked(["git", "-C", self.root, "worktree", "unlock", c["path"]], self.root)
                item["removal_attempted"] = True
                code, _, errors = run(["git", "-C", self.root, "worktree", "remove", c["path"]],
                                      self.root, finished.REMOVE_TIMEOUT)
                if code:
                    if again.get("lock") == "stale":
                        run(["git", "-C", self.root, "worktree", "lock", "--reason",
                             match[0].get("lock_reason", ""), c["path"]], self.root)
                    item.update(outcome="failed", reason="worktree_remove_failed", detail=errors[:2000])
                elif self.git("rev-parse", "refs/heads/" + c["branch"]).strip() != c["head_sha"]:
                    item.update(outcome="failed", reason="branch_ref_changed_after_remove")
                else:
                    item.update(outcome="removed", reason="inactive_%d_active_days" % again["active_days"])
            except Skip as exc:
                item.update(outcome="kept", reason=str(exc))
            except Unknown as exc:
                item.update(outcome="unknown", reason=str(exc))
            outcomes.append(item)


def emit(report, as_json):
    if as_json:
        print(json.dumps(report))
        return
    print("Active-day cleanup (threshold %d active days; %d active dates on record)"
          % (report["threshold"], report["active_dates_total"]))
    applied = {r["path"]: r for r in report.get("active_day_apply", [])}
    print("Eligible worktrees:" if not applied else "Results:")
    if not report["active_day_candidates"]:
        print("  none")
    for row in report["active_day_candidates"]:
        done = applied.get(row["path"])
        tag = (done["outcome"] + ": ") if done else ""
        print("  %s%s (branch %s, %d active days, last touch %s via %s)" % (
            tag, row["path"], row["branch"], row["active_days"], row["last_touch"], row["last_touch_source"]))
    counts = {}
    for row in report["active_day_kept"]:
        reason = row["reason"].split(":")[0]
        counts[reason] = counts.get(reason, 0) + 1
    if counts:
        print("Kept: " + ", ".join("%s %d" % (k, v) for k, v in sorted(counts.items())))
    for row in report["active_day_unknown"]:
        print("unknown: " + row["path"] + " — " + row["reason"])
    if report["active_days_scan"] != "complete":
        print("Scan incomplete: nothing is removed until evidence is complete.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", required=True)
    parser.add_argument("--caller", required=True)
    parser.add_argument("--max-active-days", type=int, required=True)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--now", type=int, help="fixture clock (epoch seconds)")
    parser.add_argument("--activity-cache", help="private cache of parsed transcript dates")
    args = parser.parse_args()
    if args.max_active_days < 1:
        parser.error("--max-active-days must be a positive integer")
    # Inspection must not refresh the very index/HEAD mtimes it reads as touches.
    os.environ["GIT_OPTIONAL_LOCKS"] = "0"
    now = args.now if args.now is not None else int(time.time())
    base = os.environ.get("CLAUDE_CONFIG_DIR") or str(Path.home() / ".claude")
    # Removal time budget per run; leftovers are reported "deferred" and the
    # next run continues (a 467-worktree backlog drains over a few runs).
    try:
        budget = float(os.environ.get("STALE_CLEANUP_ACTIVE_BUDGET_SECS", "1500"))
    except ValueError:
        budget = 1500.0
    if not 0 < budget < 86400:
        budget = 1500.0
    activity = Activity(os.path.join(base, "projects"), now, args.activity_cache, PROCESS_START + budget).load()
    sweep = ActiveSweep(args.root, args.caller, args.max_active_days, activity, now, budget)
    try:
        sweep.detect()
        if args.apply:
            sweep.apply()
    except (Unknown, OSError, ValueError, TypeError, KeyError) as exc:
        sweep.keep({"path": args.root}, exc, True, fatal=True)
    report = sweep.report
    emit(report, args.json)
    complete = report["active_days_scan"] == "complete"
    if args.apply:
        outcomes = report.get("active_day_apply", [])
        if any(r["outcome"] == "failed" for r in outcomes):
            return 2
        return int(not complete or report["budget_exhausted"] or bool(report["active_day_unknown"])
                   or any(r["outcome"] == "unknown" for r in outcomes))
    return int(bool(report["active_day_candidates"] or report["active_day_unknown"]) or not complete)


if __name__ == "__main__":
    sys.exit(main())
