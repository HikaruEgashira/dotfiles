#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
checker="$root/scripts/check-launchd-labels.sh"
known=$(nix eval --raw "$root#checks.aarch64-darwin.launchd-audit.generatedKnownLabels")
expected=$'dev.egahika.ssh-agent\ndev.egahika.ssh-add\ncom.anthropic.claudefordesktop.ShipIt\ncom.t3tools.t3code.ShipIt\nnow.typeless.desktop.ShipIt\nus.zoom.updater\nus.zoom.updater.login.check\ndev.parsentry.discover\ndev.parsentry.web\ndev.egahika.ledger.reviewctl-serve\ncom.ollama.ollama'
printf '%s\n' "$expected" \
  'dev.egahika.nuphy-snap' \
  'dev.egahika.browser-auth-approver' \
  'dev.egahika.browser-auth-serve' \
  'dev.herdr.server.4516.1792732273012851000' \
  'com.superlogical.rex.server.f1488027878da0295ca54eafe9f2d496e64516df294797ac81366af78a064699' |
  bash "$checker" "$known"
for label in \
  dev.egahika.nuphy-kvm-switch dev.egahika.artifact-purge dev.egahika.versailles-index \
  dev.egahika.omlx dev.egahika.studio-t3-login dev.egahika.studio-tail-monitor \
  dev.egahika.aws-cred-agent dev.egahika.aws-cred-admin-agent \
  dev.egahika.browser-auth-serve.extra net.tunnelblick.launcher dev.herdr.server dev.herdr.server. dev.herdr.serverx.123 com.superlogical.rex.server com.superlogical.rex.server. com.superlogical.rex.serverx.123 us.zoom.unexpected dev.parsentry dev.parsentry.unexpected dev.parsentry.web.extra dev.egahika.ledger.unexpected dev.egahika.ledger.reviewctl-serve.extra com.ollama.ollama.extra dev.egahika.studio dev.egahika.omlx.extra; do
  if output=$(printf '%s\n' "$label" | bash "$checker" "$known" 2>&1); then
    printf 'FAIL: unexpected label accepted: %s\n' "$label" >&2
    exit 1
  fi
  [[ $output == *"UNKNOWN  $label"* ]]
done
printf '%s\n' 'ok: exact labels and tool instances accepted; retired and unrelated labels rejected'
