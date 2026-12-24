#!/usr/bin/env bash
# Evaluated Home Manager profile composition tests.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/helpers.sh"

PROFILE_CACHE="$(mktemp -d)"
trap 'rm -rf "$PROFILE_CACHE"' EXIT

setup() { init_test_env; }
teardown() { cleanup_test_env; }

_profile_fixture() {
  [[ ! -d "$PROFILE_CACHE/ready" ]] || return 0
  local flake_ref profile group projection
  local TIMEFORMAT='PROFILE_SNAPSHOT_PREFETCH_SECONDS=%3R'
  # Snapshot THIS run's source, then evaluate it purely. Never reuse observations
  # across gates; the private cache is deleted when this file runner exits.
  mkdir -p "$PROFILE_CACHE/pending" || return
  # Metadata may describe an unmaterialized lazy tree. Prefetch's native API
  # fetches this root to the store and returns its actual NAR hash on all clients.
  time nix flake prefetch --json "path:$REPO_DIR" > "$PROFILE_CACHE/pending/snapshot.json" || return
  flake_ref="$(bash "$REPO_DIR/scripts/check_profile.sh" --snapshot-reference "$PROFILE_CACHE/pending/snapshot.json")" || return
  # Authenticate the immutable flake before importing its producer in pure mode.
  # Project the unchanged lazy producer on the SAME immutable snapshot. Each
  # worker writes only its own JSON; nothing is published until all succeed.
  for group in home nixos nixos-wsl darwin; do
    case "$group" in
      home)
        projection='{ profiles = { inherit (data.profiles) linux arch-server omarchy; }; inherit (data) storageGuard; packageSources = { inherit (data.packageSources) linux arch; }; __schema = { root = builtins.attrNames data; profiles = builtins.attrNames data.profiles; sources = builtins.attrNames data.packageSources; }; }'
        ;;
      nixos) projection='{ profiles.nixos = data.profiles.nixos; inherit (data) nixosWrappers homePackageContracts; }' ;;
      nixos-wsl) projection='{ profiles.nixos-wsl = data.profiles.nixos-wsl; }' ;;
      darwin) projection='{ profiles.darwin = data.profiles.darwin; packageSources.darwin = data.packageSources.darwin; }' ;;
    esac
    printf 'let sourceFlake = builtins.getFlake %s; data = (import (sourceFlake.outPath + "/tests/nix/profile-fixture.nix")) { flakeRef = %s; }; in %s\n' "$flake_ref" "$flake_ref" "$projection" > "$PROFILE_CACHE/pending/$group.nix" || return
  done
  python3 "$REPO_DIR/scripts/test_jobs.py" --jobs 3 --cleanup-seconds 1 --timeout 300 --total-timeout 300 \
    --files "$PROFILE_CACHE/pending/home.nix" "$PROFILE_CACHE/pending/nixos.nix" \
      "$PROFILE_CACHE/pending/nixos-wsl.nix" "$PROFILE_CACHE/pending/darwin.nix" \
    -- bash "$REPO_DIR/scripts/check_profile.sh" >&2 || return
  # Fail closed if the producer grows: never silently omit a new root/profile.
  jq -es 'reduce .[] as $part ({}; . * $part) |
    .__schema as $schema | del(.__schema) |
    if (keys == $schema.root and (.profiles | keys? // []) == $schema.profiles and
        (.packageSources | keys? // []) == $schema.sources and
        (.profiles | keys? // []) == ["arch-server", "darwin", "linux", "nixos", "nixos-wsl", "omarchy"] and
        (.packageSources | keys? // []) == ["arch", "darwin", "linux"] and
        has("storageGuard") and has("nixosWrappers")) then . else null end' \
    "$PROFILE_CACHE/pending/home.json" "$PROFILE_CACHE/pending/nixos.json" "$PROFILE_CACHE/pending/nixos-wsl.json" "$PROFILE_CACHE/pending/darwin.json" > "$PROFILE_CACHE/pending/fixture.json" || return
  for profile in linux arch-server nixos nixos-wsl darwin omarchy; do
    jq -e --arg profile "$profile" '.profiles[$profile]' "$PROFILE_CACHE/pending/fixture.json" > "$PROFILE_CACHE/pending/$profile.json" || return
  done
  # Publish only after every profile and extra observation evaluated successfully.
  mv "$PROFILE_CACHE/pending" "$PROFILE_CACHE/ready" || return
}
_profile_summary() {
  _profile_fixture || return
  cat "$PROFILE_CACHE/ready/$1.json"
}
_profile_lines() { _profile_summary "$1" | jq -r ".$2[]" | sort -u; }
_profile_packages() { _profile_lines "$1" packages; }
_profile_services() { _profile_lines "$1" services; }
_profile_timers() { _profile_lines "$1" timers; }
_profile_files() { _profile_lines "$1" files; }
_profile_wanted() { _profile_summary "$1" | jq -r --arg unit "$2" '.serviceWanted[$unit][]' | sort; }
_profile_timer_wanted() { _profile_summary "$1" | jq -r --arg unit "$2" '.timerWanted[$unit][]' | sort; }
_profile_marker() { _profile_summary "$1" | jq -r '.marker'; }
_profile_xdg_files() { _profile_lines "$1" xdgFiles; }
_profile_activation() { _profile_summary "$1" | jq -r --arg name "$2" '.activations[$name]'; }
_profile_file_meta() { _profile_summary "$1" | jq -c --arg path "$2" '.fileMeta[$path]'; }
_profile_program() { _profile_summary "$1" | jq -r --arg name "$2" '.programs[$name]'; }
_profile_service() { _profile_summary "$1" | jq -c --arg name "$2" '.serviceAttrs[$name]'; }
_profile_timer() { _profile_summary "$1" | jq -c --arg name "$2" '.timerAttrs[$name]'; }

assert_line_present() { grep -Fxq "$2" <<< "$1" || echo "  expected line missing: $2" >> "$ERROR_FILE"; return 0; }
assert_line_absent() { grep -Fxq "$2" <<< "$1" && echo "  unexpected line present: $2" >> "$ERROR_FILE"; return 0; }
_test_present() { local text="$1" item; shift; for item in "$@"; do assert_line_present "$text" "$item"; done; }
_test_absent() { local text="$1" item; shift; for item in "$@"; do assert_line_absent "$text" "$item"; done; }

common_packages=(bash-language-server nil nixfmt odin pi-coding-agent pi-extensions ShellCheck statix rustc cargo rustfmt clippy)
desktop_packages=(ghostty google-chrome grim hyprshutdown pavucontrol playerctl rbw slurp wl-clipboard)
system_desktop_packages=(pinentry-gnome3 thunar xarchiver)
personal_packages=(anki-with-addons obsidian webcord)
sync_packages=(obsidian-headless rclone)
arch_sync_packages=(obsidian-headless rclone)
storage_packages=(restic)
desktop_services=(hyprpolkitagent hyprsunset wl-clip-persist)
arch_services=(obsidian-sync google-drive-mount google-drive-bisync google-drive-storage-sync storage-offsite-backup storage-offsite-maintenance qbittorrent-calendar-retention)
arch_timers=(google-drive-bisync google-drive-storage-sync storage-offsite-backup storage-offsite-maintenance qbittorrent-calendar-retention)

_test_present_array() { _test_present "$1" "${@:2}"; }
_test_absent_array() { _test_absent "$1" "${@:2}"; }

test_profile_packages_and_services_are_composed_by_role() {
  local generic_packages arch_packages generic_service_names arch_service_names
  generic_packages="$(_profile_packages linux)"; arch_packages="$(_profile_packages arch-server)"
  generic_service_names="$(_profile_services linux)"; arch_service_names="$(_profile_services arch-server)"
  _profile_fixture
  assert_equals '{"overlay":{"allowUnfree":true,"jqName":"home-pkgs-overlay-witness"},"pkgsArgument":{"allowUnfree":true,"jqName":"home-pkgs-argument-witness"},"unfree":{"allowUnfree":false,"jqName":"jq"},"unusedPredicate":{"allowUnfree":true,"jqName":"jq"}}' \
    "$(jq -cS '.homePackageContracts' "$PROFILE_CACHE/ready/fixture.json")"
  _test_present_array "$generic_packages" "${common_packages[@]}"
  _test_absent "$generic_packages" codex
  _test_absent "$arch_packages" codex
  _test_present "$generic_packages" gcc-wrapper fontconfig git jq nerd-fonts-fira-code openssh
  _test_absent_array "$generic_packages" "${desktop_packages[@]}" "${personal_packages[@]}" "${sync_packages[@]}" "${storage_packages[@]}"
  _test_present_array "$arch_packages" "${common_packages[@]}" fontconfig git jq nerd-fonts-fira-code openssh "${arch_sync_packages[@]}" "${storage_packages[@]}"
  _test_absent_array "$arch_packages" gcc-wrapper "${desktop_packages[@]}" "${personal_packages[@]}"
  _test_absent "$generic_service_names" "${arch_services[@]}" "${desktop_services[@]}"
  _test_present "$arch_service_names" "${arch_services[@]}"; _test_absent "$arch_service_names" "${desktop_services[@]}"
}

test_omarchy_profile_manages_app_configs_without_taking_over_desktop_or_server_role() {
  local files packages services xdg
  files=$(_profile_files omarchy)
  packages=$(_profile_packages omarchy)
  services=$(_profile_services omarchy)
  xdg=$(_profile_xdg_files omarchy)
  _test_present "$files" ./.zshrc .local/bin/dotfile .local/bin/rex .pi/agent/AGENTS.md .agents/AGENTS.md
  assert_equals "$(_profile_file_meta omarchy .pi/agent/AGENTS.md)" \
    "$(_profile_file_meta omarchy .agents/AGENTS.md)"
  _test_present "$xdg" ghostty/config nvim/init.lua nvim/lua tmux/tmux.conf git/config fontconfig/conf.d/99-dotfiles-monospace.conf
  _test_absent "$xdg" hypr waybar fcitx5 mimeapps.list fontconfig/fonts.conf
  local profile
  for profile in linux arch-server nixos nixos-wsl darwin; do
    assert_line_absent "$(_profile_xdg_files "$profile")" fontconfig/conf.d/99-dotfiles-monospace.conf
  done
  _test_present "$packages" "${common_packages[@]}" rex neovim tmux git starship lazygit nerd-fonts-fira-code
  _test_absent "$packages" "${desktop_packages[@]}" "${personal_packages[@]}" \
    "${sync_packages[@]}" "${storage_packages[@]}"
  _test_present "$services" rex
  _test_absent "$services" "${arch_services[@]}" "${desktop_services[@]}"
  _test_absent "$(_profile_timers omarchy)" "${arch_timers[@]}"
  assert_contains "$(_profile_activation omarchy seedLazyLock)" lazy-lock.json
  assert_contains "$(_profile_activation omarchy backupOmarchyConfigs)" backup_omarchy_configs.sh
}

test_nixos_and_darwin_packages_and_services_are_composed_by_role() {
  local nixos_packages nixos_services nixos_timers darwin_packages darwin_services darwin_timers
  nixos_packages=$(_profile_packages nixos); nixos_services=$(_profile_services nixos); nixos_timers=$(_profile_timers nixos)
  darwin_packages=$(_profile_packages darwin); darwin_services=$(_profile_services darwin); darwin_timers=$(_profile_timers darwin)
  _test_absent "$nixos_packages" codex; _test_absent "$darwin_packages" codex
  _test_present_array "$nixos_packages" "${common_packages[@]}" gcc-wrapper git jq "${desktop_packages[@]}" "${personal_packages[@]}" "${sync_packages[@]}"; _test_absent "$nixos_packages" restic "${system_desktop_packages[@]}"
  _test_present "$nixos_services" obsidian-sync google-drive-mount google-drive-bisync "${desktop_services[@]}"; _test_absent "$nixos_services" google-drive-storage-sync storage-offsite-backup storage-offsite-maintenance
  _test_present "$nixos_timers" google-drive-bisync; _test_absent "$nixos_timers" google-drive-storage-sync storage-offsite-backup storage-offsite-maintenance
  _test_present "$darwin_packages" "${common_packages[@]}" git jq nerd-fonts-fira-code; _test_absent_array "$darwin_packages" "${desktop_packages[@]}" "${personal_packages[@]}" "${sync_packages[@]}" "${storage_packages[@]}"
  _test_absent "$darwin_services" "${arch_services[@]}" "${desktop_services[@]}"; _test_absent "$darwin_timers" "${arch_timers[@]}"
}

test_profile_files_and_markers_are_composed_by_role() {
  local generic_files arch_files nixos_files darwin_files generic_marker arch_marker nixos_marker darwin_marker
  generic_files=$(_profile_files linux); arch_files=$(_profile_files arch-server); nixos_files=$(_profile_files nixos); darwin_files=$(_profile_files darwin)
  _test_absent "$generic_files" 'Documents/Sync/.obsidian/app.json' '.config/ghostty/config'; _test_absent "$arch_files" 'Documents/Sync/.obsidian/app.json' '.config/ghostty/config'; assert_line_present "$nixos_files" 'Documents/Sync/.obsidian/app.json'; assert_line_present "$nixos_files" '.config/dotfiles/profile'; _test_absent "$darwin_files" 'Documents/Sync/.obsidian/app.json'; assert_line_present "$darwin_files" '.config/dotfiles/profile'
  for files in "$generic_files" "$arch_files" "$nixos_files" "$darwin_files"; do _test_absent "$files" '.codex/AGENTS.md'; done
  generic_marker=$(_profile_marker linux); arch_marker=$(_profile_marker arch-server)
  nixos_marker=$(_profile_marker nixos); darwin_marker=$(_profile_marker darwin)
  for flag in desktop personalApps obsidianSync googleDriveSync storageOffsiteBackup; do assert_contains "$generic_marker" "$flag=false"; done
  assert_contains "$arch_marker" 'desktop=false'; assert_contains "$arch_marker" 'personalApps=false'; assert_contains "$arch_marker" 'obsidianSync=true'; assert_contains "$arch_marker" 'googleDriveSync=true'; assert_contains "$arch_marker" 'storageOffsiteBackup=true'
  assert_contains "$nixos_marker" 'desktop=true'; assert_contains "$nixos_marker" 'personalApps=true'; assert_contains "$nixos_marker" 'obsidianSync=true'; assert_contains "$nixos_marker" 'googleDriveSync=true'; assert_contains "$nixos_marker" 'storageOffsiteBackup=false'
  for flag in desktop personalApps obsidianSync googleDriveSync storageOffsiteBackup; do assert_contains "$darwin_marker" "$flag=false"; done
}

test_unix_profiles_provide_node26_without_bun() {
  local profile summary
  for profile in linux arch-server nixos darwin; do
    summary="$(_profile_summary "$profile")"
    assert_equals '["26"]' "$(jq -c '.nodeVersions | map(split(".")[0])' <<< "$summary")"
    _test_absent "$(jq -r '.packages[]' <<< "$summary")" bun
  done
}

test_neovim_profiles_provide_parser_and_archive_tools() {
  local profile
  for profile in linux arch-server nixos darwin; do
    _test_present "$(_profile_lines "$profile" neovimPackages)" tree-sitter unzip
  done
}

test_profile_activation_targets_are_complete() {
  local wanted unit
  for unit in obsidian-sync google-drive-mount; do wanted=$(_profile_wanted arch-server "$unit"); assert_line_present "$wanted" default.target; done
  for unit in "${arch_timers[@]}"; do wanted=$(_profile_timer_wanted arch-server "$unit"); assert_line_present "$wanted" timers.target; done
  wanted=$(_profile_wanted nixos obsidian-sync); assert_line_present "$wanted" default.target
  wanted=$(_profile_wanted nixos google-drive-mount); assert_line_present "$wanted" default.target
  wanted=$(_profile_timer_wanted nixos google-drive-bisync); assert_line_present "$wanted" timers.target
}

test_profile_desktop_units_and_nixos_fuse_wrapper() {
  local generic arch nixos_wrappers
  generic=$(_profile_services linux); arch=$(_profile_services arch-server)
  _profile_fixture
  nixos_wrappers=$(jq -r '.nixosWrappers[]' "$PROFILE_CACHE/ready/fixture.json")
  _test_absent "$generic" "${desktop_services[@]}"; _test_absent "$arch" "${desktop_services[@]}"; assert_line_present "$nixos_wrappers" fusermount3
}

test_evaluated_profile_configures_runtime_files_and_activations() {
  local nixos_files arch_files activations profile release_id linux_source arch_source darwin_source source
  release_id="$(jq -r .releaseId "$REPO_DIR/packages/pi-extensions-release.json")"
  _profile_fixture
  linux_source="$(jq -r .packageSources.linux "$PROFILE_CACHE/ready/fixture.json")"
  arch_source="$(jq -er .packageSources.arch "$PROFILE_CACHE/ready/fixture.json")"
  assert_equals '["26.15.1"]' "$(_profile_summary arch-server | jq -c .nodeVersions)"
  darwin_source="$(jq -r .packageSources.darwin "$PROFILE_CACHE/ready/fixture.json")"
  for profile in linux arch-server nixos darwin; do
    source="$linux_source"
    [[ "$profile" != arch-server ]] || source="$arch_source"
    [[ "$profile" != darwin ]] || source="$darwin_source"
    assert_equals "$source" "$(_profile_file_meta "$profile" ".pi/agent/locked-extensions/releases/$release_id" | jq -r .source)"
    _test_absent "$(_profile_files "$profile")" '.pi/agent/extensions/fast-mode' '.local/bin/hermes-pi-delegate-fast'
  done
  nixos_files=$(_profile_files nixos); arch_files=$(_profile_files arch-server)
  _test_present "$nixos_files" '.local/bin/bitwarden-picker' '.local/bin/input-method-status'
  _test_present "$arch_files" '.local/bin/restic-recover'
  local activation
  activation=$(_profile_activation nixos seedPiConfigs)
  for seed in 'settings.json' 'keybindings.json' 'web-search.json:../web-search.json' 'mcp.json'; do
    assert_contains "$activation" "$seed"
  done
}

test_pi_seed_dry_run_preserves_home() {
  local activation output target="$HOME/.pi/agent/settings.json"
  local original="$TEST_TMPDIR/pi-settings.json"
  activation=$(_profile_activation linux seedPiConfigs) || return
  mkdir -p "$(dirname "$target")"
  printf '{"existing":true}\n' > "$original"
  ln -s "$original" "$target"

  output=$(env DRY_RUN=1 DOTFILES_DIR="$TEST_TMPDIR/unused-repo" bash -ec \
    "$activation"$'\necho "Activation continued"') || return
  assert_contains "$output" 'Would seed Pi configs'
  assert_contains "$output" 'Activation continued'
  assert_symlink "$target" "$original"
  assert_equals '{"existing":true}' "$(<"$original")"
  assert_equals "$target" "$(find "$HOME/.pi" \( -type f -o -type l \) -print)"
  assert_exit_code 0 test ! -e "$HOME/.local/state/dotfiles/pi"
}

test_profiles_sync_only_declared_instructions_and_skills() {
  local profile files name target root skill expected_skills
  expected_skills=$(
    for target in .agents/skills .hermes/skills; do
      root="$REPO_DIR/config/shared/ai/skills"
      [[ "$target" != .hermes/skills ]] || root="$REPO_DIR/config/shared/ai/hermes/skills"
      for skill in "$root"/*; do
        if [[ -d "$skill" && ! -L "$skill" && -f "$skill/SKILL.md" && ! -L "$skill/SKILL.md" ]]; then
          printf '%s/%s\n' "$target" "${skill##*/}"
        fi
      done
    done | sort
  )
  for profile in linux arch-server nixos nixos-wsl darwin; do
    files=$(_profile_files "$profile") || return
    _test_absent "$files" '.codex/AGENTS.md' '.pi/agent/extensions/autoresearch'
    for target in '.pi/agent/AGENTS.md' '.hermes/SOUL.md'; do
      name="${target##*/}"
      if [[ -f "$REPO_DIR/config/shared/ai/$name" ]]; then
        assert_line_present "$files" "$target"
        assert_contains "$(_profile_file_meta "$profile" "$target" | jq -r .source)" "/config/shared/ai/$name"
        assert_equals false "$(_profile_file_meta "$profile" "$target" | jq -r .force)"
      else
        _test_absent "$files" "$target"
      fi
    done
    assert_equals "$expected_skills" "$(grep -E '^\.(agents|hermes|pi/agent)/skills(/|$)' <<< "$files" || true)"
    assert_equals null "$(_profile_activation "$profile" setupRexAgents)"
    assert_equals null "$(_profile_activation "$profile" patchHermesSecurityReference)"
  done
}

test_evaluated_profile_configures_desktop_and_storage_settings() {
  local nixos arch generic
  nixos=$(_profile_summary nixos); arch=$(_profile_summary arch-server); generic=$(_profile_summary linux)
  assert_equals true "$(jq -r '.programs.fuzzel' <<<"$nixos")"
  assert_equals true "$(jq -r '.programs.waybar' <<<"$nixos")"
  assert_equals true "$(jq -r '.programs.waybarSystemd' <<<"$nixos")"
  assert_equals true "$(jq -r '.programs.wlClipPersist' <<<"$nixos")"
  assert_equals regular "$(jq -r '.programs.wlClipPersistType' <<<"$nixos")"
  assert_equals true "$(jq -r '.programs.mako' <<<"$nixos")"
  assert_equals true "$(jq -r '.programs.hyprpolkitagent' <<<"$nixos")"
  assert_equals true "$(jq -r '.programs.hyprsunset' <<<"$nixos")"
  assert_equals true "$(jq -r '.programs.rclone' <<<"$arch")"
  assert_equals false "$(jq -r '.programs.rclone' <<<"$generic")"
  assert_equals true "$(jq -r '.userDirs.enable' <<<"$nixos")"
  assert_equals '/home/quando/Documents' "$(jq -r '.userDirs.documents' <<<"$nixos")"
  assert_equals '/home/quando/Downloads' "$(jq -r '.userDirs.download' <<<"$nixos")"
  assert_equals null "$(jq -r '.userDirs.desktop' <<<"$nixos")"
  assert_equals true "$(_profile_file_meta nixos '/home/quando/.config/jj/config.toml' | jq -r .force)"
  _test_present "$(jq -r '.xdgFiles[]' <<<"$nixos")" ghostty/config
  _test_absent "$(jq -r '.xdgFiles[]' <<<"$generic")" ghostty/config
}

test_evaluated_profile_service_security_and_schedule() {
  local service_name service timer command
  for service_name in google-drive-bisync google-drive-storage-sync storage-offsite-backup storage-offsite-maintenance obsidian-sync; do
    service=$(_profile_service arch-server "$service_name")
    assert_equals true "$(jq -r .noNewPrivileges <<<"$service")"
    assert_equals true "$(jq -r .restrictSUIDSGID <<<"$service")"
    assert_equals true "$(jq -r .restrictRealtime <<<"$service")"
    assert_equals true "$(jq -r .lockPersonality <<<"$service")"
    assert_equals native "$(jq -r .systemCallArchitectures <<<"$service")"
    assert_contains "$(jq -r '.restrictAddressFamilies[]' <<<"$service")" AF_INET
  done
  service=$(_profile_service arch-server google-drive-mount)
  assert_equals false "$(jq -r .noNewPrivileges <<<"$service")"
  assert_equals false "$(jq -r .restrictSUIDSGID <<<"$service")"
  assert_equals '0077' "$(jq -r .umask <<<"$service")"
  assert_contains "$(jq -r '.execStart[]' <<<"$service")" '--file-perms 0600 --dir-perms 0700'
  service=$(_profile_service arch-server google-drive-bisync)
  assert_equals 'Google Drive two-way sync' "$(jq -r .description <<<"$service")"
  assert_equals '65m' "$(jq -r .timeoutStart <<<"$service")"
  assert_contains "$(jq -r '.conditionPaths[]' <<<"$service")" rclone.conf
  command=$(jq -r '.execStart[]' <<<"$service")
  assert_contains "$command" google-drive-sync.lock
  assert_contains "$command" rclone
  assert_contains "$(jq -r .execStopPost <<<"$service")" chmod
  service=$(_profile_service arch-server google-drive-storage-sync)
  assert_equals infinity "$(jq -r .timeoutStart <<<"$service")"
  assert_equals '/mnt/storage' "$(jq -r .conditionMount <<<"$service")"
  service=$(_profile_service arch-server storage-offsite-backup)
  assert_equals '/mnt/storage' "$(jq -r .conditionMount <<<"$service")"
  assert_contains "$(jq -r '.conditionDirectories[]' <<<"$service")" '/mnt/storage/Storage/Documents'
  assert_contains "$(jq -r '.execStart[]' <<<"$service")" '/mnt/storage/Storage/Music'
  assert_contains "$(jq -r '.environment[]' <<<"$service")" 'RESTIC_REPOSITORY=rclone:gdrive:ServerBackup/restic'
  timer=$(_profile_timer arch-server google-drive-bisync)
  assert_equals '*-*-* *:00/5:00' "$(jq -r .calendar <<<"$timer")"
  assert_equals 'timers.target' "$(jq -r '.wantedBy[0]' <<<"$timer")"
  assert_equals null "$(jq -r .onBoot <<<"$timer")"
  assert_equals null "$(jq -r .onActive <<<"$timer")"
  assert_equals true "$(jq -r .persistent <<<"$timer")"
  assert_equals daily "$(_profile_timer arch-server google-drive-storage-sync | jq -r .calendar)"
  assert_equals '*-*-* 06:00:00' "$(_profile_timer arch-server storage-offsite-backup | jq -r .calendar)"
  assert_equals '*-*-08 07:00:00' "$(_profile_timer arch-server storage-offsite-maintenance | jq -r .calendar)"
}

test_bisync_hooks_preserve_smb_acl() {
  if [[ "$(uname -s)" != Linux ]] || ! command -v setfacl >/dev/null || ! command -v getfacl >/dev/null; then
    printf 'SKIP: bisync ACL integration requires Linux and ACL tools\n'
    return
  fi
  local service
  service=$(_profile_service arch-server google-drive-bisync | jq '{ExecStartPre: .execStartPre, ExecStopPost: .execStopPost}')
  if ! python3 "$REPO_DIR/tests/nix/drive-permissions.py" <<< "$service"; then
    printf 'bisync hooks did not preserve SMB ACL access\n' >> "$ERROR_FILE"
  fi
}

test_rex_theme_setup_is_once_only_and_preserves_failed_attempts() {
  REPO_DIR="$REPO_DIR" python3 - <<'PY' 2>>"$ERROR_FILE"
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    home = root / "home"
    home.mkdir()
    theme = root / "Catppuccin Macchiato.conf"
    theme.write_text("background = 24273a\n")
    calls = root / "calls.jsonl"
    rex = root / "rex"
    rex.write_text(f"#!{sys.executable}\n" + '''
import json, os, sys
with open(os.environ["CALLS"], "a") as calls:
    calls.write(json.dumps(sys.argv[1:]) + "\\n")
mode = os.environ["REX_TEST_MODE"]
if "client.perform" in sys.argv:
    if mode == "refused":
        print("private diagnostic: code=refused", file=sys.stderr)
        sys.exit(1)
    if mode == "failed":
        sys.exit(2)
    request = json.loads(sys.argv[-1])
    assert request["action"] == "client.theme.import"
    assert request["args"]["path"] == os.environ["THEME"]
    print(json.dumps({"performed_by": request["client_id"]}))
else:
    app = {"client_id": "client:local", "info": {"kind": "app", "platform": "macos"},
           "principal": {"transport": "unix", "uid": os.getuid()}}
    print(json.dumps({"clients": [] if mode == "absent" else [app, app] if mode == "ambiguous" else [app]}))
''')
    rex.chmod(0o755)
    env = {**os.environ, "HOME": str(home), "XDG_STATE_HOME": "", "CALLS": str(calls),
           "THEME": str(theme.resolve()), "REX_SERVER": "tcp://unrelated", "REX_HOME": "tcp://unrelated"}
    command = [sys.executable, os.environ["REPO_DIR"] + "/scripts/rex_theme.py", "--rex", str(rex), "--theme", str(theme)]
    marker = home / ".local/state/dotfiles/rex-theme-initialized"
    for mode, expected in (("absent", 0), ("ambiguous", 0), ("refused", 0), ("failed", 1)):
        result = subprocess.run(command, env={**env, "REX_TEST_MODE": mode}, capture_output=True, text=True, timeout=10)
        assert result.returncode == expected, result.stderr
        if mode == "refused":
            assert "Remote Control" in result.stdout and "private diagnostic" not in result.stdout + result.stderr
        assert not marker.exists()
    with (marker.parent / "rex-theme.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        before = calls.read_text()
        result = subprocess.run(command, env={**env, "REX_TEST_MODE": "success"}, capture_output=True, timeout=10)
        assert result.returncode == 0 and calls.read_text() == before
    result = subprocess.run(command, env={**env, "REX_TEST_MODE": "success"}, capture_output=True, text=True, timeout=10)
    assert result.returncode == 0, result.stderr
    assert marker.read_text() == "catppuccin-macchiato-v1\n"
    before = calls.read_text()
    # Later GUI choices must not trigger any CLI calls or another import.
    result = subprocess.run(command, env={**env, "REX_TEST_MODE": "refused"}, capture_output=True, timeout=10)
    assert result.returncode == 0 and calls.read_text() == before
    for args in map(json.loads, before.splitlines()):
        assert args[0] == "--server" and args[1].startswith("unix://")
        assert str(home) in args[1] and "--autostart=false" in args
PY
}

test_platform_profiles_have_expected_ghostty_config() {
  local generic_files arch_files nixos_config darwin_config
  generic_files=$(_profile_files linux); arch_files=$(_profile_files arch-server); nixos_config=$(_profile_xdg_files nixos); darwin_config=$(_profile_xdg_files darwin)
  _test_absent "$generic_files" '.config/ghostty/config'; _test_absent "$arch_files" '.config/ghostty/config'; assert_line_present "$nixos_config" ghostty/config; _test_absent "$darwin_config" ghostty/config tmux/tmux.conf
  _test_absent "$(_profile_packages darwin)" tmux
  assert_line_present "$(_profile_packages darwin)" rex
  _test_present "$darwin_config" rex/init.lua 'rex/Catppuccin Macchiato.conf'
  local profile
  for profile in linux arch-server nixos nixos-wsl; do
    assert_line_present "$(_profile_packages "$profile")" rex
    assert_line_present "$(_profile_services "$profile")" rex
    local rex_command
    rex_command="$(_profile_service "$profile" rex | jq -r .execStart)"
    assert_not_contains "$rex_command" --allow-anonymous
    assert_not_contains "$rex_command" --tailnet-allow-identified
    assert_not_contains "$rex_command" --tailscale-allow-tailnet-members
    assert_not_contains "$rex_command" --extra-listen
    if [[ $profile == arch-server ]]; then
      assert_contains "$rex_command" '--tailscale --tailscale-hostname rex-quanarch'
    else
      assert_not_contains "$rex_command" --tailscale
    fi
    _test_present "$(_profile_xdg_files "$profile")" rex/init.lua 'rex/Catppuccin Macchiato.conf'
  done
  assert_line_present "$(_profile_xdg_files linux)" tmux/tmux.conf
}

# Local case-sensitive patterns remain writable and outside the managed baseline.
test_offsite_local_exclusions_fail_closed_without_overwriting() {
  local command activation target profile output status guard
  command=$(_profile_service arch-server storage-offsite-backup | jq -r '.execStart[]')
  assert_contains "$command" 'restic backup --tag storage-offsite --exclude-caches --iexclude-file='
  assert_contains "$command" '/.config/restic/storage-offsite-excludes --exclude-file='
  assert_equals '/mnt/storage/Storage/Documents /mnt/storage/Storage/Book /mnt/storage/Storage/Music' "${command##*storage-offsite-local-excludes }"
  assert_equals '' "$(printf '%s\n' "$command" | tr ' ' '\n' | grep '^--exclude=' || true)"
  assert_line_absent "$(_profile_files arch-server)" '.config/restic/storage-offsite-local-excludes'
  for profile in linux nixos darwin; do
    assert_equals null "$(_profile_activation "$profile" checkStorageOffsiteLocalExcludes)"
  done
  guard=$(jq -c .storageGuard "$PROFILE_CACHE/ready/fixture.json")
  assert_contains "$(jq -r '.before[]' <<< "$guard")" writeBoundary
  activation=$(_profile_activation arch-server checkStorageOffsiteLocalExcludes)
  assert_not_contains "$activation" 'mkdir'
  assert_not_contains "$activation" 'noclobber'
  target="$HOME/.config/restic/storage-offsite-local-excludes"
  status=0
  output=$(bash -c "$activation" 2>&1) || status=$?
  assert_equals 1 "$status"
  assert_contains "$output" 'Restore the reviewed policy'
  [[ ! -e "$target" && ! -L "$target" ]] || echo '  missing policy was recreated' >> "$ERROR_FILE"
  assert_exit_code 1 env DRY_RUN=1 bash -c "$activation"
  [[ ! -e "$HOME/.config/restic" ]] || echo '  preflight created policy directory' >> "$ERROR_FILE"
  mkdir -p "$(dirname "$target")"
  printf '%s\n' '/example/ClosedArchive' > "$target"
  assert_exit_code 0 bash -c "$activation"
  assert_exit_code 0 env DRY_RUN=1 bash -c "$activation"
  assert_equals '/example/ClosedArchive' "$(<"$target")"
  rm "$target"
  assert_exit_code 1 bash -c "$activation"
  [[ ! -e "$target" && ! -L "$target" ]] || echo '  lost policy was recreated' >> "$ERROR_FILE"
  printf '%s\n' '/example/ClosedArchive' > "$HOME/reviewed-policy"
  ln -s "$HOME/reviewed-policy" "$target"
  assert_exit_code 0 bash -c "$activation"
  assert_symlink "$target" "$HOME/reviewed-policy"
  assert_equals '/example/ClosedArchive' "$(<"$HOME/reviewed-policy")"
  chmod 000 "$HOME/reviewed-policy"
  assert_exit_code 1 bash -c "$activation"
  chmod 600 "$HOME/reviewed-policy"
  rm "$HOME/reviewed-policy"
  assert_exit_code 1 bash -c "$activation"
  assert_symlink "$target" "$HOME/reviewed-policy"
  [[ ! -e "$HOME/reviewed-policy" ]] || echo '  dangling symlink target was created' >> "$ERROR_FILE"
  rm "$target"
  mkdir "$target"
  assert_exit_code 1 bash -c "$activation"
  [[ -d "$target" ]] || echo '  policy directory was replaced' >> "$ERROR_FILE"
  rmdir "$target"
  : > "$target" # Explicitly intentional empty policy is allowed.
  assert_exit_code 0 bash -c "$activation"
}
