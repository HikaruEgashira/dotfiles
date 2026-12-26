#!/usr/bin/env bash
# hosts/ms-a2/pull-cd.sh の適用・延期・復元と、repo を読めないときの動きを、git と nix と systemd を差し替えて検証する
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
export FAKE=$work PATH="$work/bin:$PATH"
sed "s|/run/current-system|$work/current|g; s|/nix/var/nix/profiles/system|$work/profile|g" \
  "$root/hosts/ms-a2/pull-cd.sh" >"$work/pull-cd.sh"

cat >"$work/bin/git" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "init "*) mkdir -p source/.git ;;
  *rev-parse*) echo new ;;
esac
SH
# 今の世代の ms-a2-source。設定が fallback なら以前の repo を読む
cat >"$work/bin/ms-a2-source" <<'SH'
#!/usr/bin/env bash
if [[ $1 == check ]]; then
  # 今の世代の道具でも、動いている世代が network を壊していれば読めない
  [[ ! -e $FAKE/no-token && ! -e $(readlink "$FAKE/current")-breaks-network && ! -e $FAKE/outage ]]
  exit
fi
echo "${MS_A2_SOURCE_CONFIG:-own}" >>"$FAKE/fetched"
[[ ${MS_A2_SOURCE_CONFIG:-own} == fallback || ! -e $FAKE/unreachable ]]
SH
printf '#!/usr/bin/env bash\n' >"$work/bin/sleep"
cat >"$work/bin/nix" <<'SH'
#!/usr/bin/env bash
ln -sfn "$FAKE/new" candidate
echo "$FAKE/new"
SH
cat >"$work/bin/nix-env" <<'SH'
#!/usr/bin/env bash
ln -sfn "$4" "$2"
SH
cat >"$work/bin/systemctl" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *gh-job-*) cat "$FAKE/jobs" ;;
  list-units*) printf '%s loaded active running x\n' kept.service retired.service ;;
  is-active*) [[ "${*: -1}" != "$(cat "$FAKE/down")" ]] ;;
