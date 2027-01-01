import assert from "node:assert/strict";
import { convert } from "../scripts/osv-to-cyclonedx.ts";
const docs = await Promise.all(
  ["managed", "drift"].map((s) =>
    Bun.file(import.meta.dir + "/fixtures/osv/" + s + ".json").json(),
  ),
);
const bom = convert(...docs);
assert.equal(bom.bomFormat, "CycloneDX");
assert(bom.specVersion);
const affected = docs.flat().flatMap((e) => e.affected);
assert(affected.length);
assert.equal(bom.components.length, affected.length);
assert.deepEqual(
  bom.components,
  affected.flatMap((a) =>
    a.versions.map((version) => ({
      type: "application",
      name: a.package.purl.split("/").at(-1),
      version,
      purl: a.package.purl,
    })),
  ),
);
