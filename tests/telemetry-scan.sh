#!/usr/bin/env bash
# usage: telemetry-scan.sh [<bun> <telemetry-scan.ts> <telemetry-ledger.json>]
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
runtime=${1:-bun} scan=${2:-$root/scripts/telemetry-scan.ts} ledger=${3:-$root/lib/telemetry-ledger.json}
work=$(mktemp -d)
export XDG_CACHE_HOME="$work/cache"
mkdir -p "$work/bin"

fixture="$work/bin/newtool"
{
  head -c 70000 /dev/zero | tr '\0' 'x'
  printf 'NEWTOOL_TELEMETRY_ENABLED https://ingest.newtool.example/v1 https://docs.sentry.io/x'
} >"$fixture"
chmod +x "$fixture"

echo '{"tools":{}}' >"$work/empty.json"
if "$runtime" --no-install "$scan" "$work/empty.json" "$work/bin" 2>"$work/err"; then
  echo "FAIL: an unclassified tool passed" >&2
  exit 1
fi
grep -q 'unclassified newtool' "$work/err"
grep -q 'env   NEWTOOL_TELEMETRY_ENABLED' "$work/err"
grep -q 'host  ingest.newtool.example' "$work/err"
if grep -q 'docs.sentry.io' "$work/err"; then
  echo "FAIL: documentation hosts must be ignored" >&2
  exit 1
fi

"$runtime" --no-install "$scan" "$work/empty.json" --warn "$work/bin" 2>/dev/null

echo '{"tools":{"newtool":{"status":"none","via":"fixture"}}}' >"$work/known.json"
"$runtime" --no-install "$scan" "$work/known.json" "$work/bin" >/dev/null

# 台帳の形: status は 3 値、blocked は遮断先を持つ (他 entry 参照なら via で明示)、domain は hostname
"$runtime" --no-install - "$ledger" <<'JS'
import assert from "node:assert/strict"
const {tools}=await Bun.file(process.argv[2]).json()
const host=/^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$/
for(const [name,t] of Object.entries(tools)){
  assert(["disabled","blocked","none"].includes(t.status) && t.via,name)
  for(const d of t.domains??[]) assert.match(d,host,name)
  if(t.status==="blocked") assert(t.domains?.length || t.via.includes("covered by"),name)
}
JS
echo "telemetry-scan: ok"
