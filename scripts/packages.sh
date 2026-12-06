#!/usr/bin/env bash
set -eo pipefail

if ! declare -F host_config_value >/dev/null; then
  # shellcheck source=scripts/host_config.sh
  source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/host_config.sh"
fi

DEBIAN_PACKAGES=(
  curl git zsh procps file
)

function install_debian {
  info "Installing packages and programs for Debian..."
  if [[ "$DRY" == "false" ]]; then
    _install_native_bootstrap_packages debian
  fi
  _home_manager_switch linux
  success "Finished install for Debian"
}

function _update_flake_inputs {
  if [[ "$DRY" == "true" ]]; then
    _dry_run_nix_managed_switch nix flake update --flake "$DOTFILES_DIR"
    return
  fi

  _ensure_nix
  _run_nix_managed_switch "nix flake update failed" nix flake update --flake "$DOTFILES_DIR"
}

ARCH_PACKAGES=(
  base-devel curl git zsh fuse3
)

function _run_system_package_command {
  if [[ "$DRY" == "true" ]]; then
    info "Would run: $*"
  else
    "$@" || fail "System package upgrade failed: $*"
  fi
}

function upgrade_packages {
  if [[ "$(detect_platform)" == nixos ]]; then
    info "NixOS packages are managed declaratively; use dotfile update"
  else
    upgrade_system_packages
  fi

  if command -v hermes >/dev/null 2>&1; then
    if [[ "$DRY" == "true" ]]; then
      info "Would run: hermes update"
    else
      info "Updating Hermes (its updater may restart Hermes services)..."
      hermes update || fail "Hermes update failed"
      success "Finished updating Hermes"
    fi
  fi
}

function upgrade_system_packages {
  info "Upgrading native system packages..."
  case "$(detect_platform)" in
    omarchy)
      _run_system_package_command omarchy update
      ;;
    arch)
      _run_system_package_command sudo pacman -Syu
      ;;
    debian)
      _run_system_package_command sudo apt-get update
      _run_system_package_command sudo apt-get upgrade -y
      ;;
    mac)
      local brew=brew
      if [[ "$DRY" != "true" ]] && ! brew="$(command -v brew)"; then
        if test -x /opt/homebrew/bin/brew; then
          brew=/opt/homebrew/bin/brew
        elif test -x /usr/local/bin/brew; then
          brew=/usr/local/bin/brew
        else
          fail "Homebrew not found; install Homebrew to upgrade native macOS packages"
        fi
      fi
      _run_system_package_command "$brew" update
      _run_system_package_command "$brew" upgrade --greedy
      ;;
    nixos)
      fail "NixOS packages are managed declaratively; use dotfile update"
      ;;
    unknown)
      fail "Unsupported system: $(uname) (could not detect Linux distro)"
      ;;
  esac
  success "Finished upgrading native system packages"
}

function _install_native_bootstrap_packages {
  local package status installed=true
  case "$1" in
    debian)
      for package in "${DEBIAN_PACKAGES[@]}"; do
        status="$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null)" || { installed=false; break; }
        [[ "$status" == "install ok installed" ]] || { installed=false; break; }
      done
      if [[ "$installed" == true ]]; then
        info "Debian bootstrap packages already installed"
      else
        _run_nix_managed_switch "Failed to install Debian packages" \
          sudo apt install -y "${DEBIAN_PACKAGES[@]}"
      fi
      ;;
    arch)
      if command -v pacman >/dev/null 2>&1 \
        && pacman -Q "${ARCH_PACKAGES[@]}" >/dev/null 2>&1; then
        info "Arch bootstrap packages already installed"
      else
        _run_nix_managed_switch "Failed to install Arch packages" \
          sudo pacman -S --needed --noconfirm "${ARCH_PACKAGES[@]}"
      fi
      ;;
    omarchy)
      if command -v git >/dev/null && command -v curl >/dev/null && command -v xz >/dev/null \
        && [[ -x /usr/bin/zsh ]]; then
        info "Omarchy bootstrap commands already installed"
      else
        _run_nix_managed_switch "Failed to install Omarchy prerequisites" \
          omarchy pkg add git curl xz zsh
      fi
      ;;
    nixos|mac) ;;
  esac
}

