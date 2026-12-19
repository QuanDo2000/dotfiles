#!/usr/bin/env bash
# CI workflow coverage checks.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/helpers.sh"

setup() {
  init_test_env
}

teardown() {
  cleanup_test_env
}

test_ci_workflow_preserves_routing_permissions_and_bounds() {
  python3 - "$REPO_DIR/.github/workflows/test.yml" <<'PY'
import sys
from pathlib import Path
import yaml
workflow = yaml.safe_load(Path(sys.argv[1]).read_text())
# PyYAML's YAML 1.1 loader reads the GitHub "on" key as boolean True.
events = workflow.get("on", workflow.get(True))
assert events["push"]["branches"] == ["main", "deliver/**"]
assert events["pull_request"]["branches"] == ["main"]
assert events["schedule"]
assert workflow["permissions"] == {"contents": "read"}
assert workflow["env"]["CI_PUSH_BEFORE"] == "${{ github.event.before }}"
assert workflow["concurrency"]["cancel-in-progress"] is True
jobs = workflow["jobs"]
platforms = {"bash-linux", "bash-macos", "powershell", "nix"}
assert set(jobs) == platforms | {"platform-plan", "windows-quick-start", "required-ci"}
assert "needs" not in jobs["platform-plan"] and "if" not in jobs["platform-plan"]
assert jobs["bash-linux"]["needs"] == "platform-plan"
assert jobs["bash-linux"]["if"] == "${{ github.event_name == 'schedule' || needs.platform-plan.outputs.docs_only != 'true' }}"
gate = jobs["required-ci"]
assert gate["name"] == "Required CI" and gate["if"] == "${{ always() }}"
assert set(gate["needs"]) == platforms | {"platform-plan", "windows-quick-start"}
assert jobs["bash-macos"]["runs-on"] == "macos-26"
assert jobs["powershell"]["runs-on"] == "windows-latest"
quick_start = jobs["windows-quick-start"]
assert quick_start["runs-on"] == "windows-latest" and "if" not in quick_start
assert {step["shell"] for step in quick_start["steps"]
        if step.get("run") == "./tests/powershell/check_readme_install.ps1" and "if" not in step} == {"powershell", "pwsh"}
plan_job = jobs["platform-plan"]
assert plan_job["runs-on"] == "ubuntu-latest"
assert any(step.get("run") == "bash ./tests/bash/runner.sh test_readme_install.sh" and "if" not in step
           for step in plan_job["steps"])
agent_checks = next(step for step in plan_job["steps"] if step.get("name") == "Test offline agent verification")
assert "if" not in agent_checks and "continue-on-error" not in agent_checks
assert agent_checks["shell"] == "bash"
assert {"python3 -B ./tests/ai/agent-ci.py", "node ./tests/ai/agent-ci-pi.mjs"} <= set(agent_checks["run"].splitlines())
for job, output in (("bash-macos", "run_macos"), ("powershell", "run_windows"), ("nix", "run_nix")):
    assert jobs[job]["needs"] == "platform-plan"
    assert jobs[job]["if"] == "${{ github.event_name == 'schedule' || needs.platform-plan.outputs." + output + " != 'false' }}"
    assert plan_job["outputs"][output] == "${{ steps.plan.outputs." + output + " }}"
plan_step = next(step for step in plan_job["steps"] if step.get("id") == "plan")
assert plan_step["env"]["CI_BASE_SHA"] == "${{ github.event.pull_request.base.sha }}"
assert plan_step["run"] == 'bash ./scripts/ci-native-builds.sh platform-jobs >> "$GITHUB_OUTPUT"'
assert plan_job["outputs"]["docs_only"] == "${{ steps.plan.outputs.docs_only }}"
assert plan_job["outputs"]["docs_checked"] == "${{ steps.docs.outcome }}"
docs_step = next(step for step in plan_job["steps"] if step.get("id") == "docs")
assert docs_step["if"] == "${{ steps.plan.outputs.docs_only == 'true' }}"
assert docs_step["env"]["DOCS_BASE"] == "${{ steps.plan.outputs.docs_base }}"
assert 'git diff --check "$DOCS_BASE" HEAD --' in docs_step["run"]
assert 'python3 scripts/check_docs.py' in docs_step["run"]
assert plan_job["outputs"]["run_pins"] == "${{ steps.pins.outputs.run }}"
pins_step = next(step for step in plan_job["steps"] if step.get("id") == "pins")
assert pins_step["env"] == plan_step["env"]
assert pins_step["run"] == 'bash ./scripts/ci-native-builds.sh macos-pins >> "$GITHUB_OUTPUT"'
# Only scheduled runs can upload, and they must realize Rex before any upload hook.
mac_steps = jobs["bash-macos"]["steps"]
rex_step = next(i for i, step in enumerate(mac_steps) if step.get("name") == "Verify Rex package before enabling cache uploads")
cache_step = next(i for i, step in enumerate(mac_steps) if step.get("uses", "").startswith("cachix/cachix-action@"))
assert rex_step < cache_step
assert mac_steps[rex_step]["if"] == "${{ github.event_name == 'schedule' }}"
assert mac_steps[rex_step]["run"] == "nix build .#rex --no-link --print-build-logs"
assert mac_steps[cache_step]["with"]["useDaemon"] is True
mac_checks = next(step for step in mac_steps if step.get("name") == "Run macOS checks in parallel")
assert mac_checks["env"]["RUN_MAC_PINS"] == "${{ needs.platform-plan.outputs.run_pins }}"
nix_steps = jobs["nix"]["steps"]
linux_plan = next(step for step in nix_steps if step.get("id") == "packages")
assert linux_plan["env"] == plan_step["env"]
assert linux_plan["run"] == 'bash ./scripts/ci-native-builds.sh linux-packages >> "$GITHUB_OUTPUT"'
flake_check = next(step for step in nix_steps if step.get("name") == "Run flake check")
assert flake_check["run"] == "nix flake check --no-build --all-systems" and "if" not in flake_check
darwin_eval = next(step for step in nix_steps if step.get("name") == "Evaluate nix-darwin system")
assert darwin_eval["run"] == "nix eval --raw .#darwinConfigurations.mac.system.drvPath"
assert "if" not in darwin_eval
linux_build = next(i for i, step in enumerate(nix_steps) if step.get("name") == "Build custom packages")
assert {".#pi-extensions", ".#pi-agent"} <= set(nix_steps[linux_build]["run"].split())
pi_runtime = next(i for i, step in enumerate(nix_steps) if step.get("name") == "Test Pi runtime with the package just built")
assert linux_build < pi_runtime
for index in (linux_build, pi_runtime):
    assert nix_steps[index]["if"] == "${{ steps.packages.outputs.run != 'false' }}"
pi_run = nix_steps[pi_runtime]["run"]
assert "files=(test_pi_auth.sh)" in pi_run and "files+=(test_fast_mode.sh)" in pi_run
assert 'nix shell .#pi-agent .#nodejs -c bash ./tests/bash/runner.sh "${files[@]}"' in pi_run
linux_steps = jobs["bash-linux"]["steps"]
linux_bash = next(step for step in linux_steps if step.get("name") == "Run Linux checks in parallel")
assert linux_bash["env"]["DOTFILE_CI_PI_IN_NIX_JOB"] == "1"
assert linux_bash["if"] == "${{ github.event_name == 'schedule' || needs.platform-plan.outputs.run_nix != 'false' }}"
assert "nix develop .#bash-ci " in linux_bash["run"]
windows_bash = next(step for step in linux_steps if step.get("name") == "Run Windows cross-platform Bash checks")
assert windows_bash["if"] == "${{ github.event_name != 'schedule' && needs.platform-plan.outputs.run_nix == 'false' }}"
assert windows_bash["run"] == "nix shell .#ci-windows-bash-tools -c bash ./tests/bash/runner.sh test_ssh_signing_config.sh test_ci.sh"
node_setup = next(step for step in jobs["powershell"]["steps"] if step.get("uses", "").startswith("actions/setup-node@"))
assert node_setup["with"]["cache"] == "npm"
assert node_setup["with"]["cache-dependency-path"] == "config/shared/ai/pi/extensions/package-lock.json"
win_integration = next(step for step in jobs["powershell"]["steps"] if step.get("name") == "Pi extension integration")
assert node_setup["if"] == win_integration["if"] == "${{ steps.native.outputs.run != 'false' }}"
win_run = win_integration["run"]
assert win_run.index("npm config get cache") < win_run.index("$env:NPM_CONFIG_CACHE =") < win_run.index("$env:USERPROFILE =")
assert 'Join-Path $env:RUNNER_TEMP' in win_run
assert 'pwsh -NoProfile -File ./tests/powershell/integration_pi_extensions.ps1' in win_run
win_neovim = next(step for step in jobs["powershell"]["steps"] if step.get("id") == "neovim")
assert win_neovim["env"] == plan_step["env"]
assert win_neovim["run"] == 'bash ./scripts/ci-native-builds.sh windows-neovim >> "$GITHUB_OUTPUT"'
for step_name in ("Install Neovim", "Neovim integration"):
    step = next(step for step in jobs["powershell"]["steps"] if step.get("name") == step_name)
    assert step["if"] == "${{ steps.neovim.outputs.run != 'false' }}"
for name, platform in (("bash-macos", "macos"), ("powershell", "windows"), ("bash-linux", "neovim")):
    plan = next(step for step in jobs[name]["steps"] if step.get("id") == "native")
    assert plan["env"]["CI_BASE_SHA"] == "${{ github.event.pull_request.base.sha }}"
    assert plan["run"] == f'bash ./scripts/ci-native-builds.sh {platform} >> "$GITHUB_OUTPUT"'
for name, job in jobs.items():
    assert type(job["timeout-minutes"]) is int and job["timeout-minutes"] > 0, name
    expected_permissions = {} if name == "required-ci" else {"contents": "read"}
    assert job.get("permissions", workflow["permissions"]) == expected_permissions, name
    cache_steps = [step for step in job.get("steps", [])
                   if step.get("uses", "").startswith("cachix/cachix-action@")]
    if name in ("bash-linux", "bash-macos", "nix"):
        assert len(cache_steps) == 1, f"{name}: expected one shared Nix cache setup"
    for step in job.get("steps", []):
        if step.get("uses", "").startswith("cachix/cachix-action@"):
            options = step["with"]
            assert options["name"] == "${{ vars.CACHIX_CACHE_NAME }}"
            assert options["authToken"] == "${{ github.event_name == 'schedule' && secrets.CACHIX_AUTH_TOKEN || '' }}"
            assert options["skipPush"] == "${{ github.event_name != 'schedule' }}"
PY
}

