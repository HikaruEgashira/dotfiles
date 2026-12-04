{ pkgs, ... }:
{
  systemd = {
    services.ms-a2-pull-cd = {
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
    timers.ms-a2-pull-cd = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitInactiveSec = "2min";
        Unit = "ms-a2-pull-cd.service";
      };
    };

    services.ms-a2-rollback = {
      description = "Roll ms-a2 back to the previous generation on request";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      restartIfChanged = false;
      path = with pkgs; [
        coreutils
        git
        nix
        systemd
      ];
      serviceConfig = {
        Type = "oneshot";
        StateDirectory = "ms-a2-rollback";
        StateDirectoryMode = "0700";
        WorkingDirectory = "/var/lib/ms-a2-rollback";
        UMask = "0077";
        TimeoutStartSec = "5min";
      };
      script = builtins.readFile ./rollback.sh;
    };
    timers.ms-a2-rollback = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "30s";
        OnUnitInactiveSec = "15s";
        AccuracySec = "1s";
        Unit = "ms-a2-rollback.service";
      };
    };
  };
}
