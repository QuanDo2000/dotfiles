#!/usr/bin/env python3
"""Offline CLI and hook fixtures; never run a project suite or mint real receipts."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parents[2] / 'config/arch-server'
NO_RECEIPT = 'No current passing working-tree receipt'


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='agent-ci-')
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.root = self.home / 'dotfiles'
        self.root.mkdir()
        self.bin = self.home / '.local/bin'
        self.bin.mkdir(parents=True)
        self.receipts = self.home / '.local/state/agent-gate'
        self.receipts.mkdir(parents=True)
        self.env = {'HOME': str(self.home), 'PATH': os.defpath, 'LANG': 'C.UTF-8',
                    'GIT_CONFIG_NOSYSTEM': '1', 'GIT_CONFIG_GLOBAL': '/dev/null'}
        subprocess.run(['/usr/bin/git', 'init', '-q'], cwd=self.root, env=self.env,
                       timeout=10, check=True)
        self.gate = Path(shutil.copy2(TOOLS / 'agent-gate', self.bin))
        self.review = Path(shutil.copy2(TOOLS / 'agent-review', self.bin))
        self.gate.chmod(0o700)
        self.runner = self.root / 'scripts/check.sh'
        self.runner.parent.mkdir()
        self.runner.write_text('#!/bin/sh\nexit 99\n')
        self.row = self.matching_row(self.root)

    def matching_row(self, root, project='dotfiles', *, criteria=False):
        # The fixture's entire working inventory is explicit, with no index entries.
        digest = hashlib.sha256()
        names = (('REVIEW.md',) if criteria else ()) + ('scripts/check.sh',)
        if project == 'trading':
            names = sorted(names + tuple(str(p.relative_to(root)) for p in root.rglob('*.py')))
        for name in names:
            path = root / name
            digest.update(f'{name}\0{path.stat().st_mode}\0'.encode())
            digest.update(hashlib.sha256(path.read_bytes()).digest())
        return dict(project=project, scope='working', mode='quick', accepted=True,
                    exit=0, drift=False, sha256=digest.hexdigest(),
                    gate=hashlib.sha256(self.gate.read_bytes()).hexdigest(), time_ns=time.time_ns())

    def receipt(self, name='100.json', **fields):
        (self.receipts / name).write_text(json.dumps(self.row | fields))

    def run_tool(self, tool, *args):
        return subprocess.run([sys.executable, '-I', str(tool), *args], cwd=self.root,
                              env=self.env, capture_output=True, text=True, timeout=10)

    def evidence(self, project='dotfiles', mode='--quick', *extra):
        return self.run_tool(self.gate, project, mode, '--evidence', *extra)

    def expect_rejected(self, result, reason=NO_RECEIPT, code=1):
        self.assertEqual(result.returncode, code, result)
        self.assertEqual(result.stdout, '', result)
        self.assertIn(reason, result.stderr)

    def expect_current(self, result, project='dotfiles', mode='quick'):
        self.assertEqual(result.returncode, 0, result)
        self.assertEqual(result.stderr, '', result)
        self.assertEqual(result.stdout, f'CURRENT {project} {mode} {self.row["sha256"]}\n')

    def test_project_feedback(self):
        store=self.home/'.local/state/agent-flow'
        store.mkdir(mode=0o700)
        def fixture(key,project,rows):
            folder=store/key
            folder.mkdir()
            (folder/'task.json').write_text(json.dumps(dict(project=project,state='editing',goal='private-goal')))
            (folder/'events.jsonl').write_text(''.join(json.dumps(r)+'\n' for r in rows))
        key='a'*24
        fixture(key,'q0',[dict(event='failed'),dict(event='verified'),dict(event='rejected',findings=2),
                          dict(event='baseline_drift'),dict(event='verified'),dict(event='verified'),dict(event='accepted')])
        fixture('b'*24,'trading',[dict(event='verified'),dict(event='accepted',findings=0)])
        fixture('c'*24,'dotfiles',[None,dict(event='verified')])
        fixture('d'*24,'dotfiles',[dict(event='failed')])
        (store/('d'*24)/'task.json').unlink()
        flow=TOOLS/'agent-flow'
        self.assertNotEqual(self.run_tool(flow,'intervention',key,'--reason','private-goal').returncode,0)
        self.assertEqual(self.run_tool(flow,'intervention',key,'--reason','correction').returncode,0)
        result=self.run_tool(flow,'metrics')
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertNotIn('private-goal',result.stdout)
        report=json.loads(result.stdout)
        self.assertEqual(report['unreadable_tasks'],2)
        self.assertEqual(report['workflow_events']['verified'],5)
        self.assertEqual(report['workflow_events']['failed'],2)
        self.assertNotIn('dotfiles',report['feedback_by_project'])
        self.assertEqual(report['feedback_by_project']['trading']['reviews_missing_count'],0)
        self.assertEqual(report['feedback_by_project']['q0'],dict(tasks=1,checks=4,failed=1,retries=2,
            rechecks=1,rejected=1,findings=2,reviews_missing_count=1,interventions_logged={'correction':1},baseline_drift=1))

    def test_receipt_identity_and_real_input_drift(self):
        self.expect_rejected(self.evidence())
        self.receipt()
        self.expect_current(self.evidence())
        self.runner.write_text('changed\n')
        self.expect_rejected(self.evidence())
        self.runner.write_text('#!/bin/sh\nexit 99\n')
        self.expect_current(self.evidence())
        untracked = self.root / 'new-source.py'
        untracked.touch()
        self.expect_rejected(self.evidence())
        untracked.unlink()
        self.expect_current(self.evidence())
        self.gate.write_bytes(self.gate.read_bytes() + b'\n# changed gate\n')
        self.expect_rejected(self.evidence())

    def test_newer_invalid_receipt_shadows_older_pass(self):
        self.receipt()
        cases = {'failed': {'accepted': False}, 'nonzero': {'exit': 2},
                 'drift': {'drift': True}, 'wrong snapshot': {'sha256': '0' * 64},
                 'wrong executable': {'gate': '0' * 64},
                 'expired': {'time_ns': time.time_ns() - 7200 * 10**9},
                 'future': {'time_ns': time.time_ns() + 7200 * 10**9}}
        for label, fields in cases.items():
            with self.subTest(label=label):
                self.receipt('200.json', **fields)
                self.expect_rejected(self.evidence())

    def test_scope_project_and_option_isolation(self):
        self.receipt(scope='index')
        self.receipt('200.json', project='q0')
        self.expect_rejected(self.evidence())
        self.receipt('050.json')
        self.expect_current(self.evidence())
        self.expect_rejected(self.evidence('dotfiles', '--quick', '--staged'),
                             'Use --evidence with working --quick or --full', code=2)

    def test_invalid_receipt_files(self):
        self.receipt()
        newer = self.receipts / '200.json'
        newer.symlink_to('100.json')
        self.expect_rejected(self.evidence(), 'Invalid receipt')
        newer.unlink()
        newer.write_text(' ' * 4097)
        self.expect_rejected(self.evidence(), 'Invalid receipt')

    def test_full_requires_full_but_quick_accepts_full(self):
        trading = self.home / 'Documents/ai-trading'
        (trading / 'scripts').mkdir(parents=True)
        shutil.copy2(self.runner, trading / 'scripts')
        selected = json.loads(self.run_tool(self.gate, 'trading', '--inputs').stdout)
        self.assertIn('papertrade.py', selected)
        for name in selected:
            if name.endswith('.py'):
                (trading / name).parent.mkdir(parents=True, exist_ok=True)
                (trading / name).touch()
        self.row = self.matching_row(trading, 'trading')
        (trading / 'watch/private-helper.py').touch()
        self.assertEqual(json.loads(self.run_tool(self.gate, 'trading', '--inputs').stdout), selected)
        self.receipt()
        self.expect_rejected(self.evidence('trading', '--full'))
        self.receipt(mode='full')
        self.expect_current(self.evidence('trading', '--full'), 'trading', 'full')
        self.expect_current(self.evidence('trading'), 'trading', 'full')
        (trading / 'papertrade.py').write_text('changed\n')
        self.expect_rejected(self.evidence('trading', '--full'))

    def test_review_rechecks_evidence_and_never_approves(self):
        def review(*args):
            return self.run_tool(self.review, 'dotfiles', *args)

        self.expect_rejected(review(), 'Review blocked: run agent-gate')
        self.receipt()
        self.expect_rejected(review(), 'Review blocked: missing REVIEW.md')
        (self.root / 'REVIEW.md').write_text('Fixture criteria\n')
        self.row = self.matching_row(self.root, criteria=True)
        self.receipt()
        digest = self.row['sha256']
        result = review('--expect', digest)
        self.assertEqual(result.returncode, 0, result)
        data = json.loads(result.stdout)
        self.assertEqual(data['state'], 'independent review required')
        self.assertEqual(data['scope'], 'working inputs, not staged changes')
        self.assertEqual(data['recheck'], f'agent-review dotfiles --expect {digest}')
        self.expect_rejected(review('--expect', '0' * 64), 'Review blocked: input identity changed')
        self.runner.write_text('changed\n')
        self.expect_rejected(review('--expect', digest), 'Review blocked: run agent-gate')

    def test_hermes_hook_uses_current_evidence(self):
        source = shutil.copyfile(TOOLS / 'quanarch-verify/__init__.py', self.home / 'verify_fixture.py')
        spec = importlib.util.spec_from_file_location('verify_fixture', source)
        assert spec is not None and spec.loader is not None
        plugin = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(plugin)
        hooks = {}

        class Context:
            register_hook = staticmethod(hooks.__setitem__)

        plugin.register(Context())
        hook = hooks['pre_verify']
        with patch.dict(os.environ, self.env, clear=True):
            self.assertIsNone(hook([str(self.root / 'README.md')]))
            for attempt in range(3):
                result = hook([str(self.runner)], attempt=attempt)
                self.assertEqual(result['action'], 'continue')
                self.assertIn('dotfiles --quick', result['message'])
                self.assertEqual('Final verification reminder' in result['message'], attempt == 2)
            self.assertIsNone(hook([str(self.runner)], attempt=3))
            self.receipt()
            self.assertIsNone(hook([str(self.runner)]))
            self.receipt('200.json', accepted=False)
            self.assertEqual(hook([str(self.runner)])['action'], 'continue')


if __name__ == '__main__':
    unittest.main(verbosity=2)
