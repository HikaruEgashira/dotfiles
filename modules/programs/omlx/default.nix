{ lib, pkgs, ... }:
let
  limits = {
    cache = {
      ssd_cache_max_size = "16GB";
      # 重みと d3-mini で GPU 上限 224 GiB のうち約 208 GiB を使う
      hot_cache_max_size = "8GB";
    };
    idle_timeout.idle_timeout_seconds = 1800;
  };
in
{
  imports = [
    # 既定モデルが未設定の pi は一覧の先頭を使うため、server に無いモデルを載せると 404 になる
    ((import ../../../lib/hm-managed-files.nix { inherit pkgs lib; }).files "PiOmlx" [
      {
        rel = ".pi/agent/models.json";
        source = ./pi-models.json;
      }
    ])
  ];

  # 管理 API でキャッシュ設定を更新すると、推論中のモデルも unload される。
  home.activation.omlxLimits = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${pkgs.python3}/bin/python3 -I ${./merge-settings.py} ${lib.escapeShellArg (builtins.toJSON limits)}
  '';
}