function _preflight_arch_service_state_backup {
  [[ "$DRY" == "true" ]] && return
  # Check credential readiness, not permission to bypass the installer's sudo gate.
  sudo -n -v >/dev/null 2>&1 && return
  # The update logger retains the original stderr on FD 7 before piping output.
  if [[ -t 0 ]] && { [[ -t 2 ]] || [[ -n "${DOTFILE_UPDATE_LOG:-}" && -t 7 ]]; }; then
    info "Arch backup-unit setup needs sudo; authenticate to continue the update."
    sudo -v && return
  fi
  fail "Arch backup-unit setup needs sudo before activation. In a local terminal, run sudo -v and rerun dotfile update in that same terminal. Any existing pending update state is preserved."
}

function _install_arch_service_state_backup {
  local installer="$DOTFILES_DIR/config/arch-server/service-state-backup/install.sh"
  if [[ "$DRY" == "true" ]]; then
    info "Would install Arch server service-state backup units"
    return
  fi
  sudo bash "$installer" || fail "Failed to install Arch server service-state backup units"
}

function install_omarchy {
  info "Installing user tools for Omarchy..."
  if [[ "$DRY" == "false" ]]; then
    _install_native_bootstrap_packages omarchy
  fi
  DOTFILE_FLAKE_REF="path:$DOTFILES_DIR" _home_manager_switch omarchy
  success "Finished install for Omarchy"
}

function install_arch {
  info "Installing packages and programs for Arch Linux..."
  if [[ "$DRY" == "false" ]]; then
    _install_native_bootstrap_packages arch
  fi
  _home_manager_switch arch-server
  _install_arch_service_state_backup
  success "Finished install for Arch Linux"
}

function _load_nix_profile {
  local profile status
  for profile in \
    /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh \
    /nix/var/nix/profiles/default/etc/profile.d/nix.sh \
    "$HOME/.nix-profile/etc/profile.d/nix.sh"; do
    # shellcheck disable=SC1090
    if [[ -f "$profile" ]]; then
      status=0
      case $- in
        *u*)
          set +u
          source "$profile" || status=$?
          set -u
          ;;
        *)
          source "$profile" || status=$?
          ;;
      esac
      (( status == 0 )) || return "$status"
    fi
  done
}

# Parse fixed-format pin data before Python, jq, or Nix is available.
# Do not source the data or accept environment overrides.
function _read_nix_installer_pins {
  local file="$1" version linux darwin extra=''
  [[ -f "$file" ]] || return 1
  {
    IFS= read -r version && IFS= read -r linux && IFS= read -r darwin || return 1
    if IFS= read -r extra || [[ -n "$extra" ]]; then return 1; fi
  } < "$file" || return 1
  [[ "$version" =~ ^version=[0-9]+\.[0-9]+\.[0-9]+$ \
    && "$linux" =~ ^x86_64-linux=[0-9a-f]{64}$ \
    && "$darwin" =~ ^aarch64-darwin=[0-9a-f]{64}$ ]] || return 1
  NIX_BOOTSTRAP_VERSION="${version#*=}"
  NIX_INSTALLER_X86_64_LINUX_SHA256="${linux#*=}"
  NIX_INSTALLER_AARCH64_DARWIN_SHA256="${darwin#*=}"
}

function _nix_installer_target {
  case "$(uname -s):$(uname -m)" in
    Linux:x86_64) printf 'x86_64-linux\n' ;;
    Darwin:arm64|Darwin:aarch64) printf 'aarch64-darwin\n' ;;
    *) return 1 ;;
  esac
}

function _nix_installer_sha256 {
  case "$1" in
    x86_64-linux) printf '%s\n' "$NIX_INSTALLER_X86_64_LINUX_SHA256" ;;
    aarch64-darwin) printf '%s\n' "$NIX_INSTALLER_AARCH64_DARWIN_SHA256" ;;
    *) return 1 ;;
  esac
}

