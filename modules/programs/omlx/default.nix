{ lib, pkgs, ... }:
let
  pi = builtins.fromJSON (builtins.readFile ./pi-models.json);
  ds4f = lib.findSingle (m: m.id == "ds4f") null null pi.providers.omlx.models;
  limits = {
    ds4fContext = ds4f.contextWindow;
    cache = {
      ssd_cache_max_size = "16GB";
      # 他の agent の作業にメモリを残す。SSD からの復元で足りる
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
    run ${pkgs.bun}/bin/bun --no-install ${./merge-settings.ts} ${lib.escapeShellArg (builtins.toJSON limits)}
  '';
}
