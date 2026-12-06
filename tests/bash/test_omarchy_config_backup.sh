#!/usr/bin/env bash

setup() {
  local root
  root=$(mktemp -d)
  export HOME="$root" XDG_STATE_HOME="$root/state"
  printf '{"pins":"tracked"}\n' > "$HOME/seed.json"
}

teardown() { rm -rf -- "$HOME"; }

mark_omarchy_takeover() {
  mkdir -p "$XDG_STATE_HOME/dotfiles" "$HOME/config/nvim"
  printf '%s\0%s\0' "$HOME/config" "$HOME/data" > "$XDG_STATE_HOME/dotfiles/omarchy-takeover-complete"
  local relative
  for relative in init.lua lua mason-tools.json .gitignore stylua.toml; do
    ln -s "/nix/store/example-home-manager-files/.config/nvim/$relative" "$HOME/config/nvim/$relative"
  done
}

run_backup() {
  bash "$REPO_DIR/scripts/backup_omarchy_configs.sh" "$HOME/config" "$HOME/data" "$HOME/seed.json"
}

test_omarchy_config_backup_preserves_native_files_and_agent_link() {
  local relative dest
  for relative in ghostty/config git/config jj/config.toml lazygit/config.yml tmux/tmux.conf starship.toml nvim/plugin/native.lua; do
    mkdir -p "$(dirname "$HOME/config/$relative")"
    printf '%s\n' "$relative" > "$HOME/config/$relative"
  done
  mkdir -p "$HOME/.agents" "$HOME/.pi/agent" "$HOME/.ssh" "$HOME/data/nvim/"{lazy,mason,site}
  printf 'native ssh config\n' > "$HOME/.ssh/config"
  printf 'native instructions\n' > "$HOME/.agents/AGENTS.md"
  ln -s "$HOME/.agents/AGENTS.md" "$HOME/.pi/agent/AGENTS.md"
  touch "$HOME/data/nvim/lazy/plugin" "$HOME/data/nvim/mason/tool" "$HOME/data/nvim/site/keep"

  run_backup

  local backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  assert_equals 1 "${#backups[@]}"
  dest="${backups[0]}"
  for relative in ghostty/config git/config jj/config.toml lazygit/config.yml tmux/tmux.conf starship.toml nvim/plugin/native.lua; do
    assert_equals "$relative" "$(<"$dest/config/$relative")"
    [[ ! -e "$HOME/config/$relative" ]] || echo "  not moved: $relative" >> "$ERROR_FILE"
  done
  assert_equals 'native ssh config' "$(<"$dest/ssh/config")"
  [[ ! -e "$HOME/.ssh/config" ]] || echo '  ssh config was not moved' >> "$ERROR_FILE"
  assert_file_exists "$dest/data/nvim/lazy/plugin"
  assert_file_exists "$dest/data/nvim/mason/tool"
  assert_file_exists "$HOME/data/nvim/site/keep"
  assert_symlink "$dest/pi/agent/AGENTS.md" "$HOME/.agents/AGENTS.md"
  assert_equals 'native instructions' "$(<"$dest/agents/AGENTS.md")"
  [[ ! -e "$HOME/.agents/AGENTS.md" ]] || echo '  shared instructions were not moved' >> "$ERROR_FILE"
}

test_omarchy_config_backup_skips_already_managed_links() {
  mark_omarchy_takeover
  mkdir -p "$HOME/config/"{nvim,ghostty,jj} "$HOME/data/nvim/lazy" "$HOME/.ssh"
  ln -s /nix/store/example-home-manager-files/.config/ghostty/config "$HOME/config/ghostty/config"
  ln -s /nix/store/example-home-manager-files/.config/jj/config.toml "$HOME/config/jj/config.toml"
  ln -s /nix/store/example-home-manager-files/.ssh/config "$HOME/.ssh/config"
  mkdir -p "$HOME/.agents"
  ln -s /nix/store/example-home-manager-files/.agents/AGENTS.md "$HOME/.agents/AGENTS.md"
  touch "$HOME/data/nvim/lazy/plugin"
  run_backup
  assert_symlink "$HOME/config/ghostty/config" /nix/store/example-home-manager-files/.config/ghostty/config
  assert_symlink "$HOME/config/jj/config.toml" /nix/store/example-home-manager-files/.config/jj/config.toml
  assert_symlink "$HOME/.ssh/config" /nix/store/example-home-manager-files/.ssh/config
  assert_file_exists "$HOME/data/nvim/lazy/plugin"
  local backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  [[ ! -e "${backups[0]}" ]] || echo '  unexpected backup created' >> "$ERROR_FILE"
}

