import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SKILLS = ("markdown-audit", "pr-status", "receiving-code-review", "standup", "tldr")


class PublisherTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.base = Path(scratch.name).resolve()
        self.home = self.base / "home"
        self.config = self.home / ".codex"
        self.config.mkdir(parents=True)
        self.personal = self.home / ".agents/skills"
        self.state = self.home / ".local/share/claude-code-config/codex-pilot"
        self.env = dict(os.environ, HOME=str(self.home), CODEX_HOME=str(self.config),
                        XDG_DATA_HOME=str(self.home / ".local/share"), PYTHONDONTWRITEBYTECODE="1")
        self.cmd = [str(ROOT / "setup-codex.sh")]

    def publish(self, flag, success=True):
        result = subprocess.run(self.cmd + [flag], env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def test_preview_install_and_uninstall(self):
        owner = self.config / "config.toml"
        owner.write_text("# personal settings\n")
        self.publish("--plan")
        self.assertFalse(self.state.exists())
        self.assertFalse(self.personal.exists())
        self.publish("--apply")
        self.assertIn("Zero changes", self.publish("--apply"))
        for name in SKILLS:
            installed = (self.personal / name / "SKILL.md").read_text()
            source = (ROOT / ".codex/skill-src" / name / "SKILL.md").read_text()
            if name in ("standup", "tldr"):
                heading = "**Work summaries.**"
                rule = heading + (ROOT / "CLAUDE.md").read_text().split(heading, 1)[1].splitlines()[0]
                self.assertEqual(installed.count(rule), 1)
                self.assertNotIn("**Action first.**", installed)
                self.assertNotIn("**Evidence survives silence.**", installed)
                source = source.replace("Follow the **Work summaries** rule in the project guidance.", rule)
            self.assertEqual(installed, source)
        analyzer = self.personal / "markdown-audit/scripts/mdaudit.py"
        self.assertTrue(analyzer.is_file())
        self.assertFalse(analyzer.is_symlink())
        self.publish("--uninstall")
        self.publish("--uninstall")
        self.assertEqual(owner.read_text(), "# personal settings\n")
        self.assertEqual(list(self.personal.iterdir()), [])
        self.assertFalse((self.config / "config-report.config.toml").exists())

    def test_collisions_and_owner_edits(self):
        self.personal.mkdir(parents=True)
        occupied = self.personal / "tldr"
        occupied.symlink_to("personal-missing-target")
        self.publish("--apply", success=False)
        self.assertEqual(os.readlink(occupied), "personal-missing-target")
        self.assertFalse((self.personal / "standup").is_symlink())
        occupied.unlink()
        self.publish("--apply")
        doc = occupied / "SKILL.md"
        doc.write_text("my change")
        self.assertIn("release was edited", self.publish("--apply", success=False))
        self.publish("--uninstall", success=False)
        self.assertEqual(doc.read_text(), "my change")
        occupied.unlink()
        occupied.mkdir()
        self.publish("--uninstall", success=False)
        self.assertTrue(occupied.is_dir())

    def test_concurrency_and_partial_install(self):
        procs = [subprocess.Popen(self.cmd + ["--apply"], env=self.env, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True) for _ in range(2)]
        results = [p.communicate(timeout=30) for p in procs]
        self.assertEqual([p.returncode for p in procs], [0, 0], results)
        self.assertEqual(sum("Zero changes" in out for out, _ in results), 1)
        # Equivalent to interruption after recording ownership but before activating links.
        (self.personal / "standup").unlink()
        (self.state / "current").unlink()
        self.publish("--apply")
        self.assertTrue((self.personal / "standup/SKILL.md").is_file())
        self.publish("--uninstall")

    @unittest.skipUnless(shutil.which("codex"), "requires Codex CLI with debug prompt-input")
    def test_cli_discovery(self):
        repo = self.base / "repo"
        repo.mkdir()
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        for name in (".agents", ".codex"):
            shutil.copytree(ROOT / name, repo / name, symlinks=True)
        for link in (repo / ".codex/skill-src/markdown-audit").rglob("*"):
            if link.is_symlink():
                canonical = (ROOT / link.relative_to(repo)).resolve()
                dest = repo / canonical.relative_to(ROOT)
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(canonical, dest)
        subprocess.run(["git", "-C", str(repo), "add", "."], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "user.name=Test", "-c",
                        "user.email=test@example.invalid", "commit", "-qm", "fixture"], check=True)
        linked = self.base / "linked"
        subprocess.run(["git", "-C", str(repo), "worktree", "add", "-q", "--detach", str(linked)], check=True)
        other = self.base / "other"
        subprocess.run(["git", "init", "-q", str(other)], check=True)
        nested = repo / "nested"
        nested.mkdir()
        (nested / "CLAUDE.md").write_text("CLAUDE_ONLY_FIXTURE_7491")
        (repo / "AGENTS.md").write_text("CODEX_RULE_FIXTURE_7491")
        (self.config / "config.toml").write_text('project_doc_fallback_filenames = ["CLAUDE.md"]\n' + "".join(
            "[projects." + json.dumps(str(d)) + ']\ntrust_level = "trusted"\n'
            for d in (repo, linked, other)))
        def names(cwd, *profile):
            result = subprocess.run(["codex", *profile, "debug", "prompt-input", "Hello"],
                                    env=self.env, cwd=cwd, check=True, capture_output=True, text=True, timeout=45)
            if cwd == nested:
                self.assertIn("CODEX_RULE_FIXTURE_7491", result.stdout)
                self.assertNotIn("CLAUDE_ONLY_FIXTURE_7491", result.stdout)
            return {n: result.stdout.count("- " + n + ": ") for n in SKILLS}

        expected = dict.fromkeys(SKILLS, 1)
        for cwd in (repo, nested, linked):
            self.assertEqual(names(cwd), expected)
        self.assertEqual(names(other), dict.fromkeys(SKILLS, 0))
        self.publish("--apply")
        self.assertEqual(names(other, "-p", "config-report"), expected)
        for cwd in (repo, nested, linked):
            self.assertEqual(names(cwd, "-p", "config-report-project"), expected)
        self.publish("--uninstall")
        self.assertEqual(names(other), dict.fromkeys(SKILLS, 0))
