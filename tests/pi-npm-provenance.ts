import assert from "node:assert/strict";
const read = (file: string) =>
  Bun.file(
    import.meta.dir + "/../modules/programs/harness/pi-npm/" + file + ".json",
  ).json();
const { packages } = await read("package-lock"),
  ledger = await read("provenance");
assert.deepEqual(
  packages[""].dependencies ?? {},
  (await read("package")).dependencies,
);
const installed = new Set(
  Object.keys(packages)
    .filter((k) => k.startsWith("node_modules/"))
    .map((k) => k.split("node_modules/").at(-1)),
);
assert.deepEqual(installed, new Set(Object.keys(ledger)));
for (const [name, value] of Object.entries(ledger))
  assert(
    typeof value === "string" &&
      (value === "ci: npm audit signatures" || /^accepted: \S.*$/.test(value)),
    name,
  );
