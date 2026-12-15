"""Scope check for guard hooks registered at more than one settings scope.

Issue #2804: the repo's own `.claude/settings.json` registers env-guard.py and
config-protection.py so the guards travel with the repo into cloud sessions
and fresh clones. A laptop that ran `setup.sh` also registers them in
`~/.claude/settings.json`, pointing at the root repo. The two commands differ
(absolute path vs `$CLAUDE_PROJECT_DIR`), so Claude Code would run both.

The project registration passes `--project-scope`. With that flag a guard
calls `user_scope_runs_guard()` and exits early when the user scope already
runs a copy of the same guard. Everything here fails toward running the guard:
an unreadable settings file, an odd command shape, or a registered path that no
longer exists all return False, so the project copy runs. Running twice is
harmless; running zero times is not.

Must stay importable on Python 3.9 (macOS system python3).
"""

from __future__ import annotations

import json
import os
import shlex

PROJECT_SCOPE_FLAG = '--project-scope'

# A user registration only replaces the project one when its matcher covers
# every tool the project registration guards.
GUARDED_TOOLS = frozenset({'Write', 'Edit', 'MultiEdit', 'NotebookEdit', 'Bash'})


def _matcher_covers(matcher) -> bool:
    if matcher in (None, '', '*'):
        return True
    if not isinstance(matcher, str):
        return False
    return GUARDED_TOOLS.issubset({part.strip() for part in matcher.split('|')})


def user_settings_path() -> str:
    base = os.environ.get('CLAUDE_CONFIG_DIR') or os.path.join(
        os.path.expanduser('~'), '.claude'
    )
    return os.path.join(base, 'settings.json')


def _commands(settings: dict) -> list[str]:
    out: list[str] = []
    hooks = settings.get('hooks')
    if not isinstance(hooks, dict):
        return out
    groups = hooks.get('PreToolUse')
    if not isinstance(groups, list):
        return out
    for group in groups:
        if not isinstance(group, dict) or not _matcher_covers(group.get('matcher')):
            continue
        for handler in group.get('hooks') or []:
            if isinstance(handler, dict) and isinstance(handler.get('command'), str):
                out.append(handler['command'])
    return out


def _guard_path_in(command: str, script_name: str) -> str | None:
    """Return the guard path a user-scope command runs, or None."""
    if PROJECT_SCOPE_FLAG in command or 'CLAUDE_PROJECT_DIR' in command:
        return None
    try:
        tokens = shlex.split(command, posix=True)
    except ValueError:
        tokens = command.split()
    suffix = '/.claude/hooks/' + script_name
    for tok in tokens:
        if tok.endswith(suffix):
            return os.path.expanduser(tok)
    return None


def user_scope_runs_guard(script_name: str, settings_path: str | None = None) -> bool:
    """True only when user settings register an existing copy of script_name
    under a matcher that covers every guarded tool."""
    path = settings_path or user_settings_path()
    try:
        with open(path, encoding='utf-8') as fh:
            settings = json.load(fh)
    except Exception:
        return False
    if not isinstance(settings, dict) or settings.get('disableAllHooks') is True:
        return False
    for command in _commands(settings):
        guard = _guard_path_in(command, script_name)
        if guard and os.path.isfile(guard):
            return True
    return False


def should_defer_to_user_scope(argv: list[str], script_name: str) -> bool:
    """A project-scope invocation defers when user scope already runs the guard."""
    return PROJECT_SCOPE_FLAG in argv and user_scope_runs_guard(script_name)
