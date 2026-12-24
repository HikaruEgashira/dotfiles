#!/usr/bin/env bash
# packages の有無にかかわらず更新ジョブが成功し、利用者の設定と固定版を保つことを確かめる
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

mkdir "$tmp/bin"
cat >"$tmp/bin/pi" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "update --extensions" ] && [ "$NPM_CONFIG_IGNORE_SCRIPTS" = true ]
STUB
cat >"$tmp/bin/npm" <<'STUB'
#!/usr/bin/env bash
set -eu
[ "$1" = install ] && [ "$2" = --ignore-scripts ] && [ "$NPM_CONFIG_IGNORE_SCRIPTS" = true ]
shift 2
specs=()
while [ "$1" != --prefix ]; do
  specs+=("$1")
  shift
done
for spec in "${specs[@]}"; do
  dir="$2/node_modules/${spec%@*}"
  mkdir -p "$dir"
  printf '{"version":"%s"}\n' "${spec##*@}" >"$dir/package.json"
done
STUB
chmod +x "$tmp/bin/pi" "$tmp/bin/npm"

check() {
  local name=$1 input=$2 expected=$3
  printf '%s\n' "$input" >"$tmp/settings.json"
  PATH="$tmp/bin:$PATH" bash "$root/modules/programs/harness/pi/extensions-update.sh" \
    "$tmp/settings.json" "$tmp/npm" '@scope/declared@1.2.3' 'plain@4.5.6' >"$tmp/out" ||
    fail "$name: job exited with $?"
  jq -e --argjson expected "$expected" '. == $expected' "$tmp/settings.json" >/dev/null ||
    fail "$name: $(cat "$tmp/settings.json")"
  grep -qxF '@scope/declared pinned to 1.2.3' "$tmp/out" || fail "$name: scoped pin not logged"
  grep -qxF 'plain pinned to 4.5.6' "$tmp/out" || fail "$name: plain pin not logged"
}

check "packages missing" '{"theme":"dark"}' '{"theme":"dark"}'
check "packages null" '{"packages":null}' '{"packages":null}'
check "packages empty" '{"packages":[]}' '{"packages":[]}'
check "declared and user packages" \
  '{"theme":"dark","packages":["npm:@scope/declared@1.0.0","npm:plain","npm:plain-extra@9.0.0","git:github.com/o/r@abc",{"source":"npm:user","skills":[]}]}' \
  '{"theme":"dark","packages":["npm:@scope/declared@1.2.3","npm:plain@4.5.6","npm:plain-extra@9.0.0","git:github.com/o/r@abc",{"source":"npm:user","skills":[]}]}'

echo "pi-extensions-update: ok"
