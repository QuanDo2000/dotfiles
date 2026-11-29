#!/usr/bin/env bash

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/helpers.sh"

setup() { init_test_env; }
teardown() { cleanup_test_env; }

test_hermes_pi_delegate_fast_queries_parent_and_fails_closed() {
  local root="$TEST_TMPDIR/install/src" helper output tier expected
  helper="$REPO_DIR/config/shared/ai/hermes/pi-delegate-fast.sh"
  mkdir -p "$root/hermes_cli" "$root/../venv/bin"
  ln -s "$(command -v python3)" "$root/../venv/bin/python"
  printf 'def get_hermes_home(): return "parent-home"\n' >"$root/hermes_constants.py"
  cat >"$root/hermes_cli/gateway_runtime.py" <<'PY'
import os
from types import SimpleNamespace


def discover_gateway_endpoint(home, *, timeout):
    assert home == "parent-home" and timeout > 0
    if os.environ["TEST_TIER"] == "offline":
        return SimpleNamespace(state="missing", endpoint=None)
    return SimpleNamespace(state="ready", endpoint="parent-endpoint")
PY
  cat >"$root/hermes_cli/gateway_client.py" <<'PY'
import asyncio
import os
from contextlib import asynccontextmanager


@asynccontextmanager
async def connect_gateway(endpoint):
    assert endpoint == "parent-endpoint"
    yield Client()


class Client:
    async def rpc(self, method, *, session_id, _timeout):
        assert method == "session.info" and session_id == "parent-session" and _timeout > 0
        print("RPC stdout must not reach the launcher", flush=True)
        tier = os.environ["TEST_TIER"]
        if tier == "failure":
            raise RuntimeError("RPC errors must not reach the launcher")
        if tier == "stall":
            await asyncio.sleep(60)
        return {"service_tier": tier}
PY

  for tier in priority standard offline failure stall; do
    expected=0
    if [[ $tier == priority ]]; then expected=1; fi
    output=$(HERMES_PYTHON_SRC_ROOT="$root" HERMES_SESSION_ID=parent-session TEST_TIER="$tier" \
      bash "$helper" 2>"$TEST_TMPDIR/stderr") || return 1
    assert_equals "$expected" "$output" "$tier"
    assert_exit_code 0 test ! -s "$TEST_TMPDIR/stderr"
  done
  output=$(HERMES_PYTHON_SRC_ROOT="$root" HERMES_SESSION_ID="" TEST_TIER=priority bash "$helper") || return 1
  assert_equals 0 "$output" "missing parent session"
}
