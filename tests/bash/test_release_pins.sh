#!/usr/bin/env bash
# Pinned Pi and Obsidian Headless release update tests.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/package_helpers.sh"

test_npm_version_reads_latest_dist_tag_not_other_versions() {
  curl() { printf '%s\n' '{"dist-tags":{"latest":"1.2.3","next":"2.0.0"},"version":"9.9.9"}'; }
  assert_equals '1.2.3' "$(_latest_npm_package_version fixture)"
}

test_npm_version_preserves_prerelease_and_build_suffixes() {
  curl() { printf '%s\n' '{"dist-tags":{"latest":"1.2.3-rc.1+build.42"}}'; }
  assert_equals '1.2.3-rc.1+build.42' "$(_latest_npm_package_version fixture)"
}

test_npm_version_rejects_invalid_metadata() {
  local response output status
  curl() { printf '%s\n' "$response"; }
  for response in \
    '{"version":"1.2.3"}' \
    '{"dist-tags":{"latest":null}}' \
    '{"dist-tags":{"latest":123}}' \
    '{"dist-tags":{"latest":""}}' \
    '{"dist-tags":{"latest":"node build.js"}}' \
    '{"dist-tags":{"latest":"1.2.3/../../other"}}' \
    '{"dist-tags":{"latest":"1.2.3"'; do
    status=0
    output="$(_latest_npm_package_version fixture 2>&1)" || status=$?
    assert_equals 1 "$status"
    assert_contains "$output" 'Failed to parse latest fixture version'
  done
}

test_release_writer_requires_separate_staging_output() {
  local package_file="$TEST_TMPDIR/package.nix" destination output status
  for destination in '' "$package_file"; do
    printf '{ version = "1.0.0"; }\n' > "$package_file"
    status=0
    output="$(_write_npm_release_manifest fixture "$package_file" 2.0.0 sha256-src sha256-deps "$destination" 2>&1)" || status=$?
    assert_equals 1 "$status"
    assert_contains "$output" 'Separate staging output required'
    assert_equals '{ version = "1.0.0"; }' "$(<"$package_file")"
  done
}

test_update_all_dependency_pins_runs_every_managed_updater() {
  local calls="$TEST_TMPDIR/calls.log" name
  for name in \
    _update_nix_installer_pins \
    _update_pi_release_package \
    _update_obsidian_headless_package; do
    eval "$name() { printf '%s\\n' '$name' >> '$calls'; }"
  done

  _run_python_pin_batch() { printf '%s\n' _run_python_pin_batch >> "$calls"; }
  _update_all_dependency_pins

  assert_equals $'_update_nix_installer_pins\n_update_pi_release_package\n_update_obsidian_headless_package\n_run_python_pin_batch' "$(<"$calls")"

  for name in \
    _update_nix_installer_pins _update_pi_release_package \
    _update_obsidian_headless_package; do
    unset -f "$name"
  done
  unset -f _run_python_pin_batch
}

test_dependency_refresh_stops_after_failed_release() {
  local calls="$TEST_TMPDIR/calls" status=0
  _update_nix_installer_pins() { :; }
  _update_pi_release_package() { return 42; }
  _update_obsidian_headless_package() { echo obsidian >> "$calls"; }
  _run_python_pin_batch() { echo batch >> "$calls"; }

  _update_all_dependency_pins || status=$?
  assert_equals 42 "$status"
  status=0
  _refresh_ai_dependency_set || status=$?
  assert_equals 42 "$status"
  [[ ! -e "$calls" ]] || echo '  refresh continued after failed release' >> "$ERROR_FILE"
}

prepare_dependency_publication() {
  local remote="$TEST_TMPDIR/remote.git" repo="$TEST_TMPDIR/repo" other="$TEST_TMPDIR/other" managed_tail="${1:-}"
  git init -q --bare "$remote"
  git clone -q "$remote" "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  git -C "$repo" config commit.gpgsign false
  printf 'initial\n%s' "$managed_tail" > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  git -C "$repo" branch -M main
  git -C "$repo" push -qu origin main
  git --git-dir="$remote" symbolic-ref HEAD refs/heads/main

  git clone -q "$remote" "$other"
  git -C "$other" config user.email test@example.com
  git -C "$other" config user.name Test
  printf 'upstream\n' > "$other/upstream"
  git -C "$other" add upstream
  git -C "$other" commit -qm upstream
  git -C "$other" push -q origin main

  printf 'updated\n%s' "$managed_tail" > "$repo/managed"
  DOTFILES_DIR="$repo"
  DRY=false
  _dependency_update_fingerprint > "$(_dependency_update_marker full)"
}

test_dependency_no_change_approval_and_publication_succeed() {
  local repo="$TEST_TMPDIR/clean-repo" operation status
  git init -q "$repo"
  DOTFILES_DIR="$repo"
  DRY=false
  for operation in _approve_dependency_update _publish_dependency_update; do
    status=0
    "$operation" || status=$?
    assert_equals 0 "$status"
  done
}

test_dependency_publish_rebases_and_pushes_update() {
  prepare_dependency_publication
  local repo="$DOTFILES_DIR" remote="$TEST_TMPDIR/remote.git" validation_base
  validation_base="$(git -C "$repo" rev-parse HEAD)"
  _validate_dependency_update() {
    [[ "$1" == full && "$2" == "$validation_base" ]] || return 1
    git -C "$DOTFILES_DIR" rev-parse HEAD > "$TEST_TMPDIR/validated-head"
  }
  _publish_dependency_update full

  assert_file_exists "$TEST_TMPDIR/validated-head"
  assert_equals "$(git -C "$repo" rev-parse HEAD)" "$(cat "$TEST_TMPDIR/validated-head" 2>/dev/null || true)"
  assert_equals "" "$(git -C "$repo" status --short)"
  assert_equals "chore: update dependencies" "$(git -C "$repo" log -1 --format=%s)"
  assert_equals "$(git -C "$repo" rev-parse HEAD)" "$(git --git-dir="$remote" rev-parse main)"
  assert_equals "upstream" "$(<"$repo/upstream")"
}


test_dependency_publish_does_not_push_failed_rebase_validation() {
  prepare_dependency_publication
  local remote="$TEST_TMPDIR/remote.git" before output status=0
  before="$(git --git-dir="$remote" rev-parse main)"
  _validate_dependency_update() { return 1; }

  output="$(_publish_dependency_update full 2>&1)" || status=$?

  assert_equals 1 "$status"
  assert_equals "$before" "$(git --git-dir="$remote" rev-parse main)"
  assert_contains "$output" 'refusing publication'
}

