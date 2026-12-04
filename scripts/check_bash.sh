#!/usr/bin/env bash
# Complete Bash stage; standalone runner semantics remain unchanged.
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_dir"

bash_command=(python3 "$repo_dir/scripts/test_jobs.py" --jobs 6 --timeout 300)
files=("$repo_dir"/tests/bash/test_*.sh)
# The Linux workflow runs Pi runtime tests in the Nix job using its built Pi.
remaining=()
for file in "${files[@]}"; do
  case "${file##*/}" in
    test_pi_auth.sh|test_fast_mode.sh)
      if [[ "${DOTFILE_CI_PI_IN_NIX_JOB:-}" == 1 ]]; then continue; fi
      ;;
  esac
  remaining+=("$file")
done
files=("${remaining[@]}")

# Prioritize slow files that are actually in this run.
for name in test_home_profiles.sh test_pins.sh test_restic_recovery.sh test_release_pins.sh; do
  for file in "${files[@]}"; do
    if [[ "$file" == "$repo_dir/tests/bash/$name" ]]; then
      bash_command+=(--first "$file")
      break
    fi
  done
done
printf '\n==> %s\n' "${bash_command[*]}"
exec "${bash_command[@]}" --files "${files[@]}" -- bash "$repo_dir/tests/bash/runner.sh"
