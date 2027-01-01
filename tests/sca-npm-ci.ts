import * as fs from "node:fs";
import assert from "node:assert/strict";
import { tmpdir } from "node:os";
import { createHash } from "node:crypto";
import { install, packageName, coordinates } from "../scripts/sca-npm-ci.ts";
assert.equal(
  packageName("node_modules/@org/parent/node_modules/@other/child"),
  "@other/child",
);
for (const path of [
  "file/test",
  "node_modules/foo/node_modules/../bar",
  "node_modules/foo//node_modules/bar",
  "node_modules/foo/node_modules/",
  "node_modules/foo/child",
  "node_modules/@scope/../name",
])
  assert.throws(() => packageName(path));
const temp = fs.mkdtempSync(tmpdir() + "/replay-"),
  prev = process.cwd();
try {
  process.chdir(temp);
  process.env.HOME = temp;
  const pkg = { name: "example", version: "1.0.0" };
  fs.mkdirSync("package");
  fs.writeFileSync("package/package.json", JSON.stringify(pkg));
  const tar = Bun.spawnSync(["tar", "-czf", "-", "package/package.json"]);
  assert(tar.success);
  const integrity =
    "sha512-" + createHash("sha512").update(tar.stdout).digest("base64");
  const entry = {
    ...pkg,
    integrity,
    resolved: "https://registry.npmjs.org/example/-/example-1.0.0.tgz",
  };
  const root = {
    name: "fixture",
    version: "1.0.0",
    dependencies: { example: "1.0.0" },
  };
  const lock = {
    ...root,
    lockfileVersion: 3,
    packages: { "": root, "node_modules/example": entry },
  };
  for (const change of [
    { inBundle: true },
    { link: true },
    { name: "alias" },
    { resolved: "https://example.org" },
    { integrity: "sha1-abc" },
  ])
    assert.throws(() =>
      coordinates({
        ...lock,
        packages: { "node_modules/example": { ...entry, ...change } },
      }),
    );
  fs.writeFileSync("package.json", JSON.stringify(root));
  fs.writeFileSync("package-lock.json", JSON.stringify(lock));
  const receipt = {
    schema_version: 1,
    repo: "org/repo",
    head: "1".repeat(40),
    packages: [
      { lockfile: "package-lock.json", package: "example", new: entry },
    ],
  };
  function run(cmd: string[]) {
    if (cmd[0] === "cloudflared") return Buffer.from("fixture");
    if (cmd.includes("origin"))
      return Buffer.from("https://github.com/org/repo.git");
    if (cmd.includes("--show-toplevel")) return Buffer.from(process.cwd());
    return fs.readFileSync(cmd[2].slice(5));
  }
  let artifact = tar.stdout,
    calls = 0;
  const replay = () =>
    install(
      async (url, headers) => {
        calls++;
        if (url.startsWith("https://sca.gh-intel.com/")) {
          assert.equal(headers.Cookie, "CF_Authorization=fixture");
          return Buffer.from(JSON.stringify(receipt));
        }
        assert.equal(url, entry.resolved);
        assert.deepEqual(headers, {});
        return artifact;
      },
      "npm",
      run,
    );
  await replay();
  assert.deepEqual(
    JSON.parse(fs.readFileSync("node_modules/example/package.json", "utf8")),
    pkg,
  );
  artifact = Buffer.from("tampered");
  await assert.rejects(replay(), /digest mismatch/);
  receipt.packages = [];
  calls = 0;
  await assert.rejects(replay(), /no approval/);
  assert.equal(calls, 1);
} finally {
  process.chdir(prev);
  fs.rmSync(temp, { recursive: true });
}
