#!/usr/bin/env bash

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/helpers.sh"

setup() {
  init_test_env
  unset -f command 2>/dev/null || true
  source_scripts utils.sh releases.sh doctor.sh
  is_wsl() { return 1; }
}

teardown() {
  cleanup_test_env
}

setup_neovim_health_fixture() {
  local config="$DOTFILES_DIR/config/shared/config/nvim" runtime="$HOME/.config/nvim"
  local plugin="$HOME/.local/share/nvim/lazy/sample.nvim"
  mkdir -p "$config/lua/config" "$runtime/lua/config" "$plugin"
  printf 'print("tracked")\n' > "$config/init.lua"
  printf 'return {}\n' > "$config/lua/config/sync.lua"
  cp "$config/lua/config/sync.lua" "$runtime/lua/config/sync.lua"
  printf 'vim.g.loaded_node_provider=0;vim.g.loaded_perl_provider=0;vim.g.loaded_ruby_provider=0;vim.g.loaded_python3_provider=0\n' > "$runtime/init.lua"
  cat "$config/init.lua" >> "$runtime/init.lua"
  git -C "$plugin" init -q
  git -C "$plugin" config user.email test@example.com
  git -C "$plugin" config user.name Test
  printf 'one\n' > "$plugin/file"
  git -C "$plugin" add file
  git -C "$plugin" commit -qm one
  local commit
  commit="$(git -C "$plugin" rev-parse HEAD)"
  jq -n --arg commit "$commit" '{"sample.nvim": {branch: "main", commit: $commit}}' > "$config/lazy-lock.json"
  cp "$config/lazy-lock.json" "$runtime/lazy-lock.json"
}

