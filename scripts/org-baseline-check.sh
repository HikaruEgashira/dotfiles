#!/usr/bin/env bash
# 個人データや秘密を一切収集せず、端末の組織ベースライン準拠状態だけを最小 JSON で出力する
set -euo pipefail

expected_sha=""
max_lock_grace="${ORG_BASELINE_MAX_LOCK_GRACE:-5}"
max_update_days="${ORG_BASELINE_MAX_UPDATE_DAYS:-14}"
now_epoch="${ORG_BASELINE_NOW_EPOCH:-$(date -u +%s)}"

while [ "$#" -gt 0 ]; do
  case "$1" in
  --expected-sha)
    expected_sha="${2:?--expected-sha requires a 40-hex commit SHA}"
    shift 2
    ;;
  *)
    echo "usage: $0 [--expected-sha <40-hex-sha>]" >&2
    exit 2
    ;;
  esac
done

os_name="${ORG_BASELINE_OS:-$(uname -s)}"
orbit_dir="${ORBIT_DIR:-/opt/orbit}"
enrolled=false
if [ -d "$orbit_dir" ]; then
  enrolled=true
fi

disk_encryption=false
screen_lock_enabled=false
screen_lock_grace_seconds="null"
screen_lock_ok=false
os_updates_auto_check=false
os_updates_auto_download=false
os_updates_critical_install=false
pending_security_update_days="null"
os_updates_ok=false
firewall_enabled=false
applied_sha=""
applied_sha_ok=false

if [ "$os_name" = "Darwin" ]; then
  os_family="darwin"
  fdesetup_bin="${FDESETUP_BIN:-/usr/bin/fdesetup}"
  sysadminctl_bin="${SYSADMINCTL_BIN:-/usr/sbin/sysadminctl}"
  defaults_bin="${DEFAULTS_BIN:-/usr/bin/defaults}"
  socketfilterfw_bin="${SOCKETFILTERFW_BIN:-/usr/libexec/ApplicationFirewall/socketfilterfw}"

  if fv_out=$("$fdesetup_bin" status 2>/dev/null) && [[ $fv_out == *"FileVault is On"* ]]; then
    disk_encryption=true
  fi

  if sl_out=$("$sysadminctl_bin" -screenLock status 2>&1); then
    if [[ $sl_out == *"screenLock is immediate"* ]]; then
      screen_lock_enabled=true
      screen_lock_grace_seconds=0
    elif [[ $sl_out =~ screenLock\ delay\ is\ ([0-9]+)\ seconds ]]; then
      screen_lock_enabled=true
      screen_lock_grace_seconds="${BASH_REMATCH[1]}"
    fi
  fi
  if [ "$screen_lock_enabled" = true ] && [ "$screen_lock_grace_seconds" != "null" ] && [ "$screen_lock_grace_seconds" -le "$max_lock_grace" ]; then
    screen_lock_ok=true
  fi

  su_plist="${SOFTWARE_UPDATE_PLIST:-/Library/Preferences/com.apple.SoftwareUpdate}"
  [ "$("$defaults_bin" read "$su_plist" AutomaticCheckEnabled 2>/dev/null || echo 0)" = "1" ] && os_updates_auto_check=true
  [ "$("$defaults_bin" read "$su_plist" AutomaticDownload 2>/dev/null || echo 0)" = "1" ] && os_updates_auto_download=true
  [ "$("$defaults_bin" read "$su_plist" CriticalUpdateInstall 2>/dev/null || echo 0)" = "1" ] && os_updates_critical_install=true

  su_dump=$("$defaults_bin" read "$su_plist" 2>/dev/null || true)
  oldest_days=0
  if [[ $su_dump == *"RecommendedUpdates"* ]]; then
    while IFS= read -r date_str; do
      [ -n "$date_str" ] || continue
      if offer_epoch=$(date -u -j -f "%Y-%m-%d %H:%M:%S %z" "$date_str" +%s 2>/dev/null || date -u -d "$date_str" +%s 2>/dev/null); then
        age_days=$(((now_epoch - offer_epoch) / 86400))
        if [ "$age_days" -gt "$oldest_days" ]; then
          oldest_days="$age_days"
        fi
      fi
    done < <(printf '%s\n' "$su_dump" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} \+0000' || true)
  fi
  pending_security_update_days="$oldest_days"

  if [ "$os_updates_auto_check" = true ] && [ "$os_updates_auto_download" = true ] && [ "$os_updates_critical_install" = true ] && [ "$pending_security_update_days" -le "$max_update_days" ]; then
    os_updates_ok=true
  fi

  if fw_out=$("$socketfilterfw_bin" --getglobalstate --getstealthmode --getblockall 2>&1) &&
    { [[ $fw_out == *"(State = 1)"* ]] || [[ $fw_out == *"(State = 2)"* ]]; } &&
    [[ $fw_out == *"stealth mode is on"* ]] &&
    [[ $fw_out == *"blocking all non-essential incoming connections"* ]]; then
    firewall_enabled=true
  fi

  dotfiles_plist="${DOTFILES_PLIST:-/var/db/dotfiles}"
  raw_sha=$("$defaults_bin" read "$dotfiles_plist" rev 2>/dev/null || true)
  if [[ $raw_sha =~ ^[0-9a-f]{40}$ ]]; then
    applied_sha="$raw_sha"
  fi
else
  os_family="linux"
  lsblk_bin="${LSBLK_BIN:-lsblk}"
  nixos_version_bin="${NIXOS_VERSION_BIN:-nixos-version}"

  if "$lsblk_bin" -no TYPE 2>/dev/null | grep -qx 'crypt'; then
    disk_encryption=true
  fi
  raw_sha=$("$nixos_version_bin" --configuration-revision 2>/dev/null || true)
  if [[ $raw_sha =~ ^[0-9a-f]{40}$ ]]; then
    applied_sha="$raw_sha"
  fi
fi

if [ -n "$applied_sha" ]; then
  if [ -z "$expected_sha" ] || [ "$applied_sha" = "$expected_sha" ]; then
    applied_sha_ok=true
  fi
fi

overall_ok=false
if [ "$enrolled" = true ] &&
  [ "$disk_encryption" = true ] &&
  [ "$screen_lock_ok" = true ] &&
  [ "$os_updates_ok" = true ] &&
  [ "$firewall_enabled" = true ] &&
  [ "$applied_sha_ok" = true ]; then
  overall_ok=true
fi

checked_at=$(date -u -r "$now_epoch" +%FT%TZ 2>/dev/null || date -u -d "@$now_epoch" +%FT%TZ)
if [ -n "$applied_sha" ]; then
  sha_json="\"$applied_sha\""
else
  sha_json="null"
fi

cat <<EOF
{
  "schema_version": 1,
  "checked_at": "$checked_at",
  "os_family": "$os_family",
  "enrolled": $enrolled,
  "applied_sha": $sha_json,
  "applied_sha_ok": $applied_sha_ok,
  "controls": {
    "disk_encryption": $disk_encryption,
    "screen_lock_enabled": $screen_lock_enabled,
    "screen_lock_grace_seconds": $screen_lock_grace_seconds,
    "screen_lock_ok": $screen_lock_ok,
    "os_updates_auto_check": $os_updates_auto_check,
    "os_updates_auto_download": $os_updates_auto_download,
    "os_updates_critical_install": $os_updates_critical_install,
    "pending_security_update_days": $pending_security_update_days,
    "os_updates_ok": $os_updates_ok,
    "firewall_enabled": $firewall_enabled
  },
  "ok": $overall_ok
}
EOF

[ "$overall_ok" = true ]
