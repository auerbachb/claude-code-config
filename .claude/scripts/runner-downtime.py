#!/usr/bin/env python3
# catalog: scheduling-monitoring — Signal and clear planned downtime for locally registered CI runners
"""Publish or clear a planned CI runner outage for this Mac's enrolled runners."""
import argparse
import base64
import contextlib
import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = Path.home() / ".claude" / "runner-downtime"
SCHEMA = "runner-downtime/v1"
MANIFEST = ".github/runner-downtime.json"
REPO = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+")
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,99}")
POLICIES = ("on", "ask", "off")


class SignalError(Exception):
    pass


def remaining(deadline):
    seconds = deadline - time.monotonic()
    if seconds <= 0:
        raise SignalError("runway expired")
    return seconds


@contextlib.contextmanager
def locked(deadline):
    ROOT.mkdir(parents=True, mode=0o700, exist_ok=True)
    with (ROOT / "lock").open("a") as lock:
        while True:
            remaining(deadline)
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                time.sleep(min(.05, remaining(deadline)))
        yield


def load(name):
    try:
        data = json.loads((ROOT / name).read_text())
    except FileNotFoundError:
        return {}
    if not isinstance(data, dict):
        raise SignalError("local " + name + " is unreadable")
    return data


def save(name, value):
    fd, name_tmp = tempfile.mkstemp(dir=ROOT, prefix=".write-")
    try:
        with os.fdopen(fd, "w") as out:
            json.dump(value, out)
            out.flush()
            os.fsync(out.fileno())
        os.replace(name_tmp, ROOT / name)
    finally:
        Path(name_tmp).unlink(missing_ok=True)


