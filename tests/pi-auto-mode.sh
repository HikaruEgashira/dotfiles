#!/usr/bin/env bash
# pi の project_trust が、symlink と `..` を解決した実体の場所で判定することを確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
owner="$home/ghq/github.com/HikaruEgashira"
mkdir -p "$owner/mine" "$home/ghq/github.com/other/repo" "$home/real-dotfiles"
ln -s "$home/ghq/github.com/other/repo" "$owner/link"
ln -s "$home/real-dotfiles" "$home/dotfiles"
# extension の型だけの import は消えるので、.mts に写せば node がそのまま読める
cp "$root/modules/programs/harness/pi/auto-mode.ts" "$home/auto-mode.mts"

cat >"$home/check.mjs" <<'E2'
import assert from "node:assert/strict";
import extension from "./auto-mode.mts";
let handler;
extension({ on: (event, fn) => event === "project_trust" && (handler = fn) });
const home = process.env.HOME;
const owner = `${home}/ghq/github.com/HikaruEgashira`;
for (const [cwd, want] of [
  [`${owner}/mine`, "yes"],
  [`${home}/dotfiles`, "yes"],
  [`${home}/real-dotfiles`, "yes"],
  [`${owner}/link`, "no"],
  [`${owner}/../other/repo`, "no"],
  [`${owner}/missing/../../other/repo`, "no"],
  [`${owner}-evil`, "no"],
  [home, "no"],
])
  assert.equal((await handler({ cwd })).trusted, want, cwd);
E2
nix_node() { nix shell --inputs-from "$root" nixpkgs#nodejs --command node "$@"; }
node=node
"$node" -e 'process.exit(process.features.typescript ? 0 : 1)' 2>/dev/null || node=nix_node
HOME="$home" NODE_NO_WARNINGS=1 "$node" "$home/check.mjs"
echo 'ok: pi trusts only directories that really live under the trusted roots'
