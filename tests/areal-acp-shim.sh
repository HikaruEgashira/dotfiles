#!/usr/bin/env bash
# AReaL ACP shim (Bun) が衝突する stdio MCP 環境変数だけを /usr/bin/env 引数へ移し、
# 一時的な streaming server_error で自動 continue を挿入することを確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
shim="$root/modules/programs/harness/areal/acp-shim.ts"

run_bun() {
  if command -v bun >/dev/null 2>&1; then
    bun --no-install "$@"
  else
    nix shell --inputs-from "$root" nixpkgs#bun --command bun --no-install "$@"
  fi
}

run_bun -e '
const { PromptRetryTracker, transformMessage } = await import(process.argv[1]!);

const msg = {
  jsonrpc: "2.0",
  id: 2,
  method: "session/new",
  params: {
    cwd: "/tmp/ws",
    mcpServers: [
      {
        name: "t3-code",
        command: "/Applications/T3.app/Contents/MacOS/T3",
        args: ["--app", "acp-mcp-bridge"],
        env: [
          { name: "ELECTRON_RUN_AS_NODE", value: "1" },
          { name: "T3_ACP_MCP_ENDPOINT", value: "http://127.0.0.1:1/mcp" },
          { name: "T3_ACP_MCP_AUTHORIZATION", value: "Bearer tok-a" },
        ],
      },
      {
        name: "gh-intel-portal",
        command: "/Applications/T3.app/Contents/MacOS/T3",
        args: ["--app", "acp-mcp-bridge"],
        env: [
          { name: "ELECTRON_RUN_AS_NODE", value: "1" },
          { name: "T3_ACP_MCP_ENDPOINT", value: "http://127.0.0.1:1/up/portal" },
          { name: "T3_ACP_MCP_AUTHORIZATION", value: "Bearer tok-b" },
        ],
      },
    ],
  },
};

const out = JSON.parse(transformMessage(JSON.stringify(msg) + "\n"));
const [s0, s1] = out.params.mcpServers;
if (s0.command !== "/usr/bin/env") throw new Error("s0 command mismatch");
if (JSON.stringify(s0.args.slice(0, 2)) !== JSON.stringify([
  "T3_ACP_MCP_ENDPOINT=http://127.0.0.1:1/mcp",
  "T3_ACP_MCP_AUTHORIZATION=Bearer tok-a",
])) throw new Error("s0 args mismatch");
if (JSON.stringify(s0.env) !== JSON.stringify([{ name: "ELECTRON_RUN_AS_NODE", value: "1" }])) {
  throw new Error("s0 env mismatch");
}
if (s1.command !== "/usr/bin/env") throw new Error("s1 command mismatch");

const singleRaw = JSON.stringify({
  jsonrpc: "2.0",
  id: 3,
  method: "session/new",
  params: { cwd: "/tmp/ws", mcpServers: [msg.params.mcpServers[0]] },
}) + "\n";
if (transformMessage(singleRaw) !== singleRaw) throw new Error("non-colliding altered");

const tracker = new PromptRetryTracker(2);
const promptReq = {
  jsonrpc: "2.0",
  id: 7,
  method: "session/prompt",
  params: { sessionId: "s1", prompt: [{ type: "text", text: "hi" }] },
};
tracker.observeClientMessage(JSON.stringify(promptReq) + "\n");

const errResp = {
  jsonrpc: "2.0",
  id: 7,
  error: {
    code: -32002,
    message: "model reported a streaming error (event=error, code=None, type=Some(\"server_error\"), reason=None)",
  },
};
const r1 = tracker.handleServerLine(JSON.stringify(errResp) + "\n");
if (r1.clientLine !== null || r1.retryReq === null) throw new Error("expected retry");
const retryObj = JSON.parse(r1.retryReq);
if (retryObj.method !== "session/prompt" || retryObj.params.sessionId !== "s1") {
  throw new Error("unexpected retry req");
}

const r2 = tracker.handleServerLine(
  JSON.stringify({ jsonrpc: "2.0", id: retryObj.id, result: { stopReason: "end_turn" } }) + "\n",
);
if (r2.retryReq !== null || JSON.parse(r2.clientLine!).id !== 7) {
  throw new Error("expected rewritten orig id");
}

const tracker2 = new PromptRetryTracker(2);
tracker2.observeClientMessage(JSON.stringify(promptReq) + "\n");
tracker2.observeClientMessage(
  JSON.stringify({ jsonrpc: "2.0", method: "session/cancel", params: { sessionId: "s1" } }) + "\n",
);
const r3 = tracker2.handleServerLine(JSON.stringify(errResp) + "\n");
if (r3.retryReq !== null || r3.clientLine === null) throw new Error("cancelled should not retry");
' "$shim"

echo "ok: acp-shim (bun) isolates colliding MCP env vars and auto-continues transient server_error"
