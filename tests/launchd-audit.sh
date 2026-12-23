#!/usr/bin/env bash
set -Eeuo pipefail
trap 'printf "launchd-audit test failed at line %s (exit %s)\n" "$LINENO" "$?" >&2' ERR

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/launchd-audit.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
known=${1:-dev.egahika.ssh-agent}
wrapper=${2:-}
printf '%s\n' "$known" >"$tmp/known-labels"

{
  printf '#!%s\n' "$BASH"
  cat <<'MOCK'
[ "$#" -eq 1 ] && [ "$1" = -s ] || exit 64
printf '%s\n' "${LAUNCHD_AUDIT_TEST_OS:-Darwin}"
MOCK
} >"$tmp/fake-uname"
{
  printf '#!%s\n' "$BASH"
  cat <<'MOCK'
[ "$#" -eq 2 ] && [ "$1" = -u ] && [ "$2" = +%FT%TZ ] || exit 64
printf '%s\n' '2026-10-30T00:00:00Z'
MOCK
} >"$tmp/fake-date"
{
  printf '#!%s\n' "$BASH"
  cat <<'MOCK'
if [ "$1" = print ]; then
  [ "$#" -eq 2 ] || exit 64
  case "$2" in
  "gui/$UID/com.example.unexpected") plist=$launchdAuditTestTmp/arguments.plist ;;
  "gui/$UID/com.example.program") plist=$launchdAuditTestTmp/program.plist ;;
  "user/$UID/com.example.user-domain") plist=$launchdAuditTestTmp/program.plist ;;
  "gui/$UID/com.example.missing-plist") plist=$launchdAuditTestTmp/missing.plist ;;
  "gui/$UID/com.example.no-program") plist=$launchdAuditTestTmp/no-program.plist ;;
  "gui/$UID/com.example.submitted") plist='(submitted by Example.1)' ;;
  "gui/$UID/com.example.no-path") plist= ;;
  *)
    printf 'Could not find service\n'
    exit 113
    ;;
  esac
  printf '%s = {\n\tactive count = 1\n' "$2"
  [ -z "$plist" ] || printf '\tpath = %s\n' "$plist"
  printf '\targuments = {\n\t\t/opt/example/bin/agent\n\t\t--token=SECRET_ARG\n\t}\n'
  printf '\tenvironment = {\n\t\tTOKEN => SECRET_ENV\n\t}\n}\n'
  exit 0
fi
printf '%s\n' "$@" >"$launchdAuditTestTmp/launchctl-args"
[ "$#" -eq 1 ] && [ "$1" = list ] || exit 64
case "$LAUNCHD_AUDIT_MODE" in
  fail)
    printf '%s\n' 'partial inventory must not be trusted'
    exit 42
    ;;
  blank)
    exit 0
    ;;
  empty)
    printf ' \tPID   Status\tLabel \n'
    ;;
  malformed)
    printf 'PID State Label\n'
    ;;
  headerless)
    printf '123 0 com.example.unexpected\n'
    ;;
  malformed-known)
    printf 'PID Status Label\n0 dev.egahika.ssh-agent\n'
    ;;
  bad-pid)
    printf 'PID Status Label\nnot-a-pid 0 dev.egahika.ssh-agent\n'
    ;;
  bad-status)
    printf 'PID Status Label\n1 not-an-integer dev.egahika.ssh-agent\n'
    ;;
  stopped)
    printf 'PID Status Label\n- -1 dev.egahika.ssh-agent\n'
    ;;
  large)
    printf 'PID Status Label\n'
    i=0
    while [ "$i" -lt 12000 ]; do
      printf '1 0 com.apple.fixture.%s\n' "$i"
      i=$((i + 1))
    done
    ;;
  known)
    printf 'PID Status Label\n'
    while IFS= read -r label; do
      [ -n "$label" ] && printf '1 0 %s\n' "$label"
    done <"$launchdAuditTestTmp/known-labels"
    ;;
  unknown)
    printf 'PID Status Label\n'
    for name in unexpected program user-domain missing-plist no-program submitted no-path gone; do
      printf '1 0 com.example.%s\n' "$name"
    done
    ;;
  *)
    exit 65
    ;;
esac
MOCK
} >"$tmp/fake-launchctl"
{
  printf '#!%s\n' "$BASH"
  cat <<'MOCK'
[ "$#" -eq 6 ] && [ "$1" = -extract ] && [ "$3 $4 $5" = 'raw -o -' ] || exit 64
case "$2:${6##*/}" in
Program:program.plist) printf '/opt/example/bin/program\n' ;;
ProgramArguments.0:program.plist) printf 'argv0-only\n' ;;
ProgramArguments.0:arguments.plist) printf '/opt/example/bin/agent\n' ;;
ProgramArguments:* | ProgramArguments.[1-9]* | EnvironmentVariables*) printf 'SECRET_PLIST\n' ;;
*)
  printf 'PLUTIL_ERROR\n'
  exit 1
  ;;
esac
MOCK
} >"$tmp/fake-plutil"
touch "$tmp/arguments.plist" "$tmp/program.plist" "$tmp/no-program.plist"
chmod +x "$tmp/fake-uname" "$tmp/fake-date" "$tmp/fake-launchctl" "$tmp/fake-plutil"

