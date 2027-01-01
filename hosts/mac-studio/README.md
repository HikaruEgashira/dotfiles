# Mac Studio

[リポジトリの flake](../../flake.nix) は Mac Studio の設定を 2 つの入口から読み込む。ホスト名は `Mac-Studio`、ユーザーは `hikae` (UID 501)。

| 層           | flake 出力                              | 入口                       | 担当                                                                                                                                 |
| ------------ | --------------------------------------- | -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| Home Manager | `homeConfigurations."hikae@mac-studio"` | [home.nix](home.nix)       | [共通のユーザー設定](../../home.nix) に Studio 専用のジョブを加え、ブラウザ認証の bridge を有効化し、Claude の OTel 送信を無効化する |
| nix-darwin   | `darwinConfigurations.mac-studio`       | [default.nix](default.nix) | [共通の OS 設定](../../modules/darwin/) に有線接続、画面共有の PF ファイル、sudo、GPU メモリ、休止・Tailscale の設定を加える         |

## ユーザー層の適用

Mac Studio で、マージ後の `~/dotfiles` の `main` から実行する。Home Manager の適用には sudo は不要。MacBook Air 用の `homeConfigurations.hikae` は Studio での適用を拒否する。

```bash
cd ~/dotfiles
nix run '.#homeConfigurations."hikae@mac-studio".activationPackage'
nix run .#launchd-audit
```

[launchd の一覧](../../docs/launchd.md) と次の表で、対象のジョブを確認する。

| 定義                             | launchd ラベル                    | 動作                                                                                                                                     |
| -------------------------------- | --------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| [agents](agents/default.nix)     | `dev.egahika.studio-t3-login`     | GUI ログイン後に T3 Code の署名と起動状態を確認し、未起動なら起動                                                                        |
| [agents](agents/default.nix)     | `dev.egahika.studio-tail-monitor` | 1 分ごとに T3 Code、tailscaled、休止設定を観測。結果は `~/Library/Application Support/dev.egahika.studio-tail-monitor/`                  |
| [agents](agents/default.nix)     | `dev.egahika.artifact-purge`      | ログイン時と 1 時間ごとに hikaevi-personal の一時的な Actions artifact を整理                                                            |
| [omlx](omlx/default.nix)         | `dev.egahika.omlx`                | `127.0.0.1:18372` で推論サーバーを起動。[Pi のモデル定義](omlx/pi-models.json) と [oMLX の設定更新](omlx/merge-settings.ts) もここで管理 |
| [index-01](index-01/default.nix) | `dev.egahika.versailles-index`    | `127.0.0.1:18401` で署名付き録音を受信し、文字起こしを Versailles の下書きに渡す。[ペアリングと疎通確認](index-01/README.md)             |

Index 01 の初回配備では、[Tailscale Serve の既存経路と署名検証を確認](index-01/README.md#vpn-の経路)してから VPN 内に `/index-01` を追加する。常駐する 2 サービスの状態と待受アドレスは次の手順で確認できる。T3 Code のログイン時補完や定期ジョブは実行を終えると停止状態に戻る。

```bash
for label in dev.egahika.omlx dev.egahika.versailles-index; do
  launchctl print "gui/$(id -u)/$label" | grep 'state ='
done
lsof -nP -iTCP:18372 -iTCP:18401 -sTCP:LISTEN
```

## OS 層

[有線接続](wired-only.nix) と [VLAN の構成](../../docs/mac-studio-vlan.md)、[画面共有の PF ファイル](screen-sharing-firewall.nix)、[リモート sudo](sudo-agent-auth.nix)、[GPU メモリ](gpu-memory.nix) は Studio だけが読み込む。画面共有の PF はファイルの配布だけを行う。画面共有とリモートマネージメントは無効のままとする根拠と検証手順が [運用手順 §3.0](../../docs/operations.md#30-firewall-posture-module-modulesdarwinsecuritynix) にある。

OS 設定に未反映の変更がある場合は、[署名された来歴](../../docs/operations.md#反映前の来歴検証) を準備し、Mac Studio の `~/dotfiles` の `main` で `nix run .#switch` を使う。来歴の検証後にユーザー層を適用し、システムに差分がある場合に `darwin-rebuild` を実行する。復旧は [運用手順 §5](../../docs/operations.md#5-緊急時--ロールバック) を参照。

## 変更の検査

リポジトリのルートで実行する。最初の 2 つはビルド定義の評価だけを行う。ジョブの試験は Studio と Air の分離を検査し、模擬の oMLX と Versailles を一時ポートと Unix ソケットで接続する。待受が制限された環境では [Index 01 の隔離試験](index-01/README.md#隔離試験) で接続済みソケットを使える。

```bash
nix eval --raw '.#homeConfigurations."hikae@mac-studio".activationPackage.drvPath'
nix eval --raw '.#darwinConfigurations.mac-studio.system.drvPath'
bash tests/mac-studio-agents.sh
bash tests/mac-studio-omlx-settings.sh
bash tests/mac-studio-screen-sharing-firewall.sh
```