prepare_github_main_dependency_publication() {
  prepare_dependency_publication
  local repo="$DOTFILES_DIR" remote="$TEST_TMPDIR/remote.git" before
  before="$(git --git-dir="$remote" rev-parse main)"
  command git -C "$repo" fetch -q origin
  command git -C "$repo" reset -q --mixed "$before"
  printf 'upstream\n' > "$repo/upstream"
  printf 'initial\n' > "$repo/managed"
  mkdir -p "$repo/packages"
  local manifest="$repo/packages/webcord-release.json"
  printf '{"version":"4.14.0","sourceHash":"sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}\n' > "$manifest"
  command git -C "$repo" add packages
  command git -C "$repo" commit -qm 'Pin WebCord'
  command git -C "$repo" push -q origin main
  printf '{"version":"4.14.1","sourceHash":"sha256-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA="}\n' > "$manifest"
  _dependency_update_fingerprint > "$(_dependency_update_marker full)"
  # Disposable fixture identity, never the user's signing key.
  ssh-keygen -q -t ed25519 -N '' -f "$TEST_TMPDIR/test-signing" || return
  command git -C "$repo" config gpg.format ssh
  command git -C "$repo" config user.signingkey "$TEST_TMPDIR/test-signing"
  printf 'test@example.com %s\n' "$(<"$TEST_TMPDIR/test-signing.pub")" > "$TEST_TMPDIR/signers"
  command git -C "$repo" config gpg.ssh.allowedSignersFile "$TEST_TMPDIR/signers"
  # Substitute the remote identity; Git pushes to a real bare repo.
  git() {
    if [[ "${3:-} ${4:-}" == 'remote get-url' ]]; then
      if [[ "$5" == --push ]]; then
        printf '%s\n' ssh://git@ssh.github.com:443/QuanDo2000/dotfiles.git
      else
        printf '%s\n' https://test-user@github.com/QuanDo2000/dotfiles.git
      fi
    elif [[ "${3:-} ${4:-}" == 'merge --ff-only' && "${REJECT_LOCAL_MERGE:-}" == true ]]; then
      return 1
    else
      command git "$@"
    fi
  }
  doctor() { [[ "$DOTFILE_DOCTOR_SKIP_NIX_EVAL" == true && -f "$DOTFILES_DIR/packages/webcord-release.json" ]]; }
  mkdir "$TEST_TMPDIR/bin"
  local git_binary
  git_binary="$(type -P git)" || return
  export GIT_FIXTURE_BINARY="$git_binary"
  export PATH="$TEST_TMPDIR/bin:$PATH" PUBLICATION_FIXTURE="$TEST_TMPDIR"
  cat > "$TEST_TMPDIR/bin/git" <<'SH'
#!/usr/bin/env bash
if [[ "${3:-}" == push ]]; then
  if [[ "${!#}" == *:refs/heads/deliver/deps-* ]]; then
    printf '%s\n' "${!#}" >> "$PUBLICATION_FIXTURE/stages"
    exec "$GIT_FIXTURE_BINARY" "$@"
  fi
  printf '%s\n' "${!#}" >> "$PUBLICATION_FIXTURE/pushes"
  if [[ "${LOSE_MAIN_PUSH_RESPONSE:-}" == true ]]; then
    "$GIT_FIXTURE_BINARY" "$@" || exit $?
    exit 1
  fi
fi
exec "$GIT_FIXTURE_BINARY" "$@"
SH
  chmod +x "$TEST_TMPDIR/bin/git"
  cat > "$TEST_TMPDIR/bin/gh" <<'SH'
#!/usr/bin/env bash
set -eu
touch "$PUBLICATION_FIXTURE/gh-called"
[[ "$1 $2 $3" == 'api --hostname github.com' ]] || exit 1
api=repos/QuanDo2000/dotfiles/actions
sha=$(git -C "$PUBLICATION_FIXTURE/repo" for-each-ref --format='%(objectname)' refs/dotfile/ci/)
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || exit 1
mode=${CI_CASE:-ok}
[[ $(git --git-dir="$PUBLICATION_FIXTURE/remote.git" rev-parse "refs/heads/deliver/deps-$sha") == "$sha" ]] || exit 1
case "$4" in
  "$api/workflows/test.yml/runs?event=push&branch=deliver/deps-$sha&head_sha=$sha&per_page=1")
    [[ $mode != unavailable ]] || exit 1
    if [[ $mode == absent || ( $mode == delayed && ! -e $PUBLICATION_FIXTURE/seen ) ]]; then
      touch "$PUBLICATION_FIXTURE/seen"
      printf '%s\n' '{"total_count":0,"workflow_runs":[]}'
      exit 0
    fi
    jq -n --arg sha "$sha" --arg mode "$mode" '{total_count:1,workflow_runs:[{
      id:42,run_attempt:1,head_sha:(if $mode=="wrong" then "other" else $sha end),
      head_branch:("deliver/deps-"+$sha),event:"push",path:".github/workflows/test.yml",
      repository:{full_name:"QuanDo2000/dotfiles"},status:"completed",conclusion:"success"}]}' ;;
  "$api/runs/42/attempts/1/jobs?per_page=100")
    jq -n --arg sha "$sha" --arg mode "$mode" '{total_count:7,jobs:[
      ["platform-plan","bash-linux","bash-macos","windows-quick-start","powershell","nix","Required CI"][] |
      {name:.,run_id:42,run_attempt:1,head_sha:$sha,status:"completed",conclusion:"success"} |
      if .name!="powershell" then . elif $mode=="missing" then empty elif $mode=="pending" then .status="queued"
      elif $mode=="failure" or $mode=="skipped" then .conclusion=$mode elif $mode=="mixed" then .run_attempt=2 else . end]}' ;;
  "$api/runs/42")
    if [[ $mode == drift ]]; then
      git --git-dir="$PUBLICATION_FIXTURE/remote.git" update-ref "refs/heads/deliver/deps-$sha" refs/heads/main
    fi
    jq -n --arg sha "$sha" --arg mode "$mode" '{id:42,run_attempt:(if $mode=="rerun" then 2 else 1 end),head_sha:$sha,status:"completed",conclusion:"success"}' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$TEST_TMPDIR/bin/gh"
  sleep() { [[ $1 == 30 ]] && touch "$TEST_TMPDIR/waited"; }
}

test_github_dependency_ci_holds_and_resumes_exact_signed_head() {
  prepare_github_main_dependency_publication || return
  local before candidate='' current output status mode
  before="$(git -C "$DOTFILES_DIR" rev-parse HEAD)"
  command git -C "$DOTFILES_DIR" config --unset gpg.ssh.allowedSignersFile
  for mode in unavailable absent wrong missing pending failure skipped mixed rerun; do
    if [[ -n "$candidate" ]]; then
      command git -C "$DOTFILES_DIR" config user.signingkey "$TEST_TMPDIR/test-signing.pub"
    fi
    status=0
    output="$(CI_CASE="$mode" _publish_dependency_update full 2>&1)" || status=$?
    assert_equals 1 "$status"
    assert_contains "$output" 'Cross-platform CI not verified'
    current="$(git -C "$DOTFILES_DIR" for-each-ref --format='%(objectname)' refs/dotfile/ci/)"
    candidate=${candidate:-$current}
    assert_equals "$candidate" "$current"
    assert_equals "$before" "$(git --git-dir="$TEST_TMPDIR/remote.git" rev-parse main)"
    assert_equals "$before" "$(git -C "$DOTFILES_DIR" rev-parse HEAD)"
    [[ ! -e "$TEST_TMPDIR/pushes" ]] || return 1
    _validate_pending_dependency_update full
  done
  output="$(_publish_dependency_update full 2>&1)" || { printf '%s\n' "$output" >&2; return 1; }
  assert_equals "$candidate" "$(git --git-dir="$TEST_TMPDIR/remote.git" rev-parse main)"
  assert_equals "$candidate:refs/heads/deliver/deps-$candidate" "$(<"$TEST_TMPDIR/stages")"
  assert_equals '' "$(git -C "$DOTFILES_DIR" for-each-ref refs/dotfile/ci/)"
}

test_github_staging_ref_drift_blocks_main_and_never_overwrites() {
  prepare_github_main_dependency_publication || return
  local before head output status=0
  before="$(git -C "$DOTFILES_DIR" rev-parse HEAD)"
  output="$(CI_CASE=drift _publish_dependency_update full 2>&1)" || status=$?
  assert_equals 1 "$status"
  assert_contains "$output" 'staging ref changed'
  head="$(git -C "$DOTFILES_DIR" for-each-ref --format='%(objectname)' refs/dotfile/ci/)"
  status=0
  output="$(_publish_dependency_update full 2>&1)" || status=$?
  assert_equals 1 "$status"
  assert_contains "$output" 'Cannot confirm the CI staging ref'
  assert_equals "$before" "$(git --git-dir="$TEST_TMPDIR/remote.git" rev-parse "refs/heads/deliver/deps-$head")"
  assert_equals "$before" "$(git --git-dir="$TEST_TMPDIR/remote.git" rev-parse main)"
  [[ ! -e "$TEST_TMPDIR/pushes" ]] || return 1
  _validate_pending_dependency_update full
}

test_routine_dependency_policy_accepts_only_narrow_pi_and_font_updates() {
  local repo="$TEST_TMPDIR/policy" base tree pin
  mkdir -p "$repo/packages"
  git init -q "$repo"
  DOTFILES_DIR="$repo"
  cp "$REPO_DIR"/packages/{pi-agent-release,pi-agent-npm-shrinkwrap,firacode-nerd-font-release}.json "$repo/packages/"
  git -C "$repo" add packages
  base="$(git -C "$repo" write-tree)"
  python3 - "$repo/packages" <<'PY'
from pathlib import Path
import sys, json
root = Path(sys.argv[1])
for p in root.glob('*.json'):
    d = json.loads(p.read_text())
    v = d['version']
    prefix, patch = v.rsplit('.',1)
    d['version'] = prefix + '.' + str(int(patch)+1)
    if 'url' in d:
        d['url'] = d['url'].replace(v, d['version'])
        d['sha256'] = 'a'*64
    elif 'packages' in d:
        d['packages']['']['version'] = d['version']
    else:
        d['sourceHash'] = 'sha256-'+'A'*43+'='
        d['npmDepsHash'] = 'sha256-'+'B'*42+'A='
    p.write_text(json.dumps(d))
PY
  git -C "$repo" add packages/pi-agent-release.json packages/pi-agent-npm-shrinkwrap.json 2>/dev/null || return 1
  tree="$(git -C "$repo" write-tree)"
  _routine_dependency_candidate "$base" "$tree" ai || return 1
  pin=packages/pi-agent-npm-shrinkwrap.json
  jq '.packages[""].dependencies.extra="1.0.0"' "$repo/$pin" > "$repo/changed"
  mv "$repo/changed" "$repo/$pin"
  git -C "$repo" add "$pin"
  if _routine_dependency_candidate "$base" "$(git -C "$repo" write-tree)" ai; then return 1; fi
  git -C "$repo" read-tree "$base"
  git -C "$repo" add packages/firacode-nerd-font-release.json
  tree="$(git -C "$repo" write-tree)"
  _routine_dependency_candidate "$base" "$tree" full || return 1
  if _routine_dependency_candidate "$base" "$tree" ai; then return 1; fi
}

