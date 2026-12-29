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
    ../../modules/darwin/fleet-retire.nix
  ];
  dotfiles.secretive = true;
  # シンクライアントなので開発ツールを置かない
  dotfiles.xcode = false;
}
