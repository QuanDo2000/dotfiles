#!/usr/bin/env bash
# QuanArch-only offline integration test. Never install hooks in the input repository.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
package=${1:?supply built agent-tools path}
work=$(mktemp -d "$HOME/.hermes/cache/scratch/gate-check.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/.hermes/cache/scratch" "$work/.local/bin" "$work/.nix-profile/bin"
ln -s "$(readlink -f "$HOME/.nix-profile/bin/nvim")" "$work/.nix-profile/bin/nvim"
cp "$package/bin/agent-gate" "$work/.local/bin/"
export HOME=$work GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
git clone -q --no-local --no-hardlinks "$root" "$work/dotfiles"
cd "$work/dotfiles"
cp "$package/share/agent-tools/pre-commit" .git/hooks/
export GATE_CANARY=synthetic
"$work/.local/bin/agent-gate" dotfiles --probe
gate=$work/.local/bin/agent-gate
if "$gate" dotfiles --quick --evidence; then exit 1; fi
"$gate" dotfiles --quick > "$work/quick.log" 2>&1
"$gate" dotfiles --quick --evidence
printf 'changed\n' > gate-drift.txt
if "$gate" dotfiles --quick --evidence; then exit 1; fi
mv gate-drift.txt "$work/"
"$gate" dotfiles --quick --evidence
touch .env.intent
git add -N -f .env.intent
before=$(sha256sum .git/index)
printf 'exit 42\n' > scripts/check.sh
# A broken unstaged script must not affect the original index.
git hook run pre-commit > "$work/pass.log" 2>&1
grep '^PASS dotfiles quick' "$work/pass.log"
test "$before" = "$(sha256sum .git/index)"
git add scripts/check.sh
if git hook run pre-commit > "$work/fail.log" 2>&1; then exit 1; fi
grep 'Check runner changed' "$work/fail.log"
git show HEAD:scripts/check.sh > scripts/check.sh
git add scripts/check.sh
printf 'exit 42\n' > tests/bash/test_cli.sh
git add tests/bash/test_cli.sh
git show HEAD:tests/bash/test_cli.sh > tests/bash/test_cli.sh
if git hook run pre-commit > "$work/fail.log" 2>&1; then exit 1; fi
grep -E 'exit 42|1 failed' "$work/fail.log"
/usr/bin/python3 -I - "$work/.local/state/agent-gate" <<'PY'
import json, pathlib, sys
rows=[json.loads(p.read_text()) for p in sorted(pathlib.Path(sys.argv[1]).glob('*.json'))]
rows=[r for r in rows if r['scope']=='index']
assert [r['accepted'] for r in rows]==[True,False], rows
assert rows[0]['sha256']!=rows[1]['sha256'] and all(r['scope']=='index' for r in rows)
print('Verified staged pass, runner rejection, staged failure and distinct receipts')
PY
