// Pi 1.10: request evidence only after successful built-in file edits.
import { execFile } from 'node:child_process';
import { homedir } from 'node:os';
import { join, resolve, sep } from 'node:path';
import { promisify } from 'node:util';

const run = promisify(execFile);
export default function verify(pi) {
  const home = homedir();
  const gate = join(home, '.local/bin/agent-gate');
  const projects = [
    ['dotfiles', join(home, 'dotfiles'), '--quick'],
    ['q0', join(home, 'Documents/systems-language'), '--quick'],
    ['trading', join(home, 'Documents/ai-trading'), '--full'],
  ];
  const edited = new Set();
  let count = 0;
  function reset() { edited.clear(); count = 0; }
  pi.on('session_start', reset);
  pi.on('agent_settled', reset);
  pi.on('tool_result', (event, ctx) => {
    if (event.isError || !['write', 'edit'].includes(event.toolName)) return;
    const source = pi.getAllTools().find(tool => tool.name === event.toolName)?.sourceInfo;
    if (source?.source !== 'builtin' || source.path !== `builtin:${event.toolName}`) return;
    const raw = event.input?.path;
    if (typeof raw !== 'string' || !raw) return;
    const file = raw.replace(/^@/, '').replace(/[\u00A0\u2000-\u200A\u202F\u205F\u3000]/g, ' ');
    if (!file || file === '~') return;
    const path = resolve(ctx.cwd, file.startsWith('~/') ? join(home, file.slice(2)) : file);
    for (const [name, root] of projects) {
      if (!path.startsWith(root + sep)) continue;
      const rel = path.slice(root.length + 1);
      if (rel.split(sep).some(s => ['.git', '.jj', '.worktrees', '.venv', '__pycache__', 'state'].includes(s))) continue;
      if (/\.(md|rst|txt)$/i.test(rel)) continue;
      if (name === 'trading' && !rel.endsWith('.py') && rel !== 'scripts/check.sh') continue;
      edited.add(name);
    }
  });
  pi.on('agent_before_settle', async (event, ctx) => {
    if (event.outcome !== 'completed' || event.continue || count >= 3 || !edited.size) return;
    const checks = await Promise.all(projects.filter(([name]) => edited.has(name)).map(async ([name, , mode]) => {
      try {
        await run(gate, [name, mode, '--evidence'], {timeout: 4000, maxBuffer: 4096, env: {HOME: home, PATH: '/usr/bin'}});
        return null;
      } catch { return `~/.local/bin/agent-gate ${name} ${mode}`; }
    }));
    const missing = checks.filter(Boolean);
    if (!missing.length || ctx.signal?.aborted) return;
    count++;
    const content = `Verification ${count}/3: no current working-tree evidence. ${missing.join('; ')}. Only run authorized checks. Diagnose failures; if blocked report unverified scope rather than bypassing isolation. Never treat this check as independent review or authorization to deploy.`;
    return {entries: [...event.entries, {type: 'custom_message', customType: 'quanarch-verify', content, display: false}], continue: true};
  });
}
