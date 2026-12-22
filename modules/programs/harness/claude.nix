{
  config,
  pkgs,
  lib,
  ...
}:

lib.mkMerge [
  ((import ../../../lib/hm-managed-files.nix { inherit pkgs lib; }).files "Claude" [
    {
      rel = ".claude/bin/claude-caffeinate.sh";
      source = ./claude/bin/claude-caffeinate.sh;
      executable = true;
    }
  ])
  (
    let
      plenoMod = pkgs.runCommand "claude-pleno-theme" { } ''
        cp -r ${./claude/mods/pleno-theme} $out
        chmod -R u+w $out
        { printf 'export default '; cat ${../t3code/themes/pleno.json}; printf ';\n'; } > $out/hooks/palette.ts
      '';
    in
    {
      # The plugin loader rejects files that resolve outside the plugin dir, so store symlinks cannot be used.
      home.activation.claudePlenoTheme = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        dest="$HOME/.claude/skills/pleno-theme"
        $DRY_RUN_CMD ${pkgs.rsync}/bin/rsync -r --delete --chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r --exclude=.claude-plugin/types ${plenoMod}/ "$dest/"
      '';

      # Claude Code の sandbox は、起動時に見た保護対象の link の target が変わると Bash の後に link を消す (#407)。
      # Home Manager の link は世代ごとに target が変わるため、通常ファイルを置く。
      home.activation.claudeInstructions = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        $DRY_RUN_CMD ${pkgs.bash}/bin/bash ${./claude/install-instructions.sh} ${./AGENTS.md} "$HOME/.claude/CLAUDE.md"
      '';

      launchd.agents.claude-caffeinate = {
        enable = true;
        config = {
          Label = "com.claude.caffeinate";
          ProgramArguments = [ "${config.home.homeDirectory}/.claude/bin/claude-caffeinate.sh" ];
          RunAtLoad = true;
          KeepAlive = true;
          StandardOutPath = "${config.home.homeDirectory}/.claude/logs/caffeinate.log";
          StandardErrorPath = "${config.home.homeDirectory}/.claude/logs/caffeinate.log";
        };
      };
    }
  )
]
