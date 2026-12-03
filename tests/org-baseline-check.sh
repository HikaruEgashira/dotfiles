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

# 2. Verify scripts/org-baseline-check.sh across compliant, failing, and unknown states.
mkdir -p "$tmp/bin" "$tmp/orbit"
sha="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
other_sha="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

cat >"$tmp/bin/fdesetup" <<'EOF'
#!/bin/sh
case "${T_FV:-on}" in
  on) echo "FileVault is On." ;;
  off) echo "FileVault is Off." ;;
  decrypting) printf '%s\n' "FileVault is On." "Decryption in progress: Percent completed = 50" ;;
  error) exit 1 ;;
  garbage) echo "unexpected output" ;;
esac
EOF
cat >"$tmp/bin/sysadminctl" <<'EOF'
#!/bin/sh
case "${T_LOCK:-ok}" in
  ok) echo "screenLock delay is 5 seconds" >&2 ;;
  immediate) echo "screenLock is immediate" >&2 ;;
  slow) echo "screenLock delay is 300 seconds" >&2 ;;
  off) echo "screenLock is off" >&2 ;;
  error) exit 1 ;;
  garbage) echo "unrecognized" >&2 ;;
esac
EOF
cat >"$tmp/bin/defaults" <<'EOF'
#!/bin/sh
if [ "$2" = "/var/db/dotfiles" ] && [ "$3" = "rev" ]; then
  [ -n "${T_SHA:-}" ] && echo "$T_SHA" && exit 0
  exit 1
fi
case "${3:-}" in
  AutomaticCheckEnabled)
    [ "${T_SU_CHECK:-1}" = "error" ] && exit 1
    echo "${T_SU_CHECK:-1}"
    ;;
  AutomaticDownload)
    [ "${T_SU_DL:-1}" = "error" ] && exit 1
    echo "${T_SU_DL:-1}"
    ;;
  CriticalUpdateInstall)
    [ "${T_SU_CRIT:-1}" = "error" ] && exit 1
    echo "${T_SU_CRIT:-1}"
    ;;
  RecommendedUpdates)
    case "${T_RU_MODE:-empty}" in
      empty) printf '(\n)\n' ;;
      recent)
        printf '(\n    {\n        Identifier = "U1";\n        "Product Key" = "PK1";\n    }\n)\n'
        ;;
      old)
        printf '(\n    {\n        Identifier = "U1";\n    }\n)\n'
        ;;
      partial-missing-date)
        printf '(\n    {\n        Identifier = "U1";\n    },\n    {\n        Identifier = "U2";\n    }\n)\n'
        ;;
      bad-date)
        printf '(\n    {\n        Identifier = "U1";\n    }\n)\n'
        ;;
      no-fodd)
        printf '(\n    {\n        Identifier = "U1";\n    }\n)\n'
        ;;
      error) exit 1 ;;
      malformed) echo "not-a-plist-array" ;;
    esac
    ;;
  FirstOfferDateDictionary)
    case "${T_RU_MODE:-empty}" in
      empty) exit 1 ;;
      recent) printf '{\n    "PK1" = "2026-12-02 00:00:00 +0000";\n}\n' ;;
      old) printf '{\n    "U1" = "2026-11-09 18:50:32 +0000";\n}\n' ;;
      partial-missing-date) printf '{\n    "U1" = "2026-12-02 00:00:00 +0000";\n}\n' ;;
      bad-date) printf '{\n    "U1" = "not-a-valid-date";\n}\n' ;;
      no-fodd) exit 1 ;;
      *) exit 1 ;;
    esac
    ;;
  *) exit 1 ;;
esac
EOF
cat >"$tmp/bin/socketfilterfw" <<'EOF'
#!/bin/sh
case "${T_FW:-on}" in
  on)
    printf '%s\n' "Firewall is blocking all non-essential incoming connections. (State = 2)" "Firewall stealth mode is on" "Firewall is blocking all non-essential incoming connections."
    ;;
  off)
    printf '%s\n' "Firewall is disabled. (State = 0)" "Firewall stealth mode is off"
    ;;
  error) exit 1 ;;
  garbage) echo "unknown" ;;
esac
EOF
cat >"$tmp/bin/findmnt" <<'EOF'
#!/bin/sh
case "${T_LINUX_ROOT:-plain}" in
  plain) echo "/dev/nvme0n1p2" ;;
  crypt) echo "/dev/mapper/cryptroot[/@]" ;;
  tmpfs) echo "tmpfs" ;;
  error) exit 1 ;;