function _nix_installer_url {
  printf 'https://releases.nixos.org/nix/nix-%s/nix-%s-%s.tar.xz\n' \
    "$NIX_BOOTSTRAP_VERSION" "$NIX_BOOTSTRAP_VERSION" "$1"
}

function _download_nix_installer {
  local target="$1" output="$2"
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --location --silent --show-error \
    --connect-timeout 15 --max-time 300 --max-filesize 268435456 \
    "$(_nix_installer_url "$target")" --output "$output"
}

function _file_sha256 {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    return 1
  fi
}

function _install_nix {
  local NIX_BOOTSTRAP_VERSION NIX_INSTALLER_X86_64_LINUX_SHA256 NIX_INSTALLER_AARCH64_DARWIN_SHA256
  _read_nix_installer_pins "$DOTFILES_DIR/packages/nix-installer-pins.txt" \
    || fail "Invalid or missing Nix installer pins"
  if [[ "$DRY" == "true" ]]; then
    info "Would install upstream Nix $NIX_BOOTSTRAP_VERSION (multi-user)"
    return
  fi
  local target expected actual tmp_dir archive
  info "Installing upstream Nix $NIX_BOOTSTRAP_VERSION..."
  target="$(_nix_installer_target)" \
    || fail "Unsupported Nix installer platform: $(uname -s) $(uname -m)"
  expected="$(_nix_installer_sha256 "$target")" \
    || fail "Missing Nix installer checksum for $target"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || fail "Invalid Nix installer checksum for $target"
  tmp_dir="$(mktemp -d)" || fail "Failed to create Nix installer temp directory"
  archive="$tmp_dir/nix.tar.xz"
  if ! _download_nix_installer "$target" "$archive"; then
    rm -rf "$tmp_dir"
    fail "Failed to download Nix installer archive"
  fi
  if ! actual="$(_file_sha256 "$archive")"; then
    rm -rf "$tmp_dir"
    fail "Failed to hash Nix installer archive"
  fi
  if [[ "$actual" != "$expected" ]]; then
    rm -rf "$tmp_dir"
    fail "Nix installer checksum mismatch for $target"
  fi
  if ! tar -xJf "$archive" -C "$tmp_dir"; then
    rm -rf "$tmp_dir"
    fail "Failed to extract Nix installer archive"
  fi
  # The official installer does not enable the flake bootstrap's features.
  if ! printf 'extra-experimental-features = nix-command flakes\n' > "$tmp_dir/nix.conf"; then
    rm -rf "$tmp_dir"
    fail "Failed to prepare Nix bootstrap configuration"
  fi
  if ! sh "$tmp_dir/nix-$NIX_BOOTSTRAP_VERSION-$target/install" \
    --daemon --yes --no-channel-add --nix-extra-conf-file "$tmp_dir/nix.conf"; then
    rm -rf "$tmp_dir"
    fail "Failed to install upstream Nix"
  fi
  rm -rf "$tmp_dir"
}

function _ensure_nix {
  _load_nix_profile
  if ! command -v nix >/dev/null 2>&1; then
    _install_nix
    _load_nix_profile
  fi
}

function _refresh_managed_path {
  local dir user_name
  user_name="${USER:-$(id -un)}"
  for dir in \
    "$HOME/.local/bin" \
    /run/current-system/sw/bin \
    "/etc/profiles/per-user/$user_name/bin" \
    "$HOME/.nix-profile/bin" \
    "${XDG_STATE_HOME:-$HOME/.local/state}/nix/profile/bin"; do
    [[ -d "$dir" && ":$PATH:" != *":$dir:"* ]] && PATH="$dir:$PATH"
  done
  export PATH
}

function _home_manager_switch {
  local profile="${1:-linux}" target
  if [[ "$DRY" == "true" ]]; then
    target="$(_linux_home_manager_target "$profile")"
    _dry_run_nix_managed_switch home-manager switch --flake "$target"
    return
  fi

  _ensure_nix
  target="$(_linux_home_manager_target "$profile")"
  if command -v home-manager >/dev/null 2>&1; then
    _run_nix_managed_switch "home-manager switch failed" \
      home-manager switch --flake "$target"
  else
    _run_nix_managed_switch "home-manager bootstrap switch failed" \
      nix run "$DOTFILES_DIR#home-manager" -- switch --flake "$target"
  fi
  _refresh_managed_path
}

