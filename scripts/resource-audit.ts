import * as fs from "node:fs";
import { homedir } from "node:os";
import { dlopen } from "bun:ffi";
function output(...cmd: string[]): string | null {
  try {
    const result = Bun.spawnSync(cmd, {
      env: { ...process.env, LC_ALL: "C" },
      timeout: 10000,
    });
    if (
      !result.success ||
      (cmd[0] === "osascript" &&
        /connection to notification center invalid/i.test(
          result.stderr.toString(),
        ))
    )
      return null;
    return result.stdout.toString().trim();
  } catch {
    return null;
  }
}
function diskSpace(run = output) {
  const row = run("df", "-Pk", homedir())
    ?.split("\n")
    .at(-1)
    ?.match(/^.+?\s+(\d+)\s+\d+\s+(\d+)\s+\d+%\s+.+$/);
  if (!row) return null;
  const total = Number(row[1]),
    available = Number(row[2]);
  if (!total || available > total) return null;
  return {
    total_kib: total,
    available_kib: available,
    free_pct: Math.floor((available * 10000) / total) / 100,
  };
}
export function snapshot(run = output, time = Math.floor(Date.now() / 1000)) {
  const level =
    run("sysctl", "-n", "kern.memorystatus_vm_pressure_level") ?? "";
  const pressure =
    new Map([
      ["1", "normal"],
      ["2", "warning"],
      ["4", "critical"],
    ]).get(level) ?? "unknown";
  const report = run("memory_pressure", "-Q") ?? "";
  const total = report.match(/^The system has (\d+) \(/m),
    free = report.match(/^System-wide memory free percentage: (\d{1,3})%$/m);
  const sample = {
    time,
    pressure,
    pressure_level: /^\d{1,10}$/.test(level) ? Number(level) : null,
    memory_total_bytes: total ? Number(total[1]) : null,
    memory_free_pct: free && +free[1] <= 100 ? +free[1] : null,
    disk: diskSpace(run),
  };
  if (pressure === "warning" || pressure === "critical") {
    const names = [
      ...(run("ps", "-axo", "rss=,ucomm=") ?? "").matchAll(
        /^[ \t]*(\d+)[ \t]+([\p{L}\p{N}_.()+ -]{1,64})$/gmu,
      ),
    ]
      .sort((a, b) => +b[1] - +a[1] || b[2].localeCompare(a[2]))
      .slice(0, 5)
      .map((m) => m[2].trim());
    return { ...sample, top_rss_names: names.length ? names : null };
  }
  return sample;
}
export function alerts({ pressure, disk }: ReturnType<typeof snapshot>) {
  const messages: Record<string, string> = {};
  if (pressure === "unknown")
    messages["pressure-unknown"] =
      "圧力を取得できません。アクティビティモニタの「メモリ」を確認。";
  else if (pressure !== "normal")
    messages[pressure] =
      `メモリ圧力 ${pressure}。アクティビティモニタでメモリ順にアプリを確認。`;
  if (!disk)
    messages["disk-unknown"] =
      '容量を取得できません。ターミナルで df -Pk "$HOME" を確認。';
  else if (disk.free_pct < 10)
    messages["disk-low"] =
      `ディスク空き ${disk.free_pct}%。回収状況は ~/.cache/disk-maintenance.log を確認。`;
  return messages;
}
export function record(
  dir: string,
  run = output,
  time?: number,
  limit = 7 * 24 * 6,
) {
  const { O_CREAT, O_RDWR, O_NOFOLLOW, O_RDONLY } = fs.constants;
  const { flock } = dlopen(
    process.platform === "darwin" ? "/usr/lib/libSystem.B.dylib" : "libc.so.6",
    { flock: { args: ["i32", "i32"], returns: "i32" } },
  ).symbols;
  fs.mkdirSync(dir, { mode: 0o700, recursive: true });
  const lock = fs.openSync(dir + "/lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600);
  try {
    if (flock(lock, 2) !== 0) throw Error("cannot lock history");
    const sample = snapshot(run, time),
      history = dir + "/history.jsonl";
    let rows: string[] = [];
    if (fs.lstatSync(history, { throwIfNoEntry: false })) {
      const fd = fs.openSync(history, O_RDONLY | O_NOFOLLOW);
      try {
        rows = fs
          .readFileSync(fd, "utf8")
          .trim()
          .split("\n")
          .filter(Boolean)
          .slice(-limit);
      } finally {
        fs.closeSync(fd);
      }
    }
    const recent: Record<string, number> =
      JSON.parse(rows.at(-1) ?? "{}").last_notified ?? {};
    for (const [reason, when] of Object.entries(recent))
      if (sample.time < when || sample.time - when >= 21600)
        delete recent[reason];
    const messages = alerts(sample),
      reasons = Object.keys(messages).filter((k) => !(k in recent));
    if (reasons.length) {
      const sent = run(
        "osascript",
        "-e",
        'on run argv\ndisplay notification (item 1 of argv) with title "Mac resource audit"\nend run',
        reasons.map((k) => messages[k]).join(" "),
      );
      sample[sent === null ? "notification_failed" : "notified"] = reasons;
      if (sent !== null) for (const k of reasons) recent[k] = sample.time;
    }
    if (Object.keys(recent).length)
      Object.assign(sample, { last_notified: recent });
    rows.push(JSON.stringify(sample));
    const tmp = history + "." + crypto.randomUUID();
    fs.writeFileSync(tmp, rows.slice(-limit).join("\n") + "\n", {
      flag: "wx",
      mode: 0o600,
    });
    try {
      fs.renameSync(tmp, history);
    } finally {
      fs.rmSync(tmp, { force: true });
    }
  } finally {
    fs.closeSync(lock);
  }
}
if (import.meta.main) {
  const args = process.argv.slice(2);
  if (args.length === 0) {
    process.umask(0o077);
    record(
      (process.env.XDG_STATE_HOME || homedir() + "/.local/state") +
        "/resource-audit",
    );
  } else if (args.length === 1 && args[0] === "--dry-run")
    console.log(JSON.stringify(snapshot()));
  else if (args.length === 1 && args[0] === "--disk-sample") {
    const disk = diskSpace();
    if (!disk) {
      console.error("disk-maintenance: HOME の空き容量を取得できません");
      process.exit(1);
    }
    console.log(
      Math.floor(disk.available_kib / 1024),
      Math.floor(disk.free_pct),
    );
  } else {
    console.error("usage: resource-audit.ts [--dry-run | --disk-sample]");
    process.exit(args.some((s) => s === "-h" || s === "--help") ? 0 : 2);
  }
}
