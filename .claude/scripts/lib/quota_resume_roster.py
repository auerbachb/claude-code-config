"""Local, metadata-only roster for manual Claude resume after a checkpoint."""

import argparse
import json
import math
import os
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path


SESSION_ID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\Z", re.I)
LAUNCHER = re.compile(r"claude-[a-z0-9]+(?:-[a-z0-9]+)*\Z")
ACCOUNT_LABEL = re.compile(r"[A-Za-z0-9][A-Za-z0-9._@+\-]{0,127}\Z")
KINDS = ("end", "usage-limit-park")


def absolute_directory(path):
    if not isinstance(path, str) or any(ord(ch) < 32 for ch in path):
        raise ValueError("invalid directory")
    value = Path(path)
    if not value.is_absolute():
        raise ValueError("directory is unavailable")
    return value


def resolve_directory(value):
    if not value.is_dir():
        raise ValueError("directory is unavailable")
    return value.resolve(strict=True)


def physical_directory(path):
    return resolve_directory(absolute_directory(path))


def metadata(setup):
    result = subprocess.run([str(setup), "launchers", "--json"], capture_output=True,
                            text=True, timeout=20, check=True)
    rows = json.loads(result.stdout)
    if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
        raise ValueError("launcher registry is unreadable")
    return [row for row in rows if row.get("provider") == "claude"]


def registered_accounts(rows):
    accounts = {}
    profiles = set()
    launchers = set()
    for row in rows:
        label, name = row.get("label"), row.get("launcher")
        if (not isinstance(label, str) or not ACCOUNT_LABEL.fullmatch(label)
                or not isinstance(name, str) or not LAUNCHER.fullmatch(name)
                or label in accounts or name in launchers):
            raise ValueError("Claude launcher mapping is ambiguous or invalid")
        try:
            profile = physical_directory(row.get("profile_dir"))
        except (OSError, ValueError):
            profile = None
        if profile is not None:
            if profile in profiles:
                raise ValueError("more than one Claude account maps to the same profile")
            profiles.add(profile)
        accounts[label] = (name, profile)
        launchers.add(name)
    return accounts



def suggest_account(accounts, source, rows, threshold, observed_at, now, max_age):
    """Select a compatible launcher using one fresh, complete weekly reading."""
    unknown = {"decision": "unknown"}
    if (not isinstance(source, str) or source not in accounts or accounts[source][1] is None
            or not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows)
            or type(threshold) is not int or not 1 <= threshold <= 100
            or type(max_age) is not int or max_age <= 0 or type(now) is not int
            or type(observed_at) is not int or not 0 <= now - observed_at <= max_age):
        return unknown

    candidates = []
    for label, (launcher, profile) in accounts.items():
        if label == source or profile is None:
            continue
        weekly = [r for r in rows if r.get("provider") == "claude" and r.get("label") == label
                  and isinstance(r.get("window"), str) and r["window"].startswith("7-day")]
        if weekly and all(r.get("status") == "needs-login" for r in weekly):
            continue
        # Missing or ambiguous data can hide the best alternate account.
        if not weekly:
            return unknown
        used = []
        windows = set()
        for row in weekly:
            pct, reset = row.get("used_pct"), row.get("resets_at_epoch")
            if (row["window"] in windows or row.get("status") != "ok"
                    or type(pct) not in (int, float) or not 0 <= pct <= 100
                    or not math.isfinite(pct)
                    or (reset is not None and (type(reset) is not int or reset <= now))):
                return unknown
            windows.add(row["window"])
            used.append(pct)
        worst = max(used)
        if worst < threshold:
            candidates.append((worst, launcher))
    if not candidates:
        return {"decision": "none"}
    _, launcher = min(candidates)
    return {"decision": "suggested", "launcher": launcher}


def account_for_launcher(accounts, source, launcher):
    if not LAUNCHER.fullmatch(launcher):
        raise ValueError("invalid resume target launcher")
    targets = [label for label, (name, profile) in accounts.items()
               if label != source and name == launcher and profile is not None]
    if len(targets) != 1:
        raise ValueError("resume target is not an available alternative for this account")
    return targets[0]


