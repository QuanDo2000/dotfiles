#!/usr/bin/env bash
# Cross-platform dependency pin updater tests.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/package_helpers.sh"

test_pi_closure_prefetch_supervision() {
  local platform cases name index=0 directory="$TEST_TMPDIR/prefetch-cases"
  local jobs=()
  platform="$(python3 -c 'import os; print(os.name)')" || return
  if [[ "$platform" != posix ]]; then
    # Preserve the native unittest's own platform skip, not the Unix dispatcher.
    python3 "$REPO_DIR/tests/python/test_pi_prefetch.py"
    return
  fi
  cases="$(python3 "$REPO_DIR/tests/python/test_pi_prefetch.py" --list-tests)" || return
  mkdir -p "$directory" || return
  while IFS= read -r name; do
    [[ -n "$name" ]] || return 1
    printf '%q ' python3 "$REPO_DIR/tests/python/test_pi_prefetch.py" "$name" -v > "$directory/$index.sh" || return
    printf '\n' >> "$directory/$index.sh" || return
    jobs+=("$directory/$index.sh")
    index=$((index + 1))
  done <<< "$cases"
  # Each case retains its own real CLI/session supervision and production 2s
  # grace. Fixture cancellation finishes within 2.5s, before the owner (3s).
  python3 "$REPO_DIR/scripts/test_jobs.py" --jobs 3 --cleanup-seconds 2.5 --timeout 300 --total-timeout 300 \
    --files "${jobs[@]}" -- bash
}

test_pi_closure_prefetch_preserves_non_posix_entry_and_failures() {
  local trace="$TEST_TMPDIR/interpreter-calls" real_python
  local probe_status=0 standalone_status=0
  real_python="$(type -P python3)" || return
  # Model only interpreter capability/routing. The real POSIX case above still
  # runs every native subprocess scenario; this is not Windows E2E coverage.
  python3() {
    case "$1" in
      -c)
        printf 'probe\n' >> "$trace"
        (( probe_status == 0 )) || return "$probe_status"
        printf 'nt\n' ;;
      "$REPO_DIR/tests/python/test_pi_prefetch.py")
        if (( $# == 1 )); then
          printf 'standalone\n' >> "$trace"
          return "$standalone_status"
        fi
        [[ $# == 2 && "$2" == --list-tests ]] || return 98
        printf 'discovery\n' >> "$trace"
        command "$real_python" "$@" ;;
      "$REPO_DIR/scripts/test_jobs.py")
        printf 'unsupported-dispatcher\n' >> "$trace"
        return 2 ;;
      *) return 99 ;;
    esac
  }

  : > "$trace"
  assert_exit_code 0 test_pi_closure_prefetch_supervision
  assert_equals $'probe\nstandalone' "$(<"$trace")"

  : > "$trace"
  probe_status=17
  assert_exit_code 17 test_pi_closure_prefetch_supervision
  assert_equals probe "$(<"$trace")"

  : > "$trace"
  probe_status=0
  standalone_status=19
  assert_exit_code 19 test_pi_closure_prefetch_supervision
  assert_equals $'probe\nstandalone' "$(<"$trace")"
}

test_rex_pin_refresh_preserves_pin_on_incomplete_or_changed_download() {
  PYTHONPATH="$REPO_DIR/scripts" python3 - <<'PY' 2>>"$ERROR_FILE"
import io
import json
import tempfile
from pathlib import Path
from unittest.mock import patch
import update_pins

feed = b'''<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
<sparkle:version>1408</sparkle:version><sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>
<enclosure url="https://blob.superlogical.com/public/rex-app/preview/Rex-0.1.0-1408.dmg" length="3"/>
</item></channel></rss>'''
with tempfile.TemporaryDirectory() as directory:
    repo = Path(directory)
    (repo / "packages").mkdir()
    pin = repo / "packages/rex-release.json"
    original = '{"build":"1407"}\n'
    for payloads in ((b"a",), (b"abc", b"xyz")):
        pin.write_text(original)
        responses = [io.BytesIO(feed), *(io.BytesIO(data) for data in payloads)]
        with patch("urllib.request.urlopen", side_effect=responses):
            try:
                update_pins.update_rex(repo)
            except RuntimeError:
                pass
            else:
                raise AssertionError("broken release must fail")
        assert pin.read_text() == original
    with patch("urllib.request.urlopen", side_effect=[io.BytesIO(feed), io.BytesIO(b"abc"), io.BytesIO(b"abc")]):
        update_pins.update_rex(repo)
    release = json.loads(pin.read_text())
    assert release["build"] == "1408"
    assert release["hash"] == "sha256-ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0="
PY
}

