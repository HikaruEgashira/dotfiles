#!/usr/bin/env bash
# hosts/ms-a2/claude-runner-env.sh が environment secret 以外の変数を拒否し、値を出力しないことを検証する
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

name=SELF_HOSTED_RUNNER_ENVIRONMENT_SECRET
# 値に使う目印。出力に 1 度でも現れたら漏えい
mark=dummyvalue

check() {
  local want=$1 label=$2 expected=$3 code=0
  printf '%b' "$4" >"$work/env"
  bash hosts/ms-a2/claude-runner-env.sh "$work/env" >"$work/out" 2>&1 || code=$?
  if [[ $want == accept && $code != 0 ]] || [[ $want == reject && $code != 1 ]]; then
    echo "FAIL: $label: exit $code, want $want" >&2
    exit 1
  fi
  if grep -q "$mark" "$work/out"; then
    echo "FAIL: $label: a value was printed" >&2
    exit 1
  fi
  if [[ $want == accept && -s $work/out ]] || ! grep -qF -- "$expected" <(
    cat "$work/out"
    echo
  ); then
    echo "FAIL: $label: unexpected output" >&2
    cat "$work/out" >&2
    exit 1
  fi
}

check accept "only the secret" "" "$name=$mark\n"
check accept "no trailing newline" "" "$name=$mark"
check accept "blank and comment lines" "" "\n# GITHUB_TOKEN=$mark\n  ; AWS_X=$mark\n\n$name=\"$mark\"\n"
check accept "value containing =" "" "$name=$mark==\n"
check accept "CRLF" "" "$name=$mark\r\n"

check reject "another variable" "unexpected variable: GITHUB_TOKEN" "$name=$mark\nGITHUB_TOKEN=$mark\n"
check reject "another variable alone" "unexpected variable: AWS_SECRET_ACCESS_KEY" "AWS_SECRET_ACCESS_KEY=$mark"
check reject "indented variable" "unexpected variable: GITHUB_TOKEN" "$name=$mark\n  GITHUB_TOKEN = $mark\n"
check reject "similar name" "unexpected variable: ${name}_2" "${name}_2=$mark\n"
check reject "variable after CR" "unexpected variable: GITHUB_TOKEN" "$name=$mark\rGITHUB_TOKEN=$mark\n"
check reject "every extra name" "unexpected variable: B_TOKEN" "A_TOKEN=$mark\nB_TOKEN=$mark\n"
check reject "bare token" "line 2 " "$name=$mark\n$mark\n"
check reject "quoted multi-line value" "line 1 " "$name=\"$mark\n${mark}2==\n\"\n"
check reject "continued value" "line 1 " "$name=$mark\\\\\n${mark}2==\n"

if bash hosts/ms-a2/claude-runner-env.sh "$work/missing" >/dev/null 2>&1; then
  echo "FAIL: a missing file was accepted" >&2
  exit 1
fi
echo "OK: ms-a2 claude runner env check"
