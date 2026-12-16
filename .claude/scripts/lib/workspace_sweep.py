"""Cadence adapter for finished-worktree and artifact safety passes."""
import argparse
import contextlib
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import signal
import stat
import subprocess
import tempfile
import sys
import time


LIMIT = 16 * 1024 * 1024


def command(args, cwd=None, timeout=15, evidence=None, record_row=None):
    # Files bound resident memory; a whole process group owns the deadline.
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        proc = subprocess.Popen(args, cwd=cwd, stdout=out, stderr=err,
                                start_new_session=True)
        failure = None
        try:
            proc.wait(timeout=timeout)
        except BaseException as exc:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
            failure = exc
        oversized = out.tell() > LIMIT or err.tell() > LIMIT
        out.seek(0)
        err.seek(0)
        stdout, stderr = out.read(LIMIT), err.read(LIMIT)
        if evidence is not None:
            # Includes the helper's refused-path directory listing. Captures
            # survive subsequent clean runs; user output stays decision-only.
            folder = Path(tempfile.mkdtemp(prefix="run-", dir=evidence))
            if record_row is not None:
                record_row['evidence'] = str(folder)
            for name, body in (("stdout", stdout), ("stderr", stderr),
                               ("exit-code", str(proc.returncode).encode()),
                               ("capture.json", json.dumps({"output_limit_exceeded": oversized,
                                "exception": type(failure).__name__ if failure else None}).encode())):
                fd = private_open(folder / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL)
                with os.fdopen(fd, "wb") as stream:
                    stream.write(body)
        if failure is not None:
            raise failure
        if oversized:
            raise ValueError("command output exceeds limit")
        return proc.returncode, stdout.decode("utf-8")


def git(path, *args):
    rc, result = command(["git", "-C", str(path), *args])
    if rc:
        raise ValueError("repository unavailable")
    return result.strip()


def identity(path):
    root = Path(git(path, "rev-parse", "--show-toplevel")).resolve()
    common = Path(git(root, "rev-parse", "--git-common-dir"))
    if not common.is_absolute():
        common = root / common
    common = common.resolve()
    return root, hashlib.sha256(os.fsencode(common)).hexdigest()


def private_dir(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError("unsafe sweep state directory")


def private_open(path, flags):
    fd = os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    info = os.fstat(fd)
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
            or info.st_nlink != 1 or info.st_mode & 0o077):
        os.close(fd)
        raise ValueError("unsafe sweep state file")
    return fd


@contextlib.contextmanager
def lock(path, wait=0):
    fd = private_open(path, os.O_RDWR | os.O_CREAT)
    try:
        deadline = time.monotonic() + wait
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise
                time.sleep(0.02)
        yield
    finally:
        os.close(fd)


def load(path, default, strict=False):
    try:
        fd = private_open(path, os.O_RDONLY)
    except FileNotFoundError:
        return default
    with os.fdopen(fd) as stream:
        text = stream.read(LIMIT + 1)
    if len(text) > LIMIT:
        raise ValueError("state exceeds limit")
    try:
        return json.loads(text)
    except ValueError as exc:
        if strict:
            raise ValueError("invalid JSON state: " + str(path)) from exc
        return default


def save(path, value):
    fd, name = tempfile.mkstemp(dir=path.parent, prefix=".publish-")
    try:
        with os.fdopen(fd, "w") as stream:
            json.dump(value, stream)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(name)


def register(base, root, key, now):
    # Persist the main checkout rather than a feature worktree about to finish.
    listed = git(root, "worktree", "list", "--porcelain")
    main = next((line[9:] for line in listed.splitlines() if line.startswith("worktree ")), None)
    if main and identity(main)[1] == key:
        root = Path(main)
    with lock(base / "registry.lock", wait=5):
        registry = load(base / "repos.json", {}, strict=True)
        if not isinstance(registry, dict):
            raise ValueError("invalid repository registry")
        registry[key] = {"path": str(root), "seen": now}
        save(base / "repos.json", registry)


