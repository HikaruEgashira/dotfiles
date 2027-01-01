#!/usr/bin/env bash
# AReaL config.toml への oMLX 設定マージが既存プロバイダと明示デフォルトを保ちつつ
# omlx エントリを適用し、symlink を拒否することを確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
script="$root/modules/programs/harness/areal/merge-config.py"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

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
python3 -I "$script" "$target" "$payload"
python3 - "$target" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as f:
    doc = tomllib.load(f)
assert doc["schema_version"] == 2
assert doc["model"]["provider"] == "omlx"
assert doc["model"]["name"] == "ds4f"
omlx = doc["model"]["providers"]["omlx"]
assert omlx["endpoint"] == "http://127.0.0.1:18372/v1/chat/completions"
assert omlx["models"][0]["id"] == "ds4f"
assert omlx["models"][0]["capabilities"]["reasoning_effort_options"] == ["low", "medium", "high"]
PY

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
python3 -I "$script" "$target" "$payload"
python3 - "$target" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as f:
    doc = tomllib.load(f)
assert doc["model"]["provider"] == "company"
assert doc["model"]["name"] == "gpt-5"
assert doc["model"]["providers"]["company"]["name"] == "Company"
assert doc["model"]["providers"]["omlx"]["models"][0]["id"] == "ds4f"
PY

# 3. symlink は拒否
ln -s "$target" "$tmp/link.toml"
if python3 -I "$script" "$tmp/link.toml" "$payload" 2>/dev/null; then
  echo "FAIL: symlink target was accepted" >&2
  exit 1
fi

echo "ok: areal config merge preserves existing providers and writes valid omlx config"
