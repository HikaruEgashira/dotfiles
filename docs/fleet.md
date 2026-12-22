# Fleet による端末管理

Fleet server は他から分離した AWS アカウント `device-fleet` に置き、`https://fleet.tailc30b81.ts.net` で tailnet 内にだけ公開する (iac-aws `projects/device-fleet`)。ms-a2 には置かない。設計と理由は `docs/security/threat-model.md`。dotfiles 側の部品は配布の仕組みとして残してある: CI の `promote` job が CI 緑の main を、HikaruEgashira が GitHub environment `deploy` で approve した後にだけ `deploy` branch へ fast-forward し (`deploy` branch は iac-github の ruleset で deploy key 以外の更新を拒否する。deploy key の秘密鍵は AWS Secrets Manager `dotfiles/deploy-key` にあり、promote job が sub を `environment:deploy` に固定した OIDC role `dotfiles-deploy` で取得する)、`scripts/fleet-controller.py` が `deploy` を読んで `scripts/fleet/dotfiles-apply.sh` を Fleet 経由で各 Mac に root で流す。

## tailnet への参加

Fleet の task は tailscale sidecar で `tag:fleet` として tailnet に入る。鍵は Fleet 専用の Tailscale OAuth client (scope `auth_keys` write、tag `tag:fleet` のみ) で、Secrets Manager `device-fleet/tailscale-oauth` に置く。`iac-tailscale/oauth` は `policy_file` を持つので device-fleet に渡さない。作り直す時は管理画面 (Settings > OAuth clients) で発行し、device-fleet の `AdministratorAccess` (Identity Center) で `put-secret-value` してから `aws ecs update-service --cluster device-fleet --service fleet --force-new-deployment` で入れ替える。management account の `OrganizationAccountAccessRole` は SCP で secret を書けない。

## 端末の登録

server 構築後に使う。URL と secret 名は iac-aws `projects/device-fleet` の output が正。人が触るのはスマホだけで、それ以外は自動で進む。

1. Mac: launchd daemon `org.nixos.fleet-enroll` (`modules/darwin/fleet.nix`) が、`/opt/orbit` が無い間だけ 1 時間ごとに `/_bootstrap/enroll-secret` から secret を取り、fleetd を作って入れる。log は `/var/log/fleet-enroll.log`。secret は端末に残さない。登録後、Hosts に表示され policy `dotfiles: applied approved deploy` と 4 つの組織ベースライン policy (`org-baseline: disk encryption enabled` / `firewall enabled` / `screen lock enforced` / `automatic security updates enabled`) が評価されることを確認する。
2. Android Enterprise の紐付け (1 回だけ、本人の Google アカウントが要る): スマホのブラウザで `https://fleet.tailc30b81.ts.net/_bootstrap/android/signup` を開いて Google にログインし enterprise を作る。公開するのは Google からの通知を受ける Android 用 path だけで、管理 UI/API は tailnet 内に限る。
3. Android 端末: 既定では登録しない (`poco-f7-ultra` は既存の仕事用プロファイルがあり、Android は 1 台に 1 つしか作れない)。スマホは tailnet の ACL で守り、全端末へ届くのは posture `posture:desktop` (macOS / Linux) だけにしている。登録経路 `tag:fleet:443` は残してあるので、仕事用プロファイルの無い端末なら `https://fleet.tailc30b81.ts.net/_bootstrap/android/enroll` を端末で開き、仕事用プロファイルを作る。個人領域は管理対象外。Hosts に表示されることを確認する。
4. 登録解除: Mac は Fleet から host を削除して fleetd を uninstall する。Android は端末の 設定 > アカウント から仕事用プロファイルを削除する。

`/_bootstrap/*` は Tailscale が付ける identity が `HikaruEgashira@github` の untagged 端末の時だけ応答する。同じ端末上の AI agent の sandbox は区別できないため到達できる。返すのは enroll secret と登録用 URL だけで、admin 資格情報は返さない。

## 個人設定と組織統制の境界

