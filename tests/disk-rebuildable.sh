#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
script=$root/scripts/disk-maintenance.sh
eval "$(sed -n '/^run() {/,/^remove_legacy_cache() {/{ /^remove_legacy_cache/!p; }
  /^prune_generations() {/,/^step_nix_optimise() {/{ /^step_nix_optimise/!p; }
  /^codex_selection() {/,/^step_artex() {/{ /^step_artex/!p; }' "$script")"

profiles=$HOME/.local/state/nix/profiles
mkdir -p "$profiles"
ln -s home-manager-20-link "$profiles/home-manager"
ln -s profile-1-link "$profiles/profile"
days_ago() { [ "$1" = 30 ] && echo 2026-12-01; }
nix-env() {
  [ "$1" = --profile ] || return 1
  case "$3" in
  --list-generations)
    if [ "$2" = "$profiles/profile" ]; then
      echo "1 2020-01-01 00:00:00 (current)"
      return
    fi
    cat <<'ROWS'
  1   2020-01-01 00:00:00
  3   2026-11-30 23:59:59
  4   2026-12-01 00:00:00
  5   2026-12-02 00:00:00
  7   2025-01-01 00:00:00
 10   2025-01-01 00:00:00
 19   2025-01-01 00:00:00
 20   2025-01-01 00:00:00 (current)
 22   2025-01-01 00:00:00
ROWS
    case "$fixture" in
    error) return 1 ;;
    invalid) echo broken ;;
    duplicate) echo '23 2020-01-01 00:00:00 (current)' ;;
    esac
    ;;
  --delete-generations) echo "$*" >>"$tmp/nix" ;;
  *) return 1 ;;
  esac
}
nix-collect-garbage() { echo "gc $*" >>"$tmp/nix"; }
fixture=ok
export DRY_RUN=1
out=$(step_nix_gc)
grep -Fq -- "--profile $profiles/home-manager --delete-generations 1 3" <<<"$out"
[ ! -e "$tmp/nix" ]
DRY_RUN=0
step_nix_gc
[ "$(cat "$tmp/nix")" = "--profile $profiles/home-manager --delete-generations 1 3
gc " ]
for fixture in error invalid duplicate; do
  : >"$tmp/nix"
  step_nix_gc
  [ "$(cat "$tmp/nix")" = "gc " ]
done

standalone=$HOME/.codex/packages/standalone
aqua=$HOME/.local/share/aquaproj-aqua/pkgs/http/registry.npmjs.org/@openai/codex/-
target=aarch64-apple-darwin
mkdir -p "$HOME/.config/aqua" "$standalone/releases" "$aqua"
echo '  - name: openai/codex@0.172.0' >"$HOME/.config/aqua/aqua.yaml"
ln -s "releases/0.172.0-$target" "$standalone/current"
printf '0.172.0-%s\n0.162.0-%s\n' "$target" "$target" >"$standalone/selection-history"
for v in 0.99.0 0.160.0 0.161.0 0.162.0 0.163.0 0.164.0 0.165.0 0.166.0 0.167.0 0.171.0 0.172.0 0.173.0; do
  for dir in "$standalone/releases/$v-$target" "$aqua/codex-$v-darwin-arm64.tgz/package/vendor/$target"; do
    mkdir -p "$dir/bin"
    touch "$dir/bin/codex"
    chmod +x "$dir/bin/codex"
    printf '{"version":"%s","target":"%s","variant":"codex","entrypoint":"bin/codex"}\n' "$v" "$target" >"$dir/codex-package.json"
  done
done
echo '{}' >"$standalone/releases/0.166.0-$target/codex-package.json"
metadata() {
  local version=${1##*rust-v} sha
  sha=$(printf '%064d' 1)
  case "$version" in
  0.160.0) return 1 ;;
  0.161.0) sha=invalid ;;
  0.165.0) version=0.999.0 ;;
  0.167.0)
    echo "{\"tag_name\":\"rust-v$version\",\"draft\":false,\"assets\":[]}"
    return
    ;;
  esac
  cat <<JSON
{"tag_name":"rust-v$version","draft":false,"assets":[
  {"name":"codex-npm-darwin-arm64-$version.tgz","digest":"sha256:$sha","size":123,"state":"uploaded"},
  {"name":"codex-package-$target.tar.gz","digest":"sha256:$sha","size":234,"state":"uploaded"}
]}
JSON
}
gh() {
  if [ "$1" = auth ]; then
    [ "$auth" = yes ]
    return
  fi
  [ "$1" = api ] || return 1
  metadata "$4"
}
curl() { metadata "$4"; }
lsof() {
  case "$*" in
  *0.163.0*)
    echo "n$4/bin/codex"
    return 0
    ;;
  *0.164.0*)
    echo 'incomplete scan' >&2
    return 1
    ;;
  *) return 1 ;;
  esac
}
auth=no
DRY_RUN=1
out=$(step_codex_releases)
grep -Fq "[dry-run] rm -rf -- $standalone/releases/0.99.0-$target" <<<"$out"
grep -Fq "[dry-run] rm -rf -- $aqua/codex-0.99.0-darwin-arm64.tgz" <<<"$out"
[ -d "$standalone/releases/0.99.0-$target" ]
auth=yes
DRY_RUN=0
step_codex_releases
[ ! -e "$standalone/releases/0.99.0-$target" ]
[ ! -e "$aqua/codex-0.99.0-darwin-arm64.tgz" ]
[ -d "$standalone/releases/0.162.0-$target" ]
[ -d "$standalone/releases/0.166.0-$target" ]
[ ! -e "$aqua/codex-0.162.0-darwin-arm64.tgz" ]
for v in 0.160.0 0.161.0 0.163.0 0.164.0 0.165.0 0.167.0 0.171.0 0.172.0 0.173.0; do
  [ -d "$standalone/releases/$v-$target" ]
  [ -d "$aqua/codex-$v-darwin-arm64.tgz" ]
done
echo '  - name: openai/codex@1.0.0' >"$HOME/.config/aqua/aqua.yaml"
out=$(prune_codex aqua "$aqua")
grep -Fq '現行版を確認できない' <<<"$out"
[ -d "$aqua/codex-0.171.0-darwin-arm64.tgz" ]
echo 'OK: disk-rebuildable'