test_native_checks_skip_only_when_inputs_match_the_base() (
  local plan="$REPO_DIR/scripts/ci-native-builds.sh" base platform
  export GITHUB_REF=refs/heads/deliver/fixture
  local full_plan=$'run_macos=true\nrun_windows=true\nrun_nix=true\ndocs_only=false'
  local skip_macos=$'run_macos=false\nrun_windows=true\nrun_nix=true\ndocs_only=false'
  local linux_only=$'run_macos=false\nrun_windows=false\nrun_nix=true\ndocs_only=false' docs_only
  local windows_only=$'run_macos=false\nrun_windows=true\nrun_nix=false\ndocs_only=false'
  local mac_only=$'run_macos=true\nrun_windows=false\nrun_nix=true\ndocs_only=false'
  cd "$TEST_TMPDIR" || return
  git init -q --bare remote
  git init -q candidate
  cd candidate || return
  git config user.name CI
  git config user.email ci@example.invalid
  git config commit.gpgSign false
  touch tracked.sh
  git add tracked.sh
  git commit -qm base
  base=$(git rev-parse HEAD)
  git remote add origin ../remote
  git push -q origin HEAD:refs/heads/main
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=push bash "$plan" platform-jobs)"

  mkdir -p docs/nested
  printf 'docs\n' > README.md
  touch docs/guide.md docs/nested/guide.md
  git add README.md docs
  git commit -qm docs
  local docs_base
  docs_base=$(git rev-parse HEAD)
  docs_only="docs_base=$base"$'\nrun_macos=false\nrun_windows=false\nrun_nix=false\ndocs_only=true'
  assert_equals "$docs_only" "$(GITHUB_EVENT_NAME=push bash "$plan" platform-jobs)"
  assert_equals "$docs_only" "$(GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main CI_PUSH_BEFORE="$base" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main CI_PUSH_BEFORE=missing bash "$plan" platform-jobs)"
  assert_equals "$docs_only" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$base" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=schedule CI_BASE_SHA="$base" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA=missing bash "$plan" platform-jobs)"
  for platform in macos macos-pins windows windows-neovim neovim linux-packages; do
    assert_equals run=false "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$base" bash "$plan" "$platform")"
    assert_equals run=false "$(GITHUB_EVENT_NAME=push bash "$plan" "$platform")"
    assert_equals run=true "$(GITHUB_EVENT_NAME=schedule CI_BASE_SHA="$base" bash "$plan" "$platform")"
    assert_equals run=true "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA=missing bash "$plan" "$platform")"
  done

  git mv tracked.sh docs/tracked.md
  git commit -qm 'move source into docs'
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$docs_base" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=push bash "$plan" platform-jobs)"

  local rename_base
  rename_base=$(git rev-parse HEAD)
  touch docs/run.sh
  git add docs/run.sh
  git commit -qm 'non-Markdown file in docs'
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$rename_base" bash "$plan" platform-jobs)"

  local before_windows
  before_windows=$(git rev-parse HEAD)
  mkdir -p config/windows tests/powershell
  touch dotfile.ps1 config/windows/settings.json tests/powershell/test_fixture.ps1
  printf 'Windows docs\n' >> README.md
  git add dotfile.ps1 config/windows tests/powershell README.md
  git commit -qm windows-installer
  assert_equals "$skip_macos" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$before_windows" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=push bash "$plan" platform-jobs)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$base" bash "$plan" windows)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$base" bash "$plan" windows-neovim)"
  assert_equals run=false "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$base" bash "$plan" macos)"
  assert_equals run=false "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$base" bash "$plan" linux-packages)"
  local windows_base mac_base
  windows_base=$(git rev-parse HEAD)
  printf 'Windows only\n' > dotfile.ps1
  git add dotfile.ps1
  git commit -qm windows-only
  assert_equals "$windows_only" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$windows_base" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=schedule CI_BASE_SHA="$windows_base" bash "$plan" platform-jobs)"

  mac_base=$(git rev-parse HEAD)
  mkdir -p config/mac
  touch config/darwin.nix config/mac/fixture
  git add config/darwin.nix config/mac
  git commit -qm mac-only
  assert_equals "$mac_only" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$mac_base" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$windows_base" bash "$plan" platform-jobs)"
  windows_base=$(git rev-parse HEAD)

  mkdir -p config/shared/config/nvim
  touch config/shared/config/nvim/lazy-lock.json
  git add config
  git commit -qm neovim-lock
  assert_equals run=true "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$base" bash "$plan" neovim)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$windows_base" bash "$plan" windows-neovim)"
  assert_equals run=false "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$windows_base" bash "$plan" windows)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$before_windows" bash "$plan" platform-jobs)"

  local before_linux
  before_linux=$(git rev-parse HEAD)
  mkdir -p config/{arch-server,nixos,nixos-wsl}
  touch config/{arch-server,nixos,nixos-wsl}/fixture.nix
  git add config/arch-server config/nixos config/nixos-wsl
  git commit -qm linux-server-only
  assert_equals "$linux_only" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$before_linux" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=schedule CI_BASE_SHA="$before_linux" bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA=missing bash "$plan" platform-jobs)"
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=push bash "$plan" platform-jobs)"
  git push -q origin "$before_linux":refs/heads/main
  assert_equals "$linux_only" "$(GITHUB_EVENT_NAME=push bash "$plan" platform-jobs)"

  git mv config/shared/config/nvim/lazy-lock.json config/nixos/lazy-lock.json
  git commit -qm 'move shared config into Linux directory'
  assert_equals "$full_plan" "$(GITHUB_EVENT_NAME=push bash "$plan" platform-jobs)"

  local before_package_pin
  before_package_pin=$(git rev-parse HEAD)
  mkdir -p packages
  touch packages/pi-extensions-release.json
  git add packages
  git commit -qm pins
  assert_equals run=false "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$before_package_pin" bash "$plan" neovim)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$before_package_pin" bash "$plan" windows)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main CI_PUSH_BEFORE="$before_package_pin" bash "$plan" linux-packages)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=schedule CI_BASE_SHA="$before_package_pin" bash "$plan" neovim)"
  git commit -q --allow-empty -m 'later unrelated commit'
  assert_equals run=true "$(GITHUB_EVENT_NAME=push bash "$plan" windows)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=push bash "$plan" macos-pins)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=push bash "$plan" linux-packages)"
  local pin_base
  pin_base=$(git rev-parse HEAD)
  mkdir -p tests/fixtures
  touch tests/fixtures/pi-auth-store.mjs
  git add tests/fixtures/pi-auth-store.mjs
  git commit -qm pi-runtime-fixture
  assert_equals run=true "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$pin_base" bash "$plan" linux-packages)"
  assert_equals run=false "$(GITHUB_EVENT_NAME=push bash "$plan" macos)"

  local before_rex
  before_rex=$(git rev-parse HEAD)
  touch packages/rex-release.json packages/obsidian-headless-package-lock.json
  git add packages
  git commit -qm unrelated-pins
  assert_equals run=true "$(GITHUB_EVENT_NAME=push bash "$plan" macos)"
  assert_equals run=false "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$before_rex" bash "$plan" windows)"
  assert_equals run=true "$(GITHUB_EVENT_NAME=schedule CI_BASE_SHA="$before_rex" bash "$plan" windows)"

  local before_runner
  before_runner=$(git rev-parse HEAD)
  mkdir -p scripts
  touch scripts/test_jobs.py
  git add scripts/test_jobs.py
  git commit -qm runner-change
  assert_equals run=true "$(GITHUB_EVENT_NAME=pull_request CI_BASE_SHA="$before_runner" bash "$plan" neovim)"
)

