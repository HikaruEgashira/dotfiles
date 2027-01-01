import { parseArgs } from "node:util";
import { connect, createServer } from "node:net";
import { mkdirSync, chmodSync, lstatSync, unlinkSync } from "node:fs";
import { dirname } from "node:path";
function usage(): never {
  console.error(
    "usage: aws-cred-broker --socket PATH {agent --aws PATH [--allow PROFILE]... | client PROFILE}",
  );
  process.exit(process.argv.some((s) => s === "-h" || s === "--help") ? 0 : 2);
}
const { values, positionals } = (() => {
  try {
    return parseArgs({
      allowPositionals: true,
      options: {
        socket: { type: "string" },
        aws: { type: "string" },
        allow: { type: "string", multiple: true },
      },
    });
  } catch {
    return usage();
  }
})();
const path = values.socket;
if (!path) usage();
if (positionals[0] === "agent" && positionals.length === 1 && values.aws) {
  const allowed = new Set(values.allow);
  process.umask(0o077);
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  chmodSync(dirname(path), 0o700);
  if (lstatSync(path, { throwIfNoEntry: false })?.isSocket()) unlinkSync(path);
  createServer({ allowHalfOpen: true }, (socket) => {
    socket.on("error", () => socket.destroy());
    let line = Buffer.alloc(0),
      done = false;
    function reply() {
      if (done) return;
      done = true;
      const profile = line.toString().trim();
      if (!profile || line.length > 256 || !allowed.has(profile)) {
        socket.end("error\nprofile not allowed: " + profile);
        return;
      }
      try {
        const child = Bun.spawn(
          [
            values.aws!,
            "configure",
            "export-credentials",
            "--profile",
            profile,
            "--format",
            "process",
          ],
          { stdout: "pipe", stderr: "pipe", timeout: 120000 },
        );
        Promise.all([child.exited, child.stdout.text(), child.stderr.text()])
          .then(([code, out, err]) =>
            socket.end(
              code === 0
                ? "ok\n" + out
                : "error\n" + (err.trim() || "aws exited " + code),
            ),
          )
          .catch(() => socket.end("error\naws failed"));
      } catch {
        socket.end("error\naws unavailable");
      }
    }
    socket
      .on("data", (chunk) => {
        if (done) return;
        const end = chunk.indexOf(10);
        line = Buffer.concat([
          line,
          chunk.subarray(0, Math.min(end < 0 ? chunk.length : end + 1, 257)),
        ]);
        if (end >= 0 || line.length > 256) reply();
      })
      .on("end", reply);
  }).listen(path, () => {
    chmodSync(path, 0o600);
    console.log(
      "aws-cred-agent: listening on",
      path,
      "for",
      [...allowed].sort(),
    );
  });
} else if (
  positionals[0] === "client" &&
  positionals.length === 2 &&
  !values.aws &&
  !values.allow
) {
  const chunks: Buffer[] = [];
  const client = connect(path, () => client.write(positionals[1] + "\n"));
  client
    .on("data", (chunk) => chunks.push(chunk))
    .on("error", (error) => {
      console.error(
        "aws-cred-client: cannot reach broker at",
        path,
        error.message,
      );
      process.exitCode = 2;
    })
    .on("end", () => {
      const data = Buffer.concat(chunks);
      if (data.subarray(0, 3).toString() === "ok\n")
        process.stdout.write(data.subarray(3));
      else {
        console.error(
          "aws-cred-client:",
          data
            .subarray(data.indexOf(10) + 1)
            .toString()
            .trim(),
        );
        process.exitCode = 1;
      }
    });
} else usage();
