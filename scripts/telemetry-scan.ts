import * as fs from "node:fs";
import { homedir } from "node:os";
import { join, dirname } from "node:path";
const envHint =
  /^.[A-Z0-9_]*(?:TELEMETRY|ANALYTICS|DO_NOT_TRACK|USAGE_REPORT|CRASH_REPORT|ERROR_REPORTING|SEND_METRICS)/;
const envIgnore =
  /^(?:OTEL_|ATTR_|SEMRESATTRS_|NODE_API_|TEST_TELEMETRY|NOOP_TELEMETRY|LLVM_DISABLE_CRASH_REPORT|GO_TELEMETRY_CHILD|GLOBAL_TELEMETRY_PROVIDER)/;
const hostHint =
  /posthog|sentry|segment\.(?:io|com)|amplitude|mixpanel|statsig|featuregates|datadoghq|honeycomb|axiom\.co|bugsnag|rollbar|logtail|telemetry|analytics|ingest|intake|crashlytics|appcenter|newrelic|launchdarkly|^log\.|^logheap\./;
const hostIgnore =
  /^(?:docs?\.|mcp\.|opentelemetry\.io$)|https?$|[a-z](?:com|io|net|dev)[a-z]{3,}$/;
const cachePath = join(
  process.env.XDG_CACHE_HOME ?? homedir() + "/.cache",
  "telemetry-audit.json",
);
let cache: Record<string, [string, string[], string[]]> = {};
try {
  cache = JSON.parse(fs.readFileSync(cachePath, "utf8")) ?? {};
} catch {}
function scan(path: string) {
  const stat = fs.statSync(path);
  if (!stat.isFile() || stat.size < 65536) return;
  if (!/\.(asar|js|mjs|cjs|node|dylib)$/.test(path))
    fs.accessSync(path, fs.constants.X_OK);
  const key = stat.size + ":" + Math.floor(stat.mtimeMs / 1000);
  if (cache[path]?.[0] === key) return cache[path];
  const env = new Set<string>(),
    hosts = new Set<string>();
  const fd = fs.openSync(path, "r");
  try {
    const buf = Buffer.allocUnsafe(2 ** 20);
    let carry = "";
    while (true) {
      const n = fs.readSync(fd, buf, 0, buf.length, null);
      const data = carry + buf.toString("latin1", 0, n);
      const last = n ? Math.max(0, data.length - 4096) : data.length;
      for (const [name] of data.matchAll(/[A-Z][A-Z0-9_]{9,}/g))
        if (
          envHint.test(name) &&
          !envIgnore.test(name) &&
          (!n || !data.endsWith(name))
        )
          env.add(name);
      for (const m of data.matchAll(/https:\/\/((?:[a-z0-9-]+\.)+[a-z]{2,})/g))
        if (
          (!n || m.index! + m[0].length < data.length) &&
          hostHint.test(m[1]) &&
          !hostIgnore.test(m[1])
        )
          hosts.add(m[1]);
      if (!n) break;
      carry = data.slice(last);
    }
  } finally {
    fs.closeSync(fd);
  }
  return (cache[path] = [key, [...env].sort(), [...hosts].sort()]);
}
function entries(dir: string) {
  try {
    return fs
      .readdirSync(dir, { withFileTypes: true })
      .sort((a, b) => a.name.localeCompare(b.name));
  } catch {
    return [];
  }
}
function* walk(
  dir: string,
  tool?: string,
  parts: string[] = [],
): Generator<[string, string]> {
  for (const entry of entries(dir)) {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) {
      const next = [...parts, entry.name];
      const id =
        tool ??
        (next.length === 5
          ? next
              .slice(2, 4)
              .filter((p) => next[1] !== "registry.npmjs.org" || p !== "-")
              .join("/")
          : undefined);
      yield* walk(path, id, next);
    } else if (tool) yield [tool, path];
  }
}
function* units(root: string): Generator<[string, string]> {
  root = root.replace(/^~(?=\/|$)/, homedir()).replace(/\/+$/, "");
  if (root.endsWith("Applications")) {
    for (const { name } of entries(root))
      if (name.endsWith(".app"))
        yield* walk(join(root, name, "Contents"), name);
  } else if (root.includes("/pkgs")) yield* walk(root);
  else
    for (const { name } of entries(root)) {
      try {
        yield [
          name.replace(/^\.(.*)-wrapped$/, "$1"),
          fs.realpathSync(join(root, name)),
        ];
      } catch {}
    }
}
const args = process.argv.slice(2),
  [ledger, ...roots] = args.filter((s) => !s.startsWith("--"));
const { tools } = JSON.parse(fs.readFileSync(ledger, "utf8"));
const found = new Map<string, { env: Set<string>; hosts: Set<string> }>();
for (const root of roots)
  for (const [tool, path] of units(root)) {
    let hit;
    try {
      hit = scan(path);
    } catch {
      continue;
    }
    if (!hit || (!hit[1].length && !hit[2].length)) continue;
    const group = found.get(tool) ?? {
      env: new Set<string>(),
      hosts: new Set<string>(),
    };
    for (const e of hit[1]) group.env.add(e);
    for (const h of hit[2]) group.hosts.add(h);
    found.set(tool, group);
  }
try {
  fs.mkdirSync(dirname(cachePath), { recursive: true });
  const tmp = cachePath + "." + crypto.randomUUID();
  fs.writeFileSync(tmp, JSON.stringify(cache), { flag: "wx", mode: 0o600 });
  fs.renameSync(tmp, cachePath);
} catch {}
const sorted = [...found.keys()].sort().map(
  (name) =>
    [
      name,
      {
        env: [...found.get(name)!.env].sort(),
        hosts: [...found.get(name)!.hosts].sort(),
      },
    ] as const,
);
if (args.includes("--json"))
  console.log(JSON.stringify(Object.fromEntries(sorted), null, 2));
const unknown = sorted.filter(([name]) => !Object.hasOwn(tools, name));
for (const [name, group] of unknown) {
  console.error("telemetry-audit: unclassified", name);
  for (const e of group.env) console.error("  env  ", e);
  for (const h of group.hosts) console.error("  host ", h);
}
if (unknown.length) {
  console.error(
    "telemetry-audit: classify each tool in lib/telemetry-ledger.json (disabled: opt-out wired up / blocked: list domains for the DNS denylist / none: no remote telemetry)",
  );
  if (!args.includes("--warn")) process.exitCode = 1;
} else if (!args.includes("--json"))
  console.log(
    `telemetry-audit: ${found.size} tools with telemetry indicators, all classified`,
  );
