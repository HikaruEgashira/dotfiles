import { lstatSync, unlinkSync } from "node:fs";
import { connect } from "node:net";
function probe(path: string) {
  return new Promise<void>((resolve, reject) => {
    const socket = connect(path, () => {
      socket.destroy();
      resolve();
    });
    socket
      .setTimeout(1000, () => socket.destroy(Error("timeout")))
      .once("error", reject);
  });
}
export async function clearStaleSocket(path: string, check = probe) {
  const before = lstatSync(path, { bigint: true, throwIfNoEntry: false });
  if (!before) return;
  if (!before.isSocket()) throw Error("refusing to remove non-socket: " + path);
  try {
    await check(path);
    throw Error("agent socket is already listening: " + path);
  } catch (error) {
    if (error.code !== "ECONNREFUSED") throw error;
  }
  const after = lstatSync(path, { bigint: true });
  if (before.dev !== after.dev || before.ino !== after.ino)
    throw Error("socket changed during probe: " + path);
  unlinkSync(path);
}
if (import.meta.main) {
  if (process.argv.length !== 4) throw Error("expected socket and agent paths");
  const [path, agent] = process.argv.slice(2);
  await clearStaleSocket(path);
  process.execve(agent, [agent, "-D", "-a", path], process.env);
}
