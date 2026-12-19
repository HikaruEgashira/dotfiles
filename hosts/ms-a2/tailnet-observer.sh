#!/usr/bin/env bash
# ms-a2 から mac-studio の tailnet 到達性を 1 分ごとに観測する (docs/operations.md 4.11)。
# ms-a2 は tag:untrusted-dev なので TCP は ACL で届かない。ACL の外にある disco ping だけを使い、
# mac-studio には何も書かず何も読まない (threat-model §1 不変条件)。結果は journal と state に残すだけ。
set -euo pipefail
umask 077
export LC_ALL=C

state_dir=${STATE_DIRECTORY:-$PWD}
target=${OBSERVER_TARGET:-mac-studio}
decide=${OBSERVER_DECIDE:-$(dirname "${BASH_SOURCE[0]}")/tailnet-observer.jq}

classify_ping() {
  case "$1" in
  *"pong from "*"via DERP("*) echo relay ;;
  *"pong from "*) echo ok ;;
  *"timed out"* | *"no reply"* | *"timeout"*) echo no-pong ;;
  *) echo unknown ;;
  esac
}

# 観測できたことだけを返す。観測元の異常 (observer) と対象の異常を混ぜない
sample() {
  local status row ip online reply state
  if ! status=$(timeout -k 2 10 tailscale status --json 2>/dev/null); then
    echo observer
    return
  fi
  if ! row=$(jq -er --arg t "$target" '
    if .BackendState != "Running" or .Self.Online != true then "observer"
    else [(.Peer // {})[] | select((.HostName // "" | ascii_downcase) == $t)] |
      if length != 1 then "unknown"
      else .[0] | [([(.TailscaleIPs // [])[] | select(test("^100[.][0-9]+[.][0-9]+[.][0-9]+$"))][0] // ""),
                   (.Online | tostring)] | @tsv end end' <<<"$status" 2>/dev/null); then
    echo unknown
    return
  fi
  case "$row" in
  observer | unknown)
    echo "$row"
    return
    ;;
  esac
  IFS=$'\t' read -r ip online <<<"$row"
  if [[ -z $ip ]]; then
    echo unknown
    return
  fi
  reply=$(timeout -k 2 12 tailscale ping --c=2 --timeout=3s --until-direct=false "$ip" 2>&1 || :)
  state=$(classify_ping "$reply")
  # 制御面も offline と言い、disco も届かないなら対象側の停止 (電源・休止・回線) を疑う
  if [[ $state == no-pong && $online == false ]]; then state=offline; fi
  echo "$state"
}

# 受け付ける URL は https と安全な文字だけ。curl の設定は標準入力から渡し argv とログに載せない
push() {
  local name=$1 suffix=$2 file url
  file=${CREDENTIALS_DIRECTORY:-/nonexistent}/tailnet-observer.$name
  [[ -r $file ]] || return 0
  url=$(head -n1 "$file")
  if ! [[ $url =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._-]+)+$ ]]; then
    echo "<4>push $name skipped: malformed credential"
    return 0
  fi
  if ! printf 'url = "%s%s"\n' "$url" "$suffix" |
    curl -q -fsS --proto '=https' --max-redirs 0 --connect-timeout 5 --max-time 10 \
      -X POST --data-binary '' -o /dev/null -K - 2>/dev/null; then
    echo "<4>push $name failed"
  fi
}

persist() {
  local now=$1 state=$2 old=/dev/null bytes size
  if [[ -s $state_dir/state.json ]] && jq -e 'type == "object"' "$state_dir/state.json" >/dev/null 2>&1; then
    old=$state_dir/state.json
  fi
  jq -nce --argjson now "$now" --arg target "$target" --arg sample "$state" \
    --slurpfile old "$old" -f "$decide" >"$state_dir/state.tmp"
  mv -f "$state_dir/state.tmp" "$state_dir/state.json"
  bytes=$(wc -c <"$state_dir/state.json")
  size=0
  if [[ -e $state_dir/samples.jsonl ]]; then size=$(wc -c <"$state_dir/samples.jsonl"); fi
  if ((size + bytes > 1048576)); then mv -f "$state_dir/samples.jsonl" "$state_dir/samples.previous.jsonl"; fi
  cat "$state_dir/state.json" >>"$state_dir/samples.jsonl"
}

main() {
  local now state decision
  now=$(date +%s)
  state=$(sample)
  persist "$now" "$state"
  jq -r '"<6>" + .target + " " + .sample + " x" + (.consecutive | tostring) + " " + .decision,
    (.changes[] | "<4>" + .)' "$state_dir/state.json"
  decision=$(jq -r .decision "$state_dir/state.json")
  # 観測元が生きていることは対象の状態と別に送る。観測不能のときは送らず、外部側の欠測検知に任せる
  if [[ $state != observer ]]; then push observer ""; fi
  case "$decision" in
  healthy | recovered) push "$target" "" ;;
  investigate | ongoing) push "$target" /fail ;;
  esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main; fi
