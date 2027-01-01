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

# streaming server_error で自動 continue を挿入し、成功応答を元の id に戻す
tracker = mod.PromptRetryTracker(max_retries=2)
prompt_req = {"jsonrpc": "2.0", "id": 7, "method": "session/prompt", "params": {"sessionId": "s1", "prompt": [{"type": "text", "text": "hi"}]}}
tracker.observe_client_message((json.dumps(prompt_req) + "\n").encode("utf-8"))

err_resp = {"jsonrpc": "2.0", "id": 7, "error": {"code": -32002, "message": 'model reported a streaming error (event=error, code=None, type=Some("server_error"), reason=None)'}}
client_line, retry_req = tracker.handle_server_line((json.dumps(err_resp) + "\n").encode("utf-8"))
assert client_line is None
retry_obj = json.loads(retry_req.decode("utf-8"))
assert retry_obj["method"] == "session/prompt"
assert retry_obj["params"]["sessionId"] == "s1"
assert "Continue" in retry_obj["params"]["prompt"][0]["text"]

ok_resp = {"jsonrpc": "2.0", "id": retry_obj["id"], "result": {"stopReason": "end_turn"}}
client_line, retry_req = tracker.handle_server_line((json.dumps(ok_resp) + "\n").encode("utf-8"))
assert retry_req is None
assert json.loads(client_line.decode("utf-8")) == {"jsonrpc": "2.0", "id": 7, "result": {"stopReason": "end_turn"}}

# session/cancel 済みならリトライしない
tracker2 = mod.PromptRetryTracker(max_retries=2)
tracker2.observe_client_message((json.dumps(prompt_req) + "\n").encode("utf-8"))
tracker2.observe_client_message((json.dumps({"jsonrpc": "2.0", "method": "session/cancel", "params": {"sessionId": "s1"}}) + "\n").encode("utf-8"))
client_line, retry_req = tracker2.handle_server_line((json.dumps(err_resp) + "\n").encode("utf-8"))
assert retry_req is None and client_line is not None
PY

echo "ok: acp-shim isolates colliding MCP env vars and auto-continues transient server_error"
