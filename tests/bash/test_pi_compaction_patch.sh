#!/usr/bin/env bash
# Pi auto-compaction steering patch tests.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/helpers.sh"

setup() {
  init_test_env
}

teardown() {
  cleanup_test_env
}

write_unpatched_compaction_fixture() {
  cat > "$1" <<'EOF'
                if (extensionResult?.cancel) {
                    this._emit({
                        type: "compaction_end",
                        reason,
                        result: undefined,
                        aborted: true,
                        willRetry: false,
                    });
                }
            if (this._autoCompactionAbortController.signal.aborted) {
                this._emit({
                    type: "compaction_end",
                    reason,
                    result: undefined,
                    aborted: true,
                    willRetry: false,
                });
            }
            this._emit({ type: "compaction_end", reason, result, aborted: false, willRetry });
        catch (error) {
            if (started) {
                this._emit({
                    type: "compaction_end",
                    reason,
                    result: undefined,
                    aborted: false,
                    willRetry: false,
                    errorMessage: reason === "overflow"
                        ? `Context overflow recovery failed: ${errorMessage}`
                        : `Auto-compaction failed: ${errorMessage}`,
                });
            }
        }
EOF
}

write_unpatched_fixture() {
  write_unpatched_compaction_fixture "$1"
  cat >> "$1" <<'EOF'
                if (inputResult.action === "transform") {
                    currentText = inputResult.text;
                    currentImages = inputResult.images ?? currentImages;
                }
            }
            // Expand skill commands (/skill:name args) and prompt templates (/template args)
EOF
}

test_pi_package_patches_after_npm_dependency_fetch() {
  local package post_patch pre_install
  package="$(<"$REPO_DIR/packages/pi-agent.nix")"
  post_patch="${package#*postPatch = \'\'}"
  post_patch="${post_patch%%  preInstall =*}"
  pre_install="${package#*preInstall = \'\'}"

  assert_contains "$package" "preInstall = ''"
  assert_not_contains "$package" 'lib.getExe jq'
  assert_contains "$post_patch" '${../scripts/pi_package.py} strip-dev-dependencies'
  assert_contains "$post_patch" '${../scripts/pi_package.py} check-lock'
  assert_not_contains "$post_patch" 'patch_pi_compaction.py'
  assert_contains "$pre_install" "python3 \${../scripts/patch_pi_compaction.py} dist/core/agent-session.js dist/bundle"
}

test_pi_compaction_patch_delivers_late_steering_after_input_hook() {
  local target="$TEST_TMPDIR/agent-session.js" output
  write_unpatched_compaction_fixture "$TEST_TMPDIR/compaction-source"
  {
    printf '/*\n'
    cat "$TEST_TMPDIR/compaction-source"
    printf '*/\n'
    cat <<'EOF'
class Session {
    constructor() {
        this._extensionRunner = {
            hasHandlers: () => true,
            emitInput: async () => ({ action: "continue" }),
        };
        this.agent = { state: { isStreaming: false } };
        this._isAgentRunActive = true;
        this.waited = false;
    }
    get isStreaming() {
        return this._isAgentRunActive;
    }
    async waitForIdle() {
        this.waited = true;
        this._isAgentRunActive = false;
    }
    async prompt(text) {
            let currentText = text;
            let currentImages;
            if (this._extensionRunner.hasHandlers("input")) {
                const inputResult = await this._extensionRunner.emitInput(currentText, currentImages, "interactive", this.isStreaming ? "steer" : undefined);
                if (inputResult.action === "handled") {
                    return;
                }
                if (inputResult.action === "transform") {
                    currentText = inputResult.text;
                    currentImages = inputResult.images ?? currentImages;
                }
            }
            // Expand skill commands (/skill:name args) and prompt templates (/template args)
            return this.isStreaming ? "queued" : "sent";
    }
}
const session = new Session();
console.log(await session.prompt("change direction"), session.waited);
EOF
  } > "$target"

  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE"
  output="$(node "$target")"

  assert_equals "sent true" "$output"
}

test_pi_compaction_patch_upgrades_previous_complete_patch() {
  local target="$TEST_TMPDIR/agent-session.js" before status=0
  write_unpatched_fixture "$target"

  python3 - "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" <<'PY'
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("patch", sys.argv[1])
patch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(patch)
path = patch.Path(sys.argv[2])
source = path.read_text()
for emit in patch.PATCHES:
    indent = emit[: len(emit) - len(emit.lstrip())]
    source = source.replace(emit, f"{indent}{patch.CLEAR}\n{emit}")
path.write_text(source)
PY

  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE" || status=$?

  assert_equals 0 "$status"
  assert_contains "$(<"$target")" 'Input hooks can outlive the core agent run'

  before="$(sha256sum "$target")"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE"
  assert_equals "$before" "$(sha256sum "$target")"
}

