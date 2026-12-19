# makeWrapper の bash を挟まない tailscaled 本体。macOS の TCC は launchd job の exec 連鎖で
# 最初の非 platform binary を責任プロセスにするので、wrapper があると確認画面と許可が「bash」に付く。
# 接続元の実行 file で tailscaled を判定する browser-auth approver も同じ path を使う。
pkgs:
pkgs.runCommand "tailscaled-tcc" { } ''
  install -D -m 555 ${pkgs.tailscale}/bin/.tailscaled-wrapped $out/bin/tailscaled
''