def primary_account_email(home):
    path = home / ".claude.json"
    if path.is_symlink() or not path.is_file():
        return None
    try:
        result = subprocess.run(["jq", "-er", '.oauthAccount.emailAddress | strings', str(path)],
                                capture_output=True, text=True, timeout=5, check=True)
        value = result.stdout.strip()
        return value if "@" in value and ACCOUNT_LABEL.fullmatch(value) else None
    except (OSError, subprocess.SubprocessError):
        return None


def source_account(accounts, path, primary_email=None):
    source = physical_directory(path)
    labels = [label for label, (_, profile) in accounts.items() if profile == source]
    if not labels and primary_email:
        # The desktop primary can share projects with an isolated launcher
        # profile. Use the same account metadata as the reserve guard.
        labels = [label for label in accounts if label.casefold() == primary_email.casefold()]
    if len(labels) != 1:
        raise ValueError("the current Claude profile has no unique registered account")
    return labels[0], source


def resolve_current_account(accounts, home, configured=None):
    """Account and profile directory for list and record.

    A configured directory that is the desktop primary, and is not itself a
    registered profile, falls back to the primary email in ~/.claude.json.
    The returned profile is that directory, not the registry profile_dir.
    """
    primary = home / ".claude"
    if configured is None:
        configured = os.environ.get("CLAUDE_CONFIG_DIR") or str(primary)
    try:
        return source_account(accounts, configured)
    except ValueError:
        if physical_directory(configured) != primary:
            raise
        return source_account(accounts, configured, primary_account_email(home))


def threads_profile(accounts, home, source):
    """Profile directory whose stops `threads --source` may show.

    Use the configured directory when it resolves to the requested label, then
    the desktop primary when that path is different and resolves to the same
    label. Otherwise use the registry profile. An unregistered label, or a
    label with no usable directory, is an error.
    """
    if source not in accounts:
        raise ValueError("the source account is not a registered Claude profile")
    primary = home / ".claude"
    configured = os.environ.get("CLAUDE_CONFIG_DIR") or str(primary)

    def resolved(path):
        try:
            return resolve_current_account(accounts, home, path)
        except (OSError, ValueError):
            return None

    found = resolved(configured)
    if found is not None and found[0] == source:
        return found[1]
    try:
        configured_is_primary = physical_directory(configured) == physical_directory(str(primary))
    except (OSError, ValueError):
        configured_is_primary = False
    if not configured_is_primary:
        found = resolved(str(primary))
        if found is not None and found[0] == source:
            return found[1]
    profile = accounts[source][1]
    if profile is None:
        raise ValueError("the source account is not a registered Claude profile")
    return profile


def roster_path(home, write=False):
    # Never follow a custom symlink into a checkout or a consumer repository.
    path = home
    for component in (".claude", "handoffs", "claude-resume-roster"):
        path = path / component
        if path.is_symlink() or (path.exists() and not path.is_dir()):
            raise ValueError("the local resume roster directory is not safe")
        if write and ((path / ".git").exists() or (path / ".git").is_symlink()):
            raise ValueError("the local resume roster must stay outside a project checkout")
    if write and ((home / ".git").exists() or (home / ".git").is_symlink()):
        # A home dotfiles repository is common. Its private state may be
        # written only when the roster is ignored and nothing in it is tracked.
        env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        prefix = ["git", "-C", str(home)]
        relative = str(path.relative_to(home))
        tracked = subprocess.run([*prefix, "ls-files", "--", relative], capture_output=True,
                                 timeout=5, check=True, env=env).stdout
        ignored = subprocess.run([*prefix, "check-ignore", "--quiet", "--", relative + "/"],
                                 capture_output=True, timeout=5, env=env).returncode
        if tracked or ignored != 0:
            raise ValueError("the resume roster must be ignored by the home dotfiles repository")
    return path


