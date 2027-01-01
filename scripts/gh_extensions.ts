import * as fs from "node:fs";
import { join, resolve } from "node:path";
import { homedir } from "node:os";
export function scan(
  directory = join(
    process.env.XDG_DATA_HOME || homedir() + "/.local/share",
    "gh/extensions",
  ),
) {
  let names: string[];
  try {
    names = fs.readdirSync(directory).sort();
  } catch (e) {
    if (e.code === "ENOENT") return [];
    throw e;
  }
  return names.map((name) => {
    const path = join(directory, name);
    const link = fs.lstatSync(path).isSymbolicLink()
      ? fs.readlinkSync(path)
      : null;
    const stat = fs.statSync(path, { throwIfNoEntry: false });
    const target = link
      ? stat
        ? fs.realpathSync(path)
        : resolve(directory, link)
      : null;
    const origin = link ? "symlink -> " + link : "managed";
    const entry = (status: string, detail: string) => ({
      name,
      status,
      detail,
      target,
    });
    if (!name.startsWith("gh-"))
      return entry("SKIP", "gh- prefix が無く gh は読まない");
    if (link && !stat) return entry("DANGLING", "symlink 先が無い: " + link);
    if (!stat?.isDirectory())
      return entry("BROKEN", "directory ではない (" + origin + ")");
    const bin = join(path, name);
    if (!fs.statSync(bin, { throwIfNoEntry: false })?.isFile())
      return entry("BROKEN", name + " が無い (" + origin + ")");
    try {
      fs.accessSync(bin, fs.constants.X_OK);
    } catch {
      return entry("BROKEN", name + " が実行可能でない (" + origin + ")");
    }
    return entry("OK", origin);
  });
}
export function targets(directory?: string) {
  return new Set(scan(directory).flatMap((e) => (e.target ? [e.target] : [])));
}
if (import.meta.main) {
  if (process.argv.length !== 3) {
    console.error("usage: gh_extensions.ts <extensions-dir>");
    process.exit(64);
  }
  const directory = process.argv[2];
  console.log(`## gh extensions (${directory})\n`);
  if (!fs.statSync(directory, { throwIfNoEntry: false })?.isDirectory()) {
    console.log("OK: gh extension directory is absent");
    process.exit(0);
  }
  const list = scan(directory);
  for (const e of list)
    console.log("  " + e.status.padEnd(9), e.name.padEnd(14), e.detail);
  console.log();
  if (list.some((e) => ["DANGLING", "BROKEN"].includes(e.status))) {
    console.log("壊れた gh extension あり: 復旧は docs/operations.md §4.8");
    process.exit(1);
  }
  console.log(`OK: ${list.length} gh extensions resolve to an executable`);
}
