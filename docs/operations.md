# Operations Cookbook

`~/dotfiles` の運用レシピ集。「どう書くか」は `AGENTS.md`、「なぜそう設計したか」は `docs/solutions/` と各 PR description。本ドキュメントは「どう操作するか」だけを扱う。日付つきの調査ログや監査結果はここに書かない。

## 1. 日常運用

| やりたいこと     | コマンド                                           | 備考                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| ---------------- | -------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| ユーザー層の反映 | §3.4 の端末別 `activationPackage`                  | `~/dotfiles` の main で Home Manager のみを適用。sudo と OS 層の build は不要                                                                                                                                                                                                                                                                                                                                                                                                 |
| Mac の OS 反映   | `cd ~/dotfiles && nix run .#switch`                | [来歴検証](#反映前の来歴検証) が先に走り、失敗すると両層とも未適用。成功後にユーザー層を適用し、OS 層に差分があれば `sudo darwin-rebuild switch` を実行する                                                                                                                                                                                                                                                                                                                   |
| ledger 棚卸し    | `nix run ~/dotfiles#audit`                         | purpose 別集計 + 全 entry 表。続けて gh extension の実行ファイルを検証し、dangling symlink や実行ファイル欠落があれば終了コード 1 (復旧は 4.8)                                                                                                                                                                                                                                                                                                                                |
| launchd 棚卸し   | `nix run ~/dotfiles#launchd-audit`                 | 野良 agent を `UNKNOWN` 報告。一覧と撤去は `docs/launchd.md`                                                                                                                                                                                                                                                                                                                                                                                                                  |
| XDG 棚卸し       | `nix run ~/dotfiles#xdg-audit`                     | 宣言した entry と live の drift (未移設 / legacy と target の両存 / env 不一致) を報告。entry 自体は `lib/xdg-entries.nix`                                                                                                                                                                                                                                                                                                                                                    |
| 静的検査         | `cd ~/dotfiles && nix run .#lint`                  | statix + deadnix + shellcheck (CI と同一)                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| 整形             | `cd ~/dotfiles && nix fmt`                         | nixfmt + prettier + shfmt                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| flake gate       | `nix flake check ~/dotfiles --accept-flake-config` | formatter + eval + apps + checks                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| inputs 更新      | `cd ~/dotfiles && nix run .#update`                | 全 inputs を latest に bump + substitutable gate (1.3)。変更した `flake.lock` は PR で main に入れてから適用する。週次の `flake-update` workflow も同じ gate を通した変更を PR にする                                                                                                                                                                                                                                                                                         |
| cache 検査       | `cd ~/dotfiles && nix run .#substitutable-gate`    | 現 lock で darwin system + home activation の閉包に cache.nixos.org から取れない package が無いことを確認する (1.3)                                                                                                                                                                                                                                                                                                                                                           |
| 容量 maintenance | `~/dotfiles/scripts/disk-maintenance.sh --dry-run` | 旧パスは再取得できるキャッシュだけ毎回消し、残りはログに記録する。artex / containers / Codex / oMLX (§7) の大きさを週次で `~/.local/state/disk-maintenance/sizes.tsv` に記録する。空き率が 10% 未満のときだけ Nix 旧世代と GC → optimise → キャッシュ → 再取得できる Codex 旧版の順に回収し、目標に届いた時点で止まる。ARTEX・ゴミ箱・Podman は候補を表示する。launchd は 6h 毎 + login 時。実削除は `--dry-run` を外す。手元に要らない大物は `--archive PATH` で S3 へ (7.2) |
| ghq clone 棚卸し | `~/dotfiles/scripts/ghq-clean.py --dry-run`        | clone root と upstream 無し branch / local-only commit を表示し、どちらかがある clone は `--allow-unpushed` を付けない限り保護する。定期実行も dry-run のみ。詳細と明示削除手順は 7.3                                                                                                                                                                                                                                                                                         |
| 同期実績         | `tail -n5 ~/.cache/dotfiles-sync/metrics.jsonl`    | `ts / outcome / wall_s / head_before / head_after / xdg_drift / launchd_drift / pending`。ユーザー層の適用成功は `outcome=applied` で確認する                                                                                                                                                                                                                                                                                                                                 |

毎日 09:00 の `dotfiles-sync` は GitHub の main のコミットを固定する。OS 層を build し、現行世代と異なれば `pending=yes` を記録する。次にユーザー層を build・適用する。この段階で失敗しても `pending=yes` と `outcome=error` が一緒に残る。次回の同期で再試行する。

### 1.1 AI CLI の導入と更新

Codex・OpenCode は Aqua の local registry (`modules/programs/aqua/registry.yaml`) で版を pin する。上流の install script は使わない。install script は検証されていない shell を実行し、取得した binary も同じ配布元の checksum としか照合しないためである。Claude Code だけは例外で、自己更新の追従速度を優先して Aqua から外し、初回導入に限って install script を使う (後述)。

pin する platform は `aqua.yaml` の `checksum.supported_envs` (darwin、linux/amd64 = NixOS-WSL、linux/arm64) と、`registry.yaml` の各 package の `supported_envs` の共通部分である。linux/arm64 を pin するのは gypxy だけで、他の package は `supported_envs` で darwin と linux/amd64 までに絞る。`scripts/aqua-provenance.sh` の `platforms` は、Codex・OpenCode の `supported_envs` と同じ組を検証する。この 2 つに platform を足すときは `platforms` と `registry.yaml` を揃える。`aqua update-checksum --prune` は共通部分に無い platform の checksum を消す。

| CLI      | 配布物                                           | 来歴の根拠                                                  |
| -------- | ------------------------------------------------ | ----------------------------------------------------------- |
| Codex    | npm `@openai/codex@<v>-{darwin-arm64,linux-x64}` | npm SLSA provenance (`openai/codex` の `rust-release.yml`)  |
| OpenCode | npm `@opencode/cli-{darwin-arm64,linux-x64}@<v>` | npm SLSA provenance (`anomalyco/opencode` の `release.yml`) |

Aqua 自体は npm provenance を検証できない。そのため `scripts/aqua-provenance.sh` が来歴を検証し、検証済み artifact の sha256 と `aqua-checksums.json` の pin が一致することを CI で保証する。Aqua は install 時にその pin だけを照合する。

更新は `.github/workflows/aqua-update.yml` が週次 (月曜) で行う。`scripts/aqua-bump.sh` が npm 公開から 3 日以上経った最新安定版へ `aqua.yaml` を上げて checksum を更新し、`scripts/aqua-provenance.sh` が通った場合だけ `bot/aqua-update` branch から PR を作る。commit は `scripts/signed-commit.sh` で GitHub に署名させ、PR に auto-merge を付ける。bot の PR の CI は承認待ちで止まるので、PR の画面で承認する。承認後に必須 check (`validate` の来歴検証を含む) が通ると自動で merge される。workflow は承認を待たずに同じ commit の CI を dispatch して完了まで待ち、失敗すれば workflow も赤になる。dispatch した CI は必須 check に数えられない。手元へは Home Manager の activationPackage で反映する。手動で上げる場合も同じ script を使う。

```bash
nix shell --inputs-from . nixpkgs#aqua nixpkgs#jq nixpkgs#curl --command bash scripts/aqua-bump.sh
```

Claude は Nix / Aqua の管理外で、公式 installer (`curl -fsSL https://claude.ai/install.sh | bash`) で新規 host に一度だけ導入する。以後は公式 updater が `downloads.claude.ai` の manifest に載った sha256 を検証し、`~/.local/share/claude/versions/` に展開して `~/.local/bin/claude` を差し替える。ai-sandbox wrapper は `~/.local/bin/claude` だけを起動する。Aqua の link が残ると PATH 上で `~/.local/bin` より前に来て自己更新版を隠すため、`aqua.nix` の activation が `aquaproj-aqua/bin/claude` を消す。Codex (`check_for_update_on_startup=false`)・OpenCode (`OPENCODE_DISABLE_AUTOUPDATE`)・Sakana Code (`SAKANA_DISABLE_AUTOUPDATE`) の自己更新は無効のままで、Aqua の pin が正史である。

### 1.2 cache に無い package

| 所有              | 対象                                                                                                               | 検証                                            |
| ----------------- | ------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------- |
| Nix binary cache  | `arm-none-eabi-gcc`, `iverilog`, Ghostty                                                                           | `cache.nixos.org` の output                     |
| Aqua              | `gws`, `gt`, `higgsfield`, `sisakulint`, `bw`, `codex`, `opencode`, `sakana`, `t3`, `gypxy`, `flyctl`, NuPhy tools | pin した release asset と `aqua-checksums.json` |
| system activation | Xcode, Bitwarden, Secretive (MacBook Air)                                                                          | 上流配布物の検証と app の署名                   |

Aqua は `~/.local/share/aquaproj-aqua/bin` に proxy だけを作り、初回実行時に asset を取得する。`AQUA_ENFORCE_CHECKSUM` と `AQUA_ENFORCE_REQUIRE_CHECKSUM` は常に有効。system app は存在しない時だけ固定 installer から導入し、既存 app の更新や downgrade はしない。

### 1.3 substitutable gate (`scripts/substitutable-gate.sh`)

inputs を bump した lock が、allowlist に無いローカル source build を増やしていないかを、適用前に判定する。`nix build --dry-run --option substituters https://cache.nixos.org` で `darwinConfigurations.hikae.system` と `homeConfigurations.hikae.activationPackage` の閉包を評価し、「will be built」に残る derivation を `nix derivation show` で分類する。

| 分類  | 判定                                              | 扱い                                                                                       |
| ----- | ------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| glue  | `src` / `srcs` / `outputHash` を持たない          | 件数だけ報告                                                                               |
| fetch | fixed-output (`outputHash`)。hash 固定の download | 件数だけ報告                                                                               |
| build | `src` または `srcs` を持つ                        | `scripts/substitutable-gate-allow.txt` の regex に合えば理由つきで許可、残りを列挙して失敗 |

「will be built = 0 件」は assert しない。nix-darwin / home-manager の生成物 (`darwin-system-*`, `home-manager-generation`, `etc`, `launchd`, `hm_*` など 190 件前後) は repo の内容と inputs の hash を埋め込むため bump のたびに必ずローカルで作り直され、cache には存在し得ない。これらは bash が store path を並べるだけの derivation で、source build ではない。

本機の `/nix/store` に既にある path は dry-run に出ないため、評価は空の chroot store (`~/.cache/substitutable-gate/store`、`SUBSTITUTABLE_GATE_STORE` で変更) で行い、CI runner と同じ判定にする。初回は flake inputs の source (約 700MB) をそこへ copy するので 1 分前後かかる。

allowlist は「cache に無いと分かっていて持っているもの」の台帳で、各行に理由と Issue を書く。

| 実行場所                          | 対象                                             | 備考                                                                                                                  |
| --------------------------------- | ------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------- |
| 本機 `nix run .#update`           | darwin system + home activation (aarch64-darwin) | gate が落ちたら flake.lock は bump 済みのまま残る。`git checkout flake.lock` で戻すか、原因 package を 2.5 へ逃がす   |
| `flake-update.yml` (x86_64-linux) | 同じ 2 target                                    | dry-run は eval と cache 問い合わせだけなので runner の system に依存しない。落ちたら PR を作らず workflow が赤になる |
| `ci.yml`                          | 対象外                                           | CI は gate を実行しない。lock か package を変える PR では `nix run .#substitutable-gate` を手元で回す                 |

`workflow_dispatch` の `dry_run=true` は bump と gate だけ走らせ push しない。gate 自体の動作確認に使う。

gate を通った bump は、`flake-update` branch の PR になる。bot の PR の CI は承認されるまで動かない。Actions の画面で承認すると、CI が緑になった後に自動で merge される。main への直接 push は、署名と必須 check の ruleset に拒否される。

### 1.4 ms-a2 の gypxy hub を上げる (module: `modules/programs/gypxy.nix`)

hub は `modules/programs/aqua/aqua.yaml` で固定し `aqua-checksums.json` で hash を検証した release の store copy を動かし、起動時に取得しない。release は private のため nix も非対話の service も取得できない。

```bash
# 1. Mac: pin を上げ checksum を更新して PR を出す (tests/gypxy-hub.sh が pin と hash の一致を検査する)
sed -i '' 's|gh-intel@gypxy/v.*|gh-intel@gypxy/vX.Y.Z|' modules/programs/aqua/aqua.yaml
aqua update-checksum -a --prune
# 2. Mac: cosign bundle と sha256 を検証し、asset を ms-a2 の store に入れる
scripts/gypxy-seed.sh ms-a2
# 3. merge する。ms-a2 は main を自動で取得し、ユーザー層を含む NixOS 世代を適用する (docs/fleet.md)。反映を確かめる
ssh ms-a2 'nixos-version --configuration-revision; systemctl --user status gypxy --no-pager'
```

手順 2 は merge の前に済ませる。飛ばすと ms-a2 の自動配布は build で失敗し、hub は旧版のまま応答を続け、以後の main の変更も届かない。asset を store に入れれば、次の照合 (約 2 分ごと) で適用される。unit の再起動は store path が変わった時だけで、新 process が bind するまで listener が閉じる。

## 2. 何かを追加する

### 2.1 新しい `home.packages` を足す

1. `lib/package-registry.nix` の `cross` (or `darwinOnly`) に追加:
   ```nix
   (mkEntry { pkg = pkgs.<NAME>; purpose = "build"; reason = "<one line>"; })
   ```
2. `purpose` は `build` / `edit` / `ops` / `comm` / `observe` / `play` / `util` の 7 値固定。新カテゴリは `lib/ledger.nix` の `purposes` に追加する。
3. `nix run .#audit` で出てくれば成功。

### 2.2 新しい program を足す (設定が必要なもの)

1. `modules/programs/<NAME>.nix` を作成。
2. `home.nix` の `imports` にパスを追加。
3. `nix flake check --accept-flake-config` で eval 通過を確認。

### 2.3 新しい host (2 台目以降) を足す

1. `hosts/<HOST>/default.nix` を新規作成し、`modules/darwin/*` を import する。host 固有の override (proxy / 別 identity / screenlock) もここに書く。
2. `flake.nix` に `darwinConfigurations.<HOST> = mkDarwinHost "aarch64-darwin" ./hosts/<HOST>/default.nix;` を追加する。`system.primaryUser` は host 側で指定し、ユーザー層は `homeConfigurations` に定義する。
3. `flake.nix` の `switchAppFor` で新 host の `LocalHostName` に対応する `host` と `homeHost` を指定する。merge 後、§6 の手順で両方の層を適用する。

WSL は `(mkHome "x86_64-linux" "wsl").extendModules` で `hosts/wsl/home.nix` を重ねる (§6.1)。ms-a2 は NixOS の `home-manager.users.hikae` に組み込む。新しい端末には `gitSigningHost` と同名の公開鍵を `modules/programs/git.nix` の `signingKeys` に足す (§3.4)。

### 2.4 XDG entry を足す / 移設する

1. `lib/xdg-entries.nix` の `entries` に `mkEntry` で追記する。eval 時の assert が legacy の相対パス・target の XDG root 配下・env 名・重複を弾く。
2. legacy は `$HOME` 相対で、ドット始まりとは限らない (例: Go の既定 GOPATH は `~/go`)。
3. 移設対象にしてよいのは「そのツールが `$XDG_*_HOME` を尊重する env を持つ」「legacy path を他の module が所有していない」「XDG 非対応の固定 path をツールが持たない」の 3 条件を満たすもの。
   - 除外例: `~/.aws` (`modules/programs/aws.nix` が config を所有し、`sso/` `cli/` の cache は固定 path)、`~/.terraform.d` (terraform が `checkpoint_*` を固定 path に書く)。
4. env を継承しない起動経路 (GUI / launchd) が legacy path を作り直すことがある。ツールが**書かない** config ファイルなら HM が所有してよい (`~/.npmrc` の `cache=` が実例)。ツール自身が書くファイル (`go env -w` の `GOENV`) は綱引きになるので所有しない。
5. commit 前に作業ツリーで `system=$(nix eval --impure --raw --expr builtins.currentSystem)` を設定し、`nix eval --raw ".#apps.$system.xdg-audit.program"` で entries を評価する。`nix build --no-link ".#checks.$system.xdg-entries-guards"` でスキーマの検査も確認する。
6. merge 後に `~/dotfiles` の main から Home Manager を適用し、`nix run ~/dotfiles#xdg-audit` が exit 0 になることを確認する。適用前のログインシェルに新しい環境変数がないと `DRIFT` になる。

### 2.5 Nix cache に output が無い package を足す

1. upstream が CLI の release binary を出しているなら `modules/programs/aqua/registry.yaml` と `aqua.yaml` に追加する。
2. `AQUA_GLOBAL_CONFIG=modules/programs/aqua/aqua.yaml AQUA_POLICY_CONFIG=modules/programs/aqua/aqua-policy.yaml aqua update-checksum -a --prune` で checksum を更新する。
3. GUI は上流署名済み installer を使い、root が要る pkg/MAS は `modules/darwin/native-apps/` に置いて hash・bundle ID・Team ID を検証する。
4. 上流バイナリも Nix cache の出力も取得できずローカル source build が必要な場合は、理由を添えて `scripts/substitutable-gate-allow.txt` に例外を登録し、§1.3 の gate で確認する。

npm / pypi にしか無い CLI は `writeShellApplication` で `npx --yes pkg@version` / `uvx --from pkg==version` を包む (初回実行時のみネットワーク)。常駐 daemon は npx のキャッシュ path が入れ替わるため、`npm install -g --prefix ~/.local/share/npm-global pkg@version` で固定 prefix に入れ、`~/.local/share/npm-global/bin` を PATH に置く。

### 2.6 repo に secret を渡す (module: `modules/programs/direnv.nix`)

secret は `~/.config/secrets/env.age` にだけ置き、必要な repo の `.envrc` に `use secrets` で宣言する。direnv の stdlib 拡張 (`modules/programs/direnv/use_secrets.sh`) が env.age を復号し、引数のキーだけを export する。引数を省くと全キーを export するので、原則キー名を書く。`FLATT_GUARD_TOKEN` を渡すと `UV_INDEX_URL` と `NPM_CONFIG_REGISTRY` も派生し、uv と npm がその配下でだけ Takumi Guard を経由する。それ以外の場所では公開 registry を使う。

```bash
cd <repo>
printf 'use secrets FLATT_GUARD_TOKEN\n' >>.envrc
direnv allow
```

- `.envrc` は `~/.config/git/ignore` (`modules/programs/git.nix` の `ignores`) に登録済みで、repo の gitignore に足す必要は無い。commit したい repo では `git add -f` する。
- secret はそのディレクトリ配下のシェルと、そこから起動した子プロセスだけが持つ。`zsh -ic` や別ディレクトリのエージェントには渡らない。
- 無いキーを指定すると `use_secrets` は非 0 で終わり、direnv が `.envrc` 全体の読み込みを失敗扱いにする。typo はここで気づく。
- 既存の `.envrc` を宣言管理で書き換えることはしない。secret が無くて困った repo に 1 行足していく。

## 3. オプトイン機能を有効化する

### 3.0 Firewall posture (module: `modules/darwin/security.nix`)

`networking.applicationFirewall` が activation (root) で global on + stealth on + blockall on を適用し、同じ activation の末尾で実効値を読み戻して検証する。sudoers の追加設定は要らない。

blockall は ALF の非必須な受信を遮断するため、忘れた dev server の `*:PORT` bind は LAN から通常到達できなくなる。ALF だけで全受信を保証せず、必要な受信サービスにも影響する。

確認:

```bash
/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate --getstealthmode --getblockall
```

global は `(State = 1)` または `(State = 2)`、stealth は `on`、blockall は `blocking all non-essential incoming connections` を確認する。activation も同じ実効値を検証し、setter 失敗や不一致を終了コード 1 にする (`nix run .#switch` が失敗する)。

**Mac Studio の画面共有**

**画面共有とリモートマネージメントは再起動後も無効に保つ。** PF の再読込や再起動で専用ルールが消える。消失中も全非 loopback 経路の TCP 5900 を遮断できる独立した制御を検証するまで、試験目的でも起動しない。ALF の blockall は維持するが、これだけで画面共有の遮断を保証しない。このモジュールは専用ファイルだけを配布する。自動ロードや監視による再起動を行わない。監視から停止までの間にも接続が成立し得る。

1. Studio の「システム設定 → 一般 → 共有」で両サービスがオフ、`sudo lsof -nP -iTCP:5900 -sTCP:LISTEN` が空であることを確認する。`launchctl print-disabled system` で `com.apple.screensharing` が disabled、`launchctl print system/com.apple.screensharing` で未登録を確認する。配布を承認した後に Studio の `~/dotfiles` の main から `nix run .#switch` で配布する。switch は ALF 等の他の OS 設定も再適用する。配布前の構文検査には `bash tests/screen-sharing-firewall.sh` を使う。
2. 後日の試験時はローカルコンソールで次を順に実行する。各段階で異常があれば中止する。Apple 標準の `/etc/pf.conf` と実効フィルタの両方に `anchor "com.apple/*"` があり、専用 anchor が未使用であることを確認する。既存の TCP 5900 state は新規ルールを迂回し得る。該当接続を終了して state の消滅を待つ。全 state は消去しない。

   ```sh
   anchor=com.apple/000.dev.egahika.screensharing
   rules=/etc/pf.anchors/dev.egahika.screensharing
   sudo pfctl -nf "$rules"
   sudo pfctl -s info
   sudo pfctl -s References
   sudo pfctl -sr
   sudo pfctl -a com.apple -s Anchors
   sudo pfctl -a '*' -vvsr
   sudo pfctl -ss
   ```

3. PF が既に有効でも `-E` で試験用の参照を一つ取得し、表示された Token を復元用に記録する。専用 anchor だけにロードする。Token が取得できない場合は中止する。ロード以降に失敗したら手順 6 に進む。

   ```sh
   sudo pfctl -E
   sudo pfctl -a "$anchor" -f "$rules"
   sudo pfctl -s info
   sudo pfctl -a '*' -vvsr
   sudo pfctl -a "$anchor" -vvsr
   ```

4. 画面共有を停止したまま PF を検証する。

   - PF が Enabled で、対象インターフェースの skip、先行する quick、変換や他の anchor による迂回がないことを確認する。ワイルドカード直下は名前順で、`000.` だけでは先頭を保証できない。
   - `on ! lo0` で非 loopback の受信を、宛先 `any` で IPv4 / IPv6 の TCP 5900 を対象にする。宛先を `(self)` にした版 (v7) は遮断を確認できず、送信元と宛先を固定した版 (v8, 2026-12-20 再試験) で `.91 → .92:5900` が投入中だけ TIMEOUT・Packets 0 → 4・撤去後の独立照合 7 項目一致を確認した。宛先を `any` にしたため、出口ノード利用端末から外部の TCP 5900 への通過通信も遮断する。SSH、DNS への影響がないことを確認する。
   - ms-a2 から Studio の Ethernet・Wi-Fi の各 IPv4 / IPv6 へ、Air から Tailscale の IPv4 / IPv6 へ各 1 回接続する。Linux は `nc -vz -w 3 ADDRESS 5900`、macOS は `nc -vz -G 3 ADDRESS 5900`。各試行の前後で `sudo pfctl -a "$anchor" -vvsr` のパケット数増加と接続失敗を照合する。待受がないだけでも接続は失敗する。上流で遮断された経路は PF 未検証として区別する。検証のために既存の遮断を解除しない。
   - アドレス変更や VPN 再接続後にも確認する。専用ルールの消失試験は待受停止中に限り、手順 6 で撤去しても独立した遮断が機能することを別端末と遮断側のログで確認する。

5. **画面共有の試験は別途承認後に限る。** 現状は手順 6 に進む。

   - 2026-12-20 時点の経路: tailnet は HikaruEgashira/iac-tailscale#13 で Studio の TCP 5900 を grant から外し、Air から Tailscale IPv4 / IPv6 の 5900 が TIMEOUT、5901 が REFUSED (ACL 通過) を確認済み。LAN は Ethernet (`en0`, `192.168.1.92`) が Cloud Gateway Ultra の Port 4、Wi-Fi (`en1`, `192.168.1.27`) が Port 1 の ArcherAX10 経由で、どちらも Default (VLAN 1) に同居する。同一 VLAN 内は上流で遮断できないため、LAN 側の独立した遮断は Studio の専用 VLAN 化が前提。構成・影響・検証・復旧は [mac-studio-vlan.md](mac-studio-vlan.md)。
   - 独立した遮断の例は Studio を専用 VLAN に隔離し、同一セグメントの端末間通信も禁止して、上流と tailnet の両方で直接の TCP 5900 を拒否する構成。通常の WAN 側フィルタだけでは同一 LAN を保護できない。全経路での独立した遮断と PF の再ロード・検証が前提となる。
   - 許可ユーザが hikae のみ、VNC 互換パスワードとゲストの操作要求が無効であることを確認する。永続設定は disabled のまま `sudo launchctl load -F /System/Library/LaunchDaemons/com.apple.screensharing.plist` で一時起動する。直通接続の失敗と Studio の `nc -w 2 127.0.0.1 5900` の RFB 応答を確認する。
   - Air で `sh scripts/mac-studio-screen.sh` を実行し、SSH のホスト鍵を照合する。別の端末で `nc -w 2 127.0.0.1 15900` の RFB 応答と `open vnc://127.0.0.1:15900` での認証・操作を確認する。両 Mac のローカルプロセスも接続できるため画面共有の認証を維持する。

6. 試験終了時または異常時に復元する。

   - 一時起動していれば直ちに `sudo launchctl bootout system/com.apple.screensharing` で停止し、転送を Ctrl-C で終了する。手順 1 の停止条件と該当 state の消滅を確認する。停止できなければネットワークを隔離して PF は残す。
   - 今回ロードしたルールと一致する場合だけ `sudo pfctl -a "$anchor" -F rules` で専用ルールを消去する。`sudo pfctl -a "$anchor" -sr` が空であることを確認し、今回取得した参照だけを `sudo pfctl -X TOKEN` で解放する。ロード失敗時にも取得済みの参照を解放する。全体の無効化やメインルールの再読込は行わない。
   - `sudo pfctl -s info` と `sudo pfctl -s References` で復元を確認する。配布も撤回する場合は import を取り除いた main から switch する。再起動後も両サービスがオフで待受がないことを再確認する。

**ALF の設定変更（画面共有の試験中は禁止）**

一時的に blockall だけを解除する場合 (次回 switch で on に戻る):

```bash
sudo /usr/libexec/ApplicationFirewall/socketfilterfw --setblockall off
```

完全に撤回する場合は `networking.applicationFirewall.*` を module から外して switch する。firewall 用の sudoers ルールは持たない (root の activation が直接設定する)。

### 3.1 sudo で Touch ID を使う

`security.pam.services.sudo_local.touchIdAuth` が `/etc/pam.d/sudo_local` を宣言管理する。`reattach` も有効なので tmux / screen 内の sudo でも効く。状態確認は:

```bash
grep -E 'pam_tid|pam_reattach' /etc/pam.d/sudo_local
```

無効化するときは `modules/darwin/security.nix` の該当行を外して switch する。

### 3.1.1 リモート sudo を手元 Mac の Touch ID で通す

mac-studio の sudo は、macbook-air の Secure Enclave にある鍵で署名して通す。ms-a2 には鍵を転送せず、sudo はパスワードで通す (信頼の低い host に署名を要求させないため。`docs/security/threat-model.md` F1)。署名のたびに macbook-air で Touch ID を求める。

| 層                 | 設定                                                                   | module                                                           |
| ------------------ | ---------------------------------------------------------------------- | ---------------------------------------------------------------- |
| 鍵 (macbook-air)   | Secretive が Secure Enclave に鍵を作り、署名ごとに Touch ID を要求する | `modules/darwin/native-apps.nix` (`dotfiles.secretive`)          |
| 転送 (macbook-air) | `mac-studio` だけに `ForwardAgent <Secretive socket>` を付ける         | `modules/programs/ssh.nix` (`dotfiles.ssh.sudoAgentForward`)     |
| mac-studio         | `sudo_local` に `pam_rssh`、その後に `pam_tid`                         | `modules/darwin/sudo-agent-auth.nix`                             |
| 信頼する公開鍵     | 1 行 1 鍵                                                              | mac-studio の `/etc/ssh/air-studio-sudo.pub` (GitHub に置かない) |

鍵に Secretive を使う理由: macOS の FIDO 系鍵 (`ecdsa-sk`) は外部 authenticator を前提にしており、Secure Enclave で使うには Apple 版 ssh 専用の middleware が要る。このリポジトリは nixpkgs の openssh を使うため、その middleware を使えない。Secretive は agent として動くので ssh の実装に依存せず、鍵ごとに「署名のたびに認証」を強制できる。

`SSH_AUTH_SOCK` は Secretive に切り替えない。ForwardAgent に socket のパスを直接指定し、転送先に Secretive の agent だけを見せる。こうすると、ファイル鍵 (`id_ed25519`) の agent を remote の root に使わせずに済む。

認証の順序は、転送鍵、Touch ID (mac-studio の手元だけ)、パスワードの順になる。鍵を失くしたときや転送が無いときはパスワードで入れる。mac-studio の `pam_reattach` には `ignore_ssh` を渡す。渡さないと、SSH 越しの sudo で `pam_tid` が mac-studio の画面側で Touch ID を待って止まる。

nixpkgs の `pam_rssh` は nixpkgs の openpam にリンクしている。macOS の `/usr/lib/libpam.2.dylib` が作った handle を渡して `pam_sm_authenticate` を直接呼び、互換性を確かめた。結果は、登録済みの鍵で `PAM_SUCCESS`、別の鍵で `7`、agent が無いときに `9` で、クラッシュはしなかった。nixpkgs を bump して挙動が変わった場合は、`modules/darwin/sudo-agent-auth.nix` の import を外して pam_tid とパスワードに戻す。

初回と交換時の手順:

1. Air は §6 で Secretive を導入する。Studio で `grep pam_rssh /etc/pam.d/sudo_local` を実行し、参照先が `/etc/ssh/air-studio-sudo.pub` か確認する。旧パスのまま、または設定がなければ、[来歴検証](#反映前の来歴検証) を経て Studio に main を適用する。初回は Studio のパスワードを使える。
2. Air の Secretive で来歴鍵とは別の sudo 専用鍵を作り、Require Authentication を有効にする。Studio の手元か既存の管理セッションで `sudo -e /etc/ssh/air-studio-sudo.pub` を開き、専用鍵の公開鍵を 1 行追加する。ファイルは root 所有で一般ユーザーから書き込めない状態にする。登録先は Studio 内だけで、GitHub には送らない (2026-12-19 の所有者の決定)。Nix はこのファイルを管理しない。
3. Air から `ssh -t mac-studio 'ssh-add -l'` で新鍵の指紋が見えることを確かめ、`ssh -t mac-studio 'sudo -k true'` を実行する。Air の Secretive に**新しい sudo 鍵**の認証要求が出て、Touch ID で成功することを確かめる。旧鍵の要求は拒否する。パスワードでの成功は新鍵の確認にはならない。転送鍵が見えない場合は Air の `ssh -G mac-studio` の `forwardagent` と Studio の SSH セッションの `SSH_AUTH_SOCK` を調べる。`modules/programs/ssh.nix` は、SSH セッションで転送 socket が存在する間だけ `SSH_AUTH_SOCK` を残し、転送が無いか切れていれば Studio のローカル agent に切り替える。`~/.local/state/ssh-agent.sock` を指していれば転送が届いていないか、修正前の Home Manager 設定のままなので、旧鍵を外さずにパスワードで管理を続ける。
4. 交換時は確認後に旧鍵の行だけを外し、新しい SSH セッションで再確認する。撤回時も対象の行だけを外す。`pam_rssh` は sudo 認証時にファイルを読むので公開鍵の変更だけなら switch も agent の再起動も不要。ファイルが空か存在しない場合は Touch ID とパスワードへ進む。Air の `ssh -G ms-a2` では `forwardagent no` を確認する。

### 3.2 cachix substituter を実効化

`modules/darwin/nix.nix` の `nix.settings` が `/etc/nix/nix.conf` を生成する (`trusted-users = root @admin` を含む)。手で追記する設定は無い。

確認:

```bash
nix show-config | grep '^trusted-users'   # → root @admin
nix show-config | grep '^substituters'    # → cache.nixos.org と nix-community.cachix.org
```

### 3.3 Encrypted DNS (NextDNS DoH profile)

ISP (ARTERIA/UCOM) は宛先を問わず UDP/TCP 53 を網内で透過傍受するため、平文 DNS の指定先は無意味。暗号化経路のみ有効。

| 範囲                       | 手段                                                                                                                                                                                                                                |
| -------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 自宅 LAN 全体              | UCG: Settings → Security → Protection → Encrypted DNS → Custom に DoH stamp (`sdns://`, host `dns.nextdns.io`, path `/<profile-id>`) を投入                                                                                         |
| Tailscale 接続中の端末     | 端末側設定は不要。tailnet DNS の NextDNS 統合 (`clientName: tailscale`) が効き MagicDNS も壊れない。端末側 profile・Android のプライベート DNS は入れない (Tailscale DNS を上書きし `*.ts.net` が公開 IP に解決され timeout になる) |
| Tailscale 非接続で使う端末 | 下記 profile。profile ID は公開 repo に置かず引数で渡す                                                                                                                                                                             |

profile は `scripts/nextdns-mobileconfig.sh <profile-id> <device-name> > ~/Downloads/nextdns.mobileconfig` で生成し、ダブルクリックしてから System Settings > General > Device Management で承認する。NextDNS 管理画面が配る profile は `ts.net` を DoH に送るので、`/etc/resolver/ts.net` が無視され MagicDNS (`*.tailc30b81.ts.net`) が `No Such Record` になる。生成版は `ts.net` を `NeverConnect` に入れてある。旧 profile は削除する。

確認 (MagicDNS): `dscacheutil -q host -a name ms-a2.tailc30b81.ts.net` が 100.x を返す。

確認:

```bash
curl -sL https://test.nextdns.io                   # → "status":"ok", "protocol":"DOH", "deviceName":"<device-name>"
dscacheutil -q host -a name whoami.akamai.net      # → NextDNS node (ISP 61.122.125.x / 163.139.x.x 以外)
```

`dig` / `nslookup` は mDNSResponder を迂回して UDP/53 を直接叩くため profile の効果を観測できない。system resolver を通す `dscacheutil` か `curl` で見る。UCG 側の Encrypted DNS は `dig @192.168.1.1 +short whoami.akamai.net` で観測できる。

UCG の Encrypted DNS は LAN 発の平文 53 を宛先に関わらず gateway に引き込むため、DNS を固定している端末 (Google Cast 等) も NextDNS に乗る。迂回経路として残るのは端末自身の DoT (853) / DoH のみで、DoT は UCG firewall で LAN→WAN tcp/853 を drop すれば塞げる。Tailscale は tailnet 設定で同じ NextDNS DoH を global resolver にしてあるので、有効化しても経路は変わらない (`clientName: tailscale` で観測)。

解除: System Settings > General > Device Management から `NextDNS (<profile-id>)` を削除。

### 3.4 SSH 鍵の役割分担とローテーション

Git 署名と SSH 認証は端末ごとに別々の鍵を発行し、秘密鍵を端末間でコピーしない。`modules/programs/ssh.nix` が用途ごとに agent と鍵の読み込みを設定する。来歴と sudo はそれぞれ Air の別の Secretive 鍵を使う。

| 鍵                       | agent (launchd label)        | socket                               | 用途                          | sandbox                    |
| ------------------------ | ---------------------------- | ------------------------------------ | ----------------------------- | -------------------------- |
| `~/.ssh/id_ed25519`      | `dev.egahika.ssh-agent`      | `~/.local/state/ssh-agent.sock`      | ssh 認証 (vultr, `*.exe.xyz`) | 非公開                     |
| `~/.ssh/id_ed25519_sign` | `dev.egahika.ssh-sign-agent` | `~/.local/state/ssh-sign-agent.sock` | git commit 署名のみ           | `SSH_AUTH_SOCK` として公開 |

GitHub への git 通信は HTTPS (ghtkn の credential helper) に限り、認証鍵は GitHub に登録しない。GitHub に登録するのは各端末の署名鍵 (Signing Key 種別) だけである。

host の `SSH_AUTH_SOCK` は認証 agent を指す。git は `gpg.ssh.program` の wrapper が `SSH_AUTH_SOCK` を署名 agent に差し替えて `ssh-keygen` を呼ぶので、host でも sandbox でも署名は署名 agent で行う。sandbox (`ai-sandbox.nix`) は署名 socket だけを allowlist に入れるため、sandbox 内から認証鍵で ssh できない。署名鍵はどの host の `authorized_keys` にも登録しない。

`flake.nix` の `gitSigningHost` が `modules/programs/git.nix` の `signingKeys` から署名用の 1 件を選び、`user.signingKey` に `key::` を付けて設定する。全端末の公開鍵と過去の署名を検証する `legacySigningPubKey` から、重複を除いて `~/.config/git/allowed_signers` を生成する。端末別の値が同じでも秘密鍵の所在や登録状況までは分からない。

| 端末        | Git 署名公開鍵            | 署名設定の反映 (更新後の main、`~/dotfiles` で実行)                                                                          | 来歴 / sudo の公開鍵                                         |
| ----------- | ------------------------- | ---------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------ |
| MacBook Air | `signingKeys.macbook-air` | `nix run .#homeConfigurations.hikae.activationPackage`                                                                       | 来歴を署名・検証。sudo 鍵の agent を Studio に転送 (§3.1.1)  |
| Mac Studio  | `signingKeys.mac-studio`  | `nix run '.#homeConfigurations."hikae@mac-studio".activationPackage'`                                                        | 来歴を検証。sudo は Studio の `/etc/ssh/air-studio-sudo.pub` |
| ms-a2       | `signingKeys.ms-a2`       | [pull-cd](fleet.md#ms-a2-の-nixos-配布) が Home Manager 込みの NixOS を適用。`nixos-version --configuration-revision` で確認 | Mac の来歴検証と sudo 鍵の転送は対象外                       |
| WSL         | `signingKeys.wsl`         | `nix run '.#homeConfigurations."hikae@wsl".activationPackage'`。Windows の Git 設定も interop が有効なときに更新 (§6.1)      | 同上                                                         |

SSH 認証公開鍵は利用する接続先の `~/.ssh/authorized_keys` で管理する。Tailscale SSH の認可は tailnet ACL による。来歴の署名者は両 Mac が [`.github/provenance/allowed_signers`](#反映前の来歴検証) から読む。

#### 署名鍵の再生成 (紛失・漏洩時)

1. 対象端末のホスト側で新しい鍵を作る。§6.1 で既に作った場合はその鍵を使い、手順 2 へ進む。交換では旧鍵を上書きせず、空いているファイル名で作る。

   ```bash
   install -d -m 700 ~/.ssh
   ssh-keygen -t ed25519 -C "sign@$(hostname -s)" -N "" -f ~/.ssh/id_ed25519_sign.next
   ssh-keygen -lf ~/.ssh/id_ed25519_sign.next.pub
   ```

2. 新しい公開鍵 (交換時は `id_ed25519_sign.next.pub`、初回作成済みなら `id_ed25519_sign.pub`) を [GitHub の Signing Key](https://github.com/settings/ssh/new) として登録する。端末名と指紋で照合する。漏洩時は旧鍵の登録をすぐに取り消し、同じ値を使う全端末と `legacySigningPubKey` も調べる。同じ鍵を参照する行が残るとローカルでは信頼が続く。
3. `signingKeys` の対象端末の値に公開鍵の先頭 2 フィールド (鍵種と Base64) を入れ、署名付き commit を PR で main に入れる。漏洩した公開鍵は検証用にも残さず、同じ値を指定していた端末にはそれぞれの新鍵を設定する。

   - 読み取り専用の Air・ms-a2 からは、公開鍵だけを渡して署名と push ができる開発機で進める。
   - 開発機の旧鍵が使えない場合は、GitHub に登録した新鍵を `SSH_AUTH_SOCK=~/.local/state/ssh-sign-agent.sock ssh-add ~/.ssh/id_ed25519_sign.next` で署名 agent に載せ、当該 commit に限り `git -c user.signingkey="$HOME/.ssh/id_ed25519_sign.next.pub" commit -S` で署名できる。初回作成済みなら `.next` を省く。鍵ファイルがなく agent が起動しないときは、先に手順 4 のファイルの切り替えと再ロードを済ませ、`.next` を省いて署名する。

4. 対象端末で更新済みの main を表の方法で反映する。交換時は `.next` と `.next.pub` をそれぞれ `~/.ssh/id_ed25519_sign` と `~/.ssh/id_ed25519_sign.pub` に切り替える。旧ファイルがあれば同じ端末内で別名にしてから切り替える。次の表の**署名**の列だけを実行する。
5. `~/dotfiles` で署名 agent に新鍵だけが載り、Git がその鍵を指定していることを確認する。テスト用 commit はブランチを動かさずに署名・検証する。

   ```bash
   ssh-keygen -lf ~/.ssh/id_ed25519_sign.pub
   SSH_AUTH_SOCK=~/.local/state/ssh-sign-agent.sock ssh-add -l
   test "$(git config --get user.signingkey)" = "key::$(awk '{print $1, $2}' ~/.ssh/id_ed25519_sign.pub)" &&
     check=$(git commit-tree -S 'HEAD^{tree}' -p HEAD -m "signing key check") &&
     git verify-commit "$check"
   ```

6. 検証する他端末にも表の設定を反映する。通常の交換では、旧鍵を使う端末がなくなってから旧鍵の GitHub 登録を解除する。[GitHub の検証済み記録](https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification#persistent-commit-signature-verification) は削除後も残る。ローカルの検証は現在の `allowed_signers` に依存する。

#### agent の再ロード

対象端末で交換した用途の列を実行する。Mac では agent を再起動して旧鍵を外してから loader で読み込む。Linux は systemd の `ExecStartPost` が読み込む。

| 端末        | 署名                                                                                                                             | 認証                                                                                                                   |
| ----------- | -------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| Air・Studio | `launchctl kickstart -k gui/$(id -u)/dev.egahika.ssh-sign-agent && launchctl kickstart -k gui/$(id -u)/dev.egahika.ssh-sign-add` | `launchctl kickstart -k gui/$(id -u)/dev.egahika.ssh-agent && launchctl kickstart -k gui/$(id -u)/dev.egahika.ssh-add` |
| ms-a2・WSL  | `systemctl --user restart ssh-sign-agent`                                                                                        | `systemctl --user restart ssh-agent`                                                                                   |

#### 認証鍵の再生成

1. ホスト側で接続先への既存セッションを残す。旧鍵を失った場合は接続先のコンソールなど別の管理経路を使う。`~/.ssh` が無ければ `install -d -m 700 ~/.ssh` で作る。対象端末で `ssh-keygen -t ed25519 -N "" -f ~/.ssh/id_ed25519.next` を実行し、各接続先に `id_ed25519.next.pub` の行を追加する。旧鍵の行と他端末の行は残す。鍵ファイルがなく agent が起動しない場合は、先に手順 3 の切り替えと再ロードを行い、手順 2 の `.next` を省いて確認後、手順 4 に進む。
2. 認証 agent に新鍵を追加し、接続先ごとに `host` を設定して新鍵だけで接続する。`-S none` で既存接続の再利用を避け、`IdentitiesOnly` と公開鍵ファイルで agent の鍵を指定する。失敗した接続先では既存セッションから登録先・権限・指紋を確認する。

   ```bash
   SSH_AUTH_SOCK=~/.local/state/ssh-agent.sock ssh-add ~/.ssh/id_ed25519.next
   ssh -S none -o BatchMode=yes -o PreferredAuthentications=publickey \
     -o IdentitiesOnly=yes -i ~/.ssh/id_ed25519.next.pub "$host" true
   ```

3. 全接続先で成功したら、旧ファイルがあれば同じ端末内で別名にし、新しい鍵のペアを `~/.ssh/id_ed25519` と `~/.ssh/id_ed25519.pub` に切り替える。上の表の**認証**の列だけを実行する。`ssh-keygen -lf ~/.ssh/id_ed25519.pub` と `SSH_AUTH_SOCK=~/.local/state/ssh-agent.sock ssh-add -l` の指紋が一致して新鍵だけが載っていることを確認する。
4. 各接続先で `ssh -S none -o BatchMode=yes -o PreferredAuthentications=publickey "$host" true` が通常の agent 経由で通ってから、対象端末の旧公開鍵の行だけを外し、もう一度接続を確認する。他端末でも同じ公開鍵を使っている場合はその端末の切り替えも済ませてから外す。通常は Git の署名設定は変えない。認証鍵が過去の署名用の `legacySigningPubKey` と一致し、漏洩した場合は、署名の信頼も撤回する。

### 3.4.1 GitHub の権限階層と ops App (module: `modules/programs/ghtkn.nix`)

GitHub への権限は強い順に 4 段に分ける。上の段の操作を下の段の token で代行しない。

| 段  | 主体                                        | 使う場所                                                           | 権限                                                                                                 |
| --- | ------------------------------------------- | ------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------- |
| 1   | iac-github (CI、OIDC + AWS Secrets Manager) | GitHub-hosted runner                                               | repo 設定・ruleset・environment・secret などの管理系すべて                                           |
| 2   | GitHub App `ghtkn-hikae-ops`                | mac-studio の host terminal と、host で動く AI agent。`ghops` 経由 | contents / workflows / actions / actions_variables / pull_requests write                             |
| 3   | GitHub App `ghtkn-hikae`                    | 既定。sandbox の AI agent も使う                                   | contents / pull_requests / issues / merge_queues / projects write。actions・checks・statuses は read |
| 4   | GitHub App `ghtkn-hikae-readonly`           | macbook-air、ms-a2                                                 | read のみ                                                                                            |

ops App は既定の agent (`~/.cache/ghtkn/agent.sock`) とは別の launchd agent `dev.egahika.ghtkn-ops-agent` が持つ。socket・token store は `~/.cache/ghtkn-ops/`、key は `~/.local/share/ghtkn-ops/`、config は `~/.config/ghtkn-ops/ghtkn.yaml` で、ai-sandbox はこれらを deny する。既定の `ghtkn.yaml` には ops App を載せない。

```bash
ghops ghauth                         # ops agent の unlock と device flow (初回と 8h 失効時)
ghops git push                       # .github/workflows を含む push
ghops gh workflow run ci.yml         # workflow の dispatch / rerun
ghops gh run rerun <id>
```

`ghops` は `GHTKN_CONFIG` / `GHTKN_AGENT_SOCKET` / `GHTKN_APP=HikaruEgashira/ghtkn-hikae-ops` を設定し、`GH_TOKEN` を外して引数のコマンドを実行する。sandbox の中では socket に届かないので失敗する。`ghtkn-hikae` で workflow ファイルを含む push をすると GitHub が `refusing to allow a GitHub App to create or update workflow ... without workflows permission` で拒否するので、そのときだけ `ghops` を付ける。host で動く AI agent (Claude Code など) も、workflow を含む push・dispatch・rerun に `ghops` を使ってよい (所有者の許可、2026-12-12)。ai-sandbox の中の agent からは引き続き届かない。ops App は workflow を変える作業そのものに使い、実行制御の迂回 (sandbox や既定 App が拒む操作を workflow 経由で実行する、必須 check・ruleset・権限を弱めて変更を通す、ops token を取り出す) には使わない。この制限は `modules/programs/harness/claude/auto-mode.json` の soft_deny `Ops App Circumvention` で auto mode に課す。

### 3.5 macOS 自動アップデートを固定する

`modules/darwin/org-baseline.nix` (確認・ダウンロード・重要な更新) と `modules/darwin/system.nix` (それ以外) の activation script が `/Library/Preferences/com.apple.SoftwareUpdate` を宣言管理する (`system.defaults.CustomSystemPreferences` は root の `~/Library/Preferences` に書くだけで実効値に届かないため使わない)。手で `sudo defaults write` する必要は無い。check と download は自動、macOS 本体の install は手動 (再起動を伴うため、§7.1 の月次 window で適用する)。

確認:

```bash
defaults read /Library/Preferences/com.apple.SoftwareUpdate | grep -E 'AutomaticCheckEnabled|AutomaticDownload|AutomaticallyInstallMacOSUpdates|CriticalUpdateInstall'
# AutomaticCheckEnabled = 1, AutomaticDownload = 1, AutomaticallyInstallMacOSUpdates = 0, CriticalUpdateInstall = 1
```

### 3.6 Fleet による端末管理

`docs/fleet.md` を参照。

### 3.7 ARTEX をローカル専用で常駐させる (module: `modules/programs/artex.nix`)

ARTEX は loopback (`127.0.0.1:8787` / `:8788`) でしか待ち受けない。待受は loopback のまま。tailnet からのアクセスは `tailscale serve --bg --https=8787 http://127.0.0.1:8787` で中継する (`https://mac-studio.tailc30b81.ts.net:8787`、tailnet only)。serve 設定は tailscaled state に永続化する。ALF blockall は維持する。MacBook Air と Mac Studio は Tailscale SSH を受けるため GUI 版ではなく nix-darwin の OSS tailscaled を使う (`modules/darwin/tailscale-ssh.nix`)。GUI 版が残る host では OSS tailscaled を userspace で並走させて login URL を activation が出力し、承認されて Running になってから `dev.egahika.tailscale-gui-retire` が GUI 版を外し tailscaled を utun に切り替える。SSH は tailscaled の netstack が終端するので ALF の影響を受けず、認可は tailnet ACL の ssh rule で行う。binary・data・secrets (`local.env`) は `~/.local/share/artex` に置く stateful なファイルで、宣言管理するのは launchd の起動条件だけ。binary を差し替えたら `launchctl kickstart -k gui/$(id -u)/dev.egahika.artex` で再起動する。

Tailscale SSH の session は tailscaled の子として動くので、macOS のプライバシー確認 (TCC) は tailscaled を責任プロセスとして扱う。launchd job は `/bin/sh` から Mach-O 本体 (`lib/tailscaled-tcc.nix`) を直接 exec し、確認画面に `tailscaled` と表示させる。nix の bash (起動 script や makeWrapper) を挟むと、表示も許可も「bash」に付き、同じ bash を責任プロセスとする全処理に権限が及ぶ。SSH 越しの操作で他 app のデータ (`~/Library/Containers/<他 app>` など) を読むと確認が出る。要求元が分かりにくい許可ダイアログが出て、許可が誤った binary に記録されることがある (2026-12-20、#503 の tccd 記録)。誤許可は `tccutil reset SystemPolicyAppData` で撤回した。この service の他の許可も消えるので、必要な app は次回の確認で許可し直す。

Postgres は TCP を待ち受けず、unix socket `~/.local/share/artex/run/` (0700) だけで受ける。認証は `modules/programs/artex/pg_hba.conf` が宣言する `local all all scram-sha-256` で、superuser `artex` の password は `~/.local/share/artex/local.env` の `ARTEX_PG_DSN` にだけ置く (URL の host 部を空にし、`?host=<socket dir>&sslmode=disable` で socket を指す)。`local.env` は wrapper が `KEY=VALUE` 行としてだけ読む (`modules/programs/artex/load-env.sh`、shell 評価はしない。両端の quote は外す)。shell 構文の行があると起動前に fail する。この socket dir は ai-sandbox の `unixSockets` に載せていないので、sandbox 内 agent は DB に到達できない。launchd の wrapper は起動毎に `~/.local/share/artex/pg/pg_hba.conf` を repo 宣言と比較し、違えば上書きしてから postgres を起動する (drift の修復ログは `pg.log`)。停止時は launchd の SIGTERM を wrapper が SIGINT (fast shutdown) に変換し、`ExitTimeOut` 60s 内に checkpoint を終えて止まる。

接続:

```bash
. ~/dotfiles/modules/programs/artex/load-env.sh; load_env_file ~/.local/share/artex/local.env
psql "$ARTEX_PG_DSN"
```

確認:

```bash
lsof -nP -iTCP -sTCP:LISTEN | grep -E ':(8787|8788) '   # 全て 127.0.0.1
nc -z 127.0.0.1 5432; echo $?                          # 1 (Postgres は TCP を開けない)
psql -h ~/.local/share/artex/run -U artex -d artex -c 'select 1'   # password を求められる
tailscale serve status # Mac Studio は tailnet 中継: :8787 (ARTEX) / :8765 (ledger) / :8766 (parsentry)。443 は T3 Code、:8317 は中継先消失した stale 設定
```

復旧 (password 紛失・pg_hba 切替失敗で ARTEX が DB に繋がらない):

1. `launchctl bootout gui/$(id -u)/dev.egahika.artex-postgres` で止め、`~/.local/share/artex/pg/pg_hba.conf` を `local all all trust` に書き換えて `postgres -D ~/.local/share/artex/pg -k ~/.local/share/artex/run -c listen_addresses=` を手で起動する。
2. `openssl rand -hex 32` で新 password を作り、`psql -h ~/.local/share/artex/run -U artex -d postgres -c "ALTER USER artex PASSWORD '<pw>'"` を実行、`local.env` の `ARTEX_PG_DSN` を書き換える (直前の版は `local.env.bak`)。
3. 手起動の postgres を止めて `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.egahika.artex-postgres.plist` で戻す。wrapper が pg_hba を scram-sha-256 に修復する。`launchctl kickstart -k gui/$(id -u)/dev.egahika.artex` で ARTEX を再起動し、`artex.log` に `listening on 127.0.0.1:8787` が出ることを確認する。

### 3.9 Tailnet Lock と exit node

Tailnet Lock は有効で、信頼する署名鍵は mac-studio と macbook-air である。ms-a2 は低区分なので署名鍵にしない。署名のない node は tailnet に参加しても他の node から見えない。そのため、Tailscale の制御面が侵害されても、勝手に node を足して通信を傍受することはできない。

- 解除用の secret: 1 つは mac-studio の Secure Enclave 宛てに age で暗号化して `~/.config/secrets/tailnet-lock-disablement.age` に置く。復号は `age -d -i ~/.config/secrets/age-se.txt` で行う。この鍵の access control は `none` (§4.6)。もう 1 つは Tailscale support に預けている (`--gen-disablement-for-support`)。解除する場合は `tailscale lock disable <secret>` を使う。
- 新しい node の追加: 参加させたあと mac-studio で `tailscale lock status` を実行し、locked out の一覧から node key を確認して `tailscale lock sign <nodekey:...>` で署名する。Fleet の ECS node (`tag:fleet`) は `TS_AUTH_ONCE` で初回に一度だけ参加するので、初回だけ署名すればよい。
- 署名鍵の追加: 追加する端末で `tailscale lock status` を実行して `tlpub:` 鍵を確認し、mac-studio で `tailscale lock add <tlpub:...>` を実行する。
- exit node: mac-studio が広告し、`iac-tailscale` の `autoApprovers.exitNode` (`autogroup:member`) が承認する。スマホと macbook-air は外出先で `tailscale set --exit-node=mac-studio --exit-node-allow-lan-access` を使う。

### 3.10 mac-studio のブラウザ認証をスマホ承認で通す (module: `modules/programs/browser-auth`)

mac-studio の Chrome で `dotfiles.browserAuth.sites` のサイトにログインするとき、資格情報を macbook-air の Bitwarden から受け取る。vault と passkey の秘密鍵は air から出ない。mac-studio に届くのは、スマホで承認した 1 件のパスワード (と TOTP) か、passkey の署名だけ。

```text
Chrome 拡張 (mac-studio) --POST /v1/request--> approver (macbook-air, tailscale serve :8443)
                                                 |-- SSE /v1/events (tailnet) --> スマホの承認アプリ
スマホ --GET/POST /a/<id> (tailnet)-------------> approver --> bw で検索・署名して応答
```

- passkey: ページの `navigator.credentials.get()` を拡張が横取りする。approver は origin と rpId を照合してから、Bitwarden の `fido2Credentials` の鍵で assertion を作る。conditional mediation (autofill UI) は横取りしない。該当する passkey が無ければ Chrome の通常の処理に戻す
- パスワード: 拡張のボタンか `Alt+Shift+L` で、そのタブの origin に対する要求を出す
- 承認ページには要求元の host、サイトの origin、候補のアカウントが出る。90 秒で期限切れ
- 通知は第三者の push (ntfy, FCM) を通さない。スマホの承認アプリが tailnet 越しに `GET /v1/events` (Server-Sent Events) を購読し、`approval` (`id`, `title`, `body`, `url`, `expires`) と `resolved` (`id`) を受け取る。接続時には保留中の要求も流す
- approver は TCP を listen せず、0700 の `~/.local/state/browser-auth/approver.sock` (Unix socket) だけで待ち受け、`tailscale serve` が `unix:` target で向ける。接続ごとに kernel の peer pid から相手の実行 file を引き、`tailscaled` 以外の接続は `X-Forwarded-For` の有無にかかわらず拒否する (偽の header で `/v1/request`、`/v1/events`、`/a/<id>` を通せない)
- 要求元は `approver.requesters` の tag なしの同一利用者 host、承認はスマホ (OS が android / iOS) の同一利用者だけ。どちらも `tailscale whois` で確かめる
- サイトを増やすには `sites` に登録可能ドメインを足す。approver と拡張の content script の範囲が同時に変わる
- 監査ログは air の `~/.local/state/browser-auth/audit.jsonl`。資格情報は書かない

初回だけ必要な手順:

1. macbook-air で `bw login` 済みかつ `bw-touchid-enroll` 済みであること。approver は最初の要求で 1 回 Touch ID を求め、その後 12 時間 session を保つ
2. スマホに承認アプリを入れ、購読先に `https://macbook-air.tailc30b81.ts.net:8443` を登録する
3. mac-studio の Chrome で `chrome://extensions` の Developer mode を有効にし、Load unpacked で `~/.local/share/browser-auth/extension` を読み込む
4. スマホから air の承認ページに届くよう、iac-tailscale の grant (`posture` なしの member → macbook-air の tcp:8443) が適用されていること

## 4. トラブルシュート

### 4.1 switch が失敗した

`provenance verification failed` の場合は両層とも適用前である。対象の main、追跡ファイルの変更、署名者一覧と来歴を[来歴検証手順](#反映前の来歴検証)で照合し、該当する main に署名し直す。

1. eval で `infinite recursion` → 直近の module 編集を疑う。`git diff HEAD~1` で範囲を絞る。
2. `/etc` の衝突 → `Unexpected files in /etc, aborting activation` が出たら、表示された file を `.before-nix-darwin` に rename して再実行する。nix-darwin は中身が未知の `/etc` を上書きしない。
3. 完全に動かなくなった → §5.1 の手順で層ごとに 1 つ前の generation へ戻す。

### 4.2 CI が落ちた

| 失敗ステップ                                  | 主因 / 対応                                                                                       |
| --------------------------------------------- | ------------------------------------------------------------------------------------------------- |
| `Run formatter check`                         | `nix fmt` を走らせて再 commit                                                                     |
| `Run linters (statix + deadnix + shellcheck)` | `nix run .#lint` をローカルで叩いてエラーを再現、修正                                             |
| `Evaluate home-manager configuration`         | platform-mismatch (darwin-only pkg を `cross` に入れた等)。`darwinOnly` に移す                    |
| `Eval determinism gate`                       | `builtins.currentTime` / IFD など impurity が混入した。当該 commit を切り戻し                     |
| `Build MEL`                                   | MEL essential pkg のいずれかが破損。nixpkgs を一時的に pin するか、必須パッケージの選定を見直す。 |

### 4.3 共有 skill の名前衝突

`nix run .#skills-audit` は `~/.agents/skills` を Pi の loader で読み、採用された skill と diagnostics を JSON で返す。diagnostics がある場合は終了コード 1。別のディレクトリは `nix run .#skills-audit -- /path/to/skills` で指定する。Pi の個人設定やプロジェクト設定は読み込まないため、対象外の探索先を含む起動時 diagnostics は別途確認する。

`~/.agents/skills` は 1 階層だけにする。Pi と Codex は配下を再帰探索するため、`synced/<bucket>/` のような第二の skill root を置くと、同名 skill が毎回 collision になる。claude.ai の skill 同期は managed settings (`modules/darwin/claude-code.nix`) の `syncClaudeAiSkills: false` で無効化してある。

衝突したら `collision.winnerPath` と `collision.loserPath` を確認し、負けた側の nested な複製を `~/.agents/skills/.trash/<timestamp>/` へ退避する。削除はしない。Pi は dot directory を探索しない。同じ実体への symlink は重複として数えない。退避後に監査を再実行し、diagnostics が空で、期待する `skills[].filePath` が選ばれたことを確認する。復旧時は退避先から元のパスへ戻す。

### 4.4 dotfiles-sync が動いていない

```bash
launchctl print gui/$(id -u)/dev.egahika.dotfiles-sync   # state 確認
launchctl kickstart -k gui/$(id -u)/dev.egahika.dotfiles-sync   # 強制実行
tail -n20 ~/.cache/dotfiles-sync.{log,err}                # 出力確認
tail -n5 ~/.cache/dotfiles-sync/metrics.jsonl             # 直近結果
```

### 4.5 `opencode` が無言でハングする (managed service の stale PID)

opencode v2 は background service (既定 `127.0.0.1:49374`) 経由で TUI を描画する。`~/.local/state/opencode/service.json` の `pid` が死んでいるのに、別の orphan `opencode serve --service` が port を掴んでいると、起動ごとに service 生成 → bind 失敗 → retry を繰り返し、TUI は空画面のまま返らない。

対話シェルの `opencode` と毎日 09:05 の `dev.egahika.opencode-service-health` は同じ preflight を使う。記録したポートが一致し、記録 PID の不在と単一の待受プロセスが `opencode serve --service` であることを確認できた場合に限り、SIGTERM を送り、終了後に service を再起動する。応答がないときは SIGKILL の前に再確認する。判定できないときは競合を報告して終了する。定期実行のログは `~/.cache/opencode-service-health.{log,err}` にある。

`Managed service port 49374 ... already in use` が続く場合は、記録と実際の待受を照合する。`service status` が `stopped` でも別のアプリが使っている場合がある。

```bash
jq '{pid, port}' "${XDG_STATE_HOME:-$HOME/.local/state}/opencode/service.json"
lsof -nP -iTCP:49374 -sTCP:LISTEN
ps -ww -p <pid> -o comm= -o args=
```

### 4.6 secret を rotate する

`~/.config/secrets/env.age` は age で暗号化した `KEY=value` 行、`~/.config/secrets/age-se.txt` が復号鍵の参照 (0600)。鍵本体はこの Mac の Secure Enclave にあり (`age-plugin-se`, access control `none`)、file を複製しても他の機械では復号できない。これが secret の唯一の正史で、シェル起動時には復号しない。読むのは `.envrc` の `use secrets` (§2.6) だけ。

```bash
cd ~/.config/secrets
plain=$(mktemp)
trap 'rm -f "$plain"' EXIT
age -d -i age-se.txt env.age >"$plain"
$EDITOR "$plain"
age -e -R <(age-plugin-se recipients -i age-se.txt) -o env.age "$plain"
```

Mac を乗り換えたら新しい機械で `age-plugin-se keygen --access-control none -o age-se.txt` を作り、旧機械で復号した平文を新 recipient で暗号化し直す。SE の鍵は backup できないので、平文の退避先は 1Password 等の別系統にする。

rotate 後は secret を使う repo で `direnv reload` する。direnv は `.envrc` の変更しか検知しないため、env.age の変更は手動 reload まで反映されない。

Bitwarden CLI の unlock は別系統。`bw-touchid-enroll` が `--access-control any-biometry` の SE 鍵 `bw-se.txt` を作り、マスターパスワードを `bw-master.age` に暗号化する。`bwu` は Touch ID で復号して `bw unlock` に渡し、`BW_SESSION` を現在のシェルに export する。マスターパスワードを変えたら enroll し直す。

### 4.7 nix-daemon / `/nix` がおかしい

daemon は nix-darwin 管理 (`org.nixos.nix-daemon`)、`/etc/nix/nix.conf` は `nix.settings` の生成物。

```bash
launchctl print system/org.nixos.nix-daemon | grep -E 'state|program'
nix store ping
sudo launchctl kickstart -k system/org.nixos.nix-daemon   # 設定変更を反映
sudo tail -n50 /var/log/nix-daemon.log                     # logFile 未設定なら unified log: sudo log show --last 5m --predicate 'process == "nix-daemon"'
```

`/nix` が未マウントの場合は、自動解除サービスを確認する。暗号化ボリュームは `fstab` だけでは解除できない。

```bash
sudo launchctl print system/org.nixos.darwin-store
sudo launchctl kickstart system/org.nixos.darwin-store
mount | grep ' /nix '
nix store info
```

`modules/darwin/nix-store.plist` は macOS の `security` と `diskutil` で System Keychain の既存鍵を渡す。鍵を画面やファイルへ出力しない。UUID を service 名とする鍵を先に探し、Determinate installer 由来の `Nix Store` 名の鍵を fallback とする。`/Volumes/Nix Store` など別の場所に自動マウントされた場合も、`StartOnMount` で検知して unmount し `/nix` に付け直す。

サービスが欠落して Nix を起動できない場合は、リポジトリから復旧する:

```bash
sudo install -o root -g wheel -m 644 ~/dotfiles/modules/darwin/nix-store.plist /Library/LaunchDaemons/org.nixos.darwin-store.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/org.nixos.darwin-store.plist
nix store info
nix run ~/dotfiles#switch
```

plist は `/nix` のマウント前に読める実ファイルとして nix-darwin activation が配置する。Determinate の実行ファイルやサービスは復元しない。再起動後に `mount` と `nix store info` を再確認する。

### 4.8 gh extension が起動しない

`nix run ~/dotfiles#audit` が報告した `${XDG_DATA_HOME:-$HOME/.local/share}/gh/extensions/gh-<name>` を確認する。`gh extension install` は既存の entry を置き換えない。

- `DANGLING`: `readlink` で確認した先に clone を戻す。場所が変わった場合は切れたリンクだけを `unlink` し、移動先の clone で `gh extension install .` を実行する。
- `BROKEN` (実行権限だけが不足): 配布元と内容を確認し、entry 内の実行ファイル `gh-<name>` に `chmod u+x` で権限を戻す。
- `BROKEN` (実行ファイル欠落など): ローカル開発用リンクなら clone 内で再ビルドする。配布版なら entry を extensions の外の空のディレクトリへ `mv` で退避し、`gh extension install <owner>/gh-<name>` で再導入する。

復旧後に `nix run ~/dotfiles#audit` を再実行する。

symlink 型の clone は `ghq-clean.py` が `gh extension target` として保護する (7.3)。

### 4.9 AWS の SSO session を張り直す / broker が応答しない

参照用の `default` などは `aws-cred-client` から `~/.cache/aws-cred/agent.sock` に接続する。`hikae-admin-sso`、`gh-intel-management-admin` と role chain は `aws-cred-admin-client` と `~/.cache/aws-cred-admin/agent.sock` を使う。sandbox が接続できるのは参照用だけで、管理用 socket と SSO cache は対象外。各 broker は host 側で短寿命 credential を取得する。詳細は [AWS credential broker](solutions/secrets/aws-credential-broker.md)。

```bash
aws sso login --sso-session hikae                            # sandbox 外の端末で実行 (90 日毎)。profile 名ではなく session 名を渡す
aws sso login --sso-session gh-intel                         # gh-intel の Organization の Identity Center。gh-intel-management-readonly と sisaku-security-readonly が使う
aws sts get-caller-identity --profile default                # broker 経由で復帰を確認。再起動は不要
launchctl print gui/$(id -u)/dev.egahika.aws-cred-agent      # broker の state
launchctl kickstart -k gui/$(id -u)/dev.egahika.aws-cred-agent
tail -n20 ~/Library/Logs/aws-cred-agent.log
~/.local/bin/aws-cred-client sso-readonly | jq .Expiration   # broker 単体の疎通。allowlist 外の profile 名は exit 1
```

sandbox 内の `aws sso login` は cache に書けず失敗する。これは仕様で、login は常に sandbox 外で行う。broker の allowlist (read 系の `sso-readonly` / `sisaku-security-readonly-sso` / `gh-intel-management-readonly-sso`、特権の `sso-admin` / `gh-intel-management-admin-sso` / `*-chain`) を増減するときは `modules/programs/aws.nix` の `agents` と `tests/aws-cred-broker.sh` を同時に更新する。

### 4.10 telemetry-audit が未分類の tool を報告した

Home Manager の activation ごとに `scripts/telemetry-scan.py` が背景で走り、Nix profile・Aqua pkgs・`/Applications` のバイナリから telemetry 用の環境変数名と送信先ホストを抽出する。`lib/telemetry-ledger.json` に無い tool を見つけると macOS 通知を出し、詳細を `~/.local/state/telemetry-audit.log` に残す。手動では `nix run .#telemetry-audit` (未分類があれば exit 1、`--json` で全検出結果)。走査結果は `~/.cache/telemetry-audit.json` に size/mtime で cache する。

台帳への分類:

| status     | 条件                                     | 書くもの                                                                                      |
| ---------- | ---------------------------------------- | --------------------------------------------------------------------------------------------- |
| `disabled` | opt-out の手段がある                     | 手段を宣言化する (`modules/programs/telemetry-optout.nix` の env、managed policy 等) と `via` |
| `blocked`  | opt-out が無い                           | `domains` に NextDNS の拒否リストに登録する送信先 hostname を記録する                         |
| `none`     | 検出は文字列の誤検出 (検知対象の API 等) | 誤検出の理由を `via`                                                                          |

`telemetry-scan.py` は台帳への分類を確認する。`domains` を書いても NextDNS の設定は変わらない。`disabled` の送信先も含めて DNS で遮断する場合は、対象の NextDNS プロファイルの拒否リストに追加し、§3.3 でそのプロファイルの利用を確認してから対象ドメインの問い合わせが遮断されることを確認する。opt-out の可否は上流 docs か実装 (`--help`、bundle 内の設定読み込み処理) で確かめる。

### 4.11 停電・tailnet 断からの復旧と常時観測 (module: `hosts/ms-a2/tailnet-observer.nix`)

常時稼働の ms-a2 が 1 分ごとに mac-studio を `tailscale ping` で観測する。ms-a2 は `tag:untrusted-dev` なので TCP は ACL (iac-tailscale) で届かず、ACL の外にある disco ping だけを使う。mac-studio には書き込まず、判定結果で mac-studio を操作しない (threat-model §1)。ms-a2 の観測は侵害時に偽れるので、補助の信号として扱う。

| sample     | 意味                                                          |
| ---------- | ------------------------------------------------------------- |
| `ok`       | 直接経路で pong                                               |
| `relay`    | DERP 経由で pong。正常扱い (NAT の都合で起こる)               |
| `no-pong`  | 制御面は online だが disco が届かない (経路・休止の途中など)  |
| `offline`  | 制御面も offline で disco も届かない (電源・休止・回線)       |
| `observer` | ms-a2 自身の tailscaled が Running でない。対象の判定にしない |
| `unknown`  | peer が netmap に無い、出力を解釈できない                     |

同じ異常が 3 回連続で `investigate`、正常 2 回連続で `recovered`。150 秒を超える空白は連続とみなさない。

```bash
journalctl -u tailnet-observer -p warning --since today   # 障害・回復・観測欠落の遷移だけ
journalctl -u tailnet-observer -n 5                       # 毎分の sample と判定
sudo jq . /var/lib/private/tailnet-observer/state.json
systemctl list-timers tailnet-observer.timer
```

外部の欠測監視 (Healthchecks.io などの dead-man switch) へ送るときは、ping URL を root 0600 で `/etc/credstore/tailnet-observer.observer` (ms-a2 自身の観測が動いている) と `/etc/credstore/tailnet-observer.mac-studio` (mac-studio の判定) に置く。無ければ外部へ何も送らない。正常と回復は URL へ、障害は `URL/fail` へ空の POST をし、判定保留と観測欠落では送らない。URL は curl の設定として標準入力で渡し、argv と journal に残さない。ms-a2 は信頼区分が低いので、置く URL はそのチェックにしか送れない送信専用のものに限り、管理 API キーは置かない。撤回はファイルを消すだけでよい。

障害時は次の順に確かめる。

1. `observer` / 観測欠落: ms-a2 自身の tailscaled と回線を先に疑う。mac-studio の停止とは断定しない
2. `offline`: mac-studio の電源・休止 (`pmset -g log | grep -E 'Sleep|Wake'`)・回線。停電後なら現地で電源投入と FileVault 解除、GUI ログインを順に行う。T3 Code は login 後の起動補完で戻る
3. `no-pong` が続くが他端末からは届く: ms-a2 側の経路を疑う
4. 復旧は `recovered` と、Air からの T3 Code の HTTPS 応答で確かめる

停電後の自動起動 (`pmset -c autorestart 1`) と ms-a2 の UEFI の AC 復帰は管理者操作で、暗号化ディスクの解除は引き続き人が行う。

### 4.12 ms-a2 の claude runner の secret を確認・失効する (module: `hosts/ms-a2/claude-runner.nix`)

`/etc/claude-runner/env` には Claude の self-hosted environment の environment secret (管理画面では environment key) だけを `SELF_HOSTED_RUNNER_ENVIRONMENT_SECRET` で置く。この secret でできるのは、runner の登録と、その environment に届いた session の受け取りである。発行元で権限をさらに絞る設定は無い。

systemd は file を root で読むが、値は runner の環境変数に入り、session も同じ `claude-runner` ユーザーで動く。session からは読めるものとして扱う ([公式の説明](https://code.claude.com/docs/en/self-hosted-environments-deploy))。GitHub や AWS の token をこの file に置かない。

変数名だけを確かめる (値は表示しない):

```bash
sudo sed -n 's/=.*//p' /etc/claude-runner/env   # SELF_HOSTED_RUNNER_ENVIRONMENT_SECRET だけなら正常
```

同じ条件を service の起動前にも検査する (`hosts/ms-a2/claude-runner-env.sh`)。他の変数か、`変数名=値` の 1 行に収まらない行があれば、runner は起動しない。unit は failed にならず、`systemctl restart` も成功で終わるので、次の手順で確かめる。

1. `systemctl status claude-self-hosted-runner` が inactive なら、`journalctl -u claude-self-hosted-runner -n 20` で拒否の理由を見る。出るのは変数名か行番号だけで、値は出ない
2. `sudoedit /etc/claude-runner/env` で、余分な変数や行を外す。外した資格情報は session から読めた可能性があるので、発行元で失効させる
3. `sudo systemctl restart claude-self-hosted-runner` を実行し、`systemctl status claude-self-hosted-runner` が active になったことを確かめる

侵害を疑ったときは、本人 (組織の Owner) が次の順に行う。

1. claude.ai の Cloud environments の Activity で、疑わしい session の Revoke token を選ぶ
2. 同じ environment の Configuration で新しい secret を発行し、古い secret を失効させる。古い secret の runner は登録を拒否されて終了し、実行中の session も止まる
3. ms-a2 の `/etc/claude-runner/env` を root 0400 のまま新しい値に置き換え、`sudo systemctl restart claude-self-hosted-runner` を実行する
4. `systemctl status claude-self-hosted-runner` と `curl -fsS http://127.0.0.1:8080/healthz` で復帰を確かめる

runner を使わないときは、手順 2 で失効させた後に file を消す。file が無ければ service は起動しない。

## 5. 緊急時 / ロールバック

### 5.1 直近の switch を巻き戻す

ユーザー層 (root 不要):

```bash
home-manager generations | head -3
/nix/store/<PREVIOUS-HASH>-home-manager-generation/activate
```

OS 層:

```bash
darwin-rebuild --list-generations | head -3   # 直近 gen を確認
sudo darwin-rebuild --rollback                # 1 つ前へ
```

### 5.2 main の変更を取り消す

```bash
cd ~/dotfiles
git fetch origin main
git worktree add -b revert/bad-change ../dotfiles-revert origin/main
cd ../dotfiles-revert
git revert <BAD_COMMIT>             # merge commit の場合は git revert -m 1 <BAD_COMMIT>
git push -u origin HEAD
gh pr create --base main --fill
gh pr merge --auto --squash
```

### 5.3 cachix substituter trust を撤回

Mac の既定設定から外すには `modules/darwin/nix.nix` の `nix.settings` から `nix-community.cachix.org` の URL と公開鍵を外す。両 Mac がこの設定を使う。merge 後に対象の Mac で[来歴を検証して switch](#反映前の来歴検証) し、`nix config show substituters` と `nix config show trusted-public-keys` で確認する。`/etc/nix/nix.conf` は生成物である。

flake と CI でも信頼を撤回する場合は `flake.nix` の `nixConfig` と `.github/workflows/ci.yml` の `validate` にある `extra-substituters` と `extra-trusted-public-keys` からも該当する URL と公開鍵を外す。Mac の既定設定だけを変更しても、flake 設定の受け入れ時と CI ではこのキャッシュが引き続き使われる。

## 6. 新マシン bootstrap (将来の自分のため)

```bash
# 1) upstream Nix を入れる (daemon と /nix volume は installer が作る)
curl -fsSL https://nixos.org/nix/install | sh -s -- --daemon

# 2) リポを取得する
git clone https://github.com/HikaruEgashira/dotfiles ~/dotfiles
cd ~/dotfiles
```

署名用の Air を新規に用意するときは、先に `modules/darwin/native-apps/install-system-apps.sh` の配布元・ハッシュ・署名を照合して Secretive を導入し、来歴鍵を登録する。[反映前の来歴検証](#反映前の来歴検証) に従い、本人が配布を承認した main を `nix --extra-experimental-features "nix-command flakes" run .#switch` で適用する。Home Manager が Aqua のリンクを作り、nix-darwin が native app を導入する。Git 署名と SSH 認証には §3.4 でこの Mac の鍵を用意する。

### 6.1 NixOS-WSL (Windows PC)

[NixOS-WSL](https://github.com/nix-community/NixOS-WSL) を導入し、初回は `nixos` でシステム層を適用する。`hosts/wsl/default.nix` が既定ユーザー `hikae`、linger、パスワード無し sudo、`nix-ld`、flakes と `trusted-users` を設定する。

```bash
nix-shell -p git --run 'git clone https://github.com/HikaruEgashira/dotfiles ~/dotfiles'
nixos-version
grep system.stateVersion ~/dotfiles/hosts/wsl/default.nix
```

初回の `system.stateVersion` は導入した tarball の NixOS release に合わせてから switch する。既存 host では release notes の移行手順を確認した後だけ上げる。

```bash
sudo sh -ec '
  nixos-rebuild switch --flake "$1#wsl"
  mv -T --update=none-fail "$1" /home/hikae/dotfiles
  chown -R hikae /home/hikae/dotfiles
' sh "$HOME/dotfiles"
```

Windows 側で `wsl.exe --terminate NixOS`、`wsl.exe -d NixOS` の順に実行する。`hikae` で入り直し、端末専用の鍵を作ってから Home Manager を適用する。Windows 側の git 設定もこの activation が生成する (`hosts/wsl/windows.nix`)。

```bash
test "$(id -un)" = hikae && test -d ~/dotfiles/.git || exit 1
install -d -m 700 ~/.ssh
ssh-keygen -t ed25519 -N "" -C "hikae@wsl-sign" -f ~/.ssh/id_ed25519_sign
ssh-keygen -t ed25519 -N "" -C "hikae@wsl" -f ~/.ssh/id_ed25519
cd ~/dotfiles && nix run '.#homeConfigurations."hikae@wsl".activationPackage'
ghauth
```

§3.4 の「署名鍵の再生成」の手順 2 から進める。`signingKeys.wsl` を更新した main を反映し、WSL と Windows で `git config --get user.signingkey` の一致を確認する。`windowsGit: Windows interop unavailable` が出たときは、Windows から `wsl.exe -d NixOS` で入り直し、`cmd.exe` と `WSL_DISTRO_NAME` を利用できる状態で activation をやり直す。認証鍵は利用する接続先にだけ登録する。

`nixos-wsl` input の lock entry は `nix flake update nixos-wsl` で作り、PR に含める。Nix が無い環境で input を足したときは、`flake-update` workflow を `lock_input=nixos-wsl` (結果を残す Issue があれば `issue_number`) で dispatch すると、bot が flake.lock を更新する PR を作る。CI は eval 前に `nix flake lock` を走らせるため、lock 前の PR でも formatter check の source が eval 中に変わらない。

常駐は launchd の代わりに systemd user service で動く。

```bash
systemctl --user status ssh-agent ssh-sign-agent ghtkn-agent   # state 確認
systemctl --user restart ghtkn-agent                           # 再起動 (ghtkn-unlock が解除し直す)
journalctl --user -u ssh-sign-agent -n 20                      # ログ
```

#### WSL VM 起動後の ghtkn unlock

ghtkn-agent は locked で起動する。`users.users.hikae.linger = true` で session 終了時の停止は防げるが、WSL VM 自体が idle で停止すると、次の boot で agent は locked に戻る。そこで `ghtkn-unlock.service` が、agent が起動して応答するのを待ってから `ghtkn-unlock unlock` を 1 回実行する。agent を再起動したときも同じように解除する。

`ghtkn-unlock` (`modules/programs/ghtkn/dpapi-unlock.py`、WSL だけに置く) は、passphrase を Windows の DPAPI (CurrentUser) で暗号化して `~/.local/share/ghtkn-dpapi/passphrase.dpapi` に保管し、復号して agent に渡す。`.wslconfig` の `vmIdleTimeout` や keep-alive で VM を止めない手は、割り当てメモリ (40GB) を常時確保し続けるため採用しない。

初回登録: `ghauth` で agent の passphrase を決めてから、同じ値を端末で登録する。passphrase を変えたときも登録し直す。

```bash
ghauth
~/.local/share/ghtkn-dpapi/ghtkn-unlock register   # 端末で 2 回入力する
ghtkn agent lock                                   # 登録値の確認。いったん lock して service で解除する
systemctl --user restart ghtkn-unlock
journalctl --user -u ghtkn-unlock -n 20            # `ghtkn agent is unlocked` が出れば成功
```

VM 再起動後の実機確認: 登録と適用を終えた後に 1 回行う。Windows 側で `wsl.exe --terminate NixOS`、`wsl.exe -d NixOS` の順に実行し、`ghauth` を実行せずに次を確かめる。

```bash
systemctl --user status ghtkn-agent                    # active (running)
journalctl --user -u ghtkn-unlock -b -n 20             # `ghtkn agent is unlocked`
ghtkn info | jq .agent.locked                          # false
gh api user --jq .login                                # gh が通る
git -C ~/dotfiles push --dry-run origin HEAD:refs/heads/ghtkn-unlock-check   # git push の認証が通る (branch は作らない)
```

解除しても、保存済みの token (8h) が期限切れなら `gh` と git push は device flow を求める。その場合は `ghauth` で取り直す。refresh token は有効化していないため、自動解除では省けない。確認は `ghauth` の直後、8 時間以内に行う。

失敗したとき: agent は locked のまま動き続け、login も妨げない。理由を journal で確認し、`ghauth` で解除する。

```bash
systemctl --user status ghtkn-unlock                   # 失敗していれば failed
journalctl --user -u ghtkn-unlock -b                   # 理由 (秘密は出ない)
ghauth                                                 # unlock と必要なら device flow
```

保管値の削除: 以後の起動では自動で解除せず、`ghtkn-unlock.service` は `no stored passphrase` で失敗する。agent の passphrase と token は変わらないので、`ghauth` で解除する。

```bash
rm ~/.local/share/ghtkn-dpapi/passphrase.dpapi
```

- 保管値が無い、復号に失敗した、passphrase が違うときは、秘密を出さずに非 0 で終わる。その場合は従来どおり `ghauth` で解除する。
- refresh token は有効化しない。保存済みの refresh token を破棄する確認が出たときは、答えずに失敗する。
- ai-sandbox は `~/.local/share/ghtkn-dpapi` を dir ごと deny する。
- DPAPI が守るのは、保管値のファイルだけが漏れた場合である。同じ Windows ユーザーで動き、保管値を読めるプロセスは復号できる。

## 7. 容量

Mac ではログイン時と以降 10 分毎に `dev.egahika.resource-audit` が測定する。メモリ圧力は `kern.memorystatus_vm_pressure_level` の 1 が normal、2 が warning、4 が critical。取得失敗や未知の値は unknown になる。`memory_pressure -Q` の空き率は参考値として別に記録する。ディスク空き率は監査と回収の両方で `df -Pk "$HOME"` の Available ÷ 1024-blocks を使う。9.99% は回収対象、10% は目標達成。

```sh
python3 -I ~/dotfiles/scripts/resource-audit.py --dry-run          # 今の測定値だけを表示
tail -n 4 "${XDG_STATE_HOME:-$HOME/.local/state}/resource-audit/history.jsonl"
launchctl print "gui/$(id -u)/dev.egahika.resource-audit" | grep -E 'state =|runs =|last exit code'
launchctl print "gui/$(id -u)/dev.egahika.disk-maintenance" | grep -E 'state =|runs =|last exit code'
tail -n 20 ~/.cache/disk-maintenance.{log,err}
```

メモリ圧力の warning / critical はアクティビティモニタの「メモリ」で確認する。その時点の RSS 上位 5 プロセスの会計名を `top_rss_names` に残す。ディスク空き 10% 未満では上記の回収ジョブとログを確認し、候補の再確認には `~/dotfiles/scripts/disk-maintenance.sh --dry-run` を使う。監査の定期測定はディレクトリを走査しない。

履歴は直近 1008 件 (10 分間隔で 7 日分)。ディレクトリは 0700、ファイルは 0600。`time` は Unix 秒、`null` は診断値の欠測を表す。メモリ圧力またはディスク容量を取得できない場合も通知する。同じ理由の通知は 6 時間に 1 回で、warning から critical への悪化は次の測定で通知する。`notification_failed` は通知コマンドの失敗を示し、次の測定で再試行する。

ディスクの回収は `scripts/disk-maintenance.sh` の ladder が担う。再び詰まったら ladder が `report_candidates` で候補を出す。

| 回収経路                            | 対象                                                                                                                                                                                 |
| ----------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| ladder (6h 毎、空き 10% 未満で発火) | Nix の 30 日超の旧世代、未参照 path、重複内容、専用キャッシュ、再取得できる Codex 旧版を回収する。ARTEX の `import/`・`backups/`・`deploy-staging/`、ゴミ箱、Podman は候補表示のみ。 |
| tombstone (毎回、空き率に関係なく)  | `~/go/pkg/mod`、`~/Library/pnpm/store`、`~/.cache/mise` を回収する。`~/ghq/**/.pnpm-store` は同名の作業データと区別できないため候補表示のみ。                                        |
| 手動 / `--empty-trash`              | ゴミ箱への追加日時を取得でき、7 日以上経った通常ファイル (リンク数 1) とディレクトリだけを削除する。                                                                                 |
| 手動 / `--podman-prune`             | `podman system prune` を確認ありで実行する。停止中の container の書き込み層も失う。dangling image もローカルにしかない場合がある。                                                   |
| 手動 / `--podman-machine NAME`      | Podman の段で指定した停止済み VM だけを削除する。`--days` は VM に影響しない。                                                                                                       |
| `--archive PATH`                    | 唯一のコピーだが手元に要らないもの (Codex 作業 dir、旧 workspace)。7.2                                                                                                               |
| OS (sudo)                           | 適用待ち macOS 更新 (Preboot `cryptex1/proposed`)。7.1                                                                                                                               |

6 時間毎の回収ジョブで `~/.local/share/artex`、`~/.local/share/containers`、`~/Documents/Codex`、`~/.omlx/models`、`~/.omlx/cache` のサイズを測る。`~/.local/state/disk-maintenance/sizes.tsv` に日付とこの順の 5 列 (KiB) を 7 日毎に追記する。未導入などで取得できないサイズは `NA`。前回記録と今回の両方に数値がある列だけを比較し、増えた項目を回収ログの `増加:` 行に出す。旧形式の 3 列もそのまま読める。oMLX はモデル本体とキャッシュのどちらが増えたかを、この 2 列で確認する。oMLX の両ディレクトリ、artex の `pg/`、containers の VM disk はサイズ測定だけを行う。

Nix は `~/.local/state/nix/profiles/` の `home-manager` と `profile` について、作成日が 30 日前より古い世代を番号で指定して削除する。現行・その直前 3 世代・ロールバック中に現行より新しい世代は残す。一覧を取得・判定できない profile は保留し、`nix-collect-garbage` で未参照 path を回収する。`--days` はキャッシュの保持日数だけを変える。

Codex は standalone の `current` と Aqua の `~/.config/aqua/aqua.yaml` の指定版をそれぞれ基準とし、現行・直前の版・現行より新しい版・standalone の選択履歴の前回版を残す。旧版は `codex-package.json` の版と対象 OS・CPU を照合し、OpenAI の GitHub Releases で同じ版の対応アセットが公開済みでサイズと SHA-256 が記録されているかを確認する。確認できない版は回収候補として表示する。`lsof` で使用中または判定不能の版は残す。

キャッシュ段の `~/.cache/uv` は `uv cache prune --offline --no-config --cache-dir "$HOME/.cache/uv"` で未参照分を回収する。uv 自身が参照と使用状況を判定する。`--dry-run` では実行予定のコマンドを表示する。

`--dry-run` は空き率が目標以上でも、`Documents/Codex/YYYY-MM-DD` のうち 30 日より古いものを archive 候補として表示する。`~/ghq/**/packages/*/.local` は目標未達時の候補に出すだけで、削除は repo 側に任せる。

### 7.1 macOS 更新の月次適用 (sudo が要る、ladder の対象外)

Preboot と `/System/Volumes/Update` が膨らむのは download 済みで適用していない更新が積まれているため。放置すると 20G 前後が常時占有され、版が進むたびに再 download される。

運用は「download は自動、install は月初の手動 window」に固定する。`AutomaticallyInstallMacOSUpdates` は採用しない。夜間の自動再起動は artex / ghtkn-agent / ssh-agent など常駐 agent を無警告で落とし、ghtkn の再認証 (`ghauth`) と artex の再起動確認が翌朝まで遅れるため。設定は `modules/darwin/system.nix` (§3.5)。

月初の window で次を行う。ladder の `report_candidates` が Preboot の staged サイズを出していれば、それが適用待ちの合図。

```sh
softwareupdate --list                       # 適用待ちの一覧 (minor を優先、major は別途判断)
tmutil listlocalsnapshots /                 # com.apple.os.update-* が staged 更新の実体
sudo softwareupdate --install '<Label>' --restart   # <Label> は上の一覧の値
```

再起動後は `nix run ~/dotfiles#launchd-audit` で未知のラベルを調べる。必要な常駐 agent の状態は `launchctl print gui/$(id -u)/<label>` で確認し、登録済みで停止していれば `launchctl kickstart gui/$(id -u)/<label>` で起動する。GitHub の認証は `ghauth` で戻す。スナップショットを先に消すと staged 更新が壊れるので、必ず適用を先に済ませる。次の major は minor と同じ手順で適用できるが、nix-darwin と Nix installer の対応を確認してから行う。

### 7.2 S3 への退避 (`--archive`)

bucket は `hikae-archive-951872725222` (iac-aws `projects/other/archive.tf`)。CLI の default profile (ReadOnlyAccess) に `PutObject` 系だけ bucket policy で足してあり、削除は `hikae-admin-sso` でしかできない。object は GLACIER_IR (即時取得、$4/TB/月)、key は `<hostname>/<HOME からの相対 path>`、directory は `.tar.zst` に固めて置く。

```sh
aws sso login --sso-session hikae                                  # 90 日毎 (4.9)
~/dotfiles/scripts/disk-maintenance.sh --archive ~/.local/share/artex/import/opt-artex.tar.zst
aws s3 ls s3://hikae-archive-951872725222/ --recursive             # 一覧
aws s3 cp s3://hikae-archive-951872725222/<key> ./                 # 戻す (GLACIER_IR は restore 不要)
```

upload 後に `head-object` の `ContentLength` と `x-amz-meta-sha256` を手元の値と照合する。さらに S3 本体を読み戻し、転送後の元データも再度 SHA-256 を計算して、すべて一致した場合にローカルを消す。読み戻しには取得料金がかかる。ディレクトリは書き込みを止めてから退避する。SSO セッションが要るので launchd からは走らせず、ladder は候補を report に出すだけに留める。

### 7.3 ghq clone / branch の棚卸し

`clean-worktree.sh` は未ロックの branch 付き worktree を対象にする。マージ済み PR の head SHA が一致するか、origin の既定 branch に取り込み済みか、最終活動から 7 日を超える場合に、未コミット・未追跡・ignore 対象のファイルがないことを確認して削除する。`--force` でもこの確認を行う。ローカル branch は origin の既定 branch に同じコミットが含まれる場合だけ削除する。未 push のコミットは残した branch から `git worktree add <path> <branch>` で戻せる。detached HEAD と実体のない登録は残す。

`ghq-clean.py` は `~/ghq/github.com/<owner>/<repo>` 直下の `.git` directory を clone root として扱い、linked worktree (`.git` file) は既存 `clean-worktree.sh` の管理対象として数を分けて表示する。候補は remote が archived、または最新 local ref commit と GitHub `pushedAt` の新しい方が既定14日以上前の clone。dirty な clone と linked worktree を持つ clone は保護する。`~/.local/share/gh/extensions` の symlink が指す clone も保護する (ローカル開発中の gh extension は binary を repo 内に持つため、clone を消すと extension が起動しなくなる)。gh extension directory を読めない場合は全 clone を `unknown` として削除候補にしない。remote ref から到達できない commit (local-only commit) を持つ clone と upstream の無い branch を持つ clone も既定で保護し、理由に `local_only_commits=N` / `upstreamless_branches=N` を出す。push していない作業を含めて候補にしたい時だけ `--allow-unpushed` を付ける。

remote metadata は最大25 repository slugを1 GraphQL requestにまとめ、owner-onlyの `~/.cache/ghq-clean/metadata.json` に24時間 cache する。失敗時は同じ期間 API を再試行せず、cache が無い/古い/取得失敗なら `unknown` として削除候補にしない。GraphQL の null は deleted と権限不足の private repository を区別できないため、どちらも `unknown` にする。

定期実行は `disk-maintenance.sh` から `--dry-run` を呼ぶだけで、clone を削除しない。手動削除は候補一覧を確認してから対話端末で実行する。

```sh
~/dotfiles/scripts/ghq-clean.py --dry-run
~/dotfiles/scripts/ghq-clean.py --apply
~/dotfiles/scripts/ghq-clean.py --apply --allow-unpushed
```

`--apply` は確認の前に各候補で `git fetch --prune origin` を実行し、remote で消えた branch の追跡参照を掃除してから local-only commit を数え直す。`fetch.prune` の設定には依存しない。fetch に失敗した clone は候補から外す。dry-run は fetch しないため、古い追跡参照が残る clone を候補に含むことがある。

`--apply` は実行直前に対象 remote metadata、local HEAD/ref OID、dirty/worktree 状態を再検証し、候補数の確認入力を要求する。bundle / backup は作らず、削除した local-only commit 数を結果に記録する。

gh extension の symlink が dangling になった時の復旧は 4.8。

## 反映前の来歴検証

`nix run .#switch` は適用の前に `scripts/provenance-verify.py` で `.github/provenance/attestation.json` を検証し、失敗したら何も適用せず終了する。

- attestation は DSSE で包んだ in-toto Statement v1 (SLSA provenance v1)。署名は `ssh-keygen -Y sign -n hikaevi-provenance` で PAE に対して行う。
- 署名者は `.github/provenance/allowed_signers` に `namespaces="hikaevi-provenance"` 付きで列挙する。switch は `origin/main` (参照がなければローカルの `main`) から読む。Git 署名鍵と sudo 鍵は載せない。
- subject `tree` の sha256 は `.github/provenance` を除いた `git ls-tree -r -z HEAD` の digest、`resolvedDependencies` は HEAD の commit にある検査入力ファイルの sha256 である。どちらかが一致しなければ失敗する。
- 追跡ファイルに未 commit の変更 (stage 済みを含む) があると失敗する。switch は検証した commit を `git+file://$root?rev=<HEAD>` で固定して build するので、作業木の内容は適用されない。
- ユーザー層だけの適用には §3.4 の端末別 `activationPackage` を使う。ここでは OS 層の build と来歴検証は走らない。

### owner による来歴の生成

CI には署名鍵を置かない。署名は macbook-air の Secretive (Secure Enclave) にある専用鍵で行う。mac-studio、ms-a2、WSL にこの秘密鍵は置かない。Git 署名鍵と sudo 鍵は使わない。

| 項目     | 内容                                                                                                                                                                                            |
| -------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 鍵       | Secretive の `dotfiles-provenance`。ECDSA P-256、Secure Enclave の外に出せない。Require Authentication を有効にし、署名ごとに Touch ID を求める                                                 |
| 権限     | `origin/main` の `.github/provenance/allowed_signers` に principal `owner`、namespace `hikaevi-provenance` だけで登録する。git の commit 署名や SSH ログインには使えない                        |
| 影響     | この鍵で署名した来歴があれば、その commit を `nix run .#switch` で適用できる。対象は macbook-air と mac-studio。署名は tree と build 入力に結び付く                                             |
| 残る危険 | Air が侵害されると、Touch ID を通した 1 回の署名で任意の commit を承認できる。Touch ID の画面に署名対象は出ない。switch 前に、署名する commit が `origin/main` と一致することを確かめる         |
| 撤回     | allowed_signers から該当行を消す PR を main に入れ、Secretive で鍵を削除する。両 Mac は `git fetch` 後の switch から旧来歴を拒否する。fetch していない host は古い `origin/main` を信頼し続ける |

来歴鍵の登録と交換 (本人):

1. Air の Secretive で `dotfiles-provenance` 用の鍵を作り、Require Authentication を有効にする。交換時は新旧を識別できる名前にする。「Copy Public Key」で新しい公開鍵を取り出し、Air の `~/.ssh/dotfiles-provenance.pub` に保存する。
2. `.github/provenance/allowed_signers` に `owner namespaces="hikaevi-provenance" ecdsa-sha2-nistp256 <Base64>` の形式で 1 行追加する。`<Base64>` はコピーした公開鍵の第 2 フィールドである。他の署名者の行は保持する。Air の GitHub App は読み取り専用なので、公開鍵だけを開発機に渡し、署名付き commit の PR を main に入れる。
3. 両 Mac で以下の手順 1 を実行し、Air で新鍵を使って来歴を生成する。Studio でも手順 3 で検証する。通常の交換では、成功後に旧鍵の行だけを外す PR を merge し、両 Mac で main を更新して、その main の来歴を作り直す。漏洩時は手順 2 の PR で旧鍵を外す。紛失時も旧鍵による署名は不要である。

Mac への適用 ([ms-a2 は pull-cd で配布](fleet.md#ms-a2-の-nixos-配布)):

1. Air と適用先の `~/dotfiles` で追跡ファイルの未 commit 変更を退避し、main で `git fetch origin main && git merge --ff-only origin/main` を実行する。各 Mac で `git rev-parse HEAD origin/main` の出力がすべて同じ commit であることを確かめる。
2. Air: `SSH_AUTH_SOCK=~/Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/socket.ssh python3 -I scripts/provenance-attest.py --key ~/.ssh/dotfiles-provenance.pub` を実行する。Touch ID で署名し、来歴は git 管理外の `.github/provenance/attestation.json` に書き出されて、その場で検証される。
3. Air 以外の Mac (Studio など) に適用するときだけ、適用先で次を実行する。転送した来歴は署名を検証してから置き換える。Air は手順 2 の生成物をそのまま使う。

   ```bash
   tmp=$(mktemp .github/provenance/incoming.XXXXXX) &&
     ssh macbook-air cat dotfiles/.github/provenance/attestation.json > "$tmp" &&
     python3 -I scripts/provenance-verify.py --attestation "$tmp" --signers-ref origin/main &&
     mv "$tmp" .github/provenance/attestation.json
   ```

4. 検証に成功したら適用先で `nix run .#switch` を実行する。

来歴は commit ごとに作り直す。対象の tree が変わると digest が一致せず、switch は止まる。
