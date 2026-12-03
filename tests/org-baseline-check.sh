#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. Verify modules/darwin/org-baseline.nix SoftwareUpdate read-back rejects missing/zero values.
source_nix="$root/modules/darwin/org-baseline.nix"
awk '
  index($0, "for key in AutomaticCheckEnabled") { active = 1 }
  active { print }
  active && index($0, "org-baseline: software update posture verified") { exit }
' "$source_nix" | sed -e "s#/usr/bin/defaults#$tmp/defaults-act#g" >"$tmp/org-baseline-body"
[ -s "$tmp/org-baseline-body" ]

cat >"$tmp/defaults-act" <<'EOF'
#!/bin/sh
case "${SU_ACT_MODE:-}" in
  ok) echo "1" ;;
  missing-check)
    if [ "$3" = "AutomaticCheckEnabled" ]; then exit 1; fi
    echo "1"
    ;;
  zero) echo "0" ;;
esac
EOF
chmod +x "$tmp/defaults-act"

(SU_ACT_MODE=ok bash "$tmp/org-baseline-body" 2>/dev/null) || {
  echo "FAIL: valid SoftwareUpdate read-back was rejected" >&2
  exit 1
}
if (SU_ACT_MODE=missing-check bash "$tmp/org-baseline-body" 2>/dev/null); then
  echo "FAIL: missing AutomaticCheckEnabled was accepted" >&2
  exit 1
fi
if (SU_ACT_MODE=zero bash "$tmp/org-baseline-body" 2>/dev/null); then
  echo "FAIL: disabled SoftwareUpdate key was accepted" >&2
  exit 1
fi

# 2. Verify scripts/org-baseline-check.sh across compliant and failing macOS states.
mkdir -p "$tmp/bin" "$tmp/orbit"
sha="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
other_sha="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

cat >"$tmp/bin/fdesetup" <<'EOF'
#!/bin/sh
if [ "${T_FV:-on}" = "on" ]; then echo "FileVault is On."; else echo "FileVault is Off."; fi
EOF
cat >"$tmp/bin/sysadminctl" <<'EOF'
#!/bin/sh
case "${T_LOCK:-ok}" in
  ok) echo "screenLock delay is 5 seconds" >&2 ;;
  immediate) echo "screenLock is immediate" >&2 ;;
  slow) echo "screenLock delay is 300 seconds" >&2 ;;
  off) echo "screenLock is off" >&2 ;;
esac
EOF
cat >"$tmp/bin/defaults" <<'EOF'
#!/bin/sh
if [ "$2" = "/var/db/dotfiles" ] && [ "$3" = "rev" ]; then
  [ -n "${T_SHA:-}" ] && echo "$T_SHA" && exit 0
  exit 1
fi
if [ "$#" -eq 2 ]; then
  if [ "${T_PENDING_OLD:-0}" = "1" ]; then
    printf '{\n  FirstOfferDateDictionary = { "U1" = "2026-11-09 18:50:32 +0000"; };\n  RecommendedUpdates = ( { Identifier = "U1"; } );\n}\n'
  else
    printf '{\n  AutomaticCheckEnabled = 1;\n}\n'
  fi
  exit 0
fi
case "$3" in
  AutomaticCheckEnabled) echo "${T_SU_CHECK:-1}" ;;
  AutomaticDownload) echo "${T_SU_DL:-1}" ;;
  CriticalUpdateInstall) echo "${T_SU_CRIT:-1}" ;;
  *) exit 1 ;;
esac
EOF
cat >"$tmp/bin/socketfilterfw" <<'EOF'
#!/bin/sh
if [ "${T_FW:-on}" = "on" ]; then
  printf '%s\n' "Firewall is blocking all non-essential incoming connections. (State = 2)" "Firewall stealth mode is on" "Firewall is blocking all non-essential incoming connections."
else
  printf '%s\n' "Firewall is disabled. (State = 0)" "Firewall stealth mode is off"
fi
EOF
chmod +x "$tmp/bin/"*

run_check() {
  ORG_BASELINE_OS=Darwin \
    ORG_BASELINE_NOW_EPOCH=1796358600 \
    ORBIT_DIR="${T_ORBIT:-$tmp/orbit}" \
    FDESETUP_BIN="$tmp/bin/fdesetup" \
    SYSADMINCTL_BIN="$tmp/bin/sysadminctl" \
    DEFAULTS_BIN="$tmp/bin/defaults" \
    SOCKETFILTERFW_BIN="$tmp/bin/socketfilterfw" \
    bash "$root/scripts/org-baseline-check.sh" --expected-sha "$sha"
}

# Compliant case passes and emits no PII or secret keys.
out=$(T_SHA="$sha" run_check)
python3 - "$out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["ok"] is True, data
assert data["enrolled"] is True
assert data["applied_sha_ok"] is True
assert data["controls"]["disk_encryption"] is True
assert data["controls"]["screen_lock_ok"] is True
assert data["controls"]["os_updates_ok"] is True
assert data["controls"]["firewall_enabled"] is True
raw = sys.argv[1].lower()
for forbidden in ("email", "hostname", "username", "serial", "token", "secret", "password", "100."):
    assert forbidden not in raw, f"unexpected field/value: {forbidden}"
PY

# Each individual control failure must return non-zero and flag the failing control.
for case_env in \
  "T_SHA=$other_sha" \
  "T_SHA=$sha T_FV=off" \
  "T_SHA=$sha T_LOCK=slow" \
  "T_SHA=$sha T_SU_CHECK=0" \
  "T_SHA=$sha T_PENDING_OLD=1" \
  "T_SHA=$sha T_FW=off" \
  "T_SHA=$sha T_ORBIT=$tmp/missing-orbit"; do
  if eval "$case_env run_check" >/dev/null; then
    echo "FAIL: expected non-compliant case to fail: $case_env" >&2
    exit 1
  fi
done

echo "org-baseline-check: ok"
