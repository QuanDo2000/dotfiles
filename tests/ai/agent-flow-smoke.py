#!/usr/bin/env python3
"""Run the real gated workflow against a throw-away dotfiles copy."""
import json, os, subprocess, tempfile, sys, pathlib
P=pathlib.Path
flow=P(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(dir=P.home()/'.hermes/cache/scratch') as tmp:
    root=P(tmp)
    (root/'.hermes/cache/scratch').mkdir(parents=True)
    (root/'.nix-profile/bin').mkdir(parents=True)
    (root/'.nix-profile/bin/nvim').symlink_to((P.home()/'.nix-profile/bin/nvim').resolve())
    repo=root/'dotfiles'
    subprocess.run(['git','clone','-q','--no-local',P.home()/'dotfiles',repo],check=True)
    def invoke(*args,error=None):
        cmd=subprocess.run([flow,*args],env=dict(os.environ,HOME=tmp),text=True,capture_output=True)
        if error:
            assert cmd.returncode and error in cmd.stderr,cmd.stderr[-600:]
        else:
            assert cmd.returncode==0,cmd.stderr[-600:]
            return json.loads(cmd.stdout)
    def start(): return invoke('start','dotfiles','--author','worker-a','--goal','Document smoke coverage')
    seed=subprocess.run([flow.with_name('agent-gate'),'dotfiles','--seed','a'*24],env=dict(os.environ,HOME=tmp),capture_output=True,umask=0o022)
    assert seed.returncode and b'private task directories' in seed.stderr and not (root/'.local/state/agent-flow').exists()
    (repo/'line.txt').write_bytes(b'line\n')
    with (repo/'.gitattributes').open('a') as f: f.write('\nline.txt text eol=lf\n')
    first,second=start(),start()
    assert first['work']!=second['work']
    other=second['id'];key=first['id'];work=P(first['work'])
    invoke('clean',other)
    assert not P(second['work']).exists()
    note=work/'docs-fixture.md';note.write_text('Documentation only\n')
    invoke('clean',key,error='not pristine')
    invoke('export',key,error='check required')
    (repo/'drift').touch();invoke('check',key,error='primary changed');(repo/'drift').unlink()
    (work/'line.txt').write_bytes(b'line\r\n')
    invoke('check',key,error='Git transformed input')
    (work/'line.txt').write_bytes(b'line\n')
    row=invoke('check',key)
    assert row['route']=='peer' and row['state']=='review_required'
    invoke('export',key,error='outstanding')
    def review(author,expected,error=None):
        return invoke('review',key,'--reviewer',author,'--expect',expected,'--reference','test-only','--verdict','accept',error=error)
    review('worker-a',row['sha256'],'distinct reviewer')
    review('reviewer','bad','wrong review target')
    args=('review',key,'--reviewer','reviewer','--expect',row['sha256'],'--reference','test-only','--verdict','accept','--findings')
    invoke(*args,'-1',error='negative findings count')
    invoke(*args,'0')
    assert invoke('metrics')['feedback_by_project']['dotfiles']['reviews_missing_count']==0
    note.write_text('Changed\n');invoke('export',key,error='invalidated');note.write_text('Documentation only\n')
    (repo/'drift').touch();invoke('export',key,error='primary changed');(repo/'drift').unlink()
    diff=P(row['review_path']);artifact=diff.with_name(row['patch_sha256']+'.patch')
    artifact.write_bytes(b'partial');invoke('export',key,error='conflicting artifact')
    artifact.write_bytes(diff.read_bytes())
    out=invoke('export',key)
    subprocess.run(['git','apply','--check',out['export']],cwd=repo,check=True)
    assert not (repo/note.name).exists()
    assert invoke('metrics')['workflow_events']['exported']==1
    print('PASS: independent copies, safe cleanup, checks, review identity/digest, drift, patch-only handoff, metrics')
