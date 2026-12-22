#!/usr/bin/env bash
set -euo pipefail
source=$1
target=$2

if [ -f "$target" ] && [ ! -L "$target" ] && cmp -s "$source" "$target"; then
  exit 0
fi
mkdir -p "$(dirname "$target")"
tmp=$(mktemp "$target.XXXXXX")
trap 'rm -f "$tmp"' EXIT
cat "$source" >"$tmp"
chmod 444 "$tmp"
mv -f "$tmp" "$target"
