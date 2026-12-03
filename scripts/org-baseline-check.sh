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
    if [[ ! $expected_sha =~ ^[0-9a-f]{40}$ ]]; then
      echo "invalid --expected-sha: must be a 40-hex commit SHA" >&2
      exit 2
    fi
    shift 2
    ;;
  *)
    echo "usage: $0 [--expected-sha <40-hex-sha>]" >&2
    exit 2
    ;;
  esac
done

read_bool_pref() {
  local defaults_bin="$1" plist="$2" key="$3" val
  if ! val=$("$defaults_bin" read "$plist" "$key" 2>/dev/null); then
    echo "unknown"
    return 0
  fi
  case "$val" in
  1 | true | TRUE) echo "true" ;;
  0 | false | FALSE) echo "false" ;;
  *) echo "unknown" ;;
  esac
}

# RecommendedUpdates と FirstOfferDateDictionary を突き合わせ、更新ごとの offer 日付を 1 行ずつ返す
extract_pending_update_dates() {
  RU_RAW="$1" FODD_RAW="$2" awk '
    function trim(s) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      return s
    }
    function unquote(s) {
      s = trim(s)
      if (substr(s, 1, 1) == "\"" && substr(s, length(s), 1) == "\"" && length(s) >= 2) {
        s = substr(s, 2, length(s) - 2)
      }
      return s
    }
    BEGIN {
      ru = trim(ENVIRON["RU_RAW"])
      if (substr(ru, 1, 1) != "(" || substr(ru, length(ru), 1) != ")") {
        exit 2
      }
      inner = trim(substr(ru, 2, length(ru) - 2))
      if (inner == "") {
        print "EMPTY"
        exit 0
      }

      fodd = trim(ENVIRON["FODD_RAW"])
      if (substr(fodd, 1, 1) != "{" || substr(fodd, length(fodd), 1) != "}") {
        exit 2
      }
      fodd_inner = trim(substr(fodd, 2, length(fodd) - 2))
      n_pairs = split(fodd_inner, pairs, ";")
      for (i = 1; i <= n_pairs; i++) {
        p = trim(pairs[i])
        if (p == "") continue
        eq = index(p, "=")
        if (eq == 0) exit 2
        k = unquote(substr(p, 1, eq - 1))
        v = unquote(substr(p, eq + 1))
        if (k == "" || v == "") exit 2
        offers[k] = v
      }

      pos = 1
      len = length(inner)
      count = 0
      while (pos <= len) {
        rest = substr(inner, pos)
        if (match(rest, /^[[:space:],]+/)) {
          pos += RLENGTH
          continue
        }
        if (substr(inner, pos, 1) != "{") {
          exit 2
        }
        rel_end = index(substr(inner, pos + 1), "}")
        if (rel_end == 0) {
          exit 2
        }
        block = substr(inner, pos + 1, rel_end - 1)
        pos += rel_end + 1
        count++

        pk = ""
        ident = ""
        n_fields = split(block, fields, ";")
        for (j = 1; j <= n_fields; j++) {
          f = trim(fields[j])
          if (f == "") continue
          eq = index(f, "=")
          if (eq == 0) continue
          fk = unquote(substr(f, 1, eq - 1))
          fv = unquote(substr(f, eq + 1))
          if (fk == "Product Key") pk = fv
          else if (fk == "Identifier") ident = fv
        }

        if (pk == "" && ident == "") {
          exit 2
        }
        if (pk != "" && (pk in offers)) {
          print offers[pk]
        } else if (ident != "" && (ident in offers)) {
          print offers[ident]
        } else {
          exit 2
        }
      }
      if (count == 0) {
        exit 2
      }
    }
  '
}

os_name="${ORG_BASELINE_OS:-$(uname -s)}"
orbit_dir="${ORBIT_DIR:-/opt/orbit}"
enrolled=false
if [ -d "$orbit_dir" ]; then
  enrolled=true
fi

disk_encryption=false
disk_encryption_status="unknown"
screen_lock_enabled=false
screen_lock_grace_seconds="null"
screen_lock_ok=false
screen_lock_status="unknown"
os_updates_auto_check=false
os_updates_auto_download=false
os_updates_critical_install=false
pending_security_update_days="null"
os_updates_ok=false
os_updates_status="unknown"
firewall_enabled=false
firewall_status="unknown"
applied_sha=""
applied_sha_ok=false
applied_sha_status="unknown"

