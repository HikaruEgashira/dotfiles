import assert from "node:assert/strict";
const read = (file: string) => Bun.file(import.meta.dir + "/../" + file).text();
const text = await read("lib/package-registry.nix"),
  script = await read("scripts/fetchurl-provenance.sh");
function check(text: string) {
  const blocks = text
    .split(/\bmkDerivation\b/)
    .slice(1)
    .filter((b) => /\bfetchurl\s*\{/.test(b));
  assert.equal(blocks.length, [...text.matchAll(/\bfetchurl\s*\{/g)].length);
  for (const block of blocks) {
    const name = block.match(/pname = "([^"]+)"/)?.[1];
    const value = block.match(/passthru\.provenance = "([^"]*)";/)?.[1];
    assert(value, name + " provenance missing");
    if (value === "ci: scripts/fetchurl-provenance.sh")
      assert(script.includes('"' + name + '"'), name);
    else assert.match(value, /^accepted: \S.*$/, name);
  }
}
check(text);
assert.throws(() =>
  check(text.replace(/\n\s*passthru\.provenance = "[^"]*";/, "")),
);
console.log("ok: fetchurl provenance");
