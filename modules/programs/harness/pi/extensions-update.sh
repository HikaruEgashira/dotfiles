# shellcheck shell=bash
set -eu

settings=$1
npm_root=$2
shift 2

# pin 済み git ref をその sha へ reset するだけ（追従はしない）
pi update --extensions

npm install "$@" --prefix "$npm_root" --save-exact --legacy-peer-deps >/dev/null

for spec in "$@"; do
  pkg=${spec%@*}
  version=$(jq -r .version "$npm_root/node_modules/$pkg/package.json")
  tmp=$(mktemp)
  # packages が無い端末は extension を選んでいないので、登録を足さずそのまま残す
  jq --arg src "npm:$pkg" --arg pin "npm:$pkg@$version" \
    'if .packages == null then . else .packages |= map(if type == "string" and (. == $src or startswith($src + "@")) then $pin else . end) end' \
    "$settings" >"$tmp"
  mv "$tmp" "$settings"
  echo "$pkg pinned to $version"
done
