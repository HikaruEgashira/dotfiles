{
  imports = [
    ../linux/home.nix
    ./windows.nix
  ];

  dotfiles.ghtkn.dpapi.enable = true;
}