test_bash_ci_relocates_only_pi_runtime_files() {
  local root="$TEST_TMPDIR/bash-fixture" normal split
  mkdir -p "$root/scripts" "$root/tests/bash" "$root/bin"
  cp "$REPO_DIR/scripts/check_bash.sh" "$root/scripts/check_bash.sh"
  touch "$root"/tests/bash/test_{home_profiles,restic_recovery,pi_auth,fast_mode,ssh_signing_config}.sh
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@"\n' > "$root/bin/python3"
  chmod +x "$root/bin/python3"
  normal=$(PATH="$root/bin:$PATH" DOTFILE_CI_PI_IN_NIX_JOB=0 bash "$root/scripts/check_bash.sh")
  split=$(PATH="$root/bin:$PATH" DOTFILE_CI_PI_IN_NIX_JOB=1 bash "$root/scripts/check_bash.sh")
  assert_contains "$normal" "test_home_profiles.sh"
  assert_contains "$normal" "test_pi_auth.sh"
  assert_contains "$normal" "test_fast_mode.sh"
  assert_contains "$split" 'test_home_profiles.sh'
  assert_not_contains "$split" 'test_pi_auth.sh'
  assert_not_contains "$split" 'test_fast_mode.sh'
  assert_contains "$split" 'test_restic_recovery.sh'
  assert_contains "$split" 'test_ssh_signing_config.sh'
}

