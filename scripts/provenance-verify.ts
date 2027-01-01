import * as fs from "node:fs";
import { join, resolve } from "node:path";
import { tmpdir } from "node:os";
import { parseArgs } from "node:util";
import { createHash } from "node:crypto";
export const payloadType = "application/vnd.in-toto+json",
  statementType = "https://in-toto.io/Statement/v1",
  predicateType = "https://slsa.dev/provenance/v1",
  namespace = "hikaevi-provenance",
  dir = ".github/provenance";
export function pae(payload: Buffer) {
  return Buffer.concat([
    Buffer.from(
      `DSSEv1 ${Buffer.byteLength(payloadType)} ${payloadType} ${payload.length} `,
    ),
    payload,
  ]);
}
function decode(s: string) {
  if (
    typeof s !== "string" ||
    !s ||
    Buffer.from(s, "base64").toString("base64") !== s
  )
    throw Error("invalid base64");
  return Buffer.from(s, "base64");
}
export function git(root: string, ...args: string[]) {
  const r = Bun.spawnSync(["git", "-C", root, ...args]);
  if (!r.success)
    throw Error("git " + args.join(" ") + ": " + r.stderr.toString().trim());
  return r.stdout;
}
const digest = (b: Buffer) => createHash("sha256").update(b).digest("hex");
export function treeDigest(root: string, rev = "HEAD") {
  const entries = git(root, "ls-tree", "-r", "-z", rev)
    .toString("latin1")
    .split("\0");
  return digest(
    Buffer.from(
      entries
        .filter((e) => e && !e.slice(e.indexOf("\t") + 1).startsWith(dir + "/"))
        .join("\0"),
      "latin1",
    ),
  );
}
export function fileDigest(root: string, name: string, rev = "HEAD") {
  if (name && typeof name === "string") {
    const result = Bun.spawnSync([
      "git",
      "-C",
      root,
      "cat-file",
      "blob",
      rev + ":" + name,
    ]);
    if (result.success) return digest(result.stdout);
  }
  throw Error("check input " + name + " is not a file inside the repository");
}
export function requireClean(root: string) {
  if (git(root, "status", "--porcelain", "--untracked-files=no").length)
    throw Error("worktree has uncommitted changes to tracked files");
}
function verifySignature(envelope, allowed: Buffer) {
  if (!Array.isArray(envelope.signatures) || !envelope.signatures.length)
    throw Error("envelope has no signatures");
  const payload = decode(envelope.payload);
  const tmp = fs.mkdtempSync(join(tmpdir(), "provenance-"));
  try {
    const signers = join(tmp, "allowed_signers"),
      sig = join(tmp, "sig");
    fs.writeFileSync(signers, allowed, { mode: 0o600 });
    const principals = allowed
      .toString()
      .split("\n")
      .map((s) => s.trim())
      .filter((s) => s && !s.startsWith("#"))
      .flatMap((s) => s.split(/\s+/)[0].split(","));
    for (const entry of envelope.signatures) {
      fs.writeFileSync(sig, decode(entry.sig), { mode: 0o600 });
      for (const principal of principals) {
        if (
          Bun.spawnSync(
            [
              "ssh-keygen",
              "-Y",
              "verify",
              "-f",
              signers,
              "-I",
              principal,
              "-n",
              namespace,
              "-s",
              sig,
            ],
            { stdin: pae(payload) },
          ).success
        )
          return payload;
      }
    }
    throw Error("no signature verifies against allowed_signers");
  } finally {
    fs.rmSync(tmp, { recursive: true });
  }
}
export function verify(root: string, path: string, ref?: string, rev = "HEAD") {
  requireClean(root);
  const envelope = JSON.parse(fs.readFileSync(path, "utf8"));
  if (envelope.payloadType !== payloadType)
    throw Error("payloadType must be " + payloadType);
  const name = dir + "/allowed_signers";
  const statement = JSON.parse(
    verifySignature(
      envelope,
      ref
        ? git(root, "show", ref + ":" + name)
        : fs.readFileSync(join(root, name)),
    ).toString(),
  );
  if (
    statement._type !== statementType ||
    statement.predicateType !== predicateType
  )
    throw Error("statement is not in-toto v1 with SLSA provenance v1");
  const trees = statement.subject.filter((s) => s.name === "tree");
  if (trees.length !== 1 || trees[0].digest?.sha256 !== treeDigest(root, rev))
    throw Error("tree digest mismatch");
  const deps = statement.predicate?.buildDefinition?.resolvedDependencies;
  if (!Array.isArray(deps) || !deps.length)
    throw Error("no check inputs recorded");
  for (const dep of deps)
    if (dep.digest?.sha256 !== fileDigest(root, dep.name, rev))
      throw Error("check input digest mismatch: " + dep.name);
}
export function cli(attest = false) {
  try {
    const { values } = parseArgs({
      options: {
        root: { type: "string", default: "." },
        rev: { type: "string", default: "HEAD" },
        "signers-ref": { type: "string" },
        [attest ? "key" : "attestation"]: { type: "string" },
      },
    });
    if (attest && !values.key) throw Error("--key required");
    return {
      root: resolve(values.root),
      rev: values.rev,
      ref: values["signers-ref"],
      key: values.key,
      path: values.attestation ?? resolve(values.root, dir, "attestation.json"),
    };
  } catch (e) {
    if (process.argv.some((s) => s === "-h" || s === "--help")) {
      console.log(
        "usage:",
        attest
          ? "provenance-attest.ts --key PATH"
          : "provenance-verify.ts [--attestation PATH]",
        "[--root PATH] [--rev REV] [--signers-ref REF]",
      );
      process.exit(0);
    }
    console.error(e.message);
    process.exit(2);
  }
}
if (import.meta.main) {
  const { root, path, ref, rev } = cli();
  try {
    verify(root, path, ref, rev);
    console.log("provenance: verified");
  } catch (e) {
    console.error("provenance: verification failed:", e.message);
    process.exitCode = 1;
  }
}
