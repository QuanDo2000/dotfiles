#!/usr/bin/env bash
# Standalone: download and review this file before running it with Bash.
set -euo pipefail

fail() { printf 'Bootstrap: %s\n' "$*" >&2; exit 1; }

checkout=${DOTFILES_DIR:-$HOME/dotfiles}
[[ "$checkout" == /* ]] || checkout="$PWD/$checkout"
[[ ! -e "$checkout" && ! -L "$checkout" ]] \
  || fail "Checkout path already exists: $checkout. For an existing clone, run its dotfile launcher."

case "$(uname -s)" in
  Linux)
    ID='' ID_LIKE=''
    os_release=${OS_RELEASE:-/etc/os-release}
    [[ -r "$os_release" ]] || fail "Cannot read distribution information: $os_release"
    # shellcheck source=/dev/null
    source "$os_release"
    [[ "$ID" != nixos ]] || fail 'Use the fresh NixOS instructions to review host and hardware settings before activation.'
    command -v sudo >/dev/null || fail 'An administrator must install and configure sudo before setup.'
    case " $ID $ID_LIKE " in
      *' debian '*|*' ubuntu '*)
        if ! command -v git >/dev/null || ! command -v curl >/dev/null || ! command -v xz >/dev/null; then
          sudo apt-get update
          sudo apt-get install -y git curl xz-utils
        fi
        ;;
      ' omarchy '*)
        if ! command -v git >/dev/null || ! command -v curl >/dev/null || ! command -v xz >/dev/null; then
          command -v omarchy >/dev/null || fail 'Omarchy CLI not found on PATH.'
          omarchy pkg add git curl xz
        fi
        ;;
      *' arch '*)
        if ! command -v git >/dev/null || ! command -v curl >/dev/null || ! command -v xz >/dev/null; then
          sudo pacman -S --needed git curl xz
        fi
        ;;
      *) fail 'Unsupported Linux distribution; this bootstrap supports Debian, Arch, and Omarchy.' ;;
    esac
    ;;
  Darwin)
    git_path=$(command -v git || true)
    if [[ -z "$git_path" || "$git_path" == /usr/bin/git ]] && ! xcode-select -p >/dev/null 2>&1; then
      xcode-select --install || true
      fail 'Finish the Apple Command Line Tools installation, then rerun this script.'
    fi
    ;;
  *) fail 'Unsupported operating system.' ;;
esac

command -v git >/dev/null || fail 'Git is still unavailable after prerequisite setup.'
command -v curl >/dev/null || fail 'curl is still unavailable after prerequisite setup.'
mkdir -p -- "${checkout%/*}"
git clone -- https://github.com/QuanDo2000/dotfiles.git "$checkout"
exec bash "$checkout/dotfile"
