{ pkgs, ... }:
let
  # 配布元の repo を読む道具。source.json が指す gh-intel/ms-a2 と同じ file を置く (同 repo docs/cutover.md)
  source = pkgs.writeShellApplication {
    name = "ms-a2-source";
    runtimeInputs = with pkgs; [
      aws-signing-helper
      coreutils
      curl
      git
      jq
    ];
    text = ''
      export MS_A2_SOURCE_CONFIG=''${MS_A2_SOURCE_CONFIG:-${./source.json}}
      exec ${pkgs.runtimeShell} ${./source.sh} "$@"
    '';
  };

  # gh-intel/ms-a2 を読めるようになるまで、この repo の main に従う
  fallback = pkgs.writeText "ms-a2-fallback-source.json" (
    builtins.toJSON { repository = "https://github.com/HikaruEgashira/dotfiles.git"; }
  );
in
{
  environment.systemPackages = [ source ];

  systemd = {
    services.ms-a2-pull-cd = {
      description = "Reconcile ms-a2 with gh-intel/ms-a2 main, or dotfiles main until that is readable";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      restartIfChanged = false;
      path = with pkgs; [
        coreutils
        git
        gnugrep
        nix
        source
        systemd
      ];
      environment.MS_A2_FALLBACK_SOURCE = "${fallback}";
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
        gnugrep
        nix
        source
        systemd
      ];
      # この世代の間は、今までどおりこの repo の ms-a2-rollback を合図にする
      environment.MS_A2_SOURCE_CONFIG = "${fallback}";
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
