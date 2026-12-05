{ ... }:
{
  home.file.".local/bin/sca-npm-ci" = {
    source = ../../scripts/sca-npm-ci.py;
    executable = true;
  };
}
