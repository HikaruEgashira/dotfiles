{
  config,
  lib,
  pkgs,
  ...
}:

let
  home = config.home.homeDirectory;
  current = "${config.xdg.stateHome}/home-manager/gcroots/current-home";
  sync = pkgs.writeShellScript "mac-studio-sync" ''
    export PATH=${
      lib.makeBinPath [
        pkgs.git
        pkgs.nix
        pkgs.coreutils
      ]
    }:/usr/bin:/bin:/usr/sbin:/sbin
    exec ${pkgs.bash}/bin/bash -p ${./sync.sh}
  '';
in
{
  # Home Manager は plist が変わると実行中のジョブも停止する。
  # スクリプトの更新は、適用成功時に切り替わる current-home 経由で次回から反映する。
  home.extraBuilderCommands = ''
    ln -s ${sync} "$out/mac-studio-sync"
  '';
  launchd.agents.mac-studio-sync = {
    enable = true;
    config = {
      Label = "dev.egahika.mac-studio-sync";
      ProgramArguments = [
        "/bin/bash"
        "-p"
        "-c"
        ''
          script=$(/usr/bin/readlink ${lib.escapeShellArg "${current}/mac-studio-sync"}) || exit 1
          [[ $script =~ ^/nix/store/[a-z0-9]{32}-mac-studio-sync$ ]] || exit 1
          exec /bin/bash -p "$script"
        ''
      ];
      StartCalendarInterval = [
        {
          Hour = 9;
          Minute = 0;
        }
      ];
      RunAtLoad = false;
      StandardOutPath = "${home}/.cache/dotfiles-sync.log";
      StandardErrorPath = "${home}/.cache/dotfiles-sync.err";
    };
  };
}
