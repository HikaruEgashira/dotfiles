import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";

const VALID_ENV_NAME = /^[A-Za-z_][A-Za-z0-9_]*$/;
const MAX_STREAM_RETRIES = 2;
const CONTINUE_TEXT =
  "Continue from where you left off. Your previous tool call failed due to a transient streaming error.";

type EnvEntry = { name: string; value: string };
type JsonObject = Record<string, unknown>;

function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function envPairs(rawEnv: unknown): Array<[string, string]> {
  if (Array.isArray(rawEnv)) {
    const pairs: Array<[string, string]> = [];
    for (const item of rawEnv) {
      if (
        isObject(item) &&
        typeof item.name === "string" &&
        typeof item.value === "string"
      ) {
        pairs.push([item.name, item.value]);
      }
    }
    return pairs;
  }
  if (isObject(rawEnv)) {
    const pairs: Array<[string, string]> = [];
    for (const [k, v] of Object.entries(rawEnv)) {
      if (typeof v === "string") pairs.push([k, v]);
    }
    return pairs;
  }
  return [];
}

function collidingEnvNames(servers: unknown[]): Set<string> {
  const seen = new Map<string, string>();
  const colliding = new Set<string>();
  for (const srv of servers) {
    if (!isObject(srv) || typeof srv.command !== "string") continue;
    for (const [name, value] of envPairs(srv.env)) {
      const prev = seen.get(name);
      if (prev !== undefined && prev !== value) {
        colliding.add(name);
      } else if (prev === undefined) {
        seen.set(name, value);
      }
    }
  }
  return colliding;
}

function isSafeEnvAssignment(name: string, value: string): boolean {
  return VALID_ENV_NAME.test(name) && !value.includes("\0");
}

export function rewriteMcpServers(servers: unknown[]): unknown[] {
  const colliding = collidingEnvNames(servers);
  if (colliding.size === 0) return servers;

  return servers.map((srv) => {
    if (!isObject(srv) || typeof srv.command !== "string") return srv;
    const pairs = envPairs(srv.env);
    const moved: string[] = [];
    const kept: EnvEntry[] = [];
    for (const [name, value] of pairs) {
      if (colliding.has(name) && isSafeEnvAssignment(name, value)) {
        moved.push(`${name}=${value}`);
      } else {
        kept.push({ name, value });
      }
    }
    if (moved.length === 0) return srv;

    const origArgs = Array.isArray(srv.args)
      ? srv.args.filter((a): a is string => typeof a === "string")
      : [];
    const env = Array.isArray(srv.env)
      ? kept
      : Object.fromEntries(kept.map(({ name, value }) => [name, value]));
    return {
      ...srv,
      command: "/usr/bin/env",
      args: [...moved, srv.command, ...origArgs],
      env,
    };
  });
}

export function transformMessage(line: string): string {
  if (!line.trim()) return line;
  let msg: unknown;
  try {
    msg = JSON.parse(line);
  } catch {
    return line;
  }
  if (
    !isObject(msg) ||
    !isObject(msg.params) ||
    !Array.isArray(msg.params.mcpServers)
  ) {
    return line;
  }
  const newServers = rewriteMcpServers(msg.params.mcpServers);
  if (newServers === msg.params.mcpServers) return line;
  return (
    JSON.stringify({
      ...msg,
      params: { ...msg.params, mcpServers: newServers },
    }) + "\n"
  );
}

function isRetryableStreamError(msg: JsonObject): boolean {
  if (!isObject(msg.error) || typeof msg.error.message !== "string")
    return false;
  return (
    msg.error.message.includes("model reported a streaming error") &&
    msg.error.message.includes("server_error")
  );
}

type PromptState = {
  origId: unknown;
  sessionId: string;
  retries: number;
  cancelled: boolean;
};

export class PromptRetryTracker {
  private readonly maxRetries: number;
  private readonly inflight = new Map<string, PromptState>();
  private seq = 0;

  constructor(maxRetries = MAX_STREAM_RETRIES) {
    this.maxRetries = maxRetries;
  }

  private static idKey(rpcId: unknown): string {
    return JSON.stringify(rpcId);
  }

  observeClientMessage(line: string): void {
    let msg: unknown;
    try {
      msg = JSON.parse(line);
    } catch {
      return;
    }
    if (!isObject(msg) || !isObject(msg.params)) return;
    if (
      msg.method === "session/prompt" &&
      "id" in msg &&
      typeof msg.params.sessionId === "string" &&
      msg.params.sessionId
    ) {
      this.inflight.set(PromptRetryTracker.idKey(msg.id), {
        origId: msg.id,
        sessionId: msg.params.sessionId,
        retries: 0,
        cancelled: false,
      });
    } else if (
      msg.method === "session/cancel" &&
      typeof msg.params.sessionId === "string"
    ) {
      for (const state of this.inflight.values()) {
        if (state.sessionId === msg.params.sessionId) state.cancelled = true;
      }
    }
  }

