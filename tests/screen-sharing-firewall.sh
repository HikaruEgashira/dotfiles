#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

rules=modules/darwin/screen-sharing-firewall.pf
test "$(grep -rlF 'screen-sharing-firewall.nix' hosts)" = hosts/mac-studio/default.nix
grep -Fxq '    ../../modules/darwin/screen-sharing-firewall.nix' hosts/mac-studio/default.nix
nix eval --offline --store dummy:// --impure --raw --expr '
  let
    module = import ./modules/darwin/screen-sharing-firewall.nix {};
    source = module.environment.etc."pf.anchors/dev.egahika.screensharing".source;
  in
  assert module == { environment.etc."pf.anchors/dev.egahika.screensharing".source = ./modules/darwin/screen-sharing-firewall.pf; };
  builtins.readFile source
' | diff -u "$rules" -
diff -u - "$rules" <<'PF'
block drop in quick on ! lo0 proto tcp from any to (self) port 5900
PF
if [[ $(uname -s) == Darwin ]]; then
  /sbin/pfctl -nf "$rules"
fi