export launchdAuditTestTmp="$tmp"
if [[ -n $wrapper ]]; then
  # Keep these variable references literal until the generated wrapper runs.
  # shellcheck disable=SC2016
  sed \
    -e 's|/nix/store/[^ ]*/bin/uname|"$launchdAuditTestTmp/fake-uname"|g' \
    -e 's|/nix/store/[^ ]*/bin/date|"$launchdAuditTestTmp/fake-date"|g' \
    -e 's|/nix/store/[^ ]*/bin/bash|"$BASH"|g' \
    -e 's|/bin/launchctl|"$launchdAuditTestTmp/fake-launchctl"|g' \
    -e 's|/usr/bin/plutil|"$launchdAuditTestTmp/fake-plutil"|g' \
    "$wrapper" >"$tmp/wrapper"
  wrapper="$tmp/wrapper"
  if [[ $(<"$wrapper") == *'/bin/bash'* ]]; then
    printf '%s\n' 'FAIL: generated test wrapper still hardcodes /bin/bash' >&2
    exit 1
  fi
  "$BASH" -n "$wrapper"
  run_audit() { LAUNCHD_AUDIT_MODE=$1 "$BASH" "$wrapper"; }
  assert_list_argv() { [[ $(cat "$tmp/launchctl-args") == list ]]; }
else
  run_audit() {
    LAUNCHD_AUDIT_MODE=$1 "$BASH" "$root/scripts/launchd-audit.sh" \
      "$known" "$tmp/fake-launchctl" "$root/scripts/check-launchd-labels.sh" "$tmp/fake-plutil"
  }
  assert_list_argv() { [[ $(cat "$tmp/launchctl-args") == list ]]; }
fi

expect_failure() {
  local mode=$1 expected_status=$2 expected_message=$3 output status
  if output=$(run_audit "$mode" 2>&1); then
    printf 'FAIL: inventory mode %s was accepted\n' "$mode" >&2
    exit 1
  else
    status=$?
  fi
  [[ $status -eq $expected_status ]]
  [[ $output == *"$expected_message"* ]]
  [[ $output != *'partial inventory'* ]]
  [[ $output != *'dev.egahika.ssh-agent'* ]]
  [[ $output != *'not-a-pid'* ]]
  [[ $output != *'not-an-integer'* ]]
  assert_list_argv
}

expect_failure fail 2 'launchd-audit: unable to enumerate the launchd user domain'
expect_failure blank 2 'launchd-audit: invalid launchd list header'
expect_failure malformed 2 'launchd-audit: invalid launchd list header'
expect_failure headerless 2 'launchd-audit: invalid launchd list header'
expect_failure malformed-known 2 'launchd-audit: invalid launchd list row'
expect_failure bad-pid 2 'launchd-audit: invalid launchd list row'
expect_failure bad-status 2 'launchd-audit: invalid launchd list row'

output=$(run_audit stopped)
[[ $output == *'OK: no unexpected third-party launchd agents' ]]
assert_list_argv

output=$(run_audit empty)
[[ $output == *'OK: no unexpected third-party launchd agents' ]]
assert_list_argv

output=$(run_audit large)
[[ $output == *'OK: no unexpected third-party launchd agents' ]]
assert_list_argv

output=$(run_audit known)
[[ $output == *'OK: no unexpected third-party launchd agents' ]]
assert_list_argv

if output=$(run_audit unknown 2>&1); then
  printf '%s\n' 'FAIL: unknown label was accepted' >&2
  exit 1
else
  status=$?
fi
[[ $status -eq 1 ]]
[[ $output == *'UNKNOWN  com.example.unexpected'* ]]
expect_details() {
  local expected="  UNKNOWN  com.example.$1" line
  shift
  for line in "$@"; do expected+=$'\n'"           $line"; done
  [[ $output == *"$expected"$'\n'* ]] || {
    printf 'FAIL: missing details:\n%s\nin output:\n%s\n' "$expected" "$output" >&2
    exit 1
  }
}
expect_details unexpected "plist: $tmp/arguments.plist" 'program: /opt/example/bin/agent'
expect_details program "plist: $tmp/program.plist" 'program: /opt/example/bin/program'
expect_details user-domain "plist: $tmp/program.plist" 'program: /opt/example/bin/program'
expect_details missing-plist "plist: $tmp/missing.plist" 'program: unavailable (plist is not readable)'
expect_details no-program "plist: $tmp/no-program.plist" 'program: unavailable (no Program or ProgramArguments in plist)'
expect_details submitted 'plist: (submitted by Example.1)' 'program: unavailable (plist is not readable)'
expect_details no-path 'plist: unavailable (no path reported by launchctl)'
expect_details gone 'plist: unavailable (launchctl print failed)'
[[ $output != *SECRET* ]]
[[ $output != *PLUTIL_ERROR* ]]
assert_list_argv

if [[ -n $wrapper ]]; then
  output=$(LAUNCHD_AUDIT_TEST_OS=Linux LAUNCHD_AUDIT_MODE=empty "$BASH" "$wrapper")
  [[ $output == 'launchd-audit: macOS only; skipping' ]]
fi

printf '%s\n' 'ok: generated wrapper argv, launchctl row validation and inventory classification pass'
