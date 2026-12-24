# managed settings はユーザーの settings.json より優先され、Claude Code やツールの書き込みで消えない
{
  config,
  lib,
  pkgs,
  ...
}:

let
  direct = config.networking.hostName == "Mac-Studio";
  endpoint = "https://otel.gh-intel.com";
  headers = pkgs.writeShellScript "claude-otel-access-headers" ''
    set -euo pipefail
    ${lib.getExe pkgs.cloudflared} access token -app=${endpoint} |
      ${lib.getExe pkgs.jq} -Rse 'rtrimstr("\n") | select(test("^[A-Za-z0-9_-]+[.][A-Za-z0-9_-]+[.][A-Za-z0-9_-]+$")) | {"cf-access-token": .}'
  '';
  managedSettings = pkgs.writeText "claude-managed-settings.json" (
    builtins.toJSON (
      {
        env = {
          CLAUDE_CODE_EXPERIMENTAL_CODE_MODE = "1";
          CLAUDE_CODE_ENABLE_TELEMETRY = "1";
          DISABLE_TELEMETRY = "1";
          DISABLE_ERROR_REPORTING = "1";
          OTEL_METRICS_EXPORTER = "otlp";
          OTEL_LOGS_EXPORTER = "otlp";
          OTEL_EXPORTER_OTLP_PROTOCOL = "http/json";
          OTEL_EXPORTER_OTLP_ENDPOINT = if direct then endpoint else "http://127.0.0.1:4318";
          OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE = "delta";
          OTEL_METRIC_EXPORT_INTERVAL = "10000";
        };
        syncClaudeAiSkills = false;
        # 同じ内容を下の CLAUDE.md で全 config dir に配るため、ユーザー層の写しは二重に読ませない
        claudeMdExcludes = [ "${config.users.users.${config.system.primaryUser}.home}/.claude/CLAUDE.md" ];
        language = "japanese";
        # T3 Code など wrapper を通らない起動と全 config dir に効かせるため、OS 層で配る
        autoMode = builtins.fromJSON (builtins.readFile ../programs/harness/claude/auto-mode.json);
      }
      // lib.optionalAttrs direct { otelHeadersHelper = toString headers; }
    )
  );
  dir = "/Library/Application Support/ClaudeCode";
in
{
  system.activationScripts.postActivation.text = lib.mkAfter ''
    install -d -m 755 -o root -g wheel "${dir}"
    install -m 644 -o root -g wheel ${../programs/harness/AGENTS.md} "${dir}/CLAUDE.md"
    install -m 644 -o root -g wheel ${managedSettings} "${dir}/managed-settings.json"
  '';
}
