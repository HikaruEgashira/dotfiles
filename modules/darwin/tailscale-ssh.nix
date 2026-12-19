# GUI 版 (macsys) は Tailscale SSH server を持たないため OSS の tailscaled に置き換える
{
  config,
  lib,
  pkgs,
  ...
}:

let
  # socket を省くと CLI は GUI 版の daemon に繋がり、OSS 側の state も --ssh も GUI 版に向いてしまう
  ts = "${pkgs.tailscale}/bin/tailscale --socket=/var/run/tailscaled.socket";
  jq = "${pkgs.jq}/bin/jq";
  gui = "/Applications/Tailscale.app";
  state = "${ts} status --json 2>/dev/null | ${jq} -r '.BackendState // empty'";

  # GUI 版が残る間は utun と経路を奪い合わないよう userspace で並走させる。SSH は netstack が終端する
  # 既定は state に保存された乱数ポートで、上流の firewall で許可するポートが定まらない
  port = lib.optionalString (
    config.dotfiles.tailscalePort != null
  ) " --port=${toString config.dotfiles.tailscalePort}";
  # /bin/sh から Mach-O 本体を直接 exec し、TCC の確認画面と許可の識別子を tailscaled にする (lib/tailscaled-tcc.nix)
  tailscaled = import ../../lib/tailscaled-tcc.nix pkgs;
  daemon = lib.concatStringsSep "; " [
    # makeWrapper が足していた lsof (localapi の接続元照合に使う) を引き継ぐ
    "export PATH=${pkgs.lsof}/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    "if [ -d ${gui} ]; then exec ${tailscaled}/bin/tailscaled --tun=userspace-networking${port}; fi"
    "exec ${tailscaled}/bin/tailscaled${port}"
  ];

  # OSS 側が tailnet に載ったのを確認してから GUI 版を外すので、移行中に tailnet から落ちない
  retire = pkgs.writeShellScript "tailscale-gui-retire" ''
    set -u
    [ -d ${gui} ] || exit 0
    [ "$(${state})" = Running ] || exit 0
    ${ts} set --ssh || exit 0
    /usr/sbin/scutil --nc list | /usr/bin/sed -n 's/.*"\(Tailscale[^"]*\)".*/\1/p' | while read -r svc; do
      /usr/sbin/scutil --nc stop "$svc" || true
    done
    /usr/bin/pkill -x Tailscale || true
    /bin/rm -rf ${gui}
    /bin/launchctl kickstart -k system/com.tailscale.tailscaled
  '';
in
{
  options.dotfiles.tailscaleExitNode = lib.mkEnableOption "exit node の広告";
  options.dotfiles.tailscalePort = lib.mkOption {
    type = lib.types.nullOr lib.types.port;
    default = null;
    description = "tailscaled の WireGuard UDP ポート。null は tailscaled の既定";
  };

  config = {
    dotfiles.tailscaleGui = false;
    services.tailscale.enable = true;

    launchd.daemons = {
      # nix-darwin が /bin/sh -c "wait4path && exec <command>" で包む。中も /bin/sh なので連鎖に nix の bash が入らない
      tailscaled.command = lib.mkForce "/bin/sh -c ${lib.escapeShellArg daemon}";
      tailscaled.serviceConfig.KeepAlive = true;
      tailscale-gui-retire.serviceConfig = {
        Label = "dev.egahika.tailscale-gui-retire";
        ProgramArguments = [ "${retire}" ];
        RunAtLoad = true;
        StartInterval = 60;
        StandardOutPath = "/var/log/tailscale-gui-retire.log";
        StandardErrorPath = "/var/log/tailscale-gui-retire.log";
      };
    };

    # 端末の VPN は Tailscale だけなので、tailnet の DNS (NextDNS 統合と MagicDNS) を常に system resolver にする
    # 未ログインなら login を開始して承認 URL を出すだけにし、承認後の収束は retire daemon に任せる
    system.activationScripts.postActivation.text = lib.mkAfter ''
      for _ in 1 2 3 4 5 6 7 8 9 10; do
        [ -n "$(${state})" ] && break
        sleep 1
      done
      case "$(${state})" in
        Running) ${ts} set --ssh --advertise-exit-node=${lib.boolToString config.dotfiles.tailscaleExitNode} --accept-dns=true ;;
        *)
          ${ts} login --ssh --timeout=10s >/dev/null 2>&1 || true
          url=$(${ts} status --json 2>/dev/null | ${jq} -r '.AuthURL // empty')
          echo "tailscale: approve this device at ''${url:-<no AuthURL; see tailscale status>}" >&2
          ;;
      esac
    '';
  };
}
