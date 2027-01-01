import * as fs from "node:fs";
import * as path from "node:path";
import { randomUUID } from "node:crypto";

type JsonObject = Record<string, unknown>;
type EnvEntry = { name: string; value: string; sensitive: boolean };

function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function readJsonNofollow(filePath: string): {
  data: JsonObject | null;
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
      throw new Error(`Unsafe settings file: ${filePath}`);
    }
    const raw = fs.readFileSync(fd, "utf8");
    if (!raw.trim()) return { data: {}, existed: true };
    const parsed: unknown = JSON.parse(raw);
    if (!isObject(parsed)) {
      console.error(
        `t3codeProviders: ${filePath} must be a JSON object; left untouched`,
      );
      return { data: null, existed: true };
    }
    return { data: parsed, existed: true };
  } catch (err) {
    if (err instanceof SyntaxError) {
      console.error(
        `t3codeProviders: ${filePath} is not valid JSON; left untouched`,
      );
      return { data: null, existed: true };
    }
    throw err;
  } finally {
    fs.closeSync(fd);
  }
}

function atomicWrite(filePath: string, content: string): void {
  const dir = path.dirname(filePath) || ".";
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const tmpPath = path.join(dir, `.settings.json.${randomUUID()}`);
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

function mergeEnvironment(
  existing: unknown,
  managedVars: EnvEntry[],
): JsonObject[] {
  const managedByName = new Map(managedVars.map((e) => [e.name, e]));
  const merged: JsonObject[] = [];
  const seen = new Set<string>();
  if (Array.isArray(existing)) {
    for (const entry of existing) {
      if (isObject(entry) && typeof entry.name === "string") {
        if (seen.has(entry.name)) continue;
        seen.add(entry.name);
        const managed = managedByName.get(entry.name);
        merged.push(managed ? { ...managed } : structuredClone(entry));
      }
    }
  }
  for (const entry of managedVars) {
    if (!seen.has(entry.name)) {
      merged.push({ ...entry });
      seen.add(entry.name);
    }
  }
  return merged;
}

function mergeSettings(settings: JsonObject, payload: JsonObject): JsonObject {
  const out = structuredClone(settings);
  const instances = isObject(out.providerInstances)
    ? out.providerInstances
    : {};
  out.providerInstances = instances;

  const instanceId = String(payload.instanceId);
  const existing = instances[instanceId];
  const entry: JsonObject = isObject(existing) ? structuredClone(existing) : {};

  entry.driver = "acpRegistry";
  if (entry.displayName === undefined) entry.displayName = payload.displayName;
  if (entry.enabled === undefined) entry.enabled = true;
  if (entry.usageAccess === undefined) entry.usageAccess = "allowed";

  const cfg: JsonObject = isObject(entry.config)
    ? structuredClone(entry.config)
    : {};
  cfg.source = "local";
  cfg.commandPath = payload.commandPath;
  cfg.commandArgs = Array.isArray(payload.commandArgs)
    ? [...payload.commandArgs]
    : [];
  entry.config = cfg;

  const managedEnv = Array.isArray(payload.environment)
    ? (payload.environment as EnvEntry[])
    : [];
  if (managedEnv.length > 0) {
    entry.environment = mergeEnvironment(entry.environment, managedEnv);
  }

  instances[instanceId] = entry;
  return out;
}

function main(): number {
  const args = process.argv.slice(2);
  if (args.length !== 2) {
    console.error("usage: merge-settings.ts <settings.json> <payload-json>");
    return 2;
  }
  const [filePath, payloadJson] = args as [string, string];
  const payload = JSON.parse(payloadJson) as JsonObject;
  const { data: current, existed } = readJsonNofollow(filePath);
  if (current === null) return 0;
  const updated = mergeSettings(current, payload);
  if (existed && Bun.deepEquals(updated, current)) return 0;
  atomicWrite(filePath, JSON.stringify(updated, null, 2) + "\n");
  return 0;
}

if (import.meta.main) {
  process.exit(main());
}
