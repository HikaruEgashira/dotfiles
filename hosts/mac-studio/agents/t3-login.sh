#!/bin/bash
# mac-studio の login 後に、署名を検証した T3 Code (Nightly) がまだ動いていなければ起動する (docs/operations.md 4.11)
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077
app='/Applications/T3 Code (Nightly).app'
binary="$app/Contents/MacOS/T3 Code (Nightly)"
owner() {
  [[ $UID == 501 && $EUID == 501 ]] &&
    [[ $(/usr/bin/id -un) == hikae ]] &&
    [[ $(/usr/sbin/scutil --get LocalHostName) == Mac-Studio ]] &&
    [[ $(/usr/bin/stat -f '%Su:%u' /dev/console) == hikae:501 ]]
}
verified_app() {
  [[ -d $app && ! -L $app && -f $binary && -x $binary && ! -L $binary ]] &&
    [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist") == com.t3tools.t3code ]] &&
    /usr/bin/codesign --verify --strict -R='anchor apple generic and identifier "com.t3tools.t3code" and certificate leaf[subject.OU] = "ARK85ZXQ4Z"' "$app"
}
clear_to_open() {
  local procs tcp
  procs=$(/bin/ps -axww -o comm= 2>"$tmp/errors") || return 1
  [[ ! -s "$tmp/errors" ]] || return 1
  tcp=$(/usr/sbin/netstat -an -p tcp 2>"$tmp/errors") || return 1
  [[ ! -s "$tmp/errors" ]] || return 1
  /usr/bin/awk '
    $0 == "/sbin/launchd" {boot=1}
    $0 == "/bin/ps" {self=1}
    /T3 Code|com[.]t3tools[.]t3code/ {busy=1}
    END {exit !(boot && self && !busy)}
  ' <<<"$procs" || return 1
  /usr/bin/awk '
    NR == 1 && /^Active Internet connections/ {next}
    NR == 2 && /^Proto .*Local Address .*Foreign Address/ {next}
    $1 !~ /^tcp(4|6|46)$/ || NF < 5 || $4 !~ /[.]([0-9]+|[*])$/ {bad=1}
    $4 ~ /[.]3773$/ {busy=1}
    $1 ~ /^tcp/ {seen=1}
    END {exit !(seen && !bad && !busy)}
  ' <<<"$tcp"
}
owner || exit 0
/bin/sleep 90
owner && verified_app || exit 0
tmp=$(/usr/bin/mktemp -d /private/tmp/studio-t3-login.XXXXXXXX) || exit 0
trap '/bin/rm -f "$tmp/errors"; /bin/rmdir "$tmp"' EXIT
clear_to_open && owner || exit 0
/usr/bin/open -g "$app"
