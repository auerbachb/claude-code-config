#!/usr/bin/env python3
"""Check eligibility for saved-question menus, announce a live page once, or reopen it."""
import argparse
import datetime
import http.client
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo

BIN = Path(__file__).resolve().parent
SCRIPTS = BIN.parents[1] / ".claude" / "scripts"
STATE = Path.home() / ".claude" / "session-state.json"
ENDPOINT = Path(os.getenv("UNATTENDED_DIR") or STATE.parent / "unattended") / "menu-page.json"
NEW_YORK = ZoneInfo("America/New_York")


def read_command(argv, **kwargs):
    return subprocess.run(argv, capture_output=True, text=True, timeout=4, **kwargs)


def daytime(at, end):
    return "08:00" <= at.astimezone(NEW_YORK).strftime("%H:%M") < end


def eligible_snapshot():
    policy = read_command([BIN / "desk-policy.sh"], check=True)
    end = json.loads(policy.stdout)["eod_time"]
    now = datetime.datetime.now(datetime.timezone.utc)
    # Share the Desk clock override used by desk-tick.sh for deterministic tests.
    clock = os.getenv("HUMAN_QUEUE_CLOCK")
    local = datetime.datetime.strptime(clock, "%Y-%m-%d %H:%M").replace(tzinfo=NEW_YORK) if clock else now
    if not daytime(local, end):
        return None
    # Reconcile closing windows first. Exit 1 is the strict, verified inactive
    # result; unknown state also prevents the offer.
    if read_command([SCRIPTS / "presence.sh", "is-away"]).returncode != 1:
        return None
    # Derive both the gate and the CAS guards from one exact snapshot. In
    # particular, an absent presence declaration may mean inactive but not here.
    result = read_command(
        ["jq", "-cs", "-L", SCRIPTS / "lib", "--argjson", "now", str(int(now.timestamp())),
         'include "presence-decision"; select(strict_away($now) == false) | .[0] | '
         'select(decide(.presence // {}; .unattended // {}; $now).state == "here") | '
         'select(.unattended.menu_return | type == "string" and length > 0) | '
         '{presence, unattended}', STATE], check=True)
    return json.loads(result.stdout) if result.stdout.strip() else None


def live_page():
    # The private descriptor may point only at the local page. Neither a URL
    # redirect nor environment proxy settings may send its capability elsewhere.
    with os.fdopen(os.open(ENDPOINT, os.O_RDONLY | os.O_NOFOLLOW)) as f:
        meta = os.fstat(f.fileno())
        if not stat.S_ISREG(meta.st_mode) or meta.st_uid != os.getuid() or meta.st_mode & 0o077:
            return None
        url = json.load(f)["url"]
    parsed = urlsplit(url)
    if (parsed.scheme != "http" or parsed.hostname != "127.0.0.1" or not parsed.port
            or parsed.username is not None or parsed.password is not None or parsed.query
            or parsed.fragment or not re.fullmatch(r"/[A-Za-z0-9_-]{24,128}/", parsed.path)):
        return None
    conn = http.client.HTTPConnection("127.0.0.1", parsed.port, timeout=0.5)
    try:
        conn.request("GET", parsed.path + "health")
        response = conn.getresponse()
        if response.status == 200 and response.read(64).strip() == b"saved-question-page-v1":
            return url
    finally:
        conn.close()
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["gate", "offer", "reopen"])
    parser.add_argument("--session", default="")
    args = parser.parse_args()
    if args.action == "offer" and not re.fullmatch(r"[\w.-]{1,128}", args.session, re.ASCII):
        return 1
    url = None if args.action == "gate" else live_page()
    if args.action != "gate" and not url:
        return 1
    state = eligible_snapshot()
    if not state:
        return 1
    saved = state["unattended"]
    generation = saved["menu_return"]
    if args.action == "gate":
        print(generation)
        return 0
    if args.action == "offer":
        rows = json.loads(read_command([SCRIPTS / "unattended.sh", "list", "--all", "--json",
                                        "--for-delivery"], check=True).stdout)
        if not rows:
            return 1
        prior = saved.get("menu_offer")
        if isinstance(prior, dict) and prior.get("generation") == generation:
            return 10
        claim = {"generation": generation, "session": args.session}
        result = read_command([SCRIPTS / "session-state.sh", "--cas",
                               ".unattended.menu_offer=" + json.dumps(claim),
                               "--expect", json.dumps(prior), "--expect-root", json.dumps(state)])
        if result.returncode:
            if result.returncode == 7:
                latest = eligible_snapshot()
                winner = (latest or {}).get("unattended", {}).get("menu_offer") or {}
                if isinstance(winner, dict) and winner.get("generation") == generation:
                    return 10
            return 1
    print(url)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.SubprocessError, http.client.HTTPException, ValueError, KeyError, TypeError):
        sys.exit(1)
