# Body of the Home Manager hermes-pi-delegate-fast command.
source_root=${HERMES_PYTHON_SRC_ROOT:-}
if [[ -z ${HERMES_SESSION_ID:-} || $source_root != /* || ! -x $source_root/../venv/bin/python ]]; then
  printf '0\n'
  exit 0
fi

# Bound the entire probe, including imports, handshake and connection teardown.
# Only the exit status crosses this boundary; discard all library output.
status=0
timeout -k 1s 3s "$source_root/../venv/bin/python" -IB - >/dev/null 2>&1 <<'PY' || status=$?
import asyncio
import os
import sys

sys.path.insert(0, os.environ["HERMES_PYTHON_SRC_ROOT"])
from hermes_cli.gateway_client import connect_gateway
from hermes_cli.gateway_runtime import discover_gateway_endpoint
from hermes_constants import get_hermes_home


async def parent_is_fast():
    discovery = discover_gateway_endpoint(get_hermes_home(), timeout=1)
    if discovery.state != "ready" or discovery.endpoint is None:
        return False  # Never let connect_gateway discover or start an owner.
    async with connect_gateway(discovery.endpoint) as client:
        info = await client.rpc("session.info", session_id=os.environ["HERMES_SESSION_ID"], _timeout=1)
        return info.get("service_tier") == "priority"


sys.exit(42 if asyncio.run(parent_is_fast()) else 0)
PY
if [[ $status == 42 ]]; then
  printf '1\n'
else
  printf '0\n'
fi