test_github_nonroutine_changes_never_stage() {
  prepare_github_main_dependency_publication || return
  local before output status version file="$DOTFILES_DIR/packages/webcord-release.json"
  before="$(git -C "$DOTFILES_DIR" rev-parse HEAD)"
  for version in 4.15.0 5.0.0 4.14.2 4.14.1-beta 4.13.9 4.14.1; do
    printf '{"version":"%s","sourceHash":"sha256-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA="}\n' "$version" > "$file"
    if [[ $version == 4.14.1 ]]; then printf 'unexpected\n' > "$DOTFILES_DIR/managed"; fi
    _dependency_update_fingerprint > "$(_dependency_update_marker full)"
    status=0
    output="$(_publish_dependency_update full 2>&1)" || status=$?
    assert_equals 1 "$status"
    assert_contains "$output" 'compatibility review'
    [[ ! -e "$TEST_TMPDIR/stages" && ! -e "$TEST_TMPDIR/pushes" && ! -e "$TEST_TMPDIR/gh-called" ]] || return 1
    assert_equals "$before" "$(git --git-dir="$TEST_TMPDIR/remote.git" rev-parse main)"
    _validate_pending_dependency_update full
  done
}

test_github_main_dependency_publication_pushes_signed_commit_after_ci() {
  prepare_github_main_dependency_publication || return
  local repo="$DOTFILES_DIR" remote="$TEST_TMPDIR/remote.git" before output head
  before="$(git -C "$repo" rev-parse HEAD)"
  output="$(CI_CASE=delayed _publish_dependency_update full 2>&1)" || { printf '%s\n' "$output" >&2; return 1; }
  [[ -e "$TEST_TMPDIR/waited" ]] || return 1
  head="$(git -C "$repo" rev-parse HEAD)"
  assert_contains "$output" 'Confirmed activated dependency commit'
  assert_equals "$head:refs/heads/main" "$(<"$TEST_TMPDIR/pushes")"
  assert_equals true "$([[ -e "$TEST_TMPDIR/gh-called" ]] && echo true || echo false)"
  assert_equals "$head" "$(git --git-dir="$remote" rev-parse main)"
  assert_equals "$before" "$(git -C "$repo" show -s --format=%P HEAD)"
  git -C "$repo" verify-commit "$head" || return
  assert_equals '' "$(git -C "$repo" status --porcelain)"
  assert_equals '4.14.1' "$(jq -r .version "$repo/packages/webcord-release.json")"
}

test_github_main_dependency_publication_preserves_edits_on_rejection() {
  prepare_github_main_dependency_publication || return
  local repo="$DOTFILES_DIR" remote="$TEST_TMPDIR/remote.git" before output status=0
  before="$(git -C "$repo" rev-parse HEAD)"
  cat > "$remote/hooks/pre-receive" <<'SH'
#!/usr/bin/env bash
read -r _ _ ref
[[ $ref == refs/heads/main ]] || exit 0
printf '%s\n' 'Required CI is expected' >&2
exit 1
SH
  chmod +x "$remote/hooks/pre-receive"
  output="$(_publish_dependency_update full 2>&1)" || status=$?
  assert_equals 1 "$status"
  assert_contains "$output" 'Required CI is expected'
  assert_contains "$output" 'leaving changes pending'
  assert_equals "$before" "$(git --git-dir="$remote" rev-parse main)"
  assert_equals "$before" "$(git -C "$repo" rev-parse HEAD)"
  _validate_pending_dependency_update full
}

test_github_main_dependency_publication_recovers_after_lost_push_response() {
  prepare_github_main_dependency_publication || return
  local repo="$DOTFILES_DIR" remote="$TEST_TMPDIR/remote.git" before output status=0 head advanced
  before="$(git -C "$repo" rev-parse HEAD)"
  output="$(LOSE_MAIN_PUSH_RESPONSE=true _publish_dependency_update full 2>&1)" || status=$?
  assert_equals 1 "$status"
  head="$(git --git-dir="$remote" rev-parse main)"
  assert_equals "$before" "$(git -C "$repo" show -s --format=%P "$head")"
  assert_equals "$before" "$(git -C "$repo" rev-parse HEAD)"
  _validate_pending_dependency_update full
  # Another publisher advances main after our successful push lost its response.
  advanced="$(git -C "$repo" commit-tree "$head^{tree}" -p "$head" -m 'Concurrent update')" || return
  "$GIT_FIXTURE_BINARY" -C "$repo" push -q origin "$advanced:refs/heads/main" || return
  status=0
  output="$(REJECT_LOCAL_MERGE=true _publish_dependency_update full 2>&1)" || status=$?
  assert_equals 1 "$status"
  assert_contains "$output" 'validated edits restored for retry'
  _validate_pending_dependency_update full
  output="$(_publish_dependency_update full 2>&1)" || { printf '%s\n' "$output" >&2; return 1; }
  assert_equals "$head:refs/heads/main" "$(<"$TEST_TMPDIR/pushes")"
  assert_equals "$advanced" "$(git --git-dir="$remote" rev-parse main)"
  assert_equals "$head" "$(git -C "$repo" rev-parse HEAD)"
  assert_equals '' "$(git -C "$repo" status --porcelain)"
  assert_equals '' "$(git -C "$repo" for-each-ref refs/dotfile/published-dependencies)"
  assert_equals '4.14.1' "$(jq -r .version "$repo/packages/webcord-release.json")"
}

test_python_pin_batch_uses_one_nix_develop_and_preserves_order() {
  local calls="$TEST_TMPDIR/pin-batch.log"
  nix() {
    printf '%s\n' "$*" >> "$calls"
    return 0
  }
  DRY=false
  _run_python_pin_batch \
    pi-extensions "Pi extension closure" \
    webcord "WebCord release"

  assert_equals "1" "$(wc -l < "$calls")"
  assert_contains "$(<"$calls")" "pi-extensions webcord"
  unset -f nix
}

test_all_dependency_pin_updaters_dry_run_without_network() {
  DRY=true
  curl() { printf 'Unexpected curl in dry-run mode\n' >> "$ERROR_FILE"; return 99; }
  git() { return 99; }
  npm() { return 99; }

  local output status=0
  output="$(_update_all_dependency_pins 2>&1)" || status=$?

  assert_equals "0" "$status"
  assert_contains "$output" "Would update Pi package from the latest npm release"
  assert_contains "$output" "Would update Obsidian Headless package from the latest npm release"
  for label in \
    "Nix installer" \
    "Pi extension closure" "WebCord" "Anki Zoom" \
    "FiraCode Nerd Font" "Neovim plugins"; do
    assert_contains "$output" "$label"
  done
  assert_not_contains "$output" "Windows Anki add-ons"

  unset -f curl git npm
}

