#!/usr/bin/env bash
set -eo pipefail

# Release pin discovery, hashing, and tracked package updates.

function _sync_paths {
  python3 - "$@" <<'PY'
import errno
import os
import sys

fallback = False
for path in dict.fromkeys(sys.argv[1:]):
    fd = os.open(path, os.O_RDONLY)
    try:
        try:
            os.fsync(fd)
        except OSError as error:
            if os.path.isdir(path) and error.errno == errno.EINVAL:
                fallback = True
            else:
                raise
    finally:
        os.close(fd)
if fallback:
    os.sync()
PY
}

function _write_nix_installer_pins {
  local version="$1" linux_hash="$2" darwin_hash="$3"
  local pins_file="$DOTFILES_DIR/packages/nix-installer-pins.txt" tmp
  local NIX_BOOTSTRAP_VERSION NIX_INSTALLER_X86_64_LINUX_SHA256 NIX_INSTALLER_AARCH64_DARWIN_SHA256
  _read_nix_installer_pins "$pins_file" || return 1
  [[ "$NIX_BOOTSTRAP_VERSION" == "$version" && "$linux_hash" =~ ^[0-9a-f]{64}$ \
    && "$darwin_hash" =~ ^[0-9a-f]{64}$ ]] || return 1
  tmp="$(mktemp "${pins_file}.tmp.XXXXXX")" || return 1
  if ! cp -p "$pins_file" "$tmp" ||
    ! printf 'version=%s\nx86_64-linux=%s\naarch64-darwin=%s\n' "$version" "$linux_hash" "$darwin_hash" > "$tmp" ||
    ! mv "$tmp" "$pins_file"; then
    rm -f "$tmp"
    return 1
  fi
}

function _update_nix_installer_pins {
  if [[ "$DRY" == "true" ]]; then
    info "Would update Nix installer checksums from fixed-version official archives"
    return
  fi

  local NIX_BOOTSTRAP_VERSION NIX_INSTALLER_X86_64_LINUX_SHA256 NIX_INSTALLER_AARCH64_DARWIN_SHA256
  _read_nix_installer_pins "$DOTFILES_DIR/packages/nix-installer-pins.txt" \
    || fail "Invalid or missing Nix installer pins"
  local tmp_dir linux_file darwin_file linux_hash darwin_hash
  tmp_dir="$(mktemp -d)" || fail "Failed to create Nix installer temp directory"
  linux_file="$tmp_dir/nix-installer-x86_64-linux"
  darwin_file="$tmp_dir/nix-installer-aarch64-darwin"
  _download_nix_installer x86_64-linux "$linux_file" &
  local linux_pid=$!
  _download_nix_installer aarch64-darwin "$darwin_file" &
  local darwin_pid=$!
  local download_failed=false
  wait "$linux_pid" || download_failed=true
  wait "$darwin_pid" || download_failed=true
  if [[ "$download_failed" == true ]]; then
    rm -rf "$tmp_dir"
    fail "Failed to download Nix installer archives"
  fi
  if ! linux_hash="$(_file_sha256 "$linux_file")" \
    || ! darwin_hash="$(_file_sha256 "$darwin_file")"; then
    rm -rf "$tmp_dir"
    fail "Failed to hash Nix installer archives"
  fi
  if [[ ! "$linux_hash" =~ ^[0-9a-f]{64}$ || ! "$darwin_hash" =~ ^[0-9a-f]{64}$ ]]; then
    rm -rf "$tmp_dir"
    fail "Invalid Nix installer checksum"
  fi
  if [[ "$linux_hash" == "$(_nix_installer_sha256 x86_64-linux)" \
    && "$darwin_hash" == "$(_nix_installer_sha256 aarch64-darwin)" ]]; then
    rm -rf "$tmp_dir"
    info "Nix installer checksums already current"
    return
  fi
  if ! _write_nix_installer_pins "$NIX_BOOTSTRAP_VERSION" "$linux_hash" "$darwin_hash"; then
    rm -rf "$tmp_dir"
    fail "Failed to update Nix installer checksums"
  fi
  rm -rf "$tmp_dir"
}

function _latest_npm_package_version {
  local package metadata version
  package="$1"
  # npm's abbreviated package metadata avoids the separately cached /latest endpoint.
  metadata="$(curl -fsSL --connect-timeout 10 --max-time 30 \
    --retry 2 --retry-delay 1 --retry-max-time 65 \
    -H 'Accept: application/vnd.npm.install-v1+json' \
    "https://registry.npmjs.org/$package")" \
    || fail "Failed to check latest $package release"
  version="$(jq -er '.["dist-tags"].latest | strings | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?$"))' <<< "$metadata")" \
    || fail "Failed to parse latest $package version"
  printf '%s\n' "$version"
}

function _pi_archive_url {
  printf 'https://registry.npmjs.org/@earendil-works/pi-coding-agent/-/pi-coding-agent-%s.tgz\n' "$1"
}

function _prefetch_release_source_hash {
  local label="$1" url="$2" output hash store_path
  output="$(nix store prefetch-file --json --hash-type sha256 "$url")" \
    || fail "Failed to prefetch $label archive"
  hash="$(jq -r '.hash // empty' <<< "$output")"
  store_path="$(jq -r '.storePath // empty' <<< "$output")"
  [[ -n "$hash" && -f "$store_path" ]] || fail "Failed to parse $label archive prefetch"
  printf '%s\t%s\n' "$hash" "$store_path"
}

function _download_pi_package_lock {
  local version lock_file tmp_dir tarball key package package_version integrity next
  version="$1"
  lock_file="$2"
  tmp_dir="$(mktemp -d)" || fail "Failed to create temp dir"
  tarball="${3:-$tmp_dir/pi.tgz}"
  if [[ -z "${3:-}" ]]; then
    curl -fsSL "$(_pi_archive_url "$version")" -o "$tarball" \
      || { rm -rf "$tmp_dir"; fail "Failed to download Pi archive"; }
  fi
  if ! tar -xOzf "$tarball" package/npm-shrinkwrap.json > "$lock_file" 2>/dev/null; then
    tar -xOzf "$tarball" package/package.json > "$tmp_dir/package.json" \
      || { rm -rf "$tmp_dir"; fail "Failed to extract Pi package metadata"; }
    # Match pi-agent.nix: development dependencies are not part of the installed CLI.
    python3 "$DOTFILES_DIR/scripts/pi_package.py" strip-dev-dependencies "$tmp_dir/package.json" \
      || { rm -rf "$tmp_dir"; fail "Failed to prepare Pi package metadata"; }
    (
      cd "$tmp_dir" \
        && nix develop "path:$DOTFILES_DIR" -c npm install --package-lock-only --ignore-scripts --no-audit --omit=dev >/dev/null
    ) || { rm -rf "$tmp_dir"; fail "Failed to generate Pi package lock"; }
    cp "$tmp_dir/package-lock.json" "$lock_file" \
      || { rm -rf "$tmp_dir"; fail "Failed to stage Pi package lock"; }
  fi
  rm -rf "$tmp_dir"

  while IFS=$'\t' read -r key package package_version; do
    integrity="$(curl -fsSL "https://registry.npmjs.org/$package/$package_version" | jq -r '.dist.integrity // empty')" \
      || fail "Failed to fetch $package integrity"
    [[ -n "$integrity" ]] || fail "Failed to parse $package integrity"
    next="$(mktemp)" || fail "Failed to create temp file"
    cp -p "$lock_file" "$next" \
      && jq --arg key "$key" --arg integrity "$integrity" '.packages[$key].integrity = $integrity' "$lock_file" > "$next" \
      && mv "$next" "$lock_file" \
      || { rm -f "$next"; fail "Failed to add $package integrity to Pi package lock"; }
  done < <(jq -r '.packages | to_entries[] | select(.value.resolved and (.value.integrity | not)) | [.key, (.key | sub("^node_modules/"; "")), .value.version] | @tsv' "$lock_file")
}

