#!/usr/bin/env bash
# gh wrapper が hikaevi の token を使う条件を、発行と gh 本体を置き換えて確かめる。
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"

secret=minted-secret-value
hikaevi="$tmp/hikaevi"
mkdir -p "$hikaevi/scripts" "$tmp/bin" "$tmp/repo"
touch "$hikaevi/scripts/local-token.ts"
git -C "$tmp/repo" init -q

cat >"$tmp/bin/bun" <<'MOCK'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$PWD" "${HIKAEVI_CONFIG:-}" "$*" >>"$MOCK_DIR/mint.log"
case "$MINT" in
ok) printf '%s' "$SECRET" ;;
empty) ;;
fail)
  printf '%s' "$SECRET"
  printf 'broker error %s\n' "$SECRET" >&2
  exit 1
  ;;
esac
MOCK
cat >"$tmp/bin/gh" <<'MOCK'
#!/usr/bin/env bash
case "${GH_TOKEN-unset}" in
unset) auth=personal ;;
"$SECRET") auth=minted ;;
explicit) auth=explicit ;;
*) auth=unexpected ;;
esac
printf '%s\n' "$auth" >"$MOCK_DIR/auth"
printf '%s\n' "$*" >"$MOCK_DIR/args"
MOCK
chmod +x "$tmp/bin/bun" "$tmp/bin/gh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

render() {
  nix eval --raw ".#$1.home.file.\".config/ai-sandbox/bin/gh\".source.text" >"$tmp/raw"
  sed -E \
    -e "s|^real=.*|real=$tmp/bin/gh|" \
    -e "s|^bun=.*|bun=$tmp/bin/bun|" \
    -e "s|^hikaevi=.*|hikaevi=$hikaevi|" \
    "$tmp/raw" >"$2"
  for line in "real=$tmp/bin/gh" "bun=$tmp/bin/bun" "hikaevi=$hikaevi"; do
    grep -Fxq "$line" "$2" || fail "$1: could not replace ${line%%=*}"
  done
}

# expect <説明> <認証> <発行する owner、発行しないなら -> <origin、無ければ -> [gh の引数...]
expect() {
  local name=$1 auth=$2 owner=$3 origin=$4 want="" got
  shift 4
  rm -f "$tmp/mint.log" "$tmp/auth" "$tmp/args"
  git -C "$tmp/repo" config --unset-all remote.origin.url || true
  [ "$origin" = - ] || git -C "$tmp/repo" config remote.origin.url "$origin"
  (
    cd "$tmp/repo"
    unset GH_TOKEN GITHUB_TOKEN LEDGER_AGENT CLAUDE_CODE_SESSION_ID HIKAEVI_CONFIG
    [ -z "${token:-}" ] || export GH_TOKEN="$token"
    # 端末の insteadOf に左右されず、与えた remote をそのまま読ませる
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 MOCK_DIR="$tmp" SECRET="$secret" MINT="${mint:-ok}" \
      bash "${script:-$tmp/dev}" "$@"
  ) >"$tmp/output" 2>&1 || fail "$name: wrapper exited non-zero"
  [ "$owner" = - ] || want="$hikaevi|config.hikaevi.json|--no-install scripts/local-token.ts $owner"
  got=$(cat "$tmp/mint.log" 2>/dev/null || true)
  [ "$got" = "$want" ] || fail "$name: mint call was '$got', want '$want'"
  got=$(cat "$tmp/auth")
  [ "$got" = "$auth" ] || fail "$name: auth was $got, want $auth"
  [ "$(cat "$tmp/args")" = "$*" ] || fail "$name: arguments changed"
  ! grep -Fq "$secret" "$tmp/output" "$tmp/args" || fail "$name: token leaked"
}

studio='homeConfigurations."hikae@mac-studio".config'
render "$studio" "$tmp/dev"
render homeConfigurations.hikae.config "$tmp/readonly"
gypxy=$(nix eval --raw ".#$studio.programs.gypxy.url")
gh=https://github.com

for owner in HikaruEgashira plenoai; do
  for origin in "$gh/$owner/x.git" "https://user@github.com/$owner/x" "git@github.com:$owner/x.git" \
    "ssh://git@github.com/$owner/x.git" "$gypxy/$owner/x.git"; do
    expect "origin $origin" minted "$owner" "$origin" pr list
  done
done

for origin in - "$gh/other/x.git" "$gypxy/other/x.git" "$gypxy/gh-intel/x.git" \
  "https://example.com/HikaruEgashira/x.git" "https://example.com/github.com/HikaruEgashira/x.git" \
  "https://notgithub.com/HikaruEgashira/x.git" "http://127.0.0.1:9301/HikaruEgashira/x.git" \
  "https://example.com/$gypxy/HikaruEgashira/x.git" "https://example.com/a@github.com/HikaruEgashira/x.git"; do
  expect "origin $origin" personal - "$origin" pr list
done

mine="$gypxy/HikaruEgashira/x.git"
for repo in plenoai/y github.com/plenoai/y "$gh/plenoai/y" git@github.com:plenoai/y.git; do
  expect "-R $repo" minted plenoai "$mine" pr list -R "$repo"
  expect "-R$repo" minted plenoai "$mine" pr list "-R$repo"
  expect "--repo $repo" minted plenoai "$mine" pr list --repo "$repo"
  expect "--repo=$repo" minted plenoai "$mine" pr list "--repo=$repo"
done
for repo in other/y ghe.example.com/HikaruEgashira/y https://ghe.example.com/HikaruEgashira/y; do
  expect "-R $repo" personal - "$mine" pr list -R "$repo"
  expect "--repo=$repo" personal - "$mine" pr list "--repo=$repo"
done

token=explicit expect "explicit GH_TOKEN" explicit - "$mine" pr list
mint=fail expect "mint failure" personal HikaruEgashira "$mine" pr list
mint=empty expect "empty mint output" personal HikaruEgashira "$mine" pr list
script="$tmp/readonly" expect "read-only host" personal - "$mine" pr list
script="$tmp/readonly" expect "read-only host with -R" personal - "$mine" pr list -R plenoai/y
rm "$hikaevi/scripts/local-token.ts"
expect "missing entry" personal - "$mine" pr list

echo "ok: gh wrapper mints only for allowed owners on github.com and $gypxy"
