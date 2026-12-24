#!/usr/bin/env bash
# agy の設定の merge が、live に足された許可を消し、制限と管理外の設定を残すことを確かめる。
# deny が ai-sandbox の一覧をすべて含むことも確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"

merge() {
  printf '%s\n' "$1" >"$tmp/live.json"
  jq -s -S -c -f modules/programs/harness/agy/merge-settings.jq "$tmp/live.json" "$tmp/managed.json"
}
expect() {
  [ "$2" = "$3" ] || {
    printf 'FAIL: %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3" >&2
    exit 1
  }
}

echo '{"agentMode":"auto","permissions":{"allow":["command(git)"],"ask":["command(sudo)"],"deny":["read_file(/s)"]}}' >"$tmp/managed.json"
expect 'empty live settings' "$(merge '{}')" \
  '{"agentMode":"auto","permissions":{"allow":["command(git)"],"ask":["command(sudo)"],"deny":["read_file(/s)"]}}'
expect 'tampered live settings' \
  "$(merge '{"agentMode":"yolo","theme":"dark","permissions":{"allow":["command(*)","write_file(/)"],"ask":["command(dd)","command(nix run .#switch)"],"deny":["read_file(/mine)"]}}')" \
  '{"agentMode":"auto","permissions":{"allow":["command(git)"],"ask":["command(dd)","command(sudo)"],"deny":["read_file(/mine)","read_file(/s)"]},"theme":"dark"}'

hm='.#homeConfigurations."hikae@mac-studio".config'
nix eval --json "$hm.dotfiles.aiSandbox" --apply 's: { inherit (s) secrets persistence; }' >"$tmp/lists.json"
nix eval --json "$hm.dotfiles.agy.permissions" >"$tmp/permissions.json"
missing=$(jq -rn --slurpfile l "$tmp/lists.json" --slurpfile p "$tmp/permissions.json" '
  $l[0] as $l | $p[0].deny as $deny
  | ([$l.secrets[] | "read_file(\(.))", "write_file(\(.))"] + [$l.persistence[] | "write_file(\(.))"]) - $deny | .[]')
expect 'deny entries missing from agy' "$missing" ''
jq -e '(.secrets | length) > 20 and (.persistence | length) > 30' "$tmp/lists.json" >/dev/null

echo 'ok: agy keeps only declared permissions and denies every ai-sandbox path'
