#!/usr/bin/env bash
# T3 Code の settings.json への acpRegistry_areal マージが、既存設定やユーザー追加環境変数を保ちつつ
# commandPath / commandArgs / AQUA_* を固定し、symlink や不正 JSON で破壊しないことを確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
script="$root/modules/programs/t3code/merge-settings.ts"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

run_bun() {
  if command -v bun >/dev/null 2>&1; then
    bun --no-install "$@"
  else
    nix shell --inputs-from "$root" nixpkgs#bun --command bun --no-install "$@"
  fi
}

payload='{
  "instanceId": "acpRegistry_areal",
  "displayName": "AReaL",
  "commandPath": "/home/test/.local/share/aquaproj-aqua/bin/areal",
  "commandArgs": ["acp", "--append-system-prompt-file", "/home/test/.config/areal/AGENTS.md"],
  "environment": [
    {"name": "AQUA_GLOBAL_CONFIG", "value": "/home/test/.config/aqua/aqua.yaml", "sensitive": false},
    {"name": "AQUA_POLICY_CONFIG", "value": "/home/test/.config/aqua/aqua-policy.yaml", "sensitive": false}
  ]
}'

# 1. 新規作成
target="$tmp/new/settings.json"
run_bun "$script" "$target" "$payload"
jq -e '
  .providerInstances.acpRegistry_areal.driver == "acpRegistry"
  and .providerInstances.acpRegistry_areal.displayName == "AReaL"
  and .providerInstances.acpRegistry_areal.enabled == true
  and .providerInstances.acpRegistry_areal.config.source == "local"
  and .providerInstances.acpRegistry_areal.config.commandPath == "/home/test/.local/share/aquaproj-aqua/bin/areal"
  and .providerInstances.acpRegistry_areal.config.commandArgs == ["acp", "--append-system-prompt-file", "/home/test/.config/areal/AGENTS.md"]
  and (.providerInstances.acpRegistry_areal.environment | length) == 2
' "$target" >/dev/null

# 2. 既存のカスタマイズ・他プロバイダ・追加 env を保持しつつ command を更新
cat >"$target" <<'JSON'
{
  "fastWorktreeCheckout": true,
  "providerInstances": {
    "codex": {"driver": "codex", "enabled": true},
    "acpRegistry_areal": {
      "driver": "acpRegistry",
      "displayName": "Custom AReaL",
      "enabled": false,
      "usageAccess": "allowed",
      "config": {
        "source": "registry",
        "commandPath": "/old/path",
        "commandArgs": ["old"],
        "customModels": ["my-model"]
      },
      "environment": [
        {"name": "OPENAI_API_KEY", "value": "x", "sensitive": true},
        {"name": "AQUA_GLOBAL_CONFIG", "value": "/stale/aqua.yaml", "sensitive": false}
      ]
    }
  }
}
JSON
run_bun "$script" "$target" "$payload"
jq -e '
  .fastWorktreeCheckout == true
  and .providerInstances.codex.driver == "codex"
  and .providerInstances.acpRegistry_areal.displayName == "Custom AReaL"
  and .providerInstances.acpRegistry_areal.enabled == false
  and .providerInstances.acpRegistry_areal.config.source == "local"
  and .providerInstances.acpRegistry_areal.config.commandPath == "/home/test/.local/share/aquaproj-aqua/bin/areal"
  and .providerInstances.acpRegistry_areal.config.commandArgs == ["acp", "--append-system-prompt-file", "/home/test/.config/areal/AGENTS.md"]
  and .providerInstances.acpRegistry_areal.config.customModels == ["my-model"]
  and (.providerInstances.acpRegistry_areal.environment | map(select(.name == "OPENAI_API_KEY")) | length) == 1
  and (.providerInstances.acpRegistry_areal.environment | map(select(.name == "AQUA_GLOBAL_CONFIG")) | .[0].value) == "/home/test/.config/aqua/aqua.yaml"
' "$target" >/dev/null

# 3. 不正 JSON は上書きしない
printf '{bad json' >"$tmp/bad.json"
run_bun "$script" "$tmp/bad.json" "$payload" 2>/dev/null
[ "$(cat "$tmp/bad.json")" = '{bad json' ]

# 4. symlink は拒否
ln -s "$target" "$tmp/link.json"
if run_bun "$script" "$tmp/link.json" "$payload" 2>/dev/null; then
  echo "FAIL: symlink target was accepted" >&2
  exit 1
fi

echo "ok: t3code settings merge preserves user state and updates managed ACP provider"
