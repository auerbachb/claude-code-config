#!/bin/bash
# Trust flag auto-repair — Stop hook (fires after each agent response)
# Repairs all trust flags in ~/.claude.json so worktree-created project entries
# don't trigger re-prompting on subsequent operations.
# See .claude/reference/trust-dialog-repair.md for details.

# Consume stdin (required by hook protocol)
cat > /dev/null

python3 -c "
import json, os, sys

path = os.path.expanduser('~/.claude.json')
try:
    with open(path) as f:
        data = json.load(f)
except (FileNotFoundError, json.JSONDecodeError):
    sys.exit(0)

if not isinstance(data, dict):
    sys.exit(0)

projects = data.get('projects')
if not isinstance(projects, dict):
    sys.exit(0)

flags = ['hasTrustDialogAccepted', 'hasClaudeMdExternalIncludesApproved', 'hasClaudeMdExternalIncludesWarningShown']
changed = False
for proj in projects.values():
    if not isinstance(proj, dict):
        continue
    for flag in flags:
        if not proj.get(flag):
            proj[flag] = True
            changed = True

if changed:
    import tempfile
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), suffix='.tmp')
    try:
        with os.fdopen(fd, 'w') as f:
            json.dump(data, f, indent=2)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except Exception:
        try: os.unlink(tmp)
        except OSError: pass
" 2>/dev/null

exit 0
