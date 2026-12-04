#!/usr/bin/env bash
# Hosted macOS portability checks. Nix supplies Bash, GNU coreutils, GNU sed,
# Neovim, and tmux. The hosted runner supplies git, jq, Python 3, and zsh.
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for tool in git jq python3 zsh nvim tmux timeout sed; do
  command -v "$tool" >/dev/null || { printf 'Missing macOS portability test tool: %s\n' "$tool" >&2; exit 1; }
done
printf '::notice::macOS portability environment ready\n'
tests="$repo_dir/tests/bash"
files=("$tests"/test_{cli,doctor,mac_install,tmux}.sh)
priority=()
if [[ "${RUN_MAC_PINS:-}" != false ]]; then
  files+=("$tests/test_release_pins.sh")
  priority=(--first "$tests/test_release_pins.sh")
else
  printf 'SKIP: macOS release-pin tests (inputs unchanged; Linux still runs them)\n'
fi
TIMEFORMAT='::notice::macOS portability tests: %3R seconds'
# Start the longest files first without reordering the final reports.
time python3 "$repo_dir/scripts/test_jobs.py" --jobs 2 --timeout 300 \
  "${priority[@]}" --first "$tests/test_cli.sh" \
  --files "${files[@]}" -- bash "$tests/runner.sh"