def configured(base, home, now):
    explicit = home / ".claude/workspace-sweep-repos"
    if explicit.exists():
        # One literal absolute checkout path per line. Never shell-evaluated.
        if explicit.stat().st_size > LIMIT:
            raise ValueError("repository list exceeds limit")
        return [line for line in explicit.read_text().splitlines()
                if line.strip() and not line.lstrip().startswith("#")]
    registry = load(base / "repos.json", {}, strict=True)
    if not isinstance(registry, dict):
        raise ValueError("invalid repository registry")
    # Bootstrap pre-existing sessions using stored absolute paths, never keys.
    sessions = load(home / ".claude/session-state.json", {}, strict=True)
    if not isinstance(sessions, dict) or not isinstance(sessions.get("repos", {}), dict):
        raise ValueError("invalid session discovery state")
    repos = sessions.get("repos", {})
    if isinstance(repos, dict):
        for repo in repos.values():
            if not isinstance(repo, dict):
                continue
            candidates = [repo]
            prs = repo.get("prs", {})
            if isinstance(prs, dict):
                candidates += [p for p in prs.values() if isinstance(p, dict)]
            for entry in candidates:
                path = entry.get("root_repo")
                if not isinstance(path, str) or not Path(path).is_absolute():
                    continue
                action = entry.get("last_cron_action", {})
                at = action.get("at") if isinstance(action, dict) else None
                seen = 0
                if isinstance(at, str):
                    try:
                        date = datetime.fromisoformat(at.replace("Z", "+00:00"))
                        if date.tzinfo is not None:
                            seen = int(date.astimezone(timezone.utc).timestamp())
                    except (ValueError, OverflowError):
                        pass
                registry.setdefault("session:" + path, {"path": path, "seen": seen})
    paths = []
    for entry in registry.values():
        if not isinstance(entry, dict) or not isinstance(entry.get("path"), str):
            continue
        recent = (type(entry.get("seen")) is int and 0 <= now - entry["seen"] <= 14 * 86400)
        if recent:
            paths.append(entry["path"])
        else:
            try:
                # Only actual registered linked worktrees qualify, not a folder.
                listed = git(entry["path"], "worktree", "list", "--porcelain")
                if any(line.startswith("worktree ") and "/.claude/worktrees/" in line
                       for line in listed.splitlines()):
                    paths.append(entry["path"])
            except (OSError, ValueError, subprocess.TimeoutExpired):
                paths.append(entry["path"])  # log the stale/moved path below
    return paths


def record(base, row):
    with lock(base / "log.lock", wait=5):
        fd = private_open(base / "runs.jsonl", os.O_WRONLY | os.O_CREAT | os.O_APPEND)
        with os.fdopen(fd, "a") as stream:
            stream.write(json.dumps(row, separators=(",", ":")) + "\n")


def active_days_pass(base, root, key, mode, helper, row):
    """Issue #2850: checkout-only removal after 7 active days, merged or not.
    preview reports what would go; apply removes. Full report is kept beside
    the run log; the run row carries counts only."""
    flag = "--apply" if mode == "apply" else "--check"
    env_cache = str(base / "active-days-cache.json")
    previous = os.environ.get("STALE_CLEANUP_ACTIVITY_CACHE")
    os.environ["STALE_CLEANUP_ACTIVITY_CACHE"] = env_cache
    try:
        rc, raw = command(["/bin/bash", helper, flag, "--max-active-days", "7", "--any-state",
                           "--root", str(root), "--json"], cwd=root, timeout=1800, evidence=base)
    except subprocess.TimeoutExpired:
        # Removals made before the kill stand; never report them as zero.
        row["active_days_mode"] = mode
        row["active_days_removed"] = None
        return ["active_days_report_unavailable"]
    finally:
        if previous is None:
            os.environ.pop("STALE_CLEANUP_ACTIVITY_CACHE", None)
        else:
            os.environ["STALE_CLEANUP_ACTIVITY_CACHE"] = previous
    row["active_days_mode"] = mode
    try:
        report = json.loads(raw)
        if not isinstance(report, dict) or report.get("active_days_scan") not in ("complete", "incomplete"):
            raise ValueError
    except ValueError:
        row["active_days_removed"] = None
        return ["active_days_report_unavailable"]
    fd = private_open(base / ("active-days-" + key + ".json"), os.O_WRONLY | os.O_CREAT | os.O_TRUNC)
    with os.fdopen(fd, "w") as stream:
        json.dump(report, stream)
    applied = report.get("active_day_apply", [])
    row["active_days_candidates"] = len(report.get("active_day_candidates", []))
    row["active_days_removed"] = sum(r.get("outcome") == "removed" for r in applied) if mode == "apply" else 0
    row["active_days_deferred"] = sum(r.get("outcome") == "deferred" for r in applied)
    row["active_days_scan"] = report["active_days_scan"]
    action = []
    if report["active_days_scan"] != "complete":
        action.append("active_days_scan_incomplete")
    if rc == 2 or any(r.get("outcome") == "failed" for r in applied):
        action.append("active_days_removal_failed")
    unknown = len(report.get("active_day_unknown", [])) + sum(r.get("outcome") == "unknown" for r in applied)
    row["active_days_unknown"] = unknown
    if unknown:
        action.append("active_days_safety_check_unknown")
    return action


