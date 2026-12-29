_:

{
  imports = [
    ../../modules/darwin/system.nix
    ../../modules/darwin/org-baseline.nix
    ../../modules/darwin/nix.nix
    ../../modules/darwin/security.nix
    ../../modules/darwin/screen-sharing-firewall.nix
    ../../modules/darwin/wired-only.nix
    ../../modules/darwin/native-apps.nix
    ../../modules/darwin/claude-code.nix
    ../../modules/darwin/t3code.nix
    ../../modules/darwin/telemetry.nix
    ../../modules/darwin/tailscale-ssh.nix
    ../../modules/darwin/fleet-retire.nix
    ../../modules/darwin/sudo-agent-auth.nix
    ../../modules/darwin/gpu-memory.nix
  ];

  # 外出先のスマホと macbook-air の通信を自宅回線から出す。低区分の ms-a2 は経由させない
  dotfiles.tailscaleExitNode = true;

  # 専用 VLAN の Internal → Studio で許可する直結用ポート (docs/mac-studio-vlan.md)
  dotfiles.tailscalePort = 41641;

  # 無操作時も Tailscale の出口ノードと T3 Code への接続を維持する
  power.sleep.computer = "never";

  # hikae の sudo 再認証猶予を同一 TTY に限り 10 分にする (既定は 5 分)。他ユーザーと Air は対象外
  security.sudo.extraConfig = ''
    Defaults:hikae timestamp_type=tty, timestamp_timeout=10
  '';

  networking = {
    hostName = "Mac-Studio";
    localHostName = "Mac-Studio";
    computerName = "Mac Studio";
  };
}
