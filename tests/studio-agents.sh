#!/usr/bin/env bash
# mac-studio の観測が、3 回連続の異常で alert、2 回連続の正常で recovered になることと、script が store から動くことを確かめる
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
filter="$root/modules/programs/studio-agents/tail-monitor.jq"
last='{}'

# step <epoch> <T3 の状態> <期待する event>
step() {
  last=$(jq -ce --arg ts ok --arg http "$2" --arg peer ok --arg sleep ok --arg sleepcfg ok --arg air ok \
    --argjson now "$1" -f "$filter" <<<"$last")
  local got
  got=$(jq -r .checks.t3.event <<<"$last")
  [ "$got" = "$3" ] || {
    printf 'FAIL: at %s (%s) event is %s, want %s\n' "$1" "$2" "$got" "$3" >&2
    exit 1
  }
}
step 1000 ok healthy
step 1060 unreachable miss
step 1120 unreachable miss
step 1180 unreachable alert
step 1240 ok recovering
step 1300 ok recovered
step 1360 unknown unobserved
step 1420 unreachable miss
step 1480 unreachable miss
# 180 秒を超える空白は連続とみなさない
step 2000 unreachable miss

agents='homeConfigurations."hikae@mac-studio".config.launchd.agents'
for name in studio-t3-login studio-tail-monitor; do
  script=$(nix eval --raw "$root#$agents.$name.config.ProgramArguments" --apply 'a: builtins.elemAt a (builtins.length a - 1)')
  [[ $script == /nix/store/* ]] || {
    printf 'FAIL: %s runs %s outside the store\n' "$name" "$script" >&2
    exit 1
  }
done
[ "$(nix eval --json "$root#homeConfigurations.hikae.config.launchd.agents" --apply 'a: a ? omlx || a ? studio-tail-monitor')" = false ]
echo 'ok: studio agents run from the store and classify observations'