# The approved takeover must preserve a locally replaced Neovim target.
test_omarchy_config_backup_preserves_replaced_managed_nvim_target() {
  mark_omarchy_takeover
  mkdir -p "$HOME/config/nvim" "$HOME/data/nvim/lazy"
  rm "$HOME/config/nvim/stylua.toml"
  printf 'local settings\n' > "$HOME/config/nvim/stylua.toml"
  touch "$HOME/data/nvim/lazy/plugin"

  run_backup

  local backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  assert_equals 1 "${#backups[@]}"
  assert_equals 'local settings' "$(<"${backups[0]}/config/nvim/stylua.toml")"
  assert_symlink "$HOME/config/nvim/init.lua" /nix/store/example-home-manager-files/.config/nvim/init.lua
  assert_file_exists "$HOME/data/nvim/lazy/plugin"
}

# The Omarchy takeover preserves divergent locks without backing up equal ones.
test_omarchy_backup_preserves_only_divergent_runtime_lock() {
  mark_omarchy_takeover
  mkdir -p "$HOME/config/nvim"
  cp "$HOME/seed.json" "$HOME/config/nvim/lazy-lock.json"
  run_backup
  local before=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  [[ ! -e "${before[0]}" ]] || echo '  unchanged lock created a backup' >> "$ERROR_FILE"
  printf '{"pins":"local"}\n' > "$HOME/config/nvim/lazy-lock.json"
  run_backup
  local backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  assert_equals 1 "${#backups[@]}"
  assert_equals '{"pins":"local"}' "$(<"${backups[0]}/config/nvim/lazy-lock.json")"
}

# The Omarchy takeover keeps installed data when only init.lua is replaced.
test_omarchy_backup_keeps_managed_data_when_init_replaced() {
  mark_omarchy_takeover
  mkdir -p "$HOME/config/nvim" "$HOME/data/nvim/"{lazy,mason}
  rm "$HOME/config/nvim/init.lua"
  printf 'local init\n' > "$HOME/config/nvim/init.lua"
  touch "$HOME/data/nvim/lazy/plugin" "$HOME/data/nvim/mason/tool"
  run_backup
  local backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  assert_equals 1 "${#backups[@]}"
  assert_equals 'local init' "$(<"${backups[0]}/config/nvim/init.lua")"
  assert_symlink "$HOME/config/nvim/lua" /nix/store/example-home-manager-files/.config/nvim/lua
  assert_file_exists "$HOME/data/nvim/lazy/plugin"
  assert_file_exists "$HOME/data/nvim/mason/tool"
}

# The Omarchy takeover must ensure a generic-profile link does not prove an Omarchy takeover completed.
test_omarchy_backup_refuses_ambiguous_mixed_profile() {
  mkdir -p "$HOME/config/nvim/plugin" "$HOME/data/nvim/"{lazy,mason}
  printf 'native init\n' > "$HOME/config/nvim/init.lua"
  printf 'native plugin\n' > "$HOME/config/nvim/plugin/native.lua"
  ln -s /nix/store/example-home-manager-files/.config/nvim/.gitignore "$HOME/config/nvim/.gitignore"
  touch "$HOME/data/nvim/lazy/plugin" "$HOME/data/nvim/mason/tool"
  if run_backup; then echo '  ambiguous takeover was not refused' >> "$ERROR_FILE"; fi
  assert_file_exists "$HOME/config/nvim/plugin/native.lua"
  assert_file_exists "$HOME/data/nvim/lazy/plugin"
  assert_file_exists "$HOME/data/nvim/mason/tool"
  assert_equals 'native init' "$(<"$HOME/config/nvim/init.lua")"
}

# The Omarchy takeover must ensure lock occupants that the seeder will replace must never be read.
test_omarchy_backup_preserves_symlink_lock_even_if_contents_match() {
  mark_omarchy_takeover
  mkdir -p "$HOME/config/nvim"
  ln -s "$HOME/seed.json" "$HOME/config/nvim/lazy-lock.json"
  run_backup
  local backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  assert_equals 1 "${#backups[@]}"
  assert_symlink "${backups[0]}/config/nvim/lazy-lock.json" "$HOME/seed.json"
}

