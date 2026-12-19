// Fixture the Pi API without loading providers, installing Pi, or running a project suite.
import assert from 'node:assert/strict';
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const home = mkdtempSync(join(tmpdir(), 'agent-ci-pi-'));
const previousHome = process.env.HOME;
try {
  process.env.HOME = home;
  const extension = join(home, 'verify.mjs');
  copyFileSync(new URL('../../config/arch-server/pi-verify.js', import.meta.url), extension);
  const { default: register } = await import(pathToFileURL(extension).href);
  const hooks = new Map();
  let source = 'sdk';
  const tools = ['write', 'edit'];
  register({
    on: (event, handler) => hooks.set(event, handler),
    getAllTools: () => tools.map(name => ({ name, sourceInfo: { source, path: `${source}:${name}` } })),
  });
  assert.deepEqual([...hooks.keys()].sort(), ['agent_before_settle', 'agent_settled', 'session_start', 'tool_result']);

  const ctx = { cwd: join(home, 'dotfiles') };
  const edit = (path, isError = false, toolName = 'edit') => hooks.get('tool_result')({
    toolName, isError, input: { path },
  }, ctx);
  const prior = { type: 'prior' };
  const settle = (event = {}) => hooks.get('agent_before_settle')({
    outcome: 'completed', entries: [prior], ...event,
  }, ctx);
  edit('flake.nix'); // SDK edit, not the built-in tool.
  source = 'builtin';
  edit('flake.nix', true);
  edit('README.md');
  edit('../dotfiles-other/flake.nix');
  assert.equal(await settle(), undefined);

  const bin = join(home, '.local/bin');
  mkdirSync(bin, { recursive: true });
  writeFileSync(join(bin, 'agent-gate'), '#!/bin/sh\n[ "$*" = "trading --full --evidence" ]\n', { mode: 0o700 });
  edit('~/Documents/ai-trading/strategy.py');
  assert.equal(await settle(), undefined, 'matching trading evidence should suppress a reminder');

  edit('@~/dotfiles/flake.nix', false, 'write');
  assert.equal(await settle({ outcome: 'aborted' }), undefined);
  assert.equal(await settle({ continue: true }), undefined);
  for (let attempt = 1; attempt <= 3; attempt++) {
    const action = await settle();
    assert.equal(action.continue, true);
    assert.equal(action.entries[0], prior);
    assert.match(action.entries[1].content, new RegExp(`${attempt}/3`));
    assert.match(action.entries[1].content, /dotfiles --quick/);
    assert.doesNotMatch(action.entries[1].content, /trading/);
  }
  assert.equal(await settle(), undefined);
  hooks.get('agent_settled')();
  assert.equal(await settle(), undefined);
  edit('flake.nix');
  assert.match((await settle()).entries[1].content, /1\/3/);
  console.log('PASS Pi fixture: registration, built-in scope, evidence routing, continuation and reset');
} finally {
  if (previousHome === undefined) delete process.env.HOME;
  else process.env.HOME = previousHome;
  rmSync(home, { recursive: true, force: true });
}
