{
  imports = [
    ./omlx
    ./agents
    ./index-01
  ];

  disabledModules = [ ../../modules/programs/claude-otel.nix ];
  dotfiles.browserAuth.bridge.enable = true;
}
