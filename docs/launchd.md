# launchd Inventory

macOS の launchd に常駐するジョブの棚卸し。目的は「宣言管理 (home-manager) / 外部ツール自己管理 / vendor 常駐 / 死骸」を一覧で区別し、後から増えた野良ジョブを検知できるようにすること。操作手順は `operations.md`、設計理由は `../AGENTS.md` と各 module を参照。

## 再生成コマンド

```bash
launchctl list | awk 'NR>1 {print $0}'                 # user domain (gui/<uid>)
ls ~/Library/LaunchAgents /Library/LaunchAgents /Library/LaunchDaemons
nix run ~/dotfiles#launchd-audit                        # 野良 agent の検知
```

`launchctl list` は user domain のみ。system daemon は `sudo launchctl print system/<label>` で個別に確認する。

## user domain (`~/Library/LaunchAgents`)

| Label                                 | 管理                                                       | 起動             | 備考                                                                                                                                                                                                                            |
| ------------------------------------- | ---------------------------------------------------------- | ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `dev.egahika.ssh-agent`               | home-manager (`modules/programs/ssh.nix`)                  | 常駐             | 認証用 SSH agent (`id_ed25519`) と socket を管理                                                                                                                                                                                |
| `dev.egahika.ssh-add`                 | home-manager (`modules/programs/ssh.nix`)                  | login            | agent 起動後に鍵を登録                                                                                                                                                                                                          |
| `dev.egahika.ssh-sign-agent`          | home-manager (`modules/programs/ssh.nix`)                  | 常駐             | 署名専用 SSH agent (`id_ed25519_sign`)。sandbox に渡す唯一の ssh socket                                                                                                                                                         |
| `dev.egahika.ssh-sign-add`            | home-manager (`modules/programs/ssh.nix`)                  | login            | 署名 agent 起動後に署名鍵を登録                                                                                                                                                                                                 |
| `dev.egahika.ghtkn-agent`             | home-manager (`modules/programs/ghtkn.nix`)                | 常駐             | `ghauth` が unlock と auth を吸収                                                                                                                                                                                               |
| `dev.egahika.aws-cred-agent`          | home-manager (`modules/programs/aws.nix`)                  | 常駐             | sandbox へ短寿命 STS credential を socket で配る                                                                                                                                                                                |
| `dev.egahika.aws-cred-admin-agent`    | home-manager (`modules/programs/aws.nix`)                  | 常駐             | 管理用 AWS broker。sandbox から接続できない専用 socket を使う                                                                                                                                                                   |
| `dev.egahika.gypxy`                   | home-manager (`modules/programs/gypxy.nix`)                | 常駐             | 端末ごとの loopback で GitHub 向け git 通信を中継                                                                                                                                                                               |
| `dev.egahika.browser-auth-approver`   | home-manager (`modules/programs/browser-auth/default.nix`) | 常駐             | MacBook Air でブラウザ認証の承認要求を受ける                                                                                                                                                                                    |
| `dev.egahika.browser-auth-serve`      | home-manager (`modules/programs/browser-auth/default.nix`) | 5 分毎 + login   | MacBook Air で Tailscale Serve の設定を再適用                                                                                                                                                                                   |
| `com.superlogical.rex.server.*`       | Rex 自己管理                                               | app 起動時       | 64 hex の suffix を許容                                                                                                                                                                                                         |
| `dev.herdr.server.*`                  | herdr 自己管理                                             | server 起動時    | PID 等の suffix を許容                                                                                                                                                                                                          |
| `dev.egahika.dotfiles-sync`           | home-manager (`modules/programs/dotfiles-sync.nix`)        | 毎日 09:00       | main 追従 + 再 activation                                                                                                                                                                                                       |
| `dev.egahika.clean-worktree`          | home-manager (`modules/programs/clean-worktree.nix`)       | 毎週月 09:30     | 未ロック・clean・branch 付きでマージ済みか 7 日超未使用の worktree を削除                                                                                                                                                       |
| `dev.egahika.disk-maintenance`        | home-manager (`modules/programs/disk-maintenance.nix`)     | 6h 毎 + login    | 空き率連動の容量回収 + ghq clone 棚卸し (dry-run)                                                                                                                                                                               |
| `dev.egahika.resource-audit`          | home-manager (`modules/programs/disk-maintenance.nix`)     | 10 分毎 + login  | メモリ圧力と HOME の空き率を記録し、圧力上昇・容量不足・判定不能を通知                                                                                                                                                          |
| `dev.egahika.claude-otel-collector`   | home-manager (`modules/programs/claude-otel.nix`)          | 常駐             | Claude Code の telemetry を `127.0.0.1:4318` で受け、ディスクの queue から再送                                                                                                                                                  |
| `dev.egahika.claude-otel-refresh`     | home-manager (`modules/programs/claude-otel.nix`)          | 30 分毎 + login  | otel.gh-intel.com の Access token を更新、期限 3 日前に承認を求める                                                                                                                                                             |
| `dev.egahika.opencode-service-health` | home-manager (`modules/programs/harness/opencode.nix`)     | 毎日 09:05       | stale service の preflight (`port 49374`)                                                                                                                                                                                       |
| `dev.egahika.pi-extensions-update`    | home-manager (`modules/programs/harness/pi.nix`)           | 毎日 09:10       | npm extension の固定版と git extension の固定 SHA を再適用                                                                                                                                                                      |
| `dev.egahika.nuphy-kvm-switch`        | home-manager (`modules/programs/nuphy-kvm.nix`)            | 常駐             | Mac-Studio のみ。NuPhy の接続先に DELL の HDMI 入力を追従させる                                                                                                                                                                 |
| `dev.egahika.nuphy-snap`              | home-manager (`modules/programs/nuphy-kvm.nix`)            | 常駐             | Caps レイヤのパッド/ヒント hotkey。Accessibility 許可が必要                                                                                                                                                                     |
| `dev.egahika.artifact-purge`          | home-manager (`modules/programs/studio-agents`)            | 1 時間毎 + login | Mac Studio のみ。hikaevi-personal の Actions artifact のうち、run の中だけで使うものを 1 時間後に消す                                                                                                                           |
| `dev.egahika.omlx`                    | home-manager (`modules/programs/studio-agents`)            | 常駐             | Mac Studio のみ。`~/Applications/oMLX.app` の推論 server を `127.0.0.1:18372` で動かす。`ds4f-mac` の `omlx-patched` があればそれを使う。`/v1` だけを `tailscale serve :18372` で tailnet に中継 (MacBook Air の Versailles 用) |
| `dev.egahika.studio-t3-login`         | home-manager (`modules/programs/studio-agents`)            | login            | Mac Studio のみ。login の 90 秒後、署名を検証した T3 Code が動いていなければ起動                                                                                                                                                |
| `dev.egahika.studio-tail-monitor`     | home-manager (`modules/programs/studio-agents`)            | 1 分毎 + login   | Mac Studio のみ。T3 Code・tailscaled・休止設定の観測を `~/Library/Application Support/` に記録                                                                                                                                  |
| `com.claude.caffeinate`               | home-manager (`modules/programs/harness/claude.nix`)       | 常駐             | claude 実行中だけ sleep 抑止                                                                                                                                                                                                    |
| `com.atlassian.twg.upkeep`            | **twg 自己管理** (`twg upkeep enable`)                     | 12 分間隔        | OAuth refresh + upgrade check                                                                                                                                                                                                   |
| `dev.egahika.artex`                   | home-manager (`modules/programs/artex.nix`)                | 常駐             | `127.0.0.1:8787`、tailnet には `tailscale serve :8787` で中継 (tailnet only)                                                                                                                                                    |
| `dev.egahika.artex-postgres`          | home-manager (`modules/programs/artex.nix`)                | 常駐             | ARTEX 用 Postgres、unix socket `~/.local/share/artex/run` のみ、scram-sha-256                                                                                                                                                   |
| `com.google.GoogleUpdater.wake`       | vendor (GoogleUpdater.app)                                 | 1 時間間隔       | Chrome/Google app 更新                                                                                                                                                                                                          |

