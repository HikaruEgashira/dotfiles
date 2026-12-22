# 来歴の署名鍵の運用

端末ごとの署名鍵の作り方と運用方針を記録する。鍵を差し替える具体的な手順 (GitHub への登録、`git.nix` の更新、検証) は [operations.md](../operations.md) の「署名鍵の再生成」に従う。この文書は、端末の種類ごとに鍵をどう作るか、およびその理由を扱う。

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

Linux 端末の鍵は、TPM に紐づく方式を既定とする。

### 選定理由

- 秘密鍵が TPM の外に出ない。ディスクの盗難、バックアップの流出、プロセスからのファイル読み取りで鍵を奪えない。
- 鍵を端末に束縛できるため、「秘密鍵を端末間でコピーしない」方針を技術的に強制できる。
- 既存の運用と揃う。`hosts/ms-a2/gh-runner.nix` はすでにホスト証明書の秘密鍵を TPM 鍵として扱っており、Linux host で TPM を前提にしても新しい依存を増やさない。
- ファイルの秘密鍵 (`~/.ssh/id_ed25519_sign` のような平文または passphrase 付きファイル) は、passphrase なしで置かれやすく、侵害された端末から丸ごと持ち出される。

### 例外

TPM を持たない端末 (仮想環境、WSL など) では、[operations.md](../operations.md) の「署名鍵の再生成」の手順で端末の中に鍵を作る。端末ごとの信頼区分は `docs/security/threat-model.md` にある。