esac
SH
chmod +x "$work"/bin/*

generation() {
  local dir=$work/$1 unit
  mkdir -p "$dir/bin" "$dir/sw/bin" "$dir/etc/systemd/system"
  printf '#!/usr/bin/env bash\necho %s\n' "$1" >"$dir/sw/bin/nixos-version"
  cat >"$dir/bin/switch-to-configuration" <<SH
#!/usr/bin/env bash
case "\$1" in test | switch) ln -sfn "$dir" "$work/current" ;; esac
if [[ \$1 == test ]]; then
  echo tried >>"$work/tried"
  [[ ! -e "$work/outage-begins" ]] || touch "$work/outage"
fi
SH
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\n[[ "$*" == check && ! -e $(readlink "$FAKE/current")-breaks-network && ! -e $FAKE/outage ]]\n' >"$dir/sw/bin/ms-a2-source"
  chmod +x "$dir"/sw/bin/* "$dir/bin/switch-to-configuration"
  for unit in "${@:2}"; do touch "$dir/etc/systemd/system/$unit"; done
}
# 引数は新しい世代が宣言するサービス
reset() {
  rm -rf "$work/old" "$work/new" "$work/state" "$work/fetched" "$work/unreachable" "$work/tried" "$work/no-token" "$work"/outage* \
    "$work"/*-breaks-network
  mkdir "$work/state"
  generation old kept.service retired.service
  generation new "$@"
  ln -sfn "$work/old" "$work/current"
  ln -sfn "$work/old" "$work/profile"
  : >"$work/jobs"
  : >"$work/down"
}
run() { (cd "$work/state" && bash "$work/pull-cd.sh") >"$work/out" 2>&1; }
fail() {
  echo "FAIL: $1" >&2
  cat "$work/out" >&2
  exit 1
}
on() { [[ $(readlink "$work/current") == "$work/$1" && $(readlink "$work/profile") == "$work/$1" ]]; }

reset kept.service
run || fail "a removed service must not block the switch"
on new || fail "removal: new generation is not applied"
[[ $(cat "$work/state/applied") == new ]] || fail "removal: revision is not recorded"
[[ $(grep -c '^<4>' "$work/out") == 1 ]] || fail "removal: only the removed service must be named"
grep -q '^<4>Stopping retired.service: new ' "$work/out" || fail "removal: only the removed service must be named"

reset kept.service retired.service
run || fail "an unchanged service set must apply"
on new || fail "unchanged: new generation is not applied"
! grep -q '^<4>' "$work/out" || fail "unchanged: nothing stops, so nothing may be named"

reset kept.service
echo gh-runner-dispatcher.service >"$work/down"
! run || fail "a failed health check must fail the run"
on old || fail "health check: previous generation is not restored"
[[ $(cat "$work/state/rejected") == new && ! -e $work/state/applied && ! -L $work/state/previous ]] ||
  fail "health check: revision must be rejected"

reset kept.service
echo gh-job-1.service >"$work/jobs"
run || fail "waiting for jobs must succeed"
on old || fail "jobs: a fresh revision must wait"
[[ ! -e $work/state/applied ]] || fail "jobs: a fresh revision must wait"

reset kept.service
touch "$work/unreachable"
! run || fail "an unreachable repository must fail the run"
on old || fail "unreachable: the current generation must keep running"
[[ -z $(find "$work/state" -name rejected -o -name previous -o -name applied) ]] || fail "unreachable: nothing may be recorded"
[[ $(cat "$work/fetched") == own ]] || fail "unreachable: no other repository may be read"

reset kept.service
touch "$work/new-breaks-network"
! run || fail "a generation that cannot fetch must fail"
on old || fail "cannot fetch: previous generation is not restored"
[[ $(cat "$work/state/rejected") == new && ! -L $work/state/previous && ! -e $work/state/trial ]] ||
  fail "cannot fetch: revision must be rejected"
! run || fail "cannot fetch: a rejected revision must not apply"
[[ $(grep -c . "$work/tried") == 1 ]] || fail "cannot fetch: a revision that breaks the network must be tried once"

reset kept.service
printf 'new\nother\n' >"$work/state/rejected-all"
echo other >"$work/state/rejected"
! run || fail "every rejected revision must stay rejected, not only the last one"
[[ ! -e $work/tried ]] || fail "every rejected revision must stay rejected, not only the last one"

reset kept.service
echo first >"$work/state/rejected"
echo gh-runner-dispatcher.service >"$work/down"
! run || fail "a failed health check must fail the run"
[[ $(tr '\n' ' ' <"$work/state/rejected-all") == "first new " ]] || fail "a former rejection must be kept"

reset kept.service
touch "$work/no-token"
! run || fail "no token: the run must fail"
on old || fail "no token: the current generation must keep running"
[[ ! -e $work/tried && ! -e $work/state/rejected && ! -e $work/state/trial ]] || fail "no token: nothing may be tried or recorded"
rm "$work/no-token"
run || fail "no token: the next run must apply"

reset kept.service
touch "$work/outage-begins"
! run || fail "an outage must fail the run"
on old || fail "outage: previous generation is not restored"
[[ ! -e $work/state/rejected && ! -L $work/state/previous ]] || fail "outage: revision must be tried again"
rm "$work"/outage*
run || fail "outage: the next run must apply"
on new || fail "outage: the next run must apply"
[[ ! -e $work/state/trial ]] || fail "outage: an applied revision has no trial"

# 障害が試行のたびに重なっても、または試行がホストごと止めても、同じ commit の適用は 3 回で終わる
reset kept.service
touch "$work/outage-begins"
for _ in {1..5}; do
  rm -f "$work/outage"
  ! run || fail "limit: the run must fail"
done
on old || fail "limit: previous generation is not restored"
[[ $(grep -c . "$work/tried") == 3 && $(cat "$work/state/rejected") == new ]] || fail "limit: three trials must be the last"

reset kept.service
rm "$work/new/sw/bin/ms-a2-source"
run || fail "a former repository's generation must apply"
on new || fail "a former repository's generation must apply"

# 中継の世代は、この repo を読めるようになるまで以前の repo に従う
export MS_A2_FALLBACK_SOURCE=fallback
reset kept.service
touch "$work/unreachable" "$work/new-breaks-network" "$work/no-token"
run || fail "fallback: the former repository must apply"
on new || fail "fallback: the former repository must apply"
[[ $(tr '\n' ' ' <"$work/fetched") == "own fallback " ]] || fail "fallback: this repository must be tried first"
reset kept.service
run || fail "fallback: a readable repository must apply"
[[ $(cat "$work/fetched") == own ]] || fail "fallback: a readable repository must not fall back"

echo "ok: ms-a2 pull-cd"
