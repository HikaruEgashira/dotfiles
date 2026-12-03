{ pkgs, ... }:
{
  systemd.services.ms-a2-pull-cd = {
    description = "Reconcile ms-a2 with protected dotfiles main";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    restartIfChanged = false;
    path = with pkgs; [
      coreutils
      git
      gnugrep
      nix
      systemd
    ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "ms-a2-pull-cd";
      StateDirectoryMode = "0700";
      WorkingDirectory = "/var/lib/ms-a2-pull-cd";
      UMask = "0077";
      TimeoutStartSec = "2h";
    };
    script = builtins.readFile ./pull-cd.sh;
  };
  systemd.timers.ms-a2-pull-cd = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitInactiveSec = "2min";
      Unit = "ms-a2-pull-cd.service";
    };
  };
}
