#!/usr/bin/env bash
# update app が引数を更新前に拒否し、完了時に PR 経由の適用を案内することを固定する
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

system=$(nix eval --impure --raw --expr builtins.currentSystem)
# flake.nix の無い場所で動かし、拒否が壊れても repo の flake.lock を更新させない
if PRJ_ROOT="$tmp" nix run "$root#apps.$system.update" -- --activate >"$tmp/out" 2>"$tmp/err"; then
  fail "--activate was accepted"
fi
grep -qxF 'unknown argument: --activate' "$tmp/err" || fail "unexpected error: $(cat "$tmp/err")"
if grep -qF 'bumping all inputs' "$tmp/out"; then
  fail "update started before rejecting --activate"
fi

program=$(nix eval --raw "$root#apps.$system.update.program")
grep -qF 'Merge it into main through a PR before applying.' "$program" || fail "completion message does not mention the PR"
if grep -qF 'run .#switch' "$program"; then
  fail "update still points at switch"
fi

echo "update-app: ok"