def sweep(base, path, args, now):
    row = {"at": now, "repo": str(path), "trigger": args.trigger,
           "removed": 0, "skipped_with_reason": 0}
    try:
        if not Path(path).is_absolute():
            raise ValueError("repository path must be absolute")
        root, key = identity(path)
        register(base, root, key, now)
        with lock(base / (key + ".lock")):
            stamp = base / (key + ".json")
            previous = load(stamp, {})
            last = previous.get("attempted_at") if isinstance(previous, dict) else None
            if (args.trigger == "pm-day" and type(last) is int
                    and 0 <= now - last < args.min_interval):
                return 0
            helper = os.environ.get("WORKSPACE_SWEEP_CLEANUP_SH")
            if not helper:
                helper = str(Path(__file__).resolve().parents[1] / "stale-cleanup.sh")
            # A killed/invalid adapter may have completed some safe removals
            # before losing its final report. Never label unproved counts zero.
            row.update(removed=None, skipped_with_reason=None)
            rc, raw = command(["/bin/bash", helper, "--apply-finished", "--root", str(root), "--json"],
                              cwd=root, timeout=300, evidence=base, record_row=row)
            report = json.loads(raw)
            if not isinstance(report, dict) or report.get("finished_scan") not in ("complete", "incomplete"):
                raise ValueError("finished-only cleanup interface unavailable")
            arrays = [report.get(k) for k in ("finished_worktrees", "skipped_finished_worktrees",
                                             "unknown_finished_worktrees", "finished_apply")]
            if any(not isinstance(a, list) or any(not isinstance(r, dict) for r in a) for a in arrays):
                raise ValueError("invalid finished-only cleanup report")
            _, skipped, unknown, applied = arrays
            if any(not isinstance(r.get("path"), str) or not isinstance(r.get("reason"), str)
                   for r in skipped + unknown + applied):
                raise ValueError("invalid cleanup outcome identity/reason")
            row["removed"] = sum(r.get("worktree_removed") is True for r in applied)
            retained = {r.get("path"): r.get("reason", "unknown") for r in skipped + unknown}
            retained.update({r.get("path"): r.get("reason", "unknown") for r in applied
                             if r.get("outcome") != "removed"})
            row["skipped_with_reason"] = len(retained)
            row["reasons"] = sorted(set(str(r) for r in retained.values()))
            ordinary = {"desktop_session_liveness_unknown"}
            action = [r.get("reason", "unknown") for r in unknown if r.get("reason") not in ordinary]
            action += [r.get("reason", "unknown") for r in applied if r.get("outcome") == "failed"]
            if rc not in (0, 1, 2):
                raise ValueError("cleanup could not complete")
            sizes = [r.get("logical_bytes_reclaimed") for r in applied if r.get("worktree_removed") is True]
            row["worktree_logical_bytes_reclaimed"] = sum(sizes) if all(type(n) is int and n >= 0 for n in sizes) else None
            row["artifact_removed"] = None
            artifact_evidence = {}
            row["artifact_capture"] = artifact_evidence
            # Stop an ownerless throwaway test database before the scratch pass
            # so its cwd cannot pin the directory. A failure here is recorded
            # and never becomes an actionable sweep error: it must not block a
            # merge or a later stop.
            row["dev_server_sweep"] = "failed"
            sweep_helper = os.environ.get("DEV_SERVER_SWEEP_SH") or str(Path(__file__).resolve().parents[1] / "dev-server-sweep.sh")
            # A missing helper is a failed stop, never a successful one. The
            # artifact pass still runs; this must not block a merge.
            if os.path.isfile(sweep_helper):
                try:
                    sweep_rc, sweep_raw = command(["/bin/bash", sweep_helper, "--stop", "--json"],
                                                   cwd=root, timeout=20, evidence=base)
                    sweep_report = json.loads(sweep_raw)
                    servers = sweep_report.get("servers") if isinstance(sweep_report, dict) else None
                    if (sweep_rc == 0 and isinstance(sweep_report, dict) and sweep_report.get("ok") is True
                            and isinstance(servers, list)
                            and not any(isinstance(item, dict) and item.get("reason") == "stop_failed"
                                        for item in servers)):
                        row["dev_server_sweep"] = "ok"
                except (OSError, ValueError, subprocess.TimeoutExpired):
                    row["dev_server_sweep"] = "failed"
            artifact_helper = os.environ.get("WORKSPACE_SWEEP_ARTIFACTS_PY") or str(Path(__file__).with_name("workspace_artifacts.py"))
            cursor = previous.get("artifact_cursor", 0) if isinstance(previous, dict) else 0
            if type(cursor) is not int or cursor < 0:
                cursor = 0
            artifact_rc, artifact_raw = command([sys.executable, artifact_helper, "--root", str(root), "--apply",
                                                  "--now", str(now), "--cursor", str(cursor)],
                                                 cwd=root, timeout=300, evidence=base, record_row=artifact_evidence)
            row["artifact_evidence"] = artifact_evidence.get("evidence")
            artifacts = json.loads(artifact_raw)
            if (artifact_rc != 0 or not isinstance(artifacts, dict) or not isinstance(artifacts.get("artifacts"), list)
                    or "removed" not in artifacts or "logical_bytes_reclaimed" not in artifacts
                    or (artifacts["removed"] is not None and (type(artifacts["removed"]) is not int or artifacts["removed"] < 0))
                    or (artifacts["logical_bytes_reclaimed"] is not None and (type(artifacts["logical_bytes_reclaimed"]) is not int or artifacts["logical_bytes_reclaimed"] < 0))
                    or type(artifacts.get("known_removed")) is not int or artifacts["known_removed"] < 0
                    or type(artifacts.get("known_logical_bytes_reclaimed")) is not int or artifacts["known_logical_bytes_reclaimed"] < 0
                    or type(artifacts.get("next_cursor")) is not int or artifacts["next_cursor"] < 0):
                raise ValueError("artifact cleanup report unavailable")
            if any(not isinstance(r, dict) or not isinstance(r.get("path"), str) or not isinstance(r.get("reason"), str)
                   or r.get("outcome") not in ("candidate", "removed", "retained", "unknown")
                   or "removed" not in r or (r["removed"] is not None and type(r["removed"]) is not bool)
                   or (r["removed"] is None and r.get("removal_attempted") is not True)
                   or type(r.get("logical_bytes_reclaimed")) is not int or r["logical_bytes_reclaimed"] < 0 for r in artifacts["artifacts"]):
                raise ValueError("invalid artifact outcome")
            known = sum(r["removed"] is True for r in artifacts["artifacts"])
            unknown_removal = any(r["removed"] is None for r in artifacts["artifacts"])
            if artifacts["known_removed"] != known or artifacts["removed"] != (None if unknown_removal else known):
                raise ValueError("inconsistent artifact removal counts")
            if artifacts["known_logical_bytes_reclaimed"] != sum(r["logical_bytes_reclaimed"] for r in artifacts["artifacts"]):
                raise ValueError("inconsistent artifact byte counts")
            row["artifact_known_removed"] = known
            row["artifact_known_logical_bytes_reclaimed"] = artifacts["known_logical_bytes_reclaimed"]
            row["artifact_removed"] = artifacts["removed"]
            row["artifact_logical_bytes_reclaimed"] = artifacts["logical_bytes_reclaimed"]
            row["artifact_outcomes"] = artifacts["artifacts"]
            row["artifact_batch_truncated"] = artifacts.get("truncated") is True
            ordinary_artifacts = {"scratch_owner_unknown", "artifact_evidence_unknown", "desktop_session_liveness_unknown",
                                  "orphan_checkout_work_state_unverifiable"}
            action += [r["reason"] for r in artifacts["artifacts"] if r["outcome"] == "unknown" and r["reason"] not in ordinary_artifacts]
            save(stamp, {"attempted_at": now, "artifact_cursor": artifacts["next_cursor"]})
            if args.active_days != "off" and args.trigger == "daily":
                action += active_days_pass(base, root, key, args.active_days, helper, row)

            row["action"] = sorted(set(action))
            record(base, row)
            if action:
                print("Workspace sweep needs attention: " + str(root) + "; " + ", ".join(row["action"]))
            return int(bool(action))
    except BlockingIOError:
        row["status"] = "busy"
        with contextlib.suppress(BlockingIOError):
            record(base, row)
        return 0
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        row["action"] = [str(exc)]
        record(base, row)
        print("Workspace sweep needs attention: " + str(path) + "; " + str(exc))
        return 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--trigger", choices=("post-merge", "pm-day", "daily"), default="daily")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--repo-dir")
    group.add_argument("--configured", action="store_true")
    group.add_argument("--register-repo")
    parser.add_argument("--min-interval", type=int, default=3600)
    parser.add_argument("--active-days", choices=("off", "preview", "apply"), default="off",
                        help="daily only: 7-active-day checkout cleanup, merged or not (issue #2850)")
    parser.add_argument("--now", type=int, help="offline fixture clock")
    parser.add_argument("--report", action="store_true", help="show persisted latest-run counts and logical bytes; never sweep")
    parser.add_argument("--register-scratch", metavar="DIR")
    parser.add_argument("--pr", type=int)
    parser.add_argument("--owner-pid", type=int)
    args = parser.parse_args()
    if args.min_interval < 0:
        parser.error("interval must be nonnegative")
    if (args.pr is not None or args.owner_pid is not None) and not args.register_scratch:
        parser.error("--pr and --owner-pid require --register-scratch")
    if args.register_scratch and (not args.repo_dir or args.report or not args.pr or not args.owner_pid):
        parser.error("scratch registration requires --repo-dir, --pr and --owner-pid; never --report")
    now = int(time.time()) if args.now is None else args.now
    home = Path.home()
    base = home / ".claude/workspace-sweep"
    try:
        if args.report:
            if args.register_repo:
                parser.error("--report requires --repo-dir or --configured")
            rows, invalid, truncated = [], 0, False
            selected = str(identity(args.repo_dir)[0]) if args.repo_dir else None
            log = base / "runs.jsonl"
            if log.exists():
                with os.fdopen(private_open(log, os.O_RDONLY), "rb") as reader:
                    reader.seek(0, os.SEEK_END)
                    size = reader.tell()
                    truncated = size > LIMIT
                    reader.seek(max(0, size - LIMIT))
                    raw = reader.read(LIMIT)
                for line in raw.splitlines():
                    try:
                        row = json.loads(line)
                        if isinstance(row, dict) and isinstance(row.get("repo"), str): rows.append(row)
                        else: invalid += 1
                    except ValueError:
                        invalid += 1
            latest = {}
            for row in rows:
                if args.configured or row.get("repo") == selected:
                    latest[row["repo"]] = {key: row.get(key) for key in
                        ("repo", "at", "trigger", "removed", "skipped_with_reason", "reasons", "action",
                         "worktree_logical_bytes_reclaimed", "artifact_removed", "artifact_known_removed",
                         "artifact_logical_bytes_reclaimed", "artifact_known_logical_bytes_reclaimed",
                         "artifact_batch_truncated", "evidence", "artifact_evidence")}
            print(json.dumps({"scope": "latest_retained_run_per_repository", "byte_basis": "logical file bytes, not physical blocks",
                              "report_incomplete": bool(invalid or truncated), "invalid_lines": invalid,
                              "repositories": list(latest.values())}))
            return 0
        if args.register_scratch:
            if not args.repo_dir or args.report or not args.pr or not args.owner_pid:
                parser.error("scratch registration requires --repo-dir, --pr and --owner-pid; never --report")
            import workspace_artifacts as artifacts
            try:
                artifact = artifacts.Artifacts(args.repo_dir, home, now)
                artifact.register_scratch(args.register_scratch, args.pr, args.owner_pid)
            except (artifacts.finished.Unknown, artifacts.finished.Skip) as exc:
                reason = str(exc)
                if not reason.replace("_", "").isalpha() or len(reason) > 80: reason = "scratch_registration_unknown"
                raise ValueError(reason) from None
            return 0
        private_dir(base)
        if args.register_repo:
            root, key = identity(args.register_repo)
            register(base, root, key, now)
            return 0
        paths = configured(base, home, now) if args.configured else [args.repo_dir]
        seen, result = set(), 0
        for path in paths:
            try:
                _, key = identity(path)
            except (OSError, ValueError, subprocess.TimeoutExpired):
                key = path
            if key in seen:
                continue
            seen.add(key)
            result = max(result, sweep(base, path, args, now))
        return result
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        if args.register_repo:
            return 0  # SessionStart registration is deliberately fail-open/silent.
        print("Workspace sweep needs attention: " + str(exc))
        return 1


if __name__ == "__main__":
    def interrupted(_signal, _frame):
        # Raise through command() so it kills/reaps its owned process group
        # before an interrupted adapter can leave cleanup running detached.
        raise KeyboardInterrupt()

    signal.signal(signal.SIGTERM, interrupted)
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(130)
