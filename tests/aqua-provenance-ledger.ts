import assert from "node:assert/strict";
import {
  read,
  versions,
  checksumPackages,
  lookup,
} from "../scripts/aqua-upstream-checksum.ts";
const aqua = read("aqua.yaml"),
  ledger = read("provenance-ledger.tsv");
const script = await Bun.file(
  import.meta.dir + "/../scripts/aqua-provenance.sh",
).text();
function check(text: string) {
  const packages = versions(aqua);
  const verified = new Set(
    [...script.matchAll(/\bversion_of (\S+)\)/g)].map((m) => m[1]),
  );
  const rows = new Set<string>();
  const [header, ...lines] = text.replace(/\n$/, "").split("\n");
  assert.equal(header, "package\tprovenance");
  for (const line of lines) {
    const cols = line.split("\t");
    assert.equal(cols.length, 2, line);
    assert.match(cols[1], /^accepted: \S.*/);
    assert(!rows.has(cols[0]), "duplicate " + cols[0]);
    rows.add(cols[0]);
  }
  for (const p of checksumPackages(read("registry.yaml"))) {
    const name = p.repo_owner + "/" + p.repo_name;
    if (!rows.has(name)) verified.add(name);
  }
  for (const name of packages.keys())
    assert.notEqual(verified.has(name), rows.has(name), name);
  for (const name of [...rows, ...verified])
    assert(packages.has(name), "stale " + name);
}
function gypxy(text: string) {
  const matches = [
    ...text.matchAll(/^  - name: gh-intel\/gh-intel@gypxy\/(v[0-9.]+)$/gm),
  ];
  assert.equal(matches.length, 1);
  const v = matches[0][1],
    envs = Bun.YAML.parse(text).checksum.supported_envs;
  const entries = JSON.parse(read("aqua-checksums.json")).checksums;
  for (const target of [
    "darwin_amd64",
    "darwin_arm64",
    "linux_amd64",
    "linux_arm64",
  ]) {
    assert(
      envs.includes(target.split("_")[0]) ||
        envs.includes(target.replace("_", "/")),
      target,
    );
    const id = `github_release/github.com/gh-intel/gh-intel/gypxy/${v}/gypxy_${v}_${target}.tar.gz`;
    const pins = entries.filter((e) => e.id === id);
    assert.equal(pins.length, 1, id);
    assert.equal(pins[0].algorithm, "sha256");
    assert.match(pins[0].checksum, /^[a-f0-9]{64}$/i);
  }
}
check(ledger);
gypxy(aqua);
assert.throws(() => check("package\tprovenance\n"));
assert.throws(() => check(ledger + "gone/pkg\taccepted: x\n"));
assert.throws(() => gypxy(aqua.replace("    - linux/arm64\n", "")));
assert.equal(
  lookup("A".repeat(64) + "  *./file", "file", false),
  "a".repeat(64),
);
assert.equal(lookup("a".repeat(64) + "  other", "file", false), undefined);
console.log("ok: aqua provenance ledger");