def local_handoff(value, root):
    path = Path(value)
    if not path.is_absolute() or path.is_symlink() or not path.is_file():
        raise ValueError("the verified handoff file is unavailable")
    actual = path.resolve(strict=True)
    if root.parent not in actual.parents or root in actual.parents:
        raise ValueError("the handoff must be a local file under ~/.claude/handoffs")
    return actual


def display_summary(summary):
    return " ".join(summary.split())[:180].rstrip() or "not recorded"


def record(root, source, profile, session, cwd, summary, kind, handoff):
    if not SESSION_ID.fullmatch(session) or kind not in KINDS:
        raise ValueError("a verified Claude session ID and checkpoint type are required")
    item = {
        "session_id": session.lower(), "cwd": str(physical_directory(cwd)),
        "source_account": source, "source_profile": str(profile),
        "summary": display_summary(summary), "checkpoint": kind,
        "handoff": str(local_handoff(handoff, root)),
        "recorded_at": datetime.now(timezone.utc).isoformat(),
    }
    root.mkdir(mode=0o700, exist_ok=True)
    path = root / (item["session_id"] + ".json")
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=root, delete=False) as tmp:
        name = tmp.name
        try:
            json.dump(item, tmp, ensure_ascii=False)
            tmp.write("\n")
            tmp.flush()
            os.replace(name, path)
        finally:
            if os.path.exists(name):
                os.unlink(name)
    return item


def shared_projects(profile):
    if profile is None:
        return None
    try:
        return physical_directory(str(profile / "projects"))
    except (OSError, ValueError):
        return None


def has_transcript(projects, session):
    if projects is None:
        return False
    return len(transcript_matches(projects, session)) == 1


def transcript_matches(projects, session):
    # Stat only the exact transcript filename. Callers that need a size read
    # token counts from the tail and discard every string.
    if projects is None or not isinstance(session, str) or not SESSION_ID.fullmatch(session):
        return []
    try:
        return [p for p in projects.glob(f"*/{session}.jsonl")
                if not p.is_symlink() and p.is_file()
                and p.resolve(strict=True).parent.parent == projects]
    except OSError:
        return []


USAGE_TOKEN_FIELDS = ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens")
TAIL_BYTES = 2_000_000


def _is_compact(record):
    subtype = record.get("subtype")
    return subtype in ("compact_boundary", "compact") or "compact_metadata" in record or "compactMetadata" in record


def _usage_tokens(record):
    """Live context of one assistant turn: uncached input plus cache read plus cache write."""
    if record.get("type") != "assistant" or record.get("isSidechain"):
        return None
    message = record.get("message")
    usage = message.get("usage") if isinstance(message, dict) else None
    if not isinstance(usage, dict):
        return None
    # A missing field is unknown, not zero. Adding only the fields that
    # arrived would understate a cache read the transcript did not report.
    total = 0
    for name in USAGE_TOKEN_FIELDS:
        if name not in usage:
            return None
        value = usage[name]
        if isinstance(value, bool) or not isinstance(value, int) or value < 0:
            return None
        total += value
    return total


def _tail_records(path):
    try:
        size = path.stat().st_size
        with path.open("rb") as handle:
            if size > TAIL_BYTES:
                handle.seek(size - TAIL_BYTES)
                handle.readline()
            raw = handle.read(TAIL_BYTES + 65536)
    except OSError:
        return
    for line in raw.decode("utf-8", errors="replace").splitlines():
        text = line.strip()
        if not text.startswith("{"):
            continue
        try:
            record = json.loads(text)
        except ValueError:
            continue
        if isinstance(record, dict):
            yield record


RECENT_COMPACT_USAGES = 3