Mac Studio では `flake.nix` の `mkStudioHome` が `claude-otel.nix` を無効にするため、`dev.egahika.claude-otel-collector` と `dev.egahika.claude-otel-refresh` は起動しない。

npm extension の固定版は `modules/programs/harness/pi-npm/package.json` の `dependencies` にある。`pi-extensions-update` は `--save-exact` でその版をインストールし、`~/.pi/agent/settings.json` の `packages` に登録済みの項目へ反映する。`packages` が無い端末では設定を変えず、extension も登録しない。git extension (ponytail) は `pi update --extensions` で設定済みの SHA に戻す。版を更新するときは npm の依存定義と lockfile、または git の SHA を変更する。

twg / Rex は binary が自己更新するため home-manager に持たせない（持たせるとツール更新のたびにパスがずれ、plist を書き戻して綱引きになる）。`nix run .#launchd-audit` の許容リストに含めて drift として扱わない。

次の agent は別 repository の install script が `~/Library/LaunchAgents` に登録する。plist はその checkout のパスを含むため home-manager に持たせず、`flake.nix` の許容リストに完全一致で載せる。撤去は導入元の手順で行う。

| Label                                | 導入元                                                                                     | 起動                                   | 用途                                                         |
| ------------------------------------ | ------------------------------------------------------------------------------------------ | -------------------------------------- | ------------------------------------------------------------ |
| `dev.parsentry.discover`             | HikaruEgashira/parsentry の `scripts/install-launchd.sh` (`launchd/discover.plist.in`)     | 10 分毎 + login + `scopes.yaml` 変更時 | 期限が来た scope を調べ、scan 候補を下書きにする             |
| `dev.parsentry.web`                  | HikaruEgashira/parsentry の `scripts/install-launchd.sh` (`launchd/web.plist.in`)          | `127.0.0.1:8766` への接続時            | parsentry の画面を必要なときだけ起動する                     |
| `dev.egahika.ledger.reviewctl-serve` | HikaruEgashira/ledger の `scripts/install-launchd.sh` (`launchd/reviewctl-serve.plist.in`) | 常駐                                   | ledger の画面 (`127.0.0.1:8765`) と、同期・poller の定期実行 |

