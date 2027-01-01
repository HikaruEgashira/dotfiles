import { Database } from "bun:sqlite";
import { createServer, connect } from "node:net";
import { join } from "node:path";
import { chmodSync, lstatSync, unlinkSync } from "node:fs";
const path = join(
  process.env.RUNTIME_DIRECTORY ?? "/run/hikaevi-release-canary",
  "control",
);
const dir =
  process.env.CANARY_GENERATIONS ?? join(import.meta.dir, "canary-generations");
const [action, candidate, ...rest] = process.argv.slice(2);
if (
  rest.length ||
  (action === "deploy"
    ? !candidate || candidate.startsWith("-")
    : candidate !== undefined ||
      !["serve", "health", "rollback"].includes(action))
) {
  console.error(
    "usage: release-canary.ts {serve,deploy GENERATION,health,rollback}",
  );
  process.exit(process.argv.some((s) => s === "-h" || s === "--help") ? 0 : 2);
}
if (action === "serve") {
  process.umask(0o077);
  const db = new Database(
    join(process.env.STATE_DIRECTORY!, "generations.sqlite"),
    { create: true },
  );
  db.exec(
    "CREATE TABLE IF NOT EXISTS release (current TEXT NOT NULL, previous TEXT); INSERT INTO release SELECT 'baseline', NULL WHERE NOT EXISTS (SELECT 1 FROM release)",
  );
  const apply = db.transaction(([action, candidate]) => {
    const { current, previous } = db
      .query("SELECT current, previous FROM release")
      .get() as { current: string; previous: string | null };
    if (action === "deploy") {
      if (
        typeof candidate !== "string" ||
        !/^[A-Za-z0-9._-]{1,128}$/.test(candidate)
      )
        throw Error("invalid generation");
      if (candidate !== current)
        db.run("UPDATE release SET current=?, previous=?", [
          candidate,
          current,
        ]);
    } else if (action === "rollback") {
      if (previous === null) throw Error("no previous generation");
      db.run("UPDATE release SET current=?, previous=NULL", [previous]);
    } else if (action !== "health") throw Error("unknown action");
    const generation =
      action === "health"
        ? current
        : action === "rollback"
          ? previous
          : candidate;
    const result = Bun.spawnSync(
      [process.execPath, "--no-install", join(dir, generation + ".ts")],
      { timeout: 2000 },
    );
    if (!result.success || result.stdout.toString().trim() !== generation)
      throw Error("unexpected probe response");
    return generation;
  });
  if (lstatSync(path, { throwIfNoEntry: false })?.isSocket()) unlinkSync(path);
  createServer((socket) => {
    let line = "",
      done = false;
    socket
      .setTimeout(3000, () => socket.destroy())
      .on("error", () => socket.destroy())
      .on("data", (chunk) => {
        if (done) return;
        line += chunk.toString();
        if (!line.includes("\n") && line.length < 512) return;
        done = true;
        try {
          const args = JSON.parse(line.slice(0, 512).split("\n")[0]);
          if (!Array.isArray(args) || args.length !== 2)
            throw Error("invalid request");
          socket.end(JSON.stringify({ healthy: apply(args) }) + "\n");
        } catch (e) {
          socket.end(JSON.stringify({ error: e.message }) + "\n");
        }
      });
  }).listen(path, () => chmodSync(path, 0o600));
} else {
  let line = "";
  const sock = connect(path, () =>
    sock.write(JSON.stringify([action, candidate]) + "\n"),
  );
  sock
    .setTimeout(5000, () => sock.destroy(Error("timeout")))
    .on("data", (chunk) => {
      line += chunk;
      if (line.length > 1024) sock.destroy(Error("response too long"));
    })
    .on("end", () => {
      const result = JSON.parse(line);
      if (result.error) {
        console.error(result.error);
        process.exitCode = 1;
      } else console.log(result.healthy);
    });
}