def context_estimate(projects, session):
    """Approximate context size from the transcript tail. Returns (tokens or None, just compacted).

    Message text is never kept. A compact boundary after the last measured usage
    means the live context is the summary, which this tail has not measured.
    """
    matches = transcript_matches(projects, session)
    if len(matches) != 1:
        return None, False
    last_tokens = None
    usages_since_compact = None  # None: no compact boundary in the tail
    compact_is_last = False
    for record in _tail_records(matches[0]):
        if _is_compact(record):
            usages_since_compact = 0
            compact_is_last = True
            continue
        # Sidechain and non-assistant records are not the live main-thread size.
        if record.get("type") != "assistant" or record.get("isSidechain"):
            continue
        # A newer main-thread assistant usage replaces the previous size, including
        # None when a field is missing. Only a complete measurement counts toward
        # the fresh-compaction window, and a later complete one restores a size.
        tokens = _usage_tokens(record)
        last_tokens = tokens
        compact_is_last = False
        if tokens is not None and usages_since_compact is not None:
            usages_since_compact += 1
    if usages_since_compact is not None and compact_is_last:
        return None, True
    # A boundary followed by many measured turns is old news, not a fresh compaction.
    return last_tokens, usages_since_compact is not None and usages_since_compact <= RECENT_COMPACT_USAGES


def context_label(tokens, compacted):
    if tokens is None:
        label = "size unknown"
    elif tokens < 1000:
        label = f"about {tokens} tokens"
    elif tokens % 1000 == 0:
        label = f"about {tokens // 1000}k tokens"
    else:
        label = f"about {tokens / 1000:.1f}k tokens"
    if compacted:
        label += ", just compacted"
    return label


def _resume_order(entry):
    tokens = entry.get("context_tokens")
    compacted = bool(entry.get("freshly_compacted"))
    # Unknown sizes go last, except a just-compacted thread whose live summary
    # is not measured yet: that one sorts with the small threads.
    if tokens is None and not compacted:
        return (1, 0, 1, entry["session_id"])
    if tokens is None:
        return (0, 0, 0, entry["session_id"])
    return (0, tokens, 0 if compacted else 1, entry["session_id"])


def format_move_notice(entries, park_lookup="read", unreadable_records=0):
    """One notification sentence. Display only; it never decides a launch.

    Token counts are context a move may need to rebuild. A rebuild can be a
    cache write, so the sentence does not price them at the base input rate.
    """
    lookup_ok = park_lookup == "read"
    unreadable = unreadable_records if isinstance(unreadable_records, int) and unreadable_records > 0 else 0
    incomplete = (not lookup_ok) or bool(unreadable)
    if not entries:
        if not incomplete:
            return " No stopped threads are recorded, so a move has no transcript context to rebuild."
        missing = []
        if not lookup_ok:
            missing.append("the park lookup is unavailable")
        if unreadable:
            missing.append("checkpoint records are unreadable")
        return " The stopped-thread roster is unknown: " + " and ".join(missing) + "."
    parts = []
    known = []
    for entry in entries:
        parts.append(f"{entry['session_id'][:8]} {entry['context_label']}")
        if isinstance(entry.get("context_tokens"), int):
            known.append(entry["context_tokens"])
    sentence = " Stopped threads, small or just compacted first: " + "; ".join(parts) + "."
    if incomplete:
        missing = []
        if not lookup_ok:
            missing.append("the park lookup is unavailable")
        if unreadable:
            missing.append("checkpoint records are unreadable")
        sentence += " The roster is incomplete: " + " and ".join(missing) + "."
    if known and (incomplete or len(known) != len(entries)):
        sentence += " Rebuilding the measured context shown is " + context_label(sum(known), False) + "."
        if len(known) != len(entries):
            sentence += " The rest are unmeasured."
    elif known:
        sentence += " Rebuilding that context on the new account is " + context_label(sum(known), False) + "."
    else:
        sentence += " Their sizes are unmeasured, so the context to rebuild is not sized."
    return sentence


def quote(value):
    return "'" + value.replace("'", "'\"'\"'") + "'"


