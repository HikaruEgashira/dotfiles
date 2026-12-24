#!/usr/bin/env bash
# Claude Code の sandbox は target の変わった link を消すため、~/.claude/CLAUDE.md が通常ファイルで置かれることを固定する (#407)
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
install="$root/modules/programs/harness/claude/install-instructions.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
target="$tmp/home/.claude/CLAUDE.md"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}
assert_installed() {
  [ -f "$target" ] && [ ! -L "$target" ] || fail "$1: not a regular file"
  cmp -s "$2" "$target" || fail "$1: content differs"
  [ "$(find "$tmp/home/.claude" -type f | wc -l)" -eq 1 ] || fail "$1: temporary file left behind"
}

printf 'one\n' >"$tmp/v1"
printf 'two\n' >"$tmp/v2"

bash "$install" "$tmp/v1" "$target"
assert_installed 'missing target' "$tmp/v1"
bash "$install" "$tmp/v2" "$target"
assert_installed 'read-only older copy' "$tmp/v2"

rm -f "$target"
ln -s "$tmp/v1" "$target"
bash "$install" "$tmp/v2" "$target"
assert_installed 'link from an older generation' "$tmp/v2"
[ "$(cat "$tmp/v1")" = one ] || fail 'wrote through the link'

if grep -Fq 'rel = ".claude/CLAUDE.md"' "$root/modules/programs/harness/claude.nix"; then
  fail '.claude/CLAUDE.md is a Home Manager link again'
fi

# managed の写しと除外は組で要る。除外だけだと指示が届かず、写しだけだと二重に読まれる
managed="$root/modules/darwin/claude-code.nix"
# shellcheck disable=SC2016
grep -Fq '${../programs/harness/AGENTS.md} "${dir}/CLAUDE.md"' "$managed" || fail 'managed CLAUDE.md is not installed'
grep -Fq '/.claude/CLAUDE.md" ];' "$managed" || fail 'the user copy is not excluded'

# wrapper の --settings だけだと、直接起動する T3 Code に auto mode の規則が届かない
grep -Fq 'autoMode = builtins.fromJSON (builtins.readFile ../programs/harness/claude/auto-mode.json);' "$managed" || fail 'managed autoMode is not installed'
jq -e '[.environment, .allow, .soft_deny] | all(index("$defaults") != null)' "$root/modules/programs/harness/claude/auto-mode.json" >/dev/null || fail 'auto-mode.json drops the built-in rules'

printf '%s\n' 'ok: Claude instructions are regular files that survive sandbox cleanup'