function _linux_home_manager_target {
  local profile="${1:-linux}" username
  username="$(host_config_value username)" \
    || fail "Failed to resolve Linux Home Manager username"
  echo "${DOTFILE_FLAKE_REF:-$DOTFILES_DIR}#${username}@${profile}"
}

function _nixos_flake_target {
  local host_name
  host_name="$(host_config_value hostName)" \
    || fail "Failed to resolve NixOS host name"
  is_wsl && host_name="${host_name}-wsl"
  echo "${DOTFILE_FLAKE_REF:-$DOTFILES_DIR}#$host_name"
}

function _dry_run_nix_managed_switch {
  info "Would run: $*"
}

function _run_nix_managed_switch {
  local fail_message="$1"
  shift
  "$@" || fail "$fail_message"
}

function _darwin_rebuild_switch {
  local target
  target="${DOTFILE_FLAKE_REF:-$DOTFILES_DIR}#mac"
  # Bootstrap the signed cache before config/darwin.nix activates it permanently.
  # Keep these values aligned with that module (checked by test_mac_install.sh).
  local cache_options=(
    --option extra-substituters https://quando-dotfiles.cachix.org
    --option extra-trusted-public-keys quando-dotfiles.cachix.org-1:i6zSDlDRojslWeg2UgGcS25jpOs/km8ctjWABaN1h3Y=
  )
  if [[ "$DRY" == "true" ]]; then
    _dry_run_nix_managed_switch sudo HOME=/var/root darwin-rebuild switch --flake "$target" "${cache_options[@]}"
    return
  fi

  _ensure_nix
  if command -v darwin-rebuild >/dev/null 2>&1; then
    _run_nix_managed_switch "darwin-rebuild switch failed" \
      sudo HOME=/var/root darwin-rebuild switch --flake "$target" "${cache_options[@]}"
  else
    _run_nix_managed_switch "nix-darwin bootstrap switch failed" \
      sudo HOME=/var/root nix run "$DOTFILES_DIR#darwin-rebuild" -- switch --flake "$target" "${cache_options[@]}"
  fi
  _refresh_managed_path
}

function install_mac {
  info "Installing packages and programs for Mac..."
  _darwin_rebuild_switch
  success "Finished install for Mac"
}

# Apply account settings only after Home Manager has written the Zsh config.
function _configure_omarchy_login {
  local zsh_path=/usr/bin/zsh username account linger
  if [[ "$DRY" == true ]]; then
    info "Would enable lingering for Rex and set the Omarchy login shell to $zsh_path"
    return 0
  fi

  username="$(id -un)" || fail "Cannot determine the Omarchy login user"
  linger="$(loginctl show-user "$username" --property=Linger --value)" \
    || fail "Cannot check lingering for $username"
  if [[ "$linger" != yes ]]; then
    loginctl enable-linger "$username" || fail "Failed to enable lingering for $username"
  fi
  success "Lingering enabled for $username"

  account="$(getent passwd "$username")" || fail "Cannot read login shell for $username"
  if [[ "${account##*:}" == "$zsh_path" ]]; then
    success "Zsh is already the login shell"
    return 0
  fi

  _set_omarchy_login_shell "$username" "$zsh_path"
  success "Login shell changed to Zsh; log in again to use it"
}

function _set_omarchy_login_shell {
  local username="$1" zsh_path="$2"
  [[ -x "$zsh_path" ]] && grep -Fxq "$zsh_path" /etc/shells \
    || fail "Omarchy needs the system Zsh installed and listed in /etc/shells"
  if [[ -t 0 ]] && { [[ -t 2 ]] || [[ -n "${DOTFILE_UPDATE_LOG:-}" && -t 7 ]]; }; then
    chsh -s "$zsh_path" || fail "Failed to set the login shell to Zsh"
  else
    local cmd=(/usr/bin/usermod --shell "$zsh_path" "$username")
    omarchy-shell -q omarchy.polkit expect "${cmd[*]}" "Dotfiles needs permission to set Zsh as your login shell" || true
    pkexec "${cmd[@]}" || fail "Failed to set the login shell to Zsh; rerun dotfile packages in a local terminal"
  fi
}

