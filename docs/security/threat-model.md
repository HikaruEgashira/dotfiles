# 脅威モデル: 端末と管理基盤

## 1. 信頼区分

| 端末                    | 役割                                              | 持つ認証情報                                                                                                                                                                                    | 信頼                                                                                                                  |
| ----------------------- | ------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| macbook-air             | シンクライアント。手元で操作する入口              | Secure Enclave の sudo 鍵 (Secretive、署名ごとに Touch ID)。tailnet の利用者 identity。AWS と Cloudflare の資格情報は持たず、mac-studio 経由でだけ届く (telemetry 送信用の Access token は例外) | 高。ここが落ちると他も落ちる                                                                                          |
| mac-studio              | 認証情報を持つ開発機。自律 AI `ledger` が常駐     | GitHub user token (ghtkn、8h。`ghtkn-hikae`)、AWS SSO、Cloudflare の wrangler OAuth と Access session、`~/.config/secrets/env.age` の secret、Claude / OpenAI の資格情報                        | 高                                                                                                                    |
| ms-a2                   | 開発機。自律 AI `hikaevi`・CI job・実験を走らせる | 開発用は読み取り専用の GitHub App `ghtkn-hikae-readonly`。Home Manager では AWS・Cloudflare を無効化。runner 用の認証情報は別に持つ (§3 F3、F11)                                                | 低                                                                                                                    |
| phone (`poco-f7-ultra`) | 持ち歩く端末                                      | tailnet の利用者 identity                                                                                                                                                                       | 低。紛失・乗っ取りを想定。iac-tailscale では exit node、Air の承認画面 (TCP 8443)、Studio の T3 Code (TCP 443) を許可 |

**不変条件:** 信頼の低い区分から高い区分へは、書き込みもコード実行もさせない。ms-a2 から mac-studio・macbook-air・AWS の制御面へ向かう経路は、読み取りも含めて最小にする。

## 2. 構成と信頼境界

```mermaid
flowchart LR
  subgraph high["信頼: 高"]
    air["macbook-air<br/>シンクライアント<br/>sudo 鍵 (Secure Enclave)"]
    studio["mac-studio<br/>認証情報を持つ開発機"]
  end
  subgraph low["信頼: 低"]
    msa2["ms-a2<br/>開発用 GitHub App は読み取り専用<br/>AI agent / CI job"]
  end
  gh[("GitHub<br/>dotfiles main")]
  dns["DNS resolver<br/>NextDNS"]

  air -- "ssh (操作)" --> studio
  air -- "ssh (操作)" --> msa2
  studio -- "push (認証済み)" --> gh
  air -- "DoH" --> dns
  studio -- "DoH" --> dns
  msa2 -. "禁止: 高区分への書き込み" .-x studio
```

## 3. 経路と対策

番号はコードのコメントから参照されるので振り直さない。

