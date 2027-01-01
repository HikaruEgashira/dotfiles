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

    omlx = {
      enable = true;
      config = {
        Label = "dev.egahika.omlx";
        # ds4f-mac の scripts/omlx-patch.sh が置く wrapper を優先する。wrapper は overlay と app の版が
        # 違えば無改造の omlx-cli を起動する。未導入の端末では omlx-cli を直接起動する
        ProgramArguments = [
          "/bin/sh"
          "-c"
          "if [ -x \"$0\" ]; then exec \"$0\" \"$@\"; fi; exec \"${home}/Applications/oMLX.app/Contents/MacOS/omlx-cli\" \"$@\""
          "${home}/.omlx/bin/omlx-patched"
          "serve"
          "--model-dir"
          "${home}/.omlx/models"
          "--host"
          "127.0.0.1"
          "--port"
          "18372"
          "--headless"
        ];
        RunAtLoad = true;
        KeepAlive = true;
        StandardOutPath = "${home}/.cache/omlx.log";
        StandardErrorPath = "${home}/.cache/omlx.err";
      };
    };

    versailles-index = {
      enable = true;
      config = {
        Label = "dev.egahika.versailles-index";
        ProcessType = "Background";
        ProgramArguments = [
          "${pkgs.python3}/bin/python3"
          "-I"
          "-B"
          "${./versailles-index.py}"
          "${pkgs.ffmpeg}/bin/ffmpeg"
        ];
        RunAtLoad = true;
        KeepAlive = true;
        Umask = 63;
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
