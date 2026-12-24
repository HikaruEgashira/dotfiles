import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve, sep } from "node:path";
import type {
  ExtensionAPI,
  ProjectTrustEventResult,
} from "@earendil-works/pi-coding-agent";

// 自分の repo だけ project 資源 (.pi/extensions 等) を読み込み、それ以外は prompt を出さずに読み込まない
const home = homedir();
const trustedRoots = [
  join(home, "dotfiles"),
  ...["HikaruEgashira", "gh-intel", "plenoai"].map((owner) =>
    join(home, "ghq", "github.com", owner),
  ),
];

// 信頼済み root の下に置いた symlink や `..` で、外の directory を信頼させない
const canonical = (path: string) => {
  try {
    return realpathSync(path);
  } catch {
    return resolve(path);
  }
};

const isUnder = (cwd: string, root: string) =>
  cwd === root || cwd.startsWith(root + sep);

export default function (pi: ExtensionAPI) {
  pi.on("project_trust", async (event): Promise<ProjectTrustEventResult> => {
    const cwd = canonical(event.cwd);
    return {
      trusted: trustedRoots.some((root) => isUnder(cwd, canonical(root)))
        ? "yes"
        : "no",
    };
  });
}
