"""Isolated enrolled and non-enrolled consumer contracts for the pause harness."""
import concurrent.futures
import fcntl
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / ".claude/scripts/runner-downtime.py"
HOOK = ROOT / ".claude/hooks/runner-downtime-wake.sh"
spec = importlib.util.spec_from_file_location("runner_downtime", HELPER)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)

# No request leaves the fixture. Down and back are delivered to one simulated controller.
GH = '''#!/usr/bin/env python3
import base64, json, os, sys
from pathlib import Path
base=Path(os.environ["FIXTURE"])
if sys.argv[1:2] != ["api"]: sys.exit(3)
if len(sys.argv) == 3:
    repo=sys.argv[2].split("/contents/")[0].removeprefix("repos/")
    if (base/"hold-read").exists():
        import time
        (base/"reading").touch()
        while (base/"hold-read").exists(): time.sleep(.01)
    markers=json.loads((base/"manifests").read_text())
    if repo not in markers:
        print("not found (HTTP 404)",file=sys.stderr); sys.exit(1)
    print(json.dumps({"content":base64.b64encode(json.dumps(markers[repo]).encode()).decode()}))
elif sys.argv[2:5] == ["-X","POST","repos/example/control/dispatches"]:
    event=json.load(sys.stdin)
    assert event["event_type"]=="runner_downtime_v1"
    payload=event["client_payload"]
    with (base/"events").open("a") as log: log.write(json.dumps(payload)+"\\n")
    # A receiving workflow persists the last (generation, action) per machine.
    import fcntl
    with (base/"receiver.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        path=base/"availability"
        state=json.loads(path.read_text()) if path.exists() else {}
        key=payload["machine"]
        old=state.get(key, {})
        gen=payload["generation"]
        if gen > old.get("generation", -1) or (gen == old.get("generation") and payload["action"]=="back"):
            state[key]=payload
        path.write_text(json.dumps(state))
    # Simulate a lost acknowledgement after the controller accepted the request.
    if (base/"fail").exists(): sys.exit(2)
else: sys.exit(4)
'''


