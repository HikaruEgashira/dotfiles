_:

{
  imports = [
    ../../modules/darwin/system.nix
    ../../modules/darwin/org-baseline.nix
    ../../modules/darwin/nix.nix
    ../../modules/darwin/security.nix
    ../../modules/darwin/native-apps.nix
    ../../modules/darwin/claude-code.nix
    ../../modules/darwin/t3code.nix
    ../../modules/darwin/telemetry.nix
    ../../modules/darwin/tailscale-ssh.nix
    ../../modules/darwin/fleet.nix
    ../../modules/darwin/sudo-agent-auth.nix
  ];

  # 外出先のスマホと macbook-air の通信を自宅回線から出す。低区分の ms-a2 は経由させない
  dotfiles.tailscaleExitNode = true;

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
