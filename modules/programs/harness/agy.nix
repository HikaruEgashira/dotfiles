{
  config,
  pkgs,
  lib,
  ...
}:

let
  home = config.home.homeDirectory;
  managed = pkgs.writeText "agy-settings.json" (
    builtins.toJSON {
      agentMode = "auto";
      enableTerminalSandbox = true;
      toolPermission = "proceed-in-sandbox";
      artifactReviewPolicy = "always-proceed";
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
        deny = [
          "read_file(${home}/.config/secrets)"
          "read_file(${home}/.ssh)"
          "read_file(${home}/.aws)"
        ];
      };
    }
  );
in
lib.mkMerge [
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
      # #513 retired this managed ask rule, but it may remain in settings written by earlier activations.
      if ${pkgs.jq}/bin/jq -s '
        .[0] as $live | .[1] as $m
        | ($live * ($m | del(.permissions)))
        | .permissions = (reduce ("allow","ask","deny") as $k
            (($live.permissions // {});
             .[$k] = ((($live.permissions[$k] // []) + $m.permissions[$k]) | unique)))
        | .permissions.ask -= ["command(nix run .#switch)"]
      ' "$f" ${managed} > "$tmp"; then
        $DRY_RUN_CMD mv "$tmp" "$f"
      else
        rm -f "$tmp"
        echo "agySettings: $f is not valid JSON; left untouched" >&2
      fi
    '';
  }
]
