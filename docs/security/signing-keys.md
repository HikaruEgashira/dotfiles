# Git と来歴の署名鍵の運用

[Git 署名鍵の交換](../operations.md#34-ssh-鍵の役割分担とローテーション) は端末別の `signingKeys` と GitHub の Signing Key を更新する。[来歴の署名鍵](../operations.md#反映前の来歴検証) は Air の Secretive と `.github/provenance/allowed_signers` を使う。Studio の [sudo 用公開鍵](../operations.md#311-リモート-sudo-を手元-mac-の-touch-id-で通す) は Studio 内だけに保存する。

## 共通方針

- 署名鍵は端末ごとに発行し、秘密鍵を端末間でコピーしない。
- 端末に紐づく保管 (macOS の Secure Enclave、Linux の TPM) が使える端末では、それを優先する (#431)。使えない端末では、operations.md の「署名鍵の再生成」の手順で、その端末の中に鍵を作る。
- リポジトリ、Nix store、チャット、Issue に秘密鍵や秘密の値を書かない。
- git commit 署名用の公開鍵だけを `modules/programs/git.nix` と GitHub (Signing Key 種別) に登録する。

## macOS 端末

| 用途                    | 現在の方式                                                                  | 参照先                                                              |
| ----------------------- | --------------------------------------------------------------------------- | ------------------------------------------------------------------- |
| git commit 署名         | Ed25519 鍵 `~/.ssh/id_ed25519_sign` と署名専用の `ssh-sign-agent`           | `modules/programs/ssh.nix`、`modules/programs/git.nix`              |
| dotfiles の来歴への署名 | MacBook Air の Secretive で管理する Secure Enclave 鍵 `dotfiles-provenance` | [operations.md](../operations.md) の来歴検証手順                    |
| ファイルの暗号化        | `age-plugin-se` の Secure Enclave 鍵                                        | [age-secure-enclave.md](../solutions/secrets/age-secure-enclave.md) |

git commit の署名鍵は [operations.md](../operations.md) の「署名鍵の再生成」に従って端末内に作る。nixpkgs の OpenSSH では Apple 版 ssh 専用の Secure Enclave middleware を使えない (§3.1.1)。

### 認証 UI を求める鍵の生成

認証 UI を求める Secure Enclave 鍵はログイン済みの GUI session で作成する。非対話 session では認証画面を表示できず、`errSecInteractionNotAllowed` で失敗する。来歴署名用の鍵は Secretive の Require Authentication を有効にし、署名ごとに Touch ID で承認する。`age-se.txt` が参照する鍵の access control は `none` である。

## Linux 端末 (TPM)

TPM を使える端末では TPM に紐づく方式を優先する。ms-a2 の runner のホスト証明書と Git 署名は別の用途である。現在の `modules/programs/ssh.nix` は ms-a2 と WSL の Git 署名用に `~/.ssh/id_ed25519_sign` を systemd の `ssh-sign-agent` に読み込む。TPM 鍵を自動で選ぶ設定はない。

### 選定理由

- 秘密鍵が TPM の外に出ない。ディスクの盗難、バックアップの流出、プロセスからのファイル読み取りで鍵を奪えない。
- 鍵を端末に束縛できるため、「秘密鍵を端末間でコピーしない」方針を技術的に強制できる。
- 既存の運用と揃う。`hosts/ms-a2/gh-runner.nix` はすでにホスト証明書の秘密鍵を TPM 鍵として扱っており、Linux host で TPM を前提にしても新しい依存を増やさない。
- ファイルの秘密鍵 (`~/.ssh/id_ed25519_sign` のような平文または passphrase 付きファイル) は、passphrase なしで置かれやすく、侵害された端末から丸ごと持ち出される。

### 例外

TPM を持たない端末 (仮想環境、WSL など) では、[operations.md](../operations.md) の「署名鍵の再生成」の手順で端末の中に鍵を作る。端末ごとの信頼区分は `docs/security/threat-model.md` にある。
