#!/usr/bin/env bash
# AReaL ACP shim が衝突する stdio MCP 環境変数だけを /usr/bin/env 引数へ移し、
# 非衝突の環境変数や他メッセージはそのまま通すことを確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
shim="$root/modules/programs/harness/areal/acp-shim.py"

python3 - "$shim" <<'PY'
import importlib.util
import json
import sys

spec = importlib.util.spec_from_file_location("acp_shim", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

msg = {
    "jsonrpc": "2.0",
    "id": 2,
    "method": "session/new",
    "params": {
        "cwd": "/tmp/ws",
        "mcpServers": [
            {
                "name": "t3-code",
                "command": "/Applications/T3.app/Contents/MacOS/T3",
                "args": ["--app", "acp-mcp-bridge"],
                "env": [
                    {"name": "ELECTRON_RUN_AS_NODE", "value": "1"},
                    {"name": "T3_ACP_MCP_ENDPOINT", "value": "http://127.0.0.1:1/mcp"},
                    {"name": "T3_ACP_MCP_AUTHORIZATION", "value": "Bearer tok-a"},
                ],
            },
            {
                "name": "gh-intel-portal",
                "command": "/Applications/T3.app/Contents/MacOS/T3",
                "args": ["--app", "acp-mcp-bridge"],
                "env": [
                    {"name": "ELECTRON_RUN_AS_NODE", "value": "1"},
                    {"name": "T3_ACP_MCP_ENDPOINT", "value": "http://127.0.0.1:1/up/portal"},
                    {"name": "T3_ACP_MCP_AUTHORIZATION", "value": "Bearer tok-b"},
                ],
            },
        ],
    },
}

out = json.loads(mod.transform_message((json.dumps(msg) + "\n").encode("utf-8")).decode("utf-8"))
s0, s1 = out["params"]["mcpServers"]
assert s0["command"] == "/usr/bin/env"
assert s0["args"][:2] == [
    "T3_ACP_MCP_ENDPOINT=http://127.0.0.1:1/mcp",
    "T3_ACP_MCP_AUTHORIZATION=Bearer tok-a",
]
assert s0["args"][2:] == ["/Applications/T3.app/Contents/MacOS/T3", "--app", "acp-mcp-bridge"]
assert s0["env"] == [{"name": "ELECTRON_RUN_AS_NODE", "value": "1"}]

assert s1["command"] == "/usr/bin/env"
assert s1["args"][:2] == [
    "T3_ACP_MCP_ENDPOINT=http://127.0.0.1:1/up/portal",
    "T3_ACP_MCP_AUTHORIZATION=Bearer tok-b",
]
assert s1["env"] == [{"name": "ELECTRON_RUN_AS_NODE", "value": "1"}]

# 非衝突なら変更しない
single = {
    "jsonrpc": "2.0",
    "id": 3,
    "method": "session/new",
    "params": {"cwd": "/tmp/ws", "mcpServers": [msg["params"]["mcpServers"][0]]},
}
raw = (json.dumps(single) + "\n").encode("utf-8")
assert mod.transform_message(raw) == raw
PY

echo "ok: acp-shim isolates colliding MCP env vars without altering non-colliding requests"