test_dependency_clean_check_detects_dirty_linked_worktree() {
  local repository="$TEST_TMPDIR/repository" worktree="$TEST_TMPDIR/worktree" old_dotfiles="$DOTFILES_DIR"
  git init -q "$repository"
  git -C "$repository" config user.email test@example.com
  git -C "$repository" config user.name Test
  printf 'clean\n' > "$repository/file"
  git -C "$repository" add file
  git -C "$repository" commit -qm initial
  git -C "$repository" worktree add -q "$worktree"
  printf 'dirty\n' >> "$worktree/file"
  DOTFILES_DIR="$worktree"

  local output status=0
  output="$(_require_clean_dependency_tree 2>&1)" || status=$?

  assert_equals "1" "$status"
  assert_contains "$output" "requires a clean repository"
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_fingerprint_binds_head() {
  local repo="$TEST_TMPDIR/head-fingerprint" old_dotfiles="$DOTFILES_DIR" before after
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'content\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  DOTFILES_DIR="$repo"
  before="$(_dependency_update_fingerprint)"
  git -C "$repo" commit --allow-empty -qm next
  after="$(_dependency_update_fingerprint)"
  [[ "$before" != "$after" ]] || echo "  fingerprint must include HEAD" >> "$ERROR_FILE"
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_marker_rejects_unvalidated_state() {
  local repo="$TEST_TMPDIR/marker-state" old_dotfiles="$DOTFILES_DIR" expected status=0
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'clean\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  printf 'validated\n' > "$repo/managed"
  DOTFILES_DIR="$repo"
  expected="$(_dependency_update_fingerprint)"
  printf 'tampered\n' > "$repo/managed"

  _write_dependency_update_marker ai "$expected" || status=$?

  assert_equals "1" "$status"
  if [[ -e "$repo/.git/dotfile-ai-update" ]]; then
    echo "  marker must not record unvalidated state" >> "$ERROR_FILE"
  fi
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_marker_requires_validated_fingerprint() {
  local repo="$TEST_TMPDIR/marker-expected" old_dotfiles="$DOTFILES_DIR" status=0
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'clean\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  printf 'changed\n' > "$repo/managed"
  DOTFILES_DIR="$repo"

  _write_dependency_update_marker ai || status=$?

  assert_equals "1" "$status"
  if [[ -e "$repo/.git/dotfile-ai-update" ]]; then
    echo "  marker must require validated fingerprint" >> "$ERROR_FILE"
  fi
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_fingerprint_fails_when_git_inspection_fails() {
  local old_dotfiles="$DOTFILES_DIR" status=0
  DOTFILES_DIR="$TEST_TMPDIR/fingerprint-failure"
  mkdir -p "$DOTFILES_DIR"
  git() {
    case "$*" in
      *'rev-parse HEAD'*) printf '0123456789012345678901234567890123456789\n' ;;
      *'ls-files --others'*) : ;;
      *'diff --binary HEAD'*) return 1 ;;
      *) return 1 ;;
    esac
  }

  _dependency_update_fingerprint >/dev/null || status=$?

  assert_equals "1" "$status"
  unset -f git
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_pending_reports_git_inspection_failure() {
  local repo="$TEST_TMPDIR/pending-git-failure" old_dotfiles="$DOTFILES_DIR" output status=0
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'clean\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  printf 'changed\n' > "$repo/managed"
  DOTFILES_DIR="$repo"
  printf 'fingerprint\n' > "$repo/.git/dotfile-ai-update"
  git() {
    if [[ "$*" == *'status --porcelain'* ]]; then return 1; fi
    command git "$@"
  }

  output="$(_dependency_update_pending ai 2>&1)" || status=$?

  assert_equals "1" "$status"
  assert_contains "$output" "Failed to inspect dependency repository"
  unset -f git
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_update_lock_is_shared_by_linked_worktrees() {
  if ! declare -F _acquire_dependency_update_lock >/dev/null; then
    echo "  missing dependency update lock" >> "$ERROR_FILE"
    return
  fi
  local repo="$TEST_TMPDIR/common-lock" worktree="$TEST_TMPDIR/common-lock-worktree"
  local old_dotfiles="$DOTFILES_DIR" lock status=0
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  : > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  git -C "$repo" worktree add -q "$worktree"
  DOTFILES_DIR="$repo"
  _acquire_dependency_update_lock
  lock="$DEPENDENCY_UPDATE_LOCK"
  DOTFILES_DIR="$worktree"

  _acquire_dependency_update_lock >/dev/null || status=$?

  assert_equals "1" "$status"
  DOTFILES_DIR="$repo"
  _release_dependency_update_lock "$lock"
  DEPENDENCY_UPDATE_LOCK=
  git -C "$repo" worktree remove --force "$worktree"
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_update_lock_rejects_live_owner() {
  if ! declare -F _acquire_dependency_update_lock >/dev/null; then
    echo "  missing dependency update lock" >> "$ERROR_FILE"
    return
  fi
  local repo="$TEST_TMPDIR/dependency-lock" old_dotfiles="$DOTFILES_DIR" lock status=0
  git init -q "$repo"
  DOTFILES_DIR="$repo"
  _acquire_dependency_update_lock
  lock="$DEPENDENCY_UPDATE_LOCK"

  _acquire_dependency_update_lock >/dev/null || status=$?

  assert_equals "1" "$status"
  _release_dependency_update_lock "$lock"
  DEPENDENCY_UPDATE_LOCK=
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_stale_lock_cannot_be_stolen_from_new_owner() {
  RELEASE_SCRIPT="$REPO_DIR/scripts/releases.sh" LOCK_ROOT="$TEST_TMPDIR" python3 - <<'PY'
import os
from pathlib import Path
import select
import subprocess

root = Path(os.environ['LOCK_ROOT'])
lock = root / 'dotfile-dependency-update.lock'
owner = root / (lock.name + '.owner.stale')
owner.mkdir()
(owner / 'pid').write_text('99999999|dead\n')
lock.symlink_to(owner.name)
base = '''source "$RELEASE_SCRIPT"
_dependency_git_common_dir() { printf '%s\\n' "$LOCK_ROOT"; }
'''
# Pause the old check-then-rename takeover precisely at its race window.
pause = '''mv() {
  if [[ "$1" == "$LOCK_ROOT/dotfile-dependency-update.lock" ]]; then
    echo TAKEOVER
    read -r _
  fi
  command mv "$@"
}
'''
acquire = '''if _acquire_dependency_update_lock; then
  echo ACQUIRED
  read -r _
  _release_dependency_update_lock
else
  echo DENIED
fi
'''
def start(script):
    return subprocess.Popen(['bash', '-c', base + script + acquire],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def line(process):
    assert select.select([process.stdout], [], [], 10)[0], 'lock operation timed out'
    return process.stdout.readline().strip()
processes = []
try:
    slow = start(pause)
    processes.append(slow)
    first = line(slow)
    assert first in ('TAKEOVER', 'ACQUIRED'), first
    fast = start('')
    processes.append(fast)
    second = line(fast)
    if first == 'TAKEOVER':
        assert second == 'ACQUIRED', second
        slow.stdin.write('continue\n')
        slow.stdin.flush()
        assert line(slow) == 'DENIED', 'stale takeover stole a live owner lock'
    else:
        assert second == 'DENIED', 'two live processes acquired the same lock'
finally:
    for process in processes:
        process.communicate('release\n', timeout=10)
PY
}

test_update_locks_survive_contention_and_release_after_process_death() {
  RELEASE_SCRIPT="$REPO_DIR/scripts/releases.sh" LOCK_ROOT="$TEST_TMPDIR" python3 - <<'PY'
import os
from pathlib import Path
import select
import subprocess

root = Path(os.environ['LOCK_ROOT'])
base = '''source "$RELEASE_SCRIPT"
fail() { printf '%s\\n' "$*" >&2; exit 1; }
_dependency_git_common_dir() { printf '%s\\n' "$LOCK_ROOT"; }
'''
for kind in ('dependency', 'release'):
    if kind == 'dependency':
        acquire = '_acquire_dependency_update_lock || exit 1\n'
        lock = root / 'dotfile-dependency-update.flock'
        prepare = ''
    else:
        (root / 'package').write_text('old package')
        (root / 'lock').write_text('old lock')
        acquire = '_acquire_release_transaction "$LOCK_ROOT/transaction" "$LOCK_ROOT/package" "$LOCK_ROOT/lock" fixture\n'
        lock = root / 'transaction.flock'
        prepare = '''cp "$LOCK_ROOT/package" "$LOCK_ROOT/transaction/package.backup"
cp "$LOCK_ROOT/lock" "$LOCK_ROOT/transaction/lock.backup"
echo prepared > "$LOCK_ROOT/transaction/state"
echo partial > "$LOCK_ROOT/package"
'''
    owner = subprocess.Popen(['bash', '-c', base + acquire + prepare + 'echo HELD; read -r _'],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        assert select.select([owner.stdout], [], [], 10)[0], 'acquisition timed out'
        assert owner.stdout.readline().strip() == 'HELD'
        inode = lock.stat().st_ino
        contender = subprocess.run(['bash', '-c', base + acquire], capture_output=True, timeout=10)
        assert contender.returncode != 0, f'{kind}: admitted concurrent owner'
    finally:
        owner.kill()
        owner.communicate(timeout=10)
    successor = subprocess.run(['bash', '-c', base + acquire], capture_output=True, timeout=10)
    assert successor.returncode == 0, successor.stderr
    assert lock.stat().st_ino == inode, 'stable lock file was replaced'
    if kind == 'release':
        assert (root / 'package').read_text() == 'old package'
        assert (root / 'lock').read_text() == 'old lock'
PY
}

test_dependency_marker_rejects_opposite_scope() {
  local repo="$TEST_TMPDIR/marker-conflict" old_dotfiles="$DOTFILES_DIR" status=0
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'clean\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  printf 'changed\n' > "$repo/managed"
  DOTFILES_DIR="$repo"
  local expected
  expected="$(_dependency_update_fingerprint)"
  _write_dependency_update_marker full "$expected"

  _write_dependency_update_marker ai "$expected" || status=$?

  assert_equals "1" "$status"
  if [[ -e "$repo/.git/dotfile-ai-update" ]]; then
    echo "  conflicting AI marker must not be written" >> "$ERROR_FILE"
  fi
  DOTFILES_DIR="$old_dotfiles"
}

test_non_git_dependency_refresh_fails_without_mutation() {
  local root="$TEST_TMPDIR/non-git-refresh" old_dotfiles="$DOTFILES_DIR" status=0
  mkdir -p "$root"
  printf 'old\n' > "$root/managed"
  DOTFILES_DIR="$root"
  _test_live_refresh() { printf 'changed\n' > "$DOTFILES_DIR/managed"; }
  _validate_dependency_update() { :; }

  _refresh_dependency_set _test_live_refresh || status=$?

  assert_equals "1" "$status"
  assert_equals "old" "$(<"$root/managed")"
  unset -f _test_live_refresh _validate_dependency_update
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_markers_are_scoped() {
  local repo="$TEST_TMPDIR/scoped-marker" old_dotfiles="$DOTFILES_DIR"
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'clean\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  printf 'changed\n' > "$repo/managed"
  DOTFILES_DIR="$repo"
  local expected
  expected="$(_dependency_update_fingerprint)"

  _write_dependency_update_marker ai "$expected"

  assert_file_exists "$repo/.git/dotfile-ai-update"
  if [[ -e "$repo/.git/dotfile-dependency-update" ]]; then
    echo "  AI update must not write full dependency marker" >> "$ERROR_FILE"
  fi
  assert_exit_code 0 _dependency_update_pending ai
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_refresh_runs_selected_updater_in_isolated_worktree() {
  local repo="$TEST_TMPDIR/selected-refresh" old_dotfiles="$DOTFILES_DIR" source_dir="$TEST_TMPDIR/source-path"
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'old\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  DOTFILES_DIR="$repo"
  source_dir="$repo"
  _test_ai_refresh() {
    [[ "$DOTFILES_DIR" != "$source_dir" ]] || return 1
    printf 'ai\n' > "$DOTFILES_DIR/managed"
  }
  _validate_dependency_update() { [[ "$1" == ai && "$(<"$DOTFILES_DIR/managed")" == ai ]]; }

  _refresh_dependency_set _test_ai_refresh ai

  assert_equals "ai" "$(<"$repo/managed")"
  unset -f _test_ai_refresh _validate_dependency_update
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_refresh_skips_validation_when_pins_do_not_change() {
  local repo old_dotfiles="$DOTFILES_DIR" calls="$TEST_TMPDIR/no-change-validation.log"
  repo="$TEST_TMPDIR/no-change-refresh"
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'unchanged\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  DOTFILES_DIR="$repo"
  : > "$calls"
  _test_no_change_refresh() { :; }
  _validate_dependency_update() { printf 'validate\n' >> "$calls"; }

  _refresh_dependency_set _test_no_change_refresh

  assert_equals "" "$(<"$calls")"
  unset -f _test_no_change_refresh _validate_dependency_update
  DOTFILES_DIR="$old_dotfiles"
}

test_dependency_refresh_preserves_concurrent_changes() {
  local repo
  repo="$TEST_TMPDIR/repo"
  mkdir -p "$repo"
  git -C "$repo" init -q
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'old\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial

  if (
    SOURCE_REPO="$repo"
    DOTFILES_DIR="$repo"
    _update_flake_inputs() {
      printf 'updated\n' > "$DOTFILES_DIR/managed"
      printf 'concurrent\n' > "$SOURCE_REPO/concurrent"
    }
    _update_all_dependency_pins() { :; }
    _validate_dependency_update() { :; }
    _refresh_dependency_set
  ); then
    fail_soft "dependency refresh should reject concurrent changes"
  fi

  assert_equals "old" "$(<"$repo/managed")"
  assert_equals "concurrent" "$(<"$repo/concurrent")"
}

test_dependency_refresh_uses_isolated_worktree() {
  local repo status refresh_status=0
  repo="$TEST_TMPDIR/repo"
  mkdir -p "$repo"
  git -C "$repo" init -q
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'old\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial

  (
    DOTFILES_DIR="$repo"
    _update_flake_inputs() { printf 'new\n' > "$DOTFILES_DIR/managed"; }
    _update_all_dependency_pins() { printf 'added\n' > "$DOTFILES_DIR/added"; }
    _validate_dependency_update() { [[ "$(<"$DOTFILES_DIR/managed")" == "new" ]]; }
    _refresh_dependency_set
  ) || refresh_status=$?

  assert_equals "0" "$refresh_status"
  assert_equals "new" "$(<"$repo/managed")"
  assert_equals "added" "$(<"$repo/added")"
  status="$(git -C "$repo" status --short)"
  assert_contains "$status" ' M managed'
  assert_contains "$status" '?? added'
  assert_equals "1" "$(git -C "$repo" worktree list --porcelain | grep -c '^worktree ')"

  local releases
  releases="$(<"$REPO_DIR/scripts/releases.sh")"
  assert_not_contains "$releases" 'git -C "$DOTFILES_DIR" reset --hard HEAD'
  assert_not_contains "$releases" 'git -C "$DOTFILES_DIR" clean -fd'
}

test_dependency_approval_shows_full_diff_before_activation() {
  local releases
  releases="$(<"$REPO_DIR/scripts/releases.sh")"

  assert_contains "$releases" 'git -C "$DOTFILES_DIR" diff --'
  assert_contains "$releases" 'git -C "$DOTFILES_DIR" diff --cached --'
  assert_contains "$releases" 'git -C "$DOTFILES_DIR" ls-files --others --exclude-standard'
}

test_dependency_approval_is_automatic_after_validation() {
  local repo="$TEST_TMPDIR/repo" output status=0
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'old\n' > "$repo/managed"
  git -C "$repo" add managed
  git -C "$repo" commit -qm initial
  printf 'new\n' > "$repo/managed"
  DOTFILES_DIR="$repo"
  DRY=false
  FORCE=false

  output="$(_approve_dependency_update </dev/null 2>&1)" || status=$?

  assert_equals "0" "$status"
  assert_contains "$output" '+new'
  assert_contains "$output" 'Automatically approving validated dependency changes'
  assert_not_contains "$output" 'Activate these dependency changes?'
}

test_npm_prefetch_uses_repo_locked_nixpkgs() {
  local releases flake
  releases="$(<"$REPO_DIR/scripts/releases.sh")"
  flake="$(<"$REPO_DIR/flake.nix")"

  assert_contains "$releases" 'path:$DOTFILES_DIR#prefetch-npm-deps'
  assert_not_contains "$releases" 'nixpkgs#prefetch-npm-deps'
  assert_contains "$flake" 'packages.x86_64-linux.prefetch-npm-deps = linuxPkgs.prefetch-npm-deps;'
  assert_contains "$flake" 'packages.aarch64-darwin.prefetch-npm-deps = darwinPkgs.prefetch-npm-deps;'
}

test_release_owner_identity_rejects_pid_reuse() {
  local pid="${BASHPID:-$$}" start status=0
  start="$(_release_process_start "$pid")"

  _release_owner_is_live "$pid|wrong start" || status=$?
  assert_equals "1" "$status"
  status=0
  _release_owner_is_live "$pid|$start" || status=$?
  assert_equals "0" "$status"
}

test_release_transaction_fails_closed_on_incomplete_lock_owner() {
  local package_file="$TEST_TMPDIR/package.nix"
  local lock_file="$TEST_TMPDIR/package-lock.json"
  local transaction_dir="$TEST_TMPDIR/release.transaction"
  printf 'package\n' > "$package_file"
  printf 'lock\n' > "$lock_file"
  mkdir -p "$transaction_dir"
  printf 'initializing\n' > "$transaction_dir/partial"

  local output exit_code=0
  output=$(_acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "test release" 2>&1) || exit_code=$?

  assert_equals "1" "$exit_code"
  assert_contains "$output" "update lock owner is incomplete"
  if [[ ! -d "$transaction_dir" ]]; then
    echo "  FAILED: incomplete update lock should remain for manual inspection" >> "$ERROR_FILE"
  fi
}

test_release_transaction_rejects_linked_owner_directory() {
  local package_file="$TEST_TMPDIR/package.nix"
  local lock_file="$TEST_TMPDIR/package-lock.json"
  local transaction_dir="$TEST_TMPDIR/release.transaction"
  local outside="$TEST_TMPDIR/outside"
  local linked_owner="$transaction_dir.owner.evil"
  printf 'current package\n' > "$package_file"
  printf 'current lock\n' > "$lock_file"
  mkdir "$outside"
  printf '99999999|dead\n' > "$outside/pid"
  printf 'prepared\n' > "$outside/state"
  printf 'attacker package\n' > "$outside/package.backup"
  printf 'attacker lock\n' > "$outside/lock.backup"
  ln -s "$outside" "$linked_owner"
  ln -s "$(basename "$linked_owner")" "$transaction_dir"

  local output exit_code=0
  output=$(_acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "test release" 2>&1) || exit_code=$?

  assert_equals "1" "$exit_code"
  assert_contains "$output" "owner directory is invalid"
  assert_equals "current package" "$(<"$package_file")"
  assert_equals "current lock" "$(<"$lock_file")"
}

test_release_transaction_cleans_unpublished_owner_when_lock_publish_fails() {
  local package_file="$TEST_TMPDIR/package.nix"
  local lock_file="$TEST_TMPDIR/package-lock.json"
  local transaction_dir="$TEST_TMPDIR/release.transaction"
  printf 'package\n' > "$package_file"
  printf 'lock\n' > "$lock_file"
  ln() { return 1; }

  local output exit_code=0
  output=$(_acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "test release" 2>&1) || exit_code=$?

  assert_equals "1" "$exit_code"
  assert_contains "$output" "Failed to publish test release update lock"
  if [[ -e "$transaction_dir" ]] || [[ -n "$(printf '%s\n' "$transaction_dir".owner.* | grep -v '\*' || true)" ]]; then
    echo "  FAILED: unpublished transaction owner should be cleaned" >> "$ERROR_FILE"
  fi
  unset -f ln
}

test_release_transaction_rejects_live_owner() {
  local package_file="$TEST_TMPDIR/package.nix"
  local lock_file="$TEST_TMPDIR/package-lock.json"
  local transaction_dir="$TEST_TMPDIR/release.transaction"
  printf 'old package\n' > "$package_file"
  printf 'old lock\n' > "$lock_file"
  _acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "test release"

  local output exit_code=0
  output=$(_acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "test release" 2>&1) || exit_code=$?

  assert_equals "1" "$exit_code"
  assert_contains "$output" "test release update already running"
  _release_release_transaction "$transaction_dir"
}

test_release_transaction_cleans_completed_journal_and_closes_lock() {
  local package_file="$TEST_TMPDIR/package.nix" lock_file="$TEST_TMPDIR/package-lock.json"
  local transaction_dir="$TEST_TMPDIR/release.transaction"
  printf 'package\n' > "$package_file"
  printf 'lock\n' > "$lock_file"
  _acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" fixture

  _release_release_transaction "$transaction_dir"

  [[ ! -e "$transaction_dir" && ! -L "$transaction_dir" ]] \
    || echo '  completed transaction journal was not removed' >> "$ERROR_FILE"
  assert_equals '' "${RELEASE_TRANSACTION_LOCK:-}"
  python3 - "$transaction_dir.flock" <<'PY'
import fcntl
import sys
with open(sys.argv[1], 'a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
PY
}

test_release_transaction_recovers_orphaned_recovery_journal() {
  local package_file="$TEST_TMPDIR/package.nix"
  local lock_file="$TEST_TMPDIR/package-lock.json"
  local transaction_dir="$TEST_TMPDIR/release.transaction"
  local claim="$transaction_dir.claim.old"
  local journal="$claim.journal"
  local owner_dir="$transaction_dir.owner.old"
  printf 'new package\n' > "$package_file"
  printf 'new lock\n' > "$lock_file"
  printf '99999999|dead\n' > "$claim"
  mkdir "$owner_dir"
  ln -s "$(basename "$owner_dir")" "$journal"
  printf 'prepared\n' > "$journal/state"
  printf 'old package\n' > "$journal/package.backup"
  printf 'old lock\n' > "$journal/lock.backup"

  _acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "test release"

  assert_equals "old package" "$(<"$package_file")"
  assert_equals "old lock" "$(<"$lock_file")"
  if [[ -e "$claim" || -e "$journal" || -e "$owner_dir" ]]; then
    echo "  FAILED: orphaned recovery journal should be cleared" >> "$ERROR_FILE"
  fi
  _release_release_transaction "$transaction_dir"
}

test_release_transaction_recovers_interrupted_pair() {
  local package_file="$TEST_TMPDIR/package.nix"
  local lock_file="$TEST_TMPDIR/package-lock.json"
  local transaction_dir="$TEST_TMPDIR/release.transaction"
  printf 'new package\n' > "$package_file"
  printf 'new lock\n' > "$lock_file"
  mkdir "$transaction_dir"
  printf '99999999|dead\n' > "$transaction_dir/pid"
  printf 'prepared\n' > "$transaction_dir/state"
  printf 'old package\n' > "$transaction_dir/package.backup"
  printf 'old lock\n' > "$transaction_dir/lock.backup"
  mkdir "$transaction_dir/stage"
  printf 'partial download\n' > "$transaction_dir/stage/archive.tgz"
  _sync_paths() {
    local count=0
    [[ ! -f "$TEST_TMPDIR/sync-count" ]] || count="$(<"$TEST_TMPDIR/sync-count")"
    printf '%s\n' "$((count + 1))" > "$TEST_TMPDIR/sync-count"
    printf '%s|%s\n' "$(<"$package_file")" "$(<"$lock_file")" > "$TEST_TMPDIR/synced-release"
  }

  _acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "test release"

  assert_equals "old package" "$(<"$package_file")"
  assert_equals "old lock" "$(<"$lock_file")"
  assert_equals "old package|old lock" "$(<"$TEST_TMPDIR/synced-release")"
  if [[ "$(<"$TEST_TMPDIR/sync-count")" -lt 3 ]]; then
    echo "  FAILED: recovery should sync restored files, state deletion, and cleanup" >> "$ERROR_FILE"
  fi
  if [[ -e "$transaction_dir/state" || -e "$transaction_dir/package.backup" || -e "$transaction_dir/lock.backup" || -e "$transaction_dir/stage" ]]; then
    echo "  FAILED: recovered transaction journal and staging should be cleared" >> "$ERROR_FILE"
  fi
  _release_release_transaction "$transaction_dir"
  unset -f _sync_paths
}

test_release_transactions_use_targeted_fsync() {
  local file="$TEST_TMPDIR/fsync/file"
  mkdir -p "$(dirname "$file")"
  printf 'durable\n' > "$file"

  _sync_paths "$file" "$(dirname "$file")"

  assert_equals "durable" "$(<"$file")"
  assert_not_contains "$(<"$REPO_DIR/scripts/releases.sh")" $'\n    && sync'
  assert_not_contains "$(<"$REPO_DIR/scripts/releases.sh")" $'\n  sync'
}

test_release_file_pair_rolls_back_when_second_replace_fails() {
  local package_file="$TEST_TMPDIR/package.nix"
  local lock_file="$TEST_TMPDIR/package-lock.json"
  local staged_package="$TEST_TMPDIR/package.nix.staged"
  local staged_lock="$TEST_TMPDIR/package-lock.json.staged"
  printf 'old package\n' > "$package_file"
  printf 'old lock\n' > "$lock_file"
  local transaction_dir="$TEST_TMPDIR/release.transaction"
  printf 'new package\n' > "$staged_package"
  printf 'new lock\n' > "$staged_lock"
  _acquire_release_transaction "$transaction_dir" "$package_file" "$lock_file" "test release"
  mv() {
    if [[ "${2:-}" == "$lock_file" && ! -e "$TEST_TMPDIR/lock-move-failed" ]]; then
      : > "$TEST_TMPDIR/lock-move-failed"
      return 1
    fi
    command mv "$@"
  }

  local output exit_code=0
  output=$(_install_release_file_pair "$staged_package" "$package_file" "$staged_lock" "$lock_file" "test release" "$transaction_dir" 2>&1) || exit_code=$?

  assert_equals "1" "$exit_code"
  assert_contains "$output" "Failed to install test release files"
  assert_equals "old package" "$(<"$package_file")"
  assert_equals "old lock" "$(<"$lock_file")"
  if [[ -e "$staged_package" || -e "$staged_lock" ]]; then
    echo "  FAILED: staged release files should be cleaned after rollback" >> "$ERROR_FILE"
  fi
  _release_release_transaction "$transaction_dir"

  unset -f mv
}

test_npm_release_updaters_skip_transactions_when_current() {
  DRY=false
  local packages="$DOTFILES_DIR/packages" calls="$TEST_TMPDIR/current-calls"
  local package lock label updater output exit_code
  mkdir -p "$packages"
  _latest_npm_package_version() { printf 'latest\n' >> "$calls"; printf '1.2.3\n'; }
  _acquire_release_transaction() { printf 'acquire\n' >> "$calls"; return 99; }

  while IFS='|' read -r package lock label updater; do
    printf '{"version":"1.2.3"}\n' > "$packages/$package"
    printf '{"lockfileVersion":3}\n' > "$packages/$lock"
    : > "$calls"
    exit_code=0
    output=$("$updater" 2>&1) || exit_code=$?

    assert_equals 0 "$exit_code"
    assert_contains "$output" "$label package already at 1.2.3"
    assert_equals latest "$(<"$calls")"
  done <<'CASES'
pi-agent-release.json|pi-agent-npm-shrinkwrap.json|Pi|_update_pi_release_package
obsidian-headless-release.json|obsidian-headless-package-lock.json|Obsidian Headless|_update_obsidian_headless_package
CASES
}

test_update_pi_release_package_recovers_pending_transaction_before_version_check() {
  DRY=false
  mkdir -p "$DOTFILES_DIR/packages/.pi-release-update.transaction"
  printf '{"version":"1.2.3"}\n' > "$DOTFILES_DIR/packages/pi-agent-release.json"
  printf '{"lockfileVersion":3}\n' > "$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json"
  local calls="$TEST_TMPDIR/pi-pending-calls"
  _acquire_release_transaction() { printf 'acquire\n' >> "$calls"; rm -rf "$1"; }
  _latest_npm_package_version() { printf 'latest\n' >> "$calls"; printf '1.2.3\n'; }
  _release_release_transaction() { :; }

  _update_pi_release_package >/dev/null 2>&1

  assert_equals $'acquire\nlatest' "$(<"$calls")"
  unset -f _acquire_release_transaction _latest_npm_package_version _release_release_transaction
}

test_update_pi_release_rejects_legacy_journal() {
  DRY=false
  mkdir -p "$DOTFILES_DIR/packages/.pi-update.transaction"
  local output status=0
  output="$(_update_pi_release_package 2>&1)" || status=$?
  assert_equals 1 "$status"
  assert_contains "$output" 'Interrupted legacy Pi update'
}

install_pi_package_helper() {
  mkdir -p "$DOTFILES_DIR/scripts"
  cp "$REPO_DIR/scripts/pi_package.py" "$DOTFILES_DIR/scripts/pi_package.py"
}

test_published_pi_manifest_matches_reviewed_shrinkwrap() {
  local version
  version="$(_npm_release_version pi "$REPO_DIR/packages/pi-agent-release.json")"
  python3 "$REPO_DIR/scripts/pi_package.py" check-lock "$REPO_DIR/packages/pi-agent-npm-shrinkwrap.json" "$version"
}

exercise_pi_release_update() {
  local lock_version="$1"
  local mock_src_hash='sha256-MrC6bcFRpMo+9GOE56YoNd9aeF90+BugzxHXvipdtrw='
  local mock_deps_hash='sha256-awmDLysqeQNOnGGejdsUN+Dw1K3xLQtTqaaDPauTVSQ='
  DRY=false
  mkdir -p "$DOTFILES_DIR/packages"
  install_pi_package_helper
  printf '{"version":"0.0.0"}\n' > "$DOTFILES_DIR/packages/pi-agent-release.json"
  printf 'unchanged recipe\n' > "$DOTFILES_DIR/packages/pi-agent.nix"
  printf '{"old":true}\n' > "$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json"
  chmod 644 "$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json"
  local prefetched_archive="$TEST_TMPDIR/pi-agent-0.80.7.tgz"
  printf 'prefetched tarball\n' > "$prefetched_archive"

  curl() {
    case "$*" in
      *pi-coding-agent) printf '{"dist-tags":{"latest":"0.80.7"}}' ;;
      *pi-coding-agent-0.80.7.tgz*) echo "Pi archive downloaded twice" >> "$ERROR_FILE"; return 1 ;;
      *pi-agent-core/0.80.7*) printf '{"dist":{"integrity":"sha512-core"}}' ;;
      *pi-ai/0.80.7*) printf '{"dist":{"integrity":"sha512-ai"}}' ;;
      *pi-tui/0.80.7*) printf '{"dist":{"integrity":"sha512-tui"}}' ;;
      *) echo "unexpected curl: $*" >> "$ERROR_FILE"; return 1 ;;
    esac
  }
  tar() {
    assert_contains "$*" "$prefetched_archive"
    jq -n --arg name '@earendil-works/pi-coding-agent' --arg version "$lock_version" '
      {name: $name, version: $version, packages: {
        "": {name: $name, version: $version},
        "node_modules/@earendil-works/pi-agent-core": {version: "0.80.7", resolved: "core"},
        "node_modules/@earendil-works/pi-ai": {version: "0.80.7", resolved: "ai"},
        "node_modules/@earendil-works/pi-tui": {version: "0.80.7", resolved: "tui"}
      }}'
  }
  nix() {
    case "$*" in
      *prefetch-file*pi-coding-agent-0.80.7.tgz*) printf '{"hash":"%s","storePath":"%s"}\n' "$mock_src_hash" "$prefetched_archive" ;;
      *prefetch-npm-deps*) printf '%s\n' "$mock_deps_hash" ;;
      *) echo "unexpected nix: $*" >> "$ERROR_FILE"; return 1 ;;
    esac
  }
  local manifest="$DOTFILES_DIR/packages/pi-agent-release.json" lock_text status=0 output
  output="$(_update_pi_release_package 2>&1)" || status=$?
  assert_equals 'unchanged recipe' "$(<"$DOTFILES_DIR/packages/pi-agent.nix")"
  lock_text="$(<"$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json")"
  if [[ "$lock_version" != 0.80.7 ]]; then
    assert_equals 1 "$status"
    assert_contains "$output" 'Staged Pi package lock does not match the release'
    assert_equals '0.0.0' "$(jq -r .version "$manifest")"
    assert_equals '{"old":true}' "$lock_text"
    return
  fi
  assert_equals 0 "$status"
  assert_equals '0.80.7' "$(jq -r .version "$manifest")"
  assert_equals "$mock_src_hash" "$(jq -r .sourceHash "$manifest")"
  assert_equals "$mock_deps_hash" "$(jq -r .npmDepsHash "$manifest")"
  assert_contains "$lock_text" '"integrity": "sha512-core"'
  assert_contains "$lock_text" '"integrity": "sha512-ai"'
  assert_contains "$lock_text" '"integrity": "sha512-tui"'
  assert_equals '-rw-r--r--' "$(LC_ALL=C ls -l "$DOTFILES_DIR/packages/pi-agent-npm-shrinkwrap.json" | awk '{print $1}')"
}

test_update_pi_release_package_pins_latest_release() { exercise_pi_release_update 0.80.7; }

test_update_pi_release_keeps_old_pair_when_lock_version_differs() { exercise_pi_release_update 0.80.6; }

test_update_obsidian_headless_package_pins_latest_release() {
  DRY=false
  mkdir -p "$DOTFILES_DIR/packages"
  local manifest="$DOTFILES_DIR/packages/obsidian-headless-release.json"
  printf '{"version":"0.0.0"}\n' > "$manifest"
  printf '{"old":true}\n' > "$DOTFILES_DIR/packages/obsidian-headless-package-lock.json"
  local prefetched_archive="$TEST_TMPDIR/obsidian-headless-0.0.13.tgz"
  printf 'prefetched tarball\n' > "$prefetched_archive"

  curl() {
    case "$*" in
      *registry.npmjs.org/obsidian-headless) printf '{"dist-tags":{"latest":"0.0.13"}}' ;;
      *obsidian-headless-0.0.13.tgz*) echo "Obsidian archive downloaded twice" >> "$ERROR_FILE"; return 1 ;;
      *) echo "unexpected curl: $*" >> "$ERROR_FILE"; return 1 ;;
    esac
  }
  nix() {
    case "$*" in
      *prefetch-file*obsidian-headless-0.0.13.tgz*) printf '{"hash":"sha256-73UpjtOjVtyypN6Yxu/hCyrGSwBVYAcRi2rHBTXnMVY=","storePath":"%s"}\n' "$prefetched_archive" ;;
      *prefetch-npm-deps*) printf 'sha256-Pcy6hxgc9MyTe/a7bE4pMtXjG9hx4HNwZgbfIzTtVRQ=\n' ;;
      *) echo "unexpected nix: $*" >> "$ERROR_FILE"; return 1 ;;
    esac
  }
  tar() {
    assert_contains "$*" "$prefetched_archive"
    assert_contains "$*" "package/package-lock.json"
    printf '{"new":true}\n'
  }

  _update_obsidian_headless_package >/dev/null 2>&1

  assert_equals '0.0.13' "$(jq -r .version "$manifest")"
  assert_equals 'sha256-73UpjtOjVtyypN6Yxu/hCyrGSwBVYAcRi2rHBTXnMVY=' "$(jq -r .sourceHash "$manifest")"
  assert_equals 'sha256-Pcy6hxgc9MyTe/a7bE4pMtXjG9hx4HNwZgbfIzTtVRQ=' "$(jq -r .npmDepsHash "$manifest")"
  assert_equals '{"new":true}' "$(<"$DOTFILES_DIR/packages/obsidian-headless-package-lock.json")"
  [[ ! -e "$DOTFILES_DIR/packages/obsidian-headless.nix" ]]

  unset -f curl nix tar
}

