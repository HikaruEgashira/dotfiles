#!/usr/bin/env bash
set -eu

client=$1
native=$2
verified=$3
shift 3

root=$(git rev-parse --show-toplevel 2>/dev/null || true)
origin=$(git config --get remote.origin.url 2>/dev/null || true)
case "$root/" in
  */ghq/github.com/gh-intel/*|*/ghq/github.com/sisaku-security/*) managed=true ;;
  *) managed=false ;;
esac
case "$origin" in
  https://github.com/gh-intel/*|https://github.com/sisaku-security/*|http://127.0.0.1:9300/gh-intel/*|http://127.0.0.1:9300/sisaku-security/*|git@github.com:gh-intel/*|git@github.com:sisaku-security/*) managed=true ;;
esac
if [ "$managed" = false ]; then
  exec "$native" "$@"
fi
case "$client" in
  npx) echo "Managed projects require installed executables from an approved lockfile." >&2; exit 1 ;;
esac
case "${1:-}" in
  ci|install|i|clean-install|ic)
    if [ "$#" = 1 ]; then
      exec "$verified"
    fi
    ;;
  run|run-script|test|t|start|stop|restart|ls|list|explain|--version|-v|--help|-h)
    exec "$native" "$@"
    ;;
esac
echo "Use npm ci with a committed SCA-approved lockfile for dependency installation." >&2
exit 1
