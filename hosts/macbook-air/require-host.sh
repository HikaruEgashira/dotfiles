# shellcheck shell=bash
if ! local_host_name=$(/usr/sbin/scutil --get LocalHostName 2>/dev/null) || [[ ${local_host_name,,} != macbook-air ]]; then
  echo "dotfiles: expected MacBook-Air. For Mac Studio, use ~/ghq/github.com/HikaruEgashira/mac-studio (see README.md)." >&2
  exit 1
fi