test_omarchy_backup_preserves_fifo_lock_without_reading() {
  mark_omarchy_takeover
  mkdir -p "$HOME/config/nvim"
  mkfifo "$HOME/config/nvim/lazy-lock.json"
  if ! python3 -c 'import os, signal, subprocess, sys
process = subprocess.Popen(sys.argv[1:], start_new_session=True)
try:
    sys.exit(process.wait(timeout=2))
except subprocess.TimeoutExpired:
    os.killpg(process.pid, signal.SIGKILL)
    process.wait()
    sys.exit(124)' bash "$REPO_DIR/scripts/backup_omarchy_configs.sh" "$HOME/config" "$HOME/data" "$HOME/seed.json"; then
    echo '  FIFO backup failed or blocked' >> "$ERROR_FILE"
  fi
  local backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  [[ -p "${backups[0]}/config/nvim/lazy-lock.json" ]] || echo '  FIFO was not preserved' >> "$ERROR_FILE"
}

# A marker for different XDG homes must not authorize a native takeover.
test_omarchy_backup_refuses_marker_for_other_homes() {
  mark_omarchy_takeover
  mkdir -p "$HOME/config/nvim/plugin" "$HOME/data/nvim/lazy"
  printf 'native plugin\n' > "$HOME/config/nvim/plugin/native.lua"
  printf 'native data\n' > "$HOME/data/nvim/lazy/plugin"
  printf '%s\0%s\0' "$HOME/old-config" "$HOME/old-data" > "$XDG_STATE_HOME/dotfiles/omarchy-takeover-complete"
  if run_backup; then echo '  marker for other homes was accepted' >> "$ERROR_FILE"; fi
  assert_file_exists "$HOME/config/nvim/plugin/native.lua"
  assert_file_exists "$HOME/data/nvim/lazy/plugin"
}

# A marker alone cannot authorize a new native tree at the same homes.
test_omarchy_backup_refuses_marker_for_replaced_tree() {
  mark_omarchy_takeover
  rm -rf "$HOME/config/nvim"
  mkdir -p "$HOME/config/nvim/plugin" "$HOME/data/nvim/lazy"
  printf 'native plugin\n' > "$HOME/config/nvim/plugin/native.lua"
  printf 'native data\n' > "$HOME/data/nvim/lazy/plugin"
  if run_backup; then echo '  marker for replaced tree was accepted' >> "$ERROR_FILE"; fi
  assert_file_exists "$HOME/config/nvim/plugin/native.lua"
  assert_file_exists "$HOME/data/nvim/lazy/plugin"
}

# Home Manager dry runs must not replace a divergent lock or create backup state.
test_nvim_lock_seed_dry_run_preserves_existing_file() {
  mkdir -p "$HOME/config/nvim"
  printf '{"pins":"local"}\n' > "$HOME/config/nvim/lazy-lock.json"
  DRY_RUN=1 bash "$REPO_DIR/scripts/seed_nvim_lock.sh" "$HOME/seed.json" "$HOME/config/nvim/lazy-lock.json" || echo '  dry-run seed failed' >> "$ERROR_FILE"
  assert_equals '{"pins":"local"}' "$(<"$HOME/config/nvim/lazy-lock.json")"
  [[ ! -e "$XDG_STATE_HOME" ]] || echo '  dry-run seed created state' >> "$ERROR_FILE"
}

# A marker is written only after all five managed targets belong to one tree.
test_omarchy_takeover_marker_binds_completed_homes() {
  mark_omarchy_takeover
  rm "$XDG_STATE_HOME/dotfiles/omarchy-takeover-complete"
  rm "$HOME/config/nvim/init.lua"
  if bash "$REPO_DIR/scripts/backup_omarchy_configs.sh" "$HOME/config" "$HOME/data" "$HOME/seed.json" --mark; then
    echo '  incomplete takeover was marked' >> "$ERROR_FILE"
  fi
  [[ ! -e "$XDG_STATE_HOME/dotfiles/omarchy-takeover-complete" ]] || echo '  marker was created prematurely' >> "$ERROR_FILE"
  ln -s /nix/store/example-home-manager-files/.config/nvim/init.lua "$HOME/config/nvim/init.lua"
  bash "$REPO_DIR/scripts/backup_omarchy_configs.sh" "$HOME/config" "$HOME/data" "$HOME/seed.json" --mark
  cmp -s "$XDG_STATE_HOME/dotfiles/omarchy-takeover-complete" <(printf '%s\0%s\0' "$HOME/config" "$HOME/data") || echo '  marker homes differ' >> "$ERROR_FILE"
}

test_nvim_lock_seed_live_installs_tracked_lock() {
  mkdir -p "$HOME/config/nvim"
  printf '{"pins":"local"}\n' > "$HOME/config/nvim/lazy-lock.json"
  bash "$REPO_DIR/scripts/seed_nvim_lock.sh" "$HOME/seed.json" "$HOME/config/nvim/lazy-lock.json"
  assert_equals '{"pins":"tracked"}' "$(<"$HOME/config/nvim/lazy-lock.json")"
}

