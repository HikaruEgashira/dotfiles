#!/usr/bin/env bash
# usage: ssh-forwarded-agent.sh [<zsh> <home> <auth-socket> <sign-socket>]
# 引数なしでは flake の check が Studio の起動ファイルを生成し、この script を引数付きで呼ぶ
set -euo pipefail

if [ "$#" -eq 0 ]; then
  root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
  nix=(nix --extra-experimental-features 'nix-command flakes')
  system=$("${nix[@]}" eval --impure --raw --expr builtins.currentSystem)
  exec "${nix[@]}" build --no-link --print-build-logs "$root#checks.$system.ssh-forwarded-agent"
fi

zsh=$1 home=$2 auth=$3 sign=$4
work=$(mktemp -d "${TMPDIR:-/tmp}/fwd.XXXXXX")
trap 'rm -rf "$work"' EXIT

forwarded="$work/agent.sock"
# shellcheck disable=SC2016
"$zsh" -f -c 'zmodload zsh/net/socket && zsocket -l "$1"' zsh "$forwarded"
[ -S "$forwarded" ]
: >"$work/regular-file"

ssh_env="SSH_CONNECTION=192.0.2.1 50000 192.0.2.2 22"
# shellcheck disable=SC2016
show='print -r -- "$SSH_AUTH_SOCK $SSH_SIGN_AUTH_SOCK"'

check() {
  local label=$1 want=$2 mode got
  shift 2
  for mode in -c -lc; do
    got=$(env -i HOME="$home" PATH="$PATH" TERM=dumb "$@" "$zsh" -d "$mode" "$show")
    if [ "$got" != "$want $sign" ]; then
      printf 'FAIL: %s (zsh %s): got %s, want %s\n' "$label" "$mode" "$got" "$want $sign" >&2
      exit 1
    fi
    # 読み込み済みの印を引き継ぐ子 shell (tmux や script) でも同じ socket になる
    got=$(env -i HOME="$home" PATH="$PATH" TERM=dumb "$@" "$zsh" -d "$mode" "\"$zsh\" -d $mode '$show'")
    if [ "$got" != "$want $sign" ]; then
      printf 'FAIL: %s (nested zsh %s): got %s, want %s\n' "$label" "$mode" "$got" "$want $sign" >&2
      exit 1
    fi
  done
  printf 'ok: %s\n' "$label"
}

check 'ssh session keeps the forwarded agent' "$forwarded" "$ssh_env" SSH_AUTH_SOCK="$forwarded"
check 'ssh session without forwarding uses the local auth agent' "$auth" "$ssh_env"
check 'ssh session with a vanished forward uses the local auth agent' "$auth" "$ssh_env" SSH_AUTH_SOCK="$work/missing.sock"
check 'ssh session ignores a non-socket path' "$auth" "$ssh_env" SSH_AUTH_SOCK="$work/regular-file"
check 'local session replaces the inherited agent' "$auth" SSH_AUTH_SOCK="$forwarded"
check 'local session without an agent uses the local auth agent' "$auth"
check 'sandbox keeps the sign agent' "$sign" SSH_AUTH_SOCK="$sign"
check 'sandbox inside an ssh session keeps the sign agent' "$sign" "$ssh_env" SSH_AUTH_SOCK="$sign"
