#!/bin/sh
set -eu

# 既存の sudo 用 SSH 接続と多重化すると、終了後も転送が残る。
exec /usr/bin/ssh -F /dev/null -N -T -a -S none \
  -o 'ProxyCommand=/run/current-system/sw/bin/tailscale nc %h %p' \
  -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:15900:127.0.0.1:5900 hikae@mac-studio
