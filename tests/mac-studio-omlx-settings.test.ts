import { beforeEach, afterEach, expect, test } from "bun:test";
import * as fs from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { applyLimits } from "../hosts/mac-studio/omlx/merge-settings";
import pi from "../hosts/mac-studio/omlx/pi-models.json";

const limits = {
  cache: { hot_cache_max_size: "8GB" },
  idle_timeout: { idle_timeout_seconds: 1800 },
};
let home: string, dir: string, path: string, app: string, apps: string;
const read = () => fs.readFileSync(path, "utf8");
const apply = (sync = fs.fsyncSync) => applyLimits(home, apps, limits, sync);

beforeEach(() => {
  home = fs.mkdtempSync(join(tmpdir(), "omlx-"));
  dir = join(home, ".omlx");
  path = join(dir, "settings.json");
  apps = join(home, "system");
  app = join(home, "Applications/oMLX.app");
  fs.mkdirSync(app, { recursive: true });
  fs.mkdirSync(dir);
  fs.writeFileSync(
    path,
    '{"cache":{"enabled":true},"api":{"key":"private-test-value"}}',
  );
});
afterEach(() => fs.rmSync(home, { recursive: true, force: true }));

test("only ds4f inherits pi context", () => {
  const file = join(dir, "model_settings.json");
  const flash = {
    model_alias: "ds4f",
    mtp_enabled: true,
    max_context_window: 409600,
  };
  const data = { version: 3, models: { flash, other: {} } };
  fs.writeFileSync(file, JSON.stringify(data));
  const ds4fContext = pi.providers.omlx.models.find(
    (m) => m.id === "ds4f",
  )!.contextWindow;
  applyLimits(home, apps, { ...limits, ds4fContext });
  flash.max_context_window = 307200;
  expect(JSON.parse(fs.readFileSync(file, "utf8"))).toEqual(data);
  expect(JSON.parse(read())).not.toHaveProperty("ds4fContext");
});

test("private atomic merge preserves owner and unrelated fields and is idempotent", () => {
  const before = fs.statSync(path);
  apply();
  const after = fs.statSync(path);
  expect(after.ino).not.toBe(before.ino);
  expect([after.uid, after.gid, after.mode & 0o7777]).toEqual([
    before.uid,
    before.gid,
    0o600,
  ]);
  expect(JSON.parse(read())).toEqual({
    ...limits,
    cache: { ...limits.cache, enabled: true },
    api: { key: "private-test-value" },
  });
  apply();
  expect(fs.statSync(path).ino).toBe(after.ino);
});

test("missing installation or settings", () => {
  fs.rmdirSync(app);
  const before = read();
  apply();
  expect(read()).toBe(before);
  fs.mkdirSync(join(apps, "oMLX.app"), { recursive: true });
  fs.rmSync(dir, { recursive: true });
  apply();
  expect(fs.existsSync(dir)).toBe(false);
  fs.mkdirSync(dir);
  fs.writeFileSync(path, "{}");
  apply();
  expect(JSON.parse(read())).toEqual(limits);
});

test("failed sync preserves original and cleans private temporary file", () => {
  const before = read();
  expect(() =>
    apply((fd) => {
      expect(fs.fstatSync(fd).mode & 0o7777).toBe(0o600);
      throw new Error("disk full");
    }),
  ).toThrow("disk full");
  expect(read()).toBe(before);
  expect(fs.readdirSync(dir)).toEqual(["settings.json"]);
});

test("reject symlinks", () => {
  const before = read();
  fs.renameSync(path, home + "/other");
  fs.symlinkSync(home + "/other", path);
  expect(() => apply()).toThrow();
  expect(fs.lstatSync(path).isSymbolicLink()).toBe(true);
  expect(read()).toBe(before);
});

for (const invalid of [
  '{"private-test-value"',
  '{"cache":"private-test-value"}',
]) {
  test("invalid settings stay private and intact", () => {
    fs.writeFileSync(path, invalid);
    const result = Bun.spawnSync(
      [
        process.execPath,
        join(import.meta.dir, "../hosts/mac-studio/omlx/merge-settings.ts"),
        JSON.stringify(limits),
      ],
      { env: { ...process.env, HOME: home } },
    );
    expect(result.exitCode).not.toBe(0);
    expect(result.stdout.toString() + result.stderr.toString()).not.toContain(
      "private-test-value",
    );
    expect(read()).toBe(invalid);
  });
}

for (const operation of ["replace", "edit", "remove"]) {
  test("concurrent " + operation + " wins", () => {
    const saved = '{"app":2}';
    apply(() => {
      if (operation === "remove") fs.unlinkSync(path);
      else if (operation === "edit") fs.writeFileSync(path, saved);
      else {
        fs.writeFileSync(home + "/updated", saved);
        fs.renameSync(home + "/updated", path);
      }
    });
    expect(fs.readdirSync(dir)).toEqual(
      operation === "remove" ? [] : ["settings.json"],
    );
    if (operation !== "remove") expect(read()).toBe(saved);
  });
}
