"""Publish the repository's reporting skills without editing personal Codex settings."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SKILLS = ("markdown-audit", "pr-status", "receiving-code-review", "standup", "tldr")
PROFILE = "config-report.config.toml"
PROJECT_PROFILE = "config-report-project.config.toml"
WORK_SUMMARY_POINTER = 'Follow the **Work summaries** rule in the project guidance.'


def read_sources(personal):
    # Ignore untracked artifacts, including Python caches and local configuration.
    prefix = ".codex/skill-src/"
    listed = subprocess.check_output(
        ["git", "ls-files", "-z", "--", prefix], cwd=ROOT
    ).decode().split("\0")
    files = {}
    for name in filter(None, listed):
        relative = Path(name[len(prefix):])
        if relative.parts[0] not in SKILLS:
            continue
        source = (ROOT / name).resolve(strict=True)
        source.relative_to(ROOT)
        if not source.is_file():
            raise ValueError("expected a package file at " + name)
        files["skills/" + relative.as_posix()] = (source.read_bytes(), bool(source.stat().st_mode & 0o111))
    for skill in SKILLS:
        if "skills/" + skill + "/SKILL.md" not in files:
            raise ValueError("missing tracked SKILL.md for " + skill)
    # A personal skill may run outside this checkout. Embed the rule at publish
    # time so the chat-only recap never has to open a policy file or use a tool.
    guidance = (ROOT / "CLAUDE.md").read_text(encoding="utf-8")
    paragraphs = [part.strip() for part in guidance.split("\n\n")
                  if part.strip().startswith("**Work summaries.**")]
    if len(paragraphs) != 1:
        raise ValueError("expected one Work summaries rule in CLAUDE.md")
    for skill in ("standup", "tldr"):
        path = "skills/" + skill + "/SKILL.md"
        content, executable = files[path]
        pointer = WORK_SUMMARY_POINTER.encode()
        if content.count(pointer) != 1:
            raise ValueError("expected one Work summaries pointer in " + path)
        files[path] = (content.replace(pointer, paragraphs[0].encode()), executable)

    profile = (ROOT / ".codex/profiles" / PROFILE).read_bytes()
    files[PROFILE] = (profile, False)
    # Opt in to the project copy even when personal skills are also installed.
    project = profile.decode()
    for skill in SKILLS:
        path = personal / skill / "SKILL.md"
        project += "\n[[skills.config]]\npath = " + json.dumps(str(path), ensure_ascii=False) + "\nenabled = false\n"
    files[PROJECT_PROFILE] = (project.encode(), False)
    return files


def fingerprint(files):
    digest = hashlib.sha256()
    for name, (content, executable) in sorted(files.items()):
        digest.update(json.dumps([name, executable, len(content)]).encode() + b"\0" + content)
    return digest.hexdigest()


def check_release(directory, revision):
    files = {}
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError("expected managed release directory at " + str(directory))
    for path in directory.rglob("*"):
        if path.is_symlink():
            raise ValueError("changed release link at " + str(path))
        if path.is_file():
            files[path.relative_to(directory).as_posix()] = (path.read_bytes(), bool(path.stat().st_mode & 0o111))
    if fingerprint(files) != revision:
        raise ValueError("release was edited; inspect and preserve changes at " + str(directory))


def save_manifest(path, data):
    temporary = path.with_suffix(".new")
    temporary.write_text(json.dumps(data, indent=2) + "\n")
    temporary.replace(path)


def run(mode):
    personal = (Path.home() / ".agents/skills").absolute()
    config = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").absolute()
    state = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share").absolute() / "claude-code-config/codex-pilot"
    manifest = state / "manifest.json"
    current = state / "current"
    links = {str(personal / n): str(current / "skills" / n) for n in SKILLS}
    links.update({str(config / n): str(current / n) for n in (PROFILE, PROJECT_PROFILE)})

    def transaction():
        old = json.loads(manifest.read_text()) if manifest.exists() else None
        if old and old["links"] != links:
            raise ValueError("personal paths differ from the manifest at " + str(manifest))
        if mode == "uninstall" and not old:
            print("No managed installation.")
            return
        for dest, target in links.items():
            path = Path(dest)
            if os.path.lexists(path) and not (old and path.is_symlink() and os.readlink(path) == target):
                raise ValueError("personal path is already owned by someone else: " + dest)
        if os.path.lexists(current):
            allowed = [str(Path("releases") / r) for r in old["revisions"]] if old else []
            if not current.is_symlink() or os.readlink(current) not in allowed:
                raise ValueError("managed pointer was replaced: " + str(current))
            check_release(current.resolve(strict=True), Path(os.readlink(current)).name)
        if mode == "uninstall":
            for dest in links:
                if os.path.lexists(dest):
                    Path(dest).unlink()
            if current.is_symlink():
                current.unlink()
            manifest.unlink()
            print("Removed managed links. Release snapshots remain at", state / "releases")
            return

        files = read_sources(personal)
        revision = fingerprint(files)
        release = state / "releases" / revision
        if os.path.lexists(release):
            check_release(release, revision)
        unchanged = (old and old["revisions"] == [revision] and current.is_symlink()
                     and all(Path(dest).is_symlink() for dest in links))
        if unchanged:
            print("Already installed. Zero changes.")
            return
        if mode == "plan":
            print("Would publish snapshot", revision[:12])
            for dest in links:
                print(dest)
            return
        release.parent.mkdir(parents=True, exist_ok=True)
        if not release.exists():
            with tempfile.TemporaryDirectory(dir=release.parent) as temp:
                stage = Path(temp) / "package"
                for name, (content, executable) in files.items():
                    path = stage / name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(content)
                    path.chmod(0o755 if executable else 0o644)
                stage.rename(release)
        source = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        record = {"source_commit": source, "revisions": [revision], "links": links}
        # Record intended ownership first. A retry can finish either side of the pointer swap.
        previous = list(dict.fromkeys((old["revisions"] if old else []) + [revision]))
        save_manifest(manifest, dict(record, revisions=previous))
        for dest, target in links.items():
            path = Path(dest)
            path.parent.mkdir(parents=True, exist_ok=True)
            if not path.is_symlink():
                path.symlink_to(target)
        with tempfile.TemporaryDirectory(dir=state) as temp:
            switch = Path(temp) / "current"
            switch.symlink_to(Path("releases") / revision)
            switch.replace(current)
        save_manifest(manifest, record)
        print("Installed snapshot", revision[:12])

    if mode == "plan" or (mode == "uninstall" and not state.exists()):
        transaction()
        return
    state.mkdir(parents=True, exist_ok=True)
    with (state / "publish.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        transaction()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    for action in ("plan", "apply", "uninstall"):
        group.add_argument("--" + action, action="store_const", const=action, dest="mode")
    try:
        run(parser.parse_args().mode or "plan")
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
