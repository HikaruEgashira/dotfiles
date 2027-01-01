{
  config,
  lib,
  pkgs,
  ...
}:

{
  launchd.agents.resource-audit = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    enable = true;
    config = {
      Label = "dev.egahika.resource-audit";
      ProgramArguments = [
        "${pkgs.bun}/bin/bun"
        "--no-install"
        "--no-env-file"
        "--config=/dev/null"
        "${../../scripts/resource-audit.ts}"
      ];
      StartInterval = 10 * 60;
      RunAtLoad = true;
      ProcessType = "Background";
      EnvironmentVariables = {
        PATH = "/usr/bin:/bin:/usr/sbin:/sbin";
        XDG_STATE_HOME = config.xdg.stateHome;
      };
    };
  };

  launchd.agents.disk-maintenance = {
    enable = true;
    config = {
      Label = "dev.egahika.disk-maintenance";
      ProgramArguments = [ "${config.home.homeDirectory}/dotfiles/scripts/disk-maintenance.sh" ];
      # 週次だと一日で数 GB 増える使い方に追いつかない。空き率で発火を抑えるので 6h 毎に見る
      StartInterval = 6 * 60 * 60;
      RunAtLoad = true;
      EnvironmentVariables = {
        PATH =
          lib.makeBinPath [
            pkgs.coreutils
            pkgs.findutils
            pkgs.gawk
            pkgs.gh
            pkgs.git
            pkgs.podman
            pkgs.bun
            pkgs.uv
          ]
          + ":/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";
      };
      StandardOutPath = "${config.home.homeDirectory}/.cache/disk-maintenance.log";
      StandardErrorPath = "${config.home.homeDirectory}/.cache/disk-maintenance.err";
    };
  };
}
