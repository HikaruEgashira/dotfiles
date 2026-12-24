# GitHub 認証を GitHub App の user access token (8h) に統一する。
# 背景: 2026-10-31 に個人の REST quota (5000/h) が別ホストの長期 token に毎時食い潰され、
# 全 OAuth / GitHub App 認可を revoke した。長期 token を端末に置かない構成に切り替える。
# token は agent backend が暗号化して保持し、`gh` wrapper (lib/package-registry.nix) と
# git credential helper (git.nix) が `ghtkn exec` / `ghtkn git-credential` で取り出す。
# refresh token は agent backend でしか使えないため、8h 毎の device flow を避けて
# 自動更新するには agent を launchd で常駐させ、login 後に 1 回 unlock する。
# unlock は passphrase を永続化しない設計なので `ghtkn agent unlock --enable-refresh` を手で実行する。
# WSL だけは dpapi.enable で、Windows の DPAPI で暗号化した passphrase から agent の起動ごとに自動で解除する。
# linux (WSL) は root が容易に取れる環境なので refresh token を有効化しない (ghauth.sh)。
#
# App の階層 (docs/security/threat-model.md F7):
#   ghtkn-hikae          開発用。workflows / actions write も持つ。sandbox の agent も既定 socket から使う
#   ghtkn-hikae-readonly シンクライアント (macbook-air, ms-a2) 用
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.dotfiles.ghtkn;
  home = config.home.homeDirectory;
  inherit (cfg) readonly;
  appName = if readonly then "HikaruEgashira/ghtkn-hikae-readonly" else "HikaruEgashira/ghtkn-hikae";
  schema = "# yaml-language-server: $schema=https://raw.githubusercontent.com/suzuki-shunsuke/ghtkn/main/json-schema/ghtkn.json";
  apps =
    if readonly then
      ''
        # 書き込み権限を持たない App。シンクライアントに push 可能な token を置かない
        apps:
          - name: ${appName}
            client_id: Iv23liLdZ6iYl41g70Rp
      ''
    else
      ''
        # App: https://github.com/settings/apps/ghtkn-hikae (Device Flow 有効、HikaruEgashira / plenoai / gh-intel に install)
        apps:
          - name: ${appName}
            client_id: Iv23li4HDmrucWZqsdP4
          # App: ghtkn-potato (account: jarman-potato, gh-intel-e2e / BinaryBaconLabs に install)
          - name: jarman-potato
            client_id: Iv23lifOlYpSnmUdsUuA
      '';
  # After= は process の起動しか待たず、VM 再起動後は古い socket file も残るので、応答するまで待つ
  waitForAgent = pkgs.writeShellScript "ghtkn-wait-agent" ''
    for _ in {1..30}; do
      ${pkgs.ghtkn}/bin/ghtkn info 2>/dev/null | ${pkgs.jq}/bin/jq -e '.agent.running' >/dev/null 2>&1 && exit 0
      ${pkgs.coreutils}/bin/sleep 1
    done
    echo "ghtkn-unlock: ghtkn agent did not start listening. ghauth still unlocks by hand" >&2
    exit 1
  '';
in
{
  options.dotfiles.ghtkn = {
    readonly = lib.mkEnableOption "the read-only GitHub App as the only ghtkn app (thin client)";
    dpapi = {
      enable = lib.mkEnableOption "DPAPI で保管した passphrase で ghtkn agent を解除する helper (WSL 専用)";
      dir = lib.mkOption {
        type = lib.types.str;
        readOnly = true;
        default = "${config.xdg.dataHome}/ghtkn-dpapi";
        description = "helper と保管値の置き場所。ai-sandbox は dir ごと deny する";
      };
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = cfg.dpapi.enable -> pkgs.stdenv.hostPlatform.isLinux;
          message = "dotfiles.ghtkn.dpapi.enable は WSL 専用";
        }
      ];

      xdg.configFile."ghtkn/ghtkn.yaml".text = ''
        ${schema}
        # Client ID は秘密ではない (device flow は client secret を使わない)。
        ${apps}
        backend:
          type: agent
      '';

      # `GHTKN_GITHUB_TOKEN` を export すれば一時的に PAT へ切替できる (configuration.md)。
      home.sessionVariables.GHTKN_APP = appName;

      # 人間が叩く唯一の認証入口。agent の起動と unlock を吸収して device flow へ入る
      home.file.".local/bin/ghauth" = {
        text = builtins.readFile ./ghtkn/ghauth.sh;
        executable = true;
      };

      # `ghtkn agent stop` は exit 0 なので SuccessfulExit=false で crash だけ再起動する
      # linux (WSL) も同じ常駐を systemd user service で持つ。exit 0 の stop では再起動しない
      systemd.user.services.ghtkn-agent = lib.mkIf (pkgs ? ghtkn && pkgs.stdenv.hostPlatform.isLinux) {
        Unit.Description = "ghtkn agent";
        Service = {
          ExecStart = "${pkgs.ghtkn}/bin/ghtkn agent start";
          Restart = "on-failure";
        };
        Install.WantedBy = [ "default.target" ];
      };

      launchd.agents = lib.mkIf (pkgs ? ghtkn && pkgs.stdenv.hostPlatform.isDarwin) {
        ghtkn-agent = {
          enable = true;
          config = {
            Label = "dev.egahika.ghtkn-agent";
            ProgramArguments = [
              "${pkgs.ghtkn}/bin/ghtkn"
              "agent"
              "start"
            ];
            RunAtLoad = true;
            KeepAlive.SuccessfulExit = false;
            StandardOutPath = "${home}/Library/Logs/ghtkn-agent.log";
            StandardErrorPath = "${home}/Library/Logs/ghtkn-agent.log";
          };
        };
      };
    }

    (lib.mkIf (cfg.dpapi.enable && pkgs ? ghtkn) {
      # ~/.local/bin は codex sandbox から読めるので、保管値と同じ deny 対象の dir に置く
      home.file."${cfg.dpapi.dir}/ghtkn-unlock".source = pkgs.writeShellScript "ghtkn-unlock" ''
        exec ${pkgs.python3}/bin/python3 -I ${./ghtkn/dpapi-unlock.py} \
          --ghtkn ${pkgs.ghtkn}/bin/ghtkn \
          --powershell /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
          --store ${lib.escapeShellArg "${cfg.dpapi.dir}/passphrase.dpapi"} \
          "$@"
      '';

      # default.target に入れると oneshot の完了まで login が待つので、agent からだけ wants する。
      # Wants は失敗を伝播しない。RemainAfterExit を付けないので agent の再起動でも解除し直す
      systemd.user.services.ghtkn-unlock = {
        Unit = {
          Description = "Unlock ghtkn agent with the DPAPI-protected passphrase";
          After = [ "ghtkn-agent.service" ];
        };
        Service = {
          Type = "oneshot";
          ExecStartPre = "${waitForAgent}";
          ExecStart = "${cfg.dpapi.dir}/ghtkn-unlock unlock";
          # oneshot の既定は無期限。helper 自身の timeout (復号 60 秒 + 解除 60 秒) と待機より長くする
          TimeoutStartSec = 180;
        };
        Install.WantedBy = [ "ghtkn-agent.service" ];
      };
    })
  ];
}
