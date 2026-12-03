{ lib, ... }:

{
  system = {
    stateVersion = 6;

    # nix-darwin の defaults 系オプションはこのユーザーを対象にする
    primaryUser = "hikae";

    # 自動再起動は常駐 agent を無警告で落とすため、本体 install だけは手動 window に残す (組織必須の check/download/critical は org-baseline.nix)
    activationScripts.postActivation.text = lib.mkAfter ''
      /usr/bin/defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
    '';
  };

  # 既存 account の uid/home と一致させ、activation の dscl が何も変更しないようにする
  users.users.hikae = {
    name = "hikae";
    uid = 501;
    home = "/Users/hikae";
  };
}
