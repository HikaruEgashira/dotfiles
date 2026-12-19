#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

check_scope() {
  local target=$1 expected=$2 actual
  # shellcheck disable=SC2016 # Nix expands the attribute and path expressions.
  actual=$(nix eval --offline --no-write-lock-file --json ".#$target" --apply '
    c:
    let
      text = c.home.file.".aws/config".text or "";
      args = agent: c.launchd.agents.${agent}.config.ProgramArguments or [];
      source = "device-fleet-observe-sso";
      contains = value: builtins.replaceStrings [value] [""] text != text;
    in [
      c.dotfiles.aws.enable
      c.dotfiles.aws.fleetObserve.enable
      (contains "[profile device-fleet-observe-sso]")
      (contains "[profile device-fleet-observe]")
      (contains "region = ap-northeast-1\nsso_session = hikae\nsso_account_id = 607106784884\nsso_role_name = DeviceFleetObserve")
      (contains "credential_process = ${c.home.homeDirectory}/.local/bin/aws-cred-client ${source}")
      (builtins.elem source (args "aws-cred-agent"))
      (builtins.elem source (args "aws-cred-admin-agent"))
    ]')
  if [[ "$actual" != "$expected" ]]; then
    echo "FAIL: $target Fleet observer scope $actual, expected $expected" >&2
    exit 1
  fi
  echo "ok: $target Fleet observer scope"
}

disabled='[false,false,false,false,false,false,false,false]'
check_scope 'homeConfigurations.hikae@mac-studio.config' '[true,true,true,true,true,true,true,false]'
check_scope 'homeConfigurations.hikae.config' "$disabled"
check_scope 'homeConfigurations.hikae@wsl.config' '[true,false,false,false,false,false,false,false]'
check_scope 'nixosConfigurations.ms-a2.config.home-manager.users.hikae' "$disabled"