function _prefetch_release_npm_deps_hash {
  local label="$1" lock_file="$2"
  nix run "path:$DOTFILES_DIR#prefetch-npm-deps" -- "$lock_file" \
    || fail "Failed to prefetch $label npm deps"
}

# flock is tied to the inherited open file description: Python can acquire it,
# then exit while Bash keeps it held. Close the Bash FD to release; never unlink
# the stable lock file or explicitly unlock a descriptor shared with children.
# debt: local Unix checkouts only; revisit locking before supporting network filesystems.
function _lock_fd {
  python3 - "$1" <<'PY'
import fcntl
import sys

try:
    fcntl.flock(int(sys.argv[1]), fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(1)
PY
}

# Retained for fail-closed migration of journals written by older updaters.
function _release_process_start {
  local pid="$1" stat rest
  if [[ -r "/proc/$pid/stat" ]]; then
    stat="$(<"/proc/$pid/stat")"
    rest="${stat##*) }"
    awk '{print "proc:" $20}' <<< "$rest"
  else
    LC_ALL=C ps -p "$pid" -o lstart= 2>/dev/null | awk '{$1=$1; print "ps:" $0}'
  fi
}

function _release_owner_identity {
  local pid="$1" start
  start="$(_release_process_start "$pid")"
  [[ -n "$start" ]] || return 1
  printf '%s|%s\n' "$pid" "$start"
}

function _release_owner_identity_valid {
  local identity="$1" pid start
  pid="${identity%%|*}"
  start="${identity#*|}"
  [[ "$identity" == *"|"* && "$pid" =~ ^[0-9]+$ && -n "$start" ]]
}

function _release_owner_is_live {
  local identity="$1" pid start current_start
  _release_owner_identity_valid "$identity" || return 1
  pid="${identity%%|*}"
  start="${identity#*|}"
  kill -0 "$pid" 2>/dev/null || return 1
  current_start="$(_release_process_start "$pid")"
  [[ -n "$current_start" && "$current_start" == "$start" ]]
}

function _release_journal_owner_dir {
  local journal="$1" transaction_dir="$2" target owner_dir base
  if [[ -L "$journal" ]]; then
    target="$(readlink "$journal")"
    base="$(basename "$transaction_dir")"
    [[ "$target" != */* && "$target" == "$base.owner."* ]] || return 1
    owner_dir="$(dirname "$transaction_dir")/$target"
    [[ -d "$owner_dir" && ! -L "$owner_dir" ]] || return 1
    printf '%s\n' "$owner_dir"
  elif [[ -d "$journal" ]]; then
    printf '%s\n' "$journal"
  else
    return 1
  fi
}

function _recover_release_transaction {
  local journal="$1" package_file="$2" lock_file="$3" transaction_dir="$4"
  local owner_dir state tmp_package tmp_lock
  owner_dir="$(_release_journal_owner_dir "$journal" "$transaction_dir")" || return 1
  state="$(cat "$owner_dir/state" 2>/dev/null || true)"
  if [[ "$state" == "prepared" ]]; then
    [[ -f "$owner_dir/package.backup" && -f "$owner_dir/lock.backup" ]] || return 1
    tmp_package="$(mktemp "${package_file}.recovery.XXXXXX")" || return 1
    tmp_lock="$(mktemp "${lock_file}.recovery.XXXXXX")" || { rm -f "$tmp_package"; return 1; }
    cp -p "$owner_dir/package.backup" "$tmp_package" \
      && cp -p "$owner_dir/lock.backup" "$tmp_lock" \
      && mv "$tmp_package" "$package_file" \
      && mv "$tmp_lock" "$lock_file" \
      && _sync_paths "$package_file" "$lock_file" "${package_file%/*}" "${lock_file%/*}" \
      || { rm -f "$tmp_package" "$tmp_lock"; return 1; }
  elif [[ -n "$state" ]]; then
    return 1
  fi
  rm -f "$owner_dir/state" "$owner_dir/state.tmp" && _sync_paths "$owner_dir" || return 1
  rm -f "$owner_dir/package.backup" "$owner_dir/lock.backup"
  rm -rf "$owner_dir/stage"
  _sync_paths "$owner_dir"
}

function _remove_release_journal {
  local journal="$1" transaction_dir="$2" owner_dir
  owner_dir="$(_release_journal_owner_dir "$journal" "$transaction_dir")" || return 1
  if [[ -L "$journal" ]]; then
    rm -f "$journal" && rm -rf "$owner_dir"
  else
    rm -rf "$journal"
  fi
}

function _release_transaction_pending {
  local transaction_dir="$1" journal
  [[ -e "$transaction_dir" || -L "$transaction_dir" ]] && return 0
  for journal in "${transaction_dir}.claim."*.journal; do
    [[ -d "$journal" || -L "$journal" ]] && return 0
  done
  return 1
}

function _cleanup_orphaned_release_claims {
  local transaction_dir="$1" claim owner
  for claim in "${transaction_dir}.claim."*; do
    [[ -f "$claim" && ! -e "$claim.journal" && ! -L "$claim.journal" ]] || continue
    owner="$(cat "$claim" 2>/dev/null || true)"
    _release_owner_is_live "$owner" || rm -f "$claim"
  done
}

function _recover_orphaned_release_journal {
  local transaction_dir="$1" package_file="$2" lock_file="$3" label="$4"
  local journal="" candidate claim owner
  for candidate in "${transaction_dir}.claim."*.journal; do
    [[ -d "$candidate" || -L "$candidate" ]] || continue
    [[ -z "$journal" ]] || fail "Multiple interrupted $label recovery journals found"
    journal="$candidate"
  done
  [[ -n "$journal" ]] || return 0

  claim="${journal%.journal}"
  owner="$(cat "$claim" 2>/dev/null || true)"
  _release_owner_identity_valid "$owner" \
    || fail "$label recovery journal owner is incomplete"
  _release_owner_is_live "$owner" \
    && fail "$label update recovery already running"

  _recover_release_transaction "$journal" "$package_file" "$lock_file" "$transaction_dir" \
    || fail "Failed to recover interrupted $label update"
  _remove_release_journal "$journal" "$transaction_dir" \
    || fail "Failed to clean recovered $label journal"
  rm -f "$claim"
}

function _acquire_release_transaction {
  local transaction_dir="$1" package_file="$2" lock_file="$3" label="$4"
  local identity owner owner_dir pid="${BASHPID:-$$}"
  [[ -z "${RELEASE_TRANSACTION_LOCK:-}" ]] || fail "$label update already running"
  [[ ! -L "$transaction_dir.flock" ]] || fail "$label lock file is a symlink"
  exec 9>> "$transaction_dir.flock" || fail "Failed to open $label lock file"
  _lock_fd 9 || fail "$label update already running"
  RELEASE_TRANSACTION_LOCK="$transaction_dir"
  identity="$(_release_owner_identity "$pid")" || fail "Failed to identify $label update process"
  _cleanup_orphaned_release_claims "$transaction_dir"
  _recover_orphaned_release_journal "$transaction_dir" "$package_file" "$lock_file" "$label"

  if [[ -e "$transaction_dir" || -L "$transaction_dir" ]]; then
    owner_dir="$(_release_journal_owner_dir "$transaction_dir" "$transaction_dir")" \
      || fail "$label update owner directory is invalid"
    owner="$(cat "$owner_dir/pid" 2>/dev/null || true)"
    _release_owner_identity_valid "$owner" || fail "$label update lock owner is incomplete"
    _release_owner_is_live "$owner" && fail "$label update already running"
    _recover_release_transaction "$transaction_dir" "$package_file" "$lock_file" "$transaction_dir" \
      || fail "Failed to recover interrupted $label update"
    _remove_release_journal "$transaction_dir" "$transaction_dir" \
      || fail "Failed to clean recovered $label journal"
  fi

  owner_dir="$(mktemp -d "${transaction_dir}.owner.XXXXXX")" \
    || fail "Failed to create $label update owner"
  printf '%s\n' "$identity" > "$owner_dir/pid" \
    && _sync_paths "$owner_dir/pid" "$owner_dir" \
    || { rm -rf "$owner_dir"; fail "Failed to initialize $label update lock"; }
  ln -s "$(basename "$owner_dir")" "$transaction_dir" 2>/dev/null \
    || { rm -rf "$owner_dir"; fail "Failed to publish $label update lock"; }
}

function _release_release_transaction {
  local transaction_dir="$1" pid identity owner state owner_dir
  [[ -d "$transaction_dir" || -L "$transaction_dir" ]] || return 0
  pid="${BASHPID:-$$}"
  identity="$(_release_owner_identity "$pid")" || return 0
  owner_dir="$(_release_journal_owner_dir "$transaction_dir" "$transaction_dir")" || return 0
  owner="$(cat "$owner_dir/pid" 2>/dev/null || true)"
  state="$(cat "$owner_dir/state" 2>/dev/null || true)"
  [[ "$owner" == "$identity" ]] || return 0
  if [[ "$state" != prepared ]]; then
    _remove_release_journal "$transaction_dir" "$transaction_dir" || return 1
  fi
  RELEASE_TRANSACTION_LOCK=
  exec 9>&-
}

function _install_release_file_pair {
  local staged_package="$1" package_file="$2" staged_lock="$3" lock_file="$4" label="$5" transaction_dir="$6"
  local package_backup="$transaction_dir/package.backup" lock_backup="$transaction_dir/lock.backup"
  if ! cp -p "$package_file" "$package_backup" \
    || ! cp -p "$lock_file" "$lock_backup" \
    || ! cmp -s "$package_file" "$package_backup" \
    || ! cmp -s "$lock_file" "$lock_backup"; then
    rm -f "$package_backup" "$lock_backup" "$staged_package" "$staged_lock"
    fail "Failed to back up $label files"
  fi
  _sync_paths "$package_backup" "$lock_backup" "$transaction_dir" \
    || fail "Failed to persist $label backups"
  printf 'prepared\n' > "$transaction_dir/state.tmp" \
    && _sync_paths "$transaction_dir/state.tmp" "$transaction_dir" \
    && mv "$transaction_dir/state.tmp" "$transaction_dir/state" \
    && _sync_paths "$transaction_dir/state" "$transaction_dir" \
    || fail "Failed to prepare $label transaction journal"

  if ! mv "$staged_package" "$package_file" || ! mv "$staged_lock" "$lock_file" \
    || ! _sync_paths "$package_file" "$lock_file" "${package_file%/*}" "${lock_file%/*}"; then
    rm -f "$staged_package" "$staged_lock"
    _recover_release_transaction "$transaction_dir" "$package_file" "$lock_file" "$transaction_dir" \
      || fail "Failed to recover $label after install failure"
    fail "Failed to install $label files"
  fi
  rm -f "$transaction_dir/state" \
    && _sync_paths "$transaction_dir" \
    || fail "Failed to commit $label transaction journal"
  rm -f "$package_backup" "$lock_backup" \
    || fail "Failed to clean up $label backups"
}

function _update_pi_release_package { _update_npm_release_package pi; }

function _obsidian_headless_archive_url {
  printf 'https://registry.npmjs.org/obsidian-headless/-/obsidian-headless-%s.tgz\n' "$1"
}

function _download_obsidian_headless_package_lock {
  local version url lock_file tmp_dir tarball
  version="$1"
  lock_file="${2:-$DOTFILES_DIR/packages/obsidian-headless-package-lock.json}"
  url="$(_obsidian_headless_archive_url "$version")"
  tmp_dir="$(mktemp -d)" || fail "Failed to create temp dir"
  tarball="${3:-$tmp_dir/obsidian-headless.tgz}"
  if [[ -z "${3:-}" ]]; then
    curl -fsSL "$url" -o "$tarball" \
      || { rm -rf "$tmp_dir"; fail "Failed to download Obsidian Headless archive"; }
  fi
  if ! tar -xOzf "$tarball" package/package-lock.json > "$lock_file" 2>/dev/null; then
    tar -xOzf "$tarball" package/package.json > "$tmp_dir/package.json" \
      || { rm -rf "$tmp_dir"; fail "Failed to extract Obsidian Headless package metadata"; }
    (
      cd "$tmp_dir" \
        && nix develop "path:$DOTFILES_DIR" -c npm install --package-lock-only --ignore-scripts --no-audit --omit=dev >/dev/null
    ) || { rm -rf "$tmp_dir"; fail "Failed to generate Obsidian Headless package lock"; }
    cp "$tmp_dir/package-lock.json" "$lock_file" \
      || { rm -rf "$tmp_dir"; fail "Failed to stage Obsidian Headless package lock"; }
  fi
  rm -rf "$tmp_dir"
}

function _update_obsidian_headless_package { _update_npm_release_package obsidian_headless; }

function _npm_release_version {
  jq -er '.version | strings | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?$"))' "$2" \
    || fail "Failed to read version from $1 release manifest: $2"
}

function _write_npm_release_manifest {
  local label="$1" manifest="$2" version="$3" source_hash="$4" deps_hash="$5" output="${6:-}"
  [[ -f "$manifest" ]] || fail "Missing $label release manifest: $manifest"
  [[ -n "$output" && "$output" != "$manifest" ]] || fail "Separate staging output required for $label"
  jq -en --arg version "$version" --arg sourceHash "$source_hash" --arg npmDepsHash "$deps_hash" '
    select(all($sourceHash, $npmDepsHash; test("^sha256-[A-Za-z0-9+/]{43}=$")))
    | {version: $version, sourceHash: $sourceHash, npmDepsHash: $npmDepsHash}
  ' > "$output" || fail "Failed to write $label release manifest"
}

function _update_npm_release_package {
  local name="$1" label npm_package package_name lock_name legacy_transaction
  case "$name" in
    pi)
      label=Pi npm_package=@earendil-works/pi-coding-agent
      package_name=pi-agent-release.json lock_name=pi-agent-npm-shrinkwrap.json legacy_transaction=pi ;;
    obsidian_headless)
      label="Obsidian Headless" npm_package=obsidian-headless
      package_name=obsidian-headless-release.json lock_name=obsidian-headless-package-lock.json legacy_transaction=obsidian ;;
    *) fail "Unknown npm release: $name" ;;
  esac
  if [[ "$DRY" == "true" ]]; then
    info "Would update $label package from the latest npm release"
    return
  fi

  if _release_transaction_pending "$DOTFILES_DIR/packages/.$legacy_transaction-update.transaction"; then
    fail "Interrupted legacy $label update: recover it with the previous dotfile version before updating the release manifest"
  fi
  local package_file="$DOTFILES_DIR/packages/$package_name"
  local lock_file="$DOTFILES_DIR/packages/$lock_name"
  [[ -f "$package_file" ]] || fail "Missing $label package file: $package_file"
  [[ -f "$lock_file" ]] || fail "Missing $label package lock: $lock_file"
  (
    local transaction_dir="$DOTFILES_DIR/packages/.$legacy_transaction-release-update.transaction"
    local stage_dir="" version current_version tmp_package tmp_lock prefetched src_hash archive deps_hash
    if ! _release_transaction_pending "$transaction_dir"; then
      version="$(_latest_npm_package_version "$npm_package")" || return 1
      current_version="$(_npm_release_version "$label" "$package_file")" || return 1
      if [[ "$current_version" == "$version" ]]; then
        info "$label package already at $version"
        return
      fi
    fi
    trap '[[ -z "$stage_dir" ]] || rm -rf "$stage_dir"; _release_release_transaction "$transaction_dir"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "$label package" || return $?

    version="$(_latest_npm_package_version "$npm_package")" || return 1
    current_version="$(_npm_release_version "$label" "$package_file")" || return 1
    if [[ "$current_version" == "$version" ]]; then
      info "$label package already at $version"
      return
    fi

    info "Updating $label package to $version..."
    _ensure_nix
    stage_dir="$transaction_dir/stage"
    mkdir "$stage_dir" || fail "Failed to create $label staging directory"
    tmp_package="$stage_dir/$package_name"
    tmp_lock="$stage_dir/$lock_name"
    cp -p "$package_file" "$tmp_package" \
      && cp -p "$lock_file" "$tmp_lock" \
      || fail "Failed to stage $label package files"

    if ! prefetched="$(_prefetch_release_source_hash "$label" "$("_${name}_archive_url" "$version")")"; then
      printf '%s\n' "$prefetched"
      return 1
    fi
    IFS=$'\t' read -r src_hash archive <<< "$prefetched"
    "_download_${name}_package_lock" "$version" "$tmp_lock" "$archive" || return $?
    if [[ "$name" == pi ]]; then
      python3 "$DOTFILES_DIR/scripts/pi_package.py" check-lock "$tmp_lock" "$version" \
        || fail "Staged Pi package lock does not match the release"
    else
      jq -e 'type == "object"' "$tmp_lock" >/dev/null || fail "Invalid staged $label package lock"
    fi
    if ! deps_hash="$(_prefetch_release_npm_deps_hash "$label" "$tmp_lock")"; then
      printf '%s\n' "$deps_hash"
      return 1
    fi
    _write_npm_release_manifest "$label" "$package_file" "$version" "$src_hash" "$deps_hash" "$tmp_package" || return $?
    _install_release_file_pair "$tmp_package" "$package_file" "$tmp_lock" "$lock_file" "$label package" "$transaction_dir"
  )
}

function _update_all_dependency_pins {
  _update_nix_installer_pins || return $?
  _update_pi_release_package || return $?
  _update_obsidian_headless_package || return $?
  _run_python_pin_batch \
    pi-extensions "Pi extension closure" \
    webcord "WebCord release" \
    rex "Rex macOS release" \
    anki-zoom "Anki Zoom add-on" \
    firacode "FiraCode Nerd Font" \
    neovim "Neovim plugins"
}

function _refresh_all_dependency_set {
  _update_flake_inputs || return $?
  _update_all_dependency_pins
}

function _refresh_ai_dependency_set {
  _update_pi_release_package
}

function _dependency_git_repository {
  [[ "$(git -C "$DOTFILES_DIR" rev-parse --is-inside-work-tree 2>/dev/null || true)" == "true" ]]
}

function _dependency_update_marker {
  local scope="${1:-full}" git_dir marker
  case "$scope" in
    full) marker=dotfile-dependency-update ;;
    ai) marker=dotfile-ai-update ;;
    *) return 1 ;;
  esac
  git_dir="$(git -C "$DOTFILES_DIR" rev-parse --absolute-git-dir)" || return 1
  printf '%s/%s\n' "$git_dir" "$marker"
}

function _dependency_git_common_dir {
  local common
  common="$(git -C "$DOTFILES_DIR" rev-parse --git-common-dir)" || return 1
  if [[ "$common" != /* ]]; then
    common="$(cd "$DOTFILES_DIR/$common" && pwd -P)" || return 1
  fi
  printf '%s\n' "$common"
}

function _acquire_dependency_update_lock {
  local common legacy owner owner_dir
  [[ -z "${DEPENDENCY_UPDATE_LOCK:-}" ]] || return 1
  common="$(_dependency_git_common_dir)" || return 1
  [[ ! -L "$common/dotfile-dependency-update.flock" ]] || return 1
  exec 8>> "$common/dotfile-dependency-update.flock" || return 1
  _lock_fd 8 || { exec 8>&-; return 1; }

  # Migrate stale legacy ownership only while holding the new stable lock.
  legacy="$common/dotfile-dependency-update.lock"
  if [[ -e "$legacy" || -L "$legacy" ]]; then
    if ! owner_dir="$(_release_journal_owner_dir "$legacy" "$legacy")" \
      || ! owner="$(cat "$owner_dir/pid" 2>/dev/null)" \
      || ! _release_owner_identity_valid "$owner" \
      || _release_owner_is_live "$owner"; then
      exec 8>&-
      return 1
    fi
    _remove_release_journal "$legacy" "$legacy" || { exec 8>&-; return 1; }
  fi
  DEPENDENCY_UPDATE_LOCK="$common/dotfile-dependency-update.flock"
}

function _release_dependency_update_lock {
  local lock="${1:-${DEPENDENCY_UPDATE_LOCK:-}}"
  [[ -n "$lock" ]] || return 0
  [[ "$lock" == "${DEPENDENCY_UPDATE_LOCK:-}" ]] || return 1
  DEPENDENCY_UPDATE_LOCK=
  exec 8>&-
}

function _begin_dependency_update {
  local git_dir common
  git_dir="$(git -C "$DOTFILES_DIR" rev-parse --absolute-git-dir)" \
    || fail "Failed to inspect dependency repository"
  common="$(_dependency_git_common_dir)" || fail "Failed to inspect dependency repository"
  [[ "$git_dir" == "$common" ]] \
    || fail "Linked worktrees are unsupported for dependency updates; use a safe standalone checkout"
  _acquire_dependency_update_lock || fail "Another dependency update is already running"
  trap '_release_dependency_update_lock "${DEPENDENCY_UPDATE_LOCK:-}"' EXIT
  trap '_release_dependency_update_lock "${DEPENDENCY_UPDATE_LOCK:-}"; exit 1' HUP INT TERM
}

function _end_dependency_update {
  _release_dependency_update_lock "${DEPENDENCY_UPDATE_LOCK:-}" || return 1
  DEPENDENCY_UPDATE_LOCK=
  trap - EXIT HUP INT TERM
}

function _dependency_update_fingerprint {
  local tmp untracked_list head untracked fingerprint status=0
  tmp="$(mktemp)" || return 1
  untracked_list="$(mktemp)" || { rm -f "$tmp"; return 1; }
  head="$(git -C "$DOTFILES_DIR" rev-parse HEAD)" \
    || { rm -f "$tmp" "$untracked_list"; return 1; }
  git -C "$DOTFILES_DIR" ls-files --others --exclude-standard -z > "$untracked_list" \
    || { rm -f "$tmp" "$untracked_list"; return 1; }
  (
    printf 'head:%s\n' "$head"
    git -C "$DOTFILES_DIR" diff --binary HEAD -- || exit 1
    while IFS= read -r -d '' untracked; do
      printf 'untracked:%s:' "$untracked"
      _file_sha256 "$DOTFILES_DIR/$untracked" || exit 1
    done < "$untracked_list"
  ) > "$tmp" || status=$?
  if (( status != 0 )); then
    rm -f "$tmp" "$untracked_list"
    return "$status"
  fi
  fingerprint="$(_file_sha256 "$tmp")" \
    || { rm -f "$tmp" "$untracked_list"; return 1; }
  rm -f "$tmp" "$untracked_list"
  printf '%s\n' "$fingerprint"
}

function _dependency_update_pending {
  local scope="${1:-full}" marker status
  if ! _dependency_git_repository; then
    [[ ! -e "$DOTFILES_DIR/.git" ]] || fail "Failed to inspect dependency repository"
    return 1
  fi
  marker="$(_dependency_update_marker "$scope")" || return 1
  [[ -f "$marker" ]] || return 1
  status="$(git -C "$DOTFILES_DIR" status --porcelain)" \
    || fail "Failed to inspect dependency repository"
  if [[ -z "$status" ]]; then
    rm -f "$marker" || fail "Failed to remove stale dependency update marker"
    return 1
  fi
}

function _dependency_update_markers_conflict {
  _dependency_update_pending full && _dependency_update_pending ai
}

function _write_dependency_update_marker {
  local scope="${1:-full}" expected="${2:-}" marker other_scope other_marker fingerprint
  _dependency_git_repository || return 1
  case "$scope" in
    full) other_scope=ai ;;
    ai) other_scope=full ;;
    *) return 1 ;;
  esac
  marker="$(_dependency_update_marker "$scope")" || return 1
  other_marker="$(_dependency_update_marker "$other_scope")" || return 1
  [[ ! -e "$other_marker" && -n "$expected" ]] || return 1
  fingerprint="$(_dependency_update_fingerprint)" || return 1
  [[ "$fingerprint" == "$expected" ]] || return 1
  printf '%s\n' "$fingerprint" > "$marker.tmp" \
    && mv "$marker.tmp" "$marker"
}

function _validate_pending_dependency_update {
  local scope="${1:-full}" marker expected actual
  marker="$(_dependency_update_marker "$scope")" || fail "Failed to find pending dependency update"
  expected="$(cat "$marker" 2>/dev/null || true)"
  actual="$(_dependency_update_fingerprint)" || fail "Failed to inspect pending dependency update"
  [[ -n "$expected" && "$expected" == "$actual" ]] \
    || fail "Pending dependency update changed; review or discard it before retrying"
}

function _refresh_dependency_set {
  local updater="${1:-_refresh_all_dependency_set}" scope="${2:-full}" source_dir="$DOTFILES_DIR" result status=0
  DEPENDENCY_UPDATE_FINGERPRINT=
  _dependency_git_repository || return 1
  result="$(mktemp)" || return 1

  (
    local worktree="" patch="" base_fingerprint="" fingerprint="" base expected actual update_status
    _cleanup_dependency_refresh() {
      [[ -z "$worktree" ]] || git -C "$source_dir" worktree remove --force "$worktree" >/dev/null 2>&1 || true
      rm -f "$patch" "$base_fingerprint" "$fingerprint"
    }
    trap _cleanup_dependency_refresh EXIT
    trap 'exit 1' HUP INT TERM

    worktree="$(mktemp -d)" || exit 1
    rmdir "$worktree" || exit 1
    patch="$(mktemp)" || exit 1
    base_fingerprint="$(mktemp)" || exit 1
    fingerprint="$(mktemp)" || exit 1
    git -C "$source_dir" worktree add --quiet --detach "$worktree" HEAD || exit 1

    (
      export DOTFILES_DIR="$worktree"
      cd "$worktree" || exit 1
      _dependency_update_fingerprint > "$base_fingerprint" || exit 1
      "$updater" || exit 1
      update_status="$(git status --porcelain)" || exit 1
      [[ -z "$update_status" ]] || _validate_dependency_update "$scope" || exit 1
      _dependency_update_fingerprint > "$fingerprint" || exit 1
      git add -A || exit 1
      git diff --cached --binary HEAD -- > "$patch" || exit 1
    )

    local source_status
    source_status="$(git -C "$source_dir" status --porcelain)" || exit 1
    [[ -z "$source_status" ]] || exit 1
    base="$(<"$base_fingerprint")"
    actual="$(_dependency_update_fingerprint)" || exit 1
    [[ -n "$base" && "$actual" == "$base" ]] || exit 1
    if [[ -s "$patch" ]]; then
      git -C "$source_dir" apply --binary "$patch" || exit 1
    fi
    expected="$(<"$fingerprint")"
    actual="$(_dependency_update_fingerprint)" || exit 1
    if [[ -z "$expected" || "$actual" != "$expected" ]]; then
      [[ ! -s "$patch" ]] || git -C "$source_dir" apply --reverse --binary "$patch" >/dev/null 2>&1 || true
      exit 1
    fi
    printf '%s\n' "$expected" > "$result"
  ) || status=$?

  if (( status != 0 )); then
    rm -f "$result"
    return "$status"
  fi
  DEPENDENCY_UPDATE_FINGERPRINT="$(cat "$result")" \
    || { rm -f "$result"; return 1; }
  rm -f "$result"
  [[ -n "$DEPENDENCY_UPDATE_FINGERPRINT" ]] || return 1
}

function _finish_dependency_update {
  [[ "$DRY" == "true" ]] && return
  local scope="${1:-full}" marker
  _dependency_git_repository || return 0
  marker="$(_dependency_update_marker "$scope")" || return 1
  rm -f "$marker" "$marker.tmp"
}

function _is_dotfiles_github_url {
  grep -Eiq '^(https://([^/@[:space:]]+@)?github\.com(:443)?/|(ssh|git\+ssh|ssh\+git)://([^/@[:space:]]+@)?(github\.com(:22)?|ssh\.github\.com:443)/|([^/@[:space:]]+@)?github\.com:/?)QuanDo2000/dotfiles(\.git)?/?$'
}

function _unverified_dotfiles_ssh_remote {
  local url="$1" authority destination host
  local -a port=()
  grep -Eiq '^((ssh|git\+ssh|ssh\+git)://[^/]+/|[^/:]+:/?)QuanDo2000/dotfiles(\.git)?/?$' <<< "$url" || return 1
  # A custom Git transport can use a different config than ssh -G.
  [[ -z "${GIT_SSH_COMMAND:-}${GIT_SSH:-}" ]] \
    && ! git -C "$DOTFILES_DIR" config --get core.sshCommand >/dev/null || return 0
  if [[ "$url" == *://* ]]; then
    authority="${url#*://}"
    authority="${authority%%/*}"
    destination="${authority%%:*}"
    [[ "$authority" == "$destination" ]] || port=(-p "${authority##*:}")
  else
    destination="${url%%:*}"
  fi
  host="$(timeout 15s ssh -G ${port[@]+"${port[@]}"} -- "$destination" 2>/dev/null \
    | awk '$1 == "hostname" { print tolower($2) }')" || return 0
  [[ -z "$host" || "$host" == github.com || "$host" == ssh.github.com ]]
}

function _require_published_dependency_pins {
  [[ "$DRY" == false ]] && _dependency_git_repository || return 0
  local ref=refs/dotfile/published-dependencies receipt parent path merge_base merged_tree head_tree dirs
  receipt="$(git -C "$DOTFILES_DIR" for-each-ref --format='%(objectname)' "$ref")" \
    || fail "Could not inspect the published dependency snapshot"
  [[ -n "$receipt" ]] || return 0
  _require_clean_dependency_tree
  parent="$(git -C "$DOTFILES_DIR" show -s --format='%P' "$receipt")" \
    || fail "Could not read the published dependency snapshot"
  # Compare the published paths, not the commit ID: GitHub rebase changes it.
  # debt: if the PR was abandoned or the pins were superseded, review the receipt before deleting its local ref manually.
  if ! git -C "$DOTFILES_DIR" diff --name-only -z --no-renames "$parent" "$receipt" -- \
    | while IFS= read -r -d '' path; do
        git -C "$DOTFILES_DIR" --literal-pathspecs diff --quiet "$receipt" HEAD -- "$path" || exit 1
      done; then
    # A rebase can retain independent changes to the same files. An in-memory
    # merge which leaves HEAD unchanged also proves the published changes landed.
    merge_base="$(git -C "$DOTFILES_DIR" merge-base HEAD "$receipt")" \
      && [[ "$merge_base" == "$parent" ]] \
      && merged_tree="$(git -C "$DOTFILES_DIR" merge-tree --write-tree HEAD "$receipt" 2>/dev/null)" \
      && head_tree="$(git -C "$DOTFILES_DIR" rev-parse 'HEAD^{tree}')" \
      && [[ "$merged_tree" == "$head_tree" ]] \
      || fail "Published dependency pins are not in this checkout. Integrate the published update and pull before activating again."
  fi
  # The ref is shared, but only the standalone checkout can publish and retire it.
  dirs="$(git -C "$DOTFILES_DIR" rev-parse --path-format=absolute --git-dir --git-common-dir)" \
    || fail "Could not verify ownership of the published dependency snapshot"
  [[ "$dirs" == *$'\n'* && "${dirs%%$'\n'*}" == "${dirs#*$'\n'}" ]] || return 0
  git -C "$DOTFILES_DIR" update-ref -d "$ref" "$receipt" \
    || fail "Could not clear the integrated dependency snapshot"
}

# Only the repository's Tests push workflow on this signed commit can release it.
# Classify the immutable Git objects, not filenames reported by the working tree.
# Unknown schemas, multiple releases and dependency graph changes need review.
_routine_dependency_candidate() {
  python3 - "$DOTFILES_DIR" "$1" "$2" "$3" <<'PY'
import json, re, subprocess, sys
repo, base, tree, scope = sys.argv[1:]
def git(*args):
    return subprocess.check_output(['git', '-C', repo, *args])
def unique(pairs):
    if len(dict(pairs)) != len(pairs): raise ValueError('duplicate field')
    return dict(pairs)
def load(rev, path):
    return json.loads(git('show', rev + ':' + path), object_pairs_hook=unique)
def require(ok):
    if not ok: raise ValueError('non-routine change')
def routine():
    raw = git('diff-tree', '--no-commit-id', '-r', '--raw', '--no-renames', '-z', base, tree).split(b'\0')
    require(raw.pop() == b'' and len(raw) in (2, 4))
    require(all(r.startswith(b':100644 100644 ') and r.endswith(b' M') for r in raw[::2]))
    paths = {p.decode() for p in raw[1::2]}
    pi = 'packages/pi-agent-release.json'
    lock = 'packages/pi-agent-npm-shrinkwrap.json'
    web = 'packages/webcord-release.json'
    font = 'packages/firacode-nerd-font-release.json'
    require(scope in ('ai', 'full'))
    if paths == {pi, lock}: path = pi
    elif scope == 'full' and paths in ({web}, {font}): path = next(iter(paths))
    else: raise ValueError('unexpected pin set')
    old, new = (load(rev, path) for rev in (base, tree))
    v, w = old['version'], new['version']
    require(re.fullmatch(r'[1-9][0-9]*\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)', v))
    prefix, patch = v.rsplit('.', 1)
    require(w == prefix + '.' + str(int(patch) + 1))
    if path == font:
        require(set(old) == set(new) == {'version','url','sha256'})
        for item in (old, new):
            require(item['url'] == 'https://github.com/ryanoasis/nerd-fonts/releases/download/v' + item['version'] + '/FiraCode.zip')
            require(re.fullmatch('[0-9a-f]{64}', item['sha256']))
        require(old['sha256'] != new['sha256'])
        return
    hashes = {'sourceHash','npmDepsHash'} if path == pi else {'sourceHash'}
    require(set(old) == set(new) == hashes | {'version'})
    for key in hashes:
        require(old[key] != new[key] and all(re.fullmatch(r'sha256-[A-Za-z0-9+/]{43}=', d[key]) for d in (old,new)))
    if path == pi:
        a,b = (load(rev,lock) for rev in (base,tree))
        require(a['name'] == '@earendil-works/pi-coding-agent' and a['lockfileVersion'] == 3)
        require(a['version'] == a['packages']['']['version'] == v)
        a['version'] = a['packages']['']['version'] = w
        require(a == b)
try: routine()
except (ValueError, KeyError, TypeError, AttributeError, subprocess.CalledProcessError): sys.exit(1)
PY
}

_stage_dependency_candidate() {
  local remote="$1" head="$2" ref="refs/heads/deliver/deps-$2" tip
  tip="$(timeout 60s git -C "$DOTFILES_DIR" ls-remote --refs "$remote" "$ref")" || return 1
  if [[ -z "$tip" ]]; then
    timeout 120s git -C "$DOTFILES_DIR" push --no-follow-tags --force-with-lease="$ref:" "$remote" "$head:$ref" || return 1
    tip="$(timeout 60s git -C "$DOTFILES_DIR" ls-remote --refs "$remote" "$ref")" || return 1
  fi
  [[ "$tip" == "$head"$'\t'"$ref" ]]
}

_dependency_ci_passed() {
  local head="$1" branch="deliver/deps-$1" api=repos/QuanDo2000/dotfiles/actions run key jobs latest
  local deadline=$((SECONDS + 2700)) state missing=0
  while :; do
    run="$(timeout 45s gh api --hostname github.com "$api/workflows/test.yml/runs?event=push&branch=$branch&head_sha=$head&per_page=1")" || return 1
    state="$(jq -er --arg sha "$head" --arg branch "$branch" '
      if .total_count == 0 and .workflow_runs == [] then "waiting" else
      select(.total_count == 1 and (.workflow_runs | length) == 1) | .workflow_runs[0] |
      select(.head_sha == $sha and .head_branch == $branch and .event == "push" and
        .path == ".github/workflows/test.yml" and .repository.full_name == "QuanDo2000/dotfiles") | .status end
    ' <<< "$run")" || return 1
    case "$state" in
      completed) break ;;
      waiting|queued|in_progress|requested|pending)
        if [[ "$state" == waiting ]]; then
          missing=$((missing + 1))
          (( missing <= 4 )) || return 1
        fi
        (( SECONDS < deadline )) && sleep 30 || return 1 ;;
      *) return 1 ;;
    esac
  done
  key="$(jq -er --arg sha "$head" --arg branch "$branch" '
    select(.total_count == 1 and (.workflow_runs | length) == 1) | .workflow_runs[0] |
    select(.head_sha == $sha and .head_branch == $branch and .event == "push" and
      .path == ".github/workflows/test.yml" and .repository.full_name == "QuanDo2000/dotfiles" and
      .status == "completed" and .conclusion == "success") | "\(.id)/attempts/\(.run_attempt)"
  ' <<< "$run")" && [[ "$key" =~ ^[1-9][0-9]*/attempts/[1-9][0-9]*$ ]] || return 1
  jobs="$(timeout 45s gh api --hostname github.com "$api/runs/$key/jobs?per_page=100")" || return 1
  jq -e --arg sha "$head" --arg key "$key" '
    ["platform-plan", "bash-linux", "bash-macos", "windows-quick-start", "powershell", "nix", "Required CI"] as $required |
    .total_count == ($required|length) and ([.jobs[].name]|sort) == ($required|sort) and
    all(.jobs[]; .head_sha == $sha and "\(.run_id)/attempts/\(.run_attempt)" == $key and
      .status == "completed" and .conclusion == "success")
  ' <<< "$jobs" >/dev/null || return 1
  # Reject a rerun started while we were reading the job list.
  latest="$(timeout 45s gh api --hostname github.com "$api/runs/${key%%/*}")" || return 1
  jq -e --arg sha "$head" --arg key "$key" '
    .head_sha == $sha and "\(.id)/attempts/\(.run_attempt)" == $key and
    .status == "completed" and .conclusion == "success"
  ' <<< "$latest" >/dev/null
}

_publish_github_dependency_update() (
  local scope="$1" remote="$2" base="$3" subject="$4" local_ref="$5"
  local work tree head main main_head
  # Compare the same original objects that GitHub receives.
  export GIT_TERMINAL_PROMPT=0 GIT_NO_REPLACE_OBJECTS=1
  git -C "$DOTFILES_DIR" diff --cached --quiet HEAD -- \
    || fail "Unexpected staged changes; leaving the activated dependency update pending"
  work="$(mktemp -d)" || fail "Failed to stage dependency candidate"
  _cleanup_dependency_candidate() {
    if [[ -d "$work/checkout" ]]; then
      git -C "$DOTFILES_DIR" worktree remove --force "$work/checkout" || return 1
    fi
    rm -f "$work/index" "$work/patch" "$work/signers"
    rmdir "$work"
  }
  trap '_cleanup_dependency_candidate || warn "Could not remove disposable dependency workspace: $work"' EXIT
  trap 'exit 1' HUP INT TERM

  # Commit only the activated snapshot, without advancing the local upstream branch.
  tree="$(
    export GIT_INDEX_FILE="$work/index"
    git -C "$DOTFILES_DIR" read-tree "$base" && git -C "$DOTFILES_DIR" add -A \
      && git -C "$DOTFILES_DIR" write-tree \
      && git -C "$DOTFILES_DIR" diff --cached --binary --no-ext-diff "$base" -- > "$work/patch"
  )" || fail "Failed to snapshot validated dependency changes"
  _validate_pending_dependency_update "$scope"
  git -C "$DOTFILES_DIR" apply --reverse --check "$work/patch" \
    || fail "Validated dependency changes cannot be cleared safely; leaving them pending"
  main="$(timeout 60s git -C "$DOTFILES_DIR" ls-remote --refs "$remote" refs/heads/main)" \
    || fail "Could not inspect main before publishing; leaving changes pending"
  if [[ "$main" != "$base"$'\t'refs/heads/main ]]; then
    # A previous push may have succeeded even if the client lost its response.
    # debt: Recover from the first-parent history only within 100 commits; older updates need manual review.
    main_head="${main%%$'\t'*}"
    [[ "$main" == "$main_head"$'\t'refs/heads/main && "$main_head" =~ ^[0-9a-f]{40}$ ]] \
      && timeout 120s git -C "$DOTFILES_DIR" fetch --no-tags --no-write-fetch-head "$remote" "$main_head" \
      && head="$(git -C "$DOTFILES_DIR" rev-list --first-parent --ancestry-path --max-count=100 "$base..$main_head" | tail -n 1)" \
      && [[ -n "$head" && "$(git -C "$DOTFILES_DIR" show -s --format='%P %T' "$head")" == "$base $tree" ]] \
      || fail "GitHub main changed before publication; leaving dependency changes pending for review"
  else
    _routine_dependency_candidate "$base" "$tree" "$scope" \
      || fail "Dependency update requires compatibility review before staging; leaving changes pending"
    local candidate_ref="refs/dotfile/ci/$base/$tree"
    head="$(git -C "$DOTFILES_DIR" for-each-ref --format='%(objectname)' "$candidate_ref")" \
      || fail "Cannot inspect the signed CI candidate"
    if [[ -z "$head" ]]; then
      git -C "$DOTFILES_DIR" worktree add --quiet --detach "$work/checkout" "$base" \
        && git -C "$work/checkout" apply --index "$work/patch" \
        && git -C "$work/checkout" commit -S -m "$subject" \
        && head="$(git -C "$work/checkout" rev-parse HEAD)" \
        && [[ "$(git -C "$work/checkout" show -s --format='%P %T' "$head")" == "$base $tree" ]] \
        || fail "Could not commit the validated dependency snapshot; leaving changes pending"
      git -C "$DOTFILES_DIR" update-ref "$candidate_ref" "$head" "" \
        || fail "Could not retain signed CI candidate; leaving changes pending"
    else
      # Managed SSH profiles specify a public signing key, not an allowed-signers list.
      local pubkey
      local -a verify_opts=()
      if [[ "$(git -C "$DOTFILES_DIR" config --get gpg.format)" == ssh ]] \
        && ! git -C "$DOTFILES_DIR" config --get gpg.ssh.allowedSignersFile >/dev/null; then
        pubkey="$(git -C "$DOTFILES_DIR" config --path --get user.signingkey)" \
          && [[ "$pubkey" == /*.pub && -f "$pubkey" ]] \
          && awk 'NR==1 && $1=="ssh-ed25519" && NF>=2 { print "updater", $1, $2; ok=1 } END { exit !(ok && NR==1) }' "$pubkey" > "$work/signers" \
          || fail "Cannot establish the configured SSH signing identity; leaving changes pending"
        verify_opts=(-c "gpg.ssh.allowedSignersFile=$work/signers")
      fi
      [[ "$head" =~ ^[0-9a-f]{40}$ && "$(git -C "$DOTFILES_DIR" show -s --format='%P %T' "$head")" == "$base $tree" ]] \
        && git -C "$DOTFILES_DIR" "${verify_opts[@]}" verify-commit "$head" \
        || fail "Cannot verify retained signed candidate; check trusted signers. Leaving changes pending"
    fi
    _validate_pending_dependency_update "$scope"
    _stage_dependency_candidate "$remote" "$head" \
      || fail "Cannot confirm the CI staging ref for $head; leaving changes pending"
    _dependency_ci_passed "$head" \
      || fail "Cross-platform CI not verified for $head; leaving changes pending for review or retry"
    [[ "$(git -C "$DOTFILES_DIR" symbolic-ref --quiet HEAD)" == "$local_ref" ]] \
      && git -C "$DOTFILES_DIR" diff --cached --quiet HEAD -- \
      || fail "Checkout changed during CI; leaving changes pending"
    [[ "$(git -C "$DOTFILES_DIR" remote get-url --push --all "$remote")" == "$push_urls" ]] \
      && [[ "$(git -C "$DOTFILES_DIR" remote get-url --all "$remote")" == "$fetch_urls" ]] \
      && [[ "$(timeout 60s git -C "$DOTFILES_DIR" ls-remote --refs "$remote" "refs/heads/deliver/deps-$head")" == "$head"$'\t'"refs/heads/deliver/deps-$head" ]] \
      || fail "Remote or staging ref changed during CI; leaving changes pending"
    _validate_pending_dependency_update "$scope"
    # The verified single parent is the exact leased tip: never rewrite history.
    timeout 120s git -C "$DOTFILES_DIR" push --no-follow-tags --force-with-lease="refs/heads/main:$base" "$remote" "$head:refs/heads/main" \
      || fail "Could not push the signed fast-forward to main; leaving changes pending. Check the Git push error above (including any branch ruleset rejection)."
  fi
  main="$(timeout 60s git -C "$DOTFILES_DIR" ls-remote --refs "$remote" refs/heads/main)" \
    || fail "Could not read back main; leaving dependency changes pending"
  main_head="${main%%$'\t'*}"
  [[ "$main" == "$main_head"$'\t'refs/heads/main && "$main_head" =~ ^[0-9a-f]{40}$ ]] \
    && timeout 120s git -C "$DOTFILES_DIR" fetch --no-tags --no-write-fetch-head "$remote" "$main_head" \
    && git -C "$DOTFILES_DIR" merge-base --is-ancestor "$head" "$main_head" \
    || fail "Could not verify the candidate on main; leaving dependency changes pending for review"
  _validate_pending_dependency_update "$scope"
  [[ "$(git -C "$DOTFILES_DIR" symbolic-ref --quiet HEAD)" == "$local_ref" ]] \
    || fail "Local branch changed; leaving dependency changes pending for review"
  # Keep the activated commit reachable until the checkout contains its pins.
  local receipt_ref=refs/dotfile/published-dependencies receipt
  receipt="$(git -C "$DOTFILES_DIR" for-each-ref --format='%(objectname)' "$receipt_ref")" \
    && { [[ "$receipt" == "$head" ]] || { [[ -z "$receipt" ]] \
      && git -C "$DOTFILES_DIR" update-ref "$receipt_ref" "$head" ""; }; } \
    || fail "main advanced, but the activated snapshot could not be recorded"
  git -C "$DOTFILES_DIR" diff --cached --quiet HEAD -- \
    && git -C "$DOTFILES_DIR" apply --reverse "$work/patch" \
    || fail "main advanced, but local changes could not be cleared safely"
  if ! git -C "$DOTFILES_DIR" merge --ff-only "$head"; then
    if [[ "$(git -C "$DOTFILES_DIR" symbolic-ref --quiet HEAD)" == "$local_ref" \
      && "$(git -C "$DOTFILES_DIR" rev-parse HEAD)" == "$base" \
      && -z "$(git -C "$DOTFILES_DIR" status --porcelain)" ]] \
      && git -C "$DOTFILES_DIR" apply "$work/patch"; then
      fail "main advanced but local fast-forward failed; validated edits restored for retry"
    fi
    fail "main advanced but local fast-forward failed; the published snapshot is retained. Review the checkout and pull before activating again."
  fi
  _require_published_dependency_pins
  git -C "$DOTFILES_DIR" update-ref -d "refs/dotfile/ci/$base/$tree" "$head" \
    || warn "Could not retire the local CI candidate ref"
  info "Confirmed activated dependency commit $head on main" --force
)

function _publish_dependency_update {
  [[ "$DRY" == "true" ]] && return
  local scope="${1:-full}" status branch remote merge upstream ahead behind subject validation_base fetch_urls push_urls github=false
  local skip_neovim="${DOTFILE_DOCTOR_SKIP_NEOVIM_RUNTIME:-false}"
  status="$(git -C "$DOTFILES_DIR" status --porcelain)" \
    || fail "Failed to inspect dependency repository"
  [[ -n "$status" ]] || return 0
  _validate_pending_dependency_update "$scope"
  branch="$(git -C "$DOTFILES_DIR" symbolic-ref --quiet --short HEAD)" \
    || fail "Dependency update requires a branch"
  remote="$(git -C "$DOTFILES_DIR" config --get "branch.$branch.remote")" \
    || fail "Dependency update branch has no upstream remote"
  merge="$(git -C "$DOTFILES_DIR" config --get "branch.$branch.merge")" \
    || fail "Dependency update branch has no upstream branch"
  if [[ "$merge" == refs/heads/main ]]; then
    fetch_urls="$(git -C "$DOTFILES_DIR" remote get-url --all "$remote")" \
      && push_urls="$(git -C "$DOTFILES_DIR" remote get-url --push --all "$remote")" \
      || fail "Failed to inspect dependency update remote URLs"
    if _is_dotfiles_github_url <<< "$fetch_urls"$'\n'"$push_urls"; then
      if [[ "$fetch_urls" == *$'\n'* || "$push_urls" == *$'\n'* ]] \
        || ! _is_dotfiles_github_url <<< "$fetch_urls" || ! _is_dotfiles_github_url <<< "$push_urls"; then
        fail "Expected one fetch and one push URL for QuanDo2000/dotfiles; leaving changes pending"
      fi
      github=true
    else
      local url
      while IFS= read -r url; do
        if _unverified_dotfiles_ssh_remote "$url"; then
          fail "Cannot verify the QuanDo2000/dotfiles SSH remote; use a canonical GitHub URL and rerun dotfile update"
        fi
      done <<< "$fetch_urls"$'\n'"$push_urls"
    fi
  fi
  upstream="${remote}/${merge#refs/heads/}"
  git -C "$DOTFILES_DIR" fetch "$remote" \
    || fail "Failed to fetch dependency update remote"
  ahead="$(git -C "$DOTFILES_DIR" rev-list --count "$upstream..HEAD")" \
    || fail "Failed to compare dependency update branch"
  [[ "$ahead" == 0 ]] \
    || fail "Dependency update branch has unpublished commits; push them before updating"

  validation_base="$(git -C "$DOTFILES_DIR" rev-parse HEAD)" \
    || fail "Failed to record dependency validation base"
  subject="chore: update dependencies"
  [[ "$scope" != ai ]] || subject="chore: update AI dependencies"
  if [[ "$github" == true ]]; then
    # AI-only updates do not reconcile the Neovim runtime.
    [[ "$scope" != ai ]] || skip_neovim=true
    DOTFILE_DOCTOR_SKIP_NIX_EVAL=true DOTFILE_DOCTOR_SKIP_NEOVIM_RUNTIME="$skip_neovim" doctor \
      || fail "Activated dependency checks failed; leaving changes pending"
    _publish_github_dependency_update "$scope" "$remote" "$validation_base" "$subject" "refs/heads/$branch" || return $?
    dependency_live_checked=true
    return
  fi
  git -C "$DOTFILES_DIR" add -A \
    && git -C "$DOTFILES_DIR" commit -m "$subject" \
    || fail "Failed to commit dependency update"
  git -C "$DOTFILES_DIR" fetch "$remote" \
    || fail "Failed to refresh dependency update remote"
  behind="$(git -C "$DOTFILES_DIR" rev-list --count "HEAD..$upstream")" \
    || fail "Failed to compare dependency update branch"
  if (( behind > 0 )); then
    git -C "$DOTFILES_DIR" rebase "$upstream" \
      || fail "Dependency update rebase needs manual conflict resolution"
    _validate_dependency_update "$scope" "$validation_base" \
      || fail "Rebased dependency checks failed; refusing publication"
  fi
  git -C "$DOTFILES_DIR" push "$remote" "HEAD:${merge#refs/heads/}" \
    || fail "Failed to push dependency update"
}

function _require_clean_dependency_tree {
  [[ "$DRY" == "true" ]] && return
  _dependency_git_repository || fail "Dependency update requires a Git repository"
  local status
  status="$(git -C "$DOTFILES_DIR" status --porcelain)" \
    || fail "Failed to inspect dependency repository"
  [[ -z "$status" ]] || fail "Dependency update requires a clean repository"
}

function _validate_dependency_update {
  if [[ "$DRY" == "true" ]]; then
    info "Would run full dependency checks before activation"
    return
  fi
  env -u DOTFILE_CHECK_IN_DEV_SHELL DOTFILE_CHECK_DEPLOYED_ROLE=1 bash "$DOTFILES_DIR/scripts/check.sh" \
    || fail "Dependency checks failed; refusing activation"
}

function _approve_dependency_update {
  [[ "$DRY" == "true" ]] && return
  _dependency_git_repository || fail "Dependency update requires a Git repository"
  local status untracked untracked_list diff_status
  status="$(git -C "$DOTFILES_DIR" status --porcelain)" \
    || fail "Failed to inspect dependency repository"
  [[ -n "$status" ]] || return 0
  git -C "$DOTFILES_DIR" status --short || fail "Failed to show dependency status"
  git -C "$DOTFILES_DIR" diff -- || fail "Failed to show dependency diff"
  git -C "$DOTFILES_DIR" diff --cached -- || fail "Failed to show staged dependency diff"
  untracked_list="$(mktemp)" || fail "Failed to inspect untracked dependency files"
  git -C "$DOTFILES_DIR" ls-files --others --exclude-standard > "$untracked_list" \
    || { rm -f "$untracked_list"; fail "Failed to inspect untracked dependency files"; }
  while IFS= read -r untracked; do
    if git -C "$DOTFILES_DIR" diff --no-index -- /dev/null "$DOTFILES_DIR/$untracked"; then
      :
    else
      diff_status=$?
      if (( diff_status > 1 )); then
        rm -f "$untracked_list"
        fail "Failed to show untracked dependency diff"
      fi
    fi
  done < "$untracked_list"
  rm -f "$untracked_list"
  info "Automatically approving validated dependency changes"
}

function update_nix_installer_pins {
  info "Updating pinned Nix installer checksums..."
  _update_nix_installer_pins
  success "Finished updating pinned Nix installer checksums"
}

function update_obsidian_headless_release {
  info "Updating pinned Obsidian Headless package..."
  _update_obsidian_headless_package
  success "Finished updating pinned Obsidian Headless package"
}