test_pi_compaction_patch_accepts_formatted_error_message() {
  local target="$TEST_TMPDIR/agent-session.js" status=0
  write_unpatched_fixture "$target"

  python3 - "$target" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text()
old = '''                    errorMessage: reason === "overflow"
                        ? `Context overflow recovery failed: ${errorMessage}`
                        : `Auto-compaction failed: ${errorMessage}`,'''
new = '''                    errorMessage: formattedErrorMessage,'''
assert source.count(old) == 1
path.write_text(source.replace(old, new))
PY

  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE" || status=$?

  assert_equals 0 "$status"
  assert_equals 4 "$(grep -c 'this._autoCompactionAbortController = undefined;' "$target")"
}

test_pi_compaction_patch_is_idempotent() {
  local target="$TEST_TMPDIR/agent-session.js" before
  write_unpatched_fixture "$target"

  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE"
  assert_equals 4 "$(grep -c 'this._autoCompactionAbortController = undefined;' "$target")"

  before="$(sha256sum "$target")"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE"
  assert_equals "$before" "$(sha256sum "$target")"
}

test_pi_compaction_patch_rejects_source_drift() {
  local target="$TEST_TMPDIR/agent-session.js" before status=0
  printf '%s\n' 'upstream changed' > "$target"
  before="$(sha256sum "$target")"

  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>"$TEST_TMPDIR/patch-error" || status=$?

  assert_equals 1 "$status"
  assert_contains "$(<"$TEST_TMPDIR/patch-error")" 'Pi compaction patch source drift'
  assert_equals "$before" "$(sha256sum "$target")"
}

# Minimal executable excerpts of the 0.86.1 event and prompt boundaries.
write_086_fixture() {
  cat > "$1" <<'EOF'
class Session {
    agent = { state: { isStreaming: false } };
    isStreaming = true;
    async waitForIdle() { this.isStreaming = false; }
    async _runInputHandlers(text) { return { text }; }
    _emit() {
        if (this._autoCompactionAbortController !== undefined) {
            throw new Error("compaction_end still sees compaction active");
        }
    }
    compact(fail) {
        const reason = "threshold", result = {}, willRetry = false;
        this._autoCompactionAbortController = new AbortController();
        if (!fail) {
            this._emit({ type: "compaction_end", reason, result, aborted: false, willRetry });
        } else {
            const aborted = fail === "cancel", errorMessage = undefined;
                this._emit({
                    type: "compaction_end",
                    reason,
                    result: undefined,
                    aborted,
                    willRetry: false,
                    errorMessage,
                });
        }
    }
    async prompt(text) {
            const processedInput = await this._runInputHandlers(text);
            const { text: currentText, images: currentImages } = processedInput;
            // Expand skill commands (/skill:name args) and prompt templates (/template args)
            return this.isStreaming ? "queued" : "sent";
    }
}
const session = new Session();
for (const fail of [false, "error", "cancel"]) session.compact(fail);
console.log(await session.prompt("change direction"));
EOF
}

# 0.99.2 moved the prompt input boundary out one indentation level.
write_099_fixture() {
  write_086_fixture "$1"
  python3 - "$1" <<'PYTHON'
import sys
from pathlib import Path
path = Path(sys.argv[1])
source = path.read_text()
start = source.index("    async prompt(text) {")
path.write_text(source[:start] + source[start:].replace("            ", "        "))
PYTHON
}

test_pi_compaction_patch_supports_099_lifecycle() {
  local target="$TEST_TMPDIR/agent-session.mjs" status=0 before output
  write_099_fixture "$target"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE" || status=$?
  assert_equals 0 "$status"
  if [[ "$status" != 0 ]]; then return; fi
  output="$(node "$target" 2>>"$ERROR_FILE")"
  assert_equals "sent" "$output"
  before="$(sha256sum "$target")"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE"
  assert_equals "$before" "$(sha256sum "$target")"
}

test_pi_compaction_patch_rejects_partial_099_source() {
  local target="$TEST_TMPDIR/agent-session.mjs" status=0 before
  write_099_fixture "$target"
  python3 - "$target" <<'PYTHON'
import sys
from pathlib import Path
path = Path(sys.argv[1])
path.write_text(path.read_text().replace("                    aborted,", "                    aborted: changed,"))
PYTHON
  before="$(sha256sum "$target")"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>"$TEST_TMPDIR/patch-error" || status=$?
  assert_equals 1 "$status"
  assert_equals "$before" "$(sha256sum "$target")"
}

test_pi_compaction_patch_supports_086_lifecycle() {
  local target="$TEST_TMPDIR/agent-session.mjs" status=0 before output
  write_086_fixture "$target"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE" || status=$?
  assert_equals 0 "$status"
  if [[ "$status" != 0 ]]; then return; fi
  output="$(node "$target" 2>>"$ERROR_FILE")"
  assert_equals "sent" "$output"
  before="$(sha256sum "$target")"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>>"$ERROR_FILE"
  assert_equals "$before" "$(sha256sum "$target")"
}

