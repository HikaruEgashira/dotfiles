import * as v from "../scripts/provenance-verify.ts";
import * as a from "../scripts/provenance-attest.ts";
import * as fs from "node:fs";
import assert from "node:assert/strict";
import { tmpdir } from "node:os";
const tmp = fs.mkdtempSync(tmpdir() + "/verify-"),
  root = tmp + "/repo",
  dir = root + "/" + v.dir,
  path = dir + "/attestation.json";
const git = (...args: string[]) => v.git(root, ...args);
function commit() {
  git("add", "-A");
  git(
    "-c",
    "user.name=t",
    "-c",
    "user.email=t@t",
    "-c",
    "commit.gpgsign=false",
    "commit",
    "--allow-empty",
    "-qm",
    "fixture",
  );
}
function cli(script: string, ...args: string[]) {
  return Bun.spawnSync([
    process.execPath,
    "--no-install",
    import.meta.dir + "/../scripts/provenance-" + script + ".ts",
    "--root",
    root,
    ...args,
  ]);
}
try {
  fs.mkdirSync(dir, { recursive: true });
  for (const name of ["signer", "push"])
    assert(
      Bun.spawnSync([
        "ssh-keygen",
        "-q",
        "-t",
        "ed25519",
        "-N",
        "",
        "-f",
        tmp + "/" + name,
      ]).success,
    );
  git("init", "-q");
  fs.writeFileSync(
    dir + "/allowed_signers",
    'release namespaces="' +
      v.namespace +
      '" ' +
      fs.readFileSync(tmp + "/signer.pub", "utf8"),
  );
  for (const file of [...a.inputs, "src.txt"]) {
    fs.mkdirSync(root + "/" + file.split("/").slice(0, -1).join("/"), {
      recursive: true,
    });
    fs.writeFileSync(root + "/" + file, file);
  }
  commit();
  const owner = (key: string) =>
    cli("attest", "--key", tmp + "/" + key, "--signers-ref", "HEAD");
  assert.equal(owner("push").exitCode, 1);
  const good = owner("signer");
  assert.equal(good.exitCode, 0, good.stderr.toString());
  assert.equal(git("ls-files", path).length, 0);
  v.verify(root, path, "HEAD");
  const check = () => v.verify(root, path);
  function attest(key = "signer", ns = v.namespace, bad = false) {
    const statement = a.statement(root, "HEAD");
    if (bad)
      statement.predicate.buildDefinition.resolvedDependencies[0].digest.sha256 =
        "0".repeat(64);
    fs.writeFileSync(
      path,
      JSON.stringify(
        a.sign(Buffer.from(JSON.stringify(statement)), tmp + "/" + key, ns),
      ),
    );
    commit();
  }
  attest("push");
  assert.throws(check, /allowed_signers/);
  assert.equal(cli("verify").exitCode, 1);
  attest("signer", "git");
  assert.throws(check, /allowed_signers/);
  attest("signer", v.namespace, true);
  assert.throws(check, /check input digest/);
  attest();
  check();
  const rev = git("rev-parse", "HEAD").toString().trim();
  const digest = v.fileDigest(root, "flake.nix");
  fs.writeFileSync(root + "/flake.nix", "tampered");
  assert.equal(v.fileDigest(root, "flake.nix"), digest);
  assert.throws(() => v.fileDigest(root, "untracked"), /not a file/);
  assert.throws(check, /uncommitted/);
  git("add", "-A");
  assert.throws(check, /uncommitted/);
  commit();
  assert.throws(check, /tree digest/);
  v.verify(root, path, undefined, rev);
  const body = fs
    .readFileSync(import.meta.dir + "/../flake.nix", "utf8")
    .split('writeShellScriptBin "switch"')[1]
    .split("telemetryAuditAppFor")[0];
  assert(
    body.includes('flake="git+file://$root?rev=$rev"') &&
      body.includes('--rev "$rev"') &&
      !body.includes('"$root#'),
  );
  assert.equal(body.split('"$flake#').length - 1, 5);
} finally {
  fs.rmSync(tmp, { recursive: true });
}
