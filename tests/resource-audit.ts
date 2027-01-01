import * as fs from "node:fs";
import assert from "node:assert/strict";
import { tmpdir } from "node:os";
import { alerts, snapshot, record } from "../scripts/resource-audit.ts";
const responses: Record<string, string | null> = {
  sysctl: "1",
  memory_pressure:
    "The system has 274877906944 (16777216 pages).\nSystem-wide memory free percentage: 3%",
  df: "/dev/disk3s5 10000 7500 1000 89% /System/Volumes/Data",
  ps: "50 App Helper\n300 /private/secret\n90 Finder\n2 ps",
  osascript: "",
};
const notifications: string[] = [];
let ps = 0;
function run(...cmd: string[]) {
  if (cmd[0] === "osascript") notifications.push(cmd.at(-1)!);
  if (cmd[0] === "ps") ps++;
  return responses[cmd[0]];
}
for (const [raw, pressure] of [
  ["1", "normal"],
  ["2", "warning"],
  ["4", "critical"],
  ["3", "unknown"],
  [null, "unknown"],
]) {
  responses.sysctl = raw;
  const s = snapshot(run);
  assert.equal(s.pressure, pressure);
  assert.equal(s.pressure_level, raw ? +raw : null);
  assert.equal(s.memory_total_bytes, 256 * 1024 ** 3);
  assert.equal(s.memory_free_pct, 3);
  assert.equal(s.disk?.free_pct, 10);
  if (raw === "2" || raw === "4")
    assert.deepEqual(s.top_rss_names, ["Finder", "App Helper", "ps"]);
  else assert(!("top_rss_names" in s));
  if (raw === "1") assert.deepEqual(alerts(s), {});
}
assert.equal(ps, 2);
Object.assign(responses, {
  sysctl: "4",
  ps: null,
  memory_pressure: "System-wide memory free percentage: 101%",
  df: "malformed",
});
const s = snapshot(run);
for (const key of [
  "disk",
  "memory_free_pct",
  "memory_total_bytes",
  "top_rss_names",
])
  assert.equal(s[key], null);
assert.deepEqual(Object.keys(alerts(s)), ["critical", "disk-unknown"]);
const tmp = fs.mkdtempSync(tmpdir() + "/audit-");
try {
  const dir = tmp + "/audit";
  const rows = (d: string) =>
    fs
      .readFileSync(d + "/history.jsonl", "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line));
  const tick = (time: number) => {
    record(dir, run, time, 4);
    return rows(dir).at(-1);
  };
  Object.assign(responses, {
    sysctl: "2",
    df: "/dev/mock 10000 7500 999 89% /",
  });
  assert.deepEqual(tick(0).notified, ["warning", "disk-low"]);
  assert.match(notifications[0], /disk-maintenance.log/);
  assert(!tick(900).notified);
  responses.sysctl = "4";
  responses.osascript = null;
  assert.deepEqual(tick(1800).notification_failed, ["critical"]);
  responses.osascript = "";
  assert.deepEqual(tick(2700).notified, ["critical"]);
  for (const now of [3600, 4500, 5400, 6300]) assert(!tick(now).notified);
  assert.deepEqual(tick(21600).notified, ["disk-low"]);
  assert.equal(rows(dir).length, 4);
  assert.equal(notifications.length, 4);
  const env = { ...process.env, XDG_STATE_HOME: tmp, PATH: tmp };
  const args = [
    process.execPath,
    "--no-install",
    import.meta.dir + "/../scripts/resource-audit.ts",
  ];
  const dry = JSON.parse(
    Bun.spawnSync([...args, "--dry-run"], { env }).stdout.toString(),
  );
  assert.equal(dry.pressure, "unknown");
  assert.equal(dry.disk, null);
  assert.deepEqual(fs.readdirSync(tmp), ["audit"]);
  const state = tmp + "/resource-audit",
    unknown = ["pressure-unknown", "disk-unknown"];
  for (const script of [
    "echo 'Connection to notification center invalid.' >&2",
    "exit 0",
  ]) {
    fs.writeFileSync(tmp + "/osascript", "#!/bin/sh\n" + script + "\n", {
      mode: 0o700,
    });
    const r = Bun.spawnSync(args, { env });
    assert(r.success, r.stderr.toString());
  }
  const [failed, retried] = rows(state);
  assert.deepEqual(failed.notification_failed, unknown);
  assert(!failed.last_notified);
  assert.deepEqual(retried.notified, unknown);
  assert.equal(fs.statSync(state).mode & 0o777, 0o700);
  for (const f of fs.readdirSync(state))
    assert.equal(fs.statSync(state + "/" + f).mode & 0o777, 0o600);
  fs.unlinkSync(tmp + "/osascript");
  fs.unlinkSync(state + "/history.jsonl");
  assert(Bun.spawnSync(args, { env }).success);
  assert.deepEqual(rows(state)[0].notification_failed, unknown);
  assert.deepEqual(
    await Promise.all(
      Array.from(
        { length: 3 },
        () => Bun.spawn(args, { env, timeout: 15000 }).exited,
      ),
    ),
    [0, 0, 0],
  );
  assert.equal(rows(state).length, 4);
} finally {
  fs.rmSync(tmp, { recursive: true });
}
