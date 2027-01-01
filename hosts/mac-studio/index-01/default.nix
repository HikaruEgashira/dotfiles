{ pkgs, ... }:

let
  # launchd の起動引数を同じ store パスに保ち、受信中の再起動を避ける。
  receiver = builtins.path {
    path = ./receiver.py;
    name = "versailles-index.py";
  };
in
{
  launchd.agents.versailles-index = {
    enable = true;
    config = {
      Label = "dev.egahika.versailles-index";
      ProcessType = "Background";
      ProgramArguments = [
        "${pkgs.python3}/bin/python3"
        "-I"
        "-B"
        "${receiver}"
        "${pkgs.ffmpeg}/bin/ffmpeg"
      ];
      RunAtLoad = true;
      KeepAlive = true;
      Umask = 63;
    };
  };
}
