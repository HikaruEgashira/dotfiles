# nix-darwin を採用し、Nix は upstream に戻す

## 決定

マシン層 (`/etc`, `defaults`, sudo/PAM, ALF, launchd, signed pkg) は nix-darwin が宣言管理する。Nix daemon と `/etc/nix/nix.conf` も nix-darwin の所有とし、Determinate Nix は使わない。ユーザー層は各端末の flake の `homeConfigurations` から独立して評価し、Home Manager で適用する。

## 構成

- この flake は [MacBook Air](../../../hosts/macbook-air/default.nix) の `darwinConfigurations.hikae` と `homeConfigurations.hikae` を公開する。共通の開発環境は検査用にだけ評価する。
- Mac Studio の flake は `HikaruEgashira/mac-studio` で管理する。Studio 側の `flake.lock` が共通の `home.nix` と `modules/darwin` の版を固定する。反映先と検査は `~/ghq/github.com/HikaruEgashira/mac-studio/README.md` を参照。
- Air の OS 設定を反映する `nix run .#switch` は、[署名された来歴の検証](../../operations.md#反映前の来歴検証) に失敗すると何も適用しない。検証後にユーザー層を activate し、OS 層に差分があるときだけ `sudo darwin-rebuild switch` を実行する。TTY が無い場合は `sudo -n` が通るか、`SUDO_ASKPASS` または `SWITCH_SUDO_STDIN=1` があれば進む。いずれも使えなければ、ユーザー層を適用して OS 層は pending として報告する。
- Air のユーザー層だけを反映するときは `~/dotfiles` の main から `nix run .#homeConfigurations.hikae.activationPackage` を使う。Air だけに登録する毎日 09:00 の `dotfiles-sync` は GitHub の main のコミットを固定し、OS 層の build と `pending` の判定を済ませてからユーザー層を適用する。`switch` と Home Manager の activation は冒頭で [ホスト名を検査する](../../../hosts/macbook-air/require-host.sh)。日次同期でも activation が同じ検査を行う。
- system extension を含む app は `modules/darwin/native-apps.nix` が上流 pkg の hash・installer 署名・app 署名を検証する。
- firewall は `networking.applicationFirewall` で設定し、activation 末尾で `socketfilterfw` の実効値を読み戻して失敗させる。

## 根拠

1. **sudo 層が宣言化される。** 従来は firewall 用の NOPASSWD、Touch ID の PAM、Wi-Fi の静的 DNS 掃除を activation script と手書き sudoers で持っていた。nix-darwin では全て設定ファイルに落ちる。
2. **`/etc` の所有権が一意になる。** home-manager だけでは `/etc` を触れず、手順書と実体が乖離していた。
3. **Determinate を外す理由。** nix-darwin は `nix.*` を管理するとき `/etc/nix/nix.conf` と `org.nixos.nix-daemon` を所有する。Determinate は `systems.determinate.*` で同じ領域を管理し、`nix.conf` を再生成する。二重管理を避けるため、daemon・`nix.conf`・launchd を nix-darwin に一本化した。

## 運用上の依存

- 暗号化された `/nix` は `org.nixos.darwin-store` が System Keychain の既存鍵で解除・マウントする。`fstab` だけでは解除できない。plist は起動前に読める実ファイルとして nix-darwin activation が配置する (`docs/operations.md` §4.7)。
- `nix.enable = true` のため `nix-darwin` は `/usr/local/bin/determinate-nixd` が存在すると activation を拒否する。Determinate 由来の痕跡は残さない。
- `sudo darwin-rebuild --rollback` は OS 層を戻す。ユーザー層には独立した Home Manager の世代がある。

## 代替

- Determinate Nix を維持する場合は `nix.enable = false` が必要で、`nix.settings` / nix-daemon 管理を失う。
