#!/usr/bin/env bash
# Platform detection helpers. Source after utils.sh.
set -eo pipefail

is_mac() { [[ "$(uname)" == "Darwin" ]]; }
is_linux() { [[ "$(uname)" == "Linux" ]]; }
is_wsl() {
  local kernel_release="${KERNEL_RELEASE_FILE:-/proc/sys/kernel/osrelease}"
  is_linux && { [[ -n "${WSL_DISTRO_NAME:-}" ]] || grep -qi microsoft "$kernel_release" 2>/dev/null; }
}

# Print one of: nixos, debian, arch, omarchy, mac, unknown
detect_platform() {
  if is_mac; then
    echo "mac"
    return
  fi
  local os_release="${OS_RELEASE:-/etc/os-release}"
  if is_linux && [[ -f "$os_release" ]]; then
    # shellcheck disable=SC1091
    local ID="" ID_LIKE=""
    # shellcheck disable=SC1091
    . "$os_release"
    if [[ "${ID:-}" == "nixos" ]]; then
      echo "nixos"
      return
    fi
    if [[ "${ID:-}" == "debian" || "${ID_LIKE:-}" == *debian* ]]; then
      echo "debian"
      return
    fi
    if [[ "$ID" == omarchy ]]; then
      echo "omarchy"
      return
    fi
    if [[ "${ID:-}" == "arch" || "${ID_LIKE:-}" == *arch* ]]; then
      echo "arch"
      return
    fi
  fi
  echo "unknown"
}

is_home_manager_platform() {
  case "${1:-$(detect_platform)}" in
    arch|debian|omarchy|nixos|mac) return 0 ;;
    *) return 1 ;;
  esac
}

# Standalone Linux activation targets, shared by setup, update and diagnostics.
standalone_home_profile() {
  case "$1" in
    debian) echo linux ;;
    arch) echo arch-server ;;
    omarchy) echo omarchy ;;
    *) return 1 ;;
  esac
}

# Resolve a symlink one level to an absolute path. Single-level on purpose:
# macOS's `readlink -f` follows parent-dir symlinks too (e.g. /tmp →
# /private/tmp), which breaks $HOME-prefix matching when callers compare the
# resolved path back against $HOME. This keeps the literal target the caller
# wrote with `ln -s`.
# Usage: resolve_symlink <path>
resolve_symlink() {
  local target="$1"
  local link
  link="$(readlink "$target")" || return 1
  if [[ "$link" != /* ]]; then
    link="$(cd -P "$(dirname "$target")" && pwd)/$link"
  fi
  echo "$link"
}