if [ "$os_name" = "Darwin" ]; then
  os_family="darwin"
  fdesetup_bin="${FDESETUP_BIN:-/usr/bin/fdesetup}"
  sysadminctl_bin="${SYSADMINCTL_BIN:-/usr/sbin/sysadminctl}"
  defaults_bin="${DEFAULTS_BIN:-/usr/bin/defaults}"
  socketfilterfw_bin="${SOCKETFILTERFW_BIN:-/usr/libexec/ApplicationFirewall/socketfilterfw}"

  if fv_out=$("$fdesetup_bin" status 2>/dev/null) && [ -n "$fv_out" ]; then
    if [[ $fv_out == *"FileVault is On"* ]] && [[ $fv_out != *"Decryption in progress"* ]] && [[ $fv_out != *"Encryption in progress"* ]]; then
      disk_encryption=true
      disk_encryption_status="pass"
    elif [[ $fv_out == *"FileVault is Off"* ]] || [[ $fv_out == *"Decryption in progress"* ]] || [[ $fv_out == *"Encryption in progress"* ]]; then
      disk_encryption=false
      disk_encryption_status="fail"
    fi
  fi

  if sl_out=$("$sysadminctl_bin" -screenLock status 2>&1) && [ -n "$sl_out" ]; then
    if [[ $sl_out == *"screenLock is immediate"* ]]; then
      screen_lock_enabled=true
      screen_lock_grace_seconds=0
      if [ "$screen_lock_grace_seconds" -le "$max_lock_grace" ]; then
        screen_lock_ok=true
        screen_lock_status="pass"
      else
        screen_lock_status="fail"
      fi
    elif [[ $sl_out =~ screenLock\ delay\ is\ ([0-9]+)\ seconds ]]; then
      screen_lock_enabled=true
      screen_lock_grace_seconds="${BASH_REMATCH[1]}"
      if [ "$screen_lock_grace_seconds" -le "$max_lock_grace" ]; then
        screen_lock_ok=true
        screen_lock_status="pass"
      else
        screen_lock_status="fail"
      fi
    elif [[ $sl_out == *"screenLock is off"* ]]; then
      screen_lock_enabled=false
      screen_lock_status="fail"
    fi
  fi

  su_plist="${SOFTWARE_UPDATE_PLIST:-/Library/Preferences/com.apple.SoftwareUpdate}"
  su_check_state=$(read_bool_pref "$defaults_bin" "$su_plist" AutomaticCheckEnabled)
  su_download_state=$(read_bool_pref "$defaults_bin" "$su_plist" AutomaticDownload)
  su_critical_state=$(read_bool_pref "$defaults_bin" "$su_plist" CriticalUpdateInstall)
  [ "$su_check_state" = "true" ] && os_updates_auto_check=true
  [ "$su_download_state" = "true" ] && os_updates_auto_download=true
  [ "$su_critical_state" = "true" ] && os_updates_critical_install=true

  su_settings_unknown=false
  su_settings_failed=false
  for st in "$su_check_state" "$su_download_state" "$su_critical_state"; do
    if [ "$st" = "unknown" ]; then
      su_settings_unknown=true
    elif [ "$st" = "false" ]; then
      su_settings_failed=true
    fi
  done

  pending_updates_unknown=true
  if ru_out=$("$defaults_bin" read "$su_plist" RecommendedUpdates 2>/dev/null) && [ -n "$ru_out" ]; then
    fodd_out=$("$defaults_bin" read "$su_plist" FirstOfferDateDictionary 2>/dev/null || true)
    if offer_dates=$(extract_pending_update_dates "$ru_out" "$fodd_out"); then
      if [ "$offer_dates" = "EMPTY" ]; then
        pending_security_update_days=0
        pending_updates_unknown=false
      else
        oldest_days=0
        all_dates_valid=true
        while IFS= read -r date_str; do
          if [[ ! $date_str =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}\ [+-][0-9]{4}$ ]]; then
            all_dates_valid=false
            break
          fi
          if offer_epoch=$(date -u -j -f "%Y-%m-%d %H:%M:%S %z" "$date_str" +%s 2>/dev/null || date -u -d "$date_str" +%s 2>/dev/null); then
            age_days=$(((now_epoch - offer_epoch) / 86400))
            if [ "$age_days" -lt 0 ]; then
              age_days=0
            fi
            if [ "$age_days" -gt "$oldest_days" ]; then
              oldest_days="$age_days"
            fi
          else
            all_dates_valid=false
            break
          fi
        done <<<"$offer_dates"
        if [ "$all_dates_valid" = true ]; then
          pending_security_update_days="$oldest_days"
          pending_updates_unknown=false
        fi
      fi
    fi
  fi

  if [ "$su_settings_failed" = true ]; then
    os_updates_ok=false
    os_updates_status="fail"
  elif [ "$su_settings_unknown" = true ] || [ "$pending_updates_unknown" = true ]; then
    os_updates_ok=false
    os_updates_status="unknown"
  elif [ "$pending_security_update_days" -le "$max_update_days" ]; then
    os_updates_ok=true
    os_updates_status="pass"
  else
    os_updates_ok=false
    os_updates_status="fail"
  fi

  if fw_out=$("$socketfilterfw_bin" --getglobalstate --getstealthmode --getblockall 2>&1) && [ -n "$fw_out" ]; then
    if { [[ $fw_out == *"(State = 1)"* ]] || [[ $fw_out == *"(State = 2)"* ]]; } &&
      [[ $fw_out == *"stealth mode is on"* ]] &&
      [[ $fw_out == *"blocking all non-essential incoming connections"* ]]; then
      firewall_enabled=true
      firewall_status="pass"
    elif [[ $fw_out == *"(State = "* ]] || [[ $fw_out == *"stealth mode is "* ]] || [[ $fw_out == *"Firewall"* ]]; then
      firewall_enabled=false
      firewall_status="fail"
    fi
  fi

  dotfiles_plist="${DOTFILES_PLIST:-/var/db/dotfiles}"
  raw_sha=$("$defaults_bin" read "$dotfiles_plist" rev 2>/dev/null || true)
  if [[ $raw_sha =~ ^[0-9a-f]{40}$ ]]; then
    applied_sha="$raw_sha"
  fi