def read_park_records(state_helper):
    # The caller expressly requested the account-wide roster. Filter the
    # canonical read in-process; no other state or transcript reaches stdout.
    try:
        result = subprocess.run([str(state_helper), "--session-view", "--all-repos"],
                                capture_output=True, text=True, timeout=20, check=True)
        rows = json.loads(result.stdout)["repos"]
        if not isinstance(rows, dict):
            raise ValueError("invalid repository map")
        records = []
        for repo in rows.values():
            prs = repo.get("prs", {}) if isinstance(repo, dict) else {}
            if not isinstance(prs, dict):
                continue
            for pr in prs.values():
                if not isinstance(pr, dict) or pr.get("handoff_reason") != "usage_limit_park":
                    continue
                park = pr.get("usage_limit_park")
                if isinstance(park, dict) and isinstance(park.get("quota_resume"), dict):
                    records.append(park["quota_resume"])
        return records, "read"
    except (KeyError, OSError, subprocess.SubprocessError, TypeError, ValueError):
        return [], "unavailable"


def end_records(root):
    rows, invalid = [], 0
    for path in sorted(root.glob("*.json")):
        try:
            if path.is_symlink() or not path.is_file() or path.stat().st_size > 16384:
                raise ValueError("invalid record file")
            item = json.loads(path.read_text(encoding="utf-8"))
            if not isinstance(item, dict) or path.name != str(item.get("session_id")) + ".json":
                raise ValueError("invalid record")
            rows.append(item)
        except (OSError, ValueError):
            invalid += 1
    return rows, invalid


