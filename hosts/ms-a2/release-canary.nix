{ pkgs, ... }:
let
  program = ./release-canary.py;
  command = "${pkgs.python3}/bin/python3 ${program}";
in
{
  systemd.services.hikaevi-release-canary = {
    wantedBy = [ "multi-user.target" ];
    environment.CANARY_GENERATIONS = "${./canary-generations}";
    serviceConfig = {
      DynamicUser = true;
      StateDirectory = "hikaevi-release-canary";
      RuntimeDirectory = "hikaevi-release-canary";
      StateDirectoryMode = "0700";
      RuntimeDirectoryMode = "0700";
      ExecStart = "${command} serve";
      Restart = "on-failure";
      ProtectHome = true;
      ProtectSystem = "strict";
      PrivateNetwork = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      NoNewPrivileges = true;
    };
  };
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "hikaevi-release-canary" ''
      exec ${command} "$@"
    '')
  ];
}
