#!/usr/bin/env bash
# fleetd の撤去が対象だけを消し、2 回目は何もせず、消し残しを失敗として返すことを固定する
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
script="$root/modules/darwin/fleet-retire.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export CALLS="$tmp/calls"
fail() {
  echo "FAIL: $*" >&2
  exit 1
}

mkdir -p "$tmp/bin"
cat >"$tmp/bin/launchctl" <<'EOF'
#!/bin/sh
echo "launchctl $*" >>"$CALLS"
[ "$1" = print ] && [ "${T_LOADED:-no}" = no ] && exit 113
exit 0
EOF
cat >"$tmp/bin/profiles" <<'EOF'
#!/bin/sh
echo "profiles $*" >>"$CALLS"
[ "$1" = status ] && echo "MDM enrollment: ${T_MDM:-No}"
exit 0
EOF
for c in pkill pkgutil; do
  # shellcheck disable=SC2016 # stub の中で展開させる
  printf '#!/bin/sh\necho "%s $*" >>"$CALLS"\nexit 1\n' "$c" >"$tmp/bin/$c"
done
chmod +x "$tmp/bin/"*

seed() {
  rm -rf "$tmp/mac"
  mkdir -p "$tmp/mac/Library/LaunchDaemons" "$tmp/mac/opt/orbit/bin" "$tmp/mac/opt/keep" "$tmp/mac/usr/local/bin" \
    "$tmp/mac/var/log/orbit" "$tmp/mac/var/db"
  touch "$tmp/mac/Library/LaunchDaemons/com.fleetdm.orbit.plist" "$tmp/mac/Library/LaunchDaemons/keep.plist" \
    "$tmp/mac/var/db/dotfiles.plist" "$tmp/mac/var/log/fleet-enroll.log"
  ln -s /nonexistent/orbit "$tmp/mac/usr/local/bin/orbit"
  : >"$CALLS"
}
run() { PATH="$tmp/bin:$PATH" bash "$script" "$tmp/mac" 2>"$tmp/err"; }

seed
run || fail "retire failed: $(cat "$tmp/err")"
[ "$(cd "$tmp/mac" && find . -type f -o -type l)" = ./Library/LaunchDaemons/keep.plist ] || fail "wrong files removed"
[ -d "$tmp/mac/opt/keep" ] || fail "removed an unrelated directory"
grep -qx 'launchctl bootout system/com.fleetdm.orbit' "$CALLS" || fail "the daemon was not stopped"
grep -qx 'pkgutil --forget com.fleetdm.orbit.base.pkg' "$CALLS" || fail "the receipt was not forgotten"
! grep -q 'profiles remove' "$CALLS" || fail "removed a profile from a Mac without MDM"

: >"$CALLS"
run || fail "the second run failed"
[ ! -s "$CALLS" ] || fail "the second run did something: $(cat "$CALLS")"

seed
T_MDM=Yes run || fail "retire with MDM failed"
grep -qx 'profiles remove -identifier com.fleetdm.fleet.mdm.apple' "$CALLS" || fail "the Fleet MDM profile stays"

seed
if T_LOADED=yes run; then fail "accepted a daemon that is still loaded"; fi

grep -Fq './fleet-retire.sh' "$root/modules/darwin/fleet-retire.nix"
for host in mac-studio macbook-air; do
  grep -Fq '../../modules/darwin/fleet-retire.nix' "$root/hosts/$host/default.nix" || fail "$host does not retire fleetd"
done
echo 'ok: fleetd is removed once, completely, and only it'