test_docs_checker_validates_local_targets_and_installer_instructions() {
  local root="$TEST_TMPDIR/docs-fixture" output status=0 checker="$REPO_DIR/scripts/check_docs.py"
  mkdir -p "$root/docs"
  touch "$root/docs/guide.md" "$root/docs/with space.md"
  printf '%s\n' '[guide](docs/guide.md#usage)' '[ref]: /docs/with%20space.md' \
    '```md' '[example](missing.md)' '```' '[external](https://example.invalid/not-checked)' > "$root/README.md"
  assert_exit_code 0 python3 "$checker" "$root"

  printf '%s\n' '[missing](missing.md)' >> "$root/docs/guide.md"
  printf '%s\n' 'sudo bash ./dotfile all' >> "$root/README.md"
  output=$(python3 "$checker" "$root" 2>&1) || status=$?
  assert_equals 1 "$status"
  assert_contains "$output" 'docs/guide.md:1: invalid local link: missing.md'
  assert_contains "$output" 'README.md: unsafe installer instruction: sudo bash ./dotfile all'
}

test_macos_checks_build_pi_only_on_schedule_and_preserve_rex_failure() {
  python3 - "$REPO_DIR/.github/workflows/test.yml" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import yaml

steps = yaml.safe_load(Path(sys.argv[1]).read_text())["jobs"]["bash-macos"]["steps"]
checks = next(step["run"] for step in steps if step.get("name") == "Run macOS checks in parallel")
mock = 'nix() { printf "%s\\n" "$*" >> "$TEST_CALLS"; [[ "$*" != "$FAIL_NIX_CALL" ]]; }\n'
rex = "build .#rex --no-link --print-build-logs"
pi = "build .#pi-extensions --no-link --print-build-logs"
with tempfile.TemporaryDirectory() as tmp:
    calls = Path(tmp) / "calls"
    for event, run_rex, fail in [("push", "false", rex), ("push", "true", pi),
                                 ("pull_request", "true", rex), ("schedule", "true", pi)]:
        calls.write_text("")
        result = subprocess.run(
            ["bash", "-e", "-o", "pipefail", "-c", mock + checks],
            env={**os.environ, "GITHUB_EVENT_NAME": event, "RUN_MAC_REX": run_rex,
                 "FAIL_NIX_CALL": fail, "TEST_CALLS": str(calls)},
            capture_output=True, text=True, timeout=10,
        )
        expected = int(event in ("pull_request", "schedule"))
        assert result.returncode == expected, (event, result.stdout, result.stderr)
        commands = calls.read_text().splitlines()
        assert commands.count("shell .#ci-portability-tools -c bash ./scripts/check_macos_portability.sh") == 1
        runs_rex = run_rex == "true" and event != "schedule"
        runs_pi = event == "schedule"
        assert commands.count(rex) == int(runs_rex), (event, commands)
        assert commands.count(pi) == int(runs_pi), (event, commands)
        assert len(commands) == 1 + int(runs_pi) + int(runs_rex), (event, commands)
PY
}