test_update_obsidian_headless_package_keeps_old_files_when_deps_prefetch_fails() {
  DRY=false
  mkdir -p "$DOTFILES_DIR/packages"
  local manifest="$DOTFILES_DIR/packages/obsidian-headless-release.json"
  printf '{"version":"0.0.0"}\n' > "$manifest"
  printf '{"old":true}\n' > "$DOTFILES_DIR/packages/obsidian-headless-package-lock.json"
  local prefetched_archive="$TEST_TMPDIR/obsidian-headless-failure-0.0.13.tgz"
  printf 'prefetched tarball\n' > "$prefetched_archive"

  curl() {
    case "$*" in
      *registry.npmjs.org/obsidian-headless) printf '{"dist-tags":{"latest":"0.0.13"}}' ;;
      *obsidian-headless-0.0.13.tgz*) echo "Obsidian archive downloaded twice" >> "$ERROR_FILE"; return 1 ;;
      *) echo "unexpected curl: $*" >> "$ERROR_FILE"; return 1 ;;
    esac
  }
  nix() {
    case "$*" in
      *prefetch-file*obsidian-headless-0.0.13.tgz*) printf '{ "hash": "sha256-new-src", "storePath": "%s" }\n' "$prefetched_archive" ;;
      *prefetch-npm-deps*) return 1 ;;
      *) echo "unexpected nix: $*" >> "$ERROR_FILE"; return 1 ;;
    esac
  }
  tar() {
    assert_contains "$*" "$prefetched_archive"
    printf '{"new":true}\n'
  }

  local output exit_code=0
  output=$(_update_obsidian_headless_package 2>&1) || exit_code=$?

  assert_equals "1" "$exit_code"
  assert_contains "$output" "Failed to prefetch Obsidian Headless npm deps"
  assert_equals '{"version":"0.0.0"}' "$(<"$manifest")"
  assert_equals '{"old":true}' "$(<"$DOTFILES_DIR/packages/obsidian-headless-package-lock.json")"

  unset -f curl nix tar
}