ledger のラベルの前半 (`dev.egahika.ledger`) は、端末の `config/config.toml` (git 管理外) の `launchd_label_prefix` で決まる。prefix を変えたら許容リストも直す。

GUI アプリが登録する background item は次のとおり（app 側が管理、手動操作対象外）。

| Label                                             | 由来                                         |
| ------------------------------------------------- | -------------------------------------------- |
| `com.anthropic.claudefordesktop.ShipIt`           | Claude Desktop updater                       |
| `us.zoom.updater` / `us.zoom.updater.login.check` | Zoom updater                                 |
| `com.google.GoogleUpdater.wake`                   | Google Chrome                                |
| `com.openssh.ssh-agent`                           | macOS 標準                                   |
| `io.tailscale.ipn.macsys.login-item-helper`       | Tailscale vendor pkg                         |
| `com.openai.codex-sparkle-{progress,updater}`     | Codex native updater                         |
| `jp.kiok.nani.ShipIt`                             | Nani                                         |
| `com.t3tools.t3code.ShipIt`                       | T3 Code updater                              |
| `now.typeless.desktop.ShipIt`                     | Typeless updater                             |
| `com.ollama.ollama`                               | Ollama.app の更新機能 (Squirrel)。Mac Studio |

## system domain (`/Library/LaunchDaemons`)

| Label                              | 管理                               | 起動          | 備考                                                 |
| ---------------------------------- | ---------------------------------- | ------------- | ---------------------------------------------------- |
| `org.nixos.nix-daemon`             | nix-darwin                         | 常駐          | Nix daemon                                           |
| `org.nixos.darwin-store`           | `modules/darwin/nix.nix`           | boot          | System Keychain で Store を解除・マウント            |
| `com.tailscale.tailscaled`         | `modules/darwin/tailscale-ssh.nix` | 常駐          | OSS 版 Tailscale と Tailscale SSH を提供             |
| `dev.egahika.tailscale-gui-retire` | `modules/darwin/tailscale-ssh.nix` | boot + 1 分毎 | OSS 版の接続と SSH の有効化を確認後に GUI 版を撤去   |
| `dev.egahika.gpu-memory-limit`     | `modules/darwin/gpu-memory.nix`    | boot          | Mac Studio のみ。GPU の割り当て上限を 224 GiB にする |

Store の plist は `/nix` が未マウントでも読める通常ファイルとして配置する。Determinate の daemon / store / installer hook は使用しない。cloudflared daemon / Tunnelblick は下記「撤去済み」を参照。端末の VPN は Tailscale だけを使う。Mac Studio に手で入れた Cloudflare WARP (`com.cloudflare.1dot1dot1dot1.macos.warp.daemon` + `com.cloudflare.warp.updater`) は dotfiles で管理せず、自動接続しない (`mdm.xml` の `auto_connect = 0`) 切断状態で残す。

## linux (NixOS-WSL) の systemd user service

linux host では launchd の代わりに Home Manager が systemd user service を生成する。鍵の投入は別 job を持たず `ExecStartPost` で行うので、`*-add` に相当する unit は無い。操作手順は `operations.md` §6.1。

