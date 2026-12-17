import { homedir } from "node:os";
import { join, sep } from "node:path";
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

const isUnder = (cwd: string, root: string) =>
  cwd === root || cwd.startsWith(root + sep);

export default function (pi: ExtensionAPI) {
  pi.on("project_trust", async (event): Promise<ProjectTrustEventResult> => {
    return {
      trusted: trustedRoots.some((root) => isUnder(event.cwd, root))
        ? "yes"
        : "no",
    };
  });
}