test_pin_updater_python_is_syntax_valid() {
  PYTHONPYCACHEPREFIX="$TEST_TMPDIR/pycache" python3 -m py_compile "$REPO_DIR/scripts/update_pins.py" 2>>"$ERROR_FILE"
}

test_pin_updater_keeps_security_checks() {
  local updater
  updater="$(<"$REPO_DIR/scripts/update_pins.py")"

  assert_contains "$updater" 'repeated downloads differ'
  assert_contains "$updater" 'Mason registry GitHub digest mismatch'
  assert_contains "$updater" 'unexpected Mason registry archive entries'
  assert_contains "$updater" 'unsafe Pi extension lock entries'
  assert_contains "$updater" '"--no-audit"'
  assert_not_contains "$updater" 'shell=True'
}

test_pin_updater_sends_tokens_only_to_github() {
  PYTHONPATH="$REPO_DIR/scripts" python3 - <<'PY' 2>>"$ERROR_FILE"
import os
import update_pins
os.environ["GITHUB_TOKEN"] = "secret"
assert "Authorization" in update_pins.request("https://api.github.com/repos/example/example").headers
assert "Authorization" not in update_pins.request("https://registry.npmjs.org/example/latest").headers
assert "Authorization" not in update_pins.request("https://ankiweb.net/example").headers
PY
}





test_pin_json_fetch_retries_transient_failures_but_stops() {
  PYTHONPATH="$REPO_DIR/scripts" python3 - <<'PY' 2>>"$ERROR_FILE"
import io
from unittest.mock import patch
from urllib.error import HTTPError, URLError
import update_pins

url = "https://registry.npmjs.org/example"
for error in (HTTPError(url, 502, "Bad Gateway", {}, None), URLError("timed out")):
    with patch("urllib.request.urlopen", side_effect=[error, io.BytesIO(b'{"ok":true}')]) as fetch:
        with patch("time.sleep"), patch("sys.stderr", new_callable=io.StringIO):
            assert update_pins.fetch_json(url) == {"ok": True}
        assert fetch.call_count == 2

for status, attempts in ((503, 3), (404, 1)):
    error = HTTPError(url, status, "fixture", {}, None)
    with patch("urllib.request.urlopen", side_effect=error) as fetch:
        with patch("time.sleep"), patch("sys.stderr", new_callable=io.StringIO):
            try:
                update_pins.fetch_json(url)
            except HTTPError as caught:
                assert caught.code == status
            else:
                raise AssertionError("failed fetch must not succeed")
        assert fetch.call_count == attempts
PY
}

test_pin_npm_version_reads_validated_latest_tag() {
  PYTHONPATH="$REPO_DIR/scripts" python3 - <<'PY' 2>>"$ERROR_FILE"
from unittest.mock import patch
import update_pins

url = "https://registry.npmjs.org/@scope/example"
assert update_pins.request(url).get_header("Accept") == "application/vnd.npm.install-v1+json"
with patch.object(update_pins, "fetch_json", return_value={"dist-tags": {"latest": "1.2.3"}, "version": "9.9.9"}) as fetch:
    assert update_pins.npm_latest("@scope/example") == "1.2.3"
    fetch.assert_called_once_with(url)
for value in (None, 123, "", "1.2.3/../../other"):
    with patch.object(update_pins, "fetch_json", return_value={"dist-tags": {"latest": value}}):
        try:
            update_pins.npm_latest("@scope/example")
        except RuntimeError:
            pass
        else:
            raise AssertionError(f"accepted invalid version: {value}")
PY
}