link_valid_core_dotfiles() {
  with_nix_agent_tools
  local root="${1:-$DOTFILES_DIR}"
  mkdir -p "$HOME/.config/tmux" "$HOME/.config/git" "$HOME/.config/nvim" "$HOME/.config/systemd/user" "$HOME/.pi/agent"
  local store_target="" candidate
  if [[ "$root" == /nix/store/* ]]; then
    # The pinned shell supplies an existing target; its identity is not asserted.
    if [[ "${LAZY_NVIM_PATH:-}" == /nix/store/* ]] &&
        candidate="$(readlink -f "$LAZY_NVIM_PATH" 2>/dev/null)" &&
        [[ "$candidate" == /nix/store/* && -e "$candidate" ]]; then
      store_target="$candidate"
    else
      # debt: standalone fallback scans the whole store; replace if setup dominates.
      for candidate in /nix/store/*; do
        [[ -e "$candidate" ]] || continue
        store_target="$candidate"
        break
      done
    fi
  else
    mkdir -p "$root/.config/nvim" "$root/.config/systemd/user" "$root/bin"
    touch "$root/.zshrc" "$root/.tmux.conf" "$root/.gitconfig" "$root/.config/nvim/init.lua" "$root/.config/systemd/user/obsidian-sync.service" "$root/bin/dotfile"
  fi
  ln -s "${store_target:-$root/.zshrc}" "$HOME/.zshrc"
  ln -s "${store_target:-$root/.tmux.conf}" "$HOME/.config/tmux/tmux.conf"
  ln -s "${store_target:-$root/.gitconfig}" "$HOME/.config/git/config"
  ln -s "${store_target:-$root/.config/nvim/init.lua}" "$HOME/.config/nvim/init.lua"
  ln -s /nix/store/test-obsidian-sync.service/obsidian-sync.service "$HOME/.config/systemd/user/obsidian-sync.service"
  ln -s "${store_target:-$root/bin/dotfile}" "$HOME/.local/bin/dotfile"
  : > "$HOME/.pi/agent/settings.json"
  : > "$HOME/.pi/agent/mcp.json"
  mkdir -p "$HOME/.config/dotfiles"
  printf 'desktop=false\npersonalApps=false\nobsidianSync=false\ngoogleDriveSync=false\nstorageOffsiteBackup=false\n' > "$HOME/.config/dotfiles/profile"
}

test_doctor_recovers_interrupted_release_transaction() {
  local transaction="$DOTFILES_DIR/packages/.pi-release-update.transaction"
  mkdir -p "$transaction"
  printf 'new package\n' > "$DOTFILES_DIR/packages/pi-agent-release.json"
  printf 'new lock\n' > "$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json"
  printf '99999999|dead\n' > "$transaction/pid"
  printf 'prepared\n' > "$transaction/state"
  printf 'old package\n' > "$transaction/package.backup"
  printf 'old lock\n' > "$transaction/lock.backup"

  local output
  output="$(_check_release_transactions 2>&1)"

  assert_contains "$output" "Recovered interrupted Pi package update"
  assert_equals "old package" "$(<"$DOTFILES_DIR/packages/pi-agent-release.json")"
  assert_equals "old lock" "$(<"$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json")"
}

test_doctor_does_not_restore_legacy_pi_journal_into_manifest() {
  local errors=0 transaction="$DOTFILES_DIR/packages/.pi-update.transaction"
  mkdir -p "$transaction"
  printf 'manifest\n' > "$DOTFILES_DIR/packages/pi-agent-release.json"
  printf 'prepared\n' > "$transaction/state"
  printf 'Nix recipe backup\n' > "$transaction/package.backup"

  _check_release_transactions > "$TEST_TMPDIR/legacy-recovery.log" 2>&1

  assert_equals 1 "$errors"
  assert_contains "$(<"$TEST_TMPDIR/legacy-recovery.log")" "Interrupted legacy Pi update"
  assert_equals manifest "$(<"$DOTFILES_DIR/packages/pi-agent-release.json")"
  assert_file_exists "$transaction/package.backup"
}

test_doctor_recovers_obsidian_manifest_and_lock_together() {
  local dir="$DOTFILES_DIR/packages" journal="$DOTFILES_DIR/packages/.obsidian-release-update.transaction"
  mkdir -p "$journal"
  printf 'new manifest\n' > "$dir/obsidian-headless-release.json"
  printf 'new lock\n' > "$dir/obsidian-headless-package-lock.json"
  printf 'unchanged recipe\n' > "$dir/obsidian-headless.nix"
  printf '99999999|dead\n' > "$journal/pid"
  printf 'prepared\n' > "$journal/state"
  printf 'old manifest\n' > "$journal/package.backup"
  printf 'old lock\n' > "$journal/lock.backup"

  local output
  output="$(_check_release_transactions 2>&1)"
  assert_contains "$output" 'Recovered interrupted Obsidian Headless package update'
  assert_equals 'old manifest' "$(<"$dir/obsidian-headless-release.json")"
  assert_equals 'old lock' "$(<"$dir/obsidian-headless-package-lock.json")"
  assert_equals 'unchanged recipe' "$(<"$dir/obsidian-headless.nix")"
}

test_doctor_recovers_orphaned_release_journal_without_fixed_lock() {
  local transaction="$DOTFILES_DIR/packages/.pi-release-update.transaction"
  local claim="$transaction.claim.old"
  local journal="$claim.journal"
  local owner_dir="$transaction.owner.old"
  mkdir -p "$owner_dir"
  printf 'new package\n' > "$DOTFILES_DIR/packages/pi-agent-release.json"
  printf 'new lock\n' > "$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json"
  printf '99999999|dead\n' > "$claim"
  ln -s "$(basename "$owner_dir")" "$journal"
  printf 'prepared\n' > "$journal/state"
  printf 'old package\n' > "$journal/package.backup"
  printf 'old lock\n' > "$journal/lock.backup"

  local output
  output="$(_check_release_transactions 2>&1)"

  assert_contains "$output" "Recovered interrupted Pi package update"
  assert_equals "old package" "$(<"$DOTFILES_DIR/packages/pi-agent-release.json")"
  assert_equals "old lock" "$(<"$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json")"
  if [[ -e "$claim" || -e "$journal" || -e "$owner_dir" ]]; then
    echo "  FAILED: doctor should clear orphaned release journal" >> "$ERROR_FILE"
  fi
}

test_doctor_error_count() {
  mkdir -p "$DOTFILES_DIR"
  local output
  output=$(doctor 2>&1) || true
  assert_contains "$output" "issue(s) found"
}

test_doctor_is_a_small_smoke_check() {
  mkdir -p "$DOTFILES_DIR"
  local output
  detect_platform() { printf 'debian\n'; }
  output=$(doctor 2>&1) || true
  if [[ "$output" == *"starship"* || "$output" == *"zsh plugin"* || "$output" == *"tmux plugin"* ]]; then
    echo "  FAILED: doctor should only smoke-check core Home Manager links" >> "$ERROR_FILE"
  fi
}


test_doctor_accepts_equivalent_physical_symlink_paths() {
  local original_dotfiles="$DOTFILES_DIR" physical="$TEST_TMPDIR/physical" alias="$TEST_TMPDIR/alias"
  mkdir -p "$physical/repo/config" "$HOME/.config" "$HOME/.local/bin"
  touch "$physical/repo/config/tool" "$physical/repo/dotfile"
  ln -s "$physical" "$alias"
  ln -s "$alias/repo/config/tool" "$HOME/.config/tool"
  ln -s "$alias/repo/dotfile" "$HOME/.local/bin/dotfile"
  DOTFILES_DIR="$physical/repo"
  errors=0

  _check_symlink .config/tool debian
  _check_symlink .local/bin/dotfile debian "$DOTFILES_DIR/dotfile"

  assert_equals "0" "$errors"
  DOTFILES_DIR="$original_dotfiles"
}

test_doctor_rejects_dangling_managed_links() {
  mkdir -p "$DOTFILES_DIR" "$HOME/.config/tmux"
  ln -s "$DOTFILES_DIR/missing" "$HOME/.config/tmux/tmux.conf"
  errors=0
  _check_symlink .config/tmux/tmux.conf debian
  assert_equals "1" "$errors"
}

test_doctor_fails_missing_runtime_health() {
  errors=0
  _check_writable_file .missing-runtime-file
  assert_equals "1" "$errors"
  command() { return 1; }
  _check_managed_commands
  assert_equals "3" "$errors"
  unset -f command
}

test_doctor_accepts_current_neovim_runtime() {
  setup_neovim_health_fixture
  errors=0

  _check_neovim_runtime

  assert_equals "0" "$errors"
}

test_doctor_accepts_lazy_generated_help_tags() {
  setup_neovim_health_fixture
  mkdir -p "$HOME/.local/share/nvim/lazy/sample.nvim/doc"
  printf 'generated\n' > "$HOME/.local/share/nvim/lazy/sample.nvim/doc/tags"
  errors=0

  _check_neovim_runtime

  assert_equals "0" "$errors"
}

test_doctor_reports_untracked_neovim_plugin_file() {
  setup_neovim_health_fixture
  printf 'unexpected\n' > "$HOME/.local/share/nvim/lazy/sample.nvim/untracked"
  errors=0
  local output_file="$TEST_TMPDIR/neovim-plugin-untracked-doctor.log" output
  _check_neovim_runtime > "$output_file" 2>&1
  output="$(<"$output_file")"

  assert_equals "1" "$errors"
  assert_contains "$output" "sample.nvim worktree differs"
}

test_doctor_reports_generated_neovim_config_drift() {
  setup_neovim_health_fixture
  printf 'print("stale")\n' >> "$HOME/.config/nvim/init.lua"
  errors=0
  local output_file="$TEST_TMPDIR/neovim-config-doctor.log" output
  _check_neovim_runtime > "$output_file" 2>&1
  output="$(<"$output_file")"

  assert_equals "1" "$errors"
  assert_contains "$output" "Neovim config differs"
}

test_doctor_reports_generated_neovim_lua_drift() {
  setup_neovim_health_fixture
  printf 'return { stale = true }\n' > "$HOME/.config/nvim/lua/config/sync.lua"
  errors=0
  local output_file="$TEST_TMPDIR/neovim-lua-doctor.log" output
  _check_neovim_runtime > "$output_file" 2>&1
  output="$(<"$output_file")"

  assert_equals "1" "$errors"
  assert_contains "$output" "Neovim Lua config differs"
}

test_doctor_reports_neovim_lock_drift() {
  setup_neovim_health_fixture
  jq '."sample.nvim".commit = "deadbeef"' "$HOME/.config/nvim/lazy-lock.json" > "$TEST_TMPDIR/runtime-lock.json"
  mv "$TEST_TMPDIR/runtime-lock.json" "$HOME/.config/nvim/lazy-lock.json"
  errors=0
  local output_file="$TEST_TMPDIR/neovim-lock-doctor.log" output
  _check_neovim_runtime > "$output_file" 2>&1
  output="$(<"$output_file")"

  assert_equals "1" "$errors"
  assert_contains "$output" "Neovim lock differs"
}

test_doctor_reports_neovim_plugin_commit_drift() {
  setup_neovim_health_fixture
  local plugin="$HOME/.local/share/nvim/lazy/sample.nvim"
  printf 'two\n' > "$plugin/file"
  git -C "$plugin" commit -qam two
  errors=0
  local output_file="$TEST_TMPDIR/neovim-plugin-doctor.log" output
  _check_neovim_runtime > "$output_file" 2>&1
  output="$(<"$output_file")"

  assert_equals "1" "$errors"
  assert_contains "$output" "sample.nvim commit differs"
}

test_doctor_rejects_nvm_shadowed_pi() {
  export NVM_DIR="$HOME/.nvm"
  command() {
    if [[ "${1:-}" == "-v" ]]; then
      if [[ "${2:-}" == pi ]]; then
        printf '%s\n' "$HOME/.nvm/versions/node/v26.5.1/bin/pi"
      else
        printf '/usr/bin/%s\n' "$2"
      fi
      return 0
    fi
    builtin command "$@"
  }
  mkdir -p "$HOME/.local/bin"
  errors=0
  local output_file="$TEST_TMPDIR/nvm-pi-doctor.log" output
  _check_managed_commands > "$output_file" 2>&1
  output="$(<"$output_file")"

  assert_equals "1" "$errors"
  assert_contains "$output" "pi is shadowed by NVM"
}

test_doctor_checks_omarchy_app_config_links() {
  detect_platform() { printf 'omarchy\n'; }
  local output
  output=$(doctor 2>&1) || true
  assert_contains "$output" '.config/ghostty/config not found'
  assert_contains "$output" '.config/lazygit/config.yml not found'
  assert_contains "$output" '.config/starship.toml not found'
  assert_contains "$output" '.pi/agent/AGENTS.md not found'
  assert_contains "$output" '.agents/AGENTS.md not found'
}

test_doctor_checks_managed_runtime_health() {
  local doctor_text
  doctor_text="$(<"$REPO_DIR/scripts/doctor.sh")"
  assert_contains "$doctor_text" '_check_symlink .config/tmux/tmux.conf'
  assert_contains "$doctor_text" '_check_symlink .config/git/config'
  assert_contains "$doctor_text" '.config/nvim/init.lua'
  assert_contains "$doctor_text" '.pi/agent/settings.json'
  assert_contains "$doctor_text" 'obsidian-sync.service'
}

test_doctor_symlink_wrong_target() {
  mkdir -p "$DOTFILES_DIR"
  mkdir -p "$HOME/other"
  echo "content" > "$HOME/other/.zshrc"
  ln -s "$HOME/other/.zshrc" "$HOME/.zshrc"
  local output
  output=$(doctor 2>&1) || true
  assert_contains "$output" "expected"
}

test_doctor_rejects_prefix_sibling_checkout() {
  mkdir -p "$DOTFILES_DIR" "${DOTFILES_DIR}-old"
  echo "content" > "${DOTFILES_DIR}-old/.zshrc"
  echo '#!/usr/bin/env bash' > "$DOTFILES_DIR/dotfile"
  ln -s "${DOTFILES_DIR}-old/.zshrc" "$HOME/.zshrc"
  ln -s "$DOTFILES_DIR/dotfile" "$HOME/.local/bin/dotfile"

  local output
  output=$(doctor 2>&1) || true

  assert_contains "$output" "expected"
  assert_not_contains "$output" "All checks passed"
}

test_doctor_reports_neovim_plugin_worktree_drift() {
  setup_neovim_health_fixture
  printf 'dirty\n' >> "$HOME/.local/share/nvim/lazy/sample.nvim/file"
  errors=0
  local output_file="$TEST_TMPDIR/neovim-plugin-worktree-doctor.log" output
  _check_neovim_runtime > "$output_file" 2>&1
  output="$(<"$output_file")"

  assert_equals "1" "$errors"
  assert_contains "$output" "sample.nvim worktree differs"
}

test_doctor_requires_dotfile_command_link() {
  mkdir -p "$DOTFILES_DIR"
  echo "content" > "$DOTFILES_DIR/.zshrc"
  ln -s "$DOTFILES_DIR/.zshrc" "$HOME/.zshrc"
  rm -f "$HOME/.local/bin/dotfile"

  local output
  output=$(doctor 2>&1) || true

  assert_contains "$output" ".local/bin/dotfile not found"
}

test_doctor_accepts_repo_dotfile_command_link() {
  detect_platform() { printf 'debian\n'; }
  mkdir -p "$DOTFILES_DIR"
  echo "content" > "$DOTFILES_DIR/.zshrc"
  ln -s "$DOTFILES_DIR/.zshrc" "$HOME/.zshrc"
  echo '#!/usr/bin/env bash' > "$DOTFILES_DIR/dotfile"
  ln -s "$DOTFILES_DIR/dotfile" "$HOME/.local/bin/dotfile"
  mkdir -p "$HOME/.config/nvim" "$HOME/.pi/agent"
  mkdir -p "$HOME/.config/tmux" "$HOME/.config/git" "$HOME/.config/systemd/user"
  for path in .config/tmux/tmux.conf .config/git/config .config/nvim/init.lua .config/systemd/user/obsidian-sync.service; do
    mkdir -p "$DOTFILES_DIR/$(dirname "$path")"
    : > "$DOTFILES_DIR/$path"
    ln -s "$DOTFILES_DIR/$path" "$HOME/$path"
  done
  : > "$HOME/.pi/agent/settings.json"
  : > "$HOME/.pi/agent/mcp.json"
  mkdir -p "$HOME/.config/dotfiles"
  printf 'desktop=false\npersonalApps=false\nobsidianSync=false\ngoogleDriveSync=false\nstorageOffsiteBackup=false\n' > "$HOME/.config/dotfiles/profile"
  with_nix_agent_tools

  local output
  output=$(doctor 2>&1) || true

  assert_contains "$output" "Completed checks passed;"
}

test_doctor_accepts_home_manager_store_targets_on_nixos() {
  mock_uname Linux
  local osrel="$TEST_TMPDIR/os-release"
  printf 'ID=nixos\n' > "$osrel"
  link_valid_core_dotfiles "/nix/store/example-dotfiles"

  local output
  output=$(OS_RELEASE="$osrel" doctor 2>&1) || true

  assert_contains "$output" "Completed checks passed;"
}

test_doctor_accepts_home_manager_store_targets_on_mac() {
  mock_uname Darwin
  link_valid_core_dotfiles "/nix/store/example-dotfiles"

  local output
  output=$(doctor 2>&1) || true

  assert_contains "$output" "Completed checks passed;"
}

test_doctor_accepts_home_manager_store_targets_on_arch() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=arch\n' > "$os_release"

  local hm_dir="/nix/store/test-home-manager-files"
  link_valid_core_dotfiles "$hm_dir"

  local output
  output=$(OS_RELEASE="$os_release" doctor 2>&1) || true
  assert_contains "$output" "Completed checks passed;"
}

test_doctor_accepts_home_manager_store_targets_on_debian() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=debian\n' > "$os_release"

  local hm_dir="/nix/store/test-home-manager-files"
  link_valid_core_dotfiles "$hm_dir"

  local output
  output=$(OS_RELEASE="$os_release" doctor 2>&1) || true
  assert_contains "$output" "Completed checks passed;"
}

test_obsidian_service_target_accepts_exact_store_unit() {
  local status
  if _is_obsidian_service_target /nix/store/abc-obsidian-sync.service/obsidian-sync.service; then status=0; else status=$?; fi
  assert_equals "0" "$status"
  if _is_obsidian_service_target /nix/store/abc-obsidian-sync.service/other.service; then status=0; else status=$?; fi
  assert_equals "1" "$status"
  if _is_obsidian_service_target /tmp/obsidian-sync.service; then status=0; else status=$?; fi
  assert_equals "1" "$status"
  if _is_obsidian_service_target /nix/store/abc-obsidian-sync.service/obsidian-sync.service.extra; then status=0; else status=$?; fi
  assert_equals "1" "$status"
}

test_doctor_obsidian_uses_profile_marker() {
  mock_uname Linux
  local marker="$HOME/.config/dotfiles/profile" target="$HOME/.config/systemd/user/obsidian-sync.service"
  mkdir -p "$(dirname "$marker")" "$(dirname "$target")"
  printf 'desktop=false\npersonalApps=false\nobsidianSync=false\ngoogleDriveSync=false\nstorageOffsiteBackup=true\n' > "$marker"
  ln -s /tmp/not-obsidian.service "$target"
  DRY=false
  errors=0
  _check_obsidian_service arch >/dev/null 2>&1
  assert_equals "0" "$errors"

  printf 'desktop=false\npersonalApps=false\nobsidianSync=true\ngoogleDriveSync=false\nstorageOffsiteBackup=true\n' > "$marker"
  errors=0
  _check_obsidian_service arch >/dev/null 2>&1
  assert_equals "1" "$errors"

  rm -f "$target"
  local unit="$TEST_TMPDIR/obsidian-sync.service"
  : > "$unit"
  ln -s "$unit" "$target"
  readlink() {
    if [[ "${1:-}" == -f && "${2:-}" == "$target" ]]; then
      printf '/nix/store/test-obsidian-sync.service/obsidian-sync.service\n'
      return
    fi
    command readlink "$@"
  }
  errors=0
  _check_obsidian_service arch >/dev/null 2>&1
  assert_equals "0" "$errors"
  unset -f readlink
}

test_doctor_rejects_invalid_obsidian_profile_marker() {
  mock_uname Linux
  local marker="$HOME/.config/dotfiles/profile" output
  mkdir -p "$(dirname "$marker")"
  DRY=false
  local output_file
  for contents in $'desktop=false\nobsidianSync=maybe\n' $'desktop=false\nobsidianSync=true\nobsidianSync=false\n'; do
    printf '%s' "$contents" > "$marker"
    errors=0
    output_file="$TEST_TMPDIR/invalid-marker.log"
    _check_obsidian_service arch > "$output_file" 2>&1
    assert_equals "1" "$errors"
    assert_contains "$(<"$output_file")" "invalid dotfiles profile marker"
  done
}

test_doctor_obsidian_falls_back_to_platform_without_profile_marker() {
  mock_uname Linux
  rm -f "$HOME/.config/dotfiles/profile" "$HOME/.config/systemd/user/obsidian-sync.service"
  DRY=false
  errors=0
  _check_obsidian_service debian >/dev/null 2>&1
  assert_equals "0" "$errors"
  errors=0
  _check_obsidian_service arch >/dev/null 2>&1
  assert_equals "1" "$errors"
}

test_doctor_skips_absent_obsidian_service_on_debian() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=debian\n' > "$os_release"
  rm -f "$HOME/.config/systemd/user/obsidian-sync.service"
  DRY=false
  errors=0

  local output_file="$TEST_TMPDIR/obsidian-debian.log"
  _check_obsidian_service debian > "$output_file" 2>&1

  assert_equals "0" "$errors"
  assert_equals "" "$(<"$output_file")"
}

test_doctor_profile_marker_is_checked_by_doctor_caller() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release" marker="$HOME/.config/dotfiles/profile"
  printf 'ID=arch\n' > "$os_release"
  mkdir -p "$(dirname "$marker")"
  printf 'desktop=false\npersonalApps=false\nobsidianSync=false\ngoogleDriveSync=true\nstorageOffsiteBackup=true\n' > "$marker"
  DRY=false
  local output
  output=$(OS_RELEASE="$os_release" doctor 2>&1) || true
  assert_not_contains "$output" 'obsidian-sync.service not installed'
}

test_doctor_reports_absent_obsidian_service_on_arch() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=arch\n' > "$os_release"
  rm -f "$HOME/.config/systemd/user/obsidian-sync.service"
  DRY=false
  errors=0

  local output_file="$TEST_TMPDIR/obsidian-arch.log"
  _check_obsidian_service arch > "$output_file" 2>&1

  assert_equals "1" "$errors"
  assert_contains "$(<"$output_file")" "obsidian-sync.service not installed"
}

test_doctor_checks_arch_server_configuration() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release" calls="$TEST_TMPDIR/nix-calls.log"
  printf 'ID=arch\n' > "$os_release"
  mkdir -p "$DOTFILES_DIR/config"
  printf '{ username = "quando"; hostName = "nixos"; }\n' > "$DOTFILES_DIR/config/host.nix"
  touch "$DOTFILES_DIR/flake.nix"
  link_valid_core_dotfiles "/nix/store/test-home-manager-files"

  nix() {
    if [[ "$*" == *"--file"* ]]; then
      case "${@: -1}" in
        username) printf 'quando\n' ;;
        hostName) printf 'nixos\n' ;;
      esac
      return 0
    fi
    printf '%s\n' "$*" >> "$calls"
    printf '/nix/store/test-home.drv\n'
  }
  export -f nix

  OS_RELEASE="$os_release" doctor >/dev/null 2>&1

  assert_contains "$(<"$calls")" 'homeConfigurations."quando@arch-server".activationPackage.drvPath'
}

test_doctor_reports_core_dotfile_conflicts() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=nixos\n' > "$os_release"
  printf 'local shell edits\n' > "$HOME/.zshrc"

  local output exit_code
  set +e
  output=$(OS_RELEASE="$os_release" doctor 2>&1)
  exit_code=$?
  set -e

  assert_equals "1" "$exit_code"
  assert_contains "$output" ".zshrc exists but is not a symlink"
}

test_doctor_passes_with_home_manager_store_targets() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=nixos\n' > "$os_release"
  local hm_dir="/nix/store/test-home-files"
  link_valid_core_dotfiles "$hm_dir"

  local output
  output=$(OS_RELEASE="$os_release" doctor 2>&1)

  assert_contains "$output" "Completed checks passed;"
}

test_doctor_quiet_reports_skips_without_accumulating_between_runs() {
  mock_uname Darwin
  link_valid_core_dotfiles /nix/store/example-dotfiles
  QUIET=true
  local output
  output=$(DOTFILE_DOCTOR_SKIP_NIX_EVAL=true doctor; DOTFILE_DOCTOR_SKIP_NIX_EVAL=true doctor)

  assert_contains "$output" "Skipping Nix evaluation: DOTFILE_DOCTOR_SKIP_NIX_EVAL=true"
  assert_equals 2 "$(grep -c 'Completed checks passed; 2 check group(s) skipped' <<< "$output")"
  assert_not_contains "$output" "All checks passed"
}

test_doctor_skips_nix_eval_in_dry_mode() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=nixos\n' > "$os_release"
  local hm_dir="/nix/store/test-home-files"
  link_valid_core_dotfiles "$hm_dir"

  local command_calls="$TEST_TMPDIR/command-calls.log"
  command() {
    if [[ "${1:-}" == "-v" && "${2:-}" == "nix" ]]; then
      printf '/nix/store/fake/bin/nix\n'
      return 0
    fi
    if [[ "${1:-}" == "nix" ]]; then
      printf 'nix\n' >> "$command_calls"
      return 1
    fi
    builtin command "$@"
  }
  export -f command

  DRY=true
  local output
  output=$(OS_RELEASE="$os_release" doctor 2>&1) || true
  assert_contains "$output" "Skipping Nix evaluation in dry-run mode"
  if [[ -s "$command_calls" ]]; then
    echo "  FAILED: doctor called nix directly during dry-run" >> "$ERROR_FILE"
  fi
}

test_doctor_retries_nix_eval_with_temp_cache_after_fetcher_cache_failure() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=nixos\n' > "$os_release"
  mkdir -p "$DOTFILES_DIR/config"
  printf '{ username = "quando"; hostName = "nixos"; }\n' > "$DOTFILES_DIR/config/host.nix"
  touch "$DOTFILES_DIR/flake.nix"

  local hm_dir="/nix/store/test-home-files"
  link_valid_core_dotfiles "$hm_dir"

  local calls="$TEST_TMPDIR/nix-calls.log"
  nix() {
    printf '%s\n' "${XDG_CACHE_HOME:-default}" >> "$calls"
    if [[ "$*" == *"--file"* ]]; then
      case "${@: -1}" in
        username) printf 'quando\n' ;;
        hostName) printf 'nixos\n' ;;
      esac
      return 0
    fi
    if [[ -z "${XDG_CACHE_HOME:-}" ]]; then
      printf "error: executing SQLite statement 'pragma synchronous = off': unable to open database file (in '$HOME/.cache/nix/fetcher-cache-v4.sqlite')\n" >&2
      return 1
    fi
    printf '/nix/store/test-system.drv\n'
  }
  export -f nix

  local output
  output=$(unset XDG_CACHE_HOME; OS_RELEASE="$os_release" doctor 2>&1)

  assert_contains "$output" "Completed checks passed;"
  assert_contains "$(tail -n 1 "$calls")" "dotfile-nix-cache."
}

test_host_config_reads_canonical_literal_before_nix() {
  mkdir -p "$DOTFILES_DIR/config"
  printf '{ username = "quando"; hostName = "nixos"; }\n' > "$DOTFILES_DIR/config/host.nix"
  local nix_called="$TEST_TMPDIR/nix-called"
  nix() {
    touch "$nix_called"
    printf 'wrong\n'
  }

  assert_equals "quando" "$(host_config_value username)"
  [[ ! -e "$nix_called" ]] || assert_equals "nix skipped" "nix called"
  unset -f nix
}

test_host_config_falls_back_to_nix_for_computed_values() {
  mkdir -p "$DOTFILES_DIR/config"
  printf 'let user = "quando"; in { username = user; }\n' > "$DOTFILES_DIR/config/host.nix"
  nix() { printf 'computed\n'; }

  assert_equals "computed" "$(host_config_value username)"
  unset -f nix
}

test_check_nix_config_reads_only_platform_host_key() {
  mkdir -p "$DOTFILES_DIR"
  touch "$DOTFILES_DIR/flake.nix"
  local calls="$TEST_TMPDIR/host-config-calls"
  nix() { :; }
  host_config_value() {
    printf '%s\n' "$1" >> "$calls"
    case "$1" in
      username) printf 'quando\n' ;;
      hostName) printf 'nixos\n' ;;
    esac
  }
  _check_nix_eval() { :; }

  errors=0
  _check_nix_config nixos
  assert_equals "hostName" "$(<"$calls")"

  : > "$calls"
  _check_nix_config arch
  assert_equals "username" "$(<"$calls")"

  : > "$calls"
  _check_nix_config mac
  assert_equals "" "$(<"$calls")"
  unset -f nix host_config_value _check_nix_eval
}

test_doctor_evaluates_separate_nixos_wsl_target() {
  mkdir -p "$DOTFILES_DIR"
  touch "$DOTFILES_DIR/flake.nix"
  nix() { :; }
  host_config_value() { printf 'testhost\n'; }
  is_wsl() { return 0; }
  _check_nix_eval() { printf '%s\n%s\n' "$1" "$2"; }

  local output
  output="$(_check_nix_config nixos)"

  assert_contains "$output" "NixOS configuration testhost-wsl"
  assert_contains "$output" "$DOTFILES_DIR#nixosConfigurations.testhost-wsl.config.system.build.toplevel.drvPath"
  unset -f nix host_config_value is_wsl _check_nix_eval
}

test_doctor_reads_host_config_when_nix_file_eval_is_unavailable() {
  mock_uname Linux
  local os_release="$TEST_TMPDIR/os-release"
  printf 'ID=nixos\n' > "$os_release"
  mkdir -p "$DOTFILES_DIR/config"
  printf '{ username = "quando"; hostName = "fallbackhost"; }\n' > "$DOTFILES_DIR/config/host.nix"
  touch "$DOTFILES_DIR/flake.nix"
  link_valid_core_dotfiles "/nix/store/test-home-files"

  nix() {
    if [[ "$*" == *"--file"* ]]; then
      return 127
    fi
    printf '/nix/store/test-system.drv\n'
  }
  export -f nix

  local output
  output=$(OS_RELEASE="$os_release" doctor 2>&1)

  assert_contains "$output" "NixOS configuration fallbackhost evaluates"
  assert_contains "$output" "Completed checks passed;"
}
