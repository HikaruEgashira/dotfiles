#!/usr/bin/env bash
# 同じファイルを初回の移行と launchd から使う。作業ツリーは参照しない。
set -euo pipefail
umask 077

metrics="$HOME/.cache/dotfiles-sync"
mkdir -p "$metrics"
started_at=$(date -u +%s)
head_before=
head_after=
outcome=error
xdg_drift=not-run
launchd_drift=not-run
pending=unknown
repo=
marker=

finish() {
  if [[ -n $repo ]]; then rm -rf -- "$repo"; fi
  if [[ -n $marker ]]; then rm -f -- "$marker"; fi
  local ended_at
  ended_at=$(date -u +%s)
  printf '{"ts":"%s","outcome":"%s","wall_s":%d,"head_before":"%s","head_after":"%s","xdg_drift":"%s","launchd_drift":"%s","pending":"%s"}\n' \
    "$(date -u +%FT%TZ)" "$outcome" "$((ended_at - started_at))" "$head_before" "$head_after" \
    "$xdg_drift" "$launchd_drift" "$pending" >>"$metrics/metrics.jsonl"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM

valid_sha() {
  local LC_ALL=C
  [[ $1 =~ ^[0-9a-f]{40}$ && $1 != 0000000000000000000000000000000000000000 ]]
}
if [[ -f $metrics/applied && ! -L $metrics/applied ]]; then
  head_before=$(cat "$metrics/applied" 2>/dev/null || true)
  valid_sha "$head_before" || head_before=
fi
if ! machine=$(scutil --get LocalHostName 2>/dev/null) || [[ $machine != Mac-Studio ]]; then
  echo 'mac-studio-sync: cannot verify Mac-Studio' >&2
  exit 1
fi

# 移行世代では 09:00 の旧ジョブも残る。稼働中の旧ジョブを activation で停止させない。
check_legacy_sync() {
  local jobs pid status label
  if ! jobs=$(launchctl list) || ! read -r pid status label <<<"$jobs" ||
    [[ $pid != PID || $status != Status || $label != Label ]]; then
    echo 'mac-studio-sync: cannot verify launchd jobs' >&2
    exit 1
  fi
  while read -r pid status label; do
    if [[ $label == dev.egahika.dotfiles-sync && $pid != - ]]; then
      echo 'mac-studio-sync: old dotfiles-sync is still running' >&2
      outcome=skip-busy
      exit 0
    fi
  done <<<"$jobs"
}
check_legacy_sync

# 呼び出し元の .git は使わず、ユーザー設定の gypxy と credential helper はそのまま使う。
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_SHALLOW_FILE GIT_NAMESPACE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export GIT_TERMINAL_PROMPT=0
repo=$(mktemp -d /tmp/mac-studio-sync.XXXXXXXXXX)
cd /
git init --quiet --bare --template= --initial-branch=main "$repo"
if ! git -C "$repo" -c core.hooksPath=/dev/null fetch --quiet --depth=1 --no-tags --no-recurse-submodules \
  https://github.com/HikaruEgashira/mac-studio.git refs/heads/main:refs/heads/main ||
  ! sha=$(git -C "$repo" rev-parse --verify 'refs/heads/main^{commit}') || ! valid_sha "$sha"; then
  echo 'mac-studio-sync: cannot resolve origin main' >&2
  outcome=skip-no-origin
  exit 1
fi
head_after=$sha
git -C "$repo" cat-file -e "$sha:flake.lock"
flake="git+file://$repo?rev=$sha&ref=main&shallow=1"

build() {
  local path
  path=$(nix build --no-update-lock-file --no-link --print-out-paths "$flake#$1") || return 1
  if [[ $path != /* || $path == *$'\n'* || ! -d $path ]]; then
    echo "mac-studio-sync: invalid build output for $1" >&2
    return 1
  fi
  printf '%s\n' "$path"
}

# OS の切り替えは行わない。ユーザー層の処理に失敗しても pending を残す。
built=$(build darwinConfigurations.mac-studio.system)
current=$(readlink -f /run/current-system 2>/dev/null || true)
if [[ $built == "$current" ]]; then pending=no; else pending=yes; fi

home=$(build 'homeConfigurations."hikae@mac-studio".activationPackage')
active="${XDG_STATE_HOME:-$HOME/.local/state}/home-manager/gcroots/current-home"
if [[ ! $home -ef $active ]]; then
  check_legacy_sync
  "$home/activate" >/dev/null
  [[ $home -ef $active ]] || {
    echo 'mac-studio-sync: Home Manager generation did not change' >&2
    exit 1
  }
fi
marker=$(mktemp "$metrics/.applied.XXXXXXXXXX")
printf '%s\n' "$sha" >"$marker"
mv -f "$marker" "$metrics/applied"
marker=
outcome=applied

# 監査の失敗は適用結果に影響させない。xdg-audit は drift=1 のときも非ゼロで終了する。
report=$(nix run --no-update-lock-file "$flake#xdg-audit" 2>/dev/null || true)
case "${report##*$'\n'}" in
drift=0) xdg_drift=none ;;
drift=1) xdg_drift=drift ;;
*) xdg_drift=unknown ;;
esac
if nix run --no-update-lock-file "$flake#launchd-audit" >/dev/null 2>&1; then
  launchd_drift=none
else
  launchd_drift=drift
fi
