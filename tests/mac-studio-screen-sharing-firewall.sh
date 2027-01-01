#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

rules=hosts/mac-studio/screen-sharing-firewall.pf
test "$(grep -rlF --include='*.nix' 'screen-sharing-firewall.nix' hosts)" = hosts/mac-studio/default.nix
grep -Fxq '    ./screen-sharing-firewall.nix' hosts/mac-studio/default.nix
nix eval --offline --store dummy:// --impure --raw --expr '
  let
    module = import ./hosts/mac-studio/screen-sharing-firewall.nix {};
    source = module.environment.etc."pf.anchors/dev.egahika.screensharing".source;
  in
  assert module == { environment.etc."pf.anchors/dev.egahika.screensharing".source = ./hosts/mac-studio/screen-sharing-firewall.pf; };
  builtins.readFile source
' | diff -u "$rules" -
diff -u - "$rules" <<'PF'
block drop in quick on ! lo0 proto tcp from any to any port 5900
PF
if [[ $(uname -s) == Darwin ]]; then
  /sbin/pfctl -nf "$rules"
fi