test_mason_pin_extraction_requires_every_reviewed_tool() {
  PYTHONPATH="$REPO_DIR/scripts" python3 - <<'PY' 2>>"$ERROR_FILE"
import update_pins

versions = {
    "json-lsp": "4.10.0",
    "lua-language-server": "3.19.1",
    "markdownlint-cli2": "0.23.2",
    "marksman": "2026-02-08",
    "prettier": "3.9.6",
    "stylua": "v2.5.2",
    "taplo": "0.10.0",
    "yaml-language-server": "1.24.0",
}
registry = [{"name": name, "source": {"id": f"pkg:github/example/{name}@{version}"}} for name, version in versions.items()]
pins = update_pins.mason_pins_from_registry("registry-release", "a" * 64, registry)
assert pins["registryVersion"] == "registry-release"
assert pins["registrySha256"] == "a" * 64
assert pins["tools"] == versions
registry.pop()
try:
    update_pins.mason_pins_from_registry("registry-release", "a" * 64, registry)
except RuntimeError as error:
    assert "missing Mason package" in str(error)
else:
    raise AssertionError("missing Mason tool must fail")

import hashlib
import json
import zipfile
update_pins.fetch_json = lambda _: {
    "tag_name": "2026-08-23-wordy-july",
    "draft": False,
    "prerelease": False,
    "assets": [{"name": "registry.json.zip", "browser_download_url": "https://example/registry.zip"}],
}
def fake_download_twice(_, destination):
    with zipfile.ZipFile(destination, "w") as archive:
        archive.writestr("registry.json", json.dumps(registry + [{"name": "yaml-language-server", "source": {"id": "pkg:npm/yaml-language-server@1.24.0"}}]))
update_pins.download_twice = fake_download_twice
latest = update_pins.latest_mason_pins()
assert latest["registryVersion"] == "2026-08-23-wordy-july"
assert len(latest["registrySha256"]) == 64
PY
}

test_neovim_pin_update_provisions_fresh_plugins_and_reports_internal_key_errors() {
  PYTHONPATH="$REPO_DIR/scripts" TEST_REPO_DIR="$REPO_DIR" TEST_TMPDIR="$TEST_TMPDIR" python3 - <<'PY' 2>>"$ERROR_FILE"
import contextlib
import io
import json
import os
import shutil
import sys
from pathlib import Path
from types import SimpleNamespace
import update_pins

source = Path(os.environ["TEST_REPO_DIR"])
repo = Path(os.environ["TEST_TMPDIR"]) / "repo"
shutil.copytree(source / "config/shared/config/nvim", repo / "config/shared/config/nvim")
lazy = Path(os.environ["TEST_TMPDIR"]) / "lazy.nvim"
lazy.mkdir()
commands = []

def fake_run(*args, cwd=None):
    return str(lazy)

def fake_subprocess_run(args, **kwargs):
    commands.append(args)
    assert any("require('config.sync').refresh_plugins()" in arg for arg in args)
    assert kwargs["env"]["DOTFILE_NVIM_SYNC"] == "1"
    path = Path(kwargs["env"]["XDG_CONFIG_HOME"]) / "nvim/lazy-lock.json"
    candidate = json.loads(path.read_text())
    assert candidate == reviewed
    if len(commands) == 1:
        del candidate["nvim-treesitter"]
        path.write_text(json.dumps(candidate))
        return SimpleNamespace(returncode=0, stdout="", stderr="missing nvim-treesitter pin")
    candidate["nvim-treesitter"]["commit"] = "a" * 40
    path.write_text(json.dumps(candidate))
    return SimpleNamespace(returncode=0, stdout="", stderr="DOTFILE_NEOVIM_PINS_OK\n")

update_pins.run = fake_run
update_pins.subprocess.run = fake_subprocess_run
config = repo / "config/shared/config/nvim"
lock_path = config / "lazy-lock.json"
reviewed = json.loads(lock_path.read_text())
existing_pins = json.loads((config / "mason-tools.json").read_text())

def unexpected_mason_refresh():
    raise AssertionError("Mason refresh must not run after a failed Neovim update")

update_pins.latest_mason_pins = unexpected_mason_refresh
try:
    update_pins.update_neovim(repo)
except RuntimeError as error:
    assert "missing nvim-treesitter pin" in str(error)
else:
    raise AssertionError("exit zero without a completion marker must not publish pins")
assert json.loads(lock_path.read_text()) == reviewed
assert json.loads((config / "mason-tools.json").read_text()) == existing_pins

update_pins.latest_mason_pins = lambda: existing_pins
update_pins.update_neovim(repo)
assert json.loads((config / "mason-tools.json").read_text()) == existing_pins
assert json.loads(lock_path.read_text())["nvim-treesitter"]["commit"] == "a" * 40

update_pins.update_neovim = lambda _: (_ for _ in ()).throw(KeyError("plugin"))
sys.argv = ["update_pins.py", "neovim", str(repo)]
stderr = io.StringIO()
with contextlib.redirect_stderr(stderr):
    status = update_pins.main()
assert status == 1
assert "pin update failed for neovim" in stderr.getvalue()
assert "Unknown pin target" not in stderr.getvalue()
PY
}

