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

1. UniFi に新規ネットワーク `studio` を作る。VLAN ID 40、`192.168.40.0/24`、ゲートウェイ `192.168.40.1`、DHCP は Studio の MAC への固定割当 `192.168.40.10` だけにする。mDNS 中継と IGMP Snooping の対象から外す。
2. Cloud Gateway Ultra の Port 4 の Native Network を `studio` にし、Tagged は Block All にする。Port 4 には Studio だけが繋がり、`studio` 内に他の端末はいない。
3. Zone-Based Firewall に zone `Studio` を作り、`studio` を所属させる。ポリシーは上から評価する。

   | 送信元                           | 宛先     | 条件                          | 動作             |
   | -------------------------------- | -------- | ----------------------------- | ---------------- |
   | Internal, VPN, External, Hotspot | Studio   | TCP 5900, 3283, 5988          | Block (ログ有効) |
   | Internal                         | Studio   | UDP 41641 (Tailscale 直結)    | Allow            |
   | Internal, VPN, External, Hotspot | Studio   | その他                        | Block (ログ有効) |
   | Studio                           | Gateway  | DNS, DHCP, UniFi OS (TCP 443) | Allow            |
   | Studio                           | External | 全て                          | Allow            |
   | Studio                           | Internal | Return Traffic のみ           | Allow            |

   TCP 3283 と 5988 はリモートマネージメント (ARD) の待受で、5900 と同じ画面操作の経路になる。

4. Studio の Wi-Fi を止める。`modules/darwin/wired-only.nix` が `networksetup` でサービスと電源を切り、読み戻しが一致しなければ switch を失敗させる。

## 接続への影響

| 対象                                            | 影響                                                                                                                                     |
| ----------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| Tailscale (SSH、出口ノード、ARTEX の serve)     | 継続する。直結は UDP 41641 の許可で VLAN 間ルーティングになる。拒否されると DERP 中継に落ち、ms-a2 の observer が `relay` として記録する |
| Air からの画面共有トンネル                      | SSH over Tailscale なので変化しない                                                                                                      |
| LAN 内の Bonjour、AirPlay、ネットワーク上の共有 | VLAN を越えないので使えなくなる。AWDL を使う AirDrop と Universal Control は影響を受けない想定で、検証で確かめる                         |
| UniFi のローカル API (`UNIFI_HOST`)             | ゲートウェイの `192.168.40.1` 経由で到達する。証明書の名前がアドレスに依存する場合は `UNIFI_HOST` を DNS 名にする                        |
| アドレスを参照する設定                          | dotfiles では `docs/operations.md` の記述と `tests/ms-a2-tailnet-observer.sh` の合成データだけ。どちらも動作には影響しない               |
| 適用中の切断                                    | Port 4 の変更で Studio の DHCP が再取得されるまで数秒切れる。T3 Code のセッションは Tailscale の再接続後に戻る                           |

## 検証

PF の専用ルールは読み込まない状態で行い、UniFi だけで遮断されることを確かめる。画面共有は停止したまま、待受がない状態の REFUSED と遮断の TIMEOUT を区別する。

1. Studio: `ipconfig getifaddr en0` が `192.168.40.10`、`networksetup -getairportpower en1` が Off、`route -n get default` の gateway が `192.168.40.1` である。
2. ms-a2 (Default): `nc -vz -w 3 192.168.40.10 5900`、`3283`、`22` がいずれも TIMEOUT し、UniFi の Firewall ログに Block が記録される。
3. Air (Default): `nc -vz -G 3 192.168.40.10 5900` が TIMEOUT し、ログに Block が記録される。
4. Air: `tailscale ping mac-studio` が `via 192.168.40.10:41641` の直結で返る。`ssh mac-studio true` が通る。
5. Studio の 5900 を一時起動する画面共有試験は operations.md の手順 2〜6 に従い、上記 2・3 を待受ありの状態で再確認する。PF の撤去後も TIMEOUT が続くことが独立した遮断の証拠になる。

## 復旧

Studio の手元のコンソールか、Tailscale (DERP 中継でも可) から行う。

1. Cloud Gateway Ultra の Port 4 の Native Network を Default に戻す。Studio は `192.168.1.92` を再取得する。
2. 追加した Zone ポリシーと zone `Studio`、ネットワーク `studio` を削除する。
3. Wi-Fi が必要なら `hosts/mac-studio/default.nix` から `wired-only.nix` の import を外して switch し、`networksetup -setnetworkserviceenabled Wi-Fi on` と `networksetup -setairportpower en1 on` を実行する。

Tailscale と有線の両方が失われた場合は、Port 4 の変更を先に戻す。Studio の操作は不要。