test_required_ci_rejects_missing_or_failed_applicable_jobs() {
  python3 - "$REPO_DIR/.github/workflows/test.yml" <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import yaml

jobs = yaml.safe_load(Path(sys.argv[1]).read_text())["jobs"]
gate = jobs["required-ci"]
assert set(gate["needs"]) == jobs.keys() - {"required-ci"}
step = gate["steps"][0]["run"]
bash = shutil.which("bash")
assert bash is not None
results = {name: {"result": "success"} for name in gate["needs"]}

def check(expected, event="push"):
    completed = subprocess.run(
        [bash, "-e", "-o", "pipefail", "-c", step],
        env={**os.environ, "JOB_RESULTS": json.dumps(results), "GITHUB_EVENT_NAME": event},
        capture_output=True, text=True, timeout=10,
    )
    assert completed.returncode == expected, (completed.stdout, completed.stderr)

check(0)
for job in gate["needs"]:
    for result in ("failure", "cancelled", "skipped"):
        results[job] = {"result": result}
        check(1)
    results[job] = {}
    check(1)
    del results[job]
    check(1)
    results[job] = {"result": "success"}

results["bash-macos"]["result"] = "skipped"
check(1)  # No explicit classifier output permitting the skip.
results["platform-plan"]["outputs"] = {"run_macos": "false"}
check(0)
check(0, "pull_request")
check(1, "schedule")
results["powershell"]["result"] = "skipped"
check(1)  # An explicit macOS skip does not authorize skipping Windows.
results["platform-plan"]["outputs"]["run_windows"] = "false"
check(0)
check(1, "schedule")
for job in ("bash-linux", "nix"):
    results[job]["result"] = "skipped"
    check(1)  # Linux Bash and Nix are still required.
    results[job]["result"] = "success"
results["platform-plan"]["outputs"] = {"run_windows": "false"}
results["bash-macos"]["result"] = "success"
check(0)  # Mac-only change.
results["platform-plan"]["outputs"] = {"run_macos": "false", "run_nix": "false"}
results["bash-macos"]["result"] = "skipped"
results["powershell"]["result"] = "success"
results["nix"]["result"] = "skipped"
check(0)  # Windows-only change; Linux Bash is still required.
results["bash-linux"]["result"] = "skipped"
check(1)
results["powershell"]["result"] = "skipped"
results["platform-plan"]["outputs"].update(run_windows="false", docs_only="true")
check(1)  # A docs decision alone doesn't prove documentation passed validation.
results["platform-plan"]["outputs"]["docs_checked"] = "success"
check(0)
check(0, "pull_request")
check(1, "schedule")
results["platform-plan"]["result"] = "failure"
check(1)  # A failed planner cannot authorize a skip.
PY
}