test_pi_extension_pin_update_prechecks_closure() {
  PYTHONPATH="$REPO_DIR/scripts" TEST_REPO_DIR="$REPO_DIR" TEST_TMPDIR="$TEST_TMPDIR" python3 - <<'PY' 2>>"$ERROR_FILE"
import hashlib
import json
import os
import shutil
from pathlib import Path
import update_pins

source = Path(os.environ["TEST_REPO_DIR"])
repo = Path(os.environ["TEST_TMPDIR"]) / "pi-extensions"
extensions = repo / "config/shared/ai/pi/extensions"
extensions.mkdir(parents=True)
(repo / "packages").mkdir()
for relative in (
    "config/shared/ai/pi/extensions/package.json",
    "config/shared/ai/pi/extensions/package-lock.json",
    "packages/pi-extensions-release.json",
):
    destination = repo / relative
    shutil.copy2(source / relative, destination)

package = json.loads((extensions / "package.json").read_text())
release_path = repo / "packages/pi-extensions-release.json"
release = json.loads(release_path.read_text())
lock_path = extensions / "package-lock.json"
release["releaseId"] = hashlib.sha256(lock_path.read_bytes()).hexdigest()
release_path.write_text(json.dumps(release) + "\n")

update_pins.npm_latest = lambda name: package["dependencies"][name]
version_checks = []
def locked_node_version(path):
    version_checks.append(path)
    return release["node"]["version"]
update_pins.locked_node_version = locked_node_version
update_pins.locked_node = lambda _: (_ for _ in ()).throw(AssertionError("unchanged Node version should not build Node"))
update_pins.run = lambda *args, **kwargs: (_ for _ in ()).throw(AssertionError(f"unexpected command: {args}"))
update_pins.verify_asset = lambda *args, **kwargs: (_ for _ in ()).throw(AssertionError("unexpected asset download"))

update_pins.update_pi_extensions(repo)
current = json.loads(release_path.read_text())
assert "betterSqlite3" not in current
assert version_checks == [repo]

lock = json.loads(lock_path.read_text())
lock["packages"]["node_modules/pi-web-access"]["version"] = "0.48.1"
lock_path.write_text(json.dumps(lock) + "\n")
current["releaseId"] = hashlib.sha256(lock_path.read_bytes()).hexdigest()
release_path.write_text(json.dumps(current) + "\n")
package["dependencies"]["pi-web-access"] = "0.48.1"
(extensions / "package.json").write_text(json.dumps(package) + "\n")
update_pins.npm_latest = lambda name: package["dependencies"][name]

update_pins.update_pi_extensions(repo)
updated = json.loads(release_path.read_text())
assert version_checks == [repo, repo]
assert "betterSqlite3" not in updated

update_pins.locked_node_version = lambda _: "27.0.0"
update_pins.locked_node = lambda _: ("27.0.0", "148")
update_pins.prefetch_pi = lambda *args: (_ for _ in ()).throw(AssertionError("unchanged lock should keep its existing dependency hash"))
update_pins.update_pi_extensions(repo)
node_only = json.loads(release_path.read_text())
assert node_only["node"] == {"version": "27.0.0", "abi": "148"}
assert node_only["npmDepsHash"] == updated["npmDepsHash"]
assert node_only["releaseId"] == updated["releaseId"]
assert not (repo / ".github").exists()
PY
}