esac
EOF
cat >"$tmp/bin/lsblk" <<'EOF'
#!/bin/sh
# -s で対象デバイスを渡された時だけルート側の構成を返す (引数なし全ディスク列挙なら crypt を混ぜる)
if [ "$1" = "-s" ] && [ "$2" = "-no" ] && [ "$3" = "TYPE" ] && [ -n "${4:-}" ]; then
  case "${T_LINUX_LSBLK:-auto}" in
    error) exit 1 ;;
    auto)
      case "$4" in
        /dev/mapper/cryptroot) printf 'lvm\ncrypt\npart\ndisk\n' ;;
        /dev/nvme0n1p2) printf 'part\ndisk\n' ;;
        *) exit 1 ;;
      esac
      ;;
  esac
else
  # 別の外付けディスク等に crypt が存在する状況を模擬
  printf 'disk\npart\ncrypt\n'
fi
EOF
cat >"$tmp/bin/nixos-version" <<'EOF'
#!/bin/sh
[ -n "${T_SHA:-}" ] && echo "$T_SHA" && exit 0
exit 1
EOF
chmod +x "$tmp/bin/"*

run_darwin() {
  ORG_BASELINE_OS=Darwin \
    ORG_BASELINE_NOW_EPOCH=1796358600 \
    ORBIT_DIR="${T_ORBIT:-$tmp/orbit}" \
    FDESETUP_BIN="$tmp/bin/fdesetup" \
    SYSADMINCTL_BIN="$tmp/bin/sysadminctl" \
    DEFAULTS_BIN="$tmp/bin/defaults" \
    SOCKETFILTERFW_BIN="$tmp/bin/socketfilterfw" \
    bash "$root/scripts/org-baseline-check.sh" "$@"
}

run_linux() {
  ORG_BASELINE_OS=Linux \
    ORG_BASELINE_NOW_EPOCH=1796358600 \
    ORBIT_DIR="${T_ORBIT:-$tmp/orbit}" \
    FINDMNT_BIN="$tmp/bin/findmnt" \
    LSBLK_BIN="$tmp/bin/lsblk" \
    NIXOS_VERSION_BIN="$tmp/bin/nixos-version" \
    bash "$root/scripts/org-baseline-check.sh" "$@"
}

# Compliant macOS case (empty RecommendedUpdates) passes and emits no PII or secret keys.
out=$(T_SHA="$sha" run_darwin --expected-sha "$sha")
python3 - "$out" "$sha" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
sha = sys.argv[2]
assert data["ok"] is True, data
assert data["enrolled"] is True
assert data["expected_sha"] == sha
assert data["applied_sha"] == sha
assert data["applied_sha_ok"] is True
assert data["applied_sha_status"] == "pass"
assert data["controls"]["disk_encryption"] is True
assert data["controls"]["disk_encryption_status"] == "pass"
assert data["controls"]["screen_lock_ok"] is True
assert data["controls"]["screen_lock_status"] == "pass"
assert data["controls"]["pending_security_update_days"] == 0
assert data["controls"]["os_updates_ok"] is True
assert data["controls"]["os_updates_status"] == "pass"
assert data["controls"]["firewall_enabled"] is True
assert data["controls"]["firewall_status"] == "pass"
raw = sys.argv[1].lower()
for forbidden in ("email", "hostname", "username", "serial", "token", "secret", "password", "100."):
    assert forbidden not in raw, f"unexpected field/value: {forbidden}"
PY

# Compliant macOS case with a recent pending update (<= 14 days) passes with measured age.
out=$(T_SHA="$sha" T_RU_MODE=recent run_darwin --expected-sha "$sha")
python3 - "$out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["ok"] is True, data
assert data["controls"]["pending_security_update_days"] == 2, data
assert data["controls"]["os_updates_ok"] is True
assert data["controls"]["os_updates_status"] == "pass"
PY

# Negative: omitted --expected-sha MUST NOT pass arbitrary 40-hex applied_sha.
set +e
out=$(T_SHA="$sha" run_darwin)
rc=$?
set -e
[ "$rc" -ne 0 ] || {
  echo "FAIL: omitted --expected-sha should fail" >&2
  exit 1
}
python3 - "$out" "$sha" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["ok"] is False, data
assert data["expected_sha"] is None
assert data["applied_sha"] == sys.argv[2]
assert data["applied_sha_ok"] is False
assert data["applied_sha_status"] == "unknown"
PY

# Negative: invalid --expected-sha format exits 2.
set +e
run_darwin --expected-sha "not-a-sha" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || {
  echo "FAIL: invalid --expected-sha should exit 2, got $rc" >&2
  exit 1
}

# Negative: unreadable update list / missing offer date / bad date MUST stay null+unknown (never 0 days).
for ru_mode in error malformed no-fodd partial-missing-date bad-date; do
  set +e
  out=$(T_SHA="$sha" T_RU_MODE="$ru_mode" run_darwin --expected-sha "$sha")
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || {
    echo "FAIL: expected failure for T_RU_MODE=$ru_mode" >&2
    exit 1
  }
  python3 - "$out" "$ru_mode" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
