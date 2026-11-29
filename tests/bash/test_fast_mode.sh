#!/usr/bin/env bash
# Shared Pi fast-mode toggle tests.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/helpers.sh"

extension_dir="$REPO_DIR/config/shared/ai/pi/fast-mode"

setup() {
  init_test_env
}

teardown() {
  cleanup_test_env
}

test_fast_mode_rewrites_only_supported_openai_codex_requests() {
  assert_file_exists "$extension_dir/core.ts"
  [ -f "$extension_dir/core.ts" ] || return

  CORE="file://$extension_dir/core.ts" assert_exit_code 0 node --input-type=module - <<'JS'
const { isFastModeModel, rewriteFastModeProviderRequest } = await import(process.env.CORE);
const check = (condition, message) => { if (!condition) throw new Error(message); };
const payload = { model: "gpt-6-astra", stream: true };
check(isFastModeModel({ provider: "openai-codex", id: "gpt-6-astra" }), "Astra rejected");
check(isFastModeModel({ provider: "openai-codex", id: "gpt-5.6-sol" }), "Sol rejected");
check(isFastModeModel({ provider: "openai-codex", id: "gpt-5.6-luna" }), "Luna rejected");
check(!isFastModeModel({ provider: "openai-codex", id: "gpt-5.6-terra" }), "Terra accepted");
check(!isFastModeModel({ provider: "openai", id: "gpt-6-astra" }), "wrong provider accepted");
const rewritten = rewriteFastModeProviderRequest(payload, true, { provider: "openai-codex", id: "gpt-6-astra" });
check(rewritten !== payload && rewritten.service_tier === "priority", "supported request not rewritten");
check(rewriteFastModeProviderRequest(payload, false, { provider: "openai-codex", id: "gpt-6-astra" }) === payload, "disabled request changed");
check(rewriteFastModeProviderRequest(payload, true, { provider: "openai-codex", id: "gpt-5.6-terra" }) === payload, "unsupported request changed");
JS
}

test_fast_mode_extension_toggles_and_persists_session_state() {
  assert_file_exists "$extension_dir/index.ts"
  [ -f "$extension_dir/index.ts" ] || return

  local output="$TEST_TMPDIR/rpc.jsonl"
  printf '%s\n' \
    '{"id":"commands","type":"get_commands"}' \
    '{"id":"on","type":"prompt","message":"/fast on"}' \
    '{"id":"status","type":"prompt","message":"/fast status"}' |
    pi --mode rpc --no-session --no-extensions -e "$extension_dir/index.ts" >"$output"

  assert_exit_code 0 jq -e '
    select(.type == "response" and .id == "commands" and .success == true) |
    any(.data.commands[]; .name == "fast")
  ' "$output"
  assert_exit_code 0 jq -e 'select(.type == "entry_appended" and .entry.customType == "fast-mode-state" and .entry.data.enabled == true)' "$output"
  assert_exit_code 0 jq -e 'select(.type == "extension_ui_request" and .method == "notify" and (.message | contains("Fast mode is on")))' "$output"
}

test_fast_mode_extension_inherits_launch_preference() {
  local agent_dir="$TEST_TMPDIR/pi-agent" output value expected
  mkdir -p "$agent_dir"

  for value in 1 invalid 0; do
    expected=off
    if [ "$value" = 1 ]; then expected=on; fi
    # Explicit standard must win even when the local default is Fast.
    if [ "$value" = 0 ]; then touch "$agent_dir/fast-mode.enabled"; fi
    output="$TEST_TMPDIR/fast-$value.jsonl"
    printf '%s\n' '{"id":"status","type":"prompt","message":"/fast status"}' |
      PI_CODING_AGENT_DIR="$agent_dir" PI_DELEGATE_FAST="$value" PI_FAST_MODE=1 \
      pi --mode rpc --no-session --no-extensions -e "$extension_dir/index.ts" >"$output"

    assert_exit_code 0 jq -es --arg expected "Fast mode is $expected" '
      any(.[]; .type == "response" and .id == "status" and .success == true) and
      any(.[]; .type == "extension_ui_request" and .method == "notify" and (.message | startswith($expected))) and
      all(.[]; .type != "agent_start")
    ' "$output"
  done
}
