{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.dotfiles.areal.omlx;
  omlxPayload = builtins.toJSON {
    inherit (cfg)
      endpoint
      model
      displayName
      contextWindow
      maxOutputTokens
      reasoning
      ;
  };
in
{
  options.dotfiles.areal.omlx = {
    enable = lib.mkEnableOption "local oMLX provider in ~/.areal/config.toml";
    endpoint = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:18372/v1/chat/completions";
      description = "oMLX Chat Completions endpoint URL.";
    };
    model = lib.mkOption {
      type = lib.types.str;
      default = "ds4f";
      description = "Default model ID served by oMLX.";
    };
    displayName = lib.mkOption {
      type = lib.types.str;
      default = "DeepSeek V4.1 Flash 1214 (ds4f)";
      description = "Display name for the oMLX model in AReaL.";
    };
    contextWindow = lib.mkOption {
      type = lib.types.int;
      default = 307200;
      description = "Context window tokens for the oMLX model.";
    };
    maxOutputTokens = lib.mkOption {
      type = lib.types.int;
      default = 16384;
      description = "Max output tokens for the oMLX model.";
    };
    reasoning = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether the oMLX model supports reasoning effort.";
    };
  };

  config = lib.mkMerge [
    ((import ../../../lib/hm-managed-files.nix { inherit pkgs lib; }).files "Areal" [
      {
        rel = ".config/areal/AGENTS.md";
        source = ./AGENTS.md;
      }
    ])
    {
      home.file.".local/bin/areal-acp" = {
        executable = true;
        text = ''
          #!${pkgs.runtimeShell}
          set -eu
          exec ${pkgs.bun}/bin/bun --no-install ${./areal/acp-shim.ts} \
            ${lib.escapeShellArg "${config.xdg.dataHome}/aquaproj-aqua/bin/areal"} "$@"
        '';
      };
    }
    (lib.mkIf cfg.enable {
      # AReaL refuses to write config.toml through a symlink, so merge into a regular file.
      home.activation.arealConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        $DRY_RUN_CMD ${pkgs.bun}/bin/bun --no-install ${./areal/merge-config.ts} \
          "$HOME/.areal/config.toml" \
          ${lib.escapeShellArg omlxPayload}
      '';
    })
  ];
}