mode = sys.argv[2]
assert data["ok"] is False, (mode, data)
assert data["controls"]["pending_security_update_days"] is None, (mode, data)
assert data["controls"]["os_updates_ok"] is False, (mode, data)
assert data["controls"]["os_updates_status"] == "unknown", (mode, data)
PY
done

# Negative: old pending update (> 14 days) fails with measured age.
set +e
out=$(T_SHA="$sha" T_RU_MODE=old run_darwin --expected-sha "$sha")
rc=$?
set -e
[ "$rc" -ne 0 ]
python3 - "$out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["ok"] is False, data
assert data["controls"]["pending_security_update_days"] == 24, data
assert data["controls"]["os_updates_ok"] is False
assert data["controls"]["os_updates_status"] == "fail"
PY

# Negative: missing/unreadable measurements preserve unknown and fail overall.
for spec in \
  "T_SHA= applied_sha_status unknown" \
  "T_SHA=$sha T_FV=error disk_encryption_status unknown" \
  "T_SHA=$sha T_FV=decrypting disk_encryption_status fail" \
  "T_SHA=$sha T_LOCK=error screen_lock_status unknown" \
  "T_SHA=$sha T_SU_CHECK=error os_updates_status unknown" \
  "T_SHA=$sha T_FW=error firewall_status unknown"; do
  env_part="${spec% * *}"
  rest="${spec#"$env_part" }"
  field="${rest% *}"
  expected_val="${rest#* }"
  set +e
  out=$(eval "$env_part run_darwin --expected-sha $sha")
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || {
    echo "FAIL: expected non-zero for $spec" >&2
    exit 1
  }
  python3 - "$out" "$field" "$expected_val" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
field, expected = sys.argv[2], sys.argv[3]
assert data["ok"] is False, data
actual = data.get(field, data["controls"].get(field))
assert actual == expected, f"{field}: expected {expected}, got {actual} ({data})"
PY
done

# Each individual control failure must return non-zero.
for case_env in \
  "T_SHA=$other_sha" \
  "T_SHA=$sha T_FV=off" \
  "T_SHA=$sha T_LOCK=slow" \
  "T_SHA=$sha T_LOCK=off" \
  "T_SHA=$sha T_SU_CHECK=0" \
  "T_SHA=$sha T_FW=off" \
  "T_SHA=$sha T_ORBIT=$tmp/missing-orbit"; do
  if eval "$case_env run_darwin --expected-sha $sha" >/dev/null; then
    echo "FAIL: expected non-compliant case to fail: $case_env" >&2
    exit 1
  fi
done

# Negative Linux: unencrypted root volume MUST FAIL even when another disk has TYPE=crypt.
set +e
out=$(T_SHA="$sha" T_LINUX_ROOT=plain run_linux --expected-sha "$sha")
rc=$?
set -e
[ "$rc" -ne 0 ]
python3 - "$out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["os_family"] == "linux"
assert data["applied_sha_ok"] is True
assert data["applied_sha_status"] == "pass"
assert data["controls"]["disk_encryption"] is False, data
assert data["controls"]["disk_encryption_status"] == "fail", data
assert data["ok"] is False
PY

# Negative Linux: missing findmnt / lsblk / non-block root MUST keep unknown.
for lcase in "T_LINUX_ROOT=error" "T_LINUX_ROOT=tmpfs" "T_LINUX_ROOT=crypt T_LINUX_LSBLK=error"; do
  set +e
  out=$(eval "T_SHA=$sha $lcase run_linux --expected-sha $sha")
  rc=$?
  set -e
  [ "$rc" -ne 0 ]
  python3 - "$out" "$lcase" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["controls"]["disk_encryption"] is False, (sys.argv[2], data)
assert data["controls"]["disk_encryption_status"] == "unknown", (sys.argv[2], data)
assert data["ok"] is False
PY
done

# Positive Linux target volume: root backed by crypt passes disk_encryption only when target volume is encrypted.
set +e
out=$(T_SHA="$sha" T_LINUX_ROOT=crypt run_linux --expected-sha "$sha")
rc=$?
set -e
[ "$rc" -ne 0 ]
python3 - "$out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["controls"]["disk_encryption"] is True, data
assert data["controls"]["disk_encryption_status"] == "pass", data
assert data["controls"]["screen_lock_status"] == "unknown"
assert data["controls"]["os_updates_status"] == "unknown"
assert data["controls"]["firewall_status"] == "unknown"
assert data["ok"] is False
PY

echo "org-baseline-check: ok"
