# nix-darwin を採用し、Nix は upstream に戻す

## 決定

マシン層 (`/etc`, `defaults`, sudo/PAM, ALF, launchd, signed pkg) は nix-darwin が宣言管理する。Nix daemon と `/etc/nix/nix.conf` も nix-darwin の所有とし、Determinate Nix は使わない。ユーザー層は同じ flake の `homeConfigurations` から独立して評価し、Home Manager で適用する。MacBook Air は `hikae`、Mac Studio は `hikae@mac-studio` を使う。

## 構成

- マシン層の入口は `hosts/macbook-air/default.nix` と `hosts/mac-studio/default.nix`。各ホストの module を `mkDarwinHost` に渡し、`darwinConfigurations` に登録する。
- 適用は `nix run .#switch` (ユーザー層を activate し、OS 層に差分があるときだけ `sudo darwin-rebuild switch`)。TTY が無くても `sudo -n` が通れば OS 層まで進む。`sudo -n` が通らず `SUDO_ASKPASS` / `SWITCH_SUDO_STDIN=1` も無い実行では、OS 層を pending として報告するだけなので、どれかの認証を用意して再実行する。毎日 09:00 の `dotfiles-sync` は GitHub の main のコミットを固定し、ユーザー層を自動適用する。OS 層は build と `pending` の記録までを行う。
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