test_ci_dev_shell_includes_script_dependencies() {
  local shells system
  # Project only the fields under test in a single evaluation of the checkout.
  shells="$(command nix eval --json "path:$REPO_DIR#devShells" --apply '
    shells: let names = shell: map (p: p.pname or (builtins.parseDrvName p.name).name) shell.nativeBuildInputs;
    in builtins.mapAttrs (_: shell: {
      default = names shell.default;
      ci = names shell.ci;
      bashCI = if shell ? bash-ci then names shell.bash-ci else [];
      lazy = builtins.toString shell.default.LAZY_NVIM_PATH;
    }) { inherit (shells) x86_64-linux aarch64-darwin; }
  ')"
  for system in x86_64-linux aarch64-darwin; do
    jq -e --arg system "$system" '.[$system] |
      ((["coreutils", "gh", "jq", "python3", "zsh", "rclone", "ShellCheck"] - .default) | length == 0)
      and (.lazy | contains("-vimplugin-lazy.nvim-"))
      and (.ci | ((["python3", "tree-sitter"] - .) | length == 0) and (index("pi-coding-agent") == null))
      and (if $system == "x86_64-linux" then (.default - .bashCI) == ["pi-coding-agent"] else true end)
    ' <<< "$shells" >/dev/null || printf '  unexpected dev shell dependencies for %s\n' "$system" >> "$ERROR_FILE"
  done
}

