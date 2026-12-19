# 常時稼働の ms-a2 から mac-studio を観測し、Air のスリープ中も到達性の記録を途切れさせない。
# 手順と判断は docs/operations.md 4.11。外部への送信は /etc/credstore/tailnet-observer.* を置いたときだけ。
{ config, pkgs, ... }:
{
  systemd.services.tailnet-observer = {
    description = "Observe mac-studio tailnet reachability from ms-a2";
    after = [ "tailscaled.service" ];
    path = [
      config.services.tailscale.package
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    environment.OBSERVER_DECIDE = "${./tailnet-observer.jq}";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.bash}/bin/bash ${./tailnet-observer.sh}";
      DynamicUser = true;
      StateDirectory = "tailnet-observer";
      StateDirectoryMode = "0700";
      ImportCredential = "tailnet-observer.*";
      TimeoutStartSec = "50s";
      SyslogLevelPrefix = true;
      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
      RestrictNamespaces = true;
      LockPersonality = true;
      SystemCallArchitectures = "native";
    };
  };
  systemd.timers.tailnet-observer = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "60s";
      AccuracySec = "5s";
      Unit = "tailnet-observer.service";
    };
  };
}
