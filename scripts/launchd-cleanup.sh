#!/usr/bin/env bash
# launchd-cleanup.sh — remove the dead/duplicate launchd jobs tracked in docs/launchd.md.
# Run as your normal user; sudo is invoked only for the root-owned steps. Idempotent.
set -euo pipefail

say() { printf '\n==> %s\n' "$1"; }

# --- Google keystone: empty plists replaced by com.google.GoogleUpdater.wake ---
say "Google keystone: removing empty plists"
rm -f ~/Library/LaunchAgents/com.google.keystone.agent.plist \
  ~/Library/LaunchAgents/com.google.keystone.xpcservice.plist
sudo rm -rf /Library/Google/GoogleSoftwareUpdate

# --- cloudflared daemon: broken (token file absent); the CLI stays nix-owned ---
say "cloudflared: removing broken system daemon"
sudo launchctl bootout system/com.cloudflare.cloudflared 2>/dev/null || true
sudo rm -f /Library/LaunchDaemons/com.cloudflare.cloudflared.plist
sudo rm -rf "/Library/Application Support/com.cloudflare.cloudflared"

# --- Tunnelblick: no VPN profiles; openvpn is nix-managed ----------------------
say "Tunnelblick: removing app + daemon"
sudo rm -rf "/Applications/Tunnelblick.app"
sudo launchctl bootout system/net.tunnelblick.tunnelblick.tunnelblickd 2>/dev/null || true
sudo launchctl bootout "gui/$(id -u)/net.tunnelblick.launcher" 2>/dev/null || true
sudo rm -f /Library/LaunchDaemons/net.tunnelblick.tunnelblick.tunnelblickd.plist
sudo rm -rf "/Library/Application Support/Tunnelblick"

say "done — verify with: nix run ~/dotfiles#launchd-audit"
