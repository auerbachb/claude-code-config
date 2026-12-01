import contextlib
import io
import importlib.util
import json
import os
import shlex
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


MODULE = Path(__file__).resolve().parents[1] / ".claude/scripts/lib/quota_resume_roster.py"
SPEC = importlib.util.spec_from_file_location("quota_resume_roster", MODULE)
roster = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(roster)


class QuotaResumeRosterTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.source = self.home / ".claude"
        self.projects = self.source / "projects"
        self.projects.mkdir(parents=True)
        self.root = roster.roster_path(self.home)
        self.root.parent.mkdir()
        self.handoff = self.root.parent / "handoff.md"
        self.handoff.write_text("Verified local handoff\n")
        self.wt = self.home / "a coworker's repo"
        self.wt.mkdir()
        self.work = self.home / "physically-personal"
        self.work.mkdir()
        (self.work / "projects").symlink_to(self.projects, target_is_directory=True)
        self.other = self.home / "different-profile"
        (self.other / "projects").mkdir(parents=True)
        self.accounts = roster.registered_accounts([
            {"label": "personal@example.com", "launcher": "claude-personal", "profile_dir": str(self.source)},
            {"label": "work@example.com", "launcher": "claude-work", "profile_dir": str(self.work)},
            {"label": "split@example.com", "launcher": "claude-split", "profile_dir": str(self.other)},
        ])
        self.label = "personal@example.com"
        self.sid = "11111111-aaaa-4aaa-8aaa-111111111111"
        self.sid2 = "22222222-bbbb-4bbb-8bbb-222222222222"

    def put_transcript(self, sid):
        project = self.projects / "project-key"
        project.mkdir(exist_ok=True)
        (project / (sid + ".jsonl")).write_text("fixture transcript content must never be read\n")

    def record(self, sid, cwd):
        return roster.record(self.root, self.label, self.source, sid, str(cwd),
                             "Work on the fixture", "end", str(self.handoff))

    def test_two_own_checkpoints_and_exact_shell_round_trip(self):
        second = self.home / "another worktree"
        second.mkdir()
        for sid, cwd in ((self.sid, self.wt), (self.sid2, second)):
            self.put_transcript(sid)
            self.record(sid, cwd)
        value = roster.list_records(self.root, self.accounts, self.label, self.source)
        first, other = value["entries"]
        self.assertEqual([first["cwd"], other["cwd"]], [str(self.wt), str(second)])
        self.assertIn("Close the original", value["precondition"])
        eligible, split = first["options"]
        self.assertEqual(eligible["target_account"], "work@example.com")
        self.assertEqual(split, {"target_account": "split@example.com", "status": "not portable", "handoff": str(self.handoff)})
        fake = 'claude-work() { printf "%s\\n" "$PWD" "$1" "$2"; }\n'
        actual = subprocess.check_output(["bash", "-c", fake + eligible["command"]], text=True).splitlines()
        self.assertEqual(actual, [str(self.wt), "--resume", self.sid])
        self.assertNotIn("fixture transcript content", json.dumps(value))

    def test_unavailable_history_never_has_resume_command(self):
        self.record(self.sid, self.wt)
        entry = roster.list_records(self.root, self.accounts, self.label, self.source)["entries"][0]
        self.assertTrue(all(option["status"] == "not portable" and "command" not in option for option in entry["options"]))

    def test_park_is_deduplicated_and_other_account_is_not_disclosed(self):
        self.put_transcript(self.sid)
        park = {"checkpoint": "usage-limit-park", "session_id": self.sid, "cwd": str(self.wt),
                "summary": "Parked review", "handoff": str(self.handoff), "source_profile": str(self.source)}
        different = dict(park, session_id=self.sid2, source_profile=str(self.work), summary="Other account")
        value = roster.list_records(self.root, self.accounts, self.label, self.source, [park, park, different], "read")
        self.assertEqual([(x["session_id"], x["checkpoint"]) for x in value["entries"]], [(self.sid, "usage-limit-park")])
        self.assertNotIn("Other account", json.dumps(value))

    def park(self, cwd, handoff):
        return {"checkpoint": "usage-limit-park", "session_id": self.sid, "cwd": str(cwd),
                "summary": "Parked review", "handoff": str(handoff), "source_profile": str(self.source)}

    def test_missing_worktree_keeps_verified_handoff_without_resume(self):
        self.put_transcript(self.sid)
        missing = self.home / "missing worktree"
        target = roster.account_for_launcher(self.accounts, self.label, "claude-work")
        value = roster.list_records(self.root, {target: self.accounts[target]}, self.label, self.source,
                                    [self.park(missing, self.handoff)], "read")
        entry, = value["entries"]
        self.assertEqual(value["unreadable_records"], 0)
        self.assertEqual(entry["handoffs"], [{"path": str(self.handoff), "cwd": str(missing),
                                              "cwd_available": False}])
        self.assertEqual(entry["options"], [{"target_account": target, "status": "not portable",
                                             "handoff": str(self.handoff)}])
        self.assertFalse(missing.exists())

    def test_same_worktree_preserves_distinct_handoffs_and_one_command(self):
        self.put_transcript(self.sid)
        self.record(self.sid, self.wt)
        second = self.root.parent / "pr-102.md"
        second.write_text("Second verified handoff")
        records = [self.park(self.wt, self.handoff), self.park(self.wt, second), self.park(self.wt, second)]
        value = roster.list_records(self.root, self.accounts, self.label, self.source, records, "read")
        entry, = value["entries"]
        self.assertEqual(entry["checkpoint"], "end")
        self.assertEqual(entry["handoff"], str(self.handoff))
        self.assertEqual([row["path"] for row in entry["handoffs"]], [str(self.handoff), str(second)])
        self.assertTrue(all(row["cwd_available"] for row in entry["handoffs"]))
        commands = [option["command"] for option in entry["options"] if "command" in option]
        self.assertEqual(len(commands), 1)
        self.assertNotIn("Second verified handoff", json.dumps(value))

    def test_invalid_handoff_excluded_and_mixed_locations_never_authorize(self):
        self.put_transcript(self.sid)
        self.record(self.sid, self.wt)
        second = self.root.parent / "pr-102.md"
        second.write_text("Second verified handoff")
        untrusted = self.home / "outside-handoffs.md"
        untrusted.write_text("Outside handoff directory")
        missing = self.home / "missing worktree"
        records = [self.park(missing, second), self.park(self.wt, untrusted)]
        value = roster.list_records(self.root, self.accounts, self.label, self.source, records, "read")
        entry, = value["entries"]
        self.assertEqual(value["unreadable_records"], 2)
        self.assertEqual([(row["path"], row["cwd_available"]) for row in entry["handoffs"]],
                         [(str(self.handoff), True), (str(second), False)])
        self.assertTrue(all(option["status"] == "not portable" and "command" not in option
                            for option in entry["options"]))
        self.assertNotIn(str(untrusted), json.dumps(value))

    def test_park_summary_is_normalized_without_hiding_the_checkpoint(self):
        park = {"checkpoint": "usage-limit-park", "session_id": self.sid, "cwd": str(self.wt),
                "summary": "  Adopted\n  park " + "a" * 200,
                "handoff": str(self.handoff), "source_profile": str(self.source)}
        value = roster.list_records(self.root, self.accounts, self.label, self.source, [park], "read")
        self.assertEqual(value["unreadable_records"], 0)
        self.assertEqual(value["entries"][0]["summary"], "Adopted park " + "a" * 167)
        park["summary"] = {"text": "unexpected"}
        value = roster.list_records(self.root, self.accounts, self.label, self.source, [park], "read")
        self.assertEqual(value["unreadable_records"], 1)
        self.assertEqual(value["entries"], [])

    def test_suggestion_ranks_verified_weekly_headroom_and_fails_on_ambiguity(self):
        def row(label, used, status="ok", window="7-day", reset=2000, provider="claude"):
            return dict(label=label, used_pct=used, status=status, window=window,
                        resets_at_epoch=reset, provider=provider)

        def suggest(rows, observed=900):
            return roster.suggest_account(self.accounts, self.label, rows, 95, observed, 1000, 120)

        work, split = "work@example.com", "split@example.com"
        ranked = [row(work, 18), row(work, 66, window="7-day sonnet"), row(split, 45),
                  row(split, 99, window="5-hour"), row("codex@example.com", 0, provider="codex")]
        self.assertEqual(suggest(ranked), {"decision": "suggested", "launcher": "claude-split"})
        self.assertEqual(suggest([row(work, 35), row(split, 35)]),
                         {"decision": "suggested", "launcher": "claude-split"})
        self.assertEqual(suggest([row(work, 95), row(split, None, "needs-login")]), {"decision": "none"})
        self.assertEqual(suggest([row(work, 25), row(split, None, "needs-login")]),
                         {"decision": "suggested", "launcher": "claude-work"})
        for rows in ([row(work, 25)], [row(work, 25), row(split, None, "rate-limited")],
                     [row(work, 25), row(split, 10, reset=999)],
                     [row(work, 25), row(split, 10), row(split, 20)],
                     [row(work, 25), row(split, True)], [row(work, 25), row(split, float("nan"))]):
            self.assertEqual(suggest(rows), {"decision": "unknown"})
        self.assertEqual(suggest(ranked, observed=879), {"decision": "unknown"})
        self.assertEqual(suggest(ranked, observed=1001), {"decision": "unknown"})

    def test_target_launcher_must_be_an_exact_registered_alternative(self):
        self.assertEqual(roster.account_for_launcher(self.accounts, self.label, "claude-work"),
                         "work@example.com")
        for wrong in ("claude-personal", "claude-wor", "claude-work; echo bad", "work@example.com"):
            with self.assertRaises(ValueError):
                roster.account_for_launcher(self.accounts, self.label, wrong)

    def test_targeted_list_only_displays_the_selected_existing_option(self):
        self.put_transcript(self.sid)
        self.record(self.sid, self.wt)
        registry = [{"label": label, "launcher": name, "profile_dir": str(path)}
                    for label, (name, path) in self.accounts.items()]
        output = io.StringIO()
        with patch.object(Path, "home", return_value=self.home), \
                patch.object(roster, "metadata", return_value=registry), \
                patch.object(roster, "read_park_records", return_value=([], "read")), \
                patch.dict(os.environ, CLAUDE_CONFIG_DIR=str(self.source), AI_QUOTAS_CONFIG=""), \
                patch.object(roster.sys, "argv", ["roster", "list", "--target", "claude-work"]), \
                contextlib.redirect_stdout(output):
            self.assertEqual(roster.main(), 0)
            portable = json.loads(output.getvalue())
            output.seek(0)
            output.truncate(0)
            (self.projects / "project-key" / (self.sid + ".jsonl")).unlink()
            self.assertEqual(roster.main(), 0)
            handoff_only = json.loads(output.getvalue())
        options = portable["entries"][0]["options"]
        self.assertEqual([option["target_account"] for option in options], ["work@example.com"])
        self.assertIn("claude-work --resume", options[0]["command"])
        prerequisite = portable["launcher_prerequisite"]
        self.assertEqual(prerequisite["shell"], "zsh")
        self.assertEqual(shlex.split(prerequisite["setup_command"]),
                         ["AI_QUOTAS_CONFIG=" + str(self.home / ".claude" / "ai-quotas.json"),
                          str(MODULE.parents[1] / "ai-quotas-setup.sh"), "launchers"])
        self.assertIn("source line it prints", prerequisite["instruction"])
        self.assertNotIn("launcher_prerequisite", handoff_only)
        self.assertNotIn("command", handoff_only["entries"][0]["options"][0])

    def test_manual_setup_and_resume_keep_the_same_relative_registry(self):
        self.put_transcript(self.sid)
        self.record(self.sid, self.wt)
        registry = [{"label": label, "launcher": name, "profile_dir": str(path)}
                    for label, (name, path) in self.accounts.items()]
        relative = "config from Alice's $home.json"
        absolute = str(Path.cwd() / relative)
        scripts = self.home / "Alice's $ scripts"
        lib = scripts / "lib"
        lib.mkdir(parents=True)
        setup_script = scripts / "ai-quotas-setup.sh"
        setup_script.write_text('#!/bin/sh\nprintf "%s\\n" "$AI_QUOTAS_CONFIG" "$@"\n')
        setup_script.chmod(0o700)
        output = io.StringIO()
        with patch.object(Path, "home", return_value=self.home), \
                patch.object(roster, "__file__", str(lib / MODULE.name)), \
                patch.object(roster, "metadata", return_value=registry), \
                patch.object(roster, "read_park_records", return_value=([], "read")), \
                patch.dict(os.environ, CLAUDE_CONFIG_DIR=str(self.source), AI_QUOTAS_CONFIG=relative), \
                patch.object(roster.sys, "argv", ["roster", "list", "--target", "claude-work"]), \
                contextlib.redirect_stdout(output):
            self.assertEqual(roster.main(), 0)
        listing = json.loads(output.getvalue())
        setup = listing["launcher_prerequisite"]["setup_command"]
        self.assertEqual(shlex.split(setup)[0], "AI_QUOTAS_CONFIG=" + absolute)
        command = listing["entries"][0]["options"][0]["command"]
        fake = 'claude-work() { printf "%s\\n" "$AI_QUOTAS_CONFIG" "$PWD" "$1" "$2"; }\n'
        env = dict(os.environ, AI_QUOTAS_CONFIG="different-registry.json")
        shell = shutil.which("zsh") or "bash"
        actual_setup = subprocess.check_output([shell, "-c", setup], env=env, cwd=self.wt, text=True).splitlines()
        self.assertEqual(actual_setup, [absolute, "launchers"])
        actual = subprocess.check_output([shell, "-c", fake + command], env=env, text=True).splitlines()
        self.assertEqual(actual, [absolute, str(self.wt), "--resume", self.sid])

    def run_skill_block(self, name, anchor, env, trailer=""):
        skill = MODULE.parents[2] / "skills" / name / "SKILL.md"
        block = skill.read_text().split(f"<!-- test-anchor: {anchor} -->", 1)[1]
        block = block.split("```bash\n", 1)[1].split("\n```", 1)[0]
        return subprocess.run(["bash", "-c", block + "\n" + trailer], cwd=self.wt, env=env,
                              capture_output=True, text=True)

    def test_end_and_end_resume_use_the_native_session_bound_to_task_hooks(self):
        gate = self.home / "gate"
        gate.write_text('#!/bin/bash\nprintf "%s\\n" "$@"\n')
        gate.chmod(0o700)
        state = self.home / "state"
        state.write_text('#!/bin/bash\nif [[ "$1" == --repo-key ]]; then echo owner/repo; fi\n')
        state.chmod(0o700)
        env = dict(os.environ, CLAUDE_CODE_SESSION_ID=self.sid, CLAUDE_SESSION_ID="legacy",
                   EXECUTION_PAUSE_SH=str(gate), SESSION_STATE_SH=str(state), WINDOW_MINUTES="0")
        end = self.run_skill_block("end", "end-native-session-gate", env)
        self.assertEqual(end.returncode, 0)
        self.assertEqual(end.stdout.splitlines()[:3], ["--activate", "--session", self.sid])
        def resume():
            return self.run_skill_block("end-resume", "end-resume-native-session", env,
                                        'printf "%s" "$SESSION_ID"').stdout
        self.assertEqual(resume(), self.sid)
        env["CLAUDE_CODE_SESSION_ID"] = "not-a-native-uuid"
        self.assertEqual(resume(), "legacy")
        del env["CLAUDE_SESSION_ID"]
        self.assertEqual(resume(), "default")

    def test_end_resume_checks_the_other_key_without_clearing_or_guessing_it(self):
        gate = self.home / "other-gate"
        gate.write_text('#!/bin/bash\nprintf "%s\\n" "$*" >> "$GATE_CALLS"\n'
                        'printf "%s\\n" "$LEGACY_STATUS"; exit "$LEGACY_RC"\n')
        gate.chmod(0o700)
        calls = self.home / "other-gate-calls"
        env = dict(os.environ, SESSION_ID=self.sid, CLAUDE_SESSION_ID="legacy:raw/key",
                   EXECUTION_PAUSE_SH=str(gate), GATE_CALLS=str(calls), LEGACY_RC="0")
        for status, exit_code, expected in [("active", "0", 1), ("inactive", "4", 1),
                                             ("unexpected", "0", 1), ("inactive", "0", 0)]:
            with self.subTest(status=status, exit_code=exit_code):
                calls.write_text("")
                env.update(LEGACY_STATUS=status, LEGACY_RC=exit_code)
                result = self.run_skill_block("end-resume", "end-resume-other-gate", env,
                                              'printf "can continue"')
                self.assertEqual(result.returncode, expected)
                self.assertEqual(result.stdout, "can continue" if expected == 0 else "")
                self.assertEqual(calls.read_text().splitlines(), ["--status --session legacy:raw/key"])
        calls.write_text("")
        env["SESSION_ID"] = ""
        result = self.run_skill_block("end-resume", "end-resume-other-gate", env)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls.read_text(), "")

    def test_go_on_checks_legacy_and_native_gate_without_turning_failures_into_absence(self):
        gate = self.home / "status"
        gate.write_text('#!/bin/bash\nprintf "%s\\n" "$3" >> "$GATE_CALLS"\n'
                        'if [[ "$3" == "$CLAUDE_CODE_SESSION_ID" ]]; then echo "$NATIVE_STATUS"; '
                        'else echo "$LEGACY_STATUS"; fi\n')
        gate.chmod(0o700)
        calls = self.home / "calls"
        env = dict(os.environ, CLAUDE_CODE_SESSION_ID=self.sid, SESSION_ID="default",
                   EXECUTION_PAUSE_SH=str(gate), GATE_CALLS=str(calls), NATIVE_STATUS="inactive",
                   LEGACY_STATUS="active")
        env.pop("CLAUDE_SESSION_ID", None)

        def probe():
            return self.run_skill_block("go-on", "go-on-live-native-session-gate", env,
                                        'printf "%s" "$GATE_LIVE"').stdout
        self.assertEqual(probe(), "active")
        self.assertEqual(calls.read_text().splitlines(), [self.sid, "default"])
        env.update(NATIVE_STATUS="active", LEGACY_STATUS="unreadable")
        self.assertEqual(probe(), "active")
        env.update(NATIVE_STATUS="malformed", LEGACY_STATUS="inactive")
        self.assertEqual(probe(), "unreadable")
        env.update(NATIVE_STATUS="inactive")
        self.assertEqual(probe(), "inactive")

        calls.write_text("")
        env.update(CLAUDE_SESSION_ID="legacy:with/slash", SESSION_ID="legacy_with_slash",
                   LEGACY_STATUS="active")
        self.assertEqual(probe(), "active")
        self.assertEqual(calls.read_text().splitlines(), [self.sid, "legacy:with/slash"])
        calls.write_text("")
        env["CLAUDE_SESSION_ID"] = self.sid
        self.assertEqual(probe(), "inactive")
        self.assertEqual(calls.read_text().splitlines(), [self.sid])

    def test_resume_options_never_executes_checkout_or_path_fallback(self):
        def executable(path, body):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("#!/bin/bash\n" + body + "\n")
            path.chmod(0o700)

        relative = Path(".claude/scripts/quota-resume-roster.sh")
        executable(self.wt / relative, 'echo "checkout should not run"')
        executable(self.wt / relative.name, 'echo "PATH should not run"')
        env = dict(os.environ, HOME=str(self.home), PATH=str(self.wt) + os.pathsep + os.environ["PATH"])
        run = lambda: self.run_skill_block("go-on", "go-on-quota-resume-options", env)
        missing = run()
        self.assertEqual((missing.returncode, missing.stdout), (1, ""))
        executable(self.home / relative, 'printf "installed %s\\n" "$1"')
        self.assertEqual(run().stdout, "installed list\n")
        executable(self.home / relative, 'printf "%s\\n" "$@"')
        env["QUOTA_RESUME_TARGET"] = "claude-work"
        self.assertEqual(run().stdout.splitlines(), ["list", "--target", "claude-work"])
        env["QUOTA_RESUME_TARGET"] = "claude-work; echo bad"
        rejected = run()
        self.assertEqual((rejected.returncode, rejected.stdout), (1, ""))
        del env["QUOTA_RESUME_TARGET"]
        executable(self.home / ".claude/skills-worktree" / relative, 'printf "worktree %s\\n" "$1"; exit 5')
        broken = run()
        self.assertEqual((broken.returncode, broken.stdout), (5, "worktree list\n"))
        del env["HOME"]
        missing = run()
        self.assertEqual((missing.returncode, missing.stdout), (1, ""))

    def test_end_roster_uses_only_the_audited_conversation(self):
        helper = self.home / "recorder"
        helper.write_text('#!/bin/bash\nprintf "%s\\n" "$@"\n')
        helper.chmod(0o700)
        env = dict(os.environ, RESUME_STOP_VERIFIED="true", QUOTA_RESUME_ROSTER_SH=str(helper),
                   PUBLISH_RC="0", EXECUTION_GATE_PERSISTED="1", WINDDOWN_PERSISTED="1",
                   SESSION_ID="default", RESUME_CWD=str(self.wt), RESUME_SUMMARY="Stopped work", OUT=str(self.handoff))
        run = lambda: self.run_skill_block("end", "end-quota-resume-record", env)
        missing = run()
        self.assertEqual(missing.stdout, "")
        self.assertIn("no verified Claude session UUID", missing.stderr)
        env["SESSION_ID"] = self.sid
        self.assertEqual(run().stdout.splitlines(), ["record", "--kind", "end", "--session", self.sid,
                         "--cwd", str(self.wt), "--summary", "Stopped work", "--handoff", str(self.handoff)])
        env["RESUME_STOP_VERIFIED"] = "false"
        self.assertEqual(run().stdout, "")

    def test_conflicting_checkpoint_paths_withhold_the_command(self):
        self.put_transcript(self.sid)
        self.record(self.sid, self.wt)
        park = {"checkpoint": "usage-limit-park", "session_id": self.sid, "cwd": str(self.home),
                "summary": "Conflicting checkpoint", "handoff": str(self.handoff), "source_profile": str(self.source)}
        value = roster.list_records(self.root, self.accounts, self.label, self.source, [park], "read")
        self.assertEqual(value["unreadable_records"], 1)
        self.assertTrue(all("command" not in x for x in value["entries"][0]["options"]))

    def test_home_dotfiles_checkout_only_writes_ignored_untracked_roster(self):
        subprocess.run(["git", "init", "--quiet", str(self.home)], check=True)
        self.assertEqual(roster.roster_path(self.home), self.root)
        with self.assertRaises(ValueError):
            roster.roster_path(self.home, write=True)
        (self.home / ".gitignore").write_text("/.claude/handoffs/claude-resume-roster/\n")
        self.assertEqual(roster.roster_path(self.home, write=True), self.root)
        self.root.mkdir()
        existing = self.root / "already-tracked.json"
        existing.write_text("{}\n")
        subprocess.run(["git", "-C", str(self.home), "add", "-f", "--", str(existing)], check=True)
        with self.assertRaises(ValueError):
            roster.roster_path(self.home, write=True)

    def test_primary_identity_fallback_and_unsafe_roster_path(self):
        external_registry = {self.label: ("claude-personal", self.other), "work@example.com": ("claude-work", self.work)}
        self.assertEqual(roster.source_account(external_registry, str(self.source), "PERSONAL@example.com"), (self.label, self.source))
        with self.assertRaises(ValueError):
            roster.source_account(external_registry, str(self.source))
        self.root.symlink_to(self.wt, target_is_directory=True)
        with self.assertRaises(ValueError):
            roster.roster_path(self.home)

    def write_usage(self, sid, tokens=None, compact=None, secret="SECRET_TRANSCRIPT_TEXT"):
        project = self.projects / "project-key"
        project.mkdir(exist_ok=True)
        lines = []
        if compact == "before":
            lines.append({"type": "system", "subtype": "compact_boundary", "content": secret})
        if tokens is not None:
            third = tokens // 3
            usage = {"input_tokens": third, "cache_read_input_tokens": third,
                     "cache_creation_input_tokens": tokens - 2 * third}
            lines.append({"type": "assistant", "message": {"role": "assistant", "content": secret, "usage": usage}})
        if compact == "after":
            lines.append({"type": "system", "subtype": "compact_boundary", "content": secret})
        (project / (sid + ".jsonl")).write_text("".join(json.dumps(row) + "\n" for row in lines))

    def test_resume_list_orders_small_and_compacted_threads_and_shows_sizes(self):
        big = "11111111-aaaa-4aaa-8aaa-111111111111"
        small = "22222222-bbbb-4bbb-8bbb-222222222222"
        mid = "33333333-cccc-4ccc-8ccc-333333333333"
        same = "44444444-dddd-4ddd-8ddd-444444444444"
        fresh = "55555555-eeee-4eee-8eee-555555555555"
        for sid, cwd in ((big, self.wt), (small, self.home / "small"), (mid, self.home / "mid"),
                         (same, self.home / "same"), (fresh, self.home / "fresh")):
            cwd.mkdir(exist_ok=True)
            self.record(sid, cwd)
        self.write_usage(big, 90000)
        self.write_usage(small, 3000)
        self.write_usage(mid, 12000)
        self.write_usage(same, 12000, compact="before")
        self.write_usage(fresh, 80000, compact="after")
        value = roster.list_records(self.root, self.accounts, self.label, self.source)
        order = [(entry["session_id"], entry["context_tokens"], entry["freshly_compacted"]) for entry in value["entries"]]
        self.assertEqual(order, [
            (fresh, None, True),
            (small, 3000, False),
            (same, 12000, True),
            (mid, 12000, False),
            (big, 90000, False),
        ])
        labels = {entry["session_id"]: entry["context_label"] for entry in value["entries"]}
        self.assertEqual(labels[small], "about 3k tokens")
        self.assertEqual(labels[mid], "about 12k tokens")
        self.assertEqual(labels[same], "about 12k tokens, just compacted")
        self.assertEqual(labels[fresh], "size unknown, just compacted")
        self.assertNotIn("SECRET_TRANSCRIPT_TEXT", json.dumps(value))
        notice = roster.format_move_notice(value["entries"])
        self.assertTrue(notice.startswith(" Stopped threads, small or just compacted first: 55555555"))
        self.assertIn("22222222 about 3k tokens", notice)
        self.assertIn("33333333 about 12k tokens", notice)
        self.assertLess(notice.index("22222222"), notice.index("33333333"))
        self.assertLess(notice.index("33333333"), notice.index("11111111"))
        self.assertIn("Rebuilding the measured context shown", notice)
        self.assertNotIn("full price", notice)
        self.assertNotIn("SECRET_TRANSCRIPT_TEXT", notice)
        self.assertIn("no transcript context to rebuild", roster.format_move_notice([]))
        self.assertIn("stopped-thread roster is unknown",
                      roster.format_move_notice([], park_lookup="unavailable"))
        self.assertIn("park lookup is unavailable",
                      roster.format_move_notice([], park_lookup="unavailable"))
        self.assertIn("checkpoint records are unreadable",
                      roster.format_move_notice([], park_lookup="read", unreadable_records=2))
        self.assertNotIn("No stopped threads are recorded",
                         roster.format_move_notice([], park_lookup="unavailable", unreadable_records=1))

    def test_old_compaction_is_not_just_compacted(self):
        sid = "66666666-ffff-4fff-8fff-666666666666"
        project = self.projects / "project-key"
        project.mkdir(exist_ok=True)
        rows = [{"type": "system", "subtype": "compact_boundary"}]
        for _ in range(6):
            rows.append({"type": "assistant", "message": {"role": "assistant", "usage": {
                "input_tokens": 100, "cache_read_input_tokens": 200, "cache_creation_input_tokens": 300}}})
        (project / (sid + ".jsonl")).write_text("".join(json.dumps(r) + "\n" for r in rows))
        self.assertEqual(roster.context_estimate(self.projects, sid), (600, False))

    def test_omitted_token_field_is_unknown_and_an_explicit_zero_counts(self):
        complete = {"type": "assistant", "message": {"usage": {
            "input_tokens": 10, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0}}}
        self.assertEqual(roster._usage_tokens(complete), 10)
        partial = {"type": "assistant", "message": {"usage": {
            "input_tokens": 100, "cache_read_input_tokens": 50}}}
        self.assertIsNone(roster._usage_tokens(partial))
        sid = "66666666-ffff-4fff-8fff-666666666666"
        project = self.projects / "project-key"
        project.mkdir(exist_ok=True)
        (project / (sid + ".jsonl")).write_text(json.dumps(partial) + "\n")
        self.assertEqual(roster.context_estimate(self.projects, sid), (None, False))

    def test_newer_incomplete_usage_replaces_the_previous_size(self):
        sid = "77777777-aaaa-4aaa-8aaa-777777777777"
        project = self.projects / "project-key"
        project.mkdir(exist_ok=True)
        path = project / (sid + ".jsonl")

        def assistant(fields, sidechain=False):
            row = {"type": "assistant", "message": {"role": "assistant", "usage": fields}}
            if sidechain:
                row["isSidechain"] = True
            return row

        complete = {"input_tokens": 1000, "cache_read_input_tokens": 1000, "cache_creation_input_tokens": 1000}
        partial = {"input_tokens": 5, "cache_read_input_tokens": 5}
        path.write_text(json.dumps(assistant(complete)) + "\n" + json.dumps(assistant(partial)) + "\n")
        self.assertEqual(roster.context_estimate(self.projects, sid), (None, False))
        path.write_text("".join(json.dumps(row) + "\n" for row in (
            assistant(complete), assistant(partial), assistant(complete))))
        self.assertEqual(roster.context_estimate(self.projects, sid), (3000, False))
        path.write_text("".join(json.dumps(row) + "\n" for row in (
            assistant(complete),
            assistant(complete, sidechain=True),
            {"type": "user", "message": {"role": "user", "content": "SECRET_TRANSCRIPT_TEXT"}},
        )))
        self.assertEqual(roster.context_estimate(self.projects, sid), (3000, False))
        rows = [{"type": "system", "subtype": "compact_boundary"}]
        rows.extend(assistant(complete) for _ in range(3))
        rows.append(assistant(partial))
        path.write_text("".join(json.dumps(row) + "\n" for row in rows))
        self.assertEqual(roster.context_estimate(self.projects, sid), (None, True))
        path.write_text("".join(json.dumps(row) + "\n" for row in (
            {"type": "system", "subtype": "compact_boundary"}, assistant(complete, sidechain=True))))
        self.assertEqual(roster.context_estimate(self.projects, sid), (None, True))

    def test_threads_uses_primary_profile_and_reports_roster_coverage(self):
        isolated = self.home / "isolated-personal"
        isolated.mkdir()
        unrelated = self.home / "unrelated-profile"
        unrelated.mkdir()
        primary_stop = "88888888-aaaa-4aaa-8aaa-888888888888"
        decoy = "99999999-bbbb-4bbb-8bbb-999999999999"
        other = "aaaaaaaa-cccc-4ccc-8ccc-aaaaaaaaaaaa"
        self.record(primary_stop, self.wt)
        roster.record(self.root, self.label, isolated, decoy, str(self.wt),
                      "DECOY_REGISTRY_STOP", "end", str(self.handoff))
        (self.home / ".claude.json").write_text(json.dumps(
            {"oauthAccount": {"emailAddress": "PERSONAL@example.com"}}))
        registry = self.home / "ai-quotas.json"
        registry.write_text(json.dumps({
            "schema_version": "1.0",
            "accounts": [
                {"provider": "claude", "label": self.label, "nickname": "Personal",
                 "profile_dir": str(isolated)},
                {"provider": "claude", "label": "work@example.com", "nickname": "Work",
                 "profile_dir": str(self.work)},
            ],
        }))
        other_handoff = self.root.parent / "other.md"
        other_handoff.write_text("Other account handoff\n")
        state = {
            "schema_version": 2,
            "repos": {"org/repo": {"prs": {"9": {
                "handoff_reason": "usage_limit_park",
                "usage_limit_park": {"quota_resume": {
                    "checkpoint": "usage-limit-park", "session_id": other, "cwd": str(self.wt),
                    "summary": "OTHER_ACCOUNT_STOP", "handoff": str(other_handoff),
                    "source_profile": str(self.work),
                }},
            }}}},
        }
        (self.home / ".claude" / "session-state.json").write_text(json.dumps(state))
        script = MODULE.parents[1] / "quota-resume-roster.sh"

        def run(source, config_dir=None):
            env = os.environ.copy()
            env["HOME"] = str(self.home)
            env["AI_QUOTAS_CONFIG"] = str(registry)
            env.pop("CLAUDE_CONFIG_DIR", None)
            if config_dir is not None:
                env["CLAUDE_CONFIG_DIR"] = config_dir
            return subprocess.run([str(script), "threads", "--source", source],
                                  env=env, capture_output=True, text=True)

        primary = run(self.label)
        self.assertEqual(primary.returncode, 0, primary.stderr)
        self.assertIn(primary_stop[:8], primary.stdout)
        self.assertNotIn(decoy[:8], primary.stdout)
        self.assertNotIn("OTHER_ACCOUNT_STOP", primary.stdout)
        self.assertNotIn("DECOY_REGISTRY_STOP", primary.stdout)
        self.assertNotIn("full price", primary.stdout)
        self.assertNotIn("\n", primary.stdout.strip())
        configured = run(self.label, str(unrelated))
        self.assertEqual(configured.returncode, 0, configured.stderr)
        self.assertIn(primary_stop[:8], configured.stdout)
        self.assertNotIn(decoy[:8], configured.stdout)
        self.assertNotIn("OTHER_ACCOUNT_STOP", configured.stdout)
        work = run("work@example.com", str(unrelated))
        self.assertEqual(work.returncode, 0, work.stderr)
        self.assertIn(other[:8], work.stdout)
        self.assertNotIn(primary_stop[:8], work.stdout)
        missing = run("nobody@example.com")
        self.assertEqual(missing.returncode, 5)
        self.assertNotIn(str(self.home), missing.stderr)
        (self.home / ".claude" / "session-state.json").unlink()
        unknown = run(self.label)
        self.assertEqual(unknown.returncode, 0, unknown.stderr)
        self.assertIn(primary_stop[:8], unknown.stdout)
        self.assertIn("roster is incomplete", unknown.stdout)
        self.assertIn("park lookup is unavailable", unknown.stdout)
        self.assertNotIn("stopped-thread roster is unknown", unknown.stdout)
        for path in self.root.glob("*.json"):
            path.unlink()
        (self.root / "not-a-session.json").write_text("{not json\n")
        (self.home / ".claude" / "session-state.json").write_text(
            json.dumps({"schema_version": 2, "repos": {}}))
        empty_bad = run(self.label)
        self.assertEqual(empty_bad.returncode, 0, empty_bad.stderr)
        self.assertIn("stopped-thread roster is unknown", empty_bad.stdout)
        self.assertIn("checkpoint records are unreadable", empty_bad.stdout)
        self.assertNotIn("No stopped threads are recorded", empty_bad.stdout)
