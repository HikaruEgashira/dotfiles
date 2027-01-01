# mac-studio だけで動かす常駐。script と実行の宣言を store に置き、sandbox から書き換えられないようにする
{ config, pkgs, ... }:

let
  home = config.home.homeDirectory;
in
{
  launchd.agents = {
    artifact-purge = {
      enable = true;
      config = {
        Label = "dev.egahika.artifact-purge";
        ProcessType = "Background";
        ProgramArguments = [
          "/bin/bash"
          "-p"
          "${./artifact-purge.sh}"
        ];
        EnvironmentVariables.PURGE_GH = "${config.home.profileDirectory}/bin/gh";
        RunAtLoad = true;
        StartInterval = 60 * 60;
        StandardOutPath = "${home}/Library/Logs/artifact-purge.log";
        StandardErrorPath = "${home}/Library/Logs/artifact-purge.log";
      };
    };

    studio-t3-login = {
      enable = true;
      config = {
        Label = "dev.egahika.studio-t3-login";
        LimitLoadToSessionType = "Aqua";
        # -p は BASH_ENV と環境から継承した関数を無視させる
        ProgramArguments = [
          "/bin/bash"
          "-p"
          "${./t3-login.sh}"
        ];
        RunAtLoad = true;
      };
    };

    studio-tail-monitor = {
      enable = true;
      config = {
        Label = "dev.egahika.studio-tail-monitor";
        ProcessType = "Background";
        ProgramArguments = [
          "/bin/bash"
          "${./tail-monitor.sh}"
        ];
        EnvironmentVariables = {
          MONITOR_JQ = "${pkgs.jq}/bin/jq";
          MONITOR_FILTER = "${./tail-monitor.jq}";
        };
        RunAtLoad = true;
        StartInterval = 60;
        Umask = 63; # 077
      };
    };
  };
}
