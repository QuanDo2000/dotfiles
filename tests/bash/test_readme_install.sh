#!/usr/bin/env bash

setup() {
  README_INSTALL_ROOT=$(mktemp -d)
  export README_INSTALL_ROOT
  mkdir "$README_INSTALL_ROOT/bin" "$README_INSTALL_ROOT/downloads with spaces"
  README_INSTALL_LINE=$(awk '
    /^### Linux and macOS$/ { section = 1; next }
    /^### / && section { exit }
    section && /^```bash$/ { code = 1; next }
    code && /^```$/ { exit }
    code { print }
  ' "$REPO_DIR/README.md")
  [[ -n "$README_INSTALL_LINE" && "$README_INSTALL_LINE" != *$'\n'* ]]

  for cmd in bash ln mktemp rm; do
    ln -s "$(command -v "$cmd")" "$README_INSTALL_ROOT/bin/$cmd"
  done
  cat > "$README_INSTALL_ROOT/bin/uname" <<'EOF'
#!/bin/bash
printf 'Linux\n'
EOF
  cat > "$README_INSTALL_ROOT/bin/sudo" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$README_INSTALL_ROOT/calls"
[[ "$*" != 'apt-get update' ]] || exit 0
ln -s "$README_INSTALL_ROOT/downloader" "$README_INSTALL_ROOT/bin/curl"
EOF
  cat > "$README_INSTALL_ROOT/downloader" <<'EOF'
#!/bin/bash
printf '%s\n' "${0##*/}" >> "$README_INSTALL_ROOT/calls"
while [[ $# -gt 0 && "$1" != -o && "$1" != -O ]]; do shift; done
[[ "${3:-}" == https://raw.githubusercontent.com/QuanDo2000/dotfiles/main/scripts/bootstrap.sh ]] || exit 2
printf '%s\n' 'printf "bootstrap ran\n" >> "$README_INSTALL_ROOT/calls"' > "$2"
exit "${MOCK_DOWNLOAD_EXIT:-0}"
EOF
  chmod +x "$README_INSTALL_ROOT/downloader" "$README_INSTALL_ROOT/bin/"{sudo,uname}
}

teardown() { rm -rf "$README_INSTALL_ROOT"; }

run_readme_install() {
  PATH="$README_INSTALL_ROOT/bin" TMPDIR="$README_INSTALL_ROOT/downloads with spaces" \
    bash -c "$README_INSTALL_LINE"
}

assert_install_calls() {
  assert_equals "$1" "$(<"$README_INSTALL_ROOT/calls")"
  assert_equals '' "$(ls -A "$README_INSTALL_ROOT/downloads with spaces")"
}

test_readme_linux_prefers_curl() {
  ln -s "$README_INSTALL_ROOT/downloader" "$README_INSTALL_ROOT/bin/curl"
  ln -s "$README_INSTALL_ROOT/downloader" "$README_INSTALL_ROOT/bin/wget"
  run_readme_install
  assert_install_calls $'curl\nbootstrap ran'
}

test_readme_linux_uses_wget_if_curl_is_missing() {
  ln -s "$README_INSTALL_ROOT/downloader" "$README_INSTALL_ROOT/bin/wget"
  run_readme_install
  assert_install_calls $'wget\nbootstrap ran'
}

test_readme_linux_installs_curl_with_apt() {
  ln -s "$README_INSTALL_ROOT/bin/bash" "$README_INSTALL_ROOT/bin/apt-get"
  run_readme_install
  assert_install_calls $'apt-get update\napt-get install -y curl\ncurl\nbootstrap ran'
}

test_readme_linux_installs_curl_with_pacman() {
  ln -s "$README_INSTALL_ROOT/bin/bash" "$README_INSTALL_ROOT/bin/pacman"
  run_readme_install
  assert_install_calls $'pacman -S --needed curl\ncurl\nbootstrap ran'
}

test_readme_omarchy_installs_curl_with_native_helper() {
  ln -s "$README_INSTALL_ROOT/bin/sudo" "$README_INSTALL_ROOT/bin/omarchy"
  ln -s "$README_INSTALL_ROOT/bin/bash" "$README_INSTALL_ROOT/bin/pacman"
  run_readme_install
  assert_install_calls $'pkg add curl\ncurl\nbootstrap ran'
}

test_readme_linux_cleans_up_without_running_a_failed_download() {
  ln -s "$README_INSTALL_ROOT/downloader" "$README_INSTALL_ROOT/bin/curl"
  export MOCK_DOWNLOAD_EXIT=22
  assert_exit_code 22 run_readme_install
  assert_install_calls curl
}
