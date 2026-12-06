#!/usr/bin/env bash

setup() {
  BOOTSTRAP_FIXTURE=$(mktemp -d)
  export BOOTSTRAP_FIXTURE
  export DOTFILES_DIR="$BOOTSTRAP_FIXTURE/parent with spaces/dotfiles"
  export OS_RELEASE="$BOOTSTRAP_FIXTURE/os-release"
  export BOOTSTRAP_KERNEL=Linux
  mkdir "$BOOTSTRAP_FIXTURE/bin"
  for cmd in bash ln mkdir; do
    ln -s "$(command -v "$cmd")" "$BOOTSTRAP_FIXTURE/bin/$cmd"
  done
  cat > "$BOOTSTRAP_FIXTURE/bin/uname" <<'EOF'
#!/bin/bash
printf '%s\n' "$BOOTSTRAP_KERNEL"
EOF
  cat > "$BOOTSTRAP_FIXTURE/bin/sudo" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$BOOTSTRAP_FIXTURE/calls"
[[ "$*" != 'apt-get update' ]] || exit 0
ln -s "$BOOTSTRAP_FIXTURE/git" "$BOOTSTRAP_FIXTURE/bin/git"
ln -s /usr/bin/true "$BOOTSTRAP_FIXTURE/bin/curl"
ln -s /usr/bin/true "$BOOTSTRAP_FIXTURE/bin/xz"
EOF
  cat > "$BOOTSTRAP_FIXTURE/git" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$BOOTSTRAP_FIXTURE/calls"
mkdir "$4"
printf '%s\n' 'printf "setup\n" >> "$BOOTSTRAP_FIXTURE/calls"' > "$4/dotfile"
EOF
  cat > "$BOOTSTRAP_FIXTURE/bin/xcode-select" <<'EOF'
#!/bin/bash
[[ "$1" != -p ]] || exit 1
printf '%s\n' "xcode-select $*" >> "$BOOTSTRAP_FIXTURE/calls"
EOF
  chmod +x "$BOOTSTRAP_FIXTURE/git" "$BOOTSTRAP_FIXTURE/bin/"{uname,sudo,xcode-select}
}

teardown() { rm -rf "$BOOTSTRAP_FIXTURE"; }

run_bootstrap() {
  PATH="$BOOTSTRAP_FIXTURE/bin" bash "$REPO_DIR/scripts/bootstrap.sh"
}

test_bootstrap_debian_installs_before_cloning() {
  printf 'ID=ubuntu\nID_LIKE=debian\n' > "$OS_RELEASE"
  run_bootstrap
  assert_equals "apt-get update
apt-get install -y git curl xz-utils
clone -- https://github.com/QuanDo2000/dotfiles.git $DOTFILES_DIR
setup" "$(<"$BOOTSTRAP_FIXTURE/calls")"
}

test_bootstrap_arch_installs_without_syncing_databases() {
  printf 'ID=arch\n' > "$OS_RELEASE"
  run_bootstrap
  assert_equals "pacman -S --needed git curl xz
clone -- https://github.com/QuanDo2000/dotfiles.git $DOTFILES_DIR
setup" "$(<"$BOOTSTRAP_FIXTURE/calls")"
}

test_bootstrap_omarchy_uses_native_package_helper() {
  printf 'ID=omarchy\nID_LIKE=arch\n' > "$OS_RELEASE"
  ln -s "$BOOTSTRAP_FIXTURE/bin/sudo" "$BOOTSTRAP_FIXTURE/bin/omarchy"
  run_bootstrap
  assert_equals "pkg add git curl xz
clone -- https://github.com/QuanDo2000/dotfiles.git $DOTFILES_DIR
setup" "$(<"$BOOTSTRAP_FIXTURE/calls")"
}

test_bootstrap_skips_installed_prerequisites() {
  printf 'ID=debian\n' > "$OS_RELEASE"
  ln -s "$BOOTSTRAP_FIXTURE/git" "$BOOTSTRAP_FIXTURE/bin/git"
  ln -s /usr/bin/true "$BOOTSTRAP_FIXTURE/bin/curl"
  ln -s /usr/bin/true "$BOOTSTRAP_FIXTURE/bin/xz"
  run_bootstrap
  assert_equals "clone -- https://github.com/QuanDo2000/dotfiles.git $DOTFILES_DIR
setup" "$(<"$BOOTSTRAP_FIXTURE/calls")"
}

test_bootstrap_never_reuses_an_existing_checkout() {
  mkdir -p "$DOTFILES_DIR"
  printf 'keep\n' > "$DOTFILES_DIR/marker"
  assert_exit_code 1 run_bootstrap
  assert_equals keep "$(<"$DOTFILES_DIR/marker")"
  [[ ! -e "$BOOTSTRAP_FIXTURE/calls" ]]
}

test_bootstrap_leaves_nixos_for_manual_review() {
  printf 'ID=nixos\n' > "$OS_RELEASE"
  assert_exit_code 1 run_bootstrap
  [[ ! -e "$BOOTSTRAP_FIXTURE/calls" ]]
}

test_bootstrap_macos_waits_for_command_line_tools() {
  export BOOTSTRAP_KERNEL=Darwin
  assert_exit_code 1 run_bootstrap
  assert_equals 'xcode-select --install' "$(<"$BOOTSTRAP_FIXTURE/calls")"
}
