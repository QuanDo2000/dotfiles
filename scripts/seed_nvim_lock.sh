#!/usr/bin/env bash
set -euo pipefail

seed="$1"
target="$2"
stat_cmd="${3:-stat}"
cmp_cmd="${4:-cmp}"
if [[ -v DRY_RUN ]]; then
  printf 'Would seed Neovim lockfile: %s\n' "$target"
  exit 0
fi
if [[ -f "$target" && ! -L "$target" ]] &&
  [[ "$("$stat_cmd" -c %a "$target")" == 600 ]] && "$cmp_cmd" -s -- "$seed" "$target"; then
  exit 0
fi
mkdir -p -- "${target%/*}"
tmp="$(mktemp "$target.tmp.XXXXXX")"
trap 'rm -f -- "$tmp"' EXIT
cp -- "$seed" "$tmp"
chmod 600 "$tmp"
mv -- "$tmp" "$target"
