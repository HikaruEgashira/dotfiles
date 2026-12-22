# AWS credential は unix socket broker 経由で sandbox に渡す

## 決定

Claude / Codex の sandbox からは `~/.aws/config` を参照できる。`~/.aws/sso`、`~/.aws/cli`、`~/.aws/credentials`、`~/.aws/login` への読み書きは拒否する。`modules/programs/aws.nix` の `agents` が broker ごとの接続先と許可する source profile を定義する。

| 用途 | client                  | socket                               | 許可する source profile                                                                                               |
| ---- | ----------------------- | ------------------------------------ | --------------------------------------------------------------------------------------------------------------------- |
| 参照 | `aws-cred-client`       | `~/.cache/aws-cred/agent.sock`       | `sso-readonly`、`sisaku-security-readonly-sso`、`gh-intel-management-readonly-sso`                                    |
| 管理 | `aws-cred-admin-client` | `~/.cache/aws-cred-admin/agent.sock` | `sso-admin`、`gh-intel-management-admin-sso`、`iac-aws-apply-chain`、`artex-microvm-chain`、`seccamp-lab-apply-chain` |

`credential_process` が用途に対応する client を呼び出す。各 broker は許可した profile だけを host 側で `aws configure export-credentials --format process` に渡し、短寿命の credential を返す。role chain の解決は管理用 broker が担う。

## 根拠

1. **SSO token が平文で sandbox に見えていた。** `~/.aws/cli/cache/session.db` は AWS CLI v2 の SSO access / refresh token を平文で持つ SQLite で、sandbox の任意コードが読むと SSO portal から任意の割当 role の credential を再発行できる。ghtkn の暗号化 token store と同じクラスの経路で、AWS 側は暗号化すらされていない。
2. **`~/.aws` 全体を deny すると sandbox で AWS が使えない。** profile 解決に config が要り、deny すると AWS 利用を sandbox 外へ出すしかなくなる。設定は読める / 秘密 cache だけ deny / credential は socket、の三段構えにすると sandbox 内実行を維持できる。
3. **SSO と `credential_process` は同じ profile に置けない。** 同居させると SSO が優先され `credential_process` が無視される (`Error loading SSO Token`)。host 専用の source profile と sandbox 用 profile を分ける必要がある。
4. **broker は credential を保持しない。** 要求ごとに host の CLI を叩き、CLI 側の SSO cache と assume-role cache が TTL を管理する。passphrase unlock や lock 機構を持たず、SSO session の expiry がそのまま gate になる。
5. **sandbox の CLI は assume-role できない。** botocore は assume-role の結果を `~/.aws/cli/cache/<hash>.json` に書き、書けないと `Operation not permitted` で失敗する (2026-11-03 に claude sandbox で確認)。`~/.aws/cli` を deny する以上、chain は host 側で解決するしかない。
6. **依存を増やさない。** `pkgs.python3` は ledger 済みで、socket server と client を 1 ファイルに同居させられる。`socat` + shell は package 追加と error 伝播の弱さ、`aws-sso-cli` / `aws-vault` / `granted` は socket 以外の取得経路 (HTTP localhost / keychain / encrypted cache) が残るため採用しない。

## 信頼境界

- sandbox の socket 許可リストに含まれる AWS の接続先は参照用だけ。管理用 socket の親ディレクトリはアクセス制限の対象で、管理用 profile を指定しても sandbox 内からは取得できない。
- sandbox 外では同一 uid のプロセスが両方の socket に接続できる。各 broker が受け付ける profile はそれぞれの許可リストに限られる。
- broker が実行する profile の `source_profile` は host 専用 (`sso-admin` / `seccamp-lab-org`) のみで、broker client を source にして socket を再帰させない。`tests/aws-cred-broker.sh` がこれと `export-credentials` wrapper の再登場を弾く。

## 運用

- login: `aws sso login --sso-session hikae` を sandbox 外で実行する。`docs/operations.md` §4.9。
- 切り戻し: deny (`modules/programs/harness/ai-sandbox.nix` の `.aws/*` 4 path と codex の `codexReadOnly` (`~/.aws` を read)。claude は `~/.aws` 全体を `persistence` で denyWrite し、sandbox から `~/.aws/config` を改ざんして broker に `credential_process` を実行させる経路を塞ぐ) を戻せば、broker を残したまま従来動作に戻る。
- 固定: `tests/ai-sandbox-deny-lists.sh` が deny path と socket allowlist、`tests/aws-cred-broker.sh` が allowlist の拒否と失敗伝播、`nix run .#launchd-audit` が agent label を検査する。
