#!/usr/bin/env bash
set -eu

client=$1
native=$2
verified=$3
enrolled=$4
shift 4

root=$(git rev-parse --show-toplevel 2>/dev/null || true)
origin=$(git config --get remote.origin.url 2>/dev/null || true)
case "$origin" in
https://github.com/*) repo=${origin#https://github.com/} ;;
http://127.0.0.1:9300/*) repo=${origin#http://127.0.0.1:9300/} ;;
git@github.com:*) repo=${origin#git@github.com:} ;;
*) repo="" ;;
esac
case "$root" in
*/ghq/github.com/gh-intel/* | */ghq/github.com/sisaku-security/*) repo=${root##*/ghq/github.com/} ;;
esac
repo=${repo%.git}
prefix=$(git rev-parse --show-prefix 2>/dev/null || true)
managed=false
while IFS= read -r lock; do
  case "$lock" in "" | '#'*) continue ;; esac
  selected=${lock%package-lock.json}
  case "$repo/$prefix" in "$selected"*)
    managed=true
    break
    ;;
  esac
done <"$enrolled"
if [ "$managed" = false ]; then
  exec "$native" "$@"
fi
case "$client" in
npx)
  echo "Managed projects require installed executables from an approved lockfile." >&2
  exit 1
  ;;
esac
case "${1:-}" in
ci | install | i | clean-install | ic)
  if [ "$#" = 1 ]; then
    exec "$verified"
  fi
  ;;
run | run-script | test | t | start | stop | restart | ls | list | explain | --version | -v | --help | -h)
  exec "$native" "$@"
  ;;
esac
echo "Use npm ci with a committed SCA-approved lockfile for dependency installation." >&2
exit 1
