# Index 01 の録音を Versailles に送る

[Webhook v1](https://developer.repebble.com/index-01/webhooks/) の音声をローカルで処理する。Mac Studio 用の Home Manager 構成が `dev.egahika.versailles-index` を起動する。HTTPS の終端と VPN のアクセス制御はこのジョブの外で行う。転送先は `http://127.0.0.1:18401/index-01`。経路から prefix を取り除くプロキシ用に `POST /` も受ける。`Tailscale-Funnel-Request` を含むリクエストは拒否する。ヘッダーがないことだけでは VPN の利用を証明できないため、公開経路は設けない。

## VPN の経路

Mac Studio の [Home Manager](default.nix) が受信ジョブの登録後に [Tailscale Serve の設定](serve.py) を行う。初回の設定が成功したら、受信サービスの状態ディレクトリに `serve-configured` ディレクトリが残る。手動で経路を解除しても、次の Home Manager の適用で再作成されない。HTTPS の自己接続の検証が成功すると、その中に `verified` ができる。検証だけが失敗したときは、次回の適用で読み取り専用の検証だけを行う。

既存の HTTPS 443 で `/` が T3 Code の `http://127.0.0.1:3773` を指し、Funnel とフォアグラウンドの設定がなく、同時に使う経路が競合しない場合だけ `/index-01` を追加する。接続先は `http://127.0.0.1:18401`。事前にループバックで署名なしを 401、Funnel 経由を示すヘッダーを 403 で拒否することを検査する。既存の経路には触れず、同じ転送先なら再設定しない。[Tailscale 1.106.5 の条件付き更新](https://github.com/tailscale/tailscale/blob/v1.106.5/client/local/serve.go#L21-L56) を使い、設定が途中で変わっていたら書き込まない。配備後に Serve の差分と TLS 証明書、署名なしのテストへの応答を照合する。

次のコマンドは Mac Studio のターミナルで実行する。`verify` は VPN の URL で実際に 401 を確認し、接続先を表示する。録音や署名鍵は使わない。初回配備で失敗した場合は `tailscale serve status` で既存の設定を確認し、原因を解消してから `add`、`verify` の順に実行する。競合の通知が出たら既存の設定を確認する。経路の解除には `remove` を使う。対象の転送先が変わっていた場合は削除しない。

```bash
cd ~/dotfiles/hosts/mac-studio/index-01
python3 -IB serve.py verify
```

## 初回設定と疎通確認

[Mac Studio の Home Manager 構成](../README.md) が [受信ジョブ](default.nix) を登録する。[受信処理](receiver.py) は自動起動し、[ペアリング画面](pair.swift) は手元で起動する。oMLX で `whisper-turbo` が利用できる状態で、次の順に確認する。

スマートフォンからの経路だけを確認するには、Tailscale に接続して Webhook の URL をブラウザで開く。「Index 01 の受信先に接続しました」と表示されれば、スマートフォンからサーバーに届いている。ブラウザの GET は 405 を返す。鍵や録音は不要で、下書きも増えない。署名を含む確認には Pebble アプリのテストを使う。

1. 受信サービスが初回起動で `~/.local/state/versailles-index/` (0700) と `signing-secret` (0600、乱数 32 バイトの 16 進表記) を生成する。その後で Mac Studio の Versailles を起動または再起動すると `inbox.sock` ができる。VPN 内の HTTPS 経路を設定後、Mac のターミナルで `swift ~/dotfiles/hosts/mac-studio/index-01/pair.swift 'https://<node>.<tailnet>.ts.net/index-01'` の URL を実際の接続先に置き換えて実行する。URL と署名鍵の QR コードが 90 秒間表示される。画面共有に注意し、スマートフォンのカメラでそれぞれを読み取る。鍵を交換した場合はジョブを再起動して端末の設定を更新する。
2. スマートフォンを VPN に接続し、Pebble アプリの Index 01 Settings → Webhook で対象ジェスチャーを選ぶ。VPN 内の HTTPS URL を入力し、**Recording only**、**Send as JSON オフ**、**Sign requests オン**、**Include location オフ** に設定する。署名鍵を設定し、両方のジェスチャーを使う場合はそれぞれに保存する。
3. **Send test event** で 204 を確認する。署名済みのテスト本文には `test=true` と `Index webhook test event` が入る。テストでは認証と形式だけを確認し、推論、Versailles への送信、受領記録の作成は行わない。
4. 短い日本語の音声を録音する。**Recent runs** で 204 を確認し、Versailles のメニュー「Index 01 の下書きを開く（1件）…」で内容を確認する。下書きはメモリに最大 16 件あり、アプリの終了時に消える。指示の実行は入力欄で Return を押したときに始まる。**Both** も録音だけを処理する。**Transcription only** は 422 を返す。端末側の文字起こし、位置情報、ファイル名は転送しない。

## 受信条件と再送

`Content-Length` 付きの multipart を受け取る。署名は送信時刻、配信 ID、ジェスチャー、テスト区分、未加工の本文から再計算し、送信時刻の前後 300 秒を許容する。`client=ring` とミリ秒単位の 13 桁の `recordedAt` を検査する。録音から送信までの待ち時間は期限に含めない。

- 同時接続は 6、同時変換・推論は 2。本文は 8 MiB + 256 KiB、音声は 8 MiB、パート数は 16 まで。読み取りは 15 秒まで。
- ffmpeg の入力はシーク可能な匿名ファイルで、M4A の AAC のみをデコードする。16 kHz・モノラル・16 bit PCM の WAV を生成し、300 秒相当を超えるものと、全サンプルの絶対値が 16 以下のものを拒否する。変換は 15 秒まで。
- oMLX の `http://127.0.0.1:18372/v1/audio/transcriptions` に `model=whisper-turbo`、`language=ja`、`response_format=json` で送る。応答は 128 KiB、推論は 45 秒まで。空白だけの文字列は送らない。
- `inbox.sock` に UTF-8 の JSON で `id` (配信 ID の UTF-8 バイト列の SHA-256、小文字の 16 進表記) と `text` (最大 16,384 バイト) だけを 1 行で送る。区切りは LF、応答期限は 3 秒。`ok` または `duplicate` と LF を受けた後にだけ `accepted.sqlite3` にハッシュと受領秒を保存する。起動時と新しい受領時に 30 日を過ぎた記録を整理する。受領済みの再送には推論せずに 204 を返す。応答喪失時の再送でも同じ ID を使う。
- 401 は署名鍵と端末時計、403 は VPN 経路、413 はサイズと長さ、415 は送信形式、422 は録音の有無・無音・文字起こし結果・Versailles の `invalid` を確認する。処理中の同一 ID、混雑、接続不能、`busy` は 503。5xx では端末が再試行する。復旧後は **Recent runs** の **Retry** でも再送できる。

## 状態の確認

次のコマンドはジョブの状態とファイル属性だけを表示する。

```bash
launchctl print "gui/$(id -u)/dev.egahika.versailles-index" | grep 'state ='
state="$HOME/.local/state/versailles-index"
/usr/bin/stat -f '%Sp %Su %N' "$state" "$state/signing-secret" "$state/inbox.sock" "$state/accepted.sqlite3"
```

## 隔離試験

リポジトリのルートで Python 3 と ffmpeg を使う。隔離試験では一時ディレクトリ、合成音声、模擬の oMLX と Versailles を使う。通常の試験は接続済みのソケットで動く。`--live-sockets` は一時的なループバックポートと Unix ソケットの試験も実行する。CI の `tests/mac-studio-agents.sh` からはこのオプションを付けて呼び出す。

```bash
python3 -IB tests/mac-studio-index-01.py
python3 -IB tests/mac-studio-index-01.py --live-sockets
python3 -IB tests/mac-studio-index-01-serve.py
```
