import assert from "node:assert/strict";
import * as fs from "node:fs";
import { clearStaleSocket } from "../scripts/ssh-agent-start.ts";
const dir = fs.mkdtempSync("/tmp/agent-"),
  path = dir + "/agent.sock";
try {
  await clearStaleSocket(path);
  assert(!fs.existsSync(path));
  fs.writeFileSync(path, "keep");
  fs.symlinkSync(path, dir + "/link");
  for (const file of [path, dir + "/link"])
    await assert.rejects(clearStaleSocket(file), /non-socket/);
  assert(fs.lstatSync(dir + "/link").isSymbolicLink());
  assert.equal(fs.readFileSync(path, "utf8"), "keep");
  fs.unlinkSync(path);
  for (let i = 0; i < 2; i++) {
    const child = Bun.spawn(
      [
        process.execPath,
        "--no-install",
        import.meta.dir + "/../scripts/ssh-agent-start.ts",
        path,
        Bun.which("ssh-agent")!,
      ],
      { stderr: "pipe", stdout: "ignore" },
    );
    try {
      const deadline = Date.now() + 5000;
      while (
        Bun.spawnSync(["ssh-add", "-l"], {
          env: { ...process.env, SSH_AUTH_SOCK: path },
          timeout: 2000,
        }).exitCode !== 1
      ) {
        if (child.exitCode !== null) assert.fail(await child.stderr.text());
        assert(Date.now() < deadline, "agent never accepted a connection");
        await Bun.sleep(50);
      }
      const ino = fs.statSync(path).ino;
      await assert.rejects(clearStaleSocket(path), /already listening/);
      assert.equal(fs.statSync(path).ino, ino);
    } finally {
      child.kill("SIGKILL");
      await child.exited;
    }
    assert(fs.lstatSync(path).isSocket());
  }
  for (const code of ["EACCES", "ETIMEDOUT"]) {
    await assert.rejects(
      clearStaleSocket(path, async () => {
        throw Object.assign(Error(), { code });
      }),
    );
    assert(fs.lstatSync(path).isSocket());
  }
  await clearStaleSocket(path);
  assert(!fs.existsSync(path));
} finally {
  fs.rmSync(dir, { recursive: true });
}
