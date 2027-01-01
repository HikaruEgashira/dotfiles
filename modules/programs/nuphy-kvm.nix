{
  config,
  lib,
  pkgs,
  ...
}:

let
  aquaBin = "${config.xdg.dataHome}/aquaproj-aqua/bin";
in
lib.mkIf pkgs.stdenv.isDarwin {
  # Caps 単押し (F13) でカーソルパッドを出す。Accessibility 許可が要る
  launchd.agents.nuphy-snap = {
    enable = true;
    config = {
      Label = "dev.egahika.nuphy-snap";
      ProgramArguments = [ "${aquaBin}/snap" ];
      RunAtLoad = true;
      KeepAlive = true;
      ProcessType = "Interactive";
      EnvironmentVariables = {
        HOME = config.home.homeDirectory;
        PATH = "${aquaBin}:${pkgs.aqua}/bin:/usr/bin:/bin:/usr/sbin:/sbin";
      }
      // lib.filterAttrs (k: _: lib.hasPrefix "AQUA_" k) config.home.sessionVariables;
      StandardOutPath = "${config.home.homeDirectory}/.cache/nuphy-snap.log";
      StandardErrorPath = "${config.home.homeDirectory}/.cache/nuphy-snap.log";
    };
  };
}