test_pi_lock_comparison_ignores_only_integrity_and_object_key_order() {
  local helper="$REPO_DIR/scripts/pi_package.py"
  local reviewed="$TEST_TMPDIR/reviewed.json" embedded="$TEST_TMPDIR/embedded.json"
  printf '%s\n' '{"packages":[{"integrity":"old","version":1},true,{"name":"a"}]}' > "$reviewed"
  printf '%s\n' '{"integrity":"unused","packages":[{"version":1.0,"integrity":"new"},true,{"name":"a"}]}' > "$embedded"
  assert_exit_code 0 python3 "$helper" compare-locks "$embedded" "$reviewed"
  local candidate
  for candidate in \
    '{"packages":[{"version":1},1,{"name":"a"}]}' \
    '{"packages":[true,{"version":1},{"name":"a"}]}' \
    '{"packages":[{"version":2},true,{"name":"a"}]}' \
    '{"packages":[{"version":1},true,{"name":"b"}]}' \
    '{"packages":'; do
    printf '%s\n' "$candidate" > "$embedded"
    assert_exit_code 1 python3 "$helper" compare-locks "$embedded" "$reviewed"
  done
}

test_pi_generates_lock_when_archive_omits_shrinkwrap() {
  local fixture="$TEST_TMPDIR/pi-fixture" archive="$TEST_TMPDIR/pi.tgz"
  local lock="$TEST_TMPDIR/pi-lock.json"
  install_pi_package_helper
  mkdir -p "$fixture/package"
  printf '%s\n' '{"name":"@earendil-works/pi-coding-agent","version":"1.0.1","dependencies":{},"devDependencies":{"unused":"1.0.0"}}' > "$fixture/package/package.json"
  tar -czf "$archive" -C "$fixture" package
  nix() {
    assert_equals "null" "$(jq .devDependencies package.json)"
    printf '%s\n' "$*" > "$TEST_TMPDIR/pi-lock-command"
    printf '%s\n' '{"version":"1.0.1","lockfileVersion":3,"packages":{}}' > package-lock.json
  }

  _download_pi_package_lock 1.0.1 "$lock" "$archive"

  assert_equals "1.0.1" "$(jq -r .version "$lock")"
  assert_contains "$(<"$TEST_TMPDIR/pi-lock-command")" "--ignore-scripts"
  assert_contains "$(<"$TEST_TMPDIR/pi-lock-command")" "--no-audit"
  assert_contains "$(<"$TEST_TMPDIR/pi-lock-command")" "--omit=dev"
  unset -f nix
}

