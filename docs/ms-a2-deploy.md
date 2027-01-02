# ms-a2 の NixOS 配布

> ms-a2 の構成は gh-intel/ms-a2 へ移す途中である。配布はまず gh-intel/ms-a2 の `main` を読み、読めない間だけこの repo の `main` に従う。読めるようになると、次の照合でホストはそちらの世代に移り、この repo の変更は届かなくなる。手順と戻し方は gh-intel/ms-a2 の `docs/cutover.md` にある。

ms-a2 は `ms-a2-pull-cd.timer` で公開リポジトリの `main` を直接取得する。起動の約 1 分後と前回処理終了の約 2 分後に照合する。Git が取得したコミットを固定し、その lock file で NixOS 世代を構築する。通常の配布に端末への SSH 接続は不要である。

共有ジョブの稼働中は同じコミットについて最大 180 秒 (`MS_A2_PULL_CD_MAX_DEFER`) だけ適用を延期し、超えたらジョブと並行して適用する。ジョブは systemd-run の transient unit であり、世代切り替えでは停止しない。上限のない延期は、ジョブが途切れない ms-a2 を古い世代に留め続けた。main の更新で世代から消えるサービスは止める意図とみなし、稼働中でも延期せずに停止する。停止するサービス名は warning で journal に残す (`journalctl -u ms-a2-pull-cd.service -p warning`)。試験適用後、現行のストアパス、multi-user.target、ディスパッチャー、配布タイマーを検査し、成功した世代を起動プロファイルに登録する。取得・ビルド・dry-activate の失敗は次のタイマー実行で再試行する。試験適用、ヘルスチェック、起動プロファイルの設定、または起動構成の書き込みに失敗すると、対象コミットを `rejected` と `rejected-all` に記録して直前の世代を復元する。`rejected-all` はこれまで拒否したコミットをすべて残す。復元した後の世代でも配布元を読めないときだけは障害とみなし、同じコミットを 3 回まで試す。タイマーは同じコミットの再適用を抑止し、main が更新されると新しいコミットを処理する。

緊急時は `ms-a2-rollback` ブランチに新しいコミットを push する (例: `git push origin +HEAD:ms-a2-rollback --force` を空コミットで行う)。`ms-a2-rollback.timer` が約 15 秒ごとにブランチを照合し、前回と異なる先頭を見つけると配布タイマーを動かしたまま実行中の `ms-a2-pull-cd.service` を止め、現行リビジョンを `rejected` に記録してビルドなしで直前の世代へ切り替える。拒否したコミットの世代は飛ばすので、続けて戻しても壊れた世代には戻らない。初回の照合は既存の先頭を記録するだけで切り替えない。タイマーは照合を続け、拒否したリビジョンの再適用を避ける。 2026-12-05 の演習では、要求の検出から約 15 秒以内に切り替えが始まり、1 秒で完了した。稼働中のジョブは停止しなかった。

適用リビジョンは `nixos-version --configuration-revision`、起動世代は `readlink /nix/var/nix/profiles/system`、延期や失敗の理由は `journalctl -u ms-a2-pull-cd.service` で確認する。
