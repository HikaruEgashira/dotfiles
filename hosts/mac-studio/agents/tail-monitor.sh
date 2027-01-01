#!/bin/bash
# mac-studio 自身の T3 Code、tailscaled、休止設定を毎分記録する (docs/operations.md 4.11)。結果は state directory に残すだけで、何も操作しない
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C
jq=${MONITOR_JQ:?}
state_dir="$HOME/Library/Application Support/dev.egahika.studio-tail-monitor"
tscli=(/usr/bin/timeout -k 2 10 /run/current-system/sw/bin/tailscale --socket=/var/run/tailscaled.socket)

probe() {
  http=unknown ts=unknown peer=unknown sleep=unknown sleepcfg=unknown air=unknown
  local code remote addr ping status slept acsleep air_online
  if code=$(/usr/bin/curl -q --noproxy '*' -sI -o /dev/null -w '%{http_code}' --max-time 4 http://127.0.0.1:3773/); then
    case "$code" in
    2??) http=ok ;;
    [1-5]??) http="http-$code" ;;
    esac
  else
    case $? in
    7 | 28 | 52 | 56) http=unreachable ;;
    esac
  fi
  if slept=$(/usr/sbin/sysctl -n kern.sleeptime 2>/dev/null | /usr/bin/awk '{
    for (i=1;i<=NF;i++) if ($i=="sec") {gsub(/[^0-9]/,"",$(i+2)); print $(i+2); exit}
  }'); then
    if [[ $slept =~ ^[0-9]+$ ]]; then
      if ((slept == 0 || $(/bin/date +%s) - slept > 900)); then
        sleep=ok
      else
        sleep=recent-sleep
      fi
    fi
  fi
  if acsleep=$(/usr/bin/pmset -g custom 2>/dev/null | /usr/bin/awk '
    /^AC Power:/{ac=1; next}
    /^[^[:space:]]/{ac=0}
    ac && $1=="sleep" {print $2; exit}
  '); then
    case "$acsleep" in
    0) sleepcfg=ok ;;
    [1-9] | [1-9][0-9]*) sleepcfg="sleep-enabled" ;;
    esac
  fi
  if ! status=$("${tscli[@]}" status --json 2>/dev/null); then return 0; fi
  if ! remote=$(printf '%s' "$status" | "$jq" -er '
    select((.Self.HostName|ascii_downcase)=="mac-studio") |
    if (.BackendState|type)!="string" or (.Self.Online|type)!="boolean" then "unknown"
    elif .BackendState!="Running" or .Self.Online!=true then "offline"
    else [(.Peer // {})[]|select((.HostName // ""|ascii_downcase)=="ms-a2")] |
      if length!=1 then "unknown-peer" else
        ([.[0].TailscaleIPs[]? | select(test("^100[.][0-9]{1,3}[.][0-9]{1,3}[.][0-9]{1,3}$")) |
          select(split(".")|map(tonumber)|.[1]>=64 and .[1]<=127 and .[2]<=255 and .[3]<=255)] | .[0] // "unknown-peer")
      end end' 2>/dev/null); then return 0; fi
  air_online=$(printf '%s' "$status" | "$jq" -er '
    [(.Peer // {})[]|select((.HostName // ""|ascii_downcase)=="hikaruegashiramacbook-air")] |
    if length!=1 then "unknown"
    elif .[0].Online==true then "ok"
    elif .[0].Online==false then "observer-offline"
    else "unknown" end' 2>/dev/null) || air_online=unknown
  air=$air_online
  case "$remote" in
  offline) ts=offline peer=observer-offline air=observer-offline ;;
  unknown-peer) ts=ok ;;
  100.*)
    ts=ok addr=$remote
    ping=$("${tscli[@]}" ping --c=2 --timeout=3s --until-direct=false "$addr" 2>/dev/null) || :
    if grep -qi '^pong from ' <<<"$ping"; then
      peer=ok
    elif grep -qi 'timed out' <<<"$ping"; then peer=no-pong; fi
    ;;
  esac
}

record() {
  local now=$1 prev='{}' line bytes=0 tmp
  if [[ -s last.json ]]; then
    prev=$("$jq" -ce 'select(type=="object" and (.epoch|type)=="number" and (.checks|type)=="object")' last.json 2>/dev/null) || prev='{}'
  fi
  line=$("$jq" -ce --arg ts "$ts" --arg http "$http" --arg peer "$peer" --arg sleep "$sleep" --arg sleepcfg "$sleepcfg" --arg air "$air" --argjson now "$now" -f "${MONITOR_FILTER:?}" <<<"$prev")
  if [[ -e samples.jsonl ]]; then bytes=$(/usr/bin/stat -f '%z' samples.jsonl); fi
  if ((bytes + ${#line} + 1 > 1048576)); then
    if [[ -e samples.jsonl.2 ]]; then mv -f samples.jsonl.2 samples.jsonl.3; fi
    if [[ -e samples.jsonl.1 ]]; then mv -f samples.jsonl.1 samples.jsonl.2; fi
    mv -f samples.jsonl samples.jsonl.1
  fi
  printf '%s\n' "$line" >>samples.jsonl
  tmp=$(mktemp .last.XXXXXXXX)
  printf '%s\n' "$line" >"$tmp"
  mv -f "$tmp" last.json
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  mkdir -p "$state_dir"
  cd "$state_dir"
  probe
  record "$(date +%s)"
fi
