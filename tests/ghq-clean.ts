import * as fs from "node:fs";
import { tmpdir } from "node:os";
import assert from "node:assert/strict";
import * as g from "../scripts/ghq-clean.ts";
import { targets } from "../scripts/gh_extensions.ts";
const base = fs.realpathSync(fs.mkdtempSync(tmpdir() + "/ghq-"));
const root = base + "/github.com",
  repo = root + "/example/sample",
  cache = base + "/cache/metadata.json",
  mirror = base + "/mirror";
const slug = "example/sample",
  origin = "https://github.com/" + slug + ".git",
  hub = "http://127.0.0.1:9300/";
const opts = g.options(["--ghq-root", root, "--cache", cache]);
assert(!opts.apply && !opts.allow);
const applyOpts = g.options(["--apply", "--allow-unpushed"]);
assert(applyOpts.apply && applyOpts.allow);
for (const args of [
  ["--apply", "--dry-run"],
  ["--days", "0"],
  ["--cache-ttl-hours", "-1"],
])
  assert.throws(() => g.options(args));
Object.assign(process.env, {
  GIT_CONFIG_GLOBAL: "/dev/null",
  GIT_CONFIG_NOSYSTEM: "1",
  XDG_DATA_HOME: base + "/data",
  GIT_AUTHOR_DATE: "946684800 +0000",
  GIT_COMMITTER_DATE: "946684800 +0000",
});
function git(...args: string[]) {
  const r = Bun.spawnSync(["git", "-C", repo, ...args], {
    env: { ...process.env },
  });
  assert(r.success, r.stderr.toString());
  return r.stdout.toString().trim();
}
const config = (...args: string[]) => git("config", ...args);
const setOrigin = (url: string) => git("remote", "set-url", "origin", url);
const time = Math.floor(Date.now() / 1000);
const fresh = {
  state: "fresh" as const,
  archived: true,
  pushedAt: 946684800,
  fetchedAt: time,
};
const row = (allow = false) =>
  g.inspectRow(g.snapshot(repo), fresh, 14, time, new Set(), allow);
