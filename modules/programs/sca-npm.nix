{ pkgs, ... }:
let
  verified = pkgs.replaceVars ../../scripts/sca-npm-ci.py { npmCli = "${pkgs.nodejs}/bin/npm"; };
  replay = pkgs.writeShellScript "approved-npm-ci" ''
    exec ${pkgs.python3}/bin/python3 ${verified} "$@"
  '';
  dispatch = ../../scripts/sca-npm-dispatch.sh;
  wrapper =
    name:
    pkgs.writeShellScript "managed-${name}" ''
      exec ${pkgs.bash}/bin/bash ${dispatch} ${name} ${pkgs.nodejs}/bin/${name} ${replay} ${./sca-npm-enrollments.txt} "$@"
    '';
in
{
  home.file = {
    ".local/bin/sca-npm-ci" = {
      source = verified;
      executable = true;
    };
    ".config/ai-sandbox/bin/npm".source = wrapper "npm";
    ".config/ai-sandbox/bin/npx".source = wrapper "npx";
  };
}