_ci_actions_pinned() {
  # Validate parsed step/job references, including flow mappings and scalars.
  # GitHub owns workflow schema validation; safe_load never executes YAML tags.
  python3 - "$1" <<'PY'
import re
import sys
from pathlib import Path
import yaml

workflow = yaml.safe_load(Path(sys.argv[1]).read_text())
references = []
for job in workflow["jobs"].values():
    if "uses" in job:
        references.append(job["uses"])
    references.extend(step["uses"] for step in job.get("steps", []) if "uses" in step)
if not references:
    raise ValueError("No action references found")
for reference in references:
    if isinstance(reference, str) and reference.startswith("./"):
        continue  # Local actions/workflows use the checked-out revision.
    if not isinstance(reference, str) or not re.fullmatch(r"[^\s@]+@[0-9a-fA-F]{40}", reference):
        raise ValueError(f"Action is not commit-pinned: {reference}")
PY
}

test_ci_pins_current_actions() {
  local workflow
  for workflow in "$REPO_DIR"/.github/workflows/*.yml "$REPO_DIR"/.github/workflows/*.yaml; do
    [[ -f "$workflow" ]] || continue
    _ci_actions_pinned "$workflow"
  done
}

test_ci_rejects_unpinned_external_actions() {
  local fixture="$TEST_TMPDIR/action.yml" reference
  for reference in actions/checkout@v7 actions/checkout@main "actions/checkout@$(printf 'a%.0s' {1..39})"; do
    printf 'on: push\njobs:\n  check:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: %s\n' "$reference" > "$fixture"
    assert_exit_code 1 _ci_actions_pinned "$fixture"
  done
}

test_ci_rejects_inline_unpinned_actions() {
  local fixture="$TEST_TMPDIR/inline-action.yml"
  printf '%s\n' \
    'on: push' 'jobs:' '  check:' '    runs-on: ubuntu-latest' '    steps:' \
    '      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1' \
    '      - { uses: actions/setup-node@v7 }' > "$fixture"
  assert_exit_code 1 _ci_actions_pinned "$fixture"
}

test_ci_accepts_yaml_action_layouts_and_local_actions() {
  local fixture="$TEST_TMPDIR/yaml-actions.yml"
  printf '%s\n' \
    'on: push' 'jobs:' '  check:' '    runs-on: ubuntu-latest' '    steps:' \
    '      - { "uses": "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1" }' \
    '      - uses: >-' \
    '          actions/setup-node@820762786026740c76f36085b0efc47a31fe5020' \
    '      - { uses: "./local-action" }' > "$fixture"
  assert_exit_code 0 _ci_actions_pinned "$fixture"
}

test_ci_checks_reusable_workflow_references() {
  local fixture="$TEST_TMPDIR/reusable-workflow.yml"
  printf 'on: push\njobs:\n  call: { uses: owner/repo/.github/workflows/test.yml@main }\n' > "$fixture"
  assert_exit_code 1 _ci_actions_pinned "$fixture"
  printf 'on: push\njobs:\n  call: { uses: owner/repo/.github/workflows/test.yml@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa }\n' > "$fixture"
  assert_exit_code 0 _ci_actions_pinned "$fixture"
  printf 'on: push\njobs:\n  call: { uses: "./.github/workflows/test.yml" }\n' > "$fixture"
  assert_exit_code 0 _ci_actions_pinned "$fixture"
}