const remote = (meta = fresh) => new Map([[slug, meta]]);
const node = (nameWithOwner = slug) => ({
  nameWithOwner,
  isArchived: true,
  pushedAt: "2000-01-01T00:00:00Z",
});
const response = (data: object, errors?: object[]) => ({
  payload: { data, errors },
  success: !errors,
});
try {
  fs.mkdirSync(repo, { recursive: true });
  git("init", "--quiet", "-b", "main");
  config("user.name", "Fixture");
  config("user.email", "fixture@example.invalid");
  config("commit.gpgsign", "false");
  fs.writeFileSync(repo + "/tracked", "test");
  git("add", "tracked");
  git("commit", "-qm", "fixture");
  git("init", "--bare", mirror);
  git("remote", "add", "origin", mirror);
  git("push", "-qu", "origin", "main");
  setOrigin(origin);
  const direct = g.snapshot(repo);
  assert.equal(direct.slug, slug);
  assert.equal(direct.commits, 0);
  assert.deepEqual(direct.branches, []);
  assert.equal(row().state, "candidate");
  for (const bad of [
    "https://github.example/Example/Repo.git",
    "https://github.com:bad/Example/Repo.git",
    "http://[invalid/Example/Repo.git",
    origin + "/tree/main",
  ])
    assert.equal(g.parseSlug(bad), null);
  const rewrite = "url." + hub + ".insteadOf";
  for (const prefix of [
    "https://github.com/",
    "git@github.com:",
    "ssh://git@github.com/",
  ]) {
    config("--add", rewrite, prefix);
    for (const suffix of ["", ".git"]) {
      const path = slug + suffix;
      assert.equal(g.parseSlug(prefix + path), slug);
      setOrigin(prefix + path);
      assert.equal(git("remote", "get-url", "origin"), hub + path);
      assert.deepEqual(g.snapshot(repo), direct);
    }
  }
  fs.writeFileSync(repo + "/dirty", "untracked");
  assert.equal(row().reason, "dirty");
  fs.unlinkSync(repo + "/dirty");
  config("--add", "remote.origin.url", origin);
  assert.equal(row().state, "unknown");
  config("--unset-all", "remote.origin.url");
  config("--unset-all", rewrite);
  for (const [configured, effective] of [
    [hub + slug, hub + slug],
    ["https://example.org/" + slug, hub + slug],
    [origin, "https://example.org/" + slug],
    [origin, "http://localhost:9300/" + slug],
    [origin, "http://127.0.0.1:9301/" + slug],
    [origin, hub + "other/sample.git"],
    [origin, hub + "example/other.git"],
    [origin, hub + slug + ".git?remote=other"],
    ["https://github.com/example/..", hub + "example/.."],
  ]) {
    config("remote.origin.url", configured);
    const key = "url." + effective + ".insteadOf";
    config(key, configured);
    assert.equal(row().state, "unknown", effective);
    config("--unset", key);
  }
  setOrigin(origin);
  const linked = root + "/example/linked";
  git("worktree", "add", "--detach", linked);
  fs.mkdirSync(root + "/example/cache");
  assert.deepEqual(g.discover(root), { paths: [repo], linked: 1, other: 1 });
  assert.equal(row().reason, "linked_worktrees=1");
  git("worktree", "remove", linked);
  fs.renameSync(repo + "/.git", repo + "/.saved");
  fs.symlinkSync(repo + "/.saved", repo + "/.git");
  assert.match(row().reason, /symlinked/);
  assert.throws(() => g.discover(root), /symlinked .git marker/);
  fs.unlinkSync(repo + "/.git");
  fs.renameSync(repo + "/.saved", repo + "/.git");
  const ext = process.env.XDG_DATA_HOME + "/gh/extensions";
  assert.equal(targets().size, 0);
  fs.mkdirSync(ext, { recursive: true });
  fs.symlinkSync(repo, ext + "/gh-sample");
  assert.deepEqual(targets(), new Set([repo]));
  assert.equal(g.inspect(opts, remote()).rows[0].reason, "gh extension target");
  assert.equal(g.inspectRow(direct, fresh, 14, time, null).state, "unknown");
  fs.unlinkSync(ext + "/gh-sample");
  assert.equal(
    g.inspectRow(
      direct,
      { ...fresh, archived: false, pushedAt: time - 10 },
      14,
      time,
    ).state,
    "retained",
  );
  assert.equal(
    g.inspectRow(direct, { ...fresh, pushedAt: time - 10 }, 14, time).state,
    "candidate",
  );
  git("branch", "wip");
  assert.equal(row().reason, "upstreamless_branches=1");
  assert.equal(row(true).state, "candidate");
  git("branch", "-d", "wip");
  git("switch", "-qc", "feature");
  git("commit", "--allow-empty", "-qm", "feature");
  setOrigin(mirror);
  git("push", "-qu", "origin", "feature");
  setOrigin(origin);
  config("fetch.prune", "false");
  git("--git-dir=" + mirror, "update-ref", "-d", "refs/heads/feature");
  const tracked = row();
  assert.equal(tracked.state, "candidate");
  assert.equal(
    g.prune(tracked, opts, () => {
      throw Error("offline");
    }).state,
    "unknown",
  );
  const pruned = g.prune(tracked, opts, (args) =>
    git("-c", "url." + mirror + ".insteadOf=" + origin, ...args.slice(3)),
  );
  assert.equal(pruned.reason, "local_only_commits=1");
  assert(!git("for-each-ref", "refs/remotes").includes("origin/feature"));
  assert(git("for-each-ref", "refs/remotes").includes("origin/main"));
  assert.equal(row(true).state, "candidate");
  git("switch", "main");
  git("branch", "-D", "feature");
  const clear = () => fs.rmSync(cache, { force: true });
  fs.mkdirSync(base + "/cache", { mode: 0o755 });
  fs.chmodSync(base + "/cache", 0o755);
  let calls = 0;
  const fetcher = () => {
    calls++;
    return response({ r0: node() });
  };
  const get = (at: number, query = fetcher) =>
    g
      .metadata([slug, slug.toUpperCase()], cache, 3600, at, false, query)
      .get(slug)!;
  assert.equal(get(time).state, "fresh");
  assert.equal(get(time + 10).state, "fresh");
  assert.equal(calls, 1);
  assert.equal(fs.statSync(cache).mode & 0o777, 0o600);
  assert.equal(fs.statSync(base + "/cache").mode & 0o777, 0o755);
  const dry = Bun.spawnSync(
    [
      process.execPath,
      "--no-install",
      import.meta.dir + "/../scripts/ghq-clean.ts",
      "--ghq-root",
      root,
      "--cache",
      cache,
    ],
    { env: { ...process.env } },
  );
  assert(
    dry.success && dry.stdout.includes("candidates=1") && fs.existsSync(repo),
    dry.stdout.toString(),
  );
  const offline = () => {
    calls++;
    throw Error("offline");
  };
  const stale = get(time + 4000, offline);
  assert.equal(stale.state, "stale");
  assert.equal(g.inspectRow(direct, stale, 14, time).state, "unknown");
  assert.equal(get(time + 4001).state, "stale");
  assert.equal(calls, 2);
  for (const query of [
    offline,
    () => {
      calls++;
      return response({ r0: null });
    },
  ]) {
    clear();
    calls = 0;
    assert.equal(get(time, query).state, "unknown");
    assert.equal(get(time + 1).state, "unknown");
    assert.equal(calls, 1);
  }
  clear();
  const names = [slug, "example/other"];
  const result = g.metadata(names, cache, 3600, time, false, () =>
    response({ r0: { ...node(), pushedAt: null }, r1: node(names[1]) }),
  );
  assert.equal(result.get(slug)?.pushedAt, null);
  assert.equal(
    g.inspectRow(direct, result.get(slug), 14, time).state,
    "candidate",
  );
  assert.deepEqual(
    result,
    g.metadata(names, cache, 3600, time + 1, false, offline),
  );
  const many = Array.from({ length: 26 }, (_, i) => "owner/repo-" + i);
  const sizes: number[] = [];
  const partial = g.metadata(many, cache, 3600, time, false, (batch) => {
    sizes.push(batch.length);
    return response(
      Object.fromEntries(
        batch.map((s, i) => ["r" + i, i === 7 ? null : node(s)]),
      ),
      batch.length === 25 ? [{ type: "NOT_FOUND", path: ["r7"] }] : undefined,
    );
  });
  assert.deepEqual(sizes, [25, 1]);
  assert.equal(partial.size, 26);
  for (const map of [
    partial,
    g.metadata(many, cache, 3600, time + 1, false, offline),
  ]) {
    assert.equal(map.get(many[7])?.state, "unknown");
    assert.equal(
      [...map.values()].filter((m) => m.state === "fresh").length,
      25,
    );
    assert(map.get(many[0])?.archived);
  }
  const missing = { type: "NOT_FOUND", path: ["r0"] };
  for (const bad of [
    response({ r0: null, r1: node("evil/other") }, [missing]),
    ...[
      [{ type: "FORBIDDEN", path: ["r0"] }],
      [{ type: "NOT_FOUND" }],
      [{ ...missing, path: ["r9"] }],
      [missing, { message: "bad credentials" }],
      [],
    ].map((errors) => response({ r0: null, r1: node(names[1]) }, errors)),
    { payload: { message: "Bad credentials" }, success: false },
  ]) {
    clear();
    assert(
      [
        ...g.metadata(names, cache, 3600, time, false, () => bad).values(),
      ].every((m) => m.state === "unknown"),
    );
  }
  const yes = (expected: string) => {
    assert.equal(expected, "REMOVE 1");
    return true;
  };
  const candidate = row();
  assert.equal(
    g.apply([candidate], opts, () => false),
    0,
  );
  for (const refresh of [
    () => remote({ ...fresh, pushedAt: time }),
    () => g.metadata([slug], cache, 3600, time, true, offline),
    () =>
      g.metadata([slug], cache, 3600, time, true, () =>
        response({ r0: null }, [missing]),
      ),
  ]) {
    assert.equal(g.apply([candidate], opts, yes, refresh), 2);
    assert(fs.existsSync(repo));
  }
  assert.equal(
    g.apply(
      [candidate],
      opts,
      yes,
      () => remote(),
      (o, m) => {
        const inventory = g.inspect(o, m);
        config(
          "url." + hub + "other/.insteadOf",
          "https://github.com/example/",
        );
        return inventory;
      },
    ),
    1,
  );
  assert(fs.existsSync(repo));
  config("--unset", "url." + hub + "other/.insteadOf");
  git("update-ref", "-d", "refs/remotes/origin/main");
  git("branch", "--unset-upstream");
  const old = row(true);
  const allow = { ...opts, allow: true };
  assert.equal(
    g.apply(
      [old],
      allow,
      yes,
      () => remote(),
      (o, m) => {
        git("commit", "--amend", "-qm", "same timestamp amendment");
        const current = g.snapshot(repo);
        for (const k of ["latest", "commits", "branches"])
          assert.deepEqual(current[k], old.local[k]);
        for (const k of ["head", "refs"])
          assert.notDeepEqual(current[k], old.local[k]);
        return g.inspect(o, m);
      },
    ),
    2,
  );
  assert(fs.existsSync(repo));
  assert.equal(
    g.apply([row(true)], allow, yes, () => remote()),
    0,
  );
  assert(!fs.existsSync(repo));
} finally {
  fs.rmSync(base, { recursive: true });
}
