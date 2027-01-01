import * as fs from "node:fs";
import * as path from "node:path";
import { randomUUID } from "node:crypto";

type TomlObject = Record<string, unknown>;
const BARE_KEY_RE = /^[A-Za-z0-9_-]+$/;

function isObject(value: unknown): value is TomlObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function formatKey(key: string): string {
  return BARE_KEY_RE.test(key) ? key : JSON.stringify(key);
}

function formatValue(val: unknown): string {
  if (typeof val === "boolean") return val ? "true" : "false";
  if (typeof val === "number") return String(val);
  if (typeof val === "string") return JSON.stringify(val);
  if (Array.isArray(val)) return "[" + val.map(formatValue).join(", ") + "]";
  if (isObject(val)) {
    const items = Object.entries(val)
      .map(([k, v]) => `${formatKey(k)} = ${formatValue(v)}`)
      .join(", ");
    return items ? `{ ${items} }` : "{}";
  }
  throw new TypeError(`Unsupported TOML value type: ${typeof val}`);
}

function dumpToml(doc: TomlObject): string {
  const lines: string[] = [];

  function emitTable(table: TomlObject, prefix: string[]): void {
    const scalars: Array<[string, unknown]> = [];
    const subtables: Array<[string, TomlObject]> = [];
    for (const [k, v] of Object.entries(table)) {
      if (isObject(v)) subtables.push([k, v]);
      else scalars.push([k, v]);
    }
    if (prefix.length > 0 && (scalars.length > 0 || subtables.length === 0)) {
      if (lines.length > 0) lines.push("");
      lines.push("[" + prefix.map(formatKey).join(".") + "]");
    }
    for (const [k, v] of scalars) {
      lines.push(`${formatKey(k)} = ${formatValue(v)}`);
    }
    for (const [k, v] of subtables) {
      emitTable(v, [...prefix, k]);
    }
  }

  emitTable(doc, []);
  return lines.join("\n") + "\n";
}

function readTomlNofollow(filePath: string): {
  data: TomlObject;
  existed: boolean;
} {
  const { O_RDONLY, O_NOFOLLOW } = fs.constants;
  let fd: number;
  try {
    fd = fs.openSync(filePath, O_RDONLY | (O_NOFOLLOW ?? 0));
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === "ENOENT") {
      return { data: {}, existed: false };
    }
    throw err;
  }
  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile() || (process.geteuid && st.uid !== process.geteuid())) {
      throw new Error(`Unsafe target file: ${filePath}`);
    }
    const raw = fs.readFileSync(fd, "utf8");
    if (!raw.trim()) return { data: {}, existed: true };
    return { data: Bun.TOML.parse(raw) as TomlObject, existed: true };
  } finally {
    fs.closeSync(fd);
  }
}

function atomicWrite(filePath: string, content: string): void {
  const dir = path.dirname(filePath) || ".";
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const tmpPath = path.join(dir, `.config.toml.${randomUUID()}`);
  const fd = fs.openSync(tmpPath, "wx", 0o600);
  try {
    fs.fchmodSync(fd, 0o600);
    fs.writeFileSync(fd, content, "utf8");
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
  try {
    fs.renameSync(tmpPath, filePath);
  } catch (err) {
    fs.rmSync(tmpPath, { force: true });
    throw err;
  }
}

function mergeConfig(doc: TomlObject, payload: TomlObject): TomlObject {
  const out = structuredClone(doc);
  if (out.schema_version === undefined) out.schema_version = 2;

  const model: TomlObject = isObject(out.model) ? out.model : {};
  out.model = model;

  if (!model.provider) {
    model.provider = "omlx";
    model.name = payload.model;
    if (model.context_window_tokens === undefined) {
      model.context_window_tokens = payload.contextWindow;
    }
    if (model.max_output_tokens === undefined) {
      model.max_output_tokens = payload.maxOutputTokens;
    }
  }

  const providers: TomlObject = isObject(model.providers)
    ? model.providers
    : {};
  model.providers = providers;

  const reasoning = Boolean(payload.reasoning);
  providers.omlx = {
    name: "oMLX",
    protocol: "chat-completions",
    endpoint: payload.endpoint,
    enabled: true,
    models: [
      {
        id: payload.model,
        display_name: payload.displayName,
        enabled: true,
        capabilities: {
          tools: true,
          vision: false,
          reasoning,
          reasoning_effort_options: reasoning ? ["low", "medium", "high"] : [],
        },
      },
    ],
  };
  return out;
}

function main(): number {
  const args = process.argv.slice(2);
  if (args.length !== 2) {
    console.error("usage: merge-config.ts <config.toml> <payload-json>");
    return 2;
  }
  const [filePath, payloadJson] = args as [string, string];
  const payload = JSON.parse(payloadJson) as TomlObject;
  const { data: current, existed } = readTomlNofollow(filePath);
  const updated = mergeConfig(current, payload);
  if (existed && Bun.deepEquals(updated, current)) return 0;
  atomicWrite(filePath, dumpToml(updated));
  return 0;
}

if (import.meta.main) {
  process.exit(main());
}
