# Agent Primer — `~/dotfiles`

Nix flake + nix-darwin + home-manager で aarch64-darwin の環境を宣言管理する。nix-darwin がマシン層、home-manager がユーザー層。

## どこに書くか

| やりたいこと                                      | 置き場所                                                                                                                                                                                                                                                                                                                                   |
| ------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `pkgs.<name>` だけで足りる package                | `lib/package-registry.nix` に `mkEntry { pkg; purpose; reason; }`                                                                                                                                                                                                                                                                          |
| 設定が要る program                                | `modules/programs/<name>.nix` を作り `home.nix` に import                                                                                                                                                                                                                                                                                  |
| システム層 (nix.conf, firewall, sudo, signed pkg) | `modules/darwin/*.nix`                                                                                                                                                                                                                                                                                                                     |
| upstream binary の CLI                            | `modules/programs/aqua/` の local registry + checksum                                                                                                                                                                                                                                                                                      |
| nixpkgs cache に無い GUI                          | 上流署名済み installer。root installer は `modules/darwin/native-apps/`                                                                                                                                                                                                                                                                    |
| AI agent 共有 system prompt                       | `modules/programs/harness/AGENTS.md` が single source。Claude Code へは OS 層の managed `CLAUDE.md` (全 config dir) と、OS 層が無い端末向けの `~/.claude/CLAUDE.md` (通常ファイル) で配る。live の `settings.json` / `opencode.json` は repo 管理しない。Claude Code に強制する設定は `modules/darwin/claude-code.nix` の managed settings |
| repo が使う secret                                | 正史は `~/.config/secrets/env.age`。repo の `.envrc` に `use secrets <KEY>` を書いて direnv で局所ロードする (`docs/operations.md` §2.6)                                                                                                                                                                                                   |
| tool の telemetry 分類と遮断対象の送信先の記録    | `lib/telemetry-ledger.json` (`docs/operations.md` §4.10)                                                                                                                                                                                                                                                                                   |
| 端末の信頼区分と脅威モデル                        | `docs/security/threat-model.md`。ms-a2 (開発用の GitHub App は読み取り専用、runner の認証は別) から高区分への書き込み経路を作らない                                                                                                                                                                                                        |
| 端末管理 (Fleet、dotfiles の配布、MDM profile)    | `scripts/fleet-controller.py` (`docs/fleet.md`、server は AWS)                                                                                                                                                                                                                                                                             |
| 運用手順                                          | `docs/operations.md` / `docs/launchd.md` / `docs/fleet.md`                                                                                                                                                                                                                                                                                 |
| 設計                                              | `docs/solutions/`, `docs/security/`                                                                                                                                                                                                                                                                                                        |

## コマンド

| コマンド                                                                    | 効果                                                                                                                                                                                                                       |
| --------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `nix run .#switch`                                                          | システム更新の適用。sudo で darwin-rebuild を実行する。TTY が無くても `sudo -n` が通ればそのまま進む。通らないときは `SUDO_ASKPASS` か `SWITCH_SUDO_STDIN=1` (stdin からパスワード) を使う。ソフトウェア変更では使わない。 |
| `nix run .#homeConfigurations.hikae.activationPackage`                      | ソフトウェア層 (home-manager) の適用 (macbook-air)。sudo も OS 層の build も走らない。Mac Studio では activation が拒否する。                                                                                              |
| `nix fmt` / `nix run .#lint`                                                | 整形 / deadnix + statix + shellcheck                                                                                                                                                                                       |
| `nix flake check`                                                           | formatter + eval + guards                                                                                                                                                                                                  |
| `nix run .#update`                                                          | 全 inputs を bump + substitutable gate                                                                                                                                                                                     |
| `nix run .#audit` / `.#xdg-audit` / `.#launchd-audit` / `.#telemetry-audit` | ledger 集計 / XDG drift / launchd drift / 未分類 telemetry                                                                                                                                                                 |

タスク完了 = commit + push + 必要な適用 + 反映先の確認。

- 適用の要否は変更内容と実機の状態で判断する。変更ファイルの場所だけで OS 適用を決めない。
- OS 設定・サービスなどに未反映の変更がある場合だけ darwin-rebuild を実行する。OS 適用を伴う switch は sandbox 外で実行する。
- ユーザー層だけの反映には Home Manager の activationPackage を使い、OS 全体を適用しない。Mac Studio は `homeConfigurations."hikae@mac-studio".activationPackage` を使う。
- root installer の追加・変更は darwin-rebuild、Aqua だけなら Home Manager を適用する。
- docs / この AGENTS.md / CI / tests だけの変更では switch しない。`modules/programs/harness/AGENTS.md` は各端末に配布されるので適用する。
- 適用は `~/dotfiles` の main から行う。委任された agent が適用してもよい。同時に走った activation は互いの generation を上書きし、main にない変更を適用すると host に残る (#217)。

## 規約

- declarative 優先。シェルから `git config --global` 等で永続変更しない。
- `home.packages` を直接書かず ledger 経由にする。purpose は `build/edit/ops/comm/observe/play/util`。
- ローカル source build は、理由を書いて `scripts/substitutable-gate-allow.txt` に載せた例外だけにする。それ以外は、`cache.nixos.org` から output が取れる pkg だけを Nix registry に入れ、無い CLI は checksum 必須の Aqua、GUI は hash と Team ID を検証する上流署名済み installer へ逃がす。`overrideAttrs` でハッシュを変質させるパッチも禁止。
- git transport は HTTPS only。認証は `ghtkn git-credential` (8h の user access token。GitHub App は通常 `ghtkn-hikae`、Air と ms-a2 は `ghtkn-hikae-readonly`)。`gh` も ghtkn 経由の wrapper。再認証は `ghauth` を端末で実行する。
- secret は `~/.config/secrets/env.age` に置き、`.envrc` の `use secrets <KEY>` で必要な repo にだけ渡す。シェル起動時の全キー export、commit、`home.file` へのハードコードはしない。
- `flake.lock` は週次の `flake-update` workflow、`nix run .#update`、`nix flake update <input>` のどれかで更新し、PR で main に入れる。手元で更新したら `nix run .#substitutable-gate` を通す (`docs/operations.md` §1.3)。
- CI を緑にしてから merge。

## コメント

既定は書かない。書くなら WHY のみ、1 行、周辺コードと同じ言語。セクション見出し・バナー・「旧 X」「PR #N」等の時系列メタは書かない。

## macOS のプライバシー保護

事実 (2026-12-20、#503 の tccd 記録): SSH (Tailscale SSH を含む) 越しに他 app の container (`~/Library/Containers/<他 app>`) や TCC で保護された場所を読むと、相手端末の画面に要求元が分かりにくい許可ダイアログが出て、許可が誤った binary に記録されることがある。誤許可は `tccutil reset SystemPolicyAppData` で撤回した。
