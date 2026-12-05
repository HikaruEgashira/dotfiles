# 来歴の署名鍵の運用

端末ごとの署名鍵の作り方と運用方針を記録する。鍵を差し替える具体的な手順 (GitHub への登録、`git.nix` の更新、検証) は [operations.md](../operations.md) の「署名鍵の再生成」に従う。この文書は、端末の種類ごとに鍵をどう作るか、およびその理由を扱う。

## 共通方針

- 署名鍵は端末ごとに発行し、秘密鍵を端末間でコピーしない。
- 秘密鍵は OS の keychain (macOS の Keychain / Secure Enclave、Linux の TPM) 以外に置かない。ファイル、リポジトリ、Nix store、バックアップ、チャット、Issue に秘密鍵や秘密の値を書かない。
- 公開鍵だけを `modules/programs/git.nix` と GitHub (Signing Key 種別) に登録する。

## macOS 端末 (Secure Enclave)

macOS の鍵は Secure Enclave に作る。対象は次の 2 種類である。

| 用途             | 方式                           |
| ---------------- | ------------------------------ |
| git commit 署名  | `ecdsa-sk` 鍵 + `ssh-keychain` |
| ファイルの暗号化 | `age-plugin-se`                |

### 鍵生成は対話 session で行う

鍵生成は、端末の前にいる人が操作する対話 session (ログイン済みの GUI session 上の Terminal など) で行う。Secure Enclave の鍵は作成時に Touch ID またはパスワードの認証 UI を要求するためである。

非対話 session (ssh 経由、launchd ジョブ、CI、エージェントの sandbox) で鍵生成を実行すると、認証 UI を出せず `errSecInteractionNotAllowed` で失敗する。この失敗は権限や設定の誤りではなく仕様である。リトライや回避を試みず、対話 session で改めて実行する。

手順は次のとおりである。

1. 端末の GUI session にログインし、Terminal を開く。ssh 越しに実行しない。
2. `ssh-keychain` で `ecdsa-sk` 鍵を、`age-plugin-se` で age 鍵をそれぞれ生成する。認証 UI が出たら Touch ID またはパスワードで承認する。
3. 公開鍵だけを控える。秘密鍵は Secure Enclave から取り出せないため、バックアップしない。
4. 公開鍵を GitHub に Signing Key 種別で登録し、`modules/programs/git.nix` に足す。

生成した鍵の利用 (署名・復号) は、鍵ごとに認証を求める設定にしてよい。署名のたびに認証を求める運用は [operations.md](../operations.md) の Secretive の項と同じ考え方である。

## Linux 端末 (TPM)

Linux 端末の鍵は、TPM に紐づく方式を既定とする。

### 選定理由

- 秘密鍵が TPM の外に出ない。ディスクの盗難、バックアップの流出、プロセスからのファイル読み取りで鍵を奪えない。
- 鍵を端末に束縛できるため、「秘密鍵を端末間でコピーしない」方針を技術的に強制できる。
- 既存の運用と揃う。`hosts/ms-a2/gh-runner.nix` はすでにホスト証明書の秘密鍵を TPM 鍵として扱っており、Linux host で TPM を前提にしても新しい依存を増やさない。
- ファイルの秘密鍵 (`~/.ssh/id_ed25519_sign` のような平文または passphrase 付きファイル) は、passphrase なしで置かれやすく、侵害された端末から丸ごと持ち出される。

### 例外

TPM を持たない端末 (仮想環境、WSL など) はこの既定に従えない。その場合も秘密鍵を OS の keychain 以外に置かない方針は変えない。例外を採るときは、端末名と理由を [operations.md](../operations.md) の該当節に記録し、`docs/security/threat-model.md` の信頼区分で許容できるか確認する。
