#!/usr/bin/env python3
"""Tests for .claude/hooks/lib/hook_scope.py and the guards' --project-scope flag (issue #2804)."""

import importlib.util
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
HOOKS = REPO_ROOT / ".claude" / "hooks"

spec = importlib.util.spec_from_file_location("hook_scope", HOOKS / "lib" / "hook_scope.py")
hook_scope = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(hook_scope)


def settings_with(commands, matcher="Write|Edit|MultiEdit|NotebookEdit|Bash", **extra):
    data = {
        "hooks": {
            "PreToolUse": [
                {"matcher": matcher,
                 "hooks": [{"type": "command", "command": c, "timeout": 5}]}
                for c in commands
            ]
        }
    }
    data.update(extra)
    return data


class HookScopeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.cfg = pathlib.Path(self.tmp.name)
        self.settings = self.cfg / "settings.json"

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, data):
        self.settings.write_text(json.dumps(data), encoding="utf-8")

    def check(self, name="env-guard.py"):
        return hook_scope.user_scope_runs_guard(name, str(self.settings))

    def test_missing_settings_runs_guard(self):
        self.assertFalse(self.check())

    def test_unparseable_settings_runs_guard(self):
        self.settings.write_text("{not json", encoding="utf-8")
        self.assertFalse(self.check())

    def test_user_registration_of_existing_guard_defers(self):
        self.write(settings_with([str(HOOKS / "env-guard.py")]))
        self.assertTrue(self.check())

    def test_quoted_interpreter_form_defers(self):
        self.write(settings_with([f'python3 "{HOOKS / "config-protection.py"}"']))
        self.assertTrue(self.check("config-protection.py"))

    def test_registration_of_missing_path_runs_guard(self):
        self.write(settings_with(["/nowhere/claude-code-config/.claude/hooks/env-guard.py"]))
        self.assertFalse(self.check())

    def test_other_guard_does_not_count(self):
        self.write(settings_with([str(HOOKS / "config-protection.py")]))
        self.assertFalse(self.check("env-guard.py"))

    def test_project_scope_commands_never_count(self):
        self.write(settings_with([
            '"$CLAUDE_PROJECT_DIR"/.claude/hooks/env-guard.py --project-scope',
            f"{HOOKS / 'env-guard.py'} --project-scope",
        ]))
        self.assertFalse(self.check())

    def test_narrower_user_matcher_runs_guard(self):
        self.write(settings_with([str(HOOKS / "env-guard.py")], matcher="Bash"))
        self.assertFalse(self.check())

    def test_wildcard_user_matcher_defers(self):
        self.write(settings_with([str(HOOKS / "env-guard.py")], matcher="*"))
        self.assertTrue(self.check())

    def test_disable_all_hooks_runs_guard(self):
        self.write(settings_with([str(HOOKS / "env-guard.py")], disableAllHooks=True))
        self.assertFalse(self.check())

    def test_defer_needs_project_scope_flag(self):
        self.write(settings_with([str(HOOKS / "env-guard.py")]))
        old = os.environ.get("CLAUDE_CONFIG_DIR")
        os.environ["CLAUDE_CONFIG_DIR"] = str(self.cfg)
        try:
            self.assertFalse(hook_scope.should_defer_to_user_scope([], "env-guard.py"))
            self.assertTrue(hook_scope.should_defer_to_user_scope(["--project-scope"], "env-guard.py"))
        finally:
            if old is None:
                os.environ.pop("CLAUDE_CONFIG_DIR", None)
            else:
                os.environ["CLAUDE_CONFIG_DIR"] = old


class GuardProjectScopeTests(unittest.TestCase):
    """Run each guard as a hook would, with and without a user-scope copy."""

    PAYLOADS = {
        "env-guard.py": {"tool_name": "Write", "tool_input": {"file_path": "/tmp/x/.env", "content": "A=1"}},
        "config-protection.py": {"tool_name": "Edit", "tool_input": {"file_path": str(REPO_ROOT / ".github/scripts/rule-lint.sh")}},
    }

    def run_guard(self, name, args, cfg_dir):
        env = dict(os.environ, CLAUDE_CONFIG_DIR=cfg_dir)
        return subprocess.run(
            [sys.executable, str(HOOKS / name), *args],
            input=json.dumps(self.PAYLOADS[name]), text=True,
            capture_output=True, env=env, check=False,
        ).returncode

    def test_each_guard_runs_exactly_once(self):
        for name in self.PAYLOADS:
            with self.subTest(guard=name), tempfile.TemporaryDirectory() as cfg:
                # Fresh clone or cloud session: no user copy, project copy blocks.
                self.assertEqual(self.run_guard(name, ["--project-scope"], cfg), 2)
                # Installer ran: user copy blocks, project copy steps aside.
                pathlib.Path(cfg, "settings.json").write_text(
                    json.dumps(settings_with([str(HOOKS / name)])), encoding="utf-8")
                self.assertEqual(self.run_guard(name, [], cfg), 2)
                self.assertEqual(self.run_guard(name, ["--project-scope"], cfg), 0)


if __name__ == "__main__":
    unittest.main()
