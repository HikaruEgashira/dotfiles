# 個人設定に依存しない組織共通の macOS ベースライン統制。どのメンバーの flake からも単独 import できる
{ lib, ... }:

let
  orgSoftwareUpdate = {
    AutomaticCheckEnabled = true;
    AutomaticDownload = true;
    CriticalUpdateInstall = true;
  };
in
{
  # CustomSystemPreferences は root の ~/Library/Preferences に書くため実効 plist を明示し、書き込み後に読み戻して検証する
  system.activationScripts.postActivation.text = lib.mkAfter ''
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        k: v:
        "/usr/bin/defaults write /Library/Preferences/com.apple.SoftwareUpdate ${k} -bool ${lib.boolToString v}"
      ) orgSoftwareUpdate
    )}
    for key in AutomaticCheckEnabled AutomaticDownload CriticalUpdateInstall; do
      val=$(/usr/bin/defaults read /Library/Preferences/com.apple.SoftwareUpdate "$key" 2>/dev/null || echo "")
      if [ "$val" != "1" ]; then
        echo "ERROR: org-baseline SoftwareUpdate verification failed: $key=$val" >&2
        exit 1
      fi
    done
    echo "org-baseline: software update posture verified" >&2
  '';
}
