"""Bounded verification reminders for local primary checkouts only."""
import os
from pathlib import Path
import subprocess


def pre_verify(changed_paths=(), attempt=0, **_):
    if attempt >= 3:
        return None
    home = Path.home()
    roots = {home / 'dotfiles': 'dotfiles', home / 'Documents/systems-language': 'q0',
             home / 'Documents/ai-trading': 'trading'}
    wanted = set()
    for entry in changed_paths or ():
        if not isinstance(entry, str) or not entry:
            continue
        path = Path(os.path.abspath(os.path.expanduser(entry)))
        for root, project in roots.items():
            if not path.is_relative_to(root):
                continue
            rel = path.relative_to(root)
            if any(part in {'.git', '.jj', '.worktrees', '.venv', '__pycache__', 'state'} for part in rel.parts):
                continue
            if project == 'trading' and path.suffix != '.py' and str(rel) != 'scripts/check.sh':
                continue
            if path.suffix.lower() not in {'.md', '.rst', '.txt'}:
                wanted.add(project)
    missing = []
    for project in sorted(wanted):
        mode = '--full' if project == 'trading' else '--quick'
        command = [str(home / '.local/bin/agent-gate'), project, mode]
        try:
            result = subprocess.run(command + ['--evidence'], stdin=subprocess.DEVNULL,
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=4)
            if result.returncode == 0:
                continue
        except (OSError, subprocess.TimeoutExpired):
            pass
        missing.append(' '.join(command))
    if not missing:
        return None
    message = ('No current verification for edited sources. ' + '; '.join(missing) +
               '. Run only within authorization. If already failing, diagnose before retrying. '
               'If blocked, report unverified scope and reason; do not bypass isolation or change tests to pass.')
    if attempt == 2:
        message = 'Final verification reminder. Report any remaining blocker without further blind retries. ' + message
    return {'action': 'continue', 'message': message}


def register(ctx):
    ctx.register_hook('pre_verify', pre_verify)
