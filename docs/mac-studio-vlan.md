# Mac Studio の専用 VLAN 隔離

画面共有の手順 ([operations.md](operations.md) の「Mac Studio の画面共有」) が前提とする、PF から独立した LAN 側の TCP 5900 遮断を構成する。適用は承認後に限る。

## 現行構成 (2026-12-20 確認)

| 経路    | インターフェース               | アドレス        | 上流                       | ネットワーク                        |
| ------- | ------------------------------ | --------------- | -------------------------- | ----------------------------------- |
| 有線    | `en0` (サービス順 1、既定経路) | 192.168.1.92    | Cloud Gateway Ultra Port 4 | Default (VLAN 1)                    |
| Wi-Fi   | `en1` (電源オン)               | 192.168.1.27    | Port 1 の ArcherAX10       | Default (VLAN 1)                    |
| tailnet | `utun`                         | 100.124.133.105 | Tailscale                  | 5900 は grant 外 (iac-tailscale#13) |

Air と ms-a2 は Default 上にいるため、同一 VLAN 内の通信をゲートウェイで遮断できない。ArcherAX10 は UniFi 管理外で VLAN を付与できないので、Wi-Fi は隔離の対象にできない。

## 構成案

進捗 (2026-12-19 の所有者の報告): VLAN 40 と zone `Studio`、各 zone から Studio への New / Invalid の Block、Internal → `192.168.40.10` UDP 41641 の Allow、Studio → Internal の Allow は設定済み。Port 4 は未移動で、残りは 2 の Port 4 の変更と「検証」。

1. UniFi に新規ネットワーク `studio` を作る。VLAN ID 40、`192.168.40.0/24`、ゲートウェイ `192.168.40.1`、DHCP は Studio の MAC への固定割当 `192.168.40.10` だけにする。mDNS 中継と IGMP Snooping の対象から外す。
2. Cloud Gateway Ultra の Port 4 の Native Network を `studio` にし、Tagged は Block All にする。Port 4 には Studio だけが繋がり、`studio` 内に他の端末はいない。
3. Zone-Based Firewall に zone `Studio` を作り、`studio` を所属させる。`studio` の Isolate Network は有効にしない。有効にすると自動の戻り通信許可が無視される。

   ### 評価順と接続状態

   UniFi Network 11.1.61 では、zone の組ごとに上から評価する。手動で作ったポリシーは、組み込みの Allow Return Traffic (Established と Related に一致) より常に上に並ぶ。接続状態を All (New、Invalid、Established、Related) にした Block は、逆方向の通信の戻りパケットにも一致する。

   - External → Studio の All Block は、Studio から外部への通信 (Web、DNS over HTTPS、Tailscale の制御・DERP・STUN、出口ノード) の戻りを落とす。Studio はインターネットに出られなくなり、tailnet からも外れる。
   - Internal → Studio の All Block は、Studio から LAN への通信の戻りを落とす。Studio から Air への Tailscale 直結もここに入る。
   - VPN → Studio の All Block は、UniFi の VPN 利用端末と Studio 間の戻りを落とす。Tailscale の通信は UniFi の VPN zone を通らないので影響しない。

   Studio 宛の Block は、接続状態を New と Invalid に限る。戻り通信は、組み込みの Allow Return Traffic に任せる。

   ### ポリシー

   各 zone の組の中で、表の順に並べる。

   | 順  | 送信元 → 宛先                  | 条件                            | 接続状態     | 動作                              |
   | --- | ------------------------------ | ------------------------------- | ------------ | --------------------------------- |
   | 1   | Internal → Studio              | UDP、宛先 `192.168.40.10:41641` | New          | Allow                             |
   | 2   | Internal → Studio              | 全て                            | New, Invalid | Block (ログ有効)                  |
   | 3   | VPN → Studio                   | 全て                            | New, Invalid | Block (ログ有効)                  |
   | 4   | External → Studio              | 全て                            | New, Invalid | Block (ログ有効)                  |
   | 5   | Hotspot など他の zone → Studio | 全て                            | New, Invalid | Block (ログ有効)                  |
   | 6   | Studio → External、Gateway     | 全て                            | All          | Allow (Auto Allow Return Traffic) |
   | 7   | Studio → Internal              | 全て                            | All          | Allow (Auto Allow Return Traffic) |

   TCP 5900、3283、5988 (画面共有とリモートマネージメント) は 2〜5 で拒否される。Internal → Studio で許可するのは 1 の UDP だけなので、画面操作の経路はない。Studio → Internal の許可 (7) は、Studio から Air への Tailscale 直結の送信に要る。Air から Studio へ新規に張る直結は 1 で通る。

   External → Studio に許可は作らない。Tailscale の WAN 越しの直結は、Studio が先に送る UDP で conntrack の項目ができ、相手からの受信は Established に一致する。ゲートウェイは UPnP や NAT-PMP によるポート開放をしない前提とし、開いている場合は Studio 宛の割当がないことを確認する。

   Tailscale のポートは `dotfiles.tailscalePort = 41641` で固定する。固定前は state に保存された乱数ポート (2026-12-20 時点で 64410) で、1 の許可が当たらない。

4. Studio の Wi-Fi を止める。[hosts/mac-studio/wired-only.nix](../hosts/mac-studio/wired-only.nix) が `networksetup` でサービスと電源を切り、読み戻しが一致しなければ switch を失敗させる。

## 接続への影響

| 対象                                            | 影響                                                                                                                                                                                               |
| ----------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Tailscale (SSH、出口ノード、ARTEX の serve)     | 継続する。直結は UDP 41641 の許可で VLAN 間ルーティングになる。拒否されると DERP 中継に落ち、ms-a2 の observer が `relay` として記録する。ポート固定の switch で tailscaled が再起動し、数秒切れる |
| Air からの画面共有トンネル                      | SSH over Tailscale なので変化しない                                                                                                                                                                |
| LAN 内の Bonjour、AirPlay、ネットワーク上の共有 | VLAN を越えないので使えなくなる。AWDL を使う AirDrop と Universal Control は影響を受けない想定で、検証で確かめる                                                                                   |
| UniFi のローカル API (`UNIFI_HOST`)             | ゲートウェイの `192.168.40.1` 経由で到達する。証明書の名前がアドレスに依存する場合は `UNIFI_HOST` を DNS 名にする                                                                                  |
| アドレスを参照する設定                          | dotfiles では `docs/operations.md` の記述と `tests/ms-a2-tailnet-observer.sh` の合成データだけ。どちらも動作には影響しない                                                                         |
| 適用中の切断                                    | Port 4 の変更で Studio の DHCP が再取得されるまで数秒切れる。T3 Code のセッションは Tailscale の再接続後に戻る                                                                                     |

## 検証

PF の専用ルールは読み込まない状態で行い、UniFi だけで遮断されることを確かめる。画面共有は停止したまま、待受がない状態の REFUSED と遮断の TIMEOUT を区別する。

0. 移動前の Studio で switch し、`tailscale --socket=/var/run/tailscaled.socket status --json` の `Self.Addrs` が `:41641` になっていることを確かめる。UniFi で、Studio 宛の Block の接続状態が New と Invalid で、Internal → Studio の Allow がその上にあることを確かめる。
1. Studio: `ipconfig getifaddr en0` が `192.168.40.10`、`networksetup -getairportpower en1` が Off、`route -n get default` の gateway が `192.168.40.1` である。
2. ms-a2 (Default): `nc -vz -w 3 192.168.40.10 5900`、`3283`、`22` がいずれも TIMEOUT し、UniFi の Firewall ログに Block が記録される。
3. Air (Default): `nc -vz -G 3 192.168.40.10 5900` が TIMEOUT し、ログに Block が記録される。
4. Air: `tailscale ping mac-studio` が `via 192.168.40.10:41641` の直結で返る。`ssh mac-studio true` が通る。Studio から `tailscale ping macbook-air` も直結で返る。
5. Studio: `curl -sSI https://www.apple.com` が応答し、`tailscale status` で出口ノードの広告が続いている。戻り通信が落ちていない証拠になる。UniFi の Firewall ログに、External → Studio の Block で Studio 発の通信の戻りが記録されていないことを確かめる。
6. ms-a2: observer の記録が `ok` で、`relay` に変わっていない。
7. Studio の 5900 を一時起動する画面共有試験は operations.md の手順 2〜6 に従い、上記 2・3 を待受ありの状態で再確認する。PF の撤去後も TIMEOUT が続くことが独立した遮断の証拠になる。

## 復旧

Studio の手元のコンソールか、Tailscale (DERP 中継でも可) から行う。

1. Cloud Gateway Ultra の Port 4 の Native Network を Default に戻す。Studio は `192.168.1.92` を再取得する。
2. 追加した Zone ポリシーと zone `Studio`、ネットワーク `studio` を削除する。
3. Wi-Fi が必要なら `hosts/mac-studio/default.nix` から `wired-only.nix` の import を外して switch し、`networksetup -setnetworkserviceenabled Wi-Fi on` と `networksetup -setairportpower en1 on` を実行する。

Tailscale と有線の両方が失われた場合は、Port 4 の変更を先に戻す。Studio の操作は不要。

移動後に Studio がインターネットに出られない場合は、まず Studio 宛の Block の接続状態を確かめる。All になっていれば、New と Invalid に直す。直らなければ、Port 4 を Default に戻す。Tailscale が DERP 中継に落ちた場合は、Internal → Studio の Allow の順と宛先ポートを確かめる。ポート固定は `dotfiles.tailscalePort` を外して switch すれば戻る。