def list_records(root, accounts, source, profile, parked=(), park_lookup="not requested", *, registry=None):
    projects = shared_projects(profile)
    end, invalid = end_records(root)
    sessions = {}
    # Read explicit /end first so it remains the preferred handoff. A park
    # can provide more than one independently verified handoff.
    for item in [*end, *parked]:
        try:
            if not isinstance(item, dict):
                raise ValueError("invalid record")
            kind = item.get("checkpoint")
            item_profile = physical_directory(item.get("source_profile"))
            if item_profile != profile:
                continue
            if kind == "end" and item.get("source_account") != source:
                raise ValueError("record identity changed")
            sid = item["session_id"]
            if not isinstance(sid, str) or not SESSION_ID.fullmatch(sid) or kind not in KINDS:
                raise ValueError("record identity changed")
            sid = sid.lower()
            handoff = str(local_handoff(item["handoff"], root))
            summary = item["summary"]
            if not isinstance(summary, str):
                raise ValueError("invalid summary")
            recorded = absolute_directory(item["cwd"])
            try:
                cwd = str(resolve_directory(recorded))
                available = True
            except (OSError, RuntimeError, ValueError):
                cwd = str(recorded)
                available = False
            if sid not in sessions:
                sessions[sid] = (
                    {"session_id": sid, "cwd": cwd, "source_account": source,
                     "summary": display_summary(summary), "checkpoint": kind, "handoff": handoff},
                    {},
                    set(),
                )
            _, handoffs, locations = sessions[sid]
            handoffs.setdefault(handoff, {"path": handoff, "cwd": cwd, "cwd_available": available})
            locations.add((cwd, available))
        except (KeyError, OSError, RuntimeError, TypeError, ValueError):
            invalid += 1

    entries = []
    registry_env = f"AI_QUOTAS_CONFIG={quote(str(registry))} " if registry is not None else ""
    for sid, (entry, handoffs, locations) in sessions.items():
        if len({cwd for cwd, _ in locations}) > 1:
            invalid += 1
        # Missing or conflicting locations still have handoffs, but never
        # lend a resume command to a different working directory.
        portable = locations == {(entry["cwd"], True)} and has_transcript(projects, sid)
        options = []
        for label, (launcher, target) in accounts.items():
            if label == source:
                continue
            if portable and projects == shared_projects(target):
                options.append({"target_account": label, "status": "portable",
                                "command": f"cd -- {quote(entry['cwd'])} && {registry_env}{launcher} --resume {quote(sid)}"})
            else:
                options.append({"target_account": label, "status": "not portable", "handoff": entry["handoff"]})
        entry["handoffs"] = list(handoffs.values())
        entry["options"] = options
        tokens, compacted = context_estimate(projects, sid)
        entry["context_tokens"] = tokens
        entry["freshly_compacted"] = compacted
        entry["context_label"] = context_label(tokens, compacted)
        entries.append(entry)
    entries.sort(key=_resume_order)
    return {"entries": entries, "unreadable_records": invalid,
            "park_lookup": park_lookup,
            "precondition": "Close the original Claude session before running a resume command."}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    listing = sub.add_parser("list", help="list recorded sessions for the current registered Claude profile")
    listing.add_argument("--target", metavar="LAUNCHER", help="show only this registered alternative launcher")
    threads = sub.add_parser("threads", help="one line of stopped-thread sizes for a registered account")
    threads.add_argument("--source", required=True)
    suggest = sub.add_parser("suggest", help="rank alternate Claude launchers from a current quota snapshot on stdin")
    suggest.add_argument("--source", required=True)
    for name in ("threshold", "observed-at", "now", "max-age"):
        suggest.add_argument("--" + name, required=True, type=int)
    add = sub.add_parser("record", help="record an already verified end or park checkpoint")
    add.add_argument("--session", required=True)
    add.add_argument("--cwd", required=True)
    add.add_argument("--summary", required=True)
    add.add_argument("--kind", choices=KINDS, required=True)
    add.add_argument("--handoff", required=True)
    args = parser.parse_args()
    try:
        setup = Path(__file__).resolve().parents[1] / "ai-quotas-setup.sh"
        if args.action == "suggest":
            accounts = registered_accounts(metadata(setup))
            raw = sys.stdin.buffer.read(1_000_001)
            rows = json.loads(raw) if len(raw) <= 1_000_000 else None
            print(json.dumps(suggest_account(accounts, args.source, rows, args.threshold,
                                             args.observed_at, args.now, args.max_age)))
            return 0
        home = Path.home().resolve(strict=True)
        root = roster_path(home, write=args.action == "record")
        accounts = registered_accounts(metadata(setup))
        if args.action == "threads":
            profile = threads_profile(accounts, home, args.source)
            parked, park_lookup = read_park_records(setup.with_name("session-state.sh"))
            value = list_records(root, {args.source: accounts[args.source]}, args.source, profile,
                                 parked, park_lookup)
            print(format_move_notice(value["entries"], value["park_lookup"], value["unreadable_records"]))
            return 0
        source, profile = resolve_current_account(accounts, home)
        if args.action == "record":
            record(root, source, profile, args.session, args.cwd, args.summary, args.kind, args.handoff)
        if args.action == "list" and args.target is not None:
            target = account_for_launcher(accounts, source, args.target)
            accounts = {target: accounts[target]}
        parked, park_lookup = read_park_records(setup.with_name("session-state.sh"))
        # Generated launchers also consult the registry at execution time.
        # Pin the same path for generation and resume, even after cd or in a new shell.
        registry = Path(os.environ.get("AI_QUOTAS_CONFIG") or home / ".claude" / "ai-quotas.json").absolute()
        value = list_records(root, accounts, source, profile, parked, park_lookup, registry=registry)
        if any("command" in option for entry in value["entries"] for option in entry["options"]):
            value["launcher_prerequisite"] = {
                "shell": "zsh",
                "setup_command": f"AI_QUOTAS_CONFIG={quote(str(registry))} {quote(str(setup))} launchers",
                "instruction": "Load the named launcher in zsh first. If it is missing, run the setup command "
                               "and use the source line it prints.",
            }
        print(json.dumps(value, ensure_ascii=False))
    except (OSError, subprocess.SubprocessError, ValueError, RecursionError) as error:
        # A failed helper can contain private registry details in stderr.
        detail = str(error) if isinstance(error, ValueError) and not isinstance(error, json.JSONDecodeError) else "metadata unavailable"
        print(f"quota-resume-roster: {detail}", file=sys.stderr)
        return 5
    return 0


if __name__ == "__main__":
    sys.exit(main())
