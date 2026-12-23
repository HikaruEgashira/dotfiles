#!/usr/bin/env bash
set -euo pipefail

known=$1
launchctl_bin=$2
checker=$3
plutil_bin=$4

show() {
  printf '           %s: %s\n' "$1" "${2//[[:cntrl:]]/?}"
}

plist_value() {
  # plutil は失敗時の説明を stdout に出す版があるので、成功時だけ値として扱う
  local value
  value=$("$plutil_bin" -extract "$1" raw -o - "$2" 2>/dev/null </dev/null) || return 1
  [ -n "$value" ] || return 1
  printf '%s\n' "$value"
}

# launchctl print の出力は引数と環境変数 (secret を含みうる) を含むので、path 以外を表示しない
describe() {
  local label=$1 job plist program
  if ! job=$("$launchctl_bin" print "gui/$UID/$label" 2>/dev/null </dev/null) &&
    ! job=$("$launchctl_bin" print "user/$UID/$label" 2>/dev/null </dev/null); then
    show plist "unavailable (launchctl print failed)"
    return 0
  fi
  plist=$(awk '!found && sub(/^\tpath = /, "") { print; found = 1 }' <<<"$job")
  if [ -z "$plist" ]; then
    show plist "unavailable (no path reported by launchctl)"
    return 0
  fi
  show plist "$plist"
  if [ ! -f "$plist" ] || [ ! -r "$plist" ]; then
    show program "unavailable (plist is not readable)"
  elif program=$(plist_value Program "$plist") || program=$(plist_value ProgramArguments.0 "$plist"); then
    show program "$program"
  else
    show program "unavailable (no Program or ProgramArguments in plist)"
  fi
}

if ! listing=$("$launchctl_bin" list 2>/dev/null); then
  echo "launchd-audit: unable to enumerate the launchd user domain" >&2
  exit 2
fi

if ! printf '%s\n' "$listing" | awk 'NR == 1 { valid = (NF == 3 && $1 == "PID" && $2 == "Status" && $3 == "Label") } END { exit !valid }'; then
  echo "launchd-audit: invalid launchd list header" >&2
  exit 2
fi

if ! labels=$(printf '%s\n' "$listing" |
  awk '
    NR == 1 { next }
    {
      if (NF != 3 || ($1 !~ /^[0-9]+$/ && $1 != "-") || $2 !~ /^-?[0-9]+$/ || $3 == "") {
        invalid = 1
        next
      }
      if ($3 !~ /^(com\.apple\.|application\.)/) labels[$3] = 1
    }
    END {
      if (invalid) exit 1
      for (label in labels) print label
    }
  ' | sort -u); then
  echo "launchd-audit: invalid launchd list row" >&2
  exit 2
fi
printf '%s\n' "$labels" | bash "$checker" "$known" |
  while IFS= read -r line; do
    printf '%s\n' "$line"
    case "$line" in
    '  UNKNOWN  '*) describe "${line#'  UNKNOWN  '}" ;;
    esac
  done
