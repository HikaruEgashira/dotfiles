#!/usr/bin/env bash
# service.json の pid は死んでいるのに port が LISTEN のまま残ると TUI が無言でハングする

_opencode_port="${OPENCODE_SERVICE_PORT:-49374}"
_opencode_repaired=0

_opencode_state_file() {
  printf '%s/opencode/service.json\n' "${XDG_STATE_HOME:-$HOME/.local/state}"
}

_opencode_recorded_pid() {
  local state
  state=$(_opencode_state_file)
  [ -r "$state" ] || return 1
  jq -ser --arg port "$_opencode_port" '
    select(length == 1) | .[0] | select((.port | tostring) == $port) |
    .pid | select(type == "number" and . > 1 and . == floor and . <= 2147483647)
  ' "$state" 2>/dev/null
}

_opencode_listener_pids() {
  lsof -nP -t -iTCP:"$_opencode_port" -sTCP:LISTEN 2>/dev/null || true
}

_opencode_pid_running() {
  local stat
  kill -0 "$1" 2>/dev/null || return 1
  stat=$(ps -o stat= -p "$1" 2>/dev/null) || return 1
  [ -n "$stat" ] || return 1
  case "$stat" in
  Z*) return 1 ;;
  esac
  return 0
}

_opencode_recorded_dead() {
  local pids
  # kill -0 の失敗は権限不足でも起きる。プロセス一覧を取得できたときだけ不在を判定する。
  pids=$(ps -ax -o pid= 2>/dev/null) || return 1
  awk -v self="$$" -v recorded="$1" '
    $1 == self { seen = 1 }
    $1 == recorded { live = 1 }
    END { exit !(seen && !live) }
  ' <<<"$pids"
}

_opencode_service_listener() {
  local executable args
  case "$1" in '' | 0* | 1 | *[!0-9]*) return 1 ;; esac
  executable=$(ps -p "$1" -o comm= 2>/dev/null) || return 1
  [ "${executable##*/}" = opencode ] || return 1
  args=$(ps -ww -p "$1" -o args= 2>/dev/null) || return 1
  case "${args%% *}" in opencode | */opencode) ;; *) return 1 ;; esac
  case "${args#* } " in "serve --service "*) return 0 ;; *) return 1 ;; esac
}

_opencode_stale_listener() {
  [ "$(_opencode_recorded_pid)" = "$1" ] &&
    _opencode_recorded_dead "$1" &&
    [ "$(_opencode_listener_pids)" = "$2" ] &&
    _opencode_service_listener "$2"
}

_opencode_wait_for_exit() {
  local limit="$1" waits=0 pid alive
  shift
  while [ "$waits" -lt "$limit" ]; do
    alive=0
    for pid in "$@"; do
      if _opencode_pid_running "$pid"; then
        alive=1
      fi
    done
    [ "$alive" -eq 0 ] && return 0
    sleep 0.1
    waits=$((waits + 1))
  done
  return 1
}

_opencode_preflight() {
  local recorded pid
  pid=$(_opencode_listener_pids)
  [ -n "$pid" ] || return 0
  recorded=$(_opencode_recorded_pid) || recorded=""
  if [ "$recorded" = "$pid" ] && _opencode_pid_running "$pid" && _opencode_service_listener "$pid"; then
    return 0
  fi
  if [ -z "$recorded" ] || ! _opencode_stale_listener "$recorded" "$pid"; then
    printf 'opencode: port %s conflict (recorded %s, listener %s); no signal sent\n' \
      "$_opencode_port" "${recorded:-unknown}" "$pid" >&2
    return 1
  fi

  kill "$pid" 2>/dev/null || return 1
  if ! _opencode_wait_for_exit 50 "$pid"; then
    if ! _opencode_stale_listener "$recorded" "$pid"; then
      printf 'opencode: stale service no longer confirmed (pid %s); skipping SIGKILL\n' "$pid" >&2
      return 1
    fi
    kill -9 "$pid" 2>/dev/null || return 1
    _opencode_wait_for_exit 20 "$pid" || return 1
  fi

  [ -z "$(_opencode_listener_pids)" ] || return 1
  [ "$(_opencode_recorded_pid)" = "$recorded" ] && _opencode_recorded_dead "$recorded" || return 1
  printf 'opencode: removed stale service on port %s (pid %s)\n' "$_opencode_port" "$pid" >&2
  command opencode service restart >/dev/null 2>&1 || return 1
  _opencode_repaired=1
}

_opencode_health() {
  _opencode_repaired=0
  if ! _opencode_preflight; then
    printf '%s opencode: service repair failed (port %s)\n' \
      "$(date -u +%FT%TZ)" "$_opencode_port" >&2
    return 1
  fi
  if [ "$_opencode_repaired" -eq 1 ]; then
    printf '%s opencode: service repaired\n' "$(date -u +%FT%TZ)"
  else
    printf '%s opencode: service healthy\n' "$(date -u +%FT%TZ)"
  fi
}

_opencode_run() {
  _opencode_preflight || {
    printf 'opencode: service repair failed; see docs/operations.md §4.5\n' >&2
    return 1
  }
  command "$@"
}

opencode() {
  _opencode_run opencode "$@"
}

if [ -z "${ZSH_VERSION:-}" ] && [ "${BASH_SOURCE[0]:-}" = "$0" ]; then
  _opencode_health
fi
