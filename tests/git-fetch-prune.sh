#!/usr/bin/env bash
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"

fail() {
  echo "FAIL: $1 ($(git --version))" >&2
  exit 1
}

git init -q -b main "$tmp/seed"
git -C "$tmp/seed" -c user.name=Fixture -c user.email=fixture@example.invalid commit -q --allow-empty -m base
git clone -q --bare "$tmp/seed" "$tmp/remote.git"

tracking=refs/remotes/origin/main
fetch_short_ref() {
  git -C "$1" show-ref --verify --quiet "$tracking" || fail "clone に $tracking が無い"
  git -C "$1" fetch -q origin "main:$tracking"
}

git clone -q "$tmp/remote.git" "$tmp/pruning"
git -C "$tmp/pruning" config fetch.prune true
fetch_short_ref "$tmp/pruning"
if git -C "$tmp/pruning" show-ref --verify --quiet "$tracking"; then
  fail "fetch.prune=true の短い参照名の fetch で $tracking が消えない"
fi

git clone -q "$tmp/remote.git" "$tmp/default"
fetch_short_ref "$tmp/default"
git -C "$tmp/default" show-ref --verify --quiet "$tracking" || fail "設定なしの fetch で $tracking が消えた"

echo "OK: fetch.prune と短い参照名の fetch"
