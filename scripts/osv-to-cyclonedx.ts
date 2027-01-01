export function convert(...documents: any[][]) {
  const components = documents.flat().flatMap((entry) =>
    (entry.affected ?? []).flatMap((a) => {
      const { name, purl } = a.package ?? {};
      return (a.versions?.length ? a.versions : [""]).map((version) => ({
        type: "application",
        name: name || (purl ? purl.split("/").at(-1).split("@")[0] : entry.id),
        version,
        ...(purl ? { purl } : {}),
      }));
    }),
  );
  return { bomFormat: "CycloneDX", specVersion: "1.6", version: 1, components };
}
if (import.meta.main) {
  const args = process.argv.slice(2);
  if (!args.length || args.some((s) => s.startsWith("-"))) {
    console.error("usage: osv-to-cyclonedx.ts inputs ...");
    process.exit(args.some((s) => s === "-h" || s === "--help") ? 0 : 2);
  }
  console.log(
    JSON.stringify(
      convert(...(await Promise.all(args.map((s) => Bun.file(s).json())))),
      null,
      2,
    ),
  );
}