else
  os_family="linux"
  root_mount="${ORG_BASELINE_ROOT_MOUNT:-/}"
  findmnt_bin="${FINDMNT_BIN:-findmnt}"
  lsblk_bin="${LSBLK_BIN:-lsblk}"
  nixos_version_bin="${NIXOS_VERSION_BIN:-nixos-version}"

  # ルート対象ボリュームの依存元だけを遡り、別ディスクの暗号化をシステム暗号化と誤認しない
  if root_source=$("$findmnt_bin" -no SOURCE --target "$root_mount" 2>/dev/null) && [ -n "$root_source" ] && [[ $root_source != *$'\n'* ]]; then
    root_source="${root_source%%\[*}"
    if [[ $root_source == /dev/* ]] && lsblk_out=$("$lsblk_bin" -s -no TYPE "$root_source" 2>/dev/null) && [ -n "$lsblk_out" ]; then
      if printf '%s\n' "$lsblk_out" | grep -qx 'crypt'; then
        disk_encryption=true
        disk_encryption_status="pass"
      else
        disk_encryption=false
        disk_encryption_status="fail"
      fi
    fi
  fi

  raw_sha=$("$nixos_version_bin" --configuration-revision 2>/dev/null || true)
  if [[ $raw_sha =~ ^[0-9a-f]{40}$ ]]; then
    applied_sha="$raw_sha"
  fi
fi

if [ -n "$expected_sha" ] && [ -n "$applied_sha" ]; then
  if [ "$applied_sha" = "$expected_sha" ]; then
    applied_sha_ok=true
    applied_sha_status="pass"
  else
    applied_sha_ok=false
    applied_sha_status="fail"
  fi
else
  applied_sha_ok=false
  applied_sha_status="unknown"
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
if [ -n "$expected_sha" ]; then
  expected_sha_json="\"$expected_sha\""
else
  expected_sha_json="null"
fi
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
  "expected_sha": $expected_sha_json,
  "applied_sha": $sha_json,
  "applied_sha_status": "$applied_sha_status",
  "applied_sha_ok": $applied_sha_ok,
  "controls": {
    "disk_encryption": $disk_encryption,
    "disk_encryption_status": "$disk_encryption_status",
    "screen_lock_enabled": $screen_lock_enabled,
    "screen_lock_grace_seconds": $screen_lock_grace_seconds,
    "screen_lock_ok": $screen_lock_ok,
    "screen_lock_status": "$screen_lock_status",
    "os_updates_auto_check": $os_updates_auto_check,
    "os_updates_auto_download": $os_updates_auto_download,
    "os_updates_critical_install": $os_updates_critical_install,
    "pending_security_update_days": $pending_security_update_days,
    "os_updates_ok": $os_updates_ok,
    "os_updates_status": "$os_updates_status",
    "firewall_enabled": $firewall_enabled,
    "firewall_status": "$firewall_status"
  },
  "ok": $overall_ok
}
EOF

[ "$overall_ok" = true ]
