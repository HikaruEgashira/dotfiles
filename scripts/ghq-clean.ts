import * as fs from "node:fs";
import { dirname, join } from "node:path";
import { homedir } from "node:os";
import { isDeepStrictEqual, parseArgs } from "node:util";
import { targets } from "./gh_extensions.ts";

const now = () => Math.floor(Date.now() / 1000);
const hub = "http://127.0.0.1:9300/";
const prefixes = [
  "https://github.com/",
  "git@github.com:",
  "ssh://git@github.com/",
];
function slug(path: string) {
  const name = path.replace(/\.git$/, "");
  const parts = name.split("/");
  return parts.length === 2 &&
    parts.every((p) => /^[\w.-]+$/.test(p) && p !== "." && p !== "..")
    ? name
    : null;
}
export function parseSlug(remote: string) {
  const match = remote
    .trim()
    .match(
      /^(?:https:\/\/(?:[^/@]+@)?github\.com(?::443)?\/+|git@github\.com:|ssh:\/\/git@github\.com\/)([^?#]+)(?:[?#].*)?$/i,
    );
  return match ? slug(match[1].replace(/\/+$/, "")) : null;
}
function command(cmd: string[], timeout = 30000) {
  const r = Bun.spawnSync(cmd, { timeout, env: { ...process.env } });
  if (!r.success) throw Error(cmd[0] + " failed (exit " + r.exitCode + ")");
  return r.stdout.toString();
}
function origin(git: (...args: string[]) => string) {
  const remote = git("remote", "get-url", "origin").replace(/\n$/, "");
  if (!remote.startsWith(hub)) return parseSlug(remote);
  const path = remote.slice(hub.length);
  const configured = git(
    "config",
    "--local",
    "--null",
    "--get-all",
    "remote.origin.url",
  );
  return prefixes.some((p) => configured === p + path + "\0")
    ? slug(path)
    : null;
}
const stat = (path: string) =>
  fs.lstatSync(path, { bigint: true, throwIfNoEntry: false });
export function snapshot(path: string) {
  try {
    const st = stat(path),
      marker = stat(join(path, ".git"));
    if (st?.isSymbolicLink() || marker?.isSymbolicLink())
      throw Error("symlinked clone or .git marker");
    if (!st?.isDirectory() || !marker?.isDirectory())
      throw Error("not a canonical clone root");
    path = fs.realpathSync(path);
    const git = (...args: string[]) => command(["git", "-C", path, ...args]);
    const slug = origin(git);
    if (!slug) throw Error("origin is not a supported github.com URL");
    const dirty = !!git("status", "--porcelain", "-z", "--untracked-files=all");
    const commits = git(
      "rev-list",
      "--all",
      "--not",
      "--remotes",
      "--count",
    ).trim();
    const latest = git("log", "-1", "--format=%ct", "--all").trim();
    const head = git("rev-parse", "--verify", "HEAD").trim();
    if (
      !/^\d+$/.test(commits) ||
      !/^\d+$/.test(latest) ||
      !/^[a-f0-9]{40,64}$/i.test(head)
    )
      throw Error("invalid commit inventory");
    const refs = git("for-each-ref", "--format=%(refname)%00%(objectname)")
      .trimEnd()
      .split("\n")
      .sort();
    if (!refs.every((r) => /^[^\0]+\0[a-f0-9]{40,64}$/i.test(r)))
      throw Error("invalid git ref inventory");
    const branches = git(
      "for-each-ref",
      "--format=%(refname:short)%00%(upstream:short)",
      "refs/heads",
    )
      .split("\n")
      .filter((s) => s.endsWith("\0"))
      .map((s) => s.slice(0, -1))
      .sort();
    const linked = git("worktree", "list", "--porcelain", "-z")
      .split("\0\0")
      .filter((s) => s.startsWith("worktree "))
      .map((s) => s.split("\0")[0].slice(9))
      .filter((p) => p !== path)
      .sort();
    return {
      path,
      slug,
      dirty,
      commits: Number(commits),
      latest: Number(latest),
      head,
      refs,
      branches,
      linked,
      device: st.dev,
      inode: st.ino,
    };
  } catch (e) {
    return { path, error: e.message, slug: null, branches: [], linked: [] };
  }
}
export function discover(root: string) {
  root = fs.realpathSync(root);
  let linked = 0,
    other = 0;
  const paths: string[] = [];
  function dirs(dir: string, kind: string) {
    return fs
      .readdirSync(dir)
      .sort()
      .map((name) => join(dir, name))
      .filter((path) => {
        const entry = fs.lstatSync(path);
        if (entry.isSymbolicLink())
          throw Error("symlinked " + kind + " entry: " + path);
        return entry.isDirectory();
      });
  }
  for (const owner of dirs(root, "owner"))
    for (const repo of dirs(owner, "repo")) {
      const marker = stat(join(repo, ".git"));
      if (marker?.isSymbolicLink())
        throw Error("symlinked .git marker: " + repo);
      if (marker?.isFile()) linked++;
      else if (
        marker?.isDirectory() &&
        dirname(dirname(fs.realpathSync(repo))) === root
      )
        paths.push(repo);
      else other++;
    }
  return { paths, linked, other };
}
type Entry = {
  found: boolean | "error";
  nameWithOwner?: string;
  archived?: boolean;
  pushedAt?: number | null;
  fetchedAt: number;
  retryAfter?: number;
};
type Meta = Partial<Entry> & {
  state: "fresh" | "unknown" | "stale";
  detail?: string;
};
type Cache = Record<string, Entry>;
function load(path: string): Cache {
  const cache: Cache = Object.create(null);
  const valid = (n: unknown) => Number.isSafeInteger(n) && Number(n) > 0;
  try {
    const data = JSON.parse(fs.readFileSync(path, "utf8"));
    if (data.version !== 1) return cache;
    for (const [name, item] of Object.entries(data.repos as Cache)) {
      if (!item || !valid(item.fetchedAt)) continue;
      if (item.found === true) {
        if (
          typeof item.archived !== "boolean" ||
          item.nameWithOwner?.toLowerCase() !== name.toLowerCase() ||
          (item.pushedAt !== null && !valid(item.pushedAt))
        )
          continue;
      } else if (
        item.found !== "error" ? item.found !== false : !valid(item.retryAfter)
      )
        continue;
      cache[name.toLowerCase()] = item;
    }
  } catch {}
  return cache;
}
function save(path: string, repos: Cache) {
  fs.mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  const tmp = path + "." + crypto.randomUUID();
  const fd = fs.openSync(tmp, "wx", 0o600);
  try {
    try {
      fs.writeFileSync(fd, JSON.stringify({ version: 1, repos }) + "\n");
      fs.fsyncSync(fd);
    } finally {
      fs.closeSync(fd);
    }
    fs.renameSync(tmp, path);
  } finally {
    fs.rmSync(tmp, { force: true });
  }
}
function query(slugs: string[]) {
  const fields = slugs.map((s, i) => {
    const [owner, name] = s.split("/");
    return `r${i}: repository(owner: "${owner}", name: "${name}") { nameWithOwner isArchived pushedAt }`;
  });
  const r = Bun.spawnSync(
    [
      "gh",
      "api",
      "graphql",
      "-f",
      "query=query {\n" + fields.join("\n") + "\n}",
    ],
    { timeout: 45000 },
  );
  return { payload: JSON.parse(r.stdout.toString()), success: r.success };
}
function batch(slugs: string[], fetcher: typeof query, time: number) {
  const { payload, success } = fetcher(slugs);
  const failed = new Set<string>();
  if (payload.errors != null && !Array.isArray(payload.errors))
    throw Error("invalid GraphQL errors");
  for (const error of payload.errors ?? []) {
    if (
      error?.type !== "NOT_FOUND" ||
      !Array.isArray(error.path) ||
      error.path.length !== 1 ||
      !slugs.some((_, i) => error.path[0] === "r" + i)
    )
      throw Error("GitHub GraphQL metadata query failed");
    failed.add(error.path[0]);
  }
  if (
    (!success && !failed.size) ||
    !payload.data ||
    typeof payload.data !== "object" ||
    Array.isArray(payload.data)
  )
    throw Error("GitHub GraphQL metadata query failed");
  return slugs.map((s, i): Entry => {
    const key = "r" + i,
      value = payload.data[key];
    if (failed.has(key) && value != null)
      throw Error("conflicting repository metadata");
    if (value == null)
      return { found: failed.has(key) ? "error" : false, fetchedAt: time };
    const { nameWithOwner, isArchived, pushedAt } = value;
    if (
      nameWithOwner?.toLowerCase() !== s.toLowerCase() ||
      typeof isArchived !== "boolean"
    )
      throw Error("GitHub repository identity changed or is ambiguous");
    if (
      pushedAt !== null &&
      (typeof pushedAt !== "string" ||
        !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$/.test(
          pushedAt,
        ) ||
        !Number.isFinite(Date.parse(pushedAt)))
    )
      throw Error("invalid pushedAt");
    return {
      found: true,
      nameWithOwner,
      archived: isArchived,
      pushedAt:
        pushedAt === null ? null : Math.floor(Date.parse(pushedAt) / 1000),
      fetchedAt: time,
    };
  });
}
export function metadata(
  slugs: string[],
  path: string,
  ttl: number,
  time = now(),
  force = false,
  fetcher = query,
) {
  const repos = load(path),
    result = new Map<string, Meta>(),
    needed: string[] = [];
  const classify = (item: Entry): Meta =>
    item.found === true
      ? { ...item, state: "fresh" }
      : {
          state: "unknown",
          detail:
            item.found === false
              ? "remote missing or inaccessible"
              : "metadata retry cooldown",
        };
  for (const [key, s] of new Map(slugs.map((s) => [s.toLowerCase(), s]))) {
    const item = repos[key];
    if (
      !force &&
      item &&
      time >= item.fetchedAt &&
      time - item.fetchedAt <= ttl
    )
      result.set(key, classify(item));
    else if (!force && item?.retryAfter && time < item.retryAfter)
      result.set(key, {
        state: item.found === true ? "stale" : "unknown",
        detail: "metadata retry cooldown",
      });
    else needed.push(s);
  }
  for (let start = 0; start < needed.length; start += 25) {
    const names = needed.slice(start, start + 25);
    let items: Entry[] = [],
      detail = "GitHub GraphQL NOT_FOUND";
    try {
      items = batch(names, fetcher, time);
    } catch (e) {
      detail = e.message;
    }
    names.forEach((name, i) => {
      const key = name.toLowerCase(),
        item = items[i];
      if (item && item.found !== "error") {
        repos[key] = item;
        result.set(key, classify(item));
      } else {
        const old = repos[key];
        repos[key] = {
          ...(old ?? { found: "error", fetchedAt: time }),
          retryAfter: time + Math.max(ttl, 3600),
        };
        result.set(key, { state: old ? "stale" : "unknown", detail });
      }
    });
  }
  if (needed.length)
    try {
      save(path, repos);
    } catch {
      for (const s of needed)
        result.set(s.toLowerCase(), {
          state: "unknown",
          detail: "cannot persist metadata cache",
        });
    }
  return result;
}
type Options = {
  root: string;
  days: number;
  ttl: number;
  cache: string;
  allow: boolean;
};
type Local = ReturnType<typeof snapshot>;
export function inspectRow(
  local: Local,
  meta: Meta | undefined,
  days: number,
  time: number,
  extensions: Set<string> | null = new Set(),
  allow = false,
) {
  const row = (state: string, reason: string) => ({
    local,
    meta,
    state,
    reason,
  });
  if (local.error || !local.slug)
    return row("unknown", local.error || "unsupported or missing origin");
  if (!extensions) return row("unknown", "gh extension inventory unavailable");
  if (extensions.has(local.path))
    return row("protected", "gh extension target");
  const reasons: string[] = [];
  if (local.dirty) reasons.push("dirty");
  if (local.linked.length)
    reasons.push("linked_worktrees=" + local.linked.length);
  if (!allow) {
    if (local.commits == null)
      return row("unknown", "local-only commit count unavailable");
    if (local.commits) reasons.push("local_only_commits=" + local.commits);
    if (local.branches.length)
      reasons.push("upstreamless_branches=" + local.branches.length);
  }
  if (reasons.length) return row("protected", reasons.join(","));
  if (meta?.state !== "fresh")
    return row("unknown", meta?.detail || "metadata unavailable");
  const age = Math.max(
    0,
    Math.floor((time - Math.max(local.latest!, meta.pushedAt ?? 0)) / 86400),
  );
  if (meta.archived) return row("candidate", "remote archived");
  return age >= days
    ? row("candidate", `no local commit or remote push for ${age}d`)
    : row("retained", `recent activity (${age}d)`);
}
type Row = ReturnType<typeof inspectRow>;
function extensions() {
  try {
    return targets();
  } catch {
    return null;
  }
}
export function inspect(options: Options, override?: Map<string, Meta>) {
  const { paths, linked, other } = discover(options.root);
  const local = paths.map(snapshot),
    ext = extensions();
  const remote =
    override ??
    metadata(
      local.flatMap((r) => (r.slug ? [r.slug] : [])),
      options.cache,
      options.ttl,
    );
  const rows = local.map((r) =>
    inspectRow(
      r,
      remote.get(r.slug?.toLowerCase() ?? ""),
      options.days,
      now(),
      ext,
      options.allow,
    ),
  );
  return { rows, linked, other };
}
function print({ rows, linked, other }: ReturnType<typeof inspect>) {
  for (const { local: l, state, reason } of rows)
    console.log(
      `${state}: ${l.slug || "origin-unknown"} path=${l.path} reason=${reason} local_only_commits=${l.commits ?? "unknown"} upstreamless_branches=${l.branches.join(",") || "-"}`,
    );
  const count = (s: string) => rows.filter((r) => r.state === s).length;
  console.log(
    `summary: clone_roots=${rows.length} linked_worktrees_excluded=${linked} non_git_dirs_excluded=${other} candidates=${count("candidate")} retained=${count("retained")} protected=${count("protected")} unknown=${count("unknown")}`,
  );
}
export function prune(row: Row, options: Options, fetcher = command) {
  if (row.state !== "candidate") return row;
  try {
    fetcher(
      ["git", "-C", row.local.path, "fetch", "--quiet", "--prune", "origin"],
      120000,
    );
    const current = snapshot(row.local.path);
    if (
      current.slug !== row.local.slug ||
      current.device !== row.local.device ||
      current.inode !== row.local.inode
    )
      throw Error("clone identity changed");
    return inspectRow(
      current,
      row.meta,
      options.days,
      now(),
      extensions(),
      options.allow,
    );
  } catch (e) {
    return {
      ...row,
      state: "unknown",
      reason: "cannot prune tracking refs: " + e.message,
    };
  }
}
function confirm(expected: string) {
  if (!process.stdin.isTTY)
    throw Error("apply refused: interactive confirmation required");
  return prompt("Type " + expected + " to continue:")?.trim() === expected;
}
export function apply(
  rows: Row[],
  options: Options,
  ask = confirm,
  refresh = metadata,
  recheck = inspect,
) {
  const initial = rows.filter((r) => r.state === "candidate");
  if (!initial.length) {
    console.log("apply: no fresh safe candidates");
    return 0;
  }
  console.log("apply candidates:");
  for (const { local, reason } of initial)
    console.log(
      `  ${local.slug} reason=${reason} local_only_commits=${local.commits} path=${local.path}`,
    );
  if (!ask("REMOVE " + initial.length)) {
    console.log("apply cancelled");
    return 0;
  }
  const slugs = initial.map((r) => r.local.slug!);
  const remote = refresh(slugs, options.cache, options.ttl, now(), true);
  if (slugs.some((s) => remote.get(s.toLowerCase())?.state !== "fresh")) {
    console.error(
      "apply aborted: forced remote metadata refresh was incomplete",
    );
    return 2;
  }
  const inventory = recheck(options, remote);
  const candidates = new Map(
    inventory.rows
      .filter((r) => r.state === "candidate")
      .map((r) => [r.local.path, r]),
  );
  if (candidates.size !== initial.length) {
    print(inventory);
    console.error("apply aborted: candidate set changed during confirmation");
    return 2;
  }
  for (const old of initial) {
    const r = candidates.get(old.local.path);
    if (
      !r ||
      !isDeepStrictEqual(r.local, old.local) ||
      r.reason !== old.reason ||
      r.meta?.archived !== old.meta?.archived ||
      r.meta?.pushedAt !== old.meta?.pushedAt
    ) {
      console.error(
        "apply aborted: candidate changed during confirmation (" +
          old.local.path +
          ")",
      );
      return 2;
    }
  }
  let result = 0;
  for (const { local, meta } of candidates.values()) {
    try {
      if (
        !meta?.fetchedAt ||
        now() - meta.fetchedAt > 300 ||
        now() < meta.fetchedAt
      )
        throw Error("remote metadata exceeded apply freshness window");
      const latest = snapshot(local.path);
      if (
        !isDeepStrictEqual(local, latest) ||
        inspectRow(
          latest,
          meta,
          options.days,
          now(),
          extensions(),
          options.allow,
        ).state !== "candidate"
      )
        throw Error("local state changed");
      const path = fs.realpathSync(local.path),
        root = fs.realpathSync(options.root);
      if (
        path !== local.path ||
        dirname(dirname(path)) !== root ||
        path === root
      )
        throw Error("clone path escaped ghq root");
      const st = stat(path);
      if (
        !st?.isDirectory() ||
        st.dev !== local.device ||
        st.ino !== local.inode ||
        !stat(join(path, ".git"))?.isDirectory()
      )
        throw Error("clone directory identity changed");
      fs.rmSync(path, { recursive: true });
      console.log(
        `removed ${local.slug} local_only_commits=${local.commits} upstreamless_branches=${local.branches.length}`,
      );
    } catch (e) {
      console.log(
        `partial ${local.slug}: clone retained or partially removed (${e.message})`,
      );
      result = 1;
    }
  }
  return result;
}
export function options(args: string[]) {
  const { values: v } = parseArgs({
    args,
    options: {
      "dry-run": { type: "boolean" },
      apply: { type: "boolean" },
      days: { type: "string", default: "14" },
      "cache-ttl-hours": { type: "string", default: "24" },
      "ghq-root": { type: "string", default: homedir() + "/ghq/github.com" },
      cache: {
        type: "string",
        default: homedir() + "/.cache/ghq-clean/metadata.json",
      },
      "allow-unpushed": { type: "boolean" },
    },
  });
  if (
    (v.apply && v["dry-run"]) ||
    ![v.days, v["cache-ttl-hours"]].every(
      (x) => /^\d+$/.test(x) && Number.isSafeInteger(+x) && +x > 0,
    )
  )
    throw Error("invalid mode or age");
  return {
    root: v["ghq-root"],
    cache: v.cache,
    days: Number(v.days),
    ttl: Number(v["cache-ttl-hours"]) * 3600,
    allow: !!v["allow-unpushed"],
    apply: !!v.apply,
  };
}
if (import.meta.main) {
  if (process.argv.includes("--help") || process.argv.includes("-h")) {
    console.log(
      "usage: ghq-clean.ts [--dry-run | --apply] [--days N] [--cache-ttl-hours N] [--ghq-root PATH] [--cache PATH] [--allow-unpushed]",
    );
    process.exit(0);
  }
  try {
    const opts = options(process.argv.slice(2)),
      inventory = inspect(opts);
    print(inventory);
    if (opts.apply)
      process.exitCode = apply(
        inventory.rows.map((row) => {
          const next = prune(row, opts);
          if (next.state !== "candidate" && row.state === "candidate")
            console.log(
              next.state + ":",
              row.local.slug,
              "path=" + row.local.path,
              "reason=" + next.reason,
            );
          return next;
        }),
        opts,
      );
  } catch (e) {
    console.error("ghq-clean:", e.message);
    process.exitCode = 2;
  }
}
