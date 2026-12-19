{ lib, ... }:

{
  # Wi-Fi は UniFi 管理外の ArcherAX10 から Default (VLAN 1) に入るため、専用 VLAN の隔離を迂回する。
  # 有線 (en0) だけを LAN の経路にし、Wi-Fi のサービスと電源を切る。
  system.activationScripts.networking.text = lib.mkAfter ''
    /usr/sbin/networksetup -setnetworkserviceenabled Wi-Fi off
    /usr/sbin/networksetup -setairportpower en1 off
    services=$(/usr/sbin/networksetup -listallnetworkservices 2>&1) || {
      echo "ERROR: network services could not be read back" >&2
      exit 1
    }
    power=$(/usr/sbin/networksetup -getairportpower en1 2>&1)
    if ! printf '%s\n' "$services" | /usr/bin/grep -Fxq '*Wi-Fi' || [[ "$power" != *": Off" ]]; then
      echo "ERROR: Wi-Fi is still enabled: $power" >&2
      exit 1
    fi
  '';
}
