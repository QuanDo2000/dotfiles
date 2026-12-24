#!/usr/bin/env bash
# Optional local macOS portability checks. Nix supplies Bash, GNU coreutils,
# GNU sed, Neovim and tmux. The local environment supplies git, jq, Python 3 and zsh.
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for tool in git jq python3 zsh nvim tmux timeout sed; do
  command -v "$tool" >/dev/null || { printf 'Missing macOS portability test tool: %s\n' "$tool" >&2; exit 1; }
done
printf '::notice::macOS portability environment ready\n'
tests="$repo_dir/tests/bash"
files=("$tests"/test_{cli,doctor,mac_install,tmux,release_pins}.sh)
TIMEFORMAT='::notice::macOS portability tests: %3R seconds'
# Start the longest files first without reordering the final reports.
time python3 "$repo_dir/scripts/test_jobs.py" --jobs 2 --timeout 300 \
  --first "$tests/test_release_pins.sh" --first "$tests/test_cli.sh" \
  --files "${files[@]}" -- bash "$tests/runner.sh"