function set_zsh_default {
  local platform
  platform="$(detect_platform)"
  case "$platform" in
    omarchy)
      _configure_omarchy_login
      return
      ;;
    nixos|mac)
      info "Shell is managed declaratively on $platform; skipping chsh"
      return 0
      ;;
  esac
  if [[ "$DRY" == true ]]; then
    info "Would change default shell to zsh if installed and not already configured"
    return 0
  fi

  local zsh_path
  zsh_path="$(command -v zsh || true)"
  if [[ -z "$zsh_path" ]]; then
    warn "zsh not installed; default shell unchanged"
  elif [[ "${SHELL:-}" == "$zsh_path" || "$(basename "${SHELL:-}")" == zsh ]]; then
    success "zsh is already the default shell"
  else
    info "Changing default shell to zsh..."
    chsh -s "$zsh_path" || fail "Failed to change default shell to zsh"
    success "Default shell changed to zsh; log in again to use it"
  fi
}

function _nixos_rebuild_switch {
  local target configured_user current_user distro
  target="$(_nixos_flake_target)"

  if [[ "$DRY" == "true" ]]; then
    _dry_run_nix_managed_switch sudo nixos-rebuild switch --flake "$target"
    return
  fi

  if is_wsl; then
    configured_user="$(host_config_value username)" \
      || fail "Failed to resolve NixOS username"
    current_user="$(id -un)"
    if [[ "$current_user" != "$configured_user" ]]; then
      _run_nix_managed_switch "nixos-rebuild boot failed" sudo nixos-rebuild boot --flake "$target"
      NIXOS_WSL_RESTART_REQUIRED=true
      distro="${WSL_DISTRO_NAME:-NixOS}"
      info "NixOS-WSL user change to $configured_user is staged; user tools were not synced"
      info "Exit WSL, then run in PowerShell: wsl -t $distro; wsl -d $distro --user root exit; wsl -t $distro"
      info "Reopen WSL, move this checkout to /home/$configured_user/dotfiles, and rerun dotfile packages"
      return
    fi
  fi

  _run_nix_managed_switch "nixos-rebuild switch failed" sudo nixos-rebuild switch --flake "$target"

  if [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] && command -v hyprctl >/dev/null 2>&1; then
    hyprctl reload >/dev/null
  fi
}

# Reprovision NixOS from this repo's flake. System packages come from the
# rebuild; user config and shared AI skills come from Home Manager.
# Usage: install_nixos
function install_nixos {
  info "Installing packages for NixOS..."
  _nixos_rebuild_switch
  [[ "${NIXOS_WSL_RESTART_REQUIRED:-false}" == "true" ]] && return
  success "Finished install for NixOS"
}

function _sync_neovim {
  NEOVIM_SYNC_ERROR=
  if [ "$DRY" = true ]; then
    info "Would restore Neovim plugins and tools"
    return
  fi

  info "Restoring Neovim plugins and tools..."
  local output

  if output="$(DOTFILE_NVIM_SYNC=0 nvim --headless "+lua require('config.sync').report_current()" +qa 2>&1)" \
    && [[ "$output" == *RAW_NEOVIM_SYNC_CURRENT* ]]; then
    info "Neovim plugins and tools already current"
    return
  fi

  if ! output="$(DOTFILE_NVIM_SYNC=1 nvim --headless "+lua require('config.sync').restore_runtime(true)" +qa 2>&1)"; then
    NEOVIM_SYNC_ERROR="Neovim plugin or tool sync failed:\n$output"
    return 1
  fi
  if [[ "$output" != *RAW_NEOVIM_SYNC_OK* ]]; then
    NEOVIM_SYNC_ERROR="Neovim plugin or tool sync did not complete:\n$output"
    return 1
  fi
}