| Unit             | 管理                                        | 起動                    | 備考                                                      |
| ---------------- | ------------------------------------------- | ----------------------- | --------------------------------------------------------- |
| `ssh-agent`      | home-manager (`modules/programs/ssh.nix`)   | 常駐                    | `dev.egahika.ssh-agent` + `ssh-add` 相当                  |
| `ssh-sign-agent` | home-manager (`modules/programs/ssh.nix`)   | 常駐                    | `dev.egahika.ssh-sign-agent` + `ssh-sign-add` 相当        |
| `ghtkn-agent`    | home-manager (`modules/programs/ghtkn.nix`) | 常駐                    | `ghauth` が `systemctl --user start` と unlock を吸収     |
| `ghtkn-unlock`   | home-manager (`modules/programs/ghtkn.nix`) | agent の起動ごとに 1 回 | WSL だけ。DPAPI の保管値で `ghtkn-agent` を解除する       |
| `gypxy`          | home-manager (`modules/programs/gypxy.nix`) | 常駐                    | 既定で有効。端末の loopback で GitHub 向け git 通信を中継 |

## 撤去済み

次の残骸は 2026-11-03 までに撤去した (#147、#210)。

| 対象                                                                        | 撤去した理由                                                           |
| --------------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| `com.google.keystone.{agent,xpcservice}`                                    | plist が空 dict だった。`/Library/Google/GoogleSoftwareUpdate` も空    |
| `com.cloudflare.cloudflared` daemon                                         | token ファイル欠落で起動失敗。CLI は nix (`pkgs.cloudflared`) で足りる |
| `net.tunnelblick.tunnelblick.tunnelblickd`、`net.tunnelblick.launcher`、app | VPN プロファイルが空。`openvpn` は nix 管理                            |

Fleet は所有者の決定 (2026-12-26) で撤去した。`org.nixos.fleet-enroll` は宣言から外したので、次の `nix run .#switch` で消える。`com.fleetdm.orbit` と `/opt/orbit` は `modules/darwin/fleet-retire.nix` が同じ switch の中で消す。全 Mac で消えたことを確認したら、この module も消す。

```bash
ls /Library/LaunchDaemons/com.fleetdm.orbit.plist /Library/LaunchDaemons/org.nixos.fleet-enroll.plist /opt/orbit   # すべて No such file
```

## 検知

`nix run .#launchd-audit` は user domain の非 Apple agent を許容リストと突き合わせ、未知のラベルを `UNKNOWN` として報告し exit 1 する。Home Manager の有効な `launchd.agents` からラベルを取得し、外部ツールの固定ラベルは `flake.nix` に列挙する。この表の編集だけでは許容リストは変わらない。

未知のラベルには、plist のパス (`plist:`) と実行ファイル (`program:`、`Program` または `ProgramArguments` の先頭) を続けて表示する。`EnvironmentVariables` と 2 番目以降の引数は secret を含みうるため表示しない。取得できない項目は `unavailable (理由)` と表示し、監査を続ける。

```text
  UNKNOWN  com.example.agent
           plist: /Users/hikae/Library/LaunchAgents/com.example.agent.plist
           program: /Applications/Example.app/Contents/MacOS/agent
```

### 未知のラベルの導入元を調べる

1. `plist:` の場所を見る。`~/Library/LaunchAgents` は本人の権限で動く app や CLI、`/Library/LaunchAgents` は管理者権限の installer、`.app` の中はその app が置いたものである可能性が高い。`(submitted by ...)` は plist ファイルを持たず、表示された process が登録した job を示す。
2. `program:` の場所を見る。
   - `/nix/store/` は Nix 由来である。Home Manager の宣言 (`modules/programs/`) と、過去の generation の残りを確認する。
   - `.app` の中は `codesign -dv --verbose=2 <program>` の `Identifier` と `TeamIdentifier` で提供元を確認する。
   - `/Library` や `/usr/local` は `pkgutil --file-info <program>` で導入した pkg を確認する。
   - `/bin/sh` などの汎用 interpreter だけでは判断できない。plist を手元で開いて引数を確認し、secret を含みうる内容を Issue やログに貼らない。
3. `unavailable` のときは `~/Library/LaunchAgents` と `/Library/LaunchAgents` を `grep -l <label>` で探す。
4. 導入元が分かったら、必要な job は宣言または `flake.nix` の許容リストとこの文書の表に加え、不要な job は導入元の手順で撤去する。

動的ラベルは `com.superlogical.rex.server.` / `dev.herdr.server.` に続く空でない suffix だけを許容する。SSH の 4 ラベルは `modules/programs/ssh.nix` の宣言から自動導出する。`net.tunnelblick.launcher` は撤去済みのため許容しない。ラベル判定は `bash tests/launchd-labels.sh` でサービスに触れず検証できる。