def local_time(seconds):
    return dt.datetime.fromtimestamp(seconds, dt.timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def wake_marker():
    """Read the boot UUID and last real Mac wake, without logging machine identifiers."""
    if sys.platform != "darwin":
        return {}
    def sysctl(key):
        try:
            return subprocess.check_output(["/usr/sbin/sysctl", "-n", key], text=True,
                                           stderr=subprocess.DEVNULL, timeout=.4).strip()
        except (OSError, subprocess.SubprocessError):
            return ""
    boot = sysctl("kern.bootsessionuuid")
    wake = re.search(r"sec = (\d+), usec = (\d+)", sysctl("kern.waketime"))
    return {"boot": boot, "wake": int(wake[1]) * 1000000 + int(wake[2]) if wake else 0}


def returned(before, after, started):
    return (bool(before.get("boot") and after.get("boot") and before["boot"] != after["boot"])
            or after.get("wake", 0) > max(before.get("wake", 0), started * 1000000))


def call_gh(args, deadline, body=None):
    try:
        return subprocess.run(["gh", "api", *args], input=None if body is None else json.dumps(body),
                              capture_output=True, text=True, timeout=remaining(deadline))
    except (OSError, subprocess.SubprocessError) as exc:
        raise SignalError("GitHub unavailable or request timed out") from exc


def manifest(repo, deadline):
    result = call_gh(["repos/" + repo + "/contents/" + MANIFEST], deadline)
    if result.returncode:
        if "HTTP 404" in result.stderr:
            return {}
        raise SignalError("GitHub could not verify adoption for " + repo)
    data = json.loads(base64.b64decode(json.loads(result.stdout)["content"]))
    if not isinstance(data, dict):
        raise SignalError("invalid adoption manifest in " + repo)
    return data


def send(receipt, action, deadline):
    body = {key: receipt[key] for key in ("machine", "generation", "runners", "starts_at", "returns_at")}
    body.update(schema=SCHEMA, action=action)
    response = call_gh(["-X", "POST", "repos/" + receipt["controller"] + "/dispatches", "--input", "-"],
                       deadline, {"event_type": "runner_downtime_v1", "client_payload": body})
    if response.returncode:
        raise SignalError("GitHub did not confirm the " + action + " request")


def valid_repo(name):
    return isinstance(name, str) and bool(REPO.fullmatch(name)) and name.split("/")[1] not in (".", "..")


def identity(machine, controller, runners):
    if not NAME.fullmatch(machine) or not valid_repo(controller) or not isinstance(runners, dict) or not runners:
        raise SignalError("machine, controller and registered repository runners are required")
    if len(runners) > 30 or any(not valid_repo(repo) or not isinstance(names, list) or not names or
                                len(names) > 100 or any(not isinstance(n, str) or not n.strip() or len(n) > 256 or not n.isprintable() for n in names) or
                                len(names) != len(set(names)) for repo, names in runners.items()):
        raise SignalError("invalid repository or runner registration")
    return {"machine": machine, "controller": controller, "runners": runners}


def publish(config, deadline, return_epoch):
    current = load("receipt.json")
    if current and not current.get("returning"):
        if current.get("confirmed"):
            return "Runner downtime already sent for this Mac."
        # Retrying an uncertain write replays its exact identity and values.
        send(current, "down", deadline)
        current["confirmed"] = True
        save("receipt.json", current)
        return "Runner downtime sent for " + ", ".join(current["runners"]) + "."
    profile = config.get("identity")
    if not profile:
        return "Runner downtime skipped: this Mac has no confirmed runner registration."
    profile = identity(**profile)
    controller = profile["controller"]
    started = time.time()
    wake = wake_marker()
    manifest_control = manifest(controller, deadline)
    if manifest_control.get("schema") != SCHEMA or manifest_control.get("controller") != controller or manifest_control.get("accepts_dispatch") is not True:
        return "Runner downtime skipped: no verified controller at " + controller + "."
    adopted, skipped = {}, []
    for repo, names in profile["runners"].items():
        try:
            doc = manifest_control if repo == controller else manifest(repo, deadline)
            if doc.get("schema") == SCHEMA and doc.get("controller") == controller:
                adopted[repo] = names
                continue
        except (SignalError, ValueError, KeyError):
            pass
        skipped.append(repo)
    note = (" Skipped: " + ", ".join(skipped) + ".") if skipped else ""
    if not adopted:
        return "Runner downtime skipped: no verified consuming repositories." + note
    remaining(deadline)
    if return_epoch is not None and return_epoch <= time.time():
        return "Runner downtime skipped: the stated return time has passed."
    # Preserve a per-machine monotonic generation even after clear and across clock adjustments.
    sequence = max(int(started * 1000000), load("sequence.json").get("last", 0) + 1)
    save("sequence.json", {"last": sequence})
    receipt = {"machine": profile["machine"], "controller": controller, "runners": adopted,
               "generation": sequence, "starts_at": local_time(started), "started": started,
               "returns_at": local_time(return_epoch) if return_epoch is not None else None,
               "wake": wake, "confirmed": False}
    remaining(deadline)
    save("receipt.json", receipt)
    send(receipt, "down", deadline)
    receipt["confirmed"] = True
    save("receipt.json", receipt)
    return "Runner downtime sent for " + ", ".join(adopted) + "." + note


def clear(deadline, automatic):
    receipt = load("receipt.json")
    if not receipt:
        return ""
    if automatic and not returned(receipt["wake"], wake_marker(), receipt["started"]):
        return ""
    # A timeout can follow an accepted back. Mark that possibility durably before
    # dispatch: another operator pause must supersede it with a fresh generation.
    if not receipt.get("returning"):
        receipt["returning"] = True
        save("receipt.json", receipt)
    send(receipt, "back", deadline)
    (ROOT / "receipt.json").unlink()
    return "Runner downtime cleared for " + ", ".join(receipt["runners"]) + "."


def known_return(deadline):
    """Reuse an explicit return hint, never the time the operator plans to leave."""
    path = Path.home() / ".claude" / "session-state.json"
    if not path.is_file():
        return None
    state = json.loads(path.read_text())
    now = time.time()
    leave_ends = {leave["return_epoch"] for repo in (state.get("repos") or {}).values()
                  if isinstance(repo, dict) for leave in [repo.get("leave")]
                  if isinstance(leave, dict) and leave.get("active") is True
                  and type(leave.get("return_epoch")) is int and leave["return_epoch"] > now}
    if len(leave_ends) == 1:
        return leave_ends.pop()
    result = subprocess.run([HERE / "presence.sh", "status", "--json"], capture_output=True,
                            text=True, timeout=min(2, remaining(deadline)))
    if not result.returncode:
        presence = json.loads(result.stdout)
        end = presence.get("until_epoch")
        if presence.get("state") == "away" and type(end) is int and end > time.time():
            return end
    return None


def pause_status(args):
    skip = {"decision": "skip"}
    budget = 4 if args.deadline is None else min(4, args.deadline - time.time())
    if args.source != "operator" or args.choice == "skip" or budget <= 0:
        return skip
    deadline = time.monotonic() + budget
    try:
        with locked(deadline):
            config = load("config.json")
            mode = config.get("preference")
            decision = "send" if args.choice == "send" else {
                "on": "send", "ask": "ask", "off": "skip"}.get(mode, "ask-default")
            result = {"preference": mode, "registered": bool(config.get("identity")),
                      "decision": decision, "return_epoch": known_return(deadline) if decision != "skip" else None}
            remaining(deadline)
            return result
    except (SignalError, subprocess.TimeoutExpired):
        return skip


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subs = parser.add_subparsers(dest="command", required=True)
    status = subs.add_parser("status")
    status.add_argument("--choice", choices=("default", "send", "skip"), default="default")
    status.add_argument("--source", choices=("operator", "relay"), default="operator")
    status.add_argument("--deadline", type=int)
    pref = subs.add_parser("preference")
    pref.add_argument("mode", choices=POLICIES)
    enroll = subs.add_parser("identity")
    enroll.add_argument("machine")
    enroll.add_argument("controller")
    enroll.add_argument("runners", help='confirmed JSON map {"owner/repo":["runner-name"]}')
    down = subs.add_parser("down")
    down.add_argument("--deadline", type=int, required=True, help="pause runway end in Unix seconds")
    down.add_argument("--return-epoch", required=True, help="Unix seconds or unknown")
    subs.add_parser("back")
    subs.add_parser("wake")
    args = parser.parse_args()
    if args.command == "status":
        print(json.dumps(pause_status(args)))
        return
    if args.command in ("back", "wake") and not (ROOT / "lock").exists():
        return
    budget = min(8, args.deadline - time.time()) if args.command == "down" else 4
    if budget <= 0:
        print("Runner downtime skipped: pause runway ended.")
        return
    # A return can arrive while a down holds the lock for its eight-second budget.
    if args.command in ("back", "wake"):
        budget += 8
    deadline = time.monotonic() + budget
    with locked(deadline):
        if args.command in ("back", "wake"):
            text = clear(deadline, args.command == "wake")
        else:
            config = load("config.json")
            if args.command == "down":
                epoch = None if args.return_epoch == "unknown" else int(args.return_epoch)
                text = publish(config, deadline, epoch)
            else:
                if args.command == "preference":
                    config["preference"] = args.mode
                else:
                    new_identity = identity(args.machine, args.controller, json.loads(args.runners))
                    if load("receipt.json") and new_identity != config.get("identity"):
                        raise SignalError("clear this Mac's pending signal before changing its identity")
                    config["identity"] = new_identity
                save("config.json", config)
                text = "Runner downtime settings saved locally."
    if text:
        print(text)


if __name__ == "__main__":
    try:
        main()
    except (SignalError, OSError, ValueError, OverflowError, TypeError, KeyError, subprocess.SubprocessError) as error:
        # A signal cannot block pause. Never disclose API responses or credentials.
        detail = str(error) if isinstance(error, SignalError) else "local or GitHub data unavailable"
        print("Runner downtime incomplete: " + detail + ".")