| #   | 経路                                                                                        | 対策                                                                                                                                        | 状態                                                                                                                                                                                             |
| --- | ------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| F1  | ms-a2 に転送した sudo 鍵の agent で、mac-studio の sudo を通せる                            | ms-a2 へ転送せず、ms-a2 の sudo はパスワード                                                                                                | 対応済み (flake check `ms-a2-no-sudo-agent`)                                                                                                                                                     |
| F2  | ms-a2 の gypxy hub が高区分の GitHub token を読み、取得コードを改ざんできる                 | 各端末が自分の loopback で hub を動かす                                                                                                     | 対応済み                                                                                                                                                                                         |
| F3  | ms-a2 の claude self-hosted runner が `/etc/claude-runner/env` に environment secret を持つ | secret は runner の登録と session の受け取りにしか使えない。runner 上の session から読めるものとして扱い、失効手順を持つ (operations §4.12) | 対応済み。env に他の変数があれば、起動時の検査が runner の起動を拒否する (`tests/ms-a2-claude-runner-env.sh`)                                                                                    |
| F4  | ms-a2 が利用者 identity で tailnet に入り、高区分の全 port に届く                           | ms-a2 を `tag:untrusted-dev` にし、ACL を `iac-tailscale` で管理                                                                            | 対応済み (2026-12-24 に ms-a2 の tag を確認。ACL の test は iac-tailscale の CI)                                                                                                                 |
| F5  | ghtkn と gypxy hub を通らない GitHub 経路 (gh の API、ms-a2 の runner と CI job)            | gypxy に HTTPS_PROXY 受け口 (gh-intel/gh-intel#1083)。ms-a2 の runner と CI job は直接通信を受容する (§4)                                   | 対応済み。残りは受容                                                                                                                                                                             |
| F6  | AI sandbox が AWS broker から特権 profile を受け取れる                                      | broker を read 系と特権に分け、sandbox には read 系の socket だけ許す                                                                       | 対応済み (`tests/aws-cred-broker.sh`, `tests/ai-sandbox-deny-lists.sh`)                                                                                                                          |
| F7  | sandbox が ghtkn socket から workflows・管理系を書ける token を得られる                     | App を 3 段に分け、管理系は iac-github の CI だけに置く (operations §3.4.1)                                                                 | 一部対応。管理系は届かない。workflows と actions の write は `ghtkn-hikae` にあり、sandbox から届く。分離していた ops App は所有者が 2026-12-25 に削除した。main は ruleset と CI で守る         |
| F8  | sandbox が hikaevi App の installation token と、SSM の App 秘密鍵を読める                  | sandbox の gh wrapper から発行を外し、token の cache を deny する。ReadOnlyAccess の SSM 例外を外す                                         | 対応済み (`tests/gh-wrapper.sh`、`tests/ai-sandbox-deny-lists.sh`、iac-aws#1069)                                                                                                                 |
| F9  | `dotfiles-sync` が sandbox から書ける checkout を sandbox 外で実行する                      | main の SHA を `github:` ref で build し、checkout の git を実行しない                                                                      | 対応済み (`tests/dotfiles-sync.sh`)                                                                                                                                                              |
| F10 | sandbox が sandbox 外で無人実行される設定・hook・script を書き換えられる                    | denyWrite に入れる。ledger の agent の実行物は store path か root 所有の場所に移す (#380)                                                   | 一部対応 (`tests/ai-sandbox-deny-lists.sh`)。ledger の agent は root 所有の `/opt/ledger` から動く。ledger の hook と gh の枠、parsentry の agent は、checkout を denyWrite で守ったまま実行する |
| F11 | ms-a2 の home-manager が書き込み可能な認証情報を置く                                        | ms-a2 は `ghtkn.readonly`、`aws.enable = false`、`cloudflare.enable = false`                                                                | 対応済み (flake check `ms-a2-no-write-credentials`)                                                                                                                                              |
| F12 | Tailscale の制御面が node を勝手に追加する                                                  | Tailnet Lock。署名鍵は mac-studio と macbook-air (operations §3.9)                                                                          | 対応済み                                                                                                                                                                                         |
| F13 | AI agent や侵害された開発機が vault から任意の資格情報を引き出す                            | vault はシンクライアントだけで開き、開発機にはスマホで承認した 1 件だけ返す (operations §3.10)                                              | 対応済み (flake check `browser-auth-tiers`, `tests/browser-auth.sh`)                                                                                                                             |

Cloudflare の資格情報は `docs/solutions/secrets/cloudflare-credentials.md`、ms-a2 の配布経路は `docs/ms-a2-deploy.md` に書く。ms-a2 の CI job が secret や OIDC を使うことは、job ごとに使い捨ての環境で受け取るため許容する。

## 4. 残るリスク

- ms-a2 の claude runner と CI job の GitHub 通信は gypxy hub と ghtkn を通らない (F5)。どちらも hub の監査ログに残らない
  - claude runner: 専用ユーザーで動き、hikae の hub に通すと runner の token を hikae のプロセスに渡すことになる。runner 用の hub を足しても token の権限は減らず、低区分に token を持つプロセスが 1 つ増える。権限は environment secret と session ごとの認証で絞る (F3)
  - CI job: job ごとの netns と使い捨ての環境で、job の終了とともに失効する `GITHUB_TOKEN` を使う。host の hub に届かせるには netns を開ける必要があり、隔離を弱める
- macbook-air が侵害されると、sudo 鍵の署名要求を Touch ID で通してしまう可能性がある。確認画面に要求元が出ない
- browser-auth で承認したパスワードは mac-studio のページに入るので、侵害された mac-studio は承認済みの 1 件を読める
- macbook-air の Access org session は telemetry のために残り、policy が許す他の app の token も発行できる

## 5. 権限ポリシー図

![主体・端末・AWS・Cloudflare ごとの権限](policy.png)

Graphviz の `dot` を PATH に置き、`bun --no-install docs/security/policy_diagram.ts` で再生成する。
