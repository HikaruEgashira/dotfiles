{ lib, pkgs, ... }:
let
  limits = {
    cache = {
      ssd_cache_max_size = "32GB";
      hot_cache_max_size = "32GB";
    };
    idle_timeout.idle_timeout_seconds = 1800;
  };
in
{
  # 管理 API でキャッシュ設定を更新すると、推論中のモデルも unload される。
  home.activation.omlxLimits = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${pkgs.python3}/bin/python3 -I ${./merge-settings.py} ${lib.escapeShellArg (builtins.toJSON limits)}
  '';
}
