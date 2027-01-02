#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" TMPDIR="$tmp" PATH="$tmp/bin:$PATH"
mkdir -p "$HOME" "$tmp/bin" "$tmp/outside"
cat >"$tmp/bin/aws" <<'SH'
#!/bin/sh
set -eu
touch "$TMPDIR/aws-called"
case "$1 $2" in
'sts get-caller-identity') ;;
's3 cp')
  if [ "$4" = - ]; then
    case "$MODE" in
    corrupt) printf bad ;;
    read-error) exit 1 ;;
    changed) echo updated >"$HOME/file"; cat "$TMPDIR/object" ;;
    new-file) echo new >"$HOME/dir/new"; cat "$TMPDIR/object" ;;
    *) cat "$TMPDIR/object" ;;
    esac
  else
    case "$4" in s3://test-archive/*) ;; *) exit 1 ;; esac
    [ "$MODE" != upload-error ] || exit 1
    cat "$3" >"$TMPDIR/object"
  fi ;;
's3api head-object')
  size=$(wc -c <"$TMPDIR/object" | tr -d ' ')
  sha=$(shasum -a 256 <"$TMPDIR/object" | cut -d' ' -f1)
  case "$MODE" in
  size) size=0 ;;
  sha) sha=wrong ;;
  head-error) exit 1 ;;
  esac
  printf '%s\t%s\n' "$size" "$sha" ;;
*) exit 1 ;;
esac
SH
chmod +x "$tmp/bin/aws"
archive() { bash "$root/scripts/disk-maintenance.sh" --archive "$1"; }
export MODE=ok
echo original >"$HOME/file"
unset ARCHIVE_BUCKET
for bucket in unset '' hikae-archive-951872725222 hikae-archive-951872725222/prefix; do
  if [ "$bucket" != unset ]; then export ARCHIVE_BUCKET="$bucket"; fi
  if archive "$HOME/file" 2>"$tmp/error"; then exit 1; fi
  grep -q ARCHIVE_BUCKET "$tmp/error"
  [ ! -e "$tmp/aws-called" ]
  [ "$(cat "$HOME/file")" = original ]
done
export ARCHIVE_BUCKET=test-archive
for MODE in upload-error head-error size sha corrupt read-error changed; do
  echo original >"$HOME/file"
  if archive "$HOME/file"; then exit 1; fi
  [ -s "$HOME/file" ]
done
[ "$(cat "$HOME/file")" = updated ]
MODE=ok
ln -s "$tmp/outside" "$HOME/link"
echo unique >"$tmp/outside/data"
for path in "$HOME/link" "$HOME/link/data" "$HOME/." "$HOME/.."; do
  if archive "$path"; then exit 1; fi
done
[ "$(cat "$tmp/outside/data")" = unique ]
archive "$HOME/file"
[ ! -e "$HOME/file" ]
[ "$(cat "$tmp/object")" = updated ]
mkdir "$HOME/dir"
echo original >"$HOME/dir/data"
MODE=new-file
if archive "$HOME/dir"; then exit 1; fi
[ "$(cat "$HOME/dir/new")" = new ]
MODE=ok
archive "$HOME/dir"
[ ! -e "$HOME/dir" ]
[ "$(zstd -dc "$tmp/object" | tar -xOf - dir/new)" = new ]
echo "OK: archive recovery"
