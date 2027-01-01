import * as v from "./provenance-verify.ts";
import * as fs from "node:fs";
import { dirname } from "node:path";
export const inputs = [
  "flake.nix",
  "flake.lock",
  "scripts/provenance-verify.ts",
];
export function statement(root: string, rev: string) {
  const commit = v
    .git(root, "rev-parse", "--verify", rev + "^{commit}")
    .toString()
    .trim();
  return {
    _type: v.statementType,
    predicateType: v.predicateType,
    subject: [{ name: "tree", digest: { sha256: v.treeDigest(root, commit) } }],
    predicate: {
      buildDefinition: {
        buildType: "https://github.com/HikaruEgashira/dotfiles/switch@v1",
        externalParameters: { rev: commit },
        resolvedDependencies: inputs.map((name) => ({
          name,
          digest: { sha256: v.fileDigest(root, name, commit) },
        })),
      },
      runDetails: { builder: { id: "owner-attest" } },
    },
  };
}
export function sign(payload: Buffer, key: string, namespace = v.namespace) {
  const result = Bun.spawnSync(
    ["ssh-keygen", "-Y", "sign", "-f", key, "-n", namespace],
    { stdin: v.pae(payload) },
  );
  if (!result.success) throw Error(result.stderr.toString());
  return {
    payloadType: v.payloadType,
    payload: payload.toString("base64"),
    signatures: [{ sig: result.stdout.toString("base64") }],
  };
}
if (import.meta.main) {
  const { root, path, rev, ref, key } = v.cli(true);
  try {
    v.requireClean(root);
    const envelope = sign(
      Buffer.from(JSON.stringify(statement(root, rev))),
      key!,
    );
    fs.mkdirSync(dirname(path), { recursive: true });
    const tmp = fs.mkdtempSync(path + ".");
    try {
      fs.writeFileSync(
        tmp + "/pending",
        JSON.stringify(envelope, null, 2) + "\n",
        { flag: "wx", mode: 0o600 },
      );
      v.verify(root, tmp + "/pending", ref ?? "origin/main", rev);
      fs.renameSync(tmp + "/pending", path);
    } finally {
      fs.rmSync(tmp, { recursive: true });
    }
    console.log("provenance-attest:", path, "verified for", rev);
  } catch (e) {
    console.error("provenance-attest:", e.message);
    process.exitCode = 1;
  }
}
