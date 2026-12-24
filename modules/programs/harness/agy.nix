{
  config,
  pkgs,
  lib,
  ...
}:

let
  home = config.home.homeDirectory;
  sandbox = config.dotfiles.aiSandbox;
  permissions = {
    allow = [
      "read_url(*)"
      "mcp(*)"
      "command(git)"
      "command(gh)"
      "command(nix)"
      "command(direnv)"
      "command(aqua)"
      "command(npm)"
      "command(npx)"
      "command(pnpm)"
      "command(bun)"
      "command(uv)"
      "command(cargo)"
      "command(go)"
      "command(make)"
      "command(jq)"
      "command(rg)"
      "command(fd)"
      "command(curl)"
      "write_file(${home}/ghq)"
      "write_file(${home}/dotfiles)"
      "write_file(/tmp)"
      "write_file(/private/tmp)"
    ];
    ask = [
      "command(git push --force)"
      "command(git push -f)"
      "command(git reset --hard)"
      "command(rm -rf)"
      "command(sudo)"
    ];
    # Claude / Codex の sandbox と同じ一覧から作り、片方だけに足した path の漏れを防ぐ
    deny =
      map (p: "read_file(${p})") (lib.unique ([ "${home}/.aws" ] ++ sandbox.secrets))
      ++ map (p: "write_file(${p})") (lib.unique (sandbox.secrets ++ sandbox.persistence));
  };
  managed = pkgs.writeText "agy-settings.json" (
    builtins.toJSON {
      inherit (config.dotfiles.agy) permissions;
      agentMode = "auto";
      enableTerminalSandbox = true;
      toolPermission = "proceed-in-sandbox";
      artifactReviewPolicy = "always-proceed";
    }
  );
in
{
  options.dotfiles.agy.permissions = lib.mkOption {
    type = lib.types.attrsOf (lib.types.listOf lib.types.str);
    readOnly = true;
    internal = true;
    description = "agy の settings.json に書く権限";
  };

  config = lib.mkMerge [
    { dotfiles.agy = { inherit permissions; }; }
    ((import ../../../lib/hm-managed-files.nix { inherit pkgs lib; }).files "Agy" [
      {
        rel = ".gemini/config/AGENTS.md";
        source = ./AGENTS.md;
      }
    ])
    {
      # agy rewrites settings.json from /config, so merge managed keys instead of owning the file.
      home.activation.agySettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        dir="$HOME/.gemini/antigravity-cli"
        f="$dir/settings.json"
        $DRY_RUN_CMD mkdir -p "$dir"
        [ -s "$f" ] || echo '{}' > "$f"
        tmp="$(mktemp)"
        if ${pkgs.jq}/bin/jq -s -f ${./agy/merge-settings.jq} "$f" ${managed} > "$tmp"; then
          $DRY_RUN_CMD mv "$tmp" "$f"
        else
          rm -f "$tmp"
          echo "agySettings: $f is not valid JSON; left untouched" >&2
        fi
      '';
    }
  ];
}
