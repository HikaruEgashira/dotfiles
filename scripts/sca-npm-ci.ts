import * as fs from "node:fs";
import { relative, join } from "node:path";
import { tmpdir } from "node:os";
import { createHash } from "node:crypto";
const host = "sca.gh-intel.com";
function ensure(condition: unknown, reason: string): asserts condition {
  if (!condition) throw Error(reason);
}
function output(cmd: string[]) {
  const r = Bun.spawnSync(cmd);
  ensure(r.success, cmd[0] + " failed");
  return r.stdout;
}
export function packageName(path: string) {
  ensure(path.startsWith("node_modules/"), "unsupported package location");
  const names = path.slice(13).split("/node_modules/");
  ensure(
    names.every((n) =>
      /^(?:@[a-z0-9][a-z0-9._-]*\/)?[a-z0-9][a-z0-9._-]*$/.test(n),
    ),
    "unsupported package location",
  );
  return names.at(-1)!;
}
const archive = (name: string, version: string) =>
  `/${name}/-/${name.split("/").at(-1)}-${version}.tgz`;
export function coordinates(lock) {
  ensure(lock.lockfileVersion === 3, "requires lockfile v3");
  ensure(
    lock.packages &&
      typeof lock.packages === "object" &&
      !Array.isArray(lock.packages) &&
      !lock.packages[""]?.workspaces,
    "unsupported workspace or packages",
  );
  return Object.keys(lock.packages)
    .filter(Boolean)
    .map((path) => {
      const entry = lock.packages[path],
        name = packageName(path);
      ensure(
        (entry.name === undefined || entry.name === name) && !entry.link,
        "unsupported package alias or link",
      );
      ensure(
        !entry.inBundle,
        "bundled dependency lacks separate approval: " + path,
      );
      const { version, integrity } = entry;
      ensure(
        typeof version === "string" &&
          /^\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.+-]+)?$/.test(version),
        "unsupported version",
      );
      ensure(
        entry.resolved ===
          "https://registry.npmjs.org" + archive(name, version),
        "unsupported registry or alias",
      );
      ensure(
        typeof integrity === "string" &&
          /^sha512-[A-Za-z0-9+/]{86}==$/.test(integrity),
        "requires SHA-512 integrity",
      );
      return { name, version, integrity };
    });
}
async function get(
  url: string,
  headers: Record<string, string>,
  limit: number,
) {
  const response = await fetch(url, {
    headers,
    redirect: "manual",
    signal: AbortSignal.timeout(45000),
  });
  ensure(
    response.status === 200,
    new URL(url).host + " returned HTTP " + response.status,
  );
  const chunks: Uint8Array[] = [];
  let size = 0;
  for await (const chunk of response.body!) {
    size += chunk.byteLength;
    ensure(size <= limit, "response too large");
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}
export async function install(
  request = get,
  npmCli = "@npmCli@",
  run = output,
) {
  const git = (...args: string[]) => run(["git", ...args]);
  const origin = git("remote", "get-url", "origin").toString().trim();
  const match = origin.match(
    /^(?:https:\/\/github\.com|http:\/\/127\.0\.0\.1:9300)\/([\w.-]+\/[\w.-]+?)(?:\.git)?$/,
  );
  ensure(
    match && !match[1].split("/").some((s) => s === "." || s === ".."),
    "requires GitHub origin",
  );
  const repo = match[1],
    root = git("rev-parse", "--show-toplevel").toString().trim();
  const stat = (path: string) => fs.lstatSync(path, { throwIfNoEntry: false });
  ensure(
    !stat("npm-shrinkwrap.json"),
    "shrinkwrap overrides the approved lockfile",
  );
  ensure(!stat(".npmrc"), "project-specific npm configuration unsupported");
  ensure(
    !stat("node_modules")?.isSymbolicLink(),
    "symlinked node_modules unsupported",
  );
  function committed(path: string) {
    ensure(stat(path)?.isFile(), "requires committed dependency files");
    const fd = fs.openSync(
      path,
      fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW,
    );
    try {
      const data = fs.readFileSync(fd);
      ensure(
        data.equals(git("show", "HEAD:" + relative(root, path))),
        "requires committed dependency files",
      );
      return JSON.parse(data.toString());
    } finally {
      fs.closeSync(fd);
    }
  }
  const lockfile = relative(root, "package-lock.json");
  ensure(!committed("package.json").workspaces, "unsupported workspace");
  const packages = coordinates(committed("package-lock.json"));
  const token = run([
    "cloudflared",
    "access",
    "token",
    "--app",
    "https://" + host,
  ])
    .toString()
    .trim();
  ensure(token && !/[\r\n]/.test(token), "Access token unavailable");
  for (const pkg of packages) {
    const url = `https://${host}/v1/approved-package/${repo}?${new URLSearchParams(pkg)}`;
    const receipt = JSON.parse(
      (
        await request(url, { Cookie: "CF_Authorization=" + token }, 2 ** 20)
      ).toString(),
    );
    ensure(
      receipt.schema_version === 1 &&
        receipt.repo === repo &&
        typeof receipt.head === "string" &&
        /^[0-9a-f]{40}$/.test(receipt.head),
      "unexpected SCA receipt",
    );
    ensure(
      receipt.packages.some(
        (p) =>
          p.lockfile === lockfile &&
          p.package === pkg.name &&
          p.new.version === pkg.version &&
          p.new.integrity === pkg.integrity,
      ),
      "no approval for exact lockfile coordinate",
    );
  }
  const dir = fs.mkdtempSync(join(tmpdir(), "sca-")),
    cache = dir + "/cache",
    tarball = dir + "/package.tgz";
  try {
    const env = Object.fromEntries(
      Object.entries(process.env).filter(([k]) => !/^npm_config_/i.test(k)),
    );
    function npm(cwd: string, ...args: string[]) {
      const r = Bun.spawnSync(
        [
          npmCli,
          "--userconfig",
          "/dev/null",
          "--globalconfig",
          cache + "/empty.npmrc",
          "--offline",
          "--ignore-scripts",
          "--no-audit",
          "--no-fund",
          "--cache",
          cache,
          ...args,
        ],
        { cwd, env, stdout: "inherit", stderr: "inherit" },
      );
      ensure(r.success, "npm failed");
    }
    for (const { name, version, integrity } of packages) {
      const data = await request(
        "https://registry.npmjs.org" + archive(name, version),
        {},
        64 * 2 ** 20,
      );
      ensure(
        "sha512-" + createHash("sha512").update(data).digest("base64") ===
          integrity,
        "tarball digest mismatch",
      );
      fs.writeFileSync(tarball, data, { mode: 0o600, flag: "wx" });
      npm(dir, "cache", "add", tarball);
      fs.unlinkSync(tarball);
    }
    npm(process.cwd(), "ci");
  } finally {
    fs.rmSync(dir, { recursive: true });
  }
}
if (import.meta.main)
  try {
    await install();
  } catch (e) {
    console.error(e.message);
    process.exitCode = 1;
  }
