{ pkgs, ... }:
let
  program = ./release-canary.ts;
  command = "${pkgs.bun}/bin/bun --no-install --no-env-file --config=/dev/null ${program}";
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