test_pi_compaction_patch_rejects_partial_086_source() {
  local target="$TEST_TMPDIR/agent-session.mjs" status=0 before
  write_086_fixture "$target"
  # An unrecognized change to the consolidated error event must fail atomically.
  python3 - "$target" <<'PYTHON'
import sys
from pathlib import Path
path = Path(sys.argv[1])
path.write_text(path.read_text().replace("                    aborted,", "                    aborted: changed,"))
PYTHON
  before="$(sha256sum "$target")"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$target" 2>"$TEST_TMPDIR/patch-error" || status=$?
  assert_equals 1 "$status"
  assert_contains "$(<"$TEST_TMPDIR/patch-error")" 'Pi compaction patch source drift'
  assert_equals "$before" "$(sha256sum "$target")"
}

# Exact minified 1.4.0 boundaries; chunk names deliberately differ from the pin.
write_bundle_fixture() {
  mkdir -p "$1/chunks"
  printf '%s\n' 'createRequire(import.meta.url)("./cli-runtime.js");' > "$1/cli.js"
  printf '%s\n' 'import{main}from"./chunks/chunk-test.js";main();' > "$1/cli-runtime.js"
  cat > "$1/chunks/chunk-test.js" <<'EOF'
async _runAutoCompaction(reason,willRetry){
return this._emit({type:"compaction_end",reason,result,aborted:!1,willRetry}),willRetry?!0:this.agent.hasQueuedMessages()
this._emit({type:"compaction_end",reason,result:void 0,aborted,willRetry:!1,errorMessage:errorMessage5}),await this._emitSessionCompactFailed
}
let{text:currentText,images:currentImages}=processedInput,expandedText=currentText;
EOF
}

test_pi_compaction_patch_includes_shipped_bundle_and_is_idempotent() {
  local sdk="$TEST_TMPDIR/sdk.js" bundle="$TEST_TMPDIR/bundle" before
  write_099_fixture "$sdk"
  write_bundle_fixture "$bundle"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$sdk" "$bundle" 2>>"$ERROR_FILE"
  assert_contains "$(<"$bundle/chunks/chunk-test.js")" 'this._autoCompactionAbortController=void 0,this._emit'
  assert_contains "$(<"$bundle/chunks/chunk-test.js")" 'await this.waitForIdle();let{text:'
  before="$(sha256sum "$sdk" "$bundle/chunks/chunk-test.js")"
  python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$sdk" "$bundle" 2>>"$ERROR_FILE"
  assert_equals "$before" "$(sha256sum "$sdk" "$bundle/chunks/chunk-test.js")"
}

test_pi_compaction_patch_bundle_drift_fails_before_sdk_write() {
  local sdk="$TEST_TMPDIR/sdk.js" bundle="$TEST_TMPDIR/bundle" before status variant
  for variant in missing duplicate partial extra_original patched_extra_original unlinked; do
    rm -rf "$bundle"
    write_099_fixture "$sdk"
    write_bundle_fixture "$bundle"
    python3 - "$bundle" "$variant" <<'PYTHON'
from pathlib import Path
import sys
p = Path(sys.argv[1]); variant = sys.argv[2]
f = p / "chunks/chunk-test.js"; s = f.read_text()
if variant == "missing": s = s.replace('aborted:!1,willRetry}', 'aborted:!0,willRetry}')
if variant == "duplicate": (p / "chunks/duplicate.js").write_text(s)
if variant == "partial": s = s.replace('return this._emit', 'return this._autoCompactionAbortController=void 0,this._emit')
if variant == "extra_original": s += s
if variant == "patched_extra_original":
    success = 'this._emit({type:"compaction_end",reason,result,aborted:!1,willRetry})'
    error = 'this._emit({type:"compaction_end",reason,result:void 0,aborted,willRetry:!1,errorMessage:errorMessage5})'
    boundary = 'let{text:currentText,images:currentImages}=processedInput,expandedText=currentText;'
    for emit in (success, error):
        s = s.replace(emit, 'this._autoCompactionAbortController=void 0,' + emit)
    s = s.replace(boundary, 'if(this.isStreaming&&!this.agent.state.isStreaming)await this.waitForIdle();' + boundary)
    s += success
if variant == "unlinked": (p / "cli-runtime.js").write_text('import "./chunks/other.js";')
f.write_text(s)
PYTHON
    before="$(sha256sum "$sdk" "$bundle/chunks/chunk-test.js")"
    status=0
    python3 "$REPO_DIR/scripts/patch_pi_compaction.py" "$sdk" "$bundle" 2>"$TEST_TMPDIR/patch-error" || status=$?
    assert_equals 1 "$status"
    assert_contains "$(<"$TEST_TMPDIR/patch-error")" 'Pi compaction patch source drift'
    assert_equals "$before" "$(sha256sum "$sdk" "$bundle/chunks/chunk-test.js")"
  done
}
