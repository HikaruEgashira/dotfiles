# 全 Mac で fleetd が消えたことを確認したら、この module ごと消す (docs/launchd.md「撤去済み」)
{ lib, ... }:

{
  # 失敗しても残りの activation は続ける。次の switch でやり直す
  system.activationScripts.postActivation.text = lib.mkAfter ''
    PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/bash ${./fleet-retire.sh} || echo "WARNING: fleetd is not removed" >&2
  '';
}