class TestDowntime(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name)
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        gh = self.bin / "gh"
        gh.write_text(GH)
        gh.chmod(0o755)
        self.home = self.tmp / "m2"
        self.home.mkdir()
        self.env = dict(os.environ, HOME=str(self.home), FIXTURE=str(self.tmp),
                        PATH=str(self.bin) + os.pathsep + os.environ["PATH"])
        self.dir = self.home / ".claude/runner-downtime"
        controller = {"schema": "runner-downtime/v1", "controller": "example/control"}
        self.markers = {"example/control": dict(controller, accepts_dispatch=True), "example/app": controller}
        self.set_markers(self.markers)

    def set_markers(self, markers):
        (self.tmp / "manifests").write_text(json.dumps(markers))

    def cli(self, *args, env=None):
        result = subprocess.run([str(HELPER), *map(str, args)], env=env or self.env,
                                text=True, capture_output=True, check=True, timeout=12)
        return result.stdout.strip()

    def register(self, home="m2", names=None):
        target = self.tmp / home
        target.mkdir(exist_ok=True)
        env = dict(self.env, HOME=str(target))
        self.cli("identity", home, "example/control", json.dumps(names or {"example/app": [home + "-runner"]}), env=env)
        return env

    def down(self, env=None, when="unknown", deadline=None):
        return self.cli("down", "--deadline", deadline or int(time.time()) + 30, "--return-epoch", when, env=env)

    def events(self):
        path = self.tmp / "events"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def test_preference_lives_only_in_each_home_and_unset_never_sends(self):
        self.assertEqual(json.loads(self.cli("status"))["decision"], "ask-default")
        for mode, decision in (("off", "skip"), ("ask", "ask"), ("on", "send")):
            self.cli("preference", mode)
            self.assertEqual(json.loads(self.cli("status"))["decision"], decision)
        self.assertEqual(json.loads(self.cli("status", "--choice", "skip"))["decision"], "skip")
        self.cli("preference", "off")
        self.assertEqual(json.loads(self.cli("status", "--choice", "send"))["decision"], "send")
        self.assertEqual(json.loads(self.cli("status", "--choice", "send", "--source", "relay"))["decision"], "skip")
        self.assertEqual(json.loads(self.cli("status", "--deadline", 1))["decision"], "skip")
        self.assertIn("runway ended", self.down(deadline=1))
        self.assertEqual(self.events(), [])
        self.assertEqual((self.dir / "config.json").stat().st_mode & 0o777, 0o600)

    def test_status_waiting_for_lock_cannot_prompt_after_pause_deadline(self):
        self.cli("preference", "ask")
        with (self.dir / "lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            until = int(time.time()) + 1
            status = self.cli("status", "--deadline", until)
        self.assertEqual(json.loads(status), {"decision": "skip"})
        self.assertLess(time.time(), until + 1)
        self.assertEqual(self.events(), [])

    def test_partial_adoption_clear_and_concurrent_down_from_three_macs(self):
        self.register(names={"example/app": ["m2-app"], "example/missing": ["m2-missing"]})
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            outputs = list(pool.map(lambda _: self.down(), range(2)))
        self.assertTrue(any("Skipped: example/missing" in line for line in outputs))
        self.assertEqual(len(self.events()), 1)
        r = self.events()[0]
        self.assertEqual(r["runners"], {"example/app": ["m2-app"]})
        self.assertIsNone(r["returns_at"])
        for name in ("m4", "m5"):
            self.assertIn("sent", self.down(self.register(name), int(time.time()) + 600))
        self.assertIn("cleared", self.cli("back"))
        self.assertEqual(self.cli("back"), "")
        events = self.events()
        self.assertEqual([(e["action"], e["machine"]) for e in events],
                         [("down", "m2"), ("down", "m4"), ("down", "m5"), ("back", "m2")])
        self.assertEqual(events[-1]["generation"], r["generation"])
        self.assertTrue(events[1]["returns_at"].endswith("Z"))
        self.assertIn("sent", self.down())
        self.assertGreater(self.events()[-1]["generation"], r["generation"])

        latest = self.events()[-1]
        with patch.dict(os.environ, self.env):
            runner.send(dict(r, controller="example/control"), "back", time.monotonic()+5)
        state = json.loads((self.tmp/"availability").read_text())
        self.assertEqual((state["m2"]["generation"], state["m2"]["action"]), (latest["generation"], "down"))
        self.assertEqual([state[name]["action"] for name in ("m4", "m5")], ["down", "down"])

    def test_back_during_adoption_check_waits_for_new_receipt(self):
        self.register()
        hold = self.tmp / "hold-read"
        hold.touch()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            down = pool.submit(self.down)
            try:
                until = time.monotonic() + 3
                while not (self.tmp / "reading").exists():
                    self.assertLess(time.monotonic(), until)
                    time.sleep(.01)
                self.assertFalse((self.dir / "receipt.json").exists())
                back = pool.submit(self.cli, "back")
                with self.assertRaises(concurrent.futures.TimeoutError):
                    back.result(timeout=.2)
            finally:
                hold.unlink()
            self.assertIn("sent", down.result())
            self.assertIn("cleared", back.result())
        self.assertEqual([e["action"] for e in self.events()], ["down", "back"])

    def test_unadopted_or_unconfigured_targets_never_dispatch(self):
        self.assertIn("no confirmed", self.down())
        self.register()
        self.set_markers({})
        self.assertIn("no verified controller", self.down())
        self.markers["example/app"] = {"schema": "other", "controller": "example/control"}
        self.set_markers(self.markers)
        self.assertIn("no verified consuming", self.down())
        self.assertEqual(self.events(), [])
        self.assertFalse((self.dir / "receipt.json").exists())

    def test_ambiguous_write_keeps_exact_receipt_for_clear_and_retry(self):
        self.register()
        (self.tmp / "fail").touch()
        self.assertIn("incomplete", self.down())
        path = self.dir / "receipt.json"
        receipt = json.loads(path.read_text())
        self.assertFalse(receipt["confirmed"])
        self.assertIn("incomplete", self.cli("identity", "m5", "example/control", '{"example/app":["m5-runner"]}'))
        # An uncertain down retries the original request with the same generation.
        (self.tmp / "fail").unlink()
        self.assertIn("sent", self.down())
        self.assertEqual(len({e["generation"] for e in self.events()}), 1)
        # The return reaches the recipient but its acknowledgement is lost.
        (self.tmp / "fail").touch()
        self.assertIn("incomplete", self.cli("back"))
        self.assertTrue(json.loads(path.read_text())["returning"])
        self.assertEqual(json.loads((self.tmp / "availability").read_text())["m2"]["action"], "back")
        (self.tmp / "fail").unlink()
        self.assertIn("sent", self.down())
        self.assertGreater(self.events()[-1]["generation"], receipt["generation"])
        self.assertEqual(json.loads((self.tmp / "availability").read_text())["m2"]["action"], "down")
        self.assertIn("cleared", self.cli("back"))

    def test_real_wake_only_and_retry_after_connectivity_returns(self):
        self.register()
        self.down()
        path = self.dir / "receipt.json"
        record = json.loads(path.read_text())
        record["wake"] = {"boot": "first", "wake": 12}
        path.write_text(json.dumps(record))
        with patch.object(runner, "ROOT", self.dir), patch.dict(os.environ, self.env):
            with patch.object(runner, "wake_marker", return_value=record["wake"]):
                self.assertEqual(runner.clear(time.monotonic() + 5, True), "")
            with patch.object(runner, "wake_marker", return_value={"boot": "new", "wake": 0}):
                (self.tmp / "fail").touch()
                with self.assertRaises(runner.SignalError):
                    runner.clear(time.monotonic() + 5, True)
                (self.tmp / "fail").unlink()
                self.assertIn("cleared", runner.clear(time.monotonic() + 5, True))
        self.assertFalse(path.exists())
        self.assertTrue(runner.returned({"wake": 11}, {"wake": 15000001}, 15))
        self.assertFalse(runner.returned({"wake": 11}, {"wake": 11}, 15))
        self.assertEqual(subprocess.check_output([HOOK], input=b"{}", env=self.env), b"")

    def test_only_real_return_times_are_reused(self):
        self.cli("preference", "on")
        state = self.home / ".claude/session-state.json"
        future = int(time.time()) + 3000
        state.write_text(json.dumps({"repos": {"example/app": {"leave": {"active": True},
                                                         "window": {"deadline_epoch": future}}}}))
        self.assertIsNone(json.loads(self.cli("status"))["return_epoch"])
        state.write_text(json.dumps({"repos": {"example/app": {"leave": {"active": True, "return_epoch": future}}}}))
        self.assertEqual(json.loads(self.cli("status"))["return_epoch"], future)
        state.write_text(json.dumps({"presence": {"state": "away", "until_epoch": future, "declared_epoch": future - 4000}}))
        self.assertEqual(json.loads(self.cli("status"))["return_epoch"], future)


if __name__ == "__main__":
    unittest.main()
