#!/usr/bin/env bash
# hosts/ms-a2/tailnet-observer.{sh,jq} の判定を、tailscale と curl を差し替えて検証する
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/state" "$work/creds"

cat >"$work/bin/tailscale" <<'SH'
#!/usr/bin/env bash
case "$1" in
  status) cat "$FAKE/status.json" ;;
  ping) cat "$FAKE/ping.txt" ;;
esac
SH
cat >"$work/bin/curl" <<'SH'
#!/usr/bin/env bash
{ printf '%s ' "$@"; echo; cat; } >>"$FAKE/curl.log"
SH
chmod +x "$work/bin/tailscale" "$work/bin/curl"
export FAKE=$work PATH="$work/bin:$PATH" STATE_DIRECTORY=$work/state CREDENTIALS_DIRECTORY=$work/creds
export OBSERVER_DECIDE=$root/hosts/ms-a2/tailnet-observer.jq

status() {
  jq -n --arg backend "$1" --argjson online "$2" '{BackendState:$backend, Self:{Online:true},
    Peer:{a:{HostName:"Mac-Studio", TailscaleIPs:["100.124.133.105","fd7a::1"], Online:$online}}}' >"$work/status.json"
}
run() { bash hosts/ms-a2/tailnet-observer.sh >"$work/out.txt"; }
field() { jq -r ".$1" "$work/state/state.json"; }
expect() {
  if [[ $(field "$1") != "$2" ]]; then
    echo "FAIL: $3: $1=$(field "$1") want $2" >&2
    cat "$work/out.txt" >&2
    exit 1
  fi
}
# date を進めずに連続実行すると epoch が同じになり連続判定されないので、state の epoch を巻き戻す
rewind() {
  jq '.epoch -= 60' "$work/state/state.json" >"$work/s" && mv "$work/s" "$work/state/state.json"
}

status Running true
echo 'pong from mac-studio (100.124.133.105) via 192.168.1.92:64410 in 1ms' >"$work/ping.txt"
run
expect decision healthy "direct pong"
grep -q '^<6>mac-studio ok x1 healthy$' "$work/out.txt"
test ! -e "$work/curl.log" # 資格情報がなければ外部へ送らない

echo 'pong from mac-studio (100.124.133.105) via DERP(tok) in 30ms' >"$work/ping.txt"
rewind && run
expect sample relay "DERP pong"
expect decision healthy "DERP は正常扱い"
expect consecutive 2 "relay と ok は同じ正常の連続"

status Running false
echo 'ping "100.124.133.105" timed out' >"$work/ping.txt"
for n in 1 2; do rewind && run && expect decision observe "障害確定前 $n"; done
rewind && run
expect decision investigate "3 回連続で障害"
expect incident offline "制御面 offline + disco 無応答"
grep -q '^<4>mac-studio investigate offline$' "$work/out.txt"
rewind && run && expect decision ongoing "障害継続"

status Running true
echo 'pong from mac-studio (100.124.133.105) via 192.168.1.92:64410 in 1ms' >"$work/ping.txt"
rewind && run && expect decision confirm-recovery "1 回の正常では回復にしない"
rewind && run && expect decision recovered "2 回連続で回復"
grep -q '^<4>mac-studio recovered from offline$' "$work/out.txt"

# 150 秒を超える空白は連続扱いしない
jq '.epoch -= 600 | .state = "no-pong" | .consecutive = 2' "$work/state/state.json" >"$work/s" && mv "$work/s" "$work/state/state.json"
echo 'ping "100.124.133.105" timed out' >"$work/ping.txt"
run && expect consecutive 1 "欠測後は数え直す"

# 観測元の tailscale が止まっていれば対象の障害にしない
status Stopped true
for n in 1 2; do rewind && run; done
rewind && run
expect decision no-target-decision "観測元の異常"
expect gap true "観測欠落 3 回で gap"
expect incident null "観測元異常を対象障害にしない"

# 資格情報があるときだけ送る。URL は argv に載せない。観測元異常では送らない
echo 'https://hc-ping.example/0b5d5f40-1111-4222-8333-944455556666' >"$work/creds/tailnet-observer.observer"
echo 'https://hc-ping.example/aaaaaaaa-1111-4222-8333-944455556666' >"$work/creds/tailnet-observer.mac-studio"
rewind && run
test ! -e "$work/curl.log"
status Running true
echo 'pong from mac-studio (100.124.133.105) via 192.168.1.92:64410 in 1ms' >"$work/ping.txt"
rm -f "$work/state/state.json"
run
grep -c '^url = "https://hc-ping.example/' "$work/curl.log" | grep -qx 2
if grep -q 'hc-ping.example' <(grep -v '^url = ' "$work/curl.log"); then
  echo "FAIL: URL が argv に出た" >&2
  exit 1
fi
: >"$work/curl.log"
status Running false
echo 'ping "100.124.133.105" timed out' >"$work/ping.txt"
for n in 1 2 3; do rewind && run; done
grep -q '^url = "https://hc-ping.example/aaaaaaaa-1111-4222-8333-944455556666/fail"$' "$work/curl.log"

# 不正な資格情報は送らない
echo 'https://evil.example/x" -o /tmp/pwn' >"$work/creds/tailnet-observer.mac-studio"
: >"$work/curl.log"
rewind && run
if grep -q evil "$work/curl.log"; then
  echo "FAIL: 不正な URL を送った" >&2
  exit 1
fi
grep -q '^<4>push mac-studio skipped: malformed credential$' "$work/out.txt"

echo "ok: ms-a2 tailnet observer"