  handleServerLine(line: string): {
    clientLine: string | null;
    retryReq: string | null;
  } {
    let msg: unknown;
    try {
      msg = JSON.parse(line);
    } catch {
      return { clientLine: line, retryReq: null };
    }
    if (!isObject(msg) || !("id" in msg) || "method" in msg) {
      return { clientLine: line, retryReq: null };
    }
    const key = PromptRetryTracker.idKey(msg.id);
    const state = this.inflight.get(key);
    if (!state) return { clientLine: line, retryReq: null };
    this.inflight.delete(key);

    if (
      !state.cancelled &&
      state.retries < this.maxRetries &&
      isRetryableStreamError(msg)
    ) {
      state.retries += 1;
      this.seq += 1;
      const retryId = `__areal_shim_retry_${this.seq}`;
      this.inflight.set(PromptRetryTracker.idKey(retryId), state);
      const retryReq = {
        jsonrpc: "2.0",
        id: retryId,
        method: "session/prompt",
        params: {
          sessionId: state.sessionId,
          prompt: [{ type: "text", text: CONTINUE_TEXT }],
        },
      };
      return { clientLine: null, retryReq: JSON.stringify(retryReq) + "\n" };
    }

    if (msg.id !== state.origId) {
      return {
        clientLine: JSON.stringify({ ...msg, id: state.origId }) + "\n",
        retryReq: null,
      };
    }
    return { clientLine: line, retryReq: null };
  }
}

async function pumpLines(
  stream: ReadableStream<Uint8Array>,
  onLine: (line: string) => void,
): Promise<void> {
  const reader = stream.getReader();
  const decoder = new TextDecoder();
  let buf = "";
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += decoder.decode(value, { stream: true });
      let idx: number;
      while ((idx = buf.indexOf("\n")) !== -1) {
        onLine(buf.slice(0, idx + 1));
        buf = buf.slice(idx + 1);
      }
    }
    buf += decoder.decode();
    if (buf.length > 0) onLine(buf);
  } finally {
    reader.releaseLock();
  }
}

async function main(): Promise<number> {
  const args = process.argv.slice(2);
  if (args.length < 1) {
    process.stderr.write("usage: acp-shim.ts <areal-bin> [args...]\n");
    return 2;
  }

  const arealBin = args[0]!;
  let arealArgs = args.slice(1);
  let tempDataDir: string | null = null;
  const hasDataDir = arealArgs.some(
    (arg) => arg === "--data-dir" || arg.startsWith("--data-dir="),
  );
  if (!hasDataDir) {
    const baseDir = path.join(
      process.env.AREAL_HARNESS_HOME || path.join(os.homedir(), ".areal"),
      "t3-sessions",
    );
    fs.mkdirSync(baseDir, { recursive: true, mode: 0o700 });
    tempDataDir = fs.mkdtempSync(path.join(baseDir, "run-"));
    fs.chmodSync(tempDataDir, 0o700);
    arealArgs = ["--data-dir", tempDataDir, ...arealArgs];
  }

  const proc = Bun.spawn([arealBin, "acp", ...arealArgs], {
    stdin: "pipe",
    stdout: "pipe",
    stderr: "inherit",
  });

  const tracker = new PromptRetryTracker();
  const writeServer = (data: string) => {
    proc.stdin.write(data);
    proc.stdin.flush();
  };

  for (const sig of ["SIGTERM", "SIGINT"] as const) {
    process.on(sig, () => {
      try {
        proc.kill(sig);
      } catch {
        // already exited
      }
    });
  }

  const stdoutDone = pumpLines(proc.stdout, (line) => {
    const { clientLine, retryReq } = tracker.handleServerLine(line);
    if (retryReq !== null) writeServer(retryReq);
    if (clientLine !== null) process.stdout.write(clientLine);
  });

  try {
    await pumpLines(Bun.stdin.stream(), (line) => {
      const transformed = transformMessage(line);
      tracker.observeClientMessage(transformed);
      writeServer(transformed);
    });
  } finally {
    try {
      proc.stdin.end();
    } catch {
      // already closed
    }
  }

  await stdoutDone;
  const exitCode = await proc.exited;
  if (tempDataDir !== null) {
    fs.rmSync(tempDataDir, { recursive: true, force: true });
  }
  return exitCode;
}

if (import.meta.main) {
  process.exit(await main());
}