test_linux_release_updaters_only_write_manifests() {
  PYTHONPATH="$REPO_DIR/scripts" TEST_REPO_DIR="$REPO_DIR" TEST_TMPDIR="$TEST_TMPDIR" python3 - <<'PY' 2>>"$ERROR_FILE"
import json
import os
from pathlib import Path
import shutil
import zipfile
import update_pins

repo = Path(os.environ["TEST_TMPDIR"]) / "linux-pins"
(repo / "packages").mkdir(parents=True)
webcord = repo / "packages/webcord-release.json"
anki = repo / "packages/anki-zoom-release.json"
for path in (webcord, anki):
    shutil.copy2(Path(os.environ["TEST_REPO_DIR"]) / "packages" / path.name, path)
source_hash = "sha256-" + "A" * 43 + "="
asset_url = "https://github.com/SpacingBat3/WebCord/releases/download/v9.9.9/WebCord-9.9.9-x64.AppImage"
update_pins.github_release = lambda _: {"tag_name": "v9.9.9", "assets": [{
    "name": "WebCord-9.9.9-x64.AppImage", "browser_download_url": asset_url,
}]}
def mock_appimage(url, path):
    assert url == asset_url
    path.write_bytes(b"test AppImage")
update_pins.download_twice = mock_appimage
update_pins.nix_hash = lambda _: source_hash
update_pins.update_webcord(repo)
assert json.loads(webcord.read_bytes()) == {"version": "9.9.9", "sourceHash": source_hash}

anki_url = json.loads(anki.read_bytes())["url"]
def mock_archive(url, path):
    assert url == anki_url
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(zipfile.ZipInfo("__init__.py", (2026, 10, 11, 0, 0, 0)), b"")
update_pins.download_twice = mock_archive
def fake_nix(*args):
    if args[0] == "nix-prefetch-url":
        assert args[1:4] == ("--unpack", "--name", "anki-zoom24.zip")
        return "test-hash"
    assert args == ("nix", "hash", "to-sri", "--type", "sha256", "test-hash")
    return source_hash
update_pins.run = fake_nix
update_pins.update_anki_zoom(repo)
assert json.loads(anki.read_bytes()) == {"version": "2026-10-11", "url": anki_url, "sourceHash": source_hash}
assert set((repo / "packages").iterdir()) == {webcord, anki}
assert not (repo / "config").exists()
PY
}

test_firacode_updater_only_changes_verified_manifest() {
  PYTHONPATH="$REPO_DIR/scripts" TEST_REPO_DIR="$REPO_DIR" TEST_TMPDIR="$TEST_TMPDIR" python3 - <<'PY' 2>>"$ERROR_FILE"
import hashlib
import json
import os
from pathlib import Path
import shutil
import update_pins

repo = Path(os.environ["TEST_TMPDIR"]) / "font-update"
(repo / "packages").mkdir(parents=True)
relative = "packages/firacode-nerd-font-release.json"
pins = repo / relative
shutil.copy2(Path(os.environ["TEST_REPO_DIR"]) / relative, pins)
original = pins.read_bytes()
version = "9.9.9"
url = update_pins.firacode_url(version)
archive = b"mock FiraCode archive"
digest = hashlib.sha256(archive).hexdigest()
asset = {"name": "FiraCode.zip", "browser_download_url": url, "digest": "sha256:" + "0" * 64}
release = {"tag_name": "v" + version, "assets": [asset]}
update_pins.github_release = lambda name: release
calls = []
def download(requested, output):
    calls.append(requested)
    output.write_bytes(archive)
update_pins.download_twice = download
try:
    update_pins.update_firacode(repo)
except RuntimeError as error:
    assert "digest mismatch" in str(error)
else:
    raise AssertionError("digest mismatch must fail")
assert pins.read_bytes() == original

asset["digest"] = "sha256:" + digest
update_pins.update_firacode(repo)
assert json.loads(pins.read_bytes()) == {"version": version, "url": url, "sha256": digest}
update_pins.update_firacode(repo)
assert calls == [url, url], "a current manifest must not redownload the archive"
assert not (repo / "dotfile.ps1").exists()
PY
}
