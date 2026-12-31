import * as fs from "node:fs";
import { join } from "node:path";
import { randomUUID } from "node:crypto";

type Settings = Record<string, unknown>;

function object(value: unknown): Settings {
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new Error("Invalid settings");
  return value as Settings;
}

function revision(s: fs.BigIntStats) {
  return [s.dev, s.ino, s.size, s.mtimeNs, s.ctimeNs].join(":");
}

function update(
  path: string,
  change: (data: Settings) => boolean,
  sync: typeof fs.fsyncSync,
) {
  const { O_RDONLY, O_NONBLOCK, O_NOFOLLOW } = fs.constants;
  let source: number;
  try {
    source = fs.openSync(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return;
    throw error;
  }
  try {
    const before = fs.fstatSync(source, { bigint: true });
    if (!before.isFile() || Number(before.uid) !== process.geteuid!())
      throw new Error("Unsafe settings file");
    const bytes = fs.readFileSync(source);
    const data = object(JSON.parse(bytes.toString()));
    if (!change(data) && (before.mode & 0o7777n) === 0o600n) return;
    const temp = path + "." + randomUUID();
    const fd = fs.openSync(temp, "wx", 0o600);
    try {
      try {
        if (fs.fstatSync(fd).gid !== Number(before.gid))
          fs.fchownSync(fd, -1, Number(before.gid));
        fs.fchmodSync(fd, 0o600);
        fs.writeFileSync(fd, JSON.stringify(data, null, 2) + "\n");
        sync(fd);
      } finally {
        fs.closeSync(fd);
      }
      const current = fs.lstatSync(path, {
        bigint: true,
        throwIfNoEntry: false,
      });
      const check = Buffer.alloc(bytes.length);
      if (
        !current ||
        revision(current) !== revision(before) ||
        fs.readSync(source, check, 0, bytes.length, 0) !== bytes.length ||
        !bytes.equals(check)
      ) {
        console.warn(
          "oMLX settings changed during activation. Deferring limits.",
        );
        return;
      }
      fs.renameSync(temp, path);
    } finally {
      fs.rmSync(temp, { force: true });
    }
  } finally {
    fs.closeSync(source);
  }
}

export function applyLimits(
  home: string,
  apps: string,
  limits: Settings,
  sync = fs.fsyncSync,
) {
  if (
    ![join(home, "Applications"), apps].some((dir) =>
      fs
        .statSync(join(dir, "oMLX.app"), { throwIfNoEntry: false })
        ?.isDirectory(),
    )
  )
    return;
  const { ds4fContext, ...global } = limits;
  if (ds4fContext !== undefined) {
    if (!Number.isSafeInteger(ds4fContext) || Number(ds4fContext) <= 0)
      throw new Error("Invalid context");
    update(
      join(home, ".omlx/model_settings.json"),
      (data) => {
        let changed = false;
        for (const entry of Object.values(object(data.models ?? {}))) {
          const model = object(entry);
          if (
            model.model_alias === "ds4f" &&
            model.max_context_window !== ds4fContext
          ) {
            model.max_context_window = ds4fContext;
            changed = true;
          }
        }
        return changed;
      },
      sync,
    );
  }
  if (Object.keys(global).length)
    update(
      join(home, ".omlx/settings.json"),
      (data) => {
        let changed = false;
        for (const [section, values] of Object.entries(global)) {
          const current = object(
            Object.hasOwn(data, section) ? data[section] : (data[section] = {}),
          );
          for (const [key, value] of Object.entries(object(values))) {
            if (current[key] !== value) {
              current[key] = value;
              changed = true;
            }
          }
        }
        return changed;
      },
      sync,
    );
}

if (import.meta.main) {
  try {
    applyLimits(
      process.env.HOME!,
      "/Applications",
      object(JSON.parse(process.argv[2])),
    );
  } catch {
    console.error("Could not safely update oMLX settings.");
    process.exitCode = 1;
  }
}
