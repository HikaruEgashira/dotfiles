import * as fs from "node:fs";
import assert from "node:assert/strict";
import { tmpdir } from "node:os";
const root = fs.mkdtempSync(tmpdir() + "/locked-"),
  repo = root + "/owner/repo",
  worktree = root + "/locked";
const git = (...args: string[]) => {
  const r = Bun.spawnSync(["git", "-C", repo, ...args]);
  assert(r.success, r.stderr.toString());
  return r.stdout.toString();
};
try {
  fs.mkdirSync(repo, { recursive: true });
  git("init", "-b", "main");
  git(
    "-c",
    "user.name=Fixture",
    "-c",
    "user.email=t@t",
    "-c",
    "commit.gpgsign=false",
    "commit",
    "--allow-empty",
    "-m",
    "fixture",
  );
  git("worktree", "add", "-b", "merged", worktree);
  git("worktree", "lock", "--reason", "active owner", worktree);
  const inventory = () => git("worktree", "list", "--porcelain"),
    before = inventory();
  fs.mkdirSync(root + "/bin");
  fs.writeFileSync(root + "/bin/gh", "#!/bin/sh\nexit 1\n", { mode: 0o700 });
  for (const flags of [[], ["--dry-run"], ["--force"]]) {
    const r = Bun.spawnSync(
      ["bash", import.meta.dir + "/../scripts/clean-worktree.sh", ...flags],
      {
        env: {
          ...process.env,
          GHQ_ROOT: root,
          PATH: root + "/bin:" + process.env.PATH,
        },
      },
    );
    assert(r.success, r.stderr.toString());
    assert(r.stdout.includes("(locked)"));
    assert(fs.statSync(worktree).isDirectory());
    assert.equal(inventory(), before);
    git("show-ref", "--verify", "refs/heads/merged");
  }
  assert.throws(() => git("worktree", "remove", "--force", worktree));
  assert(fs.statSync(worktree).isDirectory());
} finally {
  fs.rmSync(root, { recursive: true });
}
