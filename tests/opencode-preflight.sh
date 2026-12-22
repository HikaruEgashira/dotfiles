#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
preflight="$root/modules/programs/harness/opencode/preflight.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" XDG_STATE_HOME='' OPENCODE_SERVICE_PORT=49374
export PATH="$tmp/bin:$PATH" OPENCODE_TEST_LOG="$tmp/commands"
mkdir -p "$tmp/bin" "$HOME/.local/state/opencode"
cat >"$tmp/bin/opencode" <<'COMMAND'
#!/bin/sh
printf '%s\n' "$*" >>"$OPENCODE_TEST_LOG"
[ "$1" = service ] || [ -z "$LISTEN" ]
COMMAND
chmod +x "$tmp/bin/opencode"
source "$preflight"
state_file=$(_opencode_state_file)
export LISTEN=200
recorded_live=
process=opencode
service_args='/bin/opencode serve --service --port 49374'
behavior='exit'
lsof() { printf '%s\n' "$LISTEN"; }
ps() {
  case "$*" in
  '-ax -o pid=')
    [ "$recorded_live" != unavailable ] || return 1
    printf '%s\n' "$$" "$recorded_live" "$LISTEN"
    ;;
  '-p 200 -o comm=') echo "$process" ;;
  '-ww -p 200 -o args=') echo "$service_args" ;;
  '-o stat= -p 200') echo S ;;
  *) return 1 ;;
  esac
}
kill() {
  if [ "$1" = -0 ]; then
    [ "$2" = "$LISTEN" ]
    return
  fi
  echo "$*" >>"$tmp/signals"
  case "$behavior:$*" in
  ignore:200) return 0 ;;
  reuse:200)
    process=other
    return 0
    ;;
  exit:200 | 'ignore:-9 200') LISTEN= ;;
  *) return 1 ;;
  esac
}
# 模擬プロセスの状態はシグナル送信時だけ変わる。
_opencode_wait_for_exit() { ! _opencode_pid_running "$2"; }

conflict() {
  if _opencode_health >"$tmp/out" 2>"$tmp/err"; then
    echo "FAIL: undiagnosed conflict ($*)" >&2
    exit 1
  fi
  grep -q 'port 49374 conflict' "$tmp/err"
  [ ! -s "$tmp/signals" ] && [ ! -s "$OPENCODE_TEST_LOG" ] || exit 1
}

conflict missing
echo '{"pid":100oops,"port":49374}' >"$state_file"
conflict malformed
echo '{"pid":100,"port":4000}' >"$state_file"
conflict wrong-port
echo '{"pid":100,"port":49374}' >"$state_file"
recorded_live=100 conflict live-record
recorded_live=unavailable conflict ps-failure
process=other conflict wrong-executable
service_args='opencode run serve --service' conflict not-service
service_args='opencode serve --service-other' conflict wrong-flag
LISTEN=$'200\n201' conflict multiple
echo '{"pid":200,"port":49374}' >"$state_file"
LISTEN=$'200\n201' conflict healthy-plus-other
_opencode_health >"$tmp/out"
grep -q 'service healthy' "$tmp/out"
[ ! -s "$tmp/signals" ] && [ ! -s "$OPENCODE_TEST_LOG" ] || exit 1

echo '{"pid":100,"port":49374}' >"$state_file"
if command opencode --version; then exit 1; fi
: >"$OPENCODE_TEST_LOG"
opencode --version
[ "$(cat "$tmp/signals")" = 200 ]
[ "$(cat "$OPENCODE_TEST_LOG")" = $'service restart\n--version' ]

LISTEN=200
behavior=ignore
: >"$tmp/signals"
: >"$OPENCODE_TEST_LOG"
_opencode_health >"$tmp/out"
grep -q 'service repaired' "$tmp/out"
[ "$(cat "$tmp/signals")" = $'200\n-9 200' ]
[ "$(cat "$OPENCODE_TEST_LOG")" = 'service restart' ]

LISTEN=200
behavior=reuse
: >"$tmp/signals"
: >"$OPENCODE_TEST_LOG"
if _opencode_preflight 2>"$tmp/err"; then exit 1; fi
grep -q 'skipping SIGKILL' "$tmp/err"
[ "$(cat "$tmp/signals")" = 200 ]
[ ! -s "$OPENCODE_TEST_LOG" ]
echo 'OK: OpenCode preflight'
