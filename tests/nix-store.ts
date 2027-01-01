import * as fs from "node:fs";
import assert from "node:assert/strict";
import { tmpdir } from "node:os";
const plist = fs.readFileSync(
  import.meta.dir + "/../modules/darwin/nix-store.plist",
  "utf8",
);
assert.match(
  plist,
  /<key>Label<\/key>\s*<string>org\.nixos\.darwin-store<\/string>/,
);
for (const key of ["RunAtLoad", "StartOnMount"])
  assert(
    plist
      .split("<key>" + key + "</key>")[1]
      .trimStart()
      .startsWith("<true/>"),
  );
const args = [
  ...plist
    .match(/<key>ProgramArguments<\/key>\s*<array>(.*?)<\/array>/s)![1]
    .matchAll(/<string>(.*?)<\/string>/gs),
].map((m) =>
  m[1].replaceAll("&lt;", "<").replaceAll("&gt;", ">").replaceAll("&amp;", "&"),
);
assert.deepEqual(args.slice(0, 2), ["/bin/sh", "-c"]);
assert.doesNotMatch(args[2], /\/nix\/store\/|determinate-nixd/);
const tmp = fs.mkdtempSync(tmpdir() + "/store-"),
  stub = tmp + "/stub",
  unmounted = tmp + "/unmounted";
try {
  fs.writeFileSync(
    stub,
    `#!/bin/sh
case "$1" in
info) printf '%s' info ;;
-extract)
  cat >/dev/null
  case "$2" in
  VolumeUUID) printf '%s' test-uuid ;;
  MountPoint) [ "$MODE" = elsewhere ] && printf '%s' '/Volumes/Nix Store' ;;
  esac ;;
unmount)
  [ "$MODE" = elsewhere ] && [ "$2" = test-uuid ] || exit 1
  : > "$UNMOUNTED" ;;
find-generic-password)
  [ "$MODE" != missing ] || exit 1
  if [ "$MODE" = fallback ] && [ "$3" = test-uuid ]; then exit 1; fi
  printf '%s' test-secret ;;
apfs)
  [ "$MODE" != unlock-fail ] || exit 1
  [ "$3" = test-uuid ] && [ "$5" = /nix ] || exit 1
  [ "$(cat)" = test-secret ] || exit 1 ;;
esac
`,
    { mode: 0o755 },
  );
  const script = args[2]
    .replaceAll("/nix/store", tmp + "/store")
    .replace(/\/usr\/(?:sbin\/diskutil|bin\/(?:plutil|security))/g, stub);
  const run = (mode: string) =>
    Bun.spawnSync(["/bin/sh", "-c", script], {
      env: { ...process.env, MODE: mode, UNMOUNTED: unmounted },
    });
  for (const mode of [
    "uuid",
    "fallback",
    "missing",
    "unlock-fail",
    "elsewhere",
  ]) {
    fs.rmSync(unmounted, { force: true });
    const r = run(mode);
    assert.equal(r.success, !["missing", "unlock-fail"].includes(mode), mode);
    assert.equal(fs.existsSync(unmounted), mode === "elsewhere");
    assert(!Buffer.concat([r.stdout, r.stderr]).includes("test-secret"));
  }
  fs.mkdirSync(tmp + "/store");
  assert(run("missing").success);
} finally {
  fs.rmSync(tmp, { recursive: true });
}
