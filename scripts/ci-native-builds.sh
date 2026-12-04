#!/usr/bin/env bash
# Print a CI run decision for native checks or the macOS runner itself.
set -euo pipefail

common=(.github .gitattributes scripts/ci-native-builds.sh)
case "${1:-}" in
  platform-jobs) ;; # Only explicit allowlists can skip hosted platform jobs.
  macos)
    inputs=("${common[@]}" flake.nix flake.lock config/darwin.nix config/host.nix config/rex
      packages/rex.nix packages/rex-release.json)
    ;;
  macos-pins)
    inputs=("${common[@]}" dotfile flake.nix flake.lock config/host.nix packages scripts tests/bash tests/fixtures)
    ;;
  windows)
    inputs=("${common[@]}" packages/pi-extensions-release.json .npmrc dotfile.ps1
      config/shared/ai/pi/extensions tests/powershell/integration_pi_extensions.ps1)
    ;;
  windows-neovim)
    inputs=("${common[@]}" dotfile.ps1 config/shared/config/nvim tests/nvim
      tests/powershell/integration_neovim.ps1)
    ;;
  neovim)
    inputs=("${common[@]}" flake.nix flake.lock config/shared/config/nvim tests/nvim
      tests/bash/{test_neovim,helpers,package_helpers,runner}.sh
      scripts/{check_bash,packages}.sh scripts/test_jobs.py)
    ;;
  linux-packages)
    inputs=("${common[@]}" flake.nix flake.lock packages scripts dotfile
      config/shared/ai/pi tests/ai tests/fixtures
      tests/bash/{helpers,runner,test_pi_auth,test_fast_mode}.sh)
    ;;
  *) printf 'Usage: %s {platform-jobs|macos|macos-pins|windows|windows-neovim|neovim|linux-packages}\n' "${0##*/}" >&2; exit 1 ;;
esac

base=
case "${GITHUB_EVENT_NAME:-}" in
  pull_request) base="${CI_BASE_SHA:-}" ;;
  push)
    if [[ "${GITHUB_REF:-}" == refs/heads/main ]]; then
      # main already points at this push. Compare with its previous tip.
      base="${CI_PUSH_BEFORE:-}"
    # A topic push can contain multiple commits. Compare with main, not
    # the previous push to the topic branch.
    elif git fetch --quiet --no-tags --depth=1 origin refs/heads/main; then
      base="$(git rev-parse --verify FETCH_HEAD)" || base=
    fi
    ;;
esac

ci_diff() {
  git diff --no-ext-diff --no-textconv --no-renames --ignore-submodules=none "$@"
}

if [[ ! "$base" =~ ^[0-9a-f]{40}$ ]] || ! git cat-file -e "$base^{commit}" 2>/dev/null; then
  base=
fi

if [[ "$1" == platform-jobs ]]; then
  run_macos=true
  run_windows=true
  run_nix=true
  docs_only=false
  markdown=(':(top,exclude,glob)README.md' ':(top,exclude,glob)docs/**/*.md')
  windows=(':(top,exclude,glob)dotfile.ps1' ':(top,exclude,glob)config/windows/**'
    ':(top,exclude,glob)tests/powershell/**')
  # Require a nonempty diff. --no-renames still counts the original path when
  # a shared file is moved into one of these directories.
  if [[ -n "$base" ]] && changed=$(ci_diff --name-only "$base" HEAD) && [[ -n "$changed" ]]; then
    if ci_diff --quiet "$base" HEAD -- "${markdown[@]}"; then
      printf 'Documentation-only change; run the lightweight checks.\n' >&2
      docs_only=true
      run_macos=false
      run_windows=false
      run_nix=false
      printf 'docs_base=%s\n' "$base"
    elif ci_diff --quiet "$base" HEAD -- \
        ':(top,exclude,glob)config/arch-server/**' ':(top,exclude,glob)config/nixos/**' \
        ':(top,exclude,glob)config/nixos-wsl/**'; then
      printf 'Linux-server-only change; no macOS or Windows runner needed.\n' >&2
      run_macos=false
      run_windows=false
    elif ci_diff --quiet "$base" HEAD -- "${windows[@]}"; then
      printf 'Windows-only change; no macOS or Nix job needed.\n' >&2
      run_macos=false
      run_nix=false
    elif ci_diff --quiet "$base" HEAD -- ':(top,exclude,glob)config/darwin.nix' ':(top,exclude,glob)config/mac/**'; then
      printf 'Mac-only change; no Windows runner needed.\n' >&2
      run_windows=false
    elif ci_diff --quiet "$base" HEAD -- "${markdown[@]}" "${windows[@]}"; then
      printf 'Changes limited to documentation and Windows inputs; no macOS runner needed.\n' >&2
      run_macos=false
    fi
  fi
  printf 'run_macos=%s\nrun_windows=%s\nrun_nix=%s\ndocs_only=%s\n' "$run_macos" "$run_windows" "$run_nix" "$docs_only"
elif [[ -n "$base" ]] && ci_diff --quiet "$base" HEAD -- "${inputs[@]}"; then
  printf '%s inputs unchanged; skipping repeat integration.\n' "$1" >&2
  printf 'run=false\n'
else
  printf 'run=true\n'
fi
