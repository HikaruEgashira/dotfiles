#!/usr/bin/env bash
# claude runner の env file に environment secret 以外の変数があれば非 0 で終わる。値は出力しない。
set -euo pipefail

allowed=SELF_HOSTED_RUNNER_ENVIRONMENT_SECRET
file=$1

# systemd は CR も改行として扱うので、CR の後ろに隠れた変数も調べる
content=$(<"$file")
content=${content//$'\r'/$'\n'}

status=0
number=0
while IFS= read -r line; do
  number=$((number + 1))
  if [[ $line =~ ^[[:space:]]*([#\;]|$) ]]; then
    continue
  fi
  # 複数行の値の続きは変数名と区別できず、名前として出すと値が漏れるので、行番号だけを出して止める
  if [[ ! $line =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]]; then
    echo "$file: line $number is not a single-line NAME=value entry" >&2
    exit 1
  fi
  name=${BASH_REMATCH[1]}
  value=${BASH_REMATCH[2]}
  if [[ $name != "$allowed" ]]; then
    echo "$file: unexpected variable: $name" >&2
    status=1
  fi
  if [[ ! $value =~ ^[[:space:]]*(\"[^\"\\]*\"|\'[^\']*\'|[^\"\'[:space:]].*)?[[:space:]]*$ || $value == *\\ ]]; then
    echo "$file: line $number is not a single-line NAME=value entry" >&2
    exit 1
  fi
done <<<"$content"
exit "$status"
