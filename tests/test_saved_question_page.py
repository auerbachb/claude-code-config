from concurrent.futures import ThreadPoolExecutor
import contextlib
import http.client
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
from urllib.parse import urlencode, urlsplit


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "desk/bin/saved-question-page.py"
spec = importlib.util.spec_from_file_location("saved_question_page", SCRIPT)
page = importlib.util.module_from_spec(spec)
spec.loader.exec_module(page)


class TestSavedQuestionPage(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        env = patch.dict(os.environ, {"HOME": tmp.name, "UNATTENDED_DIR": tmp.name})
        env.start()
        self.addCleanup(env.stop)
        self.gen = "first-return"
        self.seed("org/first", "Which <format> & when?", ["Daily; report", "Single CSV", "Daily; report"], "Single CSV")
        self.seed("org/second", "Legacy question", [], None)
        self.server = page.Page(self.directory, gate=lambda: self.gen)
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.form = {"generation": self.gen, "csrf": self.server.csrf, "id": "U-1",
                     "repo": "org/first", "action": "answer", "choice": page.choice_id("Single CSV")}

    def seed(self, repo, question, options, recommended):
        row = {"type":"question", "id":"U-1", "at":123, "question":question,
               "options":options, "recommended":recommended,
               "now":"First line\nsecond line", "did":"Kept the <default>.",
               "why":None, "change":None, "risk":None}
        (self.directory / (repo.replace("/", "__") + ".jsonl")).write_text(json.dumps(row) + "\n")

    def request(self, path="", form=None, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=6)
        try:
            if form is None:
                conn.request("GET", self.server.prefix + path, headers=headers or {})
            else:
                request_headers = {"Origin":self.server.origin, "Content-Type":"application/x-www-form-urlencoded"}
                request_headers.update(headers or {})
                conn.request("POST", self.server.prefix + path, body=urlencode(form), headers=request_headers)
            r = conn.getresponse()
            return r.status, r.read().decode(), dict(r.getheaders())
        finally:
            conn.close()

    def test_real_store_recommendation_legacy_answer_and_replay(self):
        status, body, headers = self.request()
        self.assertEqual(status, 200)
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(headers["Referrer-Policy"], "same-origin")
        self.assertIn("Which &lt;format&gt; &amp; when?", body)
        self.assertIn("Kept the &lt;default&gt;.", body)
        self.assertIn("First line\nsecond line", body)
        self.assertIn("recording defect", body)
        self.assertEqual(body.count("<form "), 2)
        self.assertEqual(body.count("Single CSV"), 1)
        self.assertEqual(body.count("Daily; report"), 1)
        self.assertLess(body.index("Single CSV"), body.index("Daily; report"))
        self.assertEqual(body.count("(recommended)"), 1)
        self.assertNotIn(" checked", body)
        self.assertEqual(self.request("act", self.form)[0], 303)
        self.assertEqual(self.request("act", self.form)[0], 409)
        answers = self.records("org__first")
        self.assertEqual([(a["type"], a["by"], a["answer"]) for a in answers], [("answered", "operator", "Single CSV")])
        other = '  "Any format"\nworks & remains private.  '
        self.assertEqual(self.request("act", dict(self.form, repo="org/second", choice="other", other=other))[0], 303)
        self.assertEqual(self.records("org__second")[0]["answer"], other)
        self.assertNotIn("Which", self.request()[1])

    def test_current_here_default_is_hidden_and_cannot_be_answered(self):
        state = self.directory / ".claude/session-state.json"
        state.parent.mkdir()
        presence = {"state": "here", "declared_epoch": 100, "here_window": "here-a"}
        state.write_text(json.dumps({"presence": presence}))
        path = self.directory / "org__first.jsonl"
        row = json.loads(path.read_text())
        row["held_here"] = "here-a"
        path.write_text(json.dumps(row) + "\n")
        status, body, _ = self.request()
        self.assertEqual(status, 200)
        self.assertNotIn("Which &lt;format", body)
        self.assertIn("Legacy question", body)
        self.assertNotEqual(self.request("act", self.form)[0], 303)
        self.assertEqual(self.records("org__first"), [])
        presence["here_window"] = "here-b"
        state.write_text(json.dumps({"presence": presence}))
        self.assertIn("Which &lt;format", self.request()[1])
        self.assertEqual(self.request("act", self.form)[0], 303)

    def test_async_form_returns_without_navigation(self):
        headers = {"Accept": "application/json"}
        self.assertEqual(self.request("act", self.form, headers)[0], 204)
        self.assertEqual(self.request("act", self.form, headers)[0], 409)
        self.assertEqual(self.records("org__first")[0]["answer"], "Single CSV")
        self.assertEqual(self.records("org__second"), [])

    def test_browser_line_break_at_other_limit(self):
        answer = "x" * 3999 + "\r\n"
        self.assertEqual(self.request("act", dict(self.form, choice="other", other=answer))[0], 303)
        self.assertEqual(self.records("org__first")[0]["answer"], "x" * 3999 + "\n")

    def test_stored_recommendation_marker_is_shown_once_and_answered_verbatim(self):
        self.seed("org/first", "Delivery?", ["Weekly", "Daily (Recommended)"], "Daily")
        body = self.request()[1]
        self.assertEqual(body.lower().count("(recommended)"), 1)
        self.assertLess(body.index("Daily"), body.index("Weekly"))
        chosen = dict(self.form, choice=page.choice_id("Daily (Recommended)"))
        self.assertEqual(self.request("act", chosen)[0], 303)
        self.assertEqual(self.records("org__first")[0]["answer"], "Daily (Recommended)")

    def records(self, name):
        return [json.loads(line) for line in (self.directory / (name + ".jsonl")).read_text().splitlines()][1:]

    def test_gate_dismissal_and_identity(self):
        self.assertEqual(self.request("act", dict(self.form, action="dismiss"))[0], 303)
        self.assertEqual(self.records("org__first"), [])
        body = self.request()[1]
        self.assertNotIn("Which", body)
        self.assertIn("Legacy question", body)
        self.assertEqual(self.request("act", self.form)[0], 409)
        self.gen = ""
        self.assertIn('data-generation=""', self.request()[1])
        self.assertNotIn("<form ", self.request()[1])
        self.assertEqual(self.request("act", self.form)[0], 409)
        self.gen = "next-return"
        self.assertIn("Which", self.request()[1])
        self.assertEqual(self.request("act", self.form)[0], 409)
        self.assertEqual(self.records("org__first"), [])
        self.assertEqual(self.records("org__second"), [])

    def test_typed_answer_wins_the_click_race(self):
        reached = threading.Event()
        proceed = threading.Event()

        def delayed_record(repo, item, text):
            reached.set()
            if not proceed.wait(timeout=5):
                raise RuntimeError("fixture never released the click")
            page.answer(repo, item, text)

        self.server.record = delayed_record
        with ThreadPoolExecutor(max_workers=1) as pool:
            click = pool.submit(self.request, "act", self.form)
            try:
                self.assertTrue(reached.wait(timeout=5))
                page.answer("org/first", "U-1", "Typed before the click completed")
            finally:
                proceed.set()
            self.assertEqual(click.result(timeout=5)[0], 409)
        resolutions = self.records("org__first")
        self.assertEqual(len(resolutions), 1)
        self.assertEqual(resolutions[0]["answer"], "Typed before the click completed")
        self.assertEqual(resolutions[0]["by"], "operator")
        self.assertEqual(self.records("org__second"), [])

    def test_request_validation_and_health(self):
        self.assertEqual(self.request("health")[:2], (200, "saved-question-page-v1"))
        self.assertEqual(self.request("act", self.form, {"Origin":"null"})[0], 403)
        self.assertEqual(self.request("act", dict(self.form, csrf="incorrect"))[0], 403)
        self.assertEqual(self.request("act", self.form, {"Host":"unrelated.invalid"})[0], 404)
        self.assertEqual(self.request("act", dict(self.form, choice="outdated-option"))[0], 409)
        self.assertEqual(self.request("act", dict(self.form, choice="other", other=" "))[0], 400)
        self.assertEqual(self.request("act", dict(self.form, choice="other", other="x"*70000))[0], 413)
        self.assertEqual(self.records("org__first"), [])
        self.assertEqual(self.records("org__second"), [])

    def test_closed_gate_does_not_read_questions(self):
        self.gen = ""
        self.server.listing = lambda: self.fail("closed gate read the question store")
        self.assertNotIn("<form ", self.request()[1])
        self.assertEqual(self.request("act", self.form)[0], 409)
        self.assertEqual(self.request("health")[:2], (200, "saved-question-page-v1"))


class TestServerLifecycle(unittest.TestCase):
    def test_private_endpoint_and_foreground_exit(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, HOME=tmp, UNATTENDED_DIR=tmp)
            endpoint = Path(tmp) / "menu-page.json"
            proc = subprocess.Popen([sys.executable, str(SCRIPT)], env=env, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, text=True)
            try:
                limit = time.monotonic()+5
                while not endpoint.exists() and time.monotonic() < limit:
                    time.sleep(.025)
                self.assertEqual(endpoint.stat().st_mode & 0o777, 0o600)
                url = urlsplit(json.loads(endpoint.read_text())["url"])
                self.assertEqual(url.hostname, "127.0.0.1")
                self.assertGreaterEqual(len(url.path), 34)
                with contextlib.closing(http.client.HTTPConnection(url.hostname, url.port, timeout=3)) as conn:
                    conn.request("GET", url.path+"health")
                    self.assertEqual(conn.getresponse().read(), b"saved-question-page-v1")
                    conn.request("GET", "/")
                    self.assertEqual(conn.getresponse().status, 404)
                duplicate = subprocess.run([sys.executable, str(SCRIPT)], env=env, capture_output=True)
                self.assertNotEqual(duplicate.returncode, 0)
            finally:
                proc.terminate()
                out, err = proc.communicate(timeout=5)
            self.assertNotIn(url.path, out+err)
            self.assertFalse(endpoint.exists())


if __name__ == "__main__":
    unittest.main()
