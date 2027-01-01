#!/usr/bin/env bash
# shellcheck disable=SC2016
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source_nix="$root/modules/programs/dotfiles-sync.nix"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cd "$root"

# 旧ジョブの Studio 出力は存在しない。Air のガードは全 activation step より先に走り、
# 生成した switch の先頭でも同じ検査を行う。Darwin の build は不要。
nix eval --impure --json --expr '
  let
    f = builtins.getFlake (toString ./.);
    activation = f.homeConfigurations.hikae.config.home.activation;
    guard = activation.requireMacBookAir;
  in
  assert !(f.homeConfigurations ? "hikae@mac-studio" || f.darwinConfigurations ? mac-studio);
  assert guard.before == builtins.filter (step: step != "requireMacBookAir") (builtins.attrNames activation);
  {
    guard = guard.data;
    switch = builtins.head (builtins.attrNames (builtins.getContext f.apps.aarch64-darwin.switch.program));
  }
' >"$tmp/air.json"
nix derivation show "$(jq -r .switch "$tmp/air.json")" |
  jq -e --slurpfile air "$tmp/air.json" '
    (.derivations // .)[] | (.structuredAttrs.text // .env.text // (.env.__json | fromjson | .text))
    | split("\n")[1:] | join("\n") | startswith("set -eu\n" + $air[0].guard)
  ' >/dev/null

mkdir -p "$tmp/home" "$tmp/metrics" "$tmp/bin"
cat >"$tmp/bin/scutil" <<'EOF'
#!/bin/sh
[ "$*" = "--get LocalHostName" ] || exit 2
printf '%s\n' "$SYNC_HOST"
exit "$SCUTIL_STATUS"
EOF
{
  echo '#!/usr/bin/env bash'
  jq -r .guard "$tmp/air.json" | sed 's|/usr/sbin/scutil|scutil|'
  echo 'echo activate >>"$SYNC_ACTIVATE_LOG"'
} >"$tmp/home/activate"
chmod +x "$tmp/bin/scutil" "$tmp/home/activate"
export PATH="$tmp/bin:$PATH"

awk '
  index($0, "head_before=$(cat") { active = 1 }
  active { print }
  active && index($0, "# 報告のみ") { exit }
' "$source_nix" | sed "s#\${metricsDir}#$tmp/metrics#g; s|/usr/sbin/scutil|scutil|" >"$tmp/body"
[ -s "$tmp/body" ]

# ~/dotfiles の checkout は sandbox から書けるので、sync は checkout の git を一切実行しない
if grep -Eq 'git (-C|fetch|pull|diff|symbolic-ref|merge)|cd "\$HOME/dotfiles"|"\.#' "$tmp/body"; then
  printf '%s\n' 'FAIL: dotfiles-sync reads the writable ~/dotfiles checkout' >&2
  exit 1
fi

sha=0123456789abcdef0123456789abcdef01234567

run_sync() {
  # if の条件式から呼んでも同期スクリプトの set -e を有効にする。
  SYNC_HOST=${4-MacBook-Air} SCUTIL_STATUS=${5-0} SYNC_ACTIVATE_LOG="$tmp/$1.activate.log" \
    bash -eu -s -- "$tmp" "$1" "$2" "$3" <<'EOF'
tmp=$1 name=$2 remote=$3 current=$4
git() {
  [ "$*" = "ls-remote https://github.com/HikaruEgashira/dotfiles refs/heads/main" ] || return 1
  printf '%s\trefs/heads/main\n' "$remote"
}
nix() {
  printf '%s\n' "$*" >>"$tmp/$name.nix.log"
  case "$*" in
    *'#darwinConfigurations.hikae.system') echo /nix/store/built-system ;;
    *'#homeConfigurations."hikae".activationPackage') echo "$tmp/home" ;;
    *) return 1 ;;
  esac
}
readlink() { echo "$current"; }
source "$tmp/body"
printf '%s' "$pending" >"$tmp/$name.pending"
EOF
}

run_sync ok "$sha" /nix/store/built-system
grep -Fq "github:HikaruEgashira/dotfiles/$sha#darwinConfigurations.hikae.system" "$tmp/ok.nix.log"
grep -Fq "github:HikaruEgashira/dotfiles/$sha#homeConfigurations.\"hikae\".activationPackage" "$tmp/ok.nix.log"
[ "$(grep -c '^' "$tmp/ok.activate.log")" -eq 1 ]
[ "$(cat "$tmp/ok.pending")" = no ]
[ "$(cat "$tmp/metrics/applied")" = "$sha" ]

run_sync stale "$sha" /nix/store/old-system macbook-air
[ "$(cat "$tmp/stale.pending")" = yes ]

run_sync noorigin "" /nix/store/built-system | grep -q 'skip: cannot resolve origin main'
[ ! -e "$tmp/noorigin.nix.log" ]

# 旧ジョブが残った Studio は最初の build で停止し、Air の出力にフォールバックしない。
echo unchanged >"$tmp/metrics/applied"
if run_sync studio "$sha" /nix/store/old-system Mac-Studio; then exit 1; fi
grep -Fq '#darwinConfigurations.mac-studio.system' "$tmp/studio.nix.log"
[ "$(wc -l <"$tmp/studio.nix.log")" -eq 1 ]
[ ! -e "$tmp/studio.activate.log" ]
if SYNC_HOST=Mac-Studio SCUTIL_STATUS=0 SYNC_ACTIVATE_LOG="$tmp/direct.log" "$tmp/home/activate" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'HikaruEgashira/mac-studio' "$tmp/err"
[ ! -e "$tmp/direct.log" ]

# 旧ジョブが Air の出力を選んでも、名前が一致しない場合や取得失敗時は適用できない。
for host in mac-studio MacBook-Air-2 unexpected '' MacBook-Air; do
  status=0
  if [ "$host" = MacBook-Air ]; then status=1; fi
  if run_sync blocked "$sha" /nix/store/old-system "$host" "$status" 2>"$tmp/err"; then
    echo "FAIL: dotfiles-sync accepted host '$host'" >&2
    exit 1
  fi
  grep -Fq 'HikaruEgashira/mac-studio' "$tmp/err"
  [ ! -e "$tmp/blocked.activate.log" ]
done
[ "$(cat "$tmp/metrics/applied")" = unchanged ]

printf '%s\n' 'ok: dotfiles-sync builds the pinned origin main commit and never the local checkout'
