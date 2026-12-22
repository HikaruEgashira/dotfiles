#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp"
trash="$HOME/.Trash"
mkdir "$trash"
eval "$(sed -n '/^trash_added_at() {/,/^step_podman() {/{ /^step_podman/!p; }' "$root/scripts/disk-maintenance.sh")"
TRASH_AGE_DAYS=7
export EMPTY_TRASH=1
export DRY_RUN=0

touch -t 202001010000 "$HOME/recent"
mv "$HOME/recent" "$trash/"
step_trash
[ -f "$trash/recent" ] || {
  echo "FAIL: 捨てた直後の古いファイルを削除した" >&2
  exit 1
}

now=$(date +%s)
boundary=$((now - TRASH_AGE_DAYS * 86400))
date() { echo "$now"; }
trash_added_at() {
  case "${1##*/}" in
  recent) echo "$now" ;;
  just-before) echo "$((boundary + 1))" ;;
  unknown) return 1 ;;
  empty) echo '' ;;
  invalid) echo 'invalid' ;;
  zero) echo 0 ;;
  future) echo "$((now + 1))" ;;
  *) echo "$boundary" ;;
  esac
}
for item in just-before unknown empty invalid zero future; do
  touch -t 202001010000 "$trash/$item"
done
old="$trash/"$'old file\nwith newline'
touch "$old"
mkdir "$trash/folder"
touch "$trash/folder/data"
ln -s "$trash/folder" "$trash/link"
ln "$HOME/.Trash/recent" "$trash/hardlink"
DRY_RUN=1
out=$(step_trash)
grep -Fq '[dry-run] ~/.Trash (2 items)' <<<"$out"
[ -f "$old" ] && [ -f "$trash/folder/data" ] || exit 1
DRY_RUN=0
EMPTY_TRASH=0
out=$(step_trash)
grep -Fq -- "--empty-trash" <<<"$out"
[ -f "$old" ] && [ -f "$trash/folder/data" ] || exit 1
EMPTY_TRASH=1
step_trash
[ ! -e "$old" ] && [ ! -e "$trash/folder" ] || exit 1
for item in recent just-before unknown empty invalid zero future hardlink; do
  [ -f "$trash/$item" ] || {
    echo "FAIL: $item を削除した" >&2
    exit 1
  }
done
[ -L "$trash/link" ]
mv "$trash" "$HOME/other"
ln -s "$HOME/other" "$trash"
touch "$HOME/other/outside"
step_trash
[ -f "$HOME/other/outside" ]
echo "OK: trash-age"