setup_legacy_generation() {
  local files_root="${1:-/nix/store/example-home-manager-files}"
  local cfg="${2:-$HOME/config}"
  local dat="${3:-$HOME/data}"
  local include_mark="${4:-false}"
  local gen="$HOME/fake-generation"
  rm -rf -- "$gen"
  mkdir -p "$gen" "$XDG_STATE_HOME/home-manager/gcroots"
  ln -sfn "$files_root" "$gen/home-files"
  {
    printf '_iNote "Activating %%s" "backupOmarchyConfigs"\n'
    printf 'run /nix/store/bash/bin/bash /nix/store/abc-backup_omarchy_configs.sh \\\n'
    printf '  %s %s\n' "$cfg" "$dat"
    if [[ "$include_mark" == true ]]; then
      printf '_iNote "Activating %%s" "markOmarchyTakeover"\n'
    fi
  } > "$gen/activate"
  ln -sfn "$gen" "$XDG_STATE_HOME/home-manager/gcroots/current-home"
}

# Pre-marker Omarchy hosts with a clean managed tree matching current-home upgrade cleanly.
test_omarchy_backup_accepts_verified_pre_marker_generation() {
  mark_omarchy_takeover
  rm "$XDG_STATE_HOME/dotfiles/omarchy-takeover-complete"
  mkdir -p "$HOME/data/nvim/"{lazy,mason}
  touch "$HOME/data/nvim/lazy/plugin" "$HOME/data/nvim/mason/tool"
  cp "$HOME/seed.json" "$HOME/config/nvim/lazy-lock.json"
  setup_legacy_generation

  run_backup

  local backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  [[ ! -e "${backups[0]}" ]] || echo '  unexpected backup created for matching legacy lock' >> "$ERROR_FILE"
  assert_symlink "$HOME/config/nvim/init.lua" /nix/store/example-home-manager-files/.config/nvim/init.lua
  assert_file_exists "$HOME/data/nvim/lazy/plugin"
  assert_file_exists "$HOME/data/nvim/mason/tool"

  printf '{"pins":"local"}\n' > "$HOME/config/nvim/lazy-lock.json"
  run_backup
  backups=("$XDG_STATE_HOME/dotfiles/omarchy-configs."*)
  assert_equals 1 "${#backups[@]}"
  assert_equals '{"pins":"local"}' "$(<"${backups[0]}/config/nvim/lazy-lock.json")"
  assert_file_exists "$HOME/data/nvim/lazy/plugin"
  assert_file_exists "$HOME/data/nvim/mason/tool"
}

# Unmarked hosts are still refused if post-marker, foreign, mismatched, or dirty.
test_omarchy_backup_refuses_unverified_unmarked_generations() {
  mark_omarchy_takeover
  rm "$XDG_STATE_HOME/dotfiles/omarchy-takeover-complete"
  mkdir -p "$HOME/data/nvim/lazy"
  touch "$HOME/data/nvim/lazy/plugin"

  # Post-marker generation whose marker was deleted must be refused.
  setup_legacy_generation /nix/store/example-home-manager-files "$HOME/config" "$HOME/data" true
  if run_backup; then echo '  post-marker generation without marker was accepted' >> "$ERROR_FILE"; fi

  # Legacy generation for different XDG homes must be refused.
  setup_legacy_generation /nix/store/example-home-manager-files "$HOME/other-config" "$HOME/other-data" false
  if run_backup; then echo '  legacy generation for other homes was accepted' >> "$ERROR_FILE"; fi

  # Legacy generation whose home-files differs from the active symlinks must be refused.
  setup_legacy_generation /nix/store/different-home-manager-files "$HOME/config" "$HOME/data" false
  if run_backup; then echo '  legacy generation with mismatched store root was accepted' >> "$ERROR_FILE"; fi

  # Legacy generation with leftover native files alongside managed symlinks must be refused.
  setup_legacy_generation /nix/store/example-home-manager-files "$HOME/config" "$HOME/data" false
  mkdir -p "$HOME/config/nvim/plugin"
  printf 'native\n' > "$HOME/config/nvim/plugin/native.lua"
  if run_backup; then echo '  legacy generation with extra native files was accepted' >> "$ERROR_FILE"; fi

  assert_file_exists "$HOME/data/nvim/lazy/plugin"
  assert_file_exists "$HOME/config/nvim/plugin/native.lua"
}
