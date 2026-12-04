"""Exercise the real return transitions, hook and shared offer claim with isolated state."""
import concurrent.futures
import datetime as dt
import http.server
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / ".claude/scripts"
HOOK = ROOT / ".claude/hooks/unattended-digest.sh"
HELPER = ROOT / "desk/bin/saved-question-offer.py"
SPEC = importlib.util.spec_from_file_location("saved_question_offer", HELPER)
offer_module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(offer_module)
CAP = "A" * 32


class Health(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        ok = self.path == "/" + CAP + "/health"
        self.send_response(200 if ok else 404)
        self.end_headers()
        if ok:
            self.wfile.write(b"saved-question-page-v1")

    def log_message(self, *args):
        pass


class ReturnOffers(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        home = Path(self.temp.name)
        self.dir = home / ".claude/unattended"
        self.dir.mkdir(parents=True)
        self.state = home / ".claude/session-state.json"
        self.env = dict(os.environ, HOME=str(home), UNATTENDED_DIR=str(self.dir),
                        HUMAN_QUEUE_CLOCK="2026-07-06 08:00", SESSION_STATE_REPO="example/test")
        for name in ("UNATTENDED_SH", "UNATTENDED_SESSION_STATE_SH", "UNATTENDED_PRESENCE_SH",
                     "PRESENCE_SH", "PRESENCE_SESSION_STATE_SH", "HUMAN_QUEUE_POLICY"):
            self.env.pop(name, None)
        self.server = http.server.HTTPServer(("127.0.0.1", 0), Health)
        t = threading.Thread(target=self.server.serve_forever, daemon=True)
        t.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.url = f"http://127.0.0.1:{self.server.server_port}/{CAP}/"
        self.descriptor = self.dir / "menu-page.json"
        self.descriptor.write_text(json.dumps({"url": self.url}))
        self.descriptor.chmod(0o600)
        (self.dir / "example__test.jsonl").write_text(json.dumps(
            {"type": "question", "id": "U-1", "question": "Which interval?",
             "options": ["an hour", "two hours"], "recommended": "an hour"}) + "\n")

    def command(self, *args, input_text=None):
        return subprocess.run(args, input=input_text, cwd=ROOT, env=self.env,
                              capture_output=True, text=True, timeout=15)

    def presence(self, state):
        self.command(SCRIPTS / "presence.sh", "set", state, "--by",
                     "operator-message", "--open-ended").check_returncode()

    def prompt(self, session, prompt):
        p = self.command(HOOK, input_text=json.dumps(
            {"session_id": session, "cwd": str(ROOT), "prompt": prompt}))
        p.check_returncode()
        return json.loads(p.stdout)["hookSpecificOutput"]["additionalContext"] if p.stdout.strip() else ""

    def test_one_winner_across_returns_hook_and_skills(self):
        self.presence("here")
        self.assertEqual(self.command(HELPER, "gate").returncode, 1)
        self.presence("away")
        self.assertEqual(self.command(HELPER, "gate").returncode, 1)
        self.presence("here")
        key = self.command(HELPER, "gate")
        key.check_returncode()
        self.assertTrue(key.stdout.strip())
        self.assertNotIn(self.url, self.prompt("automated", "<task-notification> work completed"))
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            hook = pool.submit(self.prompt, "chat", "hello")
            skills = [pool.submit(self.command, HELPER, "offer", "--session", name) for name in ("back", "desk")]
            results = [hook.result()] + [f.result().stdout for f in skills]
        self.assertEqual(sum(self.url in r for r in results), 1, results)
        self.assertNotIn("Which interval?", "".join(results))
        self.assertEqual(self.command(HELPER, "offer", "--session", "again").returncode, 10)
        self.assertEqual(self.command(HELPER, "reopen").stdout.strip(), self.url)
        self.presence("here")
        self.assertEqual(self.command(HELPER, "gate").stdout, key.stdout)
        self.presence("away")
        self.assertNotEqual(self.command(HELPER, "reopen").returncode, 0)
        self.presence("here")
        self.assertNotEqual(self.command(HELPER, "gate").stdout, key.stdout)
        self.assertIn(self.url, self.prompt("next", "Hello"))
        self.assertNotIn(self.url, self.prompt("later", "Another message"))
        self.assertEqual(self.command(SCRIPTS / "unattended.sh", "pending", "--repo", "example/test").stdout.strip(), "1")

    def test_held_defaults_wait_for_boundary_and_partial_reads_fall_back(self):
        self.presence("away")
        self.presence("here")
        window = json.loads(self.state.read_text())["presence"]["here_window"]
        path = self.dir / "example__test.jsonl"
        record = json.loads(path.read_text())
        record["held_here"] = window
        path.write_text(json.dumps(record) + "\n")
        self.assertEqual(self.command(HELPER, "offer", "--session", "desk").returncode, 1)
        self.assertEqual(self.prompt("chat", "hello"), "")
        self.presence("here")
        self.assertIn(self.url, self.prompt("chat", "hello"))
        # Even after an offer was claimed, a broken repository must cause
        # the hook to retain readable questions and disclose the partial list.
        (self.dir / "example__broken.jsonl").symlink_to(self.dir / "missing")
        self.assertEqual(self.command(HELPER, "offer", "--session", "chat").returncode, 1)
        result = self.prompt("chat", "hello")
        self.assertIn("Which interval?", result)
        self.assertIn("Some saved questions could not be read", result)

    def test_daylight_end_policy_unknown_state_and_unavailable_service(self):
        self.presence("away")
        self.presence("here")
        for hour, expected in [("07:59", 1), ("08:00", 0), ("17:29", 0), ("17:30", 1)]:
            self.env["HUMAN_QUEUE_CLOCK"] = "2026-01-12 " + hour
            self.assertEqual(self.command(HELPER, "gate").returncode, expected, hour)
        self.assertNotIn(self.url, self.prompt("night", "hello"))
        self.env["HUMAN_QUEUE_CLOCK"] = "2026-01-13 09:00"
        policy = self.dir / "policy.json"
        policy.write_text('{"eod_time":"09:00"}')
        self.env["HUMAN_QUEUE_POLICY"] = str(policy)
        self.assertEqual(self.command(HELPER, "gate").returncode, 1)
        del self.env["HUMAN_QUEUE_POLICY"]
        self.descriptor.chmod(0o644)
        self.assertEqual(self.command(HELPER, "offer", "--session", "bad-mode").returncode, 1)
        self.descriptor.chmod(0o600)
        self.assertEqual(self.command(HELPER, "offer", "--session", "day").stdout.strip(), self.url)
        self.state.write_text("{")
        self.assertEqual(self.command(HELPER, "gate").returncode, 1)

    def test_unattended_off_and_early_return_preserve_one_visit(self):
        self.presence("away")
        self.command(SCRIPTS / "unattended.sh", "off", "--repo", "example/test").check_returncode()
        self.assertEqual(self.command(HELPER, "gate").returncode, 0)
        self.presence("away")
        self.command(SCRIPTS / "presence.sh", "return", "--early", "--no-dialog").check_returncode()
        ret = json.loads(self.state.read_text())["unattended"]["menu_return"]
        self.assertEqual(self.command(HELPER, "gate").returncode, 1)  # presence unset after return
        self.presence("here")
        self.assertEqual(self.command(HELPER, "gate").stdout.strip(), ret)
        s = json.loads(self.state.read_text())
        s["presence"]["until_epoch"] = 1
        self.state.write_text(json.dumps(s))
        self.assertEqual(self.command(HELPER, "gate").returncode, 1)
        self.command(SCRIPTS / "presence.sh", "return", "--no-dialog").check_returncode()
        self.assertNotEqual(json.loads(self.state.read_text())["unattended"]["menu_return"], ret)

    def test_explicit_presence_can_repair_invalid_legacy_flag(self):
        self.state.write_text(json.dumps({"unattended": {"active": "invalid", "menu_return": "old"}}))
        self.presence("here")
        self.assertEqual(self.command(HELPER, "gate").returncode, 1)
        self.assertIs(json.loads(self.state.read_text())["unattended"]["active"], False)

    def test_new_york_uses_daylight_saving_time(self):
        for month, at_hour in [(1, 13), (7, 12)]:
            at = dt.datetime(2026, month, 5, at_hour, tzinfo=dt.timezone.utc)
            self.assertTrue(offer_module.daytime(at, "17:30"))
            self.assertFalse(offer_module.daytime(at - dt.timedelta(minutes=1), "17:30"))
