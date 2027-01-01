import { readFileSync } from "node:fs";
export const read = (name: string) =>
  readFileSync(import.meta.dir + "/../modules/programs/aqua/" + name, "utf8");
export function checksumPackages(text: string) {
  return Bun.YAML.parse(text).packages.filter(
    (p) => p.checksum?.type === "github_release" && p.checksum.asset,
  );
}
export function versions(text: string) {
  return new Map(
    [...text.matchAll(/^  - name: (.+)@(\S+)$/gm)].map((m) => [m[1], m[2]]),
  );
}
export function lookup(text: string, asset: string, single: boolean) {
  const rows = text
    .trim()
    .split(/\r?\n/)
    .filter((s) => s.trim())
    .map((s) => s.trim().split(/\s+/));
  return rows
    .find(
      (row) =>
        /^[a-f0-9]{64}$/i.test(row[0]) &&
        ((single && rows.length === 1) ||
          (row.length >= 2 &&
            row.at(-1)!.replace(/^\**(?:\.\/)?/, "") === asset)),
    )?.[0]
    .toLowerCase();
}
if (import.meta.main) {
  const pins = JSON.parse(read("aqua-checksums.json")).checksums;
  const skip = new Set(
    read("provenance-ledger.tsv")
      .split("\n")
      .slice(1)
      .map((s) => s.split("\t")[0]),
  );
  const releases = versions(read("aqua.yaml"));
  for (const p of checksumPackages(read("registry.yaml"))) {
    const name = p.repo_owner + "/" + p.repo_name,
      version = releases.get(name);
    if (!version) continue;
    if (skip.has(name)) {
      console.log("skip:", name, "(provenance-ledger.tsv)");
      continue;
    }
    const semver = version.startsWith(p.version_prefix ?? "")
      ? version.slice(p.version_prefix?.length ?? 0)
      : version;
    const prefix = `github_release/github.com/${name}/${version}/`;
    const targets = pins.filter((c) => c.id.startsWith(prefix));
    if (!targets.length) {
      console.error("FAIL:", name, version, "no pin in aqua-checksums.json");
      process.exitCode = 1;
    }
    const cache = new Map<string, string | null>();
    const template = p.checksum.asset;
    for (const pin of targets) {
      const asset = pin.id.slice(prefix.length);
      const values = {
        ".Version": version,
        "trimV .Version": version.replace(/^v/, ""),
        ".SemVer": semver,
        "trimV .SemVer": semver.replace(/^v/, ""),
        ".Asset": asset,
      };
      const sums = template.replace(/\{\{(.*?)\}\}/g, (_, expr) => {
        const key = expr.trim().replace(/\s+/g, " ");
        if (!Object.hasOwn(values, key))
          throw Error("unsupported template variable " + expr);
        return values[key];
      });
      if (!cache.has(sums)) {
        const res = await fetch(
          `https://github.com/${name}/releases/download/${version}/${sums}`,
          { signal: AbortSignal.timeout(60000) },
        );
        if (!res.ok && res.status !== 404)
          throw Error(name + " HTTP " + res.status);
        cache.set(sums, res.ok ? await res.text() : null);
      }
      const text = cache.get(sums);
      if (text == null) {
        console.log(
          "::warning::",
          name,
          version,
          sums,
          "not found upstream; record it in provenance-ledger.tsv",
        );
        break;
      }
      const upstream = lookup(
        text,
        asset,
        template.includes("{{") && template.includes(".Asset"),
      );
      if (!upstream)
        console.log(
          "::warning::",
          name,
          version,
          asset,
          "not listed in",
          sums,
          "; record it in provenance-ledger.tsv",
        );
      else if (upstream !== pin.checksum.toLowerCase()) {
        console.error(
          "FAIL:",
          name,
          asset,
          "pinned",
          pin.checksum,
          "!= upstream",
          upstream,
        );
        process.exitCode = 1;
      } else console.log("ok:", name, asset, "(" + sums + ")");
    }
  }
}
