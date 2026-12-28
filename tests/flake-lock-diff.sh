#!/usr/bin/env bash
# flake.lock の差分表示が、変更なし・rev の変更・input の追加と削除・rev の無い input を扱うことを確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GITHUB_STEP_SUMMARY="$tmp/summary.md"
mkdir "$tmp/repo"
cd "$tmp/repo"

header=$'### flake.lock の変更\n\n| input | 旧 rev | 新 rev |\n| --- | --- | --- |\n'
base='{"nodes":{
  "nixpkgs":{"locked":{"rev":"aaa","narHash":"h1"}},
  "wsl":{"inputs":{"compat":"compat","nixpkgs":["nixpkgs"]},"locked":{"rev":"bbb"}},
  "compat":{"locked":{"rev":"ccc"}},
  "local":{"locked":{"type":"path","narHash":"h2"}},
  "root":{"inputs":{"nixpkgs":"nixpkgs","wsl":"wsl","local":"local"}}},"root":"root","version":7}'

# 名前、base に掛ける jq の filter、期待する出力
check() {
  jq "$2" <<<"$base" >flake.lock
  : >"$GITHUB_STEP_SUMMARY"
  local got
  got=$(bash "$root/scripts/flake-lock-diff.sh")
  if [ "$got" != "$3" ] || [ "$(cat "$GITHUB_STEP_SUMMARY")" != "$3" ]; then
    printf 'FAIL: %s\n--- log\n%s\n--- summary\n%s\n--- want\n%s\n' \
      "$1" "$got" "$(cat "$GITHUB_STEP_SUMMARY")" "$3" >&2
    exit 1
  fi
}

git init -q
jq . <<<"$base" >flake.lock
git add flake.lock
git -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm base

check 'no change' . $'### flake.lock の変更\n\n変更なし'
# shellcheck disable=SC2016
{
  check 'changed revs' '.nodes.nixpkgs.locked.rev = "ddd" | .nodes.compat.locked.rev = "eee"' \
    "$header"$'| nixpkgs | `aaa` | `ddd` |\n| wsl/compat | `ccc` | `eee` |'
  check 'added input' '.nodes.disko = {locked:{rev:"fff"}} | .nodes.root.inputs.disko = "disko"' \
    "$header"'| disko | (なし) | `fff` |'
  check 'removed input' 'del(.nodes.compat, .nodes.wsl.inputs.compat)' \
    "$header"'| wsl/compat | `ccc` | (削除) |'
}
check 'input without rev' '.nodes.local.locked.narHash = "h3"' \
  "$header"'| local | (rev なし) | (rev なし) |'
check 'added input without rev' '.nodes.tar = {locked:{type:"tarball"}} | .nodes.root.inputs.tar = "tar"' \
  "$header"'| tar | (なし) | (rev なし) |'
check 'renumbered node' '.nodes.compat_2 = .nodes.compat | del(.nodes.compat) | .nodes.wsl.inputs.compat = "compat_2"' \
  $'### flake.lock の変更\n\n変更なし'

echo 'ok: flake.lock changes are reported to the log and the job summary'
