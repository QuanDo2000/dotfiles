#!/usr/bin/env bash
# Called by Home Manager before it replaces the selected Omarchy configs.
set -euo pipefail

config_home="$1"
data_home="$2"
lock_seed="$3"
backup_dir=

managed_link() {
  [[ -L "$1" && "$(readlink "$1")" == /nix/store/*-home-manager-files/* ]]
}

backup() {
  local path="$1" relative="$2"
  [[ -e "$path" || -L "$path" ]] || return 0
  if [[ "${3:-}" != include-managed ]] && managed_link "$path"; then return 0; fi

  if [[ -z "$backup_dir" ]]; then
    local parent="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles"
    mkdir -p -- "$parent"
    backup_dir="$(mktemp -d "$parent/omarchy-configs.XXXXXXXX")"
    printf 'Backing up existing Omarchy configs to %s\n' "$backup_dir"
  fi
  mkdir -p -- "$backup_dir/${relative%/*}"
  mv -- "$path" "$backup_dir/$relative"
}

marker="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/omarchy-takeover-complete"
nvim_targets=(init.lua lua mason-tools.json .gitignore stylua.toml)

managed_nvim_count() {
  local relative target root='' candidate count=0
  for relative in "${nvim_targets[@]}"; do
    target="$config_home/nvim/$relative"
    managed_link "$target" || continue
    target="$(readlink "$target")"
    [[ "$target" == */nvim/"$relative" ]] || continue
    candidate="${target%%-home-manager-files/*}-home-manager-files"
    [[ -n "$root" ]] || root="$candidate"
    [[ "$root" == "$candidate" ]] && count=$((count + 1))
  done
  printf '%s' "$count"
}

if [[ -e "$marker" || -L "$marker" ]] && [[ ! -f "$marker" || -L "$marker" ]]; then
  printf 'Invalid Omarchy takeover marker: %s\n' "$marker" >&2
  exit 1
fi
if [[ "${4:-}" == --mark ]]; then
  if [[ "$(managed_nvim_count)" != 5 ]]; then
    printf 'Cannot mark an incomplete Omarchy Neovim takeover.\n' >&2
    exit 1
  fi
  mkdir -p -- "${marker%/*}"
  tmp="$(mktemp "${marker}.XXXXXXXX")"
  trap 'rm -f -- "$tmp"' EXIT
  printf '%s\0%s\0' "$config_home" "$data_home" > "$tmp"
  mv -- "$tmp" "$marker"
  exit 0
fi
if [[ -f "$marker" ]]; then
  if ! cmp -s -- "$marker" <(printf '%s\0%s\0' "$config_home" "$data_home") ||
    (( $(managed_nvim_count) < 4 )); then
    printf 'Stale or ambiguous Omarchy takeover marker; refusing to replace Neovim configs.\n' >&2
    exit 1
  fi
fi

# A native Neovim tree is moved as a unit to prevent old plugin scripts loading.
if [[ ! -f "$marker" ]]; then
  # A managed link can belong to another profile or an interrupted takeover.
  if managed_link "$config_home/nvim"; then
    printf 'Cannot determine Omarchy takeover state; refusing to replace Neovim configs.\n' >&2
    exit 1
  fi
  for relative in "${nvim_targets[@]}"; do
    if managed_link "$config_home/nvim/$relative"; then
      printf 'Cannot determine Omarchy takeover state; refusing to replace Neovim configs.\n' >&2
      exit 1
    fi
  done
  backup "$config_home/nvim" config/nvim
  backup "$data_home/nvim/lazy" data/nvim/lazy
  backup "$data_home/nvim/mason" data/nvim/mason
else
  for relative in "${nvim_targets[@]}"; do
    backup "$config_home/nvim/$relative" "config/nvim/$relative"
  done
  lock="$config_home/nvim/lazy-lock.json"
  if [[ -e "$lock" || -L "$lock" ]]; then
    if [[ ! -f "$lock" || -L "$lock" ]] || ! cmp -s -- "$lock_seed" "$lock"; then
      backup "$lock" config/nvim/lazy-lock.json include-managed
    fi
  fi
fi

for relative in ghostty/config git/config jj/config.toml lazygit/config.yml tmux/tmux.conf starship.toml; do
  backup "$config_home/$relative" "config/$relative"
done
backup "$HOME/.ssh/config" ssh/config
backup "$HOME/.pi/agent/AGENTS.md" pi/agent/AGENTS.md
backup "$HOME/.agents/AGENTS.md" agents/AGENTS.md