function _update_pi_extensions {
  if [[ "$DRY" == "true" ]]; then
    info "Would update Pi extensions"
  else
    pi update --extensions || fail "Failed to update Pi extensions"
  fi
}

function _update_packages_scope {
  local scope="$1" platform refresh marker label suffix pending_args=()
  if [[ "$scope" == ai ]]; then
    refresh=_refresh_ai_dependency_set marker=ai label="AI dependency" suffix="AI update" pending_args=(ai)
    info "Updating AI tools and configs..."
  else
    refresh=_refresh_all_dependency_set marker=full label=Dependency suffix=update
    info "Updating packages..."
  fi
  platform="$(detect_platform)"
  case "$platform" in
    nixos|debian|arch|omarchy|mac) ;;
    unknown) fail "Unsupported system: $(uname) (could not detect Linux distro)" ;;
  esac
  if [[ "$platform" == arch && "$scope" != ai ]]; then
    _preflight_arch_service_state_backup
  fi
  [[ "$DRY" == "true" ]] || _begin_dependency_update

  if [[ "$DRY" == "true" ]]; then
    "$refresh"
    _validate_dependency_update "$scope"
  elif _dependency_update_markers_conflict; then
    fail "Conflicting pending dependency updates require manual review"
  elif _dependency_update_pending "${pending_args[@]}"; then
    _validate_pending_dependency_update "${pending_args[@]}"
    info "Resuming validated $label update"
  else
    _require_clean_dependency_tree
    _require_published_dependency_pins
    _refresh_dependency_set "$refresh" "$scope" \
      || fail "$label refresh failed; working tree was not changed"
    _write_dependency_update_marker "$marker" "$DEPENDENCY_UPDATE_FINGERPRINT" \
      || fail "Failed to record validated $label update"
  fi
  _approve_dependency_update
  [[ "$DRY" == "true" ]] || _validate_pending_dependency_update "${pending_args[@]}"
  if [[ "$scope" != ai && "$DRY" == "false" ]]; then
    _install_native_bootstrap_packages "$platform"
  fi
  if [[ "$platform" == arch && "$scope" != ai ]]; then
    _preflight_arch_service_state_backup
  fi
  case "$platform" in
    nixos)   DOTFILE_FLAKE_REF="path:$DOTFILES_DIR" _nixos_rebuild_switch ;;
    debian|arch|omarchy)
      DOTFILE_FLAKE_REF="path:$DOTFILES_DIR" _home_manager_switch "$(standalone_home_profile "$platform")" ;;
    mac)     DOTFILE_FLAKE_REF="path:$DOTFILES_DIR" _darwin_rebuild_switch ;;
  esac
  if [[ "$scope" != ai ]]; then
    case "$platform" in
      arch) _install_arch_service_state_backup ;;
      omarchy) _configure_omarchy_login ;;
    esac
  fi
  _update_pi_extensions
  local neovim_sync_error=
  [[ "$scope" == ai ]] || _sync_neovim || neovim_sync_error="$NEOVIM_SYNC_ERROR"
  [ -z "$neovim_sync_error" ] || fail "$neovim_sync_error"
  _publish_dependency_update "$scope"
  _finish_dependency_update "${pending_args[@]}"
  [[ "$DRY" == "true" ]] || _end_dependency_update \
    || fail "Failed to release dependency update lock"
  success "Finished $suffix"
}

function update_ai { _update_packages_scope ai; }

function update_packages { _update_packages_scope full; }

function install_packages {
  _require_published_dependency_pins
  info "Installing packages..."
  local platform
  platform="$(detect_platform)"
  case "$platform" in
    nixos)   install_nixos ;;
    debian)  install_debian ;;
    arch)    install_arch ;;
    omarchy) install_omarchy ;;
    mac)     install_mac ;;
    unknown) fail "Unsupported system: $(uname) (could not detect Linux distro)" ;;
  esac

  [[ "${NIXOS_WSL_RESTART_REQUIRED:-false}" == "true" ]] && return
  set_zsh_default
  _sync_neovim || fail "$NEOVIM_SYNC_ERROR"
  success "Finished install"
}
