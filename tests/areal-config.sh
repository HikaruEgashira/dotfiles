#!/usr/bin/env bash
# AReaL config.toml への oMLX 設定マージが既存プロバイダと明示デフォルトを保ちつつ
# omlx エントリを適用し、symlink を拒否することを確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
script="$root/modules/programs/harness/areal/merge-config.ts"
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
  "endpoint": "http://127.0.0.1:18372/v1/chat/completions",
  "model": "ds4f",
  "displayName": "DeepSeek V4.1 Flash 1214 (ds4f)",
  "contextWindow": 307200,
  "maxOutputTokens": 16384,
  "reasoning": true
}'

# 1. 新規作成
target="$tmp/areal/config.toml"
run_bun "$script" "$target" "$payload"
run_bun -e '
import * as fs from "node:fs";
const doc = Bun.TOML.parse(fs.readFileSync(process.argv[1]!, "utf8")) as any;
if (doc.schema_version !== 2) throw new Error("schema_version");
if (doc.model.provider !== "omlx" || doc.model.name !== "ds4f") throw new Error("default model");
const omlx = doc.model.providers.omlx;
if (omlx.endpoint !== "http://127.0.0.1:18372/v1/chat/completions") throw new Error("endpoint");
if (omlx.models[0].id !== "ds4f") throw new Error("model id");
if (JSON.stringify(omlx.models[0].capabilities.reasoning_effort_options) !== JSON.stringify(["low", "medium", "high"])) {
  throw new Error("reasoning options");
}
' "$target"

# 2. 既存プロバイダと明示選択デフォルトを保持
cat >"$target" <<'TOML'
schema_version = 2

[model]
provider = "company"
name = "gpt-5"

[model.providers.company]
name = "Company"
protocol = "chat-completions"
endpoint = "https://gateway.example.com/v1/chat/completions"
TOML
run_bun "$script" "$target" "$payload"
run_bun -e '
import * as fs from "node:fs";
const doc = Bun.TOML.parse(fs.readFileSync(process.argv[1]!, "utf8")) as any;
if (doc.model.provider !== "company" || doc.model.name !== "gpt-5") throw new Error("preserved default");
if (doc.model.providers.company.name !== "Company") throw new Error("preserved company");
if (doc.model.providers.omlx.models[0].id !== "ds4f") throw new Error("merged omlx");
' "$target"

# 3. symlink は拒否
ln -s "$target" "$tmp/link.toml"
if run_bun "$script" "$tmp/link.toml" "$payload" 2>/dev/null; then
  echo "FAIL: symlink target was accepted" >&2
  exit 1
fi

echo "ok: areal config merge (bun) preserves existing providers and writes valid omlx config"