test_pi_lock_generation_failure_is_reported() {
  local fixture="$TEST_TMPDIR/pi-fixture" archive="$TEST_TMPDIR/pi.tgz"
  local output status=0
  install_pi_package_helper
  mkdir -p "$fixture/package"
  printf '%s\n' '{"name":"@earendil-works/pi-coding-agent","version":"1.0.1"}' > "$fixture/package/package.json"
  tar -czf "$archive" -C "$fixture" package
  nix() { return 1; }

  output="$(_download_pi_package_lock 1.0.1 "$TEST_TMPDIR/pi-lock.json" "$archive" 2>&1)" || status=$?

  assert_equals "1" "$status"
  assert_contains "$output" "Failed to generate Pi package lock"
  unset -f nix
}

test_obsidian_headless_generates_lock_when_archive_omits_it() {
  local lock="$TEST_TMPDIR/generated-lock.json"
  curl() {
    local output
    while [[ $# -gt 0 ]]; do
      [[ "$1" == "-o" ]] && { output="$2"; shift 2; continue; }
      shift
    done
    : > "$output"
  }
  tar() {
    if [[ "$*" == *package/package-lock.json* ]]; then
      return 1
    fi
    printf '%s\n' '{"name":"obsidian-headless","version":"1.2.3","dependencies":{"example":"1.0.0"}}'
  }
  nix() {
    printf '%s\n' "$*" > "$TEST_TMPDIR/npm-lock-command"
    printf '%s\n' '{"lockfileVersion":3,"packages":{}}' > package-lock.json
  }

  _download_obsidian_headless_package_lock 1.2.3 "$lock"

  assert_equals "3" "$(jq -r .lockfileVersion "$lock")"
  assert_contains "$(<"$TEST_TMPDIR/npm-lock-command")" "--no-audit"
  unset -f curl tar nix
}
