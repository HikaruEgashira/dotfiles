{
  config,
  pkgs,
  lib,
  dotfilesPath,
  ...
}:

let
  ledger = import "${dotfilesPath}/lib/ledger.nix" { inherit lib; };
  registry = import "${dotfilesPath}/lib/package-registry.nix" { inherit pkgs lib; };
in
{
  options.dotfiles.thinClient = lib.mkEnableOption "画面操作と SSH の入口に要る package だけを入れる。開発ツールは mac-studio で使う";

  config.home.packages = ledger.pkgsOf (
    if config.dotfiles.thinClient then registry.thin else registry.all
  );
}
