{
  config,
  lib,
  pkgs,
  ...
}:
let
  aquaDir = "${config.xdg.configHome}/aqua";
  arealPayload = builtins.toJSON {
    instanceId = "acpRegistry_areal";
    displayName = "AReaL";
    commandPath = "${config.xdg.dataHome}/aquaproj-aqua/bin/areal";
    commandArgs = [
      "acp"
      "--append-system-prompt-file"
      "${config.xdg.configHome}/areal/AGENTS.md"
    ];
    # T3 Code launches local ACP commands without sourcing hm-session-vars.sh, so pass Aqua config explicitly.
    environment = [
      {
        name = "AQUA_GLOBAL_CONFIG";
        value = "${aquaDir}/aqua.yaml";
        sensitive = false;
      }
      {
        name = "AQUA_POLICY_CONFIG";
        value = "${aquaDir}/aqua-policy.yaml";
        sensitive = false;
      }
      {
        name = "AQUA_ENFORCE_CHECKSUM";
        value = "true";
        sensitive = false;
      }
      {
        name = "AQUA_ENFORCE_REQUIRE_CHECKSUM";
        value = "true";
        sensitive = false;
      }
    ];
  };
in
{
  home = {
    # policy.json を置けない host (root 無し) でも PostHog と Axiom への relay trace を止める
    sessionVariables = {
      T3CODE_TELEMETRY_ENABLED = "false";
      T3CODE_OTEL_SDK_DISABLED = "true";
    };

    activation = {
      # T3 Code opens theme files with O_NOFOLLOW, so store symlinks from home.file are skipped
      t3codeThemes = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        $DRY_RUN_CMD /usr/bin/install -d -m 755 "$HOME/.t3/userdata/themes"
        $DRY_RUN_CMD /usr/bin/install -m 644 ${./themes}/*.json "$HOME/.t3/userdata/themes/"
      '';

      t3codeProviders = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        $DRY_RUN_CMD ${pkgs.python3}/bin/python3 -I ${./merge-settings.py} \
          "$HOME/.t3/userdata/settings.json" \
          ${lib.escapeShellArg arealPayload}
      '';
    };
  };
}