`modules/darwin/org-baseline.nix` と `modules/darwin/security.nix` が組織共通の統制 (Firewall・更新設定の読み戻し検証) を担い、`modules/darwin/system.nix` と `home.nix` 側の個人設定から分離している。`scripts/fleet-controller.py` は未報告 host (72 時間超の `seen_time` 超過)・期限付き例外 (`exceptions.json`)・deploy 再試行状態 (`deploying` / `deployed` / `exhausted`) と統制再検証状態を分けて継続記録し、個人データや秘密を含まない集計だけをログに出す。Fleet のポリシー `dotfiles: applied approved deploy` は端末の `/var/db/dotfiles.plist` の `rev` を `deploy` branch の commit と照合する。`compliance-summary` の `applied_revision` はこのポリシーの合格を `match`、不合格を `mismatch` と数える。判定が未報告の端末や `seen_time` が欠損または 72 時間超の端末は `unverified` とする。`mismatch` の端末はログに `drift: host <id>` を出す。再検証は Fleet がポリシー報告時に更新する `policy_updated_at` だけを評価証跡に使い (`seen_time` へのフォールバックを禁止)、`seen_time` 超過は `stale`、非 `deploying` 時の失敗または `deploying` 中の是正後失敗観測は `reverification_failed` とし、pass 観測で `policy_updated_at` が欠損・期限切れ・未来・是正前の場合や `deploying` 中に是正後の失敗観測がまだ無い場合は `pending_reverification` に保ち、適用対象ポリシーすべてで有効な pass 観測がある場合のみ `reverified` とする。Fleet Free API にはポリシー個別の評価時刻がないため、全適用ポリシーが一括評価される host 単位の `policy_updated_at` を証跡として扱う。Nix 個人設定を共有しないメンバー端末でも、`scripts/org-baseline-check.sh` を単独実行して個人データ・秘密を含まない準拠 JSON を確認できる。

## audit log の送付先

Fleet の操作履歴 (activity) は Fleet server の DB にしか無く、これまで Fleet の外へは送っていなかった。server が侵害されると DB ごと書き換えられるため、`scripts/fleet-controller.py` が毎回の照合の最初に `GET /api/v1/fleet/activities` を id 昇順でページ送りして読み、前回より新しい activity を 1 件ずつ `fleet-activity <json>` の行として標準出力に出す。送った最後の id は `controller-state.json` の `activity_id` に残し、次回はその続きから出す。他の処理より先に出して state を書くので、後段の失敗で取りこぼさない。後から書き換えられても、既に送った行は残る。

送付は AWS (device-fleet) から外向きの一方向だけで、ms-a2 からの書き込み経路は作らない (`docs/security/threat-model.md`)。標準出力の置き場はこのリポジトリに無いため、iac-aws `projects/device-fleet` 側で次の設定が必要である。

- controller の標準出力を CloudWatch Logs に送り、Fleet の task role にはその log group への `CreateLogStream`・`PutLogEvents` だけを与え、削除や retention 変更はさせない。
- log group を S3 (Object Lock の compliance mode) か、device-fleet とは別の log 用アカウントへ subscription filter で複製し、device-fleet の資格情報では消せないようにする。

確認手順: Fleet の管理 UI で何か操作した後、次の照合の log に `fleet-activity` の行が出て、その `id` が `controller-state.json` の `activity_id` と一致することを見る。複製先にも同じ行が届いていることを確認する。

## ms-a2 の NixOS 配布

ms-a2 は `ms-a2-pull-cd.timer` で公開リポジトリの `main` を直接取得する。起動の約 1 分後と前回処理終了の約 2 分後に照合する。Git が取得したコミットを固定し、その lock file で NixOS 世代を構築する。通常の配布に端末への SSH 接続は不要である。

共有ジョブの稼働中は同じコミットについて最大 180 秒 (`MS_A2_PULL_CD_MAX_DEFER`) だけ適用を延期し、超えたらジョブと並行して適用する。ジョブは systemd-run の transient unit であり、世代切り替えでは停止しない。上限のない延期は、ジョブが途切れない ms-a2 を古い世代に留め続けた。main の更新で世代から消えるサービスは止める意図とみなし、稼働中でも延期せずに停止する。停止するサービス名は warning で journal に残す (`journalctl -u ms-a2-pull-cd.service -p warning`)。試験適用後、現行のストアパス、multi-user.target、ディスパッチャー、配布タイマーを検査し、成功した世代を起動プロファイルに登録する。取得・ビルド・dry-activate の失敗は次のタイマー実行で再試行する。試験適用、ヘルスチェック、起動プロファイルの設定、または起動構成の書き込みに失敗すると、対象コミットを `rejected` に記録して直前の世代を復元する。タイマーは同じコミットの再適用を抑止し、main が更新されると新しいコミットを処理する。

緊急時は `ms-a2-rollback` ブランチに新しいコミットを push する (例: `git push origin +HEAD:ms-a2-rollback --force` を空コミットで行う)。`ms-a2-rollback.timer` が約 15 秒ごとにブランチを照合し、前回と異なる先頭を見つけると配布タイマーを動かしたまま実行中の `ms-a2-pull-cd.service` を止め、現行リビジョンを `rejected` に記録してビルドなしで直前の世代へ切り替える。初回の照合は既存の先頭を記録するだけで切り替えない。タイマーは照合を続け、拒否したリビジョンの再適用を避ける。 2026-12-05 の演習では、要求の検出から約 15 秒以内に切り替えが始まり、1 秒で完了した。稼働中のジョブは停止しなかった。

適用リビジョンは `nixos-version --configuration-revision`、起動世代は `readlink /nix/var/nix/profiles/system`、延期や失敗の理由は `journalctl -u ms-a2-pull-cd.service` で確認する。
