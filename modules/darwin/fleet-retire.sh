#!/bin/bash
# Fleet の端末側 (fleetd) を外す。対象は公式の手順 https://fleetdm.com/guides/how-to-uninstall-fleetd と同じで、
# Fleet の適用 script と登録 job が残したファイルも消す。引数はテスト用の root の接頭辞
set -euo pipefail

root="${1:-}"
paths=(
  "$root/Library/LaunchDaemons/com.fleetdm.orbit.plist"
  "$root/opt/orbit"
  "$root/usr/local/bin/orbit"
  "$root/var/lib/orbit"
  "$root/var/log/orbit"
  "$root/var/log/fleet-enroll.log"
  "$root/var/db/dotfiles.plist"
)

remaining() {
  local p
  for p in "${paths[@]}"; do
    if [ -e "$p" ] || [ -L "$p" ]; then echo "$p"; fi
  done
}

[ -n "$(remaining)" ] || exit 0

launchctl bootout system/com.fleetdm.orbit 2>/dev/null || true
pkill fleet-desktop || true
case "$(profiles status -type enrollment 2>/dev/null || true)" in
*"MDM enrollment: Yes"*) profiles remove -identifier com.fleetdm.fleet.mdm.apple || true ;;
esac
rm -rf "${paths[@]}" || true
pkgutil --forget com.fleetdm.orbit.base.pkg >/dev/null 2>&1 || true

left=$(remaining)
if [ -n "$left" ]; then
  echo "fleet-retire: could not remove: ${left//$'\n'/ }" >&2
  exit 1
fi
if launchctl print system/com.fleetdm.orbit >/dev/null 2>&1; then
  echo "fleet-retire: com.fleetdm.orbit is still loaded" >&2
  exit 1
fi
echo "fleet-retire: removed fleetd" >&2
